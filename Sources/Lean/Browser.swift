import AppKit
import WebKit

/// One tab. A tab without a web view is suspended and costs no web process.
final class Tab {
    private static var nextId = 1
    /// Stable for the lifetime of the app run; used by the MCP tools.
    let id: Int
    var url: String
    var title: String
    var webView: WKWebView?
    var lastUsed = Date()
    /// When `suspendIdle` last found the tab on screen; `lastUsed` is when it came there.
    var seen = Date.distantPast
    /// When the tab was last in front; tabs opened behind and not looked at yet have none.
    var shown = Date.distantPast
    /// Opened behind the current tab and not looked at yet. The sidebar sets its title apart, so
    /// it can be found wherever its group put it; the first look ends it.
    var unseen = false
    var interactionState: Any?
    var jiraKey: String?
    var jiraStatus: (name: String, color: NSColor)?
    /// Sidebar group the user dragged this tab into; nil lets the address decide.
    var group: String?
    /// The kind of tabs the user put this tab next to; with `clusterTabs` it stays with them.
    /// nil lets the address decide.
    var kind: String?
    /// The address the sidebar sorted this tab by before its page began to load (see
    /// `Browser.listedURL`).
    var listedURL: String?
    /// The page's process does not answer (endless script, for example).
    var unresponsive = false
    /// When the oldest unanswered script call was sent; nil if none is pending.
    var waitingSince: Date?
    /// Address that could not be loaded while the error page stands in for it. The web view
    /// reports "about:blank" then; this is what the user typed and wants to edit or retry.
    var failedURL: String?
    /// HTTP status of the page's last response; a bare error page (404 and the like) gives way to Lean's.
    var httpStatus: Int?
    var observers: [NSKeyValueObservation] = []
    /// Frames of the page that play something with sound, by the id their script reports.
    var playing: [String: WKFrameInfo] = [:]
    /// Frames of the page that have a video, for Space (`playPauseHere`).
    var videos: [String: WKFrameInfo] = [:]
    /// The frame whose field has the focus on an `insertByHand` site (normal mode stays on),
    /// by the id its script reports; nil when no such field has it.
    var heldField: String?
    /// When the tab last started playing; the newest one is "the" playing tab.
    var playingSince = Date.distantPast
    /// Frames that `playPause` stopped and can start again.
    var resumable: [WKFrameInfo] = []
    /// `playPause` stopped something only WebKit saw playing (see `playingByWebKit`).
    var pausedUnseen = false
    /// Whether the web view is set up to run on off screen (`keepAlive`); nil while suspended.
    var keptAlive: Bool?
    /// When the page of this `keepAlive` tab was last loaded again after its process ended.
    var revived = Date.distantPast
    /// Where a longer video in this tab was, so a reload or restart returns to it.
    var mediaPosition: (url: String, time: Double, duration: Double)?

    init(url: String, title: String) {
        self.id = Tab.nextId
        Tab.nextId += 1
        self.url = url
        self.title = title
    }

    /// Takes the address the web view reports. The error page's own address is not one.
    func took(_ reported: String) {
        if let failed = failedURL {
            if reported == "about:blank" || reported == failed { url = failed; return }
            failedURL = nil
        }
        url = reported
    }
}

/// Refuses every redirect: the answer to a request is taken as it comes, or not at all.
final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Invisible strip on the sidebar's right edge; dragging it changes the sidebar width.
final class SidebarHandle: NSView {
    var onDrag: ((CGFloat) -> Void)?
    var onEnd: (() -> Void)?

    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) { onDrag?(event.locationInWindow.x) }
    override func mouseUp(with event: NSEvent) { onEnd?() }
}

/// One page area. The window shows one pane, or several side by side after a split.
/// The title in the title bar, drawn by Lean so the page's icon can stand in front of it. Clicks
/// go through to the title bar, which keeps dragging and the double click.
final class TitleLabel: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class PaneView: NSView {
    weak var tab: Tab?

    /// Holds the web view, and docked developer tools next to it.
    let page = PageBox()

    /// Room kept free on every side for the frame around test and production pages, so that the
    /// frame lies around the page and does not cover its edges.
    var inset: CGFloat = 0 {
        didSet { if inset != oldValue { placePage() } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(page)
        placePage()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func placePage() {
        let room = max(0, min(inset, bounds.width / 2, bounds.height / 2))
        let rect = bounds.insetBy(dx: room, dy: room)
        if page.frame != rect { page.frame = rect }
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) { placePage() }

    override func layout() {
        super.layout()
        placePage()
    }
}

/// The part of a pane inside its frame. A view of its own, because WebKit places docked developer
/// tools by the bounds of the view that holds the web view: they stay inside the frame as well.
final class PageBox: NSView {
    /// The web view fills the box. With docked developer tools WebKit puts a second view next to
    /// it and sizes both itself, so the default behaviour is kept then.
    override func resizeSubviews(withOldSize oldSize: NSSize) {
        if subviews.count == 1 { subviews[0].frame = bounds } else { super.resizeSubviews(withOldSize: oldSize) }
    }

    override func layout() {
        super.layout()
        if subviews.count == 1, subviews[0].frame != bounds { subviews[0].frame = bounds }
    }
}

private enum Row {
    /// name, color, number of tabs, folded
    case header(String, NSColor, Int, Bool)
    case tab(Tab)
}

/// Main window: project sidebar, web area, status line, palette, and modal key handling.
final class Browser: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate,
    WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler, WKDownloadDelegate, NSTextFieldDelegate {

    private var config = Config.defaults()
    private var theme = Theme.fallback
    private var window: NSWindow!
    /// Keys whose press Lean used; their release is kept from the page.
    private var usedKeys: Set<UInt16> = []
    private let sidebar = NSTableView()
    private let sidebarScroll = NSScrollView()
    private var sidebarWidth: NSLayoutConstraint!
    /// The notepad at the right edge; zero wide while hidden.
    let note = NotePanel()
    private var noteWidth: NSLayoutConstraint!
    private let container = NSView()
    /// Holds the off-screen web views of `keepAlive` tabs; see `updateKeepAlive`.
    private let parking = ParkingView()
    private let status = NSTextField(labelWithString: "")
    private let palette = Palette(frame: .zero)
    /// Find-in-page field; takes the place of the status line while it is open.
    private let findField = NSTextField()
    private var findQuery = ""
    private var findGeneration = 0
    private var findFound = false
    /// Blurred desktop behind the chrome and the theme tint over it; only shown when `opacity` is below 1.
    private let backdrop = NSVisualEffectView()
    private let tint = NSView()
    private var baseRowHeight: CGFloat = 0
    private var tabFont = NSFont.systemFont(ofSize: 12.5)
    private var headerFont = NSFont.systemFont(ofSize: 11, weight: .bold)
    private var idleTimer: Timer?
    /// Rows of the downloads palette (gf), and whether the palette shows them.
    private var downloadChoices: [DownloadEntry] = []
    private var pickingDownloads = false
    private lazy var settings = Settings(onChange: { [weak self] in self?.loadConfig() })
    private var findActive: Bool { !findField.isHidden }
    private let progress = NSView()
    private var progressWidth: NSLayoutConstraint!
    private var flashTimer: Timer?

    private var tabs: [Tab] = []
    /// Runs the Safari web extensions in `extensions` (macOS 15.4 and later); nil without any.
    private var extensionHost: ExtensionEvents?
    private func extensions(_ f: (ExtensionEvents) -> Void) { if let h = extensionHost { f(h) } }
    private var current: Tab?
    /// The tab that was current before this one, for `^`.
    private weak var lastTab: Tab?
    private let marks = Marks()
    /// The count of the key being run (`5j`, `2H`), for actions that take it into one call.
    private var times = 1
    private var rows: [Row] = []
    private var groups: [[Tab]] = []
    /// Recently closed tabs, oldest first. `state` is the back/forward history, kept in memory only.
    private var closed: [(tab: SessionTab, state: Any?)] = []
    private var collapsed: Set<String> = []
    /// Order of the sidebar groups after groups were moved by hand; empty for the usual order.
    /// One order for all workspaces.
    private var groupOrder: [String] = []
    private var suppressSelection = false
    private var refreshQueued = false
    private var saveTimer: Timer?

    private let keys = KeyMapper { seconds, fire in
        let t = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { _ in fire() }
        return { t.invalidate() }
    }
    private var mode: Mode = .normal
    private var insertForced = false
    /// The frame whose text field has the focus, as the page reported it.
    private var insertFrame: (id: String, info: WKFrameInfo)?
    private var paletteNewTab = false
    private var message: String?
    private var mcp: McpServer?

    private static let sessionFile = Config.dir.appendingPathComponent("session.json")
    private static let otherColor = NSColor.systemGray

    private lazy var webConfig: WKWebViewConfiguration = {
        let c = WKWebViewConfiguration()
        c.applicationNameForUserAgent = "Version/26.0 Safari/605.1.15"
        c.preferences.setValue(true, forKey: "developerExtrasEnabled")
        c.preferences.isFraudulentWebsiteWarningEnabled = true
        // Lets a page put one of its elements on the whole screen: the full-screen button of a
        // video player, also of one embedded in another page. WebKit leaves this off for apps.
        c.preferences.isElementFullscreenEnabled = true
        // A page may open a new tab only in answer to a click or key press, not by itself.
        c.preferences.javaScriptCanOpenWindowsAutomatically = false
        if background {
            // A test instance nobody looks at: no video or sound starts by itself.
            c.mediaTypesRequiringUserActionForPlayback = .all
        }
        if ProcessInfo.processInfo.environment["LEAN_EPHEMERAL"] == "1" {
            // No cookies or cache on disk; used by the benchmark.
            c.websiteDataStore = .nonPersistent()
        }
        // The app's scripts and message handler live in an isolated world, so pages cannot see or call them.
        c.userContentController.add(self, contentWorld: .defaultClient, name: "lean")
        // Extensions are read once, here: the first configuration is made after the config is loaded.
        if #available(macOS 15.4, *), !config.extensions.isEmpty {
            let host = ExtensionHost()
            extensionHost = host
            c.webExtensionController = host.controller
        }
        return c
    }()

    private lazy var adBlock: AdBlock = {
        let a = AdBlock(webConfig.userContentController)
        a.report = { [weak self] text in self?.flash(text) }
        return a
    }()

    /// Ads on the current site on or off: the site goes into `adblockAllow` or out of it. The
    /// lists are compiled again with it (a few seconds), then the tab reloads.
    private func toggleAdblockSite() {
        guard config.adblock else { flash("Ad blocking is off; turn it on in the settings"); return }
        guard let tab = current, let host = URL(string: tab.url)?.host.flatMap(Blocklist.domain) else {
            flash("Ad blocking: no site in this tab")
            return
        }
        var list = config.adblockAllow.compactMap(Blocklist.domain)
        let wasAllowed = list.contains(host)
        if wasAllowed { list.removeAll { $0 == host } } else { list.append(host) }
        list = Array(Set(list)).sorted()
        config.adblockAllow = list
        Config.set("adblockAllow", list)
        flash(wasAllowed ? "Blocking ads on \(host) again …" : "Allowing ads on \(host) …")
        adBlock.apply(enabled: true, allow: config.adblockExceptions(list)) { [weak self, weak tab] in
            tab?.webView?.reload()
            self?.flash(wasAllowed ? "Ads blocked on \(host)" : "Ads allowed on \(host); ga blocks them again")
        }
    }

    /// Removes what WebKit cached for the current tab's site and loads the page anew.
    /// - Parameter everything: also removes cookies and storage, which signs the site out.
    // MARK: zoom

    private static let zoomFile = Config.dir.appendingPathComponent("zoom.json")
    /// The zoom steps of Cmd-plus and Cmd-minus, as shares of `pageZoom`.
    private static let zoomSteps: [Double] = [0.5, 0.67, 0.75, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3]
    /// Zoom of a site, by host, on top of `pageZoom`; sites at 100 % are not listed. Kept in zoom.json.
    private lazy var siteZoom: [String: Double] = (try? Data(contentsOf: Self.zoomFile))
        .flatMap { try? JSONDecoder().decode([String: Double].self, from: $0) } ?? [:]
    /// What is left of a Cmd-scroll that was not yet a whole zoom step.
    private var zoomScroll: CGFloat = 0

    private func applyZoom(_ tab: Tab) {
        guard let wv = tab.webView else { return }
        let site = URL(string: tab.url)?.host.flatMap { siteZoom[$0.lowercased()] } ?? 1
        let zoom = CGFloat(config.pageZoom * site)
        if abs(wv.pageZoom - zoom) > 0.001 { wv.pageZoom = zoom }
    }

    /// One step larger (1) or smaller (-1) for the site of the current tab, or back to 100 % (0).
    private func changeZoom(_ step: Int) {
        guard let tab = current, let host = URL(string: tab.url)?.host?.lowercased() else { flash("Zoom: no site in this tab"); return }
        let now = siteZoom[host] ?? 1
        var next = 1.0
        if step > 0 { next = Self.zoomSteps.first { $0 > now + 0.001 } ?? now }
        if step < 0 { next = Self.zoomSteps.last { $0 < now - 0.001 } ?? now }
        if abs(next - 1) < 0.001 { siteZoom[host] = nil } else { siteZoom[host] = next }
        if let data = try? JSONEncoder().encode(siteZoom) { try? data.write(to: Self.zoomFile, options: .atomic) }
        for t in allTabs where URL(string: t.url)?.host?.lowercased() == host { applyZoom(t) }
        flash("zoom \(Int((next * 100).rounded())) % on \(host)")
    }

    /// Cmd with the scroll wheel zooms; returns whether the event was taken.
    private func zoomScrolled(_ e: NSEvent) -> Bool {
        guard e.modifierFlags.contains(.command), e.window === window, e.momentumPhase == [] else { return false }
        zoomScroll += e.scrollingDeltaY
        // A wheel sends whole notches, a trackpad many small amounts.
        let notch: CGFloat = e.hasPreciseScrollingDeltas ? 40 : 1
        while abs(zoomScroll) >= notch {
            changeZoom(zoomScroll > 0 ? 1 : -1)
            zoomScroll -= zoomScroll > 0 ? notch : -notch
        }
        return true
    }

    private func clearCache(everything: Bool, cookiesOnly: Bool = false) {
        guard let tab = current, let web = tab.webView, let host = URL(string: tab.url)?.host?.lowercased() else {
            flash("Clear cache: no site in this tab")
            return
        }
        let store = web.configuration.websiteDataStore
        if cookiesOnly {
            // Only what this one host gets: its own cookies and those of the domains above it.
            // Other hosts of the same site keep theirs, and stay signed in.
            let jar = store.httpCookieStore
            jar.getAllCookies { [weak self, weak web] cookies in
                let mine = cookies.filter { Browser.sent($0, to: host) }
                let group = DispatchGroup()
                for c in mine { group.enter(); jar.delete(c) { group.leave() } }
                group.notify(queue: .main) {
                    web?.reloadFromOrigin()
                    self?.flash(mine.isEmpty ? "No cookies for \(host)" : "\(mine.count) cookies of \(host) removed")
                }
            }
            return
        }
        let types: Set<String> = everything ? WKWebsiteDataStore.allWebsiteDataTypes() : [
            WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeFetchCache,
            WKWebsiteDataTypeOfflineWebApplicationCache, WKWebsiteDataTypeServiceWorkerRegistrations
        ]
        store.fetchDataRecords(ofTypes: types) { [weak self, weak web] records in
            // A record is named after the site (example.com), which covers its subdomains.
            let mine = records.filter { r in
                let name = r.displayName.lowercased()
                return host == name || host.hasSuffix("." + name)
            }
            let site = mine.first?.displayName ?? host
            store.removeData(ofTypes: types, for: mine) {
                web?.reloadFromOrigin()
                self?.flash(everything ? "Cache, cookies and storage of \(site) removed" : "Cache of \(site) removed")
            }
        }
    }

    /// Whether a browser sends `cookie` to `host`: a cookie of the host only (no dot in front)
    /// to that host, one of a domain (".example.com") to it and every host below it.
    static func sent(_ cookie: HTTPCookie, to host: String) -> Bool {
        let domain = cookie.domain.lowercased()
        guard domain.hasPrefix(".") else { return host == domain }
        let bare = String(domain.dropFirst())
        return host == bare || host.hasSuffix(domain)
    }

    /// (Re)installs the injected scripts; the paint script depends on config and theme.
    private func installScripts() {
        let ucc = webConfig.userContentController
        ucc.removeAllUserScripts()
        ucc.addUserScript(WKUserScript(source: Scripts.focus, injectionTime: .atDocumentStart,
                                       forMainFrameOnly: false, in: .defaultClient))
        ucc.addUserScript(WKUserScript(source: Scripts.page, injectionTime: .atDocumentStart,
                                       forMainFrameOnly: true, in: .defaultClient))
        ucc.addUserScript(WKUserScript(source: Scripts.media, injectionTime: .atDocumentStart,
                                       forMainFrameOnly: false, in: .defaultClient))
        if config.skipsYouTubeAds {
            ucc.addUserScript(WKUserScript(source: Scripts.youtube, injectionTime: .atDocumentStart,
                                           forMainFrameOnly: false, in: .defaultClient))
        }
        if config.paintPages {
            ucc.addUserScript(WKUserScript(source: paintScript(on: true), injectionTime: .atDocumentStart,
                                           forMainFrameOnly: false, in: .defaultClient))
        }
        // The one exception to the isolated world (decided 28.11.2026): Google Docs reads the
        // browser's name from the page's own navigator. The script holds nothing of Lean.
        if config.sharpGoogleDocs {
            ucc.addUserScript(WKUserScript(source: Scripts.googleDocs, injectionTime: .atDocumentStart,
                                           forMainFrameOnly: false, in: .page))
        }
    }

    /// Script that adds or removes a stylesheet with the theme colours (shared with Linux).
    private func paintScript(on: Bool) -> String {
        Scripts.paint(on: on, background: theme.background.hex, foreground: theme.foreground.hex,
                      dim: theme.dim.hex, accent: theme.accent.hex, field: theme.sidebar.hex)
    }

    // MARK: setup

    func start() {
        buildWindow()
        loadConfig()
        keys.onPendingChange = { [weak self] in self?.updateStatus() }
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self else { return e }
            let passed = self.handleKey(e)
            if passed == nil, self.ownsKeys(e.window) { self.usedKeys.insert(e.keyCode) } else { self.usedKeys.remove(e.keyCode) }
            return passed
        }
        // The release of a key Lean used stays away from the page too: a focused button clicks
        // itself when Space is let go, and YouTube's player started again right after Space paused it.
        NSEvent.addLocalMonitorForEvents(matching: .keyUp) { [weak self] e in
            guard let self, self.ownsKeys(e.window), self.usedKeys.remove(e.keyCode) != nil else { return e }
            return nil
        }
        // A click into another pane moves the focus there.
        NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] e in
            if let self, self.panes.count > 1, e.window === self.window { self.focusClicked(e) }
            return e
        }
        // A `light:..,dark:..` theme follows the macOS appearance.
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, Theme.pair(self.config.theme) != nil || self.config.theme.lowercased() == "ghostty" else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.loadConfig() }
        }
        restoreSession()
        startMcp()
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                               queue: .main) { [weak self] _ in self?.passboltReturned() }
        // The folder holds the session, the endpoint token and the Proton session: owner only.
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: Config.dir.path)
        startExtensions()
        // After the first paint: one small file, read and written once per launch.
        DispatchQueue.main.async { [weak self] in self?.markNew() }
        NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
            self?.zoomScrolled(e) == true ? nil : e
        }
        // Mouse buttons 4 and 5 go back and forward, as in other browsers.
        NSEvent.addLocalMonitorForEvents(matching: .otherMouseDown) { [weak self] e in
            guard let self, e.window === self.window, e.buttonNumber == 3 || e.buttonNumber == 4 else { return e }
            self.run(e.buttonNumber == 3 ? .back : .forward)
            return nil
        }
        if background {
            // On screen for WebKit (rendering, timers, screenshots), but invisible and not in front.
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            window.orderFrontRegardless()
            window.orderBack(nil)
        } else {
            window.makeKeyAndOrderFront(nil)
        }
    }

    private func buildWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 900),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "Lean \(Config.version)"
        window.delegate = self
        // The system's own title is hidden; `titleLabel` shows it with the page's icon in front.
        // `window.title` is still set, for the Window menu and Mission Control.
        window.titleVisibility = .hidden
        if let bar = window.standardWindowButton(.closeButton)?.superview {
            titleLabel.translatesAutoresizingMaskIntoConstraints = false
            titleLabel.lineBreakMode = .byTruncatingTail
            titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            bar.addSubview(titleLabel)
            let centre = titleLabel.centerXAnchor.constraint(equalTo: bar.centerXAnchor)
            centre.priority = .defaultHigh
            NSLayoutConstraint.activate([
                centre, titleLabel.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
                titleLabel.leadingAnchor.constraint(greaterThanOrEqualTo: bar.leadingAnchor, constant: 78),
                titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: bar.trailingAnchor, constant: -12)
            ])
        }
        window.setFrameAutosaveName("LeanMain")
        if !window.setFrameUsingName("LeanMain") { window.center() }
        let content = window.contentView!
        content.wantsLayer = true

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("t"))
        col.resizingMask = .autoresizingMask
        sidebar.addTableColumn(col)
        sidebar.headerView = nil
        sidebar.dataSource = self
        sidebar.delegate = self
        sidebar.refusesFirstResponder = true
        sidebar.backgroundColor = .clear
        sidebar.style = .plain
        sidebar.registerForDraggedTypes([Browser.tabDragType])
        sidebar.setDraggingSourceOperationMask(.move, forLocal: true)
        sidebar.target = self
        sidebar.action = #selector(sidebarClicked)
        sidebar.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        sidebarScroll.hasHorizontalScroller = false
        sidebarScroll.documentView = sidebar
        sidebarScroll.hasVerticalScroller = true
        sidebarScroll.drawsBackground = false

        status.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        status.lineBreakMode = .byTruncatingMiddle
        status.textColor = .secondaryLabelColor
        // Without this the URL text dictates the minimum window width and pushes the window wider.
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        status.setContentHuggingPriority(.defaultLow, for: .horizontal)
        window.contentMinSize = NSSize(width: 640, height: 480)

        // Clicking the status line opens the URL for editing or copying.
        status.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(menuOpenLocation)))
        progress.wantsLayer = true
        progress.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        progress.isHidden = true
        backdrop.material = .underWindowBackground
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        tint.wantsLayer = true
        for v in [backdrop, tint] as [NSView] {
            v.frame = content.bounds
            v.autoresizingMask = [.width, .height]
            v.isHidden = true
            content.addSubview(v)
        }
        baseRowHeight = sidebar.rowHeight
        findField.font = status.font
        findField.isBordered = false
        findField.drawsBackground = false
        findField.focusRingType = .none
        findField.placeholderString = "find in page"
        findField.delegate = self
        findField.isHidden = true
        note.isHidden = true
        note.onLeave = { [weak self] close in self?.leaveNote(close: close) }
        note.onMode = { [weak self] in self?.updateStatus() }
        noteWidth = note.widthAnchor.constraint(equalToConstant: 0)
        strip.onPick = { [weak self] i in self?.switchWorkspace(to: i) }
        strip.onMenu = { [weak self] i in self?.workspaceMenu(i) }
        strip.canDrop = { [weak self] in self?.draggedTab != nil }
        strip.onDrop = { [weak self] i in if let self, let tab = self.draggedTab { self.move(tab, toWorkspace: i) } }
        strip.isHidden = true
        stripHeight = strip.heightAnchor.constraint(equalToConstant: 0)
        for v in [strip, sidebarScroll, container, note, status, findField, progress, palette] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        sidebarWidth = sidebarScroll.widthAnchor.constraint(equalToConstant: 270)
        let paletteWidth = palette.widthAnchor.constraint(equalToConstant: 680)
        paletteWidth.priority = .defaultHigh
        progressWidth = progress.widthAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            progressWidth,
            progress.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            progress.topAnchor.constraint(equalTo: container.topAnchor),
            progress.heightAnchor.constraint(equalToConstant: 3),
            sidebarWidth,
            sidebarScroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stripHeight,
            strip.topAnchor.constraint(equalTo: content.topAnchor),
            strip.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            strip.widthAnchor.constraint(equalTo: sidebarScroll.widthAnchor),
            sidebarScroll.topAnchor.constraint(equalTo: strip.bottomAnchor),
            sidebarScroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            container.leadingAnchor.constraint(equalTo: sidebarScroll.trailingAnchor),
            container.trailingAnchor.constraint(equalTo: note.leadingAnchor),
            noteWidth,
            note.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            note.topAnchor.constraint(equalTo: content.topAnchor),
            note.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            container.topAnchor.constraint(equalTo: content.topAnchor),
            container.bottomAnchor.constraint(equalTo: status.topAnchor, constant: -3),
            status.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
            status.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -8),
            status.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -3),
            findField.leadingAnchor.constraint(equalTo: status.leadingAnchor),
            findField.trailingAnchor.constraint(equalTo: status.trailingAnchor),
            findField.centerYAnchor.constraint(equalTo: status.centerYAnchor),
            palette.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            palette.topAnchor.constraint(equalTo: content.topAnchor, constant: 70),
            paletteWidth,
            palette.widthAnchor.constraint(lessThanOrEqualTo: container.widthAnchor, constant: -40),
            palette.heightAnchor.constraint(equalToConstant: 380)
        ])

        // Behind the page, the same size, so a parked page keeps its layout for when it is shown.
        parking.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(parking, positioned: .below, relativeTo: container)
        NSLayoutConstraint.activate([
            parking.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            parking.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            parking.topAnchor.constraint(equalTo: container.topAnchor),
            parking.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        // Drag handle over the border between sidebar and page; above the page so it gets the mouse.
        let handle = SidebarHandle()
        sidebarHandle = handle
        handle.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(handle, positioned: .above, relativeTo: container)
        NSLayoutConstraint.activate([
            handle.centerXAnchor.constraint(equalTo: sidebarScroll.trailingAnchor),
            handle.widthAnchor.constraint(equalToConstant: 7),
            handle.topAnchor.constraint(equalTo: content.topAnchor),
            handle.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])
        handle.onDrag = { [weak self] x in
            guard let self, !self.sidebarScroll.isHidden else { return }
            self.sidebarWidth.constant = min(max(120, x), max(120, content.bounds.width - 300))
        }
        handle.onEnd = { [weak self] in
            guard let self, !self.sidebarScroll.isHidden else { return }
            let width = Int(self.sidebarWidth.constant)
            self.config.sidebarWidth = width
            Config.set("sidebarWidth", width)
        }

        palette.onPick = { [weak self] item, text in self?.picked(item, text: text) }
        palette.onClose = { [weak self] in
            self?.listingBookmarks = false
            self?.listingMemory = false
            self?.mediaChoices = nil
            self?.palette.onFilter = nil
            self?.palette.onType = nil
            self?.remoteTimer?.invalidate()
            self?.remoteTasks.forEach { $0.cancel() }
            self?.focusPage()
            // Focus reports are not taken while the palette is open; ask for the state now.
            self?.js("window.__leanReport && window.__leanReport()")
        }
    }

    @objc func loadConfig() {
        let (c, error) = Config.load()
        config = c
        placements.removeAll()
        pageKeys.removeAll()
        badges.removeAll()
        if !sidebarScroll.isHidden { sidebarWidth.constant = CGFloat(max(120, c.sidebarWidth)) }
        let bad = keys.setBindings(c.keys)
        adBlock.apply(enabled: c.adblock, allow: c.adblockExceptions(c.adblockAllow))
        let (loaded, themeError) = Theme.load(c.theme)
        theme = loaded
        applyTheme()
        markFocusedPane()
        if let error {
            message = error
        } else if let themeError {
            message = themeError
        } else if !bad.isEmpty {
            message = "unknown actions in keys: " + bad.joined(separator: ", ")
        } else if let name = c.commands.keys.sorted().first(where: { Config.commandAction(c.commands[$0] ?? "") == nil }) {
            message = "unknown action in commands: \(name)=\(c.commands[name] ?? "")"
        } else {
            message = nil
        }
        refresh()
    }

    private func applyTheme() {
        window.appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
        window.backgroundColor = theme.background
        window.titlebarAppearsTransparent = true
        // Chrome opacity, as Ghostty's background-opacity: blurred desktop with the theme colour over it.
        let alpha = CGFloat(config.opacity)
        let clear = alpha < 1
        window.isOpaque = !clear
        if clear { window.backgroundColor = theme.sidebar.withAlphaComponent(alpha) }
        backdrop.isHidden = !clear
        tint.isHidden = !clear
        tint.layer?.backgroundColor = theme.sidebar.withAlphaComponent(alpha).cgColor
        sidebarScroll.drawsBackground = !clear
        sidebarScroll.backgroundColor = theme.sidebar
        sidebar.backgroundColor = clear ? .clear : theme.sidebar

        let size = CGFloat(config.fontSize)
        let family = config.fontFamily.lowercased() == "ghostty" ? (Theme.ghostty("font-family") ?? "") : config.fontFamily
        let custom = family.isEmpty ? nil : NSFont(name: family, size: size)
            ?? NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size)
        tabFont = custom ?? NSFont.systemFont(ofSize: size)
        headerFont = custom.map { NSFontManager.shared.convert($0, toHaveTrait: .boldFontMask) }
            .map { NSFont(descriptor: $0.fontDescriptor, size: size - 1.5) ?? $0 }
            ?? NSFont.systemFont(ofSize: size - 1.5, weight: .bold)
        let small = custom.map { NSFont(descriptor: $0.fontDescriptor, size: 11) ?? $0 }
            ?? NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        status.font = small
        findField.font = small
        sidebar.rowHeight = ceil(baseRowHeight * size / 12.5)

        strip.font = headerFont
        strip.fill = theme.accent
        strip.onFill = theme.sidebar
        strip.dim = theme.dim
        strip.background = clear ? nil : theme.sidebar
        strip.needsDisplay = true
        palette.apply(theme)
        if overviewMade { overview.apply(theme, font: tabFont, header: headerFont) }
        note.path = config.noteFile
        note.apply(theme, font: custom.map { NSFont(descriptor: $0.fontDescriptor, size: size + 0.5) ?? $0 }
            ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular))
        if !note.isHidden { noteWidth.constant = CGFloat(max(200, config.noteWidth)) }
        findField.textColor = theme.foreground
        updateAccent()
        for t in allTabs {
            t.webView?.underPageBackgroundColor = theme.background
            applyZoom(t)
            updateKeepAlive(t)
        }
        installScripts()
        applyPaint()

        idleTimer?.invalidate()
        idleTimer = nil
        if config.autoSuspendMinutes > 0 {
            idleTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.suspendIdle() }
        }
    }

    /// Paints or unpaints the pages that are already loaded.
    private func applyPaint() {
        let source = paintScript(on: config.paintPages)
        for t in allTabs {
            t.webView?.evaluateJavaScript(source, in: nil, in: .defaultClient) { _ in }
        }
    }

    private func suspendIdle() {
        let limit = Date().addingTimeInterval(-Double(config.autoSuspendMinutes) * 60)
        var changed = false
        for t in allTabs where isVisible(t) { t.seen = Date() }
        for t in allTabs where !isVisible(t) && max(t.lastUsed, t.seen) < limit && t.playing.isEmpty && !config.keepsAlive(t.url) {
            if let wv = t.webView, !wv.isLoading {
                suspend(t, why: "not shown for \(config.autoSuspendMinutes) min (autoSuspendMinutes)")
                changed = true
            }
        }
        if changed { refresh() }
    }

    /// Colour of the loading bar and the sidebar selection: the theme's, or the current project's.
    private var selectionColor: NSColor {
        if config.accentFromProject, let c = current, placement(of: c).order != Int.max {
            return Theme.blend(theme.sidebar, color(of: c), 0.4)
        }
        return theme.selection
    }

    private func updateAccent() {
        var accent = theme.accent
        if config.accentFromProject, let c = current, placement(of: c).order != Int.max { accent = color(of: c) }
        progress.layer?.backgroundColor = accent.cgColor
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let r = ThemedRow()
        r.color = selectionColor
        return r
    }

    // MARK: session

    private func restoreSession() {
        if let data = try? Data(contentsOf: Browser.sessionFile),
           let s = try? JSONDecoder().decode(Session.self, from: data), !s.tabs.isEmpty {
            tabs = s.tabs.map { tab(from: $0) }
            collapsed = Set(s.collapsed ?? [])
            groupOrder = s.groupOrder ?? []
            closed = (s.closed ?? []).map { ($0, nil) }
            var list = (s.workspaces ?? []).filter { !$0.tabs.isEmpty }.map { w in
                Workspace(name: w.name, tabs: w.tabs.map { tab(from: $0) }, current: w.current,
                          collapsed: Set(w.collapsed ?? []), layout: w.layout, hidden: w.hidden ?? false)
            }
            workspaceIndex = max(0, min(list.count, s.workspaceIndex ?? 0))
            list.insert(Workspace(name: s.workspace ?? Browser.firstWorkspace, hidden: s.workspaceHidden ?? false), at: workspaceIndex)
            workspaces = list
            updateStrip()
            if let layout = s.layout, restoreLayout(layout) { return }
            select(tabs[max(0, min(tabs.count - 1, s.current))])
        } else {
            select(newTab(url: config.homepage))
        }
    }

    private func tab(from saved: SessionTab) -> Tab {
        // Older builds saved a page that could not be loaded as "about:blank" and kept the
        // address only as the title. Take it back, so the tab can be edited and retried.
        let lost = saved.url == "about:blank" && saved.title.range(of: "^https?://\\S+$", options: .regularExpression) != nil
        let tab = Tab(url: lost ? saved.title : saved.url, title: saved.title)
        tab.group = saved.group
        tab.kind = saved.kind
        tab.unseen = saved.unseen ?? false
        if let name = saved.jiraStatus, let color = saved.jiraColor.flatMap({ NSColor(hex: $0) }) {
            tab.jiraStatus = (name, color)
        }
        if let u = saved.mediaURL, let t = saved.mediaTime, let d = saved.mediaDuration { tab.mediaPosition = (u, t, d) }
        return tab
    }

    private func sessionTab(_ tab: Tab) -> SessionTab {
        SessionTab(url: tab.url, title: tab.title, jiraStatus: tab.jiraStatus?.name,
                   jiraColor: tab.jiraStatus?.color.hex, group: tab.group, kind: tab.kind,
                   unseen: tab.unseen ? true : nil, mediaURL: tab.mediaPosition?.url, mediaTime: tab.mediaPosition?.time,
                   mediaDuration: tab.mediaPosition?.duration)
    }

    private func scheduleSave() {
        saveTimer?.invalidate()
        saveTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: false) { [weak self] _ in self?.saveSession() }
    }

    func saveSession() {
        let others = workspaces.enumerated().filter { $0.offset != workspaceIndex }.map { _, w in
            SessionSpace(name: w.name, tabs: w.tabs.map { sessionTab($0) }, current: w.current,
                         collapsed: w.collapsed.sorted(), layout: w.layout, hidden: w.hidden ? true : nil)
        }
        let name = workspaces[workspaceIndex].name
        let s = Session(tabs: tabs.map { sessionTab($0) },
                        current: tabs.firstIndex { $0 === current } ?? 0,
                        collapsed: collapsed.sorted(),
                        closed: closed.map { $0.tab },
                        layout: currentLayout(),
                        workspace: others.isEmpty && name == Browser.firstWorkspace ? nil : name,
                        workspaceIndex: others.isEmpty ? nil : workspaceIndex,
                        workspaceHidden: workspaces[workspaceIndex].hidden ? true : nil,
                        workspaces: others.isEmpty ? nil : others,
                        groupOrder: groupOrder.isEmpty ? nil : groupOrder)
        do {
            try FileManager.default.createDirectory(at: Config.dir, withIntermediateDirectories: true)
            try JSONEncoder().encode(s).write(to: Browser.sessionFile, options: .atomic)
            // Tab addresses and titles are nobody else's business on a shared Mac.
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Browser.sessionFile.path)
        } catch {
            NSLog("Lean: could not save session: \(error.localizedDescription)")
        }
    }

    // MARK: tabs

    @discardableResult
    /// The tab that already has the site of `url`, if `singleTab` says the site is to be open once.
    private func singleTab(for url: String, except: Tab? = nil) -> Tab? {
        guard config.singleTabOn, let entry = config.singleTab.first(where: { Config.site($0, covers: url) }) else { return nil }
        return openTabs.first { $0 !== except && Config.site(entry, covers: $0.url) }
    }

    /// The tabs Lean may show by itself: all but those of hidden workspaces that are off screen.
    /// A page that is open only there gets a second tab instead of a jump into that workspace.
    private var openTabs: [Tab] {
        workspaces.enumerated().flatMap { $0.offset == workspaceIndex ? tabs : $0.element.hidden ? [] : $0.element.tabs }
    }

    /// Shows the tab that has a once-only site and says so. Returns it.
    private func showSingle(_ tab: Tab) -> Tab {
        reveal(tab)
        flash((URLComponents(string: tab.url)?.host ?? "this site") + " is already open: switched to its tab")
        return tab
    }

    /// Page keys by address, so the sidebar rebuild does not parse every address again. Cleared on config load.
    private var pageKeys: [String: String] = [:]

    /// What makes two tabs the same page (see `Grouping.pageKey`); nil for empty tabs and the homepage.
    private func pageKey(_ url: String) -> String? {
        if let k = pageKeys[url] { return k.isEmpty ? nil : k }
        let k = url == config.homepage ? nil : Grouping.pageKey(url, jiraHost: config.jiraHost, miracleHost: config.miracleHost)
        if pageKeys.count > 2000 { pageKeys.removeAll() }
        pageKeys[url] = k ?? ""
        return k
    }

    /// The page a second open was just refused for, and when: asking again at once goes through.
    private var refusedDuplicate: (key: String, at: Date)?

    /// The tab that already shows the page of `url`, if `noDuplicates` is on. Asking for the same
    /// page a second time within a few seconds returns nil: then the second tab is wanted.
    private func duplicate(of url: String, except: Tab? = nil) -> Tab? {
        guard config.noDuplicates, let key = pageKey(url),
              let has = tabs.first(where: { $0 !== except && pageKey($0.url) == key }) else { return nil }
        if let r = refusedDuplicate, r.key == key, Date().timeIntervalSince(r.at) < 6 {
            refusedDuplicate = nil
            return nil
        }
        refusedDuplicate = (key, Date())
        return has
    }

    /// The tab to jump to when `url` is picked in the search, if `noDuplicates` is on. Looks further
    /// than `duplicate`: also in the other workspaces, as the search lists their tabs too, and for a
    /// quick-launch entry also at a tab that has moved on within its app (`/admin` to `/admin/login`).
    /// Of several the workspace on screen comes first, then the tab used last. Picking the same
    /// again within a few seconds returns nil here as well.
    private func openPage(for url: String) -> Tab? {
        guard config.noDuplicates, let key = pageKey(url) else { return nil }
        let here = Set(tabs.map { ObjectIdentifier($0) })
        func best(_ found: [Tab]) -> Tab? {
            func rank(_ t: Tab) -> Int { here.contains(ObjectIdentifier(t)) ? 1 : 0 }
            return found.max { (rank($0), $0.lastUsed) < (rank($1), $1.lastUsed) }
        }
        var has = best(openTabs.filter { pageKey($0.url) == key })
        if has == nil, config.projects.contains(where: { $0.rules.contains { $0.urls.contains(url) } }), let own = match(url) {
            has = best(openTabs.filter { t in
                guard Grouping.entry(url, covers: t.url, wholeHost: own.rule.label != nil), let m = match(t.url) else { return false }
                return m.project == own.project && m.rule.label == own.rule.label
            })
        }
        guard let has else { return nil }
        if let r = refusedDuplicate, r.key == key, Date().timeIntervalSince(r.at) < 6 { return nil }
        refusedDuplicate = (key, Date())
        return has
    }

    /// Shows the tab that has the page already and says so. Returns it.
    private func showDuplicate(_ tab: Tab) -> Tab {
        reveal(tab)
        flash("already open: switched to its tab (open it again for a second one)")
        return tab
    }

    /// Closes the extra tabs of pages that are open more than once. Of each page the tab on
    /// screen stays, else a live one, else the one used last. `scope` "ws" looks at all
    /// workspaces together; there a tab of the workspace on screen stays before a live one elsewhere.
    private func closeDuplicates(_ scope: String = "") {
        let scope = scope.trimmingCharacters(in: .whitespaces).lowercased()
        guard scope.isEmpty || scope == "ws" else { flash(":dedupe takes ws for all workspaces, or nothing"); return }
        // Without `ws` the workspace on screen only: another workspace may have the same page on purpose.
        var pool = tabs
        if scope == "ws" {
            // A workspace kept out of the tab search is kept out of this as well.
            for (i, w) in workspaces.enumerated() where i != workspaceIndex && !w.hidden { pool += w.tabs }
        }
        let here = Set(tabs.map { ObjectIdentifier($0) })
        var byPage: [String: [Tab]] = [:]
        for t in pool { if let k = pageKey(t.url) { byPage[k, default: []].append(t) } }
        var count = 0
        for group in byPage.values where group.count > 1 {
            func rank(_ t: Tab) -> Int {
                t === current ? 4 : isVisible(t) ? 3 : here.contains(ObjectIdentifier(t)) ? 2 : t.webView != nil ? 1 : 0
            }
            let keep = group.max { (rank($0), $0.lastUsed) < (rank($1), $1.lastUsed) }
            for t in group where t !== keep { close(t); count += 1 }
        }
        let none = scope == "ws" && workspaces.count > 1 ? "no page is open twice in the workspaces" : "no page is open twice"
        flash(count == 0 ? none : count == 1 ? "closed 1 duplicate tab; X brings it back" : "closed \(count) duplicate tabs; X brings them back")
    }

    private func newTab(url: String, title: String? = nil) -> Tab {
        // A once-only site that is open already: its tab, not a second one.
        if let has = singleTab(for: url) { return showSingle(has) }
        if let has = duplicate(of: url) { return showDuplicate(has) }
        let tab = Tab(url: url, title: title ?? url)
        // Until it is shown; a tab selected straight away never shows as unseen, as the sidebar is
        // redrawn only after this turn.
        tab.unseen = true
        if let cur = current, let i = tabs.firstIndex(where: { $0 === cur }) {
            tabs.insert(tab, at: i + 1)
        } else {
            tabs.append(tab)
        }
        extensions { $0.opened(tab) }
        refresh()
        return tab
    }

    /// A link opened behind the current tab (Cmd+click, a hint). Its group decides where it is
    /// listed, which can be far from this tab; the status line says which group that is.
    private func openBehind(_ url: String) {
        let tab = newTab(url: url)
        guard tab.unseen else { return }
        let group = groupName(tab)
        flash(current.map { groupName($0) } == group ? "opened behind, in this group" : "opened behind, in " + group)
    }

    private func makeWebView(_ configuration: WKWebViewConfiguration) -> WKWebView {
        let wv = LeanWebView(frame: container.bounds, configuration: configuration)
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.allowsBackForwardNavigationGestures = true
        wv.allowsMagnification = true
        wv.underPageBackgroundColor = theme.background
        wv.pageZoom = CGFloat(config.pageZoom)
        // Frame layout, not constraints: docked developer tools work by WebKit resizing this view,
        // and constraints would resize it straight back (the view then flickers between both sizes).
        wv.autoresizingMask = [.width, .height]
        if #available(macOS 13.3, *) { wv.isInspectable = true }
        return wv
    }

    private func attach(_ wv: WKWebView, to tab: Tab) {
        tab.webView = wv
        tab.observers = [
            wv.observe(\.title) { [weak self, weak tab] view, _ in
                guard let tab else { return }
                if let t = view.title, !t.isEmpty { tab.title = t }
                self?.extensions { $0.changed(tab) }
                self?.refresh()
            },
            wv.observe(\.url) { [weak self, weak tab] view, _ in
                guard let self, let tab else { return }
                if let u = view.url?.absoluteString { tab.took(u) }
                self.updateKeepAlive(tab)
                self.applyZoom(tab)
                self.updateJira(tab, force: false)
                self.extensions { $0.changed(tab) }
                self.refresh()
            },
            wv.observe(\.isLoading) { [weak self, weak tab] _, _ in
                guard let self, let tab else { return }
                if tab === self.current { self.updateProgress() }
                self.refresh()
            },
            wv.observe(\.estimatedProgress) { [weak self, weak tab] _, _ in
                // Only moves the bar; no sidebar reload per progress step.
                if let self, let tab, tab === self.current { self.updateProgress() }
            },
            wv.observe(\.fullscreenState) { [weak self, weak tab] view, _ in
                // Not from within WebKit's own change of state.
                DispatchQueue.main.async {
                    guard let self, let tab, tab.webView === view else { return }
                    switch view.fullscreenState {
                    case .inFullscreen where !self.isVisible(tab) && self.settling[ObjectIdentifier(view)] == nil:
                        // Asked for just before the tab was left: not over the tab on screen now.
                        self.settleAfterFullscreen(view, leave: true)
                    case .notInFullscreen: self.tidyAfterFullscreen(view)
                    default: break
                    }
                }
            }
        ]
    }

    private func wake(_ tab: Tab) {
        var configuration = webConfig
        extensions { if let c = $0.configuration(for: tab.url) { configuration = c } }
        let wv = makeWebView(configuration)
        attach(wv, to: tab)
        if let state = tab.interactionState {
            wv.interactionState = state
            tab.interactionState = nil
        } else if let u = URL(string: tab.url) {
            wv.load(URLRequest(url: u))
        }
    }

    /// WebKit suspends the page process of a web view that is not visible for four minutes (and
    /// takes no setting for it): its scripts stop, so a chat gets no messages and a dashboard no
    /// updates until the tab is shown again and catches up, which looks as if it reloaded. A web
    /// view counts as visible while it is in the window, whatever covers it. So the off-screen web
    /// views of `keepAlive` tabs wait in `parking`, an invisible view behind the page that lets
    /// clicks through, and their pages run on as in a background tab of other browsers. They also
    /// keep running while the window is covered by other windows (not when it is minimized).
    /// Called after every change of what is on screen, on a new address and on config load.
    private func updateKeepAlive(_ tab: Tab) {
        guard let wv = tab.webView else { return }
        let keep = config.keepsAlive(tab.url)
        if keep != tab.keptAlive {
            tab.keptAlive = keep
            // Private: WebKit otherwise treats every page of a covered window as hidden.
            let sel = Selector(("_setWindowOcclusionDetectionEnabled:"))
            if wv.responds(to: sel) {
                typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
                unsafeBitCast(wv.method(for: sel), to: Setter.self)(wv, sel, !keep)
            }
        }
        if keep, wv.superview == nil {
            wv.frame = parking.bounds
            parking.addSubview(wv)
        } else if !keep, wv.superview === parking {
            wv.removeFromSuperview()
        }
    }

    /// `updateKeepAlive` for every live tab: a web view that just went off screen goes to `parking`.
    private func parkKeptAlive() {
        for t in allTabs where t.webView != nil { updateKeepAlive(t) }
    }

    /// Drops the tab's web view and its page process; the tab loads again when it is shown. `why`
    /// goes into the messages (g<) for a tab that is put to sleep without being asked to.
    private func suspend(_ tab: Tab, why: String? = nil) {
        guard let wv = tab.webView else { return }
        if let why { log(displayTitle(tab) + ": suspended, " + why + "; reloads when shown") }
        // The state of the error page is worth nothing; without it, waking loads the address again.
        tab.interactionState = tab.failedURL == nil ? wv.interactionState : nil
        if let u = wv.url?.absoluteString { tab.took(u) }
        tab.observers = []
        drop(wv, hangs: tab.unresponsive)
        tab.webView = nil
        tab.keptAlive = nil
        tab.waitingSince = nil
        tab.unresponsive = false
        tab.playing = [:]
        tab.videos = [:]
        tab.resumable = []
        tab.pausedUnseen = false
    }

    /// Whether `extensionsOff` keeps extensions out of this address.
    private func extensionsOff(_ url: String) -> Bool {
        if config.extensionsOff.isEmpty { return false }
        let project = placement(url).name
        let marks = environments(url).map { $0.name.lowercased() }
        return config.extensionsOff.contains { entry in
            let e = entry.trimmingCharacters(in: .whitespaces).lowercased()
            if e == "projects" { return project != "Other" }
            return e == project.lowercased() && project != "Other" || marks.contains(e) || Config.site(e, covers: url)
        }
    }

    /// Whether two addresses show the same video: same site and path, and the same `v` where
    /// there is one. The rest of the query is ignored; YouTube adds and drops parameters while
    /// it loads (a mix reloads itself once with `themeRefresh=1`). The length is compared too.
    private func sameMedia(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        guard let x = URLComponents(string: a), let y = URLComponents(string: b),
              x.host == y.host, x.path == y.path else { return false }
        func video(_ c: URLComponents) -> String? { c.queryItems?.first { $0.name == "v" }?.value }
        return video(x) == video(y)
    }

    /// Tabs that play something with sound, the one that started last first.
    private var playingTabs: [Tab] {
        allTabs.filter { !$0.playing.isEmpty }.sorted { $0.playingSince > $1.playingSince }
    }

    /// Pauses every playing tab, or starts again what this last paused.
    /// Tabs WebKit itself says are playing, as `done` gets them. Catches the players the page
    /// script does not see (a video inside a player's shadow root, as on joyn.at). Asked only
    /// when gm or gM is pressed, never in the background.
    private func playingByWebKit(_ done: @escaping ([Tab]) -> Void) {
        let live = allTabs.filter { $0.webView != nil && !$0.unresponsive }
        var found: [Tab] = []
        var left = live.count
        guard left > 0 else { done([]); return }
        func answered(_ t: Tab, _ yes: Bool) {
            guard left > 0 else { return }
            if yes { found.append(t) }
            left -= 1
            if left == 0 { done(found) }
        }
        // A page that hangs never answers; the others do not wait for it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            if left > 0 { left = 0; done(found) }
        }
        for t in live {
            t.webView?.requestMediaPlaybackState { state in
                guard state == .playing, t.playing.isEmpty, let web = t.webView else {
                    answered(t, state == .playing); return
                }
                // WebKit also counts muted loops (GIFs on WhatsApp) as playing: the page says
                // whether anything there has sound. Without an answer, WebKit's word holds.
                web.evaluateJavaScript("window.__leanMedia ? window.__leanMedia.audible() : true",
                                       in: nil, in: .defaultClient) { result in
                    if case .success(let v) = result, let audible = v as? Bool { answered(t, audible) }
                    else { answered(t, true) }
                }
            }
        }
    }

    private func playPause() {
        playingByWebKit { [weak self] native in
            guard let self else { return }
            let known = self.playingTabs
            let now = known + native.filter { n in !known.contains { $0 === n } }
            if !now.isEmpty {
                for t in now {
                    t.resumable = Array(t.playing.values)
                    if t.resumable.isEmpty {
                        // Seen by WebKit only: the page script looks for it once more, so it can
                        // start it again later; WebKit pauses whatever else plays.
                        t.pausedUnseen = true
                        t.webView?.evaluateJavaScript("window.__leanMedia && window.__leanMedia.pauseDeep()", in: nil, in: .defaultClient) { _ in }
                    }
                    t.webView?.pauseAllMediaPlayback(completionHandler: nil)
                }
                self.flash("⏸ Paused: " + self.tabNames(now) + "   gm plays again")
                self.refresh()
                return
            }
            let paused = self.allTabs.filter { (!$0.resumable.isEmpty || $0.pausedUnseen) && $0.webView != nil }
            guard !paused.isEmpty else { self.flash("Nothing is playing"); return }
            for t in paused {
                for frame in t.resumable {
                    t.webView?.evaluateJavaScript("window.__leanMedia && window.__leanMedia.resume()", in: frame, in: .defaultClient) { _ in }
                }
                if t.pausedUnseen {
                    t.webView?.evaluateJavaScript("window.__leanMedia && window.__leanMedia.resume()", in: nil, in: .defaultClient) { _ in }
                }
                t.resumable = []
                t.pausedUnseen = false
            }
            self.flash("▶ Playing: " + self.tabNames(paused))
            self.refresh()
        }
    }

    // MARK: list of tabs with media

    /// The tabs of the list on screen (gP), in its order; nil while it is not on screen.
    private var mediaChoices: [Tab]?

    /// gP: the tabs that play, that gm paused, or that have a video, the playing ones first.
    /// Return starts or stops the selected one and the list stays open; Shift+Return goes to its
    /// tab; Esc closes it.
    private func mediaPalette() {
        playingByWebKit { [weak self] native in
            guard let self else { return }
            let playing = Set((self.playingTabs + native).map { ObjectIdentifier($0) })
            func state(_ t: Tab) -> Int {
                if playing.contains(ObjectIdentifier(t)) { return 0 }
                if !t.resumable.isEmpty || t.pausedUnseen { return 1 }
                return 2
            }
            let list = self.openTabs.filter { t in t.webView != nil && (state(t) < 2 || !t.videos.isEmpty) }
                .sorted { (state($0), $1.lastUsed) < (state($1), $0.lastUsed) }
            if list.isEmpty {
                if self.mediaChoices != nil { self.palette.close() }
                self.flash("No tab plays or has a video")
                return
            }
            let items = list.enumerated().map { i, t -> PaletteItem in
                let s = state(t)
                var item = PaletteItem(title: self.tabNames([t]), detail: s == 0 ? "playing" : s == 1 ? "paused by gm" : "not playing",
                                       color: s == 0 ? self.theme.accent : self.theme.dim, target: .pick(i))
                item.sign = s == 0 ? "♪" : s == 1 ? "⏸" : "○"
                return item
            }
            if self.mediaChoices != nil, self.palette.isOpen {
                self.mediaChoices = list
                // The selected row stays where it was.
                self.palette.replaceSource(items)
                return
            }
            self.pickingDownloads = false
            self.pickingMessages = false
            self.pickingClosed = false
            self.palette.onFilter = nil
            self.palette.onType = nil
            self.palette.show(source: items, text: "", placeholder: "Audio and video   ⏎ start or stop  ⇧⏎ go to tab  Esc close",
                              inputFirst: false, input: false)
            self.mediaChoices = list
        }
    }

    /// Starts or stops one tab, as gm does for all of them.
    private func toggleMedia(_ t: Tab) {
        guard let web = t.webView else { return }
        web.requestMediaPlaybackState { [weak self] st in
            guard let self else { return }
            if !t.playing.isEmpty || st == .playing {
                t.resumable = Array(t.playing.values)
                if t.resumable.isEmpty {
                    t.pausedUnseen = true
                    web.evaluateJavaScript("window.__leanMedia && window.__leanMedia.pauseDeep()", in: nil, in: .defaultClient) { _ in }
                }
                web.pauseAllMediaPlayback(completionHandler: nil)
                self.flash("⏸ Paused: " + self.tabNames([t]))
            } else if !t.resumable.isEmpty || t.pausedUnseen {
                for frame in t.resumable {
                    web.evaluateJavaScript("window.__leanMedia && window.__leanMedia.resume()", in: frame, in: .defaultClient) { _ in }
                }
                if t.pausedUnseen {
                    web.evaluateJavaScript("window.__leanMedia && window.__leanMedia.resume()", in: nil, in: .defaultClient) { _ in }
                }
                t.resumable = []
                t.pausedUnseen = false
                self.flash("▶ Playing: " + self.tabNames([t]))
            } else if let frame = t.videos.values.first {
                web.evaluateJavaScript("window.__leanMedia ? window.__leanMedia.toggle() : ''", in: frame, in: .defaultClient) { _ in }
                self.flash("▶ Playing: " + self.tabNames([t]))
            }
            self.refresh()
        }
    }

    /// Titles of the tabs that gm started or stopped, each with its workspace if it is not the
    /// one on screen, so the status line says which tab it was.
    private func tabNames(_ list: [Tab]) -> String {
        func name(_ t: Tab) -> String {
            let title = displayTitle(t)
            let short = title.count > 40 ? String(title.prefix(39)) + "…" : title
            if tabs.contains(where: { $0 === t }) { return short }
            let ws = workspaces.first { $0.tabs.contains { $0 === t } }?.name
            return short + (ws.map { " [" + $0 + "]" } ?? "")
        }
        let names = list.prefix(3).map(name).joined(separator: ", ")
        return list.count > 3 ? names + " and \(list.count - 3) more" : names
    }

    /// Space: plays or pauses the video of the page in front. A page that never reported a video
    /// (or whose frames find nothing to play) gets the tab search instead, without waiting for it.
    private func playPauseHere() {
        guard let tab = current, let web = tab.webView else { run(.tabSearch); return }
        // Frames that play something first, so Space stops them before it starts anything.
        var frames = Array(tab.playing.values)
        frames += tab.videos.filter { tab.playing[$0.key] == nil }.map(\.value)
        guard !frames.isEmpty else { run(.tabSearch); return }
        func next(_ i: Int) {
            guard i < frames.count else { run(.tabSearch); return }
            web.evaluateJavaScript("window.__leanMedia ? window.__leanMedia.toggle() : ''", in: frames[i], in: .defaultClient) { result in
                if case .success(let did as String) = result, !did.isEmpty { return }
                next(i + 1)
            }
        }
        next(0)
    }

    /// gv: leaves fullscreen, or shows the main video of the page in fullscreen. The page itself
    /// first (it also sees a frame in fullscreen), then the frames that play or have a video.
    private func fullscreenVideo() {
        guard let tab = current, let web = tab.webView else { return }
        var frames: [WKFrameInfo?] = [nil]
        frames += Array(tab.playing.values) + tab.videos.filter { tab.playing[$0.key] == nil }.map(\.value)
        func next(_ i: Int) {
            guard i < frames.count else { flash("No video on this page"); return }
            web.evaluateJavaScript("window.__leanMedia ? window.__leanMedia.fullscreen() : ''", in: frames[i], in: .defaultClient) { result in
                if case .success(let did as String) = result, !did.isEmpty { return }
                next(i + 1)
            }
        }
        next(0)
    }

    /// Shows the tab that is playing (not the one in front), or the one `playPause` stopped.
    private func goToPlaying() {
        playingByWebKit { [weak self] native in
            guard let self else { return }
            let playing = self.playingTabs + native.filter { n in !self.playingTabs.contains { $0 === n } }
            let target = playing.first { $0 !== self.current }
                ?? self.allTabs.first { (!$0.resumable.isEmpty || $0.pausedUnseen) && $0 !== self.current }
            guard let target else { self.flash(playing.isEmpty ? "Nothing is playing" : "This tab is the one playing"); return }
            self.reveal(target)
        }
    }

    /// Keeps at most `liveTabs` web views; the least recently used ones are suspended.
    private func enforceLimit() {
        // A tab that is playing stays alive, even over the limit: suspending it would stop the music.
        // So does one that `playPause` stopped, or it could not start again, and the sites in `keepAlive`.
        var live = allTabs.filter { $0.webView != nil && !isVisible($0) && $0.playing.isEmpty && $0.resumable.isEmpty && !$0.pausedUnseen && !config.keepsAlive($0.url) }.sorted { $0.lastUsed < $1.lastUsed }
        while live.count + panes.count > config.liveTabs, !live.isEmpty {
            suspend(live.removeFirst(), why: "more than \(config.liveTabs) live tabs (liveTabs)")
        }
    }

    private func select(_ tab: Tab) {
        // Showing a tab (sidebar, tab search, Ctrl+Tab) leaves the overview, unless Lean only
        // replaces a tab that was closed or switches the workspace under it.
        if overviewOpen, !keepOverview { closeOverview() }
        // The marks of a search stay with the page they were made on; another tab takes them off.
        if !findQuery.isEmpty, let old = current, old !== tab, let wv = old.webView {
            wv.evaluateJavaScript(Browser.selectable(false) + Browser.marks(nil), in: nil, in: .defaultClient) { _ in }
        }
        hideFind()
        if message?.hasPrefix("page not responding") == true { message = nil }
        if tab.unresponsive { message = "page not responding: gX or Cmd+Shift+R restarts it" }
        // A tab that is already on screen in another pane gets the focus there; a web view can only
        // be in one place.
        if let shown = panes.first(where: { $0.tab === tab }) { focused = shown }
        let previous = current
        current = tab
        if previous !== tab {
            lastTab = previous
            extensions { $0.activated(tab, previous: previous) }
        }
        tab.lastUsed = Date()
        tab.shown = Date()
        show(tab, in: focused)
        markFocusedPane()
        enforceLimit()
        parkKeptAlive()
        insertForced = false
        mode = .normal
        keys.reset()
        focusPage()
        js("window.__leanReport && window.__leanReport()")
        updateJira(tab, force: true)
        updateAccent()
        updateProgress()
        refresh()
    }

    /// Loading bar on top of the page for the current tab.
    private func updateProgress() {
        guard let wv = current?.webView, wv.isLoading else {
            progress.isHidden = true
            return
        }
        progressWidth.constant = container.bounds.width * CGFloat(max(0.06, wv.estimatedProgress))
        progress.isHidden = false
    }

    /// The last messages of the status line, oldest first, for `messages`.
    private var messageLog: [(at: Date, text: String)] = []
    private var pickingMessages = false

    /// Puts a note into the list of `messages` (g<) without showing it: for what happens to tabs
    /// in the background, which would cover the status line of the tab on screen.
    private func log(_ text: String) {
        messageLog.append((Date(), text))
        if messageLog.count > 100 { messageLog.removeFirst() }
    }

    /// Shows a short note in the status line for two seconds.
    private func flash(_ text: String) {
        log(text)
        message = text
        updateStatus()
        flashTimer?.invalidate()
        flashTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: false) { [weak self] _ in
            if self?.message == text { self?.message = nil; self?.updateStatus() }
        }
    }

    private func focusPage() {
        // An open tab search or address field keeps the cursor, whatever happens behind it.
        if palette.isOpen { palette.takeFocus(); return }
        if overviewOpen { overview.takeFocus(); return }
        if let wv = current?.webView { window.makeFirstResponder(wv) }
        if !note.isHidden { note.updateLabel() }
    }

    // MARK: notepad

    /// Shows the notepad and gives it the keys. From there Esc returns to the page and q closes it.
    private func showNote() {
        note.isHidden = false
        noteWidth.constant = CGFloat(max(200, config.noteWidth))
        note.focus()
    }

    private func leaveNote(close: Bool) {
        if close {
            note.flush()
            note.isHidden = true
            noteWidth.constant = 0
        }
        setMode(.normal)
        focusPage()
    }

    private func close(_ tab: Tab) {
        // The tab shown in place of a closed one does not end the overview.
        let kept = keepOverview
        keepOverview = true
        defer { keepOverview = kept }
        guard let i = tabs.firstIndex(where: { $0 === tab }) else {
            // A tab of a workspace that is not on screen (closed by an extension or over MCP).
            guard let w = workspaces.indices.first(where: { $0 != workspaceIndex && workspaces[$0].tabs.contains { $0 === tab } }) else { return }
            extensions { $0.closed(tab) }
            remember(tab)
            tab.observers = []
            if let wv = tab.webView { drop(wv, hangs: tab.unresponsive) }
            tab.webView = nil
            takeOut(tab, ofWorkspace: w)
            scheduleSave()
            return
        }
        extensions { $0.closed(tab) }
        remember(tab)
        // A tab shown in another pane takes that pane with it.
        if let pane = panes.first(where: { $0.tab === tab }), pane !== focused { closePane(pane) }
        let next = neighbour(of: tab)
        tab.observers = []
        if let wv = tab.webView { drop(wv, hangs: tab.unresponsive) }
        tab.webView = nil
        tabs.remove(at: i)
        if tab === current {
            current = nil
            focused.tab = nil
            if next == nil, panes.count > 1 {
                closePane(focused)
            } else {
                select(next ?? newTab(url: config.homepage))
            }
        } else {
            refresh()
        }
    }

    /// Puts a tab that is being closed on the list for `restoreTab`.
    private func remember(_ tab: Tab) {
        closed.append((sessionTab(tab), tab.failedURL == nil ? (tab.webView?.interactionState ?? tab.interactionState) : nil))
        if closed.count > config.closedTabs { closed.removeFirst(closed.count - config.closedTabs) }
    }

    /// The tab to show when `tab` leaves the sidebar: the one the user was on before it, else
    /// the neighbour below, else above; tabs on screen in other panes are skipped.
    private func neighbour(of tab: Tab) -> Tab? {
        let order = groups.flatMap { $0 }
        guard let o = order.firstIndex(where: { $0 === tab }) else { return nil }
        let candidates = (Array(order[(o + 1)...]) + order[..<o].reversed())
            .filter { t in tabs.contains { $0 === t } && !panes.contains { $0.tab === t } }
        let before = candidates.filter { $0.shown > .distantPast }.max { $0.shown < $1.shown }
        return before ?? candidates.first
    }

    private func step(_ delta: Int) {
        // Only tabs visible in the sidebar; folded groups are skipped.
        // Tabs on screen in other panes are skipped too: selecting one would move the focus to its
        // pane, and the next step would then change that pane instead of this one.
        let order: [Tab] = rows.compactMap { if case .tab(let t) = $0 { return t } else { return nil } }
            .filter { t in t === current || !panes.contains { $0 !== focused && $0.tab === t } }
        // A filter may leave the current tab out of the list: then the first or last match.
        guard let i = order.firstIndex(where: { $0 === current }) else {
            if let t = delta > 0 ? order.first : order.last { select(t) }
            return
        }
        guard order.count > 1 else { return }
        select(order[(i + delta + order.count) % order.count])
    }

    /// The kind a tab is listed with inside its group: the one it was put next to by hand, else
    /// the one of its address.
    private func kind(of tab: Tab, at url: String? = nil) -> String { tab.kind ?? placement(url ?? tab.url).kind }

    /// The address the sidebar lists a tab by: while its page loads, the one it had before, so
    /// a tab does not move about on the way through redirects and sign-in pages.
    private func listedURL(_ tab: Tab) -> String {
        if tab.webView?.isLoading != true || tab.listedURL == nil { tab.listedURL = tab.url }
        return tab.listedURL ?? tab.url
    }

    /// A tab placed by hand next to `near` stays with that tab's kind, so sorting one kind
    /// together (`clusterTabs`) does not move it away again.
    private func keepPlace(_ tab: Tab, near: Tab?) {
        guard let near, near !== tab else { return }
        let wanted = kind(of: near)
        tab.kind = wanted == placement(tab.url).kind ? nil : wanted
    }

    /// Swaps the current tab with its neighbour inside its sidebar group.
    private func moveCurrent(_ delta: Int) {
        guard let cur = current, let group = groups.first(where: { $0.contains { $0 === cur } }),
              let g = group.firstIndex(where: { $0 === cur }), group.indices.contains(g + delta),
              let a = tabs.firstIndex(where: { $0 === cur }),
              let b = tabs.firstIndex(where: { $0 === group[g + delta] }) else { return }
        keepPlace(cur, near: group[g + delta])
        tabs.swapAt(a, b)
        refresh()
    }

    // MARK: drag and drop in the sidebar

    private static let tabDragType = NSPasteboard.PasteboardType("local.lean.tab")
    private weak var draggedTab: Tab?
    /// The group whose header is being dragged.
    private var draggedGroup: String?

    /// The names of the groups in the sidebar, top to bottom, each with the row of its header.
    private var headerRows: [(name: String, row: Int)] {
        rows.enumerated().compactMap { i, r in if case .header(let name, _, _, _) = r { return (name, i) } else { return nil } }
    }

    /// Puts `group` in front of the group `before` (nil: at the end) and keeps that order.
    private func moveGroup(_ group: String, before: String?) {
        var order = headerRows.map { $0.name }
        guard group != before, let from = order.firstIndex(of: group) else { return }
        order.remove(at: from)
        order.insert(group, at: before.flatMap { order.firstIndex(of: $0) } ?? order.count)
        // Groups without a tab at the moment keep their place among the others.
        groupOrder = mergedOrder(order)
        refresh()
    }

    /// `order` (the groups on screen) with the moved groups that have no tab right now put back
    /// behind the neighbour they had.
    private func mergedOrder(_ order: [String]) -> [String] {
        var out = order
        for (i, name) in groupOrder.enumerated() where !out.contains(name) {
            let before = groupOrder[..<i].last { out.contains($0) }
            out.insert(name, at: before.flatMap { out.firstIndex(of: $0) }.map { $0 + 1 } ?? 0)
        }
        return out
    }

    /// Moves the group of the current tab one place up (-1) or down (1).
    private func moveCurrentGroup(_ delta: Int) {
        let names = headerRows.map { $0.name }
        guard let cur = current, let i = names.firstIndex(of: placement(of: cur).name), names.indices.contains(i + delta) else { return }
        // Down: in front of the group after the next one.
        let before = delta < 0 ? names[i - 1] : (i + 2 < names.count ? names[i + 2] : nil)
        moveGroup(names[i], before: before)
    }

    /// Where a dragged group would land for a drop at `row`: in front of this group (nil: at the
    /// end), with the row the drop line belongs on.
    private func groupDrop(_ row: Int) -> (before: String?, line: Int) {
        // Dropped inside a group's upper half of rows it lands before that group, else after it.
        let heads = headerRows
        for (i, h) in heads.enumerated() {
            let end = i + 1 < heads.count ? heads[i + 1].row : rows.count
            if row <= h.row + (end - h.row) / 2 { return (h.name, h.row) }
        }
        return (nil, rows.count)
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard row < rows.count else { return nil }
        draggedTab = nil
        draggedGroup = nil
        switch rows[row] {
        case .tab(let tab): draggedTab = tab
        case .header(let name, _, _, _): draggedGroup = name
        }
        let item = NSPasteboardItem()
        item.setString("tab", forType: Browser.tabDragType)
        return item
    }

    /// Where a drop would put the dragged tab: the group, and the tab to insert before (nil: at the
    /// end of that group, after `last`). `row` with `onHeader` is a drop on a group's header.
    private func dropTarget(_ row: Int, onHeader: Bool) -> (group: String, before: Tab?, last: Tab?)? {
        guard draggedTab != nil, row >= 0, row <= rows.count else { return nil }
        func header(_ i: Int) -> String? { if case .header(let name, _, _, _) = rows[i] { return name } else { return nil } }
        // The group is the header on the row or the nearest one above the insertion point.
        var h = onHeader ? row : row - 1
        while h >= 0, h < rows.count, header(h) == nil { h -= 1 }
        guard h >= 0, h < rows.count, let group = header(h) else { return nil }
        var end = h + 1
        while end < rows.count, header(end) == nil { end += 1 }
        var last: Tab?
        if end - 1 > h, case .tab(let t) = rows[end - 1] { last = t }
        if !onHeader, row < end, case .tab(let t) = rows[row] { return (group, t, last) }
        return (group, nil, last)
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        if let group = draggedGroup {
            let target = groupDrop(row)
            tableView.setDropRow(target.line, dropOperation: .above)
            return target.before == group ? [] : .move
        }
        if op == .on {
            // On a header: into that group. On a tab: treat as "before that tab".
            if row < rows.count, case .header = rows[row] { return dropTarget(row, onHeader: true) != nil ? .move : [] }
            tableView.setDropRow(row, dropOperation: .above)
        }
        return dropTarget(row, onHeader: false) != nil ? .move : []
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation op: NSTableView.DropOperation) -> Bool {
        if let group = draggedGroup {
            draggedGroup = nil
            moveGroup(group, before: groupDrop(row).before)
            return true
        }
        guard let tab = draggedTab, let target = dropTarget(row, onHeader: op == .on), target.before !== tab,
              let from = tabs.firstIndex(where: { $0 === tab }) else { return false }
        // Dropped into another group, the tab stays there whatever its address; dropped back into the
        // group its address belongs to, it follows the address again.
        tab.group = target.group == placement(tab.url).name ? nil : target.group
        keepPlace(tab, near: target.before ?? target.last)
        tabs.remove(at: from)
        if let before = target.before, let i = tabs.firstIndex(where: { $0 === before }) {
            tabs.insert(tab, at: i)
        } else if let last = target.last, last !== tab, let i = tabs.firstIndex(where: { $0 === last }) {
            tabs.insert(tab, at: i + 1)
        } else {
            tabs.insert(tab, at: min(from, tabs.count))
        }
        refresh()
        return true
    }

    private func stepProject(_ delta: Int) {
        guard groups.count > 1,
              let g = groups.firstIndex(where: { $0.contains { $0 === current } }) else { return }
        let target = groups[(g + delta + groups.count) % groups.count]
        // Prefer the most recently used tab of that project.
        if let tab = target.max(by: { $0.lastUsed < $1.lastUsed }) { select(tab) }
    }

    private func navigate(_ tab: Tab, to url: String) {
        if let has = singleTab(for: url, except: tab) { _ = showSingle(has); return }
        if let has = duplicate(of: url, except: tab) { _ = showDuplicate(has); return }
        tab.failedURL = nil
        if tab.webView != nil, isExtensionPage(url) != isExtensionPage(tab.url) {
            // An extension's pages load only in a web view made with its configuration.
            suspend(tab)
            tab.url = url
            tab.interactionState = nil
            if tab === current { select(tab) } else if let pane = panes.first(where: { $0.tab === tab }) { show(tab, in: pane) }
            return
        }
        tab.url = url
        tab.interactionState = nil
        if let wv = tab.webView, let u = URL(string: url) {
            wv.load(URLRequest(url: u))
        }
    }

    /// Turns typed text into a URL: full URL, bare host, or a search.
    private func resolve(_ text: String) -> String { config.address(for: text) }

    // MARK: projects and sidebar

    private func match(_ url: String) -> (project: Int, rule: Rule)? {
        for (i, p) in config.projects.enumerated() {
            for r in p.rules where !r.pattern.isEmpty && url.contains(r.pattern) { return (i, r) }
        }
        return nil
    }

    /// Sidebar group of a URL. `order` sorts the groups: config projects first, then groups made
    /// from Jira issue keys, then "Other".
    private struct Placement {
        var name: String
        var color: NSColor
        var order: Int
        /// Indexes into `config.environments`: at most one per axis, in config order.
        var envs: [Int] = []
        /// Label of the matching rule, shown in front of the title.
        var label: String?
        /// Kind of tab inside its group: "jira" for an issue, else the rule's label or the host.
        /// Tabs of one kind are listed together.
        var kind = ""
    }

    /// Marks of a tab's host: LOCAL, TEST, PROD, SHOP or whatever the config defines.
    private func environments(_ url: String) -> [Environment] {
        placement(url).envs.compactMap { $0 < config.environments.count ? config.environments[$0] : nil }
    }

    /// The marks as text to put in front of a title or address, or nil if there are none. `compact`
    /// draws an environment that has a symbol as that symbol, without a badge.
    private func marks(_ url: String, on background: NSColor, dimmed: Bool, lineFont: NSFont,
                       compact: Bool) -> NSAttributedString? {
        let list = environments(url)
        if list.isEmpty { return nil }
        let out = NSMutableAttributedString()
        // Symbols first, so badges line up directly in front of the title.
        let ordered = compact ? list.filter { $0.symbol?.isEmpty == false } + list.filter { $0.symbol?.isEmpty != false } : list
        for e in ordered {
            let color = NSColor(hex: e.color) ?? theme.accent
            if out.length > 0 { out.append(NSAttributedString(string: " ", attributes: [.font: lineFont])) }
            if compact, let symbol = e.symbol, !symbol.isEmpty {
                out.append(NSAttributedString(string: symbol, attributes: [
                    .foregroundColor: dimmed ? Theme.blend(color, background, 0.35) : color,
                    .font: NSFont.systemFont(ofSize: lineFont.pointSize, weight: .medium)]))
            } else {
                out.append(badge(e.name, color, on: background, dimmed: dimmed, lineFont: lineFont))
            }
        }
        return out
    }

    private func markNames(_ url: String) -> String { environments(url).map { $0.name }.joined(separator: " ") }

    private let paletteFont = NSFont.systemFont(ofSize: 13)

    /// Drawn badges by name, colours and size; cleared with the placements on config load.
    private var badges: [String: NSImage] = [:]

    /// A small rounded tag: the name in the environment's colour on a soft tint of it.
    private func badge(_ name: String, _ color: NSColor, on background: NSColor, dimmed: Bool,
                       lineFont: NSFont) -> NSAttributedString {
        let ink = dimmed ? Theme.blend(color, background, 0.35) : color
        let fill = Theme.blend(background, color, dimmed ? 0.14 : 0.24)
        let font = NSFont.systemFont(ofSize: max(8, lineFont.pointSize - 3.5), weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink, .kern: 0.6]
        let label = NSAttributedString(string: name.uppercased(), attributes: attrs)
        let textSize = label.size()
        let size = NSSize(width: ceil(textSize.width) + 10, height: ceil(lineFont.pointSize) + 3)
        let key = "\(name)|\(ink.hex)|\(fill.hex)|\(size.width)x\(size.height)"
        let image = badges[key] ?? {
            let img = NSImage(size: size, flipped: false) { rect in
                fill.setFill()
                NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
                label.draw(at: NSPoint(x: 5.3, y: (rect.height - textSize.height) / 2 + 0.5))
                return true
            }
            badges[key] = img
            return img
        }()
        let attachment = NSTextAttachment()
        attachment.image = image
        // Sits on the text line: lowered by the font's descender, centred on the letters.
        attachment.bounds = NSRect(x: 0, y: (lineFont.capHeight - size.height) / 2, width: size.width, height: size.height)
        return NSAttributedString(attachment: attachment)
    }

    private func environmentIndexes(_ url: String) -> [Int] {
        guard let c = URLComponents(string: url), var host = c.host?.lowercased() else { return [] }
        if let port = c.port { host += ":\(port)" }
        var taken: Set<String> = []
        var found: [Int] = []
        for (i, e) in config.environments.enumerated() {
            let axis = e.axis ?? "where"
            if taken.contains(axis) { continue }
            if e.patterns.contains(where: { !$0.isEmpty && host.contains($0.lowercased()) }) {
                taken.insert(axis)
                found.append(i)
            }
        }
        return found
    }

    /// Placements by URL, so the sidebar rebuild does not parse every URL again. Cleared on config load.
    private var placements: [String: Placement] = [:]

    private func placement(_ url: String) -> Placement {
        if let p = placements[url] { return p }
        var p = computePlacement(url)
        p.envs = environmentIndexes(url)
        p.label = match(url)?.rule.label
        p.kind = issueKey(url) != nil ? "jira" : (p.label ?? URLComponents(string: url)?.host ?? "")
        if placements.count > 2000 { placements.removeAll() }
        placements[url] = p
        return p
    }

    private func computePlacement(_ url: String) -> Placement {
        func project(_ i: Int) -> Placement {
            Placement(name: config.projects[i].name, color: NSColor(hex: config.projects[i].color) ?? Browser.otherColor, order: i)
        }
        // A Jira issue belongs to the project in its key: WEB-214 goes to WEB, not to Jira.
        if config.groupIssuesByProject, let key = issueKey(url), let dash = key.lastIndex(of: "-") {
            let name = String(key[..<dash])
            if let i = config.projects.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                return project(i)
            }
            return Placement(name: name, color: NSColor(hex: Grouping.autoColor(name)) ?? Browser.otherColor, order: config.projects.count)
        }
        if let m = match(url) { return project(m.project) }
        return Placement(name: "Other", color: Browser.otherColor, order: Int.max)
    }

    /// Group of a tab: the one it was dragged into, else the one its address belongs to.
    private func placement(of tab: Tab, at url: String? = nil) -> Placement {
        var p = placement(url ?? tab.url)
        guard let name = tab.group, name != p.name else { return p }
        if let i = config.projects.firstIndex(where: { $0.name == name }) {
            p.name = name
            p.color = NSColor(hex: config.projects[i].color) ?? Browser.otherColor
            p.order = i
        } else if name == "Other" {
            p.name = name
            p.color = Browser.otherColor
            p.order = Int.max
        } else {
            // A group that exists only through Jira issues, such as an unconfigured project key.
            p.name = name
            p.color = NSColor(hex: Grouping.autoColor(name)) ?? Browser.otherColor
            p.order = config.projects.count
        }
        return p
    }

    private func color(of tab: Tab) -> NSColor { placement(of: tab).color }

    private func displayTitle(_ tab: Tab) -> String {
        if let label = placement(tab.url).label, !label.isEmpty {
            return tab.title == tab.url ? label : label + " · " + tab.title
        }
        return tab.title
    }

    /// Coalesces sidebar, status line and session updates into one pass per run loop turn.
    private func refresh() {
        if refreshQueued { return }
        refreshQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshQueued = false
            self.rebuildRows()
            // A page that moved to another host may have gained or lost its frame.
            self.markFocusedPane()
            self.updateStatus()
            self.scheduleSave()
        }
    }

    /// Words of `:filter`; while not empty the sidebar lists only the tabs that pass.
    private var tabFilter = ""

    private func passesFilter(_ tab: Tab) -> Bool {
        let p = placement(of: tab)
        let text = [tab.title, tab.url, p.name, p.label ?? "", markNames(tab.url), tab.jiraStatus?.name ?? ""].joined(separator: " ")
        return Grouping.passes(filter: tabFilter, text: text, jiraStatus: tab.jiraStatus?.name,
                               jiraDone: tab.jiraStatus?.color.hex.lowercased() == "#22a06b",
                               many: manyTabs.contains(ObjectIdentifier(tab)))
    }

    /// The key tabs are counted by in the sidebar (×N): their kind and their environments.
    private func runKey(_ t: Tab) -> String? {
        Grouping.runKey(kind: kind(of: t, at: listedURL(t)), environments: environments(listedURL(t)).map(\.name))
    }

    /// For `:filter many`: the tabs that are one of several of one system in a row, found over
    /// all tabs, so a filter cannot make a run look shorter than it is.
    private var manyTabs: Set<ObjectIdentifier> = []

    private func findManyTabs() {
        manyTabs = []
        guard Grouping.asksMany(tabFilter) else { return }
        for g in groupedTabs({ _ in true }) {
            for (i, n) in Grouping.runs(g.tabs, key: runKey) {
                for t in g.tabs[i..<(i + n)] { manyTabs.insert(ObjectIdentifier(t)) }
            }
        }
    }

    /// `:filter words` lists only the matching tabs in the sidebar; without words it ends the filter.
    private func filterTabs(_ words: String) {
        tabFilter = words.trimmingCharacters(in: .whitespaces)
        updateStrip()
        refresh()
        if !tabFilter.isEmpty {
            findManyTabs()
            flash("\(tabs.filter { passesFilter($0) }.count) of \(tabs.count) tabs match; :filter or gF shows all again")
        }
    }

    /// Pages that are open in more than one tab; their rows carry a sign.
    private var twice: Set<String> = []
    /// The first tab of a run of tabs of one system, and how many the run has.
    private var runCounts: [ObjectIdentifier: Int] = [:]
    /// The tab the sidebar last scrolled to; it scrolls again only when another one is current.
    private weak var revealedTab: Tab?

    /// The sidebar's groups in their order, each with its tabs in sidebar order, for the tabs
    /// `include` lets through. The overview uses it without the sidebar's filter.
    private func groupedTabs(_ include: (Tab) -> Bool) -> [(place: Placement, tabs: [Tab])] {
        var lists: [String: [Tab]] = [:]
        var found: [Placement] = []
        for t in tabs where include(t) {
            let p = placement(of: t, at: listedURL(t))
            if lists[p.name] == nil { found.append(p) }
            lists[p.name, default: []].append(t)
        }
        found.sort { ($0.order, $0.name) < ($1.order, $1.name) }
        if !groupOrder.isEmpty {
            let order = Grouping.ordered(found.map { $0.name }, moved: groupOrder)
            found.sort { (order.firstIndex(of: $0.name) ?? 0) < (order.firstIndex(of: $1.name) ?? 0) }
        }
        if config.clusterTabs {
            // Inside a group, tabs of one kind (Jira issues, one system) stay together, and the
            // systems go local, test, live.
            for (name, list) in lists where list.count > 2 {
                lists[name] = Grouping.clustered(list, kind: { kind(of: $0, at: listedURL($0)) },
                                                 rank: { Grouping.environmentRank(environments(listedURL($0)).map(\.name)) })
            }
        }
        return found.map { ($0, lists[$0.name] ?? []) }
    }

    private func rebuildRows() {
        var seen: Set<String> = []
        twice = []
        for t in tabs { if let k = pageKey(t.url), !seen.insert(k).inserted { twice.insert(k) } }
        // With a filter, only the tabs that pass it are listed; the current one too only if it does.
        findManyTabs()
        let found = groupedTabs { tabFilter.isEmpty || passesFilter($0) }
        rows = []
        groups = []
        func add(_ name: String, _ color: NSColor, _ list: [Tab]) {
            let folded = collapsed.contains(name)
            rows.append(.header(name, color, list.count, folded))
            // A folded group still shows the current tab, and the tabs not looked at yet.
            rows.append(contentsOf: list.filter { !folded || $0 === current || $0.unseen }.map { Row.tab($0) })
            groups.append(list)
        }
        for g in found { add(g.place.name, g.place.color, g.tabs) }
        // Tabs of one system in a row (one label or host, one environment): the first says how many.
        runCounts = [:]
        for g in found {
            let list = g.tabs
            for (i, n) in Grouping.runs(list, key: runKey) { runCounts[ObjectIdentifier(list[i])] = n }
        }
        suppressSelection = true
        sidebar.reloadData()
        // One tooltip area per row, asked for its text when it is shown: a tooltip set on the
        // row's view could outlive the row and show the address of a tab that is not there any more.
        sidebar.removeAllToolTips()
        for r in rows.indices { if case .tab = rows[r] { sidebar.addToolTip(sidebar.rect(ofRow: r), owner: self, userData: nil) } }
        if let r = rows.firstIndex(where: { if case .tab(let t) = $0 { return t === current } else { return false } }) {
            sidebar.selectRowIndexes([r], byExtendingSelection: false)
            // Only for another tab: a redraw (a title, a load, a Jira status) would pull the list
            // back to the current tab while it is being scrolled.
            if current !== revealedTab {
                sidebar.scrollRowToVisible(r)
                revealedTab = current
            }
        }
        suppressSelection = false
        window.title = (current.map { displayTitle($0) } ?? "Lean") + "  ·  " + Config.version
        updateTitle()
        updateOverview()
    }

    // MARK: title bar

    private let titleLabel = TitleLabel(labelWithString: "")
    /// Icons of sites by host, kept until Lean quits; and the hosts already asked, found or not.
    private var favicons: [String: NSImage] = [:]
    private var faviconAsked: Set<String> = []

    private static func siteKey(_ url: String) -> String? {
        guard let c = URLComponents(string: url), c.scheme == "http" || c.scheme == "https", let host = c.host else { return nil }
        return host.lowercased() + (c.port.map { ":\($0)" } ?? "")
    }

    /// The title bar: the icon of the page on screen, if it is known, and the window's title.
    private func updateTitle() {
        let text = NSMutableAttributedString()
        let font = NSFont.titleBarFont(ofSize: 0)
        if let c = current, let key = Browser.siteKey(c.url) {
            if let icon = favicons[key] {
                let mark = NSTextAttachment()
                mark.image = icon
                // On the baseline of the text, a little below it, so it sits in the middle of the line.
                mark.bounds = NSRect(x: 0, y: font.descender + 1, width: 14, height: 14)
                text.append(NSAttributedString(attachment: mark))
                text.append(NSAttributedString(string: "  "))
            } else {
                askFavicon(c, key)
            }
        }
        text.append(NSAttributedString(string: window.title))
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        text.addAttributes([.font: font, .foregroundColor: NSColor.labelColor.withAlphaComponent(0.85), .paragraphStyle: para],
                           range: NSRange(location: 0, length: text.length))
        titleLabel.attributedStringValue = text
    }

    /// Asks the page for its icon, once per site and run. The page fetches it itself, so a site
    /// behind a sign-in gives its icon too and no other server is asked.
    private func askFavicon(_ tab: Tab, _ key: String) {
        guard let wv = tab.webView, !wv.isLoading, tab.failedURL == nil, !faviconAsked.contains(key) else { return }
        faviconAsked.insert(key)
        let script = """
        try {
            const links = Array.from(document.querySelectorAll('link[rel~="icon"], link[rel="shortcut icon"], link[rel="apple-touch-icon"]'));
            const href = (links.find(l => /icon/.test(l.rel) && !/apple/.test(l.rel)) || links[0] || {}).href || location.origin + "/favicon.ico";
            const r = await fetch(href, { credentials: "include" });
            if (!r.ok) { return ""; }
            const b = await r.blob();
            if (b.size === 0 || b.size > 300000) { return ""; }
            return await new Promise(done => { const f = new FileReader(); f.onload = () => done(String(f.result)); f.onerror = () => done(""); f.readAsDataURL(b); });
        } catch (e) { return ""; }
        """
        wv.callAsyncJavaScript(script, arguments: [:], in: nil, in: .defaultClient) { [weak self] result in
            guard let self, case .success(let value) = result, let text = value as? String,
                  let comma = text.firstIndex(of: ","), text.hasPrefix("data:"),
                  let data = Data(base64Encoded: String(text[text.index(after: comma)...])),
                  let image = NSImage(data: data), image.isValid, image.size.width > 0 else { return }
            self.favicons[key] = image
            if let c = self.current, Browser.siteKey(c.url) == key { self.updateTitle() }
        }
    }

    private func updateStatus() {
        let live = tabs.filter { $0.webView != nil }.count
        var parts: [String] = []
        if current?.webView?.isLoading ?? false { parts.append("loading") }
        if !keys.pending.isEmpty { parts.append(keys.pending) }
        parts.append("\(tabs.count) tabs, \(live) live")
        if !tabFilter.isEmpty { parts.append("filter: " + tabFilter) }
        if workspaces.count > 1, strip.isHidden { parts.append("[" + workspaces[workspaceIndex].name + "]") }
        // What plays out of sight, so the source of a sound is never a search.
        if let t = playingTabs.first(where: { !isVisible($0) }) {
            let title = displayTitle(t)
            parts.append("♪ " + (title.count > 40 ? String(title.prefix(39)) + "…" : title))
        }
        if overviewOpen, overviewClosing == nil {
            parts.append("overview · h j k l move · ⏎ open · x close · X close column · Tab group/status · / filter")
        }
        if let message { parts.append(message) }
        parts.append(current?.url ?? "")
        let head = "   " + parts.dropLast().joined(separator: "   ") + "   "
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingMiddle
        let font = status.font ?? NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        // The text colour of the tabs: the theme's dim colour was hard to read in the small font.
        let base: [NSAttributedString.Key: Any] = [.foregroundColor: theme.foreground, .font: font, .paragraphStyle: para]
        // The mode as a filled block, as Vim status lines show it: the colour tells the mode
        // from the corner of the eye.
        let fill = mode == .normal ? theme.insert : mode == .insert ? theme.accent : theme.hint
        let text = NSMutableAttributedString()
        // While the notepad has the keys it shows its own mode above its text; the page's mode
        // would only be a second, different "NORMAL" on screen, so the block is left out.
        if note.mode == nil {
            text.append(NSAttributedString(string: " \(mode.rawValue) ", attributes: [
                .foregroundColor: theme.background, .backgroundColor: fill, .paragraphStyle: para,
                .font: NSFont.monospacedSystemFont(ofSize: font.pointSize, weight: .bold)]))
        }
        text.append(NSAttributedString(string: head, attributes: base))
        // The kind of system in front of the address, as full badges.
        if let url = current?.url,
           let m = marks(url, on: theme.background, dimmed: false, lineFont: font, compact: false) {
            text.append(m)
            text.append(NSAttributedString(string: " ", attributes: base))
        }
        text.append(NSAttributedString(string: parts.last ?? "", attributes: base))
        status.attributedStringValue = text
    }

    /// The address of the tab under the mouse, for the sidebar's tooltip.
    @objc func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData: UnsafeMutableRawPointer?) -> String {
        let r = sidebar.row(at: point)
        if r >= 0, r < rows.count, case .tab(let tab) = rows[r] { return tab.url }
        return ""
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .header = rows[row] { return 26 }
        return 24
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .tab = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSTableCellView()
        let label = NSTextField(labelWithString: "")
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        let s = NSMutableAttributedString()
        switch rows[row] {
        case .header(let name, let color, let count, let folded):
            let text = (folded ? "▸ " : "▾ ") + name.uppercased() + (folded ? "  \(count)" : "")
            s.append(NSAttributedString(string: text, attributes: [
                .foregroundColor: color, .font: headerFont, .kern: 0.8]))
        case .tab(let tab):
            let live = tab.webView != nil
            let jira = live || config.jiraStatusWhenSuspended ? tab.jiraStatus : nil
            let look = jira.map { jiraLook($0) }
            let dot = look?.color ?? color(of: tab)
            let loading = tab.webView?.isLoading ?? false
            // Issues carry their own sign, so a finished one cannot be mistaken for a green project dot.
            let sign = tab.unresponsive ? "✕ " : loading ? "↻ " : (look.map { $0.sign + " " } ?? (isBookmarked(tab.url) ? (live ? "★ " : "☆ ") : (live ? "● " : "○ ")))
            s.append(NSAttributedString(string: sign, attributes: [
                .foregroundColor: dot, .font: NSFont.systemFont(ofSize: 10, weight: look == nil ? .regular : .bold)]))
            if let m = marks(tab.url, on: theme.sidebar, dimmed: !live, lineFont: tabFont, compact: true) {
                s.append(m)
                s.append(NSAttributedString(string: " ", attributes: [.font: tabFont]))
            }
            // An issue keeps its status sign; its bookmark star stands behind it.
            if look != nil, isBookmarked(tab.url) {
                s.append(NSAttributedString(string: "★ ", attributes: [.foregroundColor: dot, .font: NSFont.systemFont(ofSize: 10)]))
            }
            if !tab.playing.isEmpty {
                s.append(NSAttributedString(string: "♪ ", attributes: [.foregroundColor: theme.accent, .font: tabFont]))
            } else if !tab.resumable.isEmpty || tab.pausedUnseen {
                // Paused by gm: the next gm starts it again.
                s.append(NSAttributedString(string: "⏸ ", attributes: [.foregroundColor: theme.dim, .font: tabFont]))
            }
            // The same page is open in another tab as well; :dedupe closes the extra ones.
            if !twice.isEmpty, let k = pageKey(tab.url), twice.contains(k) {
                s.append(NSAttributedString(string: "⧉ ", attributes: [.foregroundColor: theme.hint, .font: tabFont]))
            }
            // A suspended tab's title is italic and a step down from the text colour: the theme's
            // dim colour was hard to read on the sidebar in dark themes, and colour alone leaves
            // too little room between readable and different.
            // A tab opened behind and not looked at yet stands out instead, in the accent colour:
            // it is suspended too, and dimmed it would be lost among the others.
            let ink = tab.unseen ? theme.accent : live ? theme.foreground : Theme.suspended(theme.foreground, on: theme.sidebar)
            let font = tab.unseen ? NSFontManager.shared.convert(tabFont, toHaveTrait: .boldFontMask)
                : live ? tabFont : Theme.italic(tabFont)
            // The first of several tabs of one system says how many there are, behind its label.
            if let n = runCounts[ObjectIdentifier(tab)] {
                let count = NSAttributedString(string: " ×\(n)", attributes: [.foregroundColor: theme.hint, .font: tabFont])
                if let label = placement(tab.url).label, !label.isEmpty {
                    s.append(NSAttributedString(string: label, attributes: [.foregroundColor: ink, .font: font]))
                    s.append(count)
                    if tab.title != tab.url {
                        s.append(NSAttributedString(string: " · " + tab.title, attributes: [.foregroundColor: ink, .font: font]))
                    }
                } else {
                    s.append(NSAttributedString(string: displayTitle(tab), attributes: [.foregroundColor: ink, .font: font]))
                    s.append(count)
                }
            } else {
                s.append(NSAttributedString(string: displayTitle(tab), attributes: [.foregroundColor: ink, .font: font]))
            }
            if let st = jira {
                s.append(NSAttributedString(string: "  " + st.name, attributes: [
                    .foregroundColor: look?.color ?? st.color, .font: NSFont.systemFont(ofSize: 10.5, weight: .semibold)]))
            }
        }
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        s.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: s.length))
        label.attributedStringValue = s
        label.maximumNumberOfLines = 1
        label.cell?.usesSingleLineMode = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        cell.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    @objc private func sidebarClicked() {
        let r = sidebar.clickedRow
        if r >= 0, r < rows.count, case .header(let name, _, _, _) = rows[r] { toggleGroup(name) }
    }

    private func toggleGroup(_ name: String) {
        if collapsed.contains(name) { collapsed.remove(name) } else { collapsed.insert(name) }
        refresh()
    }

    private func groupName(_ tab: Tab) -> String { placement(of: tab).name }

    private func toggleSidebar() {
        let hide = !sidebarScroll.isHidden
        sidebarScroll.isHidden = hide
        sidebarWidth.constant = hide ? 0 : CGFloat(max(120, config.sidebarWidth))
        updateStrip()
        updateStatus()
    }

    // MARK: overview

    /// Every tab of the workspace on screen as cards in columns, over the page area (`go`).
    /// Made on the first `go`, so a launch does no work for it.
    private lazy var overview: OverviewView = makeOverview()
    private var overviewMade = false
    private weak var sidebarHandle: NSView?
    private var overviewOpen: Bool { overviewMade && !overview.isHidden }

    private func makeOverview() -> OverviewView {
        let view = OverviewView()
        overviewMade = true
        // Over the page area, not in it: a workspace switch empties `container`.
        view.translatesAutoresizingMaskIntoConstraints = false
        // Above the sidebar's drag handle, as when it was made with the window: the overview's
        // left edge is not a place to resize the sidebar.
        container.superview?.addSubview(view, positioned: .above, relativeTo: sidebarHandle ?? container)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            view.topAnchor.constraint(equalTo: container.topAnchor),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        view.onOpen = { [weak self] id in self?.openFromOverview(id) }
        // The same marks as in the sidebar, in front of a card's key.
        view.marks = { [weak self] url, font in
            guard let self else { return nil }
            return self.marks(url, on: self.theme.sidebar, dimmed: false, lineFont: font, compact: true)
        }
        view.apply(theme, font: tabFont, header: headerFont)
        return view
    }
    /// Set while Lean shows another tab with the overview open as a side effect (a tab closed
    /// from it, a workspace switch); any other tab shown closes the overview.
    private var keepOverview = false
    /// The tabs `X` asks about while the status line waits for y or n.
    private var overviewClosing: (tabs: [Tab], name: String)?
    /// Actions of the usual keys that still work while the overview is open: those that do not
    /// act on the page hidden behind it.
    private static let overviewActions: Set<Action> = [
        .overview, .toggleSidebar, .workspace, .nextWorkspace, .prevWorkspace, .command, .tabSearch, .open, .openNewTab,
        .blankTab, .pasteOpenNewTab, .restoreTab, .closedTabs, .lastTab, .nextTab, .prevTab, .settings, .showKeys,
        .reloadConfig, .refreshJira, .notes, .messages, .downloads, .mediaTabs, .playPause, .goToPlaying, .jiraSearch,
        .confluenceSearch, .miracleSearch, .randomTheme, .togglePaint, .saveSession, .quit, .filterTabs, .foldAll, .unfoldAll, .tabMemory,
    ]

    private func toggleOverview() {
        if overviewOpen { closeOverview() } else { openOverview() }
    }

    private func openOverview() {
        if palette.isOpen { palette.close() }
        hideFind()
        if mode == .hint { js("window.__lean && window.__lean.hintCancel()") }
        if mode == .visual { js("window.__lean && window.__lean.visualCancel()") }
        insertForced = false
        setMode(.normal)
        overview.isHidden = false
        updateOverview()
        overview.reset()
        overview.takeFocus()
        updateStatus()
    }

    private func closeOverview() {
        guard overviewOpen else { return }
        overview.isHidden = true
        if overviewClosing != nil { overviewClosing = nil; message = nil }
        focusPage()
        // Focus reports are not taken while the overview is open; ask for the state now.
        js("window.__leanReport && window.__leanReport()")
        updateStatus()
    }

    /// Hands the tabs of the workspace on screen to the overview while it is open; called from
    /// every sidebar rebuild, so it follows closed, moved and renamed tabs.
    private func updateOverview() {
        guard overviewOpen else { return }
        let items = groupedTabs { _ in true }.flatMap { g in
            g.tabs.map { t in
                // As in the sidebar: a suspended tab's last status only with `jiraStatusWhenSuspended`.
                let live = t.webView != nil
                let jira = live || config.jiraStatusWhenSuspended ? t.jiraStatus : nil
                return Overview.Item(id: t.id, title: displayTitle(t), url: t.url, group: g.place.name, groupColor: g.place.color.hex,
                                     issue: issueKey(t.url), status: jira?.name, statusColor: jira?.color.hex,
                                     current: t === current, live: live, marks: environments(t.url).map(\.name))
            }
        }
        overview.update(items, workspace: workspaces[workspaceIndex].name)
    }

    private func overviewTab(_ id: Int?) -> Tab? { id.flatMap { id in tabs.first { $0.id == id } } }

    /// Shows a tab picked in the overview, which closes it.
    private func openFromOverview(_ id: Int?) {
        guard let tab = overviewTab(id) else { return }
        closeOverview()
        select(tab)
    }

    /// Closes tabs the usual way, so `restoreTab` brings them back; the current one last, so
    /// no tab that is about to go is loaded in its place.
    private func closeFromOverview(_ list: [Tab]) {
        for t in list where t !== current { close(t) }
        if let c = current, list.contains(where: { $0 === c }) { close(c) }
        // At once, not on the next turn: the next key needs the board without these tabs.
        rebuildRows()
    }

    /// A key while the overview is open. All keys stop here, so none reaches the page behind.
    private func overviewKey(_ e: NSEvent, _ key: String?) -> NSEvent? {
        let enter = e.keyCode == 36 || e.keyCode == 76
        if overview.filterFocused {
            // Return or Esc leave the field and keep the filter; the rest is typed there.
            if enter || e.keyCode == 53 { overview.leaveFilter(); return nil }
            return e
        }
        if let ask = overviewClosing {
            overviewClosing = nil
            message = nil
            if key == "y" || key == "Y" {
                closeFromOverview(ask.tabs)
                flash("closed \(ask.tabs.count) tabs of “\(ask.name)”")
            } else {
                updateStatus()
            }
            return nil
        }
        // The overview's own keys, unless a sequence such as `g` is under way.
        if keys.pending.allSatisfy(\.isNumber) {
            var used = true
            switch (e.keyCode, key) {
            case (123, _), (_, "h"?): overview.move(dx: -1, dy: 0)
            case (124, _), (_, "l"?): overview.move(dx: 1, dy: 0)
            case (125, _), (_, "j"?): overview.move(dx: 0, dy: 1)
            case (126, _), (_, "k"?): overview.move(dx: 0, dy: -1)
            case (48, _): overview.toggleBy()
            case (_, "/"?): overview.focusFilter()
            case (_, "<Esc>"?): closeOverview()
            case (_, "x"?):
                if let id = overview.selection, let tab = overviewTab(id) {
                    overview.select(overview.neighbour(of: id))
                    closeFromOverview([tab])
                }
            case (_, "X"?):
                if let col = overview.selectedColumn {
                    let list = col.cards.compactMap { overviewTab($0.id) }
                    overviewClosing = (list, col.name)
                    message = "close \(list.count) tab\(list.count == 1 ? "" : "s") of “\(col.name)”? y/n"
                }
            default:
                if enter { openFromOverview(overview.selection) } else { used = false }
            }
            if used {
                keys.reset()
                updateStatus()
                return nil
            }
        }
        guard let key, key != "<Esc>" else {
            keys.reset()
            updateStatus()
            return nil
        }
        if case .action(let a) = keys.feed(key) {
            if Browser.overviewActions.contains(a) { runKey(a) } else { flash("not in the overview; go or Esc leaves it") }
        }
        return nil
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if suppressSelection { return }
        let r = sidebar.selectedRow
        if r >= 0, r < rows.count, case .tab(let tab) = rows[r] { select(tab) }
    }

    // MARK: Jira status

    private func issueKey(_ url: String) -> String? { Grouping.issueKey(url, jiraHost: config.jiraHost, miracleHost: config.miracleHost) }

    /// Colour of an issue whose status name says it is in review.
    private static let reviewColor = NSColor(hex: "#E2B203") ?? .systemYellow

    /// Sign and colour of an issue in the sidebar and the tab search: a diamond in the status colour
    /// while it is open or in progress (yellow while in review), a tick when done, a small x
    /// in grey when cancelled.
    private func jiraLook(_ status: (name: String, color: NSColor)) -> (sign: String, color: NSColor) {
        let name = status.name.lowercased()
        if Grouping.jiraDropped(name) { return ("✕", theme.dim) }
        if status.color.hex.lowercased() == "#22a06b" { return ("✓", status.color) }
        // Jira files "In Review" under in progress (blue); it is waiting on someone else, so it stands out.
        if name.contains("review") { return ("◆", Browser.reviewColor) }
        return ("◆", status.color)
    }

    /// What a status answer of Jira says, as the sidebar shows it.
    private func jiraStatus(name: String, category: String) -> (name: String, color: NSColor) {
        let hex = ["new": "#8590A2", "indeterminate": "#1D7AFC", "done": "#22A06B"][category] ?? "#8590A2"
        return (name, NSColor(hex: hex) ?? .secondaryLabelColor)
    }

    /// gJ: asks Jira and MirACLe for the status of every issue that is open as a tab, in all
    /// workspaces and suspended tabs included, without loading a page. Only the issue keys are
    /// sent, each to its own host, with the cookies of Lean's own store, as the search does.
    private func refreshJira() {
        if config.jiraHost.isEmpty, config.miracleHost.isEmpty { flash("Issue status: set jiraHost or miracleHost first"); return }
        var byPage: [String: [Tab]] = [:]
        for t in allTabs { if let k = IssueStatus.page(t.url, config: config) { byPage[k, default: []].append(t) } }
        guard !byPage.isEmpty else { flash("Issue status: no issue is open as a tab"); return }
        flash("Issue status: asking for \(byPage.count) issues…")
        let asks = IssueStatus.asks(for: Array(byPage.keys), config: config)
        webConfig.websiteDataStore.httpCookieStore.getAllCookies { [weak self] all in
            guard let self else { return }
            // Without a sign-in at a host nothing is asked there.
            let requests = asks.compactMap { ask in self.remoteRequest(ask.url, cookies: all, timeout: 15).map { ($0, ask.read) } }
            guard !requests.isEmpty else { self.flash("Issue status: not signed in to Jira or MirACLe in Lean"); return }
            var left = requests.count, updated = 0
            for (request, read) in requests {
                self.remoteSession.dataTask(with: request) { [weak self] data, response, _ in
                    let found = (response as? HTTPURLResponse)?.statusCode == 200 ? data.map(read) ?? [:] : [:]
                    DispatchQueue.main.async {
                        guard let self else { return }
                        for (page, status) in found {
                            guard let tabs = byPage[page] else { continue }
                            updated += 1
                            // A tab that went elsewhere meanwhile keeps what it has.
                            for t in tabs where IssueStatus.page(t.url, config: self.config) == page {
                                t.jiraKey = self.issueKey(t.url)
                                t.jiraStatus = self.jiraStatus(name: status.name, category: status.category)
                            }
                        }
                        left -= 1
                        if left == 0 {
                            self.refresh()
                            let missed = byPage.count - updated
                            self.flash("Issue status: \(updated) of \(byPage.count) issues updated" + (missed > 0 ? "; \(missed) not answered (signed in? issue gone?)" : ""))
                        }
                    }
                }.resume()
            }
        }
    }

    private func updateJira(_ tab: Tab, force: Bool) {
        guard let key = issueKey(tab.url) else {
            if tab.jiraKey != nil || tab.jiraStatus != nil { tab.jiraKey = nil; tab.jiraStatus = nil; refresh() }
            return
        }
        if !force && key == tab.jiraKey { return }
        tab.jiraKey = key
        guard let wv = tab.webView else { return }
        let miracle = Grouping.miracleKey(tab.url, host: config.miracleHost) != nil
        wv.callAsyncJavaScript(miracle ? Scripts.miracleStatus : Scripts.jiraStatus, arguments: ["key": key], in: nil, in: .defaultClient) { [weak self, weak tab] result in
            guard let self, let tab, tab.jiraKey == key, case .success(let value) = result,
                  let status = (value as? String).flatMap({ IssueStatus.read(script: $0, miracle: miracle) }) else { return }
            tab.jiraStatus = self.jiraStatus(name: status.name, category: status.category)
            self.refresh()
        }
    }

    // MARK: keys

    private func js(_ source: String, _ done: ((Any?) -> Void)? = nil) {
        guard let tab = current, let wv = tab.webView else { return }
        // Watchdog: a page that leaves a script call unanswered for 3 seconds is marked as not responding.
        if tab.waitingSince == nil {
            tab.waitingSince = Date()
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self, weak tab, weak wv] in
                guard let self, let tab, let wv, tab.webView === wv, tab.waitingSince != nil, !wv.isLoading else { return }
                self.webProcessUnresponsive(wv)
            }
        }
        wv.evaluateJavaScript(source, in: nil, in: .defaultClient) { [weak self, weak tab, weak wv] result in
            if let tab, let wv, tab.webView === wv {
                tab.waitingSince = nil
                if tab.unresponsive { self?.webProcessResponsive(wv) }
            }
            if case .success(let value) = result { done?(value) } else { done?(nil) }
        }
    }

    private func setMode(_ m: Mode) {
        if mode == m { return }
        mode = m
        keys.reset()
        updateStatus()
    }

    /// The menu item of Lean's own (target is this browser) that the key event stands for.
    private func ownMenuItem(for e: NSEvent) -> NSMenuItem? {
        let wanted: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
        let flags = e.modifierFlags.intersection(wanted)
        guard let chars = e.charactersIgnoringModifiers?.lowercased(), !chars.isEmpty else { return nil }
        func search(_ menu: NSMenu) -> NSMenuItem? {
            for item in menu.items {
                if let sub = item.submenu, let hit = search(sub) { return hit }
                guard item.target === self, !item.keyEquivalent.isEmpty else { continue }
                var mask = item.keyEquivalentModifierMask.intersection(wanted)
                // An uppercase key equivalent means Shift.
                if item.keyEquivalent != item.keyEquivalent.lowercased() { mask.insert(.shift) }
                if item.keyEquivalent.lowercased() == chars, mask == flags { return item }
            }
            return nil
        }
        return NSApp.mainMenu.flatMap(search)
    }

    private func handleKey(_ e: NSEvent) -> NSEvent? {
        // The extension popup (gl) is open but a key still came to Lean's window: it belongs to
        // the popup (Proton Pass's search), not to the page behind it.
        var popup: NSWindow?
        extensions { popup = $0.popupWindow }
        if let popup, e.window === window {
            popup.makeKey()
            if let moved = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: e.modifierFlags,
                                            timestamp: e.timestamp, windowNumber: popup.windowNumber, context: nil,
                                            characters: e.characters ?? "", charactersIgnoringModifiers: e.charactersIgnoringModifiers ?? "",
                                            isARepeat: e.isARepeat, keyCode: e.keyCode) {
                popup.sendEvent(moved)
            }
            return nil
        }
        if let w = e.window, w !== window, w === current?.webView?.window { return fullscreenKey(e) }
        guard e.window === window, window.attachedSheet == nil else { return e }
        // The notepad has its own keys; only Ctrl+Tab stays Lean's.
        if note.hasFocus, e.keyCode != 48 || !e.modifierFlags.contains(.control) { return e }
        // The find field gets the keys only while it has the cursor. A click into the page takes it
        // away, and the keys, Esc among them, would otherwise go to the page for good.
        if findActive {
            if findField.currentEditor() != nil { return e }
            hideFind()
        }
        if palette.isOpen {
            // The field lost the cursor (a page or a click took it): a key gets it back and is
            // typed there, instead of going to the page.
            palette.takeFocus()
            // Media list: Return starts or stops the selected tab and the list stays open,
            // Shift+Return goes to the tab and leaves what it plays as it is.
            if let list = mediaChoices, e.keyCode == 36 || e.keyCode == 76,
               case .pick(let i)? = palette.selectedItem?.target, i >= 0, i < list.count {
                if e.modifierFlags.contains(.shift) {
                    palette.close()
                    reveal(list[i])
                    return nil
                }
                toggleMedia(list[i])
                // The page reports its new state a moment later.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                    guard let self, self.mediaChoices != nil, self.palette.isOpen else { return }
                    self.mediaPalette()
                }
                return nil
            }
            // Memory list: Cmd+Backspace suspends the selected tab, or restarts it if it is on screen.
            if listingMemory, e.keyCode == 51, e.modifierFlags.contains(.command),
               case .tab(let tab)? = palette.selectedItem?.target {
                if isVisible(tab) { restart(tab) } else { suspend(tab, why: "freed from the memory list") }
                palette.replaceSource(memoryRows().items)
                return nil
            }
            // List of bookmarks: Cmd+Backspace removes the selected one.
            if listingBookmarks, e.keyCode == 51, e.modifierFlags.contains(.command),
               case .url(let u)? = palette.selectedItem?.target {
                var list = Bookmarks.load()
                list.removeAll { $0.url == u }
                saveBookmarks(list)
                palette.replaceSource(Bookmarks.find("", in: list).map { bookmarkRow($0) })
                return nil
            }
            // Downloads palette: Cmd+Return shows the file in Finder, Shift+Return opens the page it
            // came from, Option+Return copies its path.
            if pickingDownloads, e.keyCode == 36 || e.keyCode == 76,
               case .pick(let i)? = palette.selectedItem?.target, i >= 0, i < downloadChoices.count {
                let f = e.modifierFlags
                let use: DownloadUse? = f.contains(.command) ? .reveal : f.contains(.shift) ? .source : f.contains(.option) ? .copyPath : nil
                if let use {
                    palette.close()
                    useDownload(downloadChoices[i], use)
                    return nil
                }
            }
            if e.modifierFlags.contains(.control), let c = e.charactersIgnoringModifiers {
                if c == "j" || c == "n" { palette.moveSelection(1); return nil }
                if c == "k" || c == "p" { palette.moveSelection(-1); return nil }
            }
            return e
        }
        if e.modifierFlags.contains(.command) {
            // Lean's own menu shortcuts win over the page: a web view offers a key to the page first,
            // and sites such as Jira take Cmd+K for themselves. Copy, paste, undo and the like have
            // no Lean target and still go to the page first.
            if let item = ownMenuItem(for: e), let action = item.action {
                NSApp.sendAction(action, to: item.target, from: item)
                return nil
            }
            return e
        }
        // The overview takes every key but Ctrl+Tab, which switches tabs as everywhere.
        if overviewOpen, e.keyCode != 48 || !e.modifierFlags.contains(.control) {
            return overviewKey(e, KeyMapper.name(for: e))
        }
        guard let key = KeyMapper.name(for: e) else { return e }

        // Ctrl+Tab works in every mode, as in other browsers; a page never needs it.
        if key == "<C-Tab>" || key == "<C-S-Tab>" {
            keys.reset()
            guard case .action(let a) = keys.feed(key) else { return e }
            if mode == .hint { js("window.__lean && window.__lean.hintCancel()"); setMode(.normal) }
            if mode == .visual { js("window.__lean && window.__lean.visualCancel()"); setMode(.normal) }
            run(a)
            return nil
        }

        switch mode {
        case .insert:
            if key == "<Esc>" {
                insertForced = false
                // A spreadsheet keeps its field: without it, its arrow keys stop working.
                if current?.heldField != nil || config.insertsByHand(current?.url ?? "") {
                    insertFrame = nil
                    setMode(.normal)
                    return nil
                }
                js("window.__lean && window.__lean.blur()")
                // The field can be in a frame, where the page's own script does not reach.
                if let f = insertFrame, let web = current?.webView {
                    web.evaluateJavaScript("window.__leanBlur && window.__leanBlur()", in: f.info, in: .defaultClient) { _ in }
                }
                insertFrame = nil
                setMode(.normal)
                return nil
            }
            return e
        case .hint:
            if key.count == 1, config.hintChars.contains(key.lowercased()) {
                js("window.__lean ? window.__lean.hintKey('\(key.lowercased())') : 'none'") { [weak self] value in
                    self?.hintResult(value as? String ?? "none")
                }
            } else {
                js("window.__lean && window.__lean.hintCancel()")
                setMode(.normal)
            }
            return nil
        case .visual:
            if key == "<Esc>" || key == "v" {
                js("window.__lean && window.__lean.visualCancel()")
                setMode(.normal)
            } else if key.count == 1 {
                js("window.__lean ? window.__lean.visualKey(\(Scripts.literal(key))) : 'exit'") { [weak self] value in
                    self?.visualResult(value as? String ?? "exit")
                }
            }
            return nil
        case .normal:
            if key == "<Esc>" {
                keys.reset()
                // The search is over: the page gets its own rule for selecting text back.
                if !findQuery.isEmpty { js(Browser.selectable(false) + Browser.marks(nil)) }
                return e
            }
            switch keys.feed(key) {
            case .action(let a): runKey(a); return nil
            case .wait: return nil
            case .none:
                // On a spreadsheet a free key would land in a cell: only keys that move get through.
                if current?.heldField != nil || config.insertsByHand(current?.url ?? ""), Browser.types(e) { return nil }
                return e
            }
        }
    }

    /// Whether a key types or deletes text: a character without Cmd or Ctrl, Backspace, Delete.
    private static func types(_ e: NSEvent) -> Bool {
        if e.keyCode == 51 || e.keyCode == 117 { return true }
        if !e.modifierFlags.intersection([.command, .control]).isEmpty { return false }
        guard let s = e.characters?.unicodeScalars.first else { return false }
        // Below space: Return, Tab, Esc. 0xF700 and up: arrows, function keys, Home, Page Up.
        return s.value >= 0x20 && s.value != 0x7f && !(0xF700...0xF8FF).contains(s.value)
    }

    /// Lean's window, or WebKit's window of a video in fullscreen.
    private func ownsKeys(_ w: NSWindow?) -> Bool {
        w != nil && (w === window || w === current?.webView?.window)
    }

    /// A key while a video is in fullscreen (WebKit shows it in a window of its own): only the
    /// video keys (Space, gv, gm) are Lean's there, the rest goes to the player.
    private func fullscreenKey(_ e: NSEvent) -> NSEvent? {
        guard !e.modifierFlags.contains(.command), let key = KeyMapper.name(for: e), key != "<Esc>" else {
            keys.reset(); return e
        }
        switch keys.feed(key) {
        case .action(let a) where [.playPauseHere, .fullscreenVideo, .playPause].contains(a): run(a); return nil
        case .wait: return nil
        default: return e
        }
    }

    private func hintResult(_ result: String) {
        if result == "pending" { return }
        if result.hasPrefix("open:") {
            openBehind(String(result.dropFirst(5)))
        }
        if result.hasPrefix("copy:") { copy(String(result.dropFirst(5)), flash: "copied link") }
        setMode(.normal)
        js("window.__leanReport && window.__leanReport()")
    }

    private func visualResult(_ result: String) {
        guard mode == .visual, result != "pending" else { return }
        if result.hasPrefix("yank:") {
            let text = String(result.dropFirst(5))
            if !text.isEmpty { copy(text, flash: "copied \(text.count) characters") }
        }
        setMode(.normal)
    }

    private func copy(_ text: String, flash note: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        flash(note)
    }

    private func scroll(_ kind: String) {
        js("window.__lean && window.__lean.scroll('\(kind)', \(config.scrollStep), \(config.smoothScroll), \(times))")
    }

    /// Several steps through the tab's history at once (`2H`); as far as it goes when there are fewer.
    private func history(_ steps: Int) {
        guard let wv = current?.webView else { return }
        var n = steps
        while n != 0 {
            if let item = wv.backForwardList.item(at: n) { wv.go(to: item); return }
            n += n < 0 ? 1 : -1
        }
    }

    /// Runs an action that came from the keys, with the count and the key typed around it.
    private func runKey(_ action: Action) {
        let count = keys.count
        if action.counted {
            times = count
            run(action)
            times = 1
        } else if action.takesKey {
            mark(action, keys.argument)
        } else {
            run(action)
            guard action.repeats, count > 1 else { return }
            for _ in 1..<count {
                // The sidebar's lists are rebuilt later, in one go; the next step needs them now,
                // or a second `x` would pick a neighbour that the first one closed.
                rebuildRows()
                run(action)
            }
        }
    }

    /// `ma` remembers the scroll position, `'a` returns to it; uppercase marks also remember the
    /// page. `''` goes back to where the page was before the last jump.
    private func mark(_ action: Action, _ key: String) {
        guard let c = current else { return }
        if action == .jumpMark, key == "'" || key == "`" {
            js("window.__lean ? window.__lean.jumpBack(\(config.smoothScroll)) : false") { [weak self] value in
                if value as? Bool != true { self?.flash("no earlier position") }
            }
            return
        }
        guard Marks.valid(key) else { flash("marks are letters: a-z for this page, A-Z for any page"); return }
        if action == .setMark {
            let url = c.url
            js("window.__lean ? window.__lean.scrollY() : 0") { [weak self] value in
                self?.marks.set(key, url: url, y: (value as? NSNumber)?.doubleValue ?? 0)
                self?.flash("mark \(key) set")
            }
            return
        }
        guard let place = marks.place(key, url: c.url) else { flash("mark \(key) is not set"); return }
        let scroll = "window.__lean && window.__lean.scrollToY(\(place.y), \(config.smoothScroll))"
        let page = Address.page(place.url)
        if Address.page(c.url) == page {
            js(scroll)
        } else if let open = tabs.first(where: { Address.page($0.url) == page }) {
            select(open)
            js(scroll)
        } else {
            // A new tab starts at the top; the position applies once the page is open.
            select(newTab(url: place.url))
        }
    }

    /// - Parameter argument: text for `open` and `openNewTab`, from a `:` command; other actions ignore it.
    private func run(_ action: Action, argument: String = "") {
        if !argument.isEmpty {
            if action == .openNewTab || (action == .open && current == nil) {
                select(newTab(url: resolve(argument)))
                return
            }
            if action == .open, let c = current {
                navigate(c, to: resolve(argument))
                focusPage()
                return
            }
        }
        switch action {
        case .command: showCommands()
        case .kittens: showKittens()
        case .quit: NSApp.terminate(nil)
        case .saveSession:
            saveSession()
            flash("session saved")
        case .scrollDown: scroll("down")
        case .scrollUp: scroll("up")
        case .scrollHalfDown: scroll("halfDown")
        case .scrollHalfUp: scroll("halfUp")
        case .scrollTop: scroll("top")
        case .scrollBottom: scroll("bottom")
        case .settings: settings.show()
        case .showKeys: settings.show(page: "Keys")
        case .extensionPopup:
            var error: String? = "extensions need macOS 15.4 or later"
            if #available(macOS 15.4, *) { error = "no extensions configured; add one under Settings → General" }
            extensions { error = $0.performAction(argument) }
            if let error { flash(error) }
        case .passbolt: passboltLookup()
        case .splitRight: split(sideBySide: true)
        case .splitDown: split(sideBySide: false)
        case .paneLeft: focusPane(dx: -1, dy: 0)
        case .paneRight: focusPane(dx: 1, dy: 0)
        case .paneUp: focusPane(dx: 0, dy: -1)
        case .paneDown: focusPane(dx: 0, dy: 1)
        case .paneNext:
            if panes.count > 1, let i = panes.firstIndex(of: focused) { focus(panes[(i + 1) % panes.count]) }
        case .closePane:
            if panes.count > 1 { closePane(focused) } else { flash("only one pane") }
        case .closeOtherPanes:
            for p in panes where p !== focused { closePane(p) }
        case .workspace: openWorkspace(argument)
        case .nextWorkspace: if times > 1 { openWorkspace(String(times)) } else { stepWorkspace(1) }
        case .prevWorkspace: stepWorkspace(-1)
        case .renameWorkspace: renameWorkspace(workspaceIndex, to: argument)
        case .hideWorkspace: hideWorkspace(workspaceIndex)
        case .closeWorkspace: closeWorkspace(workspaceIndex)
        case .moveToWorkspace:
            guard let c = current else { break }
            guard let i = workspace(named: argument, make: true) else { flash(":wsmove needs a workspace: its name or number"); break }
            if i == workspaceIndex { flash("the tab is in that workspace") } else { move(c, toWorkspace: i) }
        case .moveAllToWorkspace:
            // A workspace without tabs does not exist, so the emptied one is closed.
            let from = workspaceIndex
            guard let i = workspace(named: argument, make: true) else { flash(":wsmoveall needs a workspace: its name or number"); break }
            if i == from {
                flash("the tabs are in that workspace")
            } else if workspaces[i].tabs.isEmpty {
                // A new name, or a workspace without tabs: the same as giving this one that name.
                let name = workspaces[i].name
                workspaces.remove(at: i)
                if i < workspaceIndex { workspaceIndex -= 1 }
                renameWorkspace(workspaceIndex, to: name)
            } else {
                closeWorkspace(from, into: i)
            }
        case .devTools: inspector("show")
        case .devConsole: inspector("showConsole")
        case .restartTab: if let c = current { restart(c) }
        case .togglePaint:
            Config.set("paintPages", !config.paintPages)
            loadConfig()
            flash(config.paintPages ? "pages painted in theme colours" : "pages in their own colours")
        case .randomTheme:
            if let name = Theme.names().randomElement() {
                Config.set("theme", name)
                loadConfig()
                flash("theme: " + name)
            }
        case .back: if times > 1 { history(-times) } else { current?.webView?.goBack() }
        case .forward: if times > 1 { history(times) } else { current?.webView?.goForward() }
        case .reload:
            // Reloading the error page would show it again; load the address that failed.
            if let c = current, let failed = c.failedURL { navigate(c, to: failed) } else { current?.webView?.reload() }
        case .hardReload:
            // Every file of the page is fetched again, not taken from the cache; nothing is deleted.
            if let c = current, let failed = c.failedURL { navigate(c, to: failed) } else { current?.webView?.reloadFromOrigin() }
        case .nextTab: step(1)
        case .prevTab: step(-1)
        case .lastTab:
            if let t = lastTab, tabs.contains(where: { $0 === t }) { select(t) } else { flash("no earlier tab") }
        case .urlUp, .urlRoot:
            guard let c = current else { break }
            if let url = action == .urlUp ? Address.up(c.url, levels: times) : Address.root(c.url) {
                navigate(c, to: url)
            } else {
                flash("already at the top of the site")
            }
        case .nextPage, .prevPage:
            let next = action == .nextPage
            js("window.__lean ? window.__lean.follow(\(next)) : false") { [weak self] value in
                if value as? Bool != true { self?.flash(next ? "no link to a next page" : "no link to a previous page") }
            }
        case .focusInput:
            js("window.__lean ? window.__lean.focusInput() : false") { [weak self] value in
                if value as? Bool != true { self?.flash("no text field on this page") }
            }
        case .visualMode:
            js("window.__lean ? window.__lean.visual() : false") { [weak self] value in
                if value as? Bool == true { self?.setMode(.visual) } else { self?.flash("no text on screen to select") }
            }
        case .setMark, .jumpMark: flash(action == .setMark ? "m needs a letter: ma" : "' needs a letter: 'a")
        case .moveGroupUp: moveCurrentGroup(-1)
        case .moveGroupDown: moveCurrentGroup(1)
        case .resetGroupOrder:
            groupOrder = []
            refresh()
            flash("groups in their usual order")
        case .moveTabUp: moveCurrent(-1)
        case .moveTabDown: moveCurrent(1)
        case .nextProject: stepProject(1)
        case .prevProject: stepProject(-1)
        case .closeTab: if let c = current { close(c) }
        case .restoreTab:
            if closed.isEmpty { flash("no closed tab") } else { restoreClosed(at: closed.count - 1) }
        case .closedTabs: closedPalette()
        case .tabMemory: memoryPalette()
        case .bookmark: bookmarkPage(argument)
        case .bookmarks: openBookmark(argument)
        case .removeBookmark:
            var list = Bookmarks.load()
            guard let c = current, let i = list.firstIndex(where: { bookmarkKey($0.url) == bookmarkKey(c.url) }) else { flash("this page is not bookmarked"); break }
            list.remove(at: i)
            saveBookmarks(list)
            flash("bookmark removed")
        case .open: showPalette(text: "", newTab: false, inputFirst: true, placeholder: "Open in this tab")
        case .openNewTab: showPalette(text: "", newTab: true, inputFirst: true, placeholder: "Open in new tab")
        case .blankTab: run(.openNewTab, argument: "about:blank")
        case .editUrl: showPalette(text: current?.url ?? "", newTab: false, inputFirst: true, placeholder: "Edit URL")
        case .tabSearch: showPalette(text: argument, newTab: true, inputFirst: false, placeholder: "Search tabs")
        case .hints, .hintsNewTab, .hintsCopy:
            let chars = config.hintChars.filter { $0.isLetter || $0.isNumber }
            let kind = action == .hintsNewTab ? "tab" : action == .hintsCopy ? "copy" : ""
            js("window.__lean ? window.__lean.hints('\(chars)', '\(kind)') : 0") { [weak self] value in
                if let n = value as? Int, n > 0 { self?.setMode(.hint) }
            }
        case .insertMode:
            insertForced = true
            setMode(.insert)
        case .copyUrl:
            if let u = current?.url {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(u, forType: .string)
                flash("copied URL")
            }
        case .find: showFind()
        case .findNext: findStep(backwards: false)
        case .findPrev: findStep(backwards: true)
        case .pasteOpen, .pasteOpenNewTab:
            let clip = NSPasteboard.general.string(forType: .string) ?? ""
            guard let line = clip.split(whereSeparator: \.isNewline).first.map(String.init)?
                .trimmingCharacters(in: .whitespaces), !line.isEmpty else {
                flash("clipboard is empty")
                return
            }
            let url = resolve(line)
            if action == .pasteOpenNewTab || current == nil {
                select(newTab(url: url))
            } else if let c = current {
                navigate(c, to: url)
            }
        case .reloadConfig: loadConfig()
        case .refreshJira: refreshJira()
        case .defaultBrowser: makeDefaultBrowser()
        case .toggleSidebar: toggleSidebar()
        case .overview: toggleOverview()
        case .notes: showNote()
        case .adblockSite: toggleAdblockSite()
        case .zoomIn: changeZoom(1)
        case .zoomOut: changeZoom(-1)
        case .zoomReset: changeZoom(0)
        case .clearCache:
            let how = argument.lowercased().trimmingCharacters(in: .whitespaces)
            clearCache(everything: how == "all", cookiesOnly: how == "cookies")
        case .jiraSearch:
            if config.jiraHost.isEmpty { flash("Jira search: set jiraHost first"); break }
            showPalette(text: "j " + argument, newTab: true, inputFirst: false, placeholder: "Search tabs", remote: "j ")
        case .confluenceSearch:
            if RemoteSearch.confluence(config) == nil { flash("Confluence search: set confluenceHost first"); break }
            showPalette(text: "c " + argument, newTab: true, inputFirst: false, placeholder: "Search tabs", remote: "c ")
        case .miracleSearch:
            if RemoteSearch.miracle(config).isEmpty { flash("MirACLe search: set miracleHost first"); break }
            showPalette(text: "m " + argument, newTab: true, inputFirst: false, placeholder: "Search tabs", remote: "m ")
        case .closeDuplicates: closeDuplicates(argument)
        case .playPause: playPause()
        case .mediaTabs: mediaPalette()
        case .playPauseHere: playPauseHere()
        case .fullscreenVideo: fullscreenVideo()
        case .goToPlaying: goToPlaying()
        case .downloads: downloadsPalette()
        case .messages: messagesPalette()
        case .filterTabs:
            // The key alone: ends a filter, or opens the command line to type one.
            if argument.isEmpty, tabFilter.isEmpty { showCommands(text: "filter ") } else { filterTabs(argument) }
        case .save: saveCurrent()
        case .toggleGroup: if let c = current { toggleGroup(groupName(c)) }
        case .foldAll:
            collapsed = Set(tabs.map { groupName($0) })
            refresh()
        case .unfoldAll:
            collapsed = []
            refresh()
        }
    }

    // MARK: find in page

    private func showFind() {
        guard current?.webView != nil else { return }
        if palette.isOpen { palette.close() }
        findField.stringValue = findQuery
        status.isHidden = true
        findField.isHidden = false
        window.makeFirstResponder(findField)
        findField.currentEditor()?.selectAll(nil)
    }

    private func hideFind() {
        guard findActive else { return }
        findField.isHidden = true
        status.isHidden = false
    }

    /// A match is shown as a selection, and text a page marks as not selectable (the labels and
    /// trees of many web applications) would be found without anything to see. So while a
    /// search is on, all text of the page and of the frames it may reach is selectable.
    /// `on: false` gives the page its own rule back.
    private static func selectable(_ on: Bool) -> String {
        """
        (function f(w) {
            try {
                var d = w.document, sheet = w.__leanFindSheet;
                if (\(on) && !sheet) {
                    sheet = new w.CSSStyleSheet();
                    sheet.replaceSync("* { -webkit-user-select: text !important; user-select: text !important; }");
                    d.adoptedStyleSheets = Array.prototype.concat.call(d.adoptedStyleSheets, [sheet]);
                    w.__leanFindSheet = sheet;
                }
                if (!\(on) && sheet) {
                    d.adoptedStyleSheets = Array.prototype.filter.call(d.adoptedStyleSheets, function (x) { return x !== sheet; });
                    w.__leanFindSheet = null;
                }
                for (var i = 0; i < w.frames.length; i++) { f(w.frames[i]); }
            } catch (e) {}
        })(window);
        """
    }

    /// Marks every match of `query` on the page and in the frames it can reach, in yellow, and
    /// gives the current match (the selection) a strong orange, also while the find field has the
    /// keys. nil takes the marks away. Ends in the number of matches.
    private static func marks(_ query: String?) -> String {
        """
        (function f(w, q) {
            var n = 0;
            try {
                var d = w.document;
                if (!w.__leanMarkSheet) {
                    var s = new w.CSSStyleSheet();
                    s.replaceSync("::highlight(lean-find) { background-color: #ffd54a; color: #000; }"
                        + " ::selection { background-color: #ff7a00 !important; color: #fff !important; }");
                    w.__leanMarkSheet = s;
                }
                var sheet = w.__leanMarkSheet;
                var others = Array.prototype.filter.call(d.adoptedStyleSheets, function (x) { return x !== sheet; });
                d.adoptedStyleSheets = q ? others.concat([sheet]) : others;
                if (w.CSS && w.CSS.highlights) {
                    w.CSS.highlights.delete("lean-find");
                    if (q) {
                        var h = new w.Highlight(), lq = q.toLowerCase();
                        var walk = d.createTreeWalker(d.body || d.documentElement, 4), node;
                        while ((node = walk.nextNode()) && n < 5000) {
                            var p = node.parentNode;
                            if (!p || /^(SCRIPT|STYLE|NOSCRIPT|TEMPLATE)$/.test(p.nodeName)) { continue; }
                            var t = node.data.toLowerCase(), i = 0;
                            while ((i = t.indexOf(lq, i)) >= 0 && n < 5000) {
                                var r = d.createRange();
                                r.setStart(node, i);
                                r.setEnd(node, Math.min(node.data.length, i + q.length));
                                h.add(r);
                                n++;
                                i += lq.length;
                            }
                        }
                        w.CSS.highlights.set("lean-find", h);
                    }
                }
                for (var k = 0; k < w.frames.length; k++) { n += f(w.frames[k], q); }
            } catch (e) {}
            return n;
        })(window, \(query.map { Scripts.literal($0) } ?? "null"))
        """
    }

    /// WebKit brings a match into view by scrolling every box around it, also the ones a page
    /// clips and never scrolls itself (`overflow: hidden`). On pages such as Confluence that
    /// shifts the whole layout sideways. This scrolls such boxes, and a page that cannot be
    /// scrolled sideways, back to the left edge.
    private static let unshift = """
        (function f(w) {
            try {
                var sel = w.getSelection(), node = sel && sel.rangeCount ? sel.anchorNode : null;
                for (var e = node && (node.nodeType === 1 ? node : node.parentElement); e; e = e.parentElement) {
                    if (e.scrollLeft !== 0 && /hidden|clip/.test(w.getComputedStyle(e).overflowX)) { e.scrollLeft = 0; }
                }
                var d = w.document, root = d.scrollingElement;
                if (w.scrollX !== 0 && [d.documentElement, d.body].some(function (x) {
                    return x && /hidden|clip/.test(w.getComputedStyle(x).overflowX); })) { w.scrollTo(0, w.scrollY); }
                for (var i = 0; i < w.frames.length; i++) { f(w.frames[i]); }
            } catch (e) {}
        })(window); 0
        """

    /// Number of matches the marks found for the query of `findQuery`; -1 before the first count.
    private var findCount = -1

    /// Puts the marks on the page for the current query and counts the matches.
    private func markMatches() {
        let query = findQuery
        let generation = findGeneration
        js(Browser.marks(query.isEmpty ? nil : query)) { [weak self] value in
            guard let self, generation == self.findGeneration else { return }
            self.findCount = (value as? Int) ?? -1
        }
    }

    /// Searches from the top of the page; used while typing so the match does not jump ahead per character.
    private func findFromTop() {
        guard let wv = current?.webView, !findQuery.isEmpty else { return }
        findGeneration += 1
        let generation = findGeneration
        let query = findQuery
        js(Browser.selectable(true) + "getSelection().removeAllRanges()") { [weak self] _ in
            guard let self, generation == self.findGeneration else { return }
            self.markMatches()
            wv.find(query, configuration: WKFindConfiguration()) { [weak self] result in
                if let self, generation == self.findGeneration { self.findFound = result.matchFound }
                if result.matchFound { wv.evaluateJavaScript(Browser.unshift, in: nil, in: .defaultClient) }
            }
        }
    }

    private func findStep(backwards: Bool) {
        guard let wv = current?.webView else { return }
        guard !findQuery.isEmpty else { showFind(); return }
        let c = WKFindConfiguration()
        c.backwards = backwards
        let query = findQuery
        // The page may have loaded anew, or a frame may have come, since the search began.
        js(Browser.selectable(true) + "0") { [weak self] _ in
            self?.markMatches()
            wv.find(query, configuration: c) { [weak self] result in
                if !result.matchFound {
                    self?.flash("not found: " + query)
                } else {
                    wv.evaluateJavaScript(Browser.unshift, in: nil, in: .defaultClient)
                }
            }
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        findQuery = findField.stringValue
        findFromTop()
    }

    /// The find field lost the cursor without Return or Esc (a click into the page): the search
    /// ends as with Return, and the status line comes back. The match stays; n and N go on.
    func controlTextDidEndEditing(_ obj: Notification) {
        guard obj.object as? NSTextField === findField, findActive else { return }
        hideFind()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.insertNewline(_:)):
            // Keeps the match selected; n / N continue from it.
            let query = findQuery
            hideFind()
            focusPage()
            if !query.isEmpty, !findFound { flash("not found: " + query) }
            if !query.isEmpty, findFound, findCount > 0 {
                flash(findCount == 1 ? "1 match" : "\(findCount >= 5000 ? "5000+" : String(findCount)) matches; n and N go through them, Esc ends")
            }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            hideFind()
            focusPage()
            return true
        default:
            return false
        }
    }

    // MARK: developer tools, stuck pages

    /// Opens the Web Inspector (elements, console, network, sources) for the current tab. WebKit has
    /// no public call for this, only the "Inspect Element" context menu entry, so it goes through
    /// the private inspector object and does nothing if a future WebKit drops it.
    /// Takes a web view off screen. Docked developer tools are closed first; their view sits next to
    /// the web view and would stay behind over the next tab.
    private func take(_ wv: WKWebView) {
        let getter = Selector(("_inspector"))
        if wv.responds(to: getter), let insp = wv.perform(getter)?.takeUnretainedValue() as? NSObject,
           insp.responds(to: Selector(("close"))), insp.value(forKey: "isVisible") as? Bool == true {
            insp.perform(Selector(("close")))
        }
        if wv.fullscreenState == .notInFullscreen {
            wv.removeFromSuperview()
        } else {
            settleAfterFullscreen(wv, leave: true)
        }
    }

    /// Takes the web view of a closed or suspended tab off screen for good. Its sound stops at
    /// once, also when WebKit still needs the view to leave fullscreen.
    private func drop(_ wv: WKWebView, hangs: Bool) {
        wv.setAllMediaPlaybackSuspended(true, completionHandler: nil)
        take(wv)
        DispatchQueue.main.asyncAfter(deadline: .now() + (hangs ? 0 : 3)) { [weak self, weak wv] in
            if let self, let wv { self.end(wv) }
        }
    }

    /// Ends the page of a dropped web view that is still there: one that hangs ran on without its
    /// tab, and stayed in fullscreen, as it never answers WebKit.
    private func end(_ wv: WKWebView) {
        guard tab(for: wv) == nil else { return }
        let kill = Selector(("_killWebContentProcessAndResetState"))
        // Windows a page opened share its process, and an extension's pages that of the extension.
        if let pid = pagePid(wv), !allTabs.contains(where: { pagePid($0) == pid }),
           !isExtensionPage(wv.url?.absoluteString ?? ""), wv.responds(to: kill) {
            wv.perform(kill)
        } else {
            settling[ObjectIdentifier(wv)] = nil
            wv.removeFromSuperview()
        }
        tidyAfterFullscreen(wv)
    }

    /// Web views in fullscreen that Lean wants somewhere else, until WebKit is done with them.
    private var settling: [ObjectIdentifier: NSKeyValueObservation] = [:]

    /// While a page is in fullscreen its web view belongs to WebKit: it is in a window of WebKit's,
    /// and goes back to where it was before when fullscreen ends. Moved or released before that,
    /// it came back after its tab was closed and played on unseen, or WebKit crashed Lean. So Lean
    /// waits for the end (and with `leave` asks for it), then puts the view where it belongs.
    private func settleAfterFullscreen(_ wv: WKWebView, leave: Bool) {
        let id = ObjectIdentifier(wv)
        guard leave || settling[id] == nil else { return }
        // The closure holds the web view on purpose: a closed tab no longer does.
        let check = { [weak self] in
            guard let self, self.settling[id] != nil else { return }
            switch wv.fullscreenState {
            case .notInFullscreen:
                self.settling[id] = nil
                self.place(wv)
                self.tidyAfterFullscreen(wv)
            // Not while it is still entering: WebKit would drop that halfway and crash later, when
            // the view is released.
            case .inFullscreen where leave: wv.closeAllMediaPresentations(completionHandler: nil)
            default: break
            }
        }
        // Not from within WebKit's own change of state.
        settling[id] = wv.observe(\.fullscreenState) { _, _ in DispatchQueue.main.async(execute: check) }
        DispatchQueue.main.async(execute: check)
        guard leave else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self, weak wv] in
            // The page of an open tab hangs and never leaves: at least its window goes. The
            // observer stays, for when the page answers again. `end` sees to closed tabs.
            guard let self, let wv, self.settling[id] != nil, self.tab(for: wv) != nil, wv.window !== self.window else { return }
            self.place(wv)
        }
    }

    /// Puts a web view where its tab is now: into its pane, or off screen.
    private func place(_ wv: WKWebView) {
        let tab = tab(for: wv)
        if let tab, let pane = panes.first(where: { $0.tab === tab }) {
            if wv.superview !== pane.page {
                wv.frame = pane.page.bounds
                pane.page.addSubview(wv)
            }
        } else {
            wv.removeFromSuperview()
            if let tab { updateKeepAlive(tab) }
        }
        // WebKit gives the view that leaves fullscreen the keyboard; without it nothing has it.
        if window.firstResponder === window { focusPage() }
    }

    /// WebKit's last step out of fullscreen, a moment after the state says it is done, takes away
    /// the picture that stood in for the page. It needs the web view for that, and is skipped
    /// when the page's process has ended: Lean keeps the view until then and looks after it.
    private func tidyAfterFullscreen(_ wv: WKWebView) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            withExtendedLifetime(wv) {
                guard let self, self.settling.isEmpty,
                      !self.allTabs.contains(where: { $0.webView.map { $0.fullscreenState != .notInFullscreen } ?? false }) else { return }
                for box in self.panes.map(\.page) as [NSView] + [self.parking] {
                    for v in box.subviews where String(describing: type(of: v)) == "WKFullScreenPlaceholderView" {
                        v.removeFromSuperview()
                        box.needsLayout = true
                    }
                }
                if self.window.firstResponder === self.window { self.focusPage() }
            }
        }
    }

    private func inspector(_ command: String) {
        guard let wv = current?.webView else { return }
        let getter = Selector(("_inspector"))
        guard wv.responds(to: getter), let insp = wv.perform(getter)?.takeUnretainedValue() as? NSObject else {
            flash("developer tools unavailable; right-click the page and choose Inspect Element")
            return
        }
        let sel = Selector((command))
        if insp.responds(to: sel) { insp.perform(sel) } else if insp.responds(to: Selector(("show"))) { insp.perform(Selector(("show"))) }
    }

    /// Throws the tab's web view and its web process away and loads the page again. Works on a page
    /// that hangs, because nothing is asked of the page.
    private func restart(_ tab: Tab) {
        guard tab.webView != nil else { return }
        suspend(tab)
        tab.interactionState = nil
        tab.unresponsive = false
        if tab === current { select(tab) } else if let pane = panes.first(where: { $0.tab === tab }) { show(tab, in: pane) }
        flash("tab restarted")
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        processEnded(webView, why: "page process ended")
    }

    /// Private WebKit delegate call that says why the page's process ended; WebKit calls it
    /// instead of the public one above when it is there. 0 is too much memory, 1 too much CPU in
    /// the background, 2 asked for by Lean, 3 a crash or a kill by macOS (memory pressure).
    @objc(_webView:webContentProcessDidTerminateWithReason:)
    func webProcessEnded(_ webView: WKWebView, reason: Int) {
        let why = [0: "page process used too much memory, ended by WebKit",
                   1: "page process used too much CPU in the background, ended by WebKit",
                   2: "page process ended",
                   3: "page process crashed or was ended by macOS"][reason] ?? "page process ended (reason \(reason))"
        processEnded(webView, why: why)
    }

    private func processEnded(_ webView: WKWebView, why: String) {
        guard let tab = tab(for: webView) else { return }
        tidyAfterFullscreen(webView)
        // A crashed page stays blank otherwise. Reload the tabs on screen and those of `keepAlive`
        // sites (at most once a minute, should a page crash again and again), put others to sleep.
        suspend(tab)
        tab.interactionState = nil
        tab.unresponsive = false
        if !isVisible(tab), config.keepsAlive(tab.url), Date().timeIntervalSince(tab.revived) > 60 {
            tab.revived = Date()
            wake(tab)
            updateKeepAlive(tab)
            log(displayTitle(tab) + ": " + why + "; loaded again in the background (keepAlive)")
            refresh()
        } else if tab === current {
            select(tab)
            flash(displayTitle(tab) + ": " + why + "; reloaded")
        } else if let pane = panes.first(where: { $0.tab === tab }) {
            show(tab, in: pane)
            log(displayTitle(tab) + ": " + why + "; reloaded")
            refresh()
        } else {
            log(displayTitle(tab) + ": " + why + "; reloads when shown")
            refresh()
        }
    }

    /// Private WebKit delegate calls: the page's process stopped answering, or answers again.
    @objc(_webViewWebProcessDidBecomeUnresponsive:)
    func webProcessUnresponsive(_ webView: WKWebView) {
        guard let tab = tab(for: webView) else { return }
        tab.unresponsive = true
        if tab === current { message = "page not responding: gX or Cmd+Shift+R restarts it" }
        refresh()
    }

    @objc(_webViewWebProcessDidBecomeResponsive:)
    func webProcessResponsive(_ webView: WKWebView) {
        guard let tab = tab(for: webView), tab.unresponsive else { return }
        tab.unresponsive = false
        if tab === current, message?.hasPrefix("page not responding") == true { message = nil }
        refresh()
    }

    // MARK: palette

    private func showPalette(text: String, newTab: Bool, inputFirst: Bool, placeholder: String, remote: String? = nil) {
        paletteNewTab = newTab
        let colors = workspaceColors
        func row(_ tab: Tab, _ place: String) -> PaletteItem {
            // Same dot as the sidebar: the Jira status colour where there is one.
            let jira = tab.webView != nil || config.jiraStatusWhenSuspended ? tab.jiraStatus : nil
            let look = jira.map { self.jiraLook($0) }
            var item = PaletteItem(title: displayTitle(tab), detail: (jira.map { $0.name + " · " } ?? "") + tab.url,
                                   color: look?.color ?? color(of: tab), target: .tab(tab))
            // A bookmarked tab has the star; an issue keeps its status sign with the star behind it.
            if let look { item.sign = look.sign + (isBookmarked(tab.url) ? " ★" : "") } else if isBookmarked(tab.url) { item.sign = "★" }
            item.badge = marks(tab.url, on: theme.sidebar, dimmed: false, lineFont: paletteFont, compact: true)
            item.badgeName = markNames(tab.url)
            if !place.isEmpty {
                // The workspace as a tag at the end of the row, each in its own colour.
                let at = workspaces.firstIndex { $0.name == place } ?? 0
                item.tag = badge(place, colors.indices.contains(at) ? colors[at] : theme.accent, on: theme.sidebar,
                                 dimmed: false, lineFont: paletteFont)
                item.badgeName += " " + place
            }
            return item
        }
        // With several workspaces every row says where its tab is, the one on screen too:
        // the same page can be open in more than one.
        let here = workspaces.count > 1 ? workspaces[workspaceIndex].name : ""
        var items = groups.flatMap { $0 }.map { row($0, here) }
        // Tabs of the other workspaces can be found too; picking one switches there.
        // A hidden workspace is left out: its tabs are only found while it is on screen itself.
        for (i, w) in workspaces.enumerated() where i != workspaceIndex && !w.hidden {
            items.append(contentsOf: w.tabs.map { row($0, w.name) })
        }
        for p in config.projects {
            for r in p.rules {
                for u in r.urls where !u.isEmpty {
                    var item = PaletteItem(title: "→ " + (r.label ?? p.name), detail: u,
                                           color: NSColor(hex: p.color), target: .url(u))
                    item.badge = marks(u, on: theme.sidebar, dimmed: false, lineFont: paletteFont, compact: true)
                    item.badgeName = markNames(u)
                    items.append(item)
                }
            }
        }
        // The tab search also asks Jira, Confluence and MirACLe; what they find is added below the tabs as
        // it arrives. `remote`: a search asked for by its own key (its prefix), which counts for
        // this one search even with its setting off.
        let searches = inputFirst ? [] : RemoteSearch.all(config, asked: remote)
        // Bookmarks: listed with the tabs only if the setting says so; else behind the prefix "b ".
        let saved = inputFirst ? [] : Bookmarks.load()
        let base = items
        if config.bookmarksInSearch { items += Bookmarks.find("", in: saved).map { bookmarkRow($0) } }
        let withAll = items
        var showsBookmarks = false
        palette.onType = searches.isEmpty && saved.isEmpty ? nil : { [weak self] typed in
            guard let self else { return }
            if !saved.isEmpty, let query = Bookmarks.query(in: typed.trimmingCharacters(in: .whitespaces)) {
                // The typed text stands in their rows, so the list's own filter keeps them.
                let rows = Bookmarks.find(query, in: saved).map { b -> PaletteItem in
                    var item = self.bookmarkRow(b)
                    item.late = true
                    item.badgeName += " " + typed
                    return item
                }
                showsBookmarks = true
                self.palette.replaceSource(base + rows)
                return
            }
            if showsBookmarks {
                showsBookmarks = false
                self.palette.replaceSource(withAll)
            }
            if !searches.isEmpty { self.searchRemote(typed, in: searches, under: withAll) }
        }
        let hint = RemoteSearch.hint(searches)
            + (saved.isEmpty ? "" : "   ·   " + Bookmarks.prefix + "text: bookmarks")
        palette.show(source: items, text: text, placeholder: placeholder + hint, inputFirst: inputFirst)
        // The prefix stays; what is typed goes behind it.
        if remote != nil { palette.cursorToEnd() }
    }

    private var remoteTimer: Timer?
    private var remoteTasks: [URLSessionDataTask] = []
    /// For the search in Jira, Confluence and MirACLe and for gJ only: no cache, no cookie store of its own, and no
    /// redirects, so the cookies never travel to another address than the one asked.
    private lazy var remoteSession = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)

    /// A GET to `url` with the cookies a browser would send there: the host's, those marked Secure
    /// only over https, those bound to a path only below it. nil when there are none.
    private func remoteRequest(_ url: URL, cookies all: [HTTPCookie], timeout: TimeInterval) -> URLRequest? {
        guard let host = url.host else { return nil }
        let cookies = all.filter { c in
            let d = c.domain.hasPrefix(".") ? String(c.domain.dropFirst()) : c.domain
            guard host == d || host.hasSuffix("." + d) else { return false }
            if c.isSecure, url.scheme != "https" { return false }
            return c.path.isEmpty || c.path == "/" || url.path.hasPrefix(c.path)
        }
        guard !cookies.isEmpty else { return nil }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpShouldHandleCookies = false
        request.setValue(HTTPCookie.requestHeaderFields(with: cookies)["Cookie"], forHTTPHeaderField: "Cookie")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    /// Asks Jira (prefix `j `), Confluence (`c `) or MirACLe (`m `, its tickets and its pages) for
    /// what follows the prefix and lists what it finds under the rows of the tab search. Text
    /// without a prefix is never sent anywhere: a tab search can be for something private. The
    /// request carries the cookies Lean's own store has for that host and goes there only; without
    /// a sign-in nothing is asked.
    private func searchRemote(_ text: String, in searches: [RemoteSearch], under base: [PaletteItem]) {
        remoteTimer?.invalidate()
        remoteTasks.forEach { $0.cancel() }
        remoteTasks = []
        let typed = text.trimmingCharacters(in: .whitespaces)
        let asks = searches.compactMap { search -> (search: RemoteSearch, query: String, ask: RemoteSearch.Request)? in
            guard let query = search.query(in: typed), let ask = search.request(for: query) else { return nil }
            return (search, query, ask)
        }
        guard !asks.isEmpty else { return }
        // Not on every key: only once the typing pauses.
        remoteTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.webConfig.websiteDataStore.httpCookieStore.getAllCookies { [weak self] all in
                guard let self, self.palette.isOpen else { return }
                // The rows of each search, so they keep their order whichever answers first.
                var rows = asks.map { _ in [PaletteItem]() }
                var empty = 0
                for (i, (search, query, ask)) in asks.enumerated() {
                    guard var request = self.remoteRequest(ask.url, cookies: all, timeout: 8) else { continue }
                    if let body = ask.body {
                        request.httpMethod = "POST"
                        request.httpBody = body
                        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                        request.setValue("no-check", forHTTPHeaderField: "X-Atlassian-Token")
                    }
                    let task = self.remoteSession.dataTask(with: request) { [weak self] data, response, _ in
                        let status = (response as? HTTPURLResponse)?.statusCode
                        // A question the other side refuses, such as a JQL with a name Jira knows no
                        // one by, is said in the status line.
                        let problem = status == 400 ? data.flatMap { RemoteSearch.problem(in: $0) }.map { search.name + ": " + $0 } : search.signIn(status: status)
                        if let problem {
                            DispatchQueue.main.async { if self?.palette.isOpen == true { self?.flash(problem) } }
                            return
                        }
                        guard let data, status == 200, let found = search.hits(in: data, of: ask) else { return }
                        DispatchQueue.main.async {
                            guard let self, self.palette.isOpen else { return }
                            // What is open as a tab is in the list already.
                            let open = Set(self.allTabs.map { self.pageKey($0.url) ?? $0.url })
                            rows[i] = found.filter { !open.contains(self.pageKey($0.address) ?? $0.address) }.prefix(12).map { hit -> PaletteItem in
                                var item = PaletteItem(title: hit.title, detail: search.name + " · " + hit.address,
                                                       color: self.theme.dim, target: .url(hit.address))
                                item.sign = search.sign
                                item.late = true
                                // The other side matches more loosely than the list filters; the typed text keeps its rows in.
                                item.badgeName = typed
                                return item
                            }
                            self.palette.replaceSource(base + rows.flatMap { $0 })
                            // Said in the status line, so an empty list is not taken for a search that did not run.
                            if found.isEmpty { empty += 1 }
                            if empty == asks.count { self.flash(search.nothing + query) }
                        }
                    }
                    self.remoteTasks.append(task)
                    task.resume()
                }
            }
        }
    }

    // MARK: kittens

    /// Rains kittens over the window for 5 seconds. Clicks and keys pass through to what is below.
    private func showKittens() {
        guard let content = window.contentView, !content.subviews.contains(where: { $0 is KittenView }) else { return }
        let view = KittenView(frame: content.bounds)
        view.autoresizingMask = [.width, .height]
        view.wantsLayer = true
        let emitter = CAEmitterLayer()
        emitter.frame = view.bounds
        emitter.emitterShape = .line
        emitter.emitterPosition = CGPoint(x: view.bounds.midX, y: view.bounds.maxY + 40)
        emitter.emitterSize = CGSize(width: view.bounds.width, height: 1)
        emitter.emitterCells = ["🐱", "🐈", "😺", "😸", "😻", "🐈‍⬛"].compactMap { kitten in
            let size = NSSize(width: 72, height: 72)
            let image = NSImage(size: size, flipped: false) { rect in
                let text = NSAttributedString(string: kitten, attributes: [.font: NSFont.systemFont(ofSize: 56)])
                let s = text.size()
                text.draw(at: NSPoint(x: rect.midX - s.width / 2, y: rect.midY - s.height / 2))
                return true
            }
            guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
            let cell = CAEmitterCell()
            cell.contents = cg
            cell.contentsScale = 2
            cell.birthRate = 2.5
            cell.lifetime = 7
            cell.velocity = 200
            cell.velocityRange = 90
            cell.yAcceleration = -160
            cell.emissionLongitude = -.pi / 2      // downwards
            cell.emissionRange = 0.5
            cell.spin = 0
            cell.spinRange = 2.5
            cell.scale = 0.9
            cell.scaleRange = 0.4
            return cell
        }
        // Start as if it had been raining for a moment, so the screen is not empty at first.
        emitter.beginTime = CACurrentMediaTime() - 1
        view.layer?.addSublayer(emitter)
        content.addSubview(view)
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.4
                view.animator().alphaValue = 0
            }, completionHandler: { view.removeFromSuperview() })
        }
    }

    // MARK: `:` commands

    /// Action and fixed argument of a `commands` entry such as "closeTab" or "openNewTab https://host/%s".
    private func showCommands(text: String = "") {
        let table = config.commands
        var items = table.keys.sorted().map {
            PaletteItem(title: $0, detail: table[$0] ?? "", color: nil, target: .command($0))
        }
        // Every action is a command under its own name as well.
        for a in Action.allCases where table[a.rawValue] == nil && a != .command {
            items.append(PaletteItem(title: a.rawValue, detail: "action", color: nil, target: .command(a.rawValue)))
        }
        // `:bo text` suggests the matching bookmarks while typing, `:b text` the matching tabs.
        let saved = Bookmarks.load()
        paletteNewTab = true
        palette.onArgument = { [weak self] word, rest in
            guard let self, case .run(let action, _) = self.config.command(word, typed: "") else { return nil }
            if action == .bookmarks { return Bookmarks.find(rest, in: saved).map { self.bookmarkRow($0) } }
            if action == .tabSearch {
                let words = rest.lowercased().split(separator: " ")
                let others = self.workspaces.enumerated().filter { $0.offset != self.workspaceIndex && !$0.element.hidden }.flatMap { $0.element.tabs }
                return (self.groups.flatMap { $0 } + others).filter { t in
                    let hay = (t.title + " " + t.url).lowercased()
                    return words.allSatisfy { hay.contains($0) }
                }.map { PaletteItem(title: self.displayTitle($0), detail: $0.url, color: self.color(of: $0), target: .tab($0)) }
            }
            return nil
        }
        palette.show(source: items, text: text, placeholder: ":", inputFirst: false, command: true)
        if !text.isEmpty { palette.cursorToEnd() }
    }

    /// - Parameters:
    ///   - name: a key of `commands`, or an action name
    ///   - typed: what followed the command word
    private func runCommand(_ name: String, typed: String) {
        switch config.command(name, typed: typed) {
        case .run(let action, let argument): run(action, argument: argument)
        case .failed(let message): flash(message)
        }
    }

    private func picked(_ item: PaletteItem, text: String) {
        let url: String
        switch item.target {
        case .command(let name):
            let rest = text.split(separator: " ", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
            runCommand(name, typed: rest.trimmingCharacters(in: .whitespaces))
            return
        case .tab(let tab):
            reveal(tab, bring: true)
            return
        case .url(let u):
            url = u
            closeOverview()
        case .input:
            url = resolve(text)
            closeOverview()
        case .pick(let i):
            if pickingClosed {
                restoreClosed(at: i)
                return
            }
            if pickingMessages {
                if i < messageLog.count { copy(messageLog[i].text, flash: "copied message") }
                return
            }
            if pickingDownloads {
                if i >= 0, i < downloadChoices.count { useDownload(downloadChoices[i], .open) }
                // Folder rows count down from -1.
                if i < 0, -i - 1 < downloadFolders.count { NSWorkspace.shared.open(downloadFolders[-i - 1]) }
                return
            }
            return
        }
        if paletteNewTab || current == nil {
            if singleTab(for: url) == nil, let has = openPage(for: url) { _ = showDuplicate(has); return }
            select(newTab(url: url))
        } else if let c = current {
            navigate(c, to: url)
            focusPage()
        }
    }

    /// Opens the closed tab at this place of the list again, with its back and forward history
    /// if it was closed since the start.
    private func restoreClosed(at i: Int) {
        guard i >= 0, i < closed.count else { return }
        let c = closed.remove(at: i)
        // A once-only site that is open again by now: its tab is shown, and stays as it is.
        if let has = singleTab(for: c.tab.url) { _ = showSingle(has); return }
        if config.noDuplicates, let key = pageKey(c.tab.url), let has = tabs.first(where: { pageKey($0.url) == key }) {
            closed.insert(c, at: i)
            _ = showDuplicate(has)
            return
        }
        let tab = newTab(url: c.tab.url, title: c.tab.title)
        tab.group = c.tab.group
        tab.kind = c.tab.kind
        tab.interactionState = c.state
        if let u = c.tab.mediaURL, let t = c.tab.mediaTime, let d = c.tab.mediaDuration { tab.mediaPosition = (u, t, d) }
        if let name = c.tab.jiraStatus, let color = c.tab.jiraColor.flatMap({ NSColor(hex: $0) }) {
            tab.jiraStatus = (name, color)
        }
        select(tab)
    }

    // MARK: memory of the live tabs

    /// Megabytes of physical memory a process holds, the number Activity Monitor shows; nil if unreadable.
    private static func footprint(_ pid: pid_t) -> Double? {
        var info = rusage_info_v2()
        let ok = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
        }
        return ok == 0 ? Double(info.ri_phys_footprint) / 1_048_576 : nil
    }

    /// The process that runs a tab's page, as WebKit names it; nil for a suspended tab.
    private func pagePid(_ tab: Tab) -> pid_t? { tab.webView.flatMap { pagePid($0) } }

    private func pagePid(_ wv: WKWebView) -> pid_t? {
        guard wv.responds(to: Selector(("_webProcessIdentifier"))),
              let pid = wv.value(forKey: "_webProcessIdentifier") as? Int, pid > 0 else { return nil }
        return pid_t(pid)
    }

    /// Whether the list on screen is the memory list, where Cmd+Backspace frees a tab's memory.
    private var listingMemory = false

    /// `:mem`: the live tabs with the memory of their page, the heaviest first. Return goes to
    /// the tab; Cmd+Backspace suspends it, or restarts it if it is on screen.
    private func memoryPalette() {
        let rows = memoryRows()
        guard !rows.items.isEmpty else { flash("no live tab's memory can be read"); return }
        pickingDownloads = false
        pickingMessages = false
        pickingClosed = false
        palette.onFilter = nil
        palette.onType = nil
        palette.show(source: rows.items, text: "", placeholder: String(format: "Live tabs by memory, %.0f MB in all   ⏎ go to tab   ⌘⌫ free it", rows.total),
                     inputFirst: false, input: false)
        listingMemory = true
    }

    private func memoryRows() -> (items: [PaletteItem], total: Double) {
        // Tabs of a hidden workspace that is off screen stay out, as in the tab search.
        var seen: Set<pid_t> = []
        var total = 0.0
        var found: [(mb: Double, shared: Bool, tab: Tab)] = []
        for t in openTabs {
            guard let pid = pagePid(t), let mb = Browser.footprint(pid) else { continue }
            let first = seen.insert(pid).inserted
            if first { total += mb }
            found.append((mb, !first, t))
        }
        let items = found.sorted { $0.mb > $1.mb }.map { f -> PaletteItem in
            let size = String(format: "%5.0f MB", f.mb) + (f.shared ? " (shared)" : "")
            return PaletteItem(title: size + "   " + displayTitle(f.tab), detail: f.tab.url, color: color(of: f.tab), target: .tab(f.tab))
        }
        return (items, total)
    }

    // MARK: bookmarks

    /// The addresses that are bookmarked; their tabs carry a star in place of the dot.
    private lazy var bookmarked: Set<String> = Set(Bookmarks.load().map { bookmarkKey($0.url) })

    /// What makes two addresses the same page for a bookmark: the rule of the no-duplicates
    /// setting, so an empty `#` at the end, a trailing slash or a cache number make no difference.
    private func bookmarkKey(_ url: String) -> String { Grouping.pageKey(url, jiraHost: config.jiraHost, miracleHost: config.miracleHost) ?? url }

    private func isBookmarked(_ url: String) -> Bool { !bookmarked.isEmpty && bookmarked.contains(bookmarkKey(url)) }

    private func saveBookmarks(_ list: [Bookmark]) {
        Bookmarks.save(list)
        bookmarked = Set(list.map { bookmarkKey($0.url) })
        refresh()
    }

    /// `:bm words`: saves the page with these keywords; again on the same page adds keywords.
    private func bookmarkPage(_ words: String) {
        guard let c = current, !c.url.isEmpty, c.url != "about:blank" else { flash("no page to bookmark"); return }
        var list = Bookmarks.load()
        let was = Bookmarks.add(url: c.url, title: c.title, words: words, to: &list) { [unowned self] in self.bookmarkKey($0) }
        saveBookmarks(list)
        let kept = list.first { bookmarkKey($0.url) == bookmarkKey(c.url) }?.words.joined(separator: " ") ?? ""
        flash((was ? "bookmark updated" : "bookmarked") + (kept.isEmpty ? "; :bm keywords adds words to find it by" : ": " + kept))
    }

    /// A bookmark as a row: picking it opens the page, or shows its tab if it is open.
    private func bookmarkRow(_ b: Bookmark) -> PaletteItem {
        var item = PaletteItem(title: b.title.isEmpty ? b.url : b.title,
                               detail: (b.words.isEmpty ? "" : b.words.joined(separator: " ") + " · ") + b.url,
                               color: theme.accent, target: .url(b.url))
        item.sign = "★"
        // TEST, PROD or LOCAL in front of the title, as on tab rows.
        item.badge = marks(b.url, on: theme.sidebar, dimmed: false, lineFont: paletteFont, compact: true)
        item.badgeName = markNames(b.url)
        return item
    }

    /// Whether the list on screen is the list of bookmarks, where Cmd+Backspace removes one.
    private var listingBookmarks = false

    /// `:bo text`: one bookmark matches, it opens; several, they are listed; `:bo` lists all.
    private func openBookmark(_ query: String) {
        let all = Bookmarks.load()
        let found = Bookmarks.find(query, in: all)
        if all.isEmpty { flash("no bookmarks yet; :bm keywords saves this page"); return }
        if found.isEmpty { flash("no bookmark matches " + query); return }
        if found.count == 1, !query.trimmingCharacters(in: .whitespaces).isEmpty {
            if let has = duplicate(of: found[0].url) { _ = showDuplicate(has) } else { select(newTab(url: found[0].url, title: found[0].title)) }
            return
        }
        pickingDownloads = false
        pickingMessages = false
        pickingClosed = false
        palette.onFilter = nil
        palette.onType = nil
        paletteNewTab = true
        palette.show(source: found.map { bookmarkRow($0) }, text: "", placeholder: "Bookmarks, newest first   ⏎ open   ⌘⌫ remove", inputFirst: false, input: false)
        listingBookmarks = true
    }

    /// gx: the closed tabs, the one closed last on top. Return opens one again.
    private func closedPalette() {
        pickingDownloads = false
        pickingMessages = false
        pickingClosed = true
        palette.onFilter = nil
        let none = config.closedTabs == 0 ? "Closed tabs are not kept (Settings, Tabs)" : "No closed tabs"
        let empty = PaletteItem(title: none, detail: "", color: nil, target: .pick(Int.max))
        let items = closed.isEmpty ? [empty] : closed.enumerated().reversed().map { i, c in
            PaletteItem(title: c.tab.title.isEmpty ? c.tab.url : c.tab.title, detail: c.tab.url,
                        color: nil, target: .pick(i))
        }
        palette.show(source: items, text: "", placeholder: "Closed tabs, newest first   ⏎ open again", inputFirst: false, input: false)
    }
    private var pickingClosed = false

    /// g<: the messages the status line showed, newest first, since they are gone after two
    /// seconds. Return copies one.
    private func messagesPalette() {
        pickingDownloads = false
        pickingClosed = false
        pickingMessages = true
        palette.onFilter = nil
        let time = DateFormatter()
        time.dateFormat = "HH:mm:ss"
        let empty = PaletteItem(title: "No messages yet", detail: "", color: nil, target: .pick(Int.max))
        let items = messageLog.isEmpty ? [empty] : messageLog.enumerated().reversed().map { i, m in
            PaletteItem(title: m.text, detail: time.string(from: m.at), color: theme.dim, target: .pick(i))
        }
        palette.show(source: items, text: "", placeholder: "Messages of the status line   ⏎ copy", inputFirst: false, input: false)
    }

    // MARK: downloads palette

    private enum DownloadUse { case open, reveal, source, copyPath }

    /// The folders the downloads palette offers, as it was opened last.
    private var downloadFolders: [URL] = []

    /// ~/Downloads, or for an ephemeral test instance a folder in the temporary directory,
    /// so test runs do not leave files in the user's Downloads.
    private static let downloadsDir: URL = {
        if ProcessInfo.processInfo.environment["LEAN_EPHEMERAL"] == "1" {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lean-downloads", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir
        }
        return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
    }()

    /// gf: past downloads, newest first. Return opens the file, Cmd+Return shows it in Finder,
    /// Shift+Return opens the page it came from, Option+Return copies the path. Below them the
    /// Downloads folder and each project's folder; Return opens one in Finder.
    private func downloadsPalette() {
        downloadChoices = Downloads.load()
        pickingDownloads = true
        pickingMessages = false
        pickingClosed = false
        palette.onFilter = nil
        let now = Date()
        // An empty list still opens, so gf visibly answers; its one line does nothing.
        let empty = PaletteItem(title: "No downloads yet", detail: "gS saves what the tab shows", color: nil, target: .pick(Int.max))
        var items = downloadChoices.isEmpty ? [empty] : downloadChoices.enumerated().map { i, e in
            let color = e.group.flatMap { g in config.projects.first { $0.name == g } }.flatMap { NSColor(hex: $0.color) }
            return PaletteItem(title: (e.path as NSString).lastPathComponent, detail: Downloads.detail(e, now: now),
                               color: color, target: .pick(i))
        }
        let folders = Downloads.folders(base: Browser.downloadsDir, config: config)
        downloadFolders = folders.map { $0.url }
        // The folders come right after the newest download: Return still opens that download,
        // and the Downloads folder is one Ctrl+J away. Typing "folder" finds them too.
        let folderItems = folders.enumerated().map { k, f in
            PaletteItem(title: "📁 " + (k == 0 ? "Downloads folder" : f.name + " folder"), detail: Downloads.shortPath(f.url),
                        color: k == 0 ? nil : config.projects.first { $0.name == f.name }.flatMap { NSColor(hex: $0.color) },
                        target: .pick(-k - 1))
        }
        items.insert(contentsOf: folderItems, at: min(1, items.count))
        palette.show(source: items, text: "", placeholder: "Downloads   ⏎ open  ⌘⏎ Finder  ⇧⏎ page  ⌥⏎ copy path",
                     inputFirst: false, input: false)
    }

    /// gS: downloads what the tab shows (an image, a PDF, the page itself), with the tab's
    /// cookies, into the group folder and the gf list like any other download.
    private func saveCurrent() {
        guard let wv = current?.webView, let url = wv.url, ["http", "https", "file"].contains(url.scheme ?? "") else {
            flash("nothing to save")
            return
        }
        wv.startDownload(using: URLRequest(url: url)) { [weak self] download in download.delegate = self }
    }

    private func useDownload(_ e: DownloadEntry, _ use: DownloadUse) {
        let url = URL(fileURLWithPath: e.path)
        let exists = FileManager.default.fileExists(atPath: e.path)
        switch use {
        case .open:
            if exists { NSWorkspace.shared.open(url) } else { flash("file is gone: " + e.path) }
        case .reveal:
            if exists { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            else { NSWorkspace.shared.open(url.deletingLastPathComponent()) }
        case .source:
            if e.source.isEmpty { flash("page unknown") } else { select(newTab(url: e.source)) }
        case .copyPath:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(e.path, forType: .string)
            flash("copied " + e.path)
        }
    }

    // MARK: menu actions

    @objc func menuNewTab() { run(.openNewTab) }
    @objc func menuCloseTab() {
        // Cmd+W in the settings window closes that window, not a tab.
        if let key = NSApp.keyWindow, key !== window { key.performClose(nil) } else { run(.closeTab) }
    }
    @objc func menuSettings() { run(.settings) }
    @objc func menuExtensionPopup() { run(.extensionPopup) }
    @objc func menuPassbolt() { run(.passbolt) }
    @objc func menuNewWorkspace() { askWorkspaceName(nil) }
    @objc func menuSplitRight() { run(.splitRight) }
    @objc func menuSplitDown() { run(.splitDown) }
    @objc func menuPaneLeft() { run(.paneLeft) }
    @objc func menuPaneRight() { run(.paneRight) }
    @objc func menuPaneUp() { run(.paneUp) }
    @objc func menuPaneDown() { run(.paneDown) }
    @objc func menuClosePane() { run(.closePane) }
    @objc func menuCloseOtherPanes() { run(.closeOtherPanes) }

    // MARK: panes

    /// All panes on screen; one unless the page area was split. Nested NSSplitViews hold them.
    private lazy var panes: [PaneView] = [makePane(filling: true)]
    private lazy var focused: PaneView = panes[0]
    private static let maxPanes = 6

    private func makePane(filling: Bool) -> PaneView {
        let pane = PaneView(frame: container.bounds)
        pane.wantsLayer = true
        if filling {
            pane.autoresizingMask = [.width, .height]
            container.addSubview(pane)
        }
        return pane
    }

    private func isVisible(_ tab: Tab) -> Bool { panes.contains { $0.tab === tab } }

    /// Puts the tab's web view into the pane; the pane's previous tab goes off screen but stays live.
    private func show(_ tab: Tab, in pane: PaneView) {
        if tab.unseen {
            tab.unseen = false
            refresh()
        }
        if let old = pane.tab, old !== tab, let wv = old.webView { take(wv) }
        pane.tab = tab
        // Before the page goes in, so it gets its final size at once.
        pane.inset = pageFrame(of: tab)?.width ?? 0
        if tab.webView == nil { wake(tab) }
        if let wv = tab.webView, wv.superview !== pane.page {
            if wv.fullscreenState == .notInFullscreen {
                wv.frame = pane.page.bounds
                pane.page.addSubview(wv)
            } else {
                settleAfterFullscreen(wv, leave: false)
            }
        }
        if pane.page.subviews.count == 1 { pane.page.subviews[0].frame = pane.page.bounds }
    }

    /// Colour and width of the frame around a page on a test or production system; nil without one.
    private func pageFrame(of tab: Tab) -> (color: NSColor, width: CGFloat)? {
        guard config.frameWidth > 0, let env = environments(tab.url).first(where: { $0.framesPage }),
              let color = NSColor(hex: config.frameColor(of: env)) ?? NSColor(hex: env.color) else { return nil }
        return (color, CGFloat(config.frameWidth))
    }

    /// Frames a pane that shows a test or production system in that mark's colour, and outlines
    /// the focused pane while there is more than one. Among several panes the focused one has the
    /// thicker frame.
    private func markFocusedPane() {
        for p in panes {
            let inFocus = panes.count > 1 && p === focused
            let frame = p.tab.flatMap { pageFrame(of: $0) }
            // The full width also for a pane without the focus, so its page keeps its size when
            // the focus moves.
            p.inset = frame?.width ?? 0
            if let frame {
                p.layer?.borderColor = frame.color.cgColor
                // The focused pane has the full width; the others half, so the focus still shows.
                p.layer?.borderWidth = panes.count > 1 && !inFocus ? frame.width / 2 : frame.width
            } else {
                p.layer?.borderColor = theme.accent.cgColor
                p.layer?.borderWidth = inFocus ? 2 : 0
            }
        }
    }

    private func focus(_ pane: PaneView) {
        focused = pane
        if let tab = pane.tab { select(tab) }
    }

    private func focusClicked(_ e: NSEvent) {
        // The overview lies over all panes; a click there picks a card, not a pane.
        if overviewOpen { return }
        // A click on the tab search, which lies over the panes, is not a click into the pane under it.
        if palette.isOpen, let over = palette.superview, palette.frame.contains(over.convert(e.locationInWindow, from: nil)) { return }
        guard let content = container.superview,
              var view = container.hitTest(content.convert(e.locationInWindow, from: nil)) else { return }
        while !(view is PaneView), let up = view.superview { view = up }
        if let pane = view as? PaneView, pane !== focused { focus(pane) }
    }

    /// Splits the focused pane. The new pane shows the most recently used tab that is not on screen,
    /// or a new tab if every tab is.
    private func split(sideBySide: Bool) {
        guard panes.count < Browser.maxPanes else { flash("no more than \(Browser.maxPanes) panes"); return }
        let old = focused
        let other = tabs.filter { !isVisible($0) }.max { $0.lastUsed < $1.lastUsed } ?? newTab(url: config.homepage)
        let pane = makePane(filling: false)
        if let parent = old.superview as? NSSplitView, parent.isVertical == sideBySide,
           let i = parent.arrangedSubviews.firstIndex(of: old) {
            parent.insertArrangedSubview(pane, at: i + 1)
            equalize(parent)
        } else {
            let box = NSSplitView(frame: old.frame)
            box.isVertical = sideBySide
            box.dividerStyle = .thin
            if let parent = old.superview as? NSSplitView, let i = parent.arrangedSubviews.firstIndex(of: old) {
                old.removeFromSuperview()
                parent.insertArrangedSubview(box, at: i)
            } else {
                old.removeFromSuperview()
                box.frame = container.bounds
                box.autoresizingMask = [.width, .height]
                container.addSubview(box)
            }
            box.addArrangedSubview(old)
            box.addArrangedSubview(pane)
            equalize(box)
        }
        panes.insert(pane, at: (panes.firstIndex(of: old) ?? panes.count - 1) + 1)
        focused = pane
        select(other)
    }

    // MARK: saving and restoring the pane layout

    private func paneNode(_ view: NSView) -> PaneNode? {
        if let pane = view as? PaneView {
            guard let tab = pane.tab, let i = tabs.firstIndex(where: { $0 === tab }) else { return nil }
            return PaneNode(tab: i, focused: pane === focused ? true : nil)
        }
        guard let box = view as? NSSplitView else { return nil }
        let parts = box.arrangedSubviews.compactMap { paneNode($0) }
        guard parts.count == box.arrangedSubviews.count, parts.count > 1 else { return parts.first }
        let lengths = box.arrangedSubviews.map { Double(box.isVertical ? $0.frame.width : $0.frame.height) }
        let total = max(1, lengths.reduce(0, +))
        return PaneNode(sideBySide: box.isVertical, parts: parts, sizes: lengths.map { ($0 / total * 1000).rounded() / 1000 })
    }

    /// Rebuilds the saved splits. Returns false, leaving the single pane, if the layout does not fit
    /// the restored tabs (a tab index out of range or used twice, too many panes).
    private func restoreLayout(_ layout: PaneNode) -> Bool {
        var indexes: [Int] = []
        func collect(_ n: PaneNode) { if let t = n.tab { indexes.append(t) }; n.parts?.forEach(collect) }
        collect(layout)
        guard layout.parts != nil, indexes.count > 1, indexes.count <= Browser.maxPanes,
              Set(indexes).count == indexes.count, indexes.allSatisfy({ tabs.indices.contains($0) }) else { return false }
        var made: [PaneView] = []
        var target: PaneView?
        var sized: [(NSSplitView, [Double])] = []
        func build(_ n: PaneNode) -> NSView? {
            if let t = n.tab {
                let pane = makePane(filling: false)
                pane.tab = tabs[t]
                made.append(pane)
                if n.focused == true { target = pane }
                return pane
            }
            guard let parts = n.parts, parts.count > 1 else { return n.parts?.first.flatMap(build) }
            let box = NSSplitView(frame: container.bounds)
            box.isVertical = n.sideBySide ?? true
            box.dividerStyle = .thin
            for part in parts { if let v = build(part) { box.addArrangedSubview(v) } }
            if let sizes = n.sizes, sizes.count == parts.count { sized.append((box, sizes)) }
            return box
        }
        guard let root = build(layout) else { return false }
        panes.forEach { $0.removeFromSuperview() }
        root.frame = container.bounds
        root.autoresizingMask = [.width, .height]
        container.addSubview(root)
        panes = made
        focused = target ?? made[0]
        for pane in made where pane !== focused { if let tab = pane.tab { show(tab, in: pane) } }
        if let tab = focused.tab { select(tab) }
        // Divider positions need the final window size, which is known one turn later.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.window.layoutIfNeeded()
            for (box, sizes) in sized { self.setShares(box, sizes) }
        }
        return true
    }

    /// Sets the dividers of a split so that its parts get the given shares of the space.
    private func setShares(_ box: NSSplitView, _ shares: [Double]) {
        box.layoutSubtreeIfNeeded()
        let n = box.arrangedSubviews.count
        guard n > 1, shares.count == n else { return }
        let total = (box.isVertical ? box.bounds.width : box.bounds.height) - CGFloat(n - 1) * box.dividerThickness
        var position: CGFloat = 0
        for i in 0..<(n - 1) {
            position += total * CGFloat(shares[i])
            box.setPosition(position + CGFloat(i) * box.dividerThickness, ofDividerAt: i)
        }
    }

    /// Gives every part of a split the same share.
    private func equalize(_ box: NSSplitView) {
        box.layoutSubtreeIfNeeded()
        let n = box.arrangedSubviews.count
        guard n > 1 else { return }
        let total = (box.isVertical ? box.bounds.width : box.bounds.height) - CGFloat(n - 1) * box.dividerThickness
        for i in 0..<(n - 1) {
            box.setPosition((total / CGFloat(n)) * CGFloat(i + 1) + CGFloat(i) * box.dividerThickness, ofDividerAt: i)
        }
    }

    /// Removes a pane. Its tab stays open in the sidebar. A split left with one part is dissolved.
    private func closePane(_ pane: PaneView) {
        guard panes.count > 1, let i = panes.firstIndex(of: pane), let box = pane.superview as? NSSplitView else { return }
        if let wv = pane.tab?.webView { take(wv) }
        pane.tab = nil
        pane.removeFromSuperview()
        panes.remove(at: i)
        if box.arrangedSubviews.count == 1 {
            let only = box.arrangedSubviews[0]
            if let outer = box.superview as? NSSplitView, let at = outer.arrangedSubviews.firstIndex(of: box) {
                box.removeFromSuperview()
                outer.insertArrangedSubview(only, at: at)
            } else {
                box.removeFromSuperview()
                // The split view switched its parts to constraints; back to frame layout.
                only.translatesAutoresizingMaskIntoConstraints = true
                only.autoresizingMask = [.width, .height]
                container.addSubview(only)
                only.frame = container.bounds
                only.needsLayout = true
            }
        }
        if focused === pane {
            focused = panes[min(i, panes.count - 1)]
            if let tab = focused.tab { select(tab) }
        } else {
            markFocusedPane()
            refresh()
        }
        parkKeptAlive()
    }

    /// Moves the focus to the nearest pane in a direction (dy -1 is up).
    private func focusPane(dx: CGFloat, dy: CGFloat) {
        guard panes.count > 1 else { return }
        func center(_ p: PaneView) -> CGPoint {
            let r = p.convert(p.bounds, to: container)
            // The container is not flipped: larger y is further up.
            return CGPoint(x: r.midX, y: -r.midY)
        }
        let from = center(focused)
        var best: (PaneView, CGFloat)?
        for p in panes where p !== focused {
            let c = center(p)
            let along = (c.x - from.x) * dx + (c.y - from.y) * dy
            let across = abs((c.x - from.x) * dy) + abs((c.y - from.y) * dx)
            guard along > 1 else { continue }
            let score = along + across * 2
            if best == nil || score < best!.1 { best = (p, score) }
        }
        if let target = best?.0 { focus(target) }
    }

    // MARK: workspaces

    /// A set of tabs with its own folded groups and split layout. All workspaces share the logins.
    private struct Workspace {
        var name: String
        // The fields below are current only while the workspace is off screen. The one on screen
        // lives in `tabs`, `current`, `collapsed` and the panes.
        var tabs: [Tab] = []
        var current = 0
        var collapsed: Set<String> = []
        var layout: PaneNode?
        /// Left out of the tab search while another workspace is on screen, so its tabs do not
        /// show up by accident, in a screen share for example.
        var hidden = false
    }

    private static let firstWorkspace = "Main"
    private var workspaces = [Workspace(name: Browser.firstWorkspace)]
    private var workspaceIndex = 0
    /// Chips above the sidebar; hidden while there is a single workspace.
    private let strip = WorkspaceStrip(dragType: Browser.tabDragType)
    private var stripHeight: NSLayoutConstraint!

    /// The tabs of every workspace.
    private var allTabs: [Tab] {
        if workspaces.count == 1 { return tabs }
        return workspaces.enumerated().flatMap { $0.offset == workspaceIndex ? tabs : $0.element.tabs }
    }

    private func currentLayout() -> PaneNode? {
        panes.count > 1 ? container.subviews.first.flatMap { paneNode($0) } : nil
    }

    /// The colour of each workspace, in their order: for its chip and for its tag in the tab search.
    private var workspaceColors: [NSColor] {
        Grouping.distinctColors(workspaces.map { $0.name }).map { NSColor(hex: $0) ?? theme.accent }
    }

    private func updateStrip() {
        // The chip of the workspace on screen says when its list is narrowed by a filter.
        strip.names = workspaces.enumerated().map { i, w in
            w.name + (w.hidden ? " ⊘" : "") + (i == workspaceIndex && !tabFilter.isEmpty ? " ⌕" : "")
        }
        strip.colors = workspaceColors
        strip.active = workspaceIndex
        // A single workspace has no chip, except while a filter is on, so the sign has a place.
        let show = (workspaces.count > 1 || !tabFilter.isEmpty) && !sidebarScroll.isHidden
        strip.isHidden = !show
        stripHeight.constant = show ? WorkspaceStrip.height : 0
    }

    /// Index of the workspace with this name or number (from 1). An unknown name makes a new
    /// workspace if `make` is set.
    private func workspace(named text: String, make: Bool) -> Int? {
        let name = text.trimmingCharacters(in: .whitespaces)
        if name.isEmpty { return nil }
        if let n = Int(name) { return workspaces.indices.contains(n - 1) ? n - 1 : nil }
        if let i = workspaces.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) { return i }
        guard make else { return nil }
        workspaces.append(Workspace(name: String(name.prefix(24))))
        updateStrip()
        return workspaces.count - 1
    }

    /// `:ws name` switches to the workspace, making it if there is none of that name; `:ws 2`
    /// switches by position; `:ws` alone lists them.
    private func openWorkspace(_ text: String) {
        if text.trimmingCharacters(in: .whitespaces).isEmpty {
            flash(workspaces.enumerated().map { "\($0.offset + 1) \($0.element.name)" }.joined(separator: " · ")
                  + "   (:ws name switches or makes one)")
            return
        }
        guard let i = workspace(named: text, make: true) else { flash("no workspace " + text); return }
        switchWorkspace(to: i)
    }

    private func stepWorkspace(_ delta: Int) {
        guard workspaces.count > 1 else { flash("only one workspace; :ws name makes another"); return }
        switchWorkspace(to: (workspaceIndex + delta + workspaces.count) % workspaces.count)
    }

    /// Takes the workspace on screen off it and shows another one. Its tabs stay as they are,
    /// live or suspended, so coming back is immediate.
    private func switchWorkspace(to i: Int) {
        guard workspaces.indices.contains(i), i != workspaceIndex else { return }
        if palette.isOpen { palette.close() }
        hideFind()
        // An open overview stays and shows the tabs of the other workspace.
        let kept = keepOverview
        keepOverview = true
        defer { keepOverview = kept }
        workspaces[workspaceIndex].tabs = tabs
        workspaces[workspaceIndex].current = tabs.firstIndex { $0 === current } ?? 0
        workspaces[workspaceIndex].collapsed = collapsed
        workspaces[workspaceIndex].layout = currentLayout()
        for pane in panes {
            if let wv = pane.tab?.webView { take(wv) }
            pane.tab = nil
        }
        container.subviews.forEach { $0.removeFromSuperview() }
        panes = [makePane(filling: true)]
        focused = panes[0]
        current = nil
        workspaceIndex = i
        let next = workspaces[i]
        workspaces[i].tabs = []
        tabs = next.tabs
        collapsed = next.collapsed
        updateStrip()
        if tabs.isEmpty {
            select(newTab(url: config.homepage))
        } else if let layout = next.layout, restoreLayout(layout) {
            // The splits are back, with their tabs. A tab moved here since is in none of them.
            if tabs.indices.contains(next.current), !isVisible(tabs[next.current]) { select(tabs[next.current]) }
        } else {
            select(tabs[max(0, min(tabs.count - 1, next.current))])
        }
        if strip.isHidden { flash("workspace: " + next.name) }
    }

    /// Selects a tab, switching to its workspace first if it is in another one. With `bring`
    /// and the page area split into panes, the tab moves into the workspace on screen instead
    /// and opens in the pane in focus, so the panes stay.
    private func reveal(_ tab: Tab, bring: Bool = false) {
        if !tabs.contains(where: { $0 === tab }),
           let i = workspaces.indices.first(where: { $0 != workspaceIndex && workspaces[$0].tabs.contains { $0 === tab } }) {
            if bring, panes.count > 1 {
                takeOut(tab, ofWorkspace: i)
                tabs.append(tab)
                select(tab)
                flash("moved here from " + workspaces[i].name)
                scheduleSave()
                return
            }
            switchWorkspace(to: i)
        }
        if tabs.contains(where: { $0 === tab }) { select(tab) }
    }

    /// Removes a tab from a workspace that is off screen; the one selected there stays selected.
    private func takeOut(_ tab: Tab, ofWorkspace i: Int) {
        guard let at = workspaces[i].tabs.firstIndex(where: { $0 === tab }) else { return }
        workspaces[i].tabs.remove(at: at)
        // The saved splits name tabs by position, which has shifted.
        workspaces[i].layout = nil
        if workspaces[i].current > at { workspaces[i].current -= 1 }
    }

    /// Moves a tab of the workspace on screen into another one, where it becomes the selected tab.
    private func move(_ tab: Tab, toWorkspace i: Int) {
        guard workspaces.indices.contains(i), i != workspaceIndex,
              tabs.contains(where: { $0 === tab }) else { return }
        // A tab shown in another pane takes that pane with it.
        if let pane = panes.first(where: { $0.tab === tab }), pane !== focused { closePane(pane) }
        let next = neighbour(of: tab)
        if let wv = tab.webView { take(wv) }
        tabs.removeAll { $0 === tab }
        workspaces[i].tabs.append(tab)
        workspaces[i].current = workspaces[i].tabs.count - 1
        if tab === current {
            current = nil
            focused.tab = nil
            if next == nil, panes.count > 1 {
                closePane(focused)
            } else {
                select(next ?? newTab(url: config.homepage))
            }
        } else {
            refresh()
        }
        parkKeptAlive()
        flash("moved to " + workspaces[i].name)
    }

    /// Keeps a workspace out of the tab search of the other workspaces, or lets it in again.
    private func hideWorkspace(_ i: Int) {
        guard workspaces.indices.contains(i) else { return }
        workspaces[i].hidden.toggle()
        let name = workspaces[i].name
        flash(workspaces[i].hidden ? name + " is left out of the tab search while another workspace is on screen"
              : name + " is in the tab search again")
        updateStrip()
        scheduleSave()
    }

    private func renameWorkspace(_ i: Int, to text: String) {
        let name = String(text.trimmingCharacters(in: .whitespaces).prefix(24))
        guard workspaces.indices.contains(i) else { return }
        guard !name.isEmpty, Int(name) == nil else { flash("a workspace name is text, not empty and not a number"); return }
        if let taken = workspace(named: name, make: false), taken != i { flash("there is a workspace " + name); return }
        workspaces[i].name = name
        updateStrip()
        updateStatus()
        scheduleSave()
    }

    /// Closes a workspace; its tabs move to the one before it (the first one's to the second).
    /// Closes a workspace; its tabs move to `into`, without one to the workspace before it (the
    /// first one's to the second).
    private func closeWorkspace(_ i: Int, into target: Int? = nil) {
        guard workspaces.indices.contains(i) else { return }
        guard workspaces.count > 1 else { flash("the only workspace stays"); return }
        let into = target ?? (i == 0 ? 1 : i - 1)
        guard workspaces.indices.contains(into), into != i else { return }
        if i == workspaceIndex { switchWorkspace(to: into) }
        let moved = workspaces[i].tabs
        if into == workspaceIndex { tabs.append(contentsOf: moved) } else { workspaces[into].tabs.append(contentsOf: moved) }
        let name = workspaces[into].name
        workspaces.remove(at: i)
        if i < workspaceIndex { workspaceIndex -= 1 }
        updateStrip()
        refresh()
        flash("\(moved.count) tab\(moved.count == 1 ? "" : "s") moved to " + name)
    }

    /// Asks for a name in a small dialog: for a new workspace (nil) or to rename one.
    private func askWorkspaceName(_ i: Int?) {
        let alert = NSAlert()
        alert.messageText = i == nil ? "New workspace" : "Rename workspace"
        alert.informativeText = "Workspaces are separate sets of tabs. Logins are shared between them."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = i.map { workspaces[$0].name } ?? ""
        field.placeholderString = "Name"
        alert.accessoryView = field
        alert.addButton(withTitle: i == nil ? "Create" : "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        let answer = alert.runModal()
        focusPage()
        guard answer == .alertFirstButtonReturn else { return }
        if let i {
            renameWorkspace(i, to: field.stringValue)
        } else if Int(field.stringValue.trimmingCharacters(in: .whitespaces)) != nil {
            flash("a workspace name is text, not a number")
        } else {
            openWorkspace(field.stringValue)
        }
    }

    /// Right-click menu of a chip, or of the empty part of the strip (nil).
    private func workspaceMenu(_ i: Int?) -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, _ tag: Int) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.tag = tag
            menu.addItem(item)
        }
        if let i {
            add("Rename…", #selector(menuRenameWorkspace(_:)), i)
            add("Keep Out of the Tab Search", #selector(menuHideWorkspace(_:)), i)
            menu.items.last?.state = workspaces[i].hidden ? .on : .off
            add("Close (tabs move to \(workspaces[i == 0 ? 1 : i - 1].name))", #selector(menuCloseWorkspace(_:)), i)
            menu.addItem(.separator())
        }
        add("New Workspace…", #selector(menuNewWorkspace), 0)
        return menu
    }

    @objc private func menuRenameWorkspace(_ sender: NSMenuItem) { askWorkspaceName(sender.tag) }
    @objc private func menuHideWorkspace(_ sender: NSMenuItem) { hideWorkspace(sender.tag) }
    @objc private func menuCloseWorkspace(_ sender: NSMenuItem) { closeWorkspace(sender.tag) }

    // MARK: Passbolt hand-off

    /// Clipboard change count right after the search term was copied, and when that was.
    private var passboltPending: (count: Int, at: Date)?
    private var clipboardTimer: Timer?

    /// Opens Passbolt in the browser that has its extension, with the page's host on the clipboard
    /// as the search term. Lean has no access to the vault; the password comes back by copy and paste.
    private func passboltLookup() {
        guard !config.passboltUrl.isEmpty, URL(string: config.passboltUrl) != nil else {
            flash("Passbolt: set passboltUrl in the config")
            return
        }
        var term = ""
        if let u = current.flatMap({ URL(string: $0.url) }), var host = u.host {
            if host.hasPrefix("www.") { host.removeFirst(4) }
            term = u.port.map { "\(host):\($0)" } ?? host
        }
        let board = NSPasteboard.general
        if !term.isEmpty {
            board.clearContents()
            board.setString(term, forType: .string)
        }
        passboltPending = (board.changeCount, Date())
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        // With a profile, a Chromium browser hands the arguments to its running instance.
        p.arguments = config.passboltProfile.isEmpty
            ? ["-a", config.passboltApp, config.passboltUrl]
            : ["-na", config.passboltApp, "--args", "--profile-directory=" + config.passboltProfile, config.passboltUrl]
        do { try p.run() } catch { flash("Passbolt: could not open \(config.passboltApp)"); return }
        flash(term.isEmpty ? "Passbolt opened" : "Passbolt: \"\(term)\" copied, paste it into the search")
    }

    /// Back in Lean after a look-up: if something was copied meanwhile (the password), wipe the
    /// clipboard after a delay, unless it has changed again by then.
    private func passboltReturned() {
        guard let pending = passboltPending else { return }
        if Date().timeIntervalSince(pending.at) > 300 { passboltPending = nil; return }
        let board = NSPasteboard.general
        let copied = board.changeCount
        guard copied != pending.count else { return }
        passboltPending = nil
        let seconds = max(5, config.clipboardClearSeconds)
        flash("clipboard will be cleared in \(seconds) s")
        clipboardTimer?.invalidate()
        clipboardTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(seconds), repeats: false) { [weak self] _ in
            guard board.changeCount == copied else { return }
            board.clearContents()
            self?.flash("clipboard cleared")
        }
    }
    @objc func menuDevTools() { run(.devTools) }
    @objc func menuDevConsole() { run(.devConsole) }
    @objc func menuRestartTab() { run(.restartTab) }
    @objc func menuRestoreTab() { run(.restoreTab) }
    @objc func menuOpenLocation() { run(.editUrl) }
    @objc func menuReload() { run(.reload) }
    @objc func menuDefaultBrowser() { run(.defaultBrowser) }

    /// A link from another program: a new tab in the workspace on screen, with Lean in front.
    /// Web addresses and local HTML files only.
    func openFromOutside(_ url: URL) {
        guard ["http", "https", "file"].contains(url.scheme?.lowercased() ?? "") else { return }
        select(newTab(url: url.absoluteString))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Asks macOS to open web links with Lean; macOS asks the user to confirm.
    private func makeDefaultBrowser() {
        let app = Bundle.main.bundleURL
        guard app.pathExtension == "app" else { flash("default browser: Lean must run as Lean.app"); return }
        NSWorkspace.shared.setDefaultApplication(at: app, toOpenURLsWithScheme: "http") { [weak self] error in
            DispatchQueue.main.async {
                self?.flash(error == nil ? "Lean opens web links now" : "default browser not changed: " + (error?.localizedDescription ?? ""))
            }
        }
    }
    @objc func menuZoomIn() { run(.zoomIn) }
    @objc func menuZoomOut() { run(.zoomOut) }
    @objc func menuZoomReset() { run(.zoomReset) }
    @objc func menuFind() { run(.find) }
    @objc func menuFindNext() { run(.findNext) }
    @objc func menuFindPrev() { run(.findPrev) }
    @objc func menuTabSearch() { run(.tabSearch) }
    @objc func menuToggleSidebar() { run(.toggleSidebar) }
    @objc func menuEditConfig() { NSWorkspace.shared.open(Config.file) }

    func windowWillClose(_ notification: Notification) { saveSession() }

    // MARK: page messages

    func userContentController(_ ucc: WKUserContentController, didReceive msg: WKScriptMessage) {
        guard let body = msg.body as? [String: Any] else { return }
        if body["type"] as? String == "media" {
            guard let frame = body["frame"] as? String, let on = body["playing"] as? Bool,
                  let tab = msg.webView.flatMap({ tab(for: $0) }) else { return }
            if on {
                if tab.playing.isEmpty { tab.playingSince = Date() }
                tab.playing[frame] = msg.frameInfo
                tab.resumable = []
                tab.pausedUnseen = false
            } else {
                tab.playing[frame] = nil
            }
            refresh()
            return
        }
        if body["type"] as? String == "mediaVideo" {
            guard let frame = body["frame"] as? String, let present = body["present"] as? Bool,
                  let tab = msg.webView.flatMap({ tab(for: $0) }) else { return }
            tab.videos[frame] = present ? msg.frameInfo : nil
            return
        }
        if body["type"] as? String == "mediaPosition" || body["type"] as? String == "mediaAsk" {
            guard config.resumeMedia, let url = body["url"] as? String, let duration = body["duration"] as? Double,
                  let web = msg.webView, let tab = tab(for: web) else { return }
            if let time = body["time"] as? Double {
                // Near the start or the end there is nothing to return to.
                let worth = time > 10 && time < duration - 10
                if worth { tab.mediaPosition = (url, time, duration) }
                else if let p = tab.mediaPosition, sameMedia(p.url, url) { tab.mediaPosition = nil }
                scheduleSave()
            } else {
                // Always answered, also with "nothing kept" (-1): the page reports positions only after it.
                let kept = tab.mediaPosition.flatMap { sameMedia($0.url, url) && abs($0.duration - duration) < 2 ? $0.time : nil }
                web.evaluateJavaScript("window.__leanMedia && window.__leanMedia.seek(\(kept ?? -1), \(duration))",
                                       in: msg.frameInfo, in: .defaultClient) { _ in }
            }
            return
        }
        // An extension's box in the page focused its field without having the keyboard (Proton
        // Pass's PIN): a script Lean runs counts as the user's doing, so the frame may take it.
        // The box asks again until it has the keyboard, so not while something of Lean's own has it.
        if body["type"] as? String == "focusWanted" {
            guard let web = msg.webView, web === current?.webView, !palette.isOpen, !findActive, !overviewOpen,
                  msg.frameInfo.securityOrigin.protocol.contains("extension") else { return }
            web.evaluateJavaScript("window.focus()",
                                   in: msg.frameInfo, in: .defaultClient) { _ in }
            return
        }
        guard body["type"] as? String == "focus",
              let editable = body["editable"] as? Bool,
              msg.webView === current?.webView, mode != .hint, mode != .visual, !insertForced, !palette.isOpen, !findActive, !overviewOpen else { return }
        let frame = body["frame"] as? String ?? ""
        let top = body["top"] as? Bool ?? true
        guard let tab = current else { return }
        if editable, config.insertsByHand(tab.url, msg.frameInfo.request.url?.absoluteString ?? "") {
            // A spreadsheet's hidden field: the keys stay Lean's until `i`.
            tab.heldField = frame
            insertFrame = nil
            setMode(.normal)
        } else if editable {
            tab.heldField = nil
            insertFrame = (frame, msg.frameInfo)
            setMode(.insert)
        } else if top || insertFrame == nil || insertFrame?.id == frame || tab.heldField == frame {
            // "No field" counts from the page itself or from the frame that had the field; from
            // another frame it can arrive after the field's own report and would undo it.
            insertFrame = nil
            if top || tab.heldField == frame { tab.heldField = nil }
            setMode(.normal)
        }
    }

    // MARK: navigation

    private func tab(for webView: WKWebView) -> Tab? { allTabs.first { $0.webView === webView } }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // Before the page loads, so an extension that is off there never gets into it.
        if action.targetFrame?.isMainFrame ?? true, let u = action.request.url { extensions { $0.navigating(to: u) } }
        if action.navigationType == .linkActivated, action.modifierFlags.contains(.command),
           let u = action.request.url {
            decisionHandler(.cancel)
            openBehind(u.absoluteString)
            return
        }
        if action.shouldPerformDownload {
            decisionHandler(.download)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        // "attachment" means save it, even when WebKit could show it: Pimcore downloads through a
        // hidden sandboxed frame, and showing the file there breaks its download.
        let disposition = (response.response as? HTTPURLResponse)?
            .value(forHTTPHeaderField: "Content-Disposition")?.lowercased() ?? ""
        let attachment = disposition.trimmingCharacters(in: .whitespaces).hasPrefix("attachment")
        if response.isForMainFrame, let tab = tab(for: webView) {
            tab.httpStatus = (response.response as? HTTPURLResponse)?.statusCode
        }
        decisionHandler(attachment || !response.canShowMIMEType ? .download : .allow)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let t = tab(for: webView) else { return }
        // The status request needs the loaded Jira page, so ask again once it is there.
        updateJira(t, force: true)
        if let status = t.httpStatus, status >= 400, let url = webView.url?.absoluteString {
            let script = ErrorPage.replaceScript(status: status, url: url, theme: theme.colors, config: config,
                                                 canGoBack: webView.canGoBack)
            webView.evaluateJavaScript(script, in: nil, in: .defaultClient)
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let e = error as NSError
        // -999: cancelled, 102: load turned into a download
        if e.code == NSURLErrorCancelled || (e.domain == "WebKitErrorDomain" && e.code == 102) { return }
        let tab = tab(for: webView)
        let failing = (e.userInfo[NSURLErrorFailingURLStringErrorKey] as? String)
            ?? (e.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.absoluteString ?? tab?.url ?? ""
        if let tab, !failing.isEmpty, failing != "about:blank" {
            tab.failedURL = failing
            tab.url = failing
        }
        let page = ErrorPage.html(kind: errorKind(e), reason: e.localizedDescription, url: failing,
                                  theme: theme.colors, config: config, canGoBack: webView.canGoBack)
        webView.loadHTMLString(page, baseURL: URL(string: failing))
    }

    /// What the error page says went wrong.
    private func errorKind(_ e: NSError) -> ErrorPage.Kind {
        guard e.domain == NSURLErrorDomain else { return .other }
        switch e.code {
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: return .noHost
        case NSURLErrorCannotConnectToHost: return .refused
        case NSURLErrorTimedOut: return .timedOut
        case NSURLErrorNotConnectedToInternet, NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff: return .offline
        case NSURLErrorNetworkConnectionLost: return .lost
        // -1200 and the certificate errors down to -1206
        case NSURLErrorClientCertificateRequired...NSURLErrorSecureConnectionFailed: return .insecure
        default: return .other
        }
    }

    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let method = challenge.protectionSpace.authenticationMethod
        guard method == NSURLAuthenticationMethodHTTPBasic || method == NSURLAuthenticationMethodHTTPDigest else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        let alert = NSAlert()
        alert.messageText = "Sign in to \(challenge.protectionSpace.host)"
        alert.informativeText = challenge.protectionSpace.realm ?? ""
        let user = NSTextField(frame: NSRect(x: 0, y: 30, width: 260, height: 24))
        let pass = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        user.placeholderString = "User"
        pass.placeholderString = "Password"
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 54))
        box.addSubview(user)
        box.addSubview(pass)
        alert.accessoryView = box
        alert.addButton(withTitle: "Sign in")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = user
        if alert.runModal() == .alertFirstButtonReturn {
            completionHandler(.useCredential, URLCredential(user: user.stringValue, password: pass.stringValue,
                                                            persistence: .forSession))
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    // MARK: UI delegate

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // A clicked link to a page that is open already: its tab, and no new window.
        if action.navigationType == .linkActivated, let u = action.request.url?.absoluteString {
            if let has = singleTab(for: u) { _ = showSingle(has); return nil }
            if let has = duplicate(of: u) { _ = showDuplicate(has); return nil }
        }
        // The page asked for a new window (target=_blank, window.open). It must use the given configuration.
        let tab = Tab(url: action.request.url?.absoluteString ?? "about:blank", title: "New tab")
        let wv = makeWebView(configuration)
        attach(wv, to: tab)
        if let opener = self.tab(for: webView), let i = tabs.firstIndex(where: { $0 === opener }) {
            tabs.insert(tab, at: i + 1)
        } else {
            tabs.append(tab)
        }
        extensions { $0.opened(tab) }
        select(tab)
        return wv
    }

    func webViewDidClose(_ webView: WKWebView) {
        if let t = tab(for: webView) { close(t) }
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = message
        alert.runModal()
        completionHandler()
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        completionHandler(alert.runModal() == .alertFirstButtonReturn)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        let alert = NSAlert()
        alert.messageText = prompt
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = defaultText ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        completionHandler(alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil)
    }

    /// Camera and microphone a site was allowed to use, as "host device"; kept until Lean quits.
    private var mediaAllowed: Set<String> = []

    /// A page asks for the camera or the microphone (a video call). Lean asks once per site and
    /// device until it quits; macOS asks once more, the first time, for Lean as a whole.
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        let devices: [String]
        switch type {
        case .camera: devices = ["camera"]
        case .microphone: devices = ["microphone"]
        case .cameraAndMicrophone: devices = ["camera", "microphone"]
        @unknown default: decisionHandler(.deny); return
        }
        let site = origin.host + (origin.port > 0 ? ":\(origin.port)" : "")
        let keys = devices.map { site + " " + $0 }
        if keys.allSatisfy({ mediaAllowed.contains($0) }) { decisionHandler(.grant); return }
        let alert = NSAlert()
        alert.messageText = "\(site) wants to use your \(devices.joined(separator: " and "))"
        alert.informativeText = "Allowed until Lean quits."
        alert.addButton(withTitle: "Allow")
        alert.addButton(withTitle: "Don't Allow")
        if alert.runModal() == .alertFirstButtonReturn {
            mediaAllowed.formUnion(keys)
            decisionHandler(.grant)
        } else {
            decisionHandler(.deny)
        }
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        completionHandler(panel.runModal() == .OK ? panel.urls : nil)
    }

    // MARK: downloads

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping (URL?) -> Void) {
        let base = Browser.downloadsDir
        // The tab it came from decides the folder: its sidebar group, unless that is "Other".
        let tab = download.webView.flatMap { wv in allTabs.first { $0.webView === wv } }
        let group = tab.map { groupName($0) }.flatMap { $0 == "Other" ? nil : $0 }
        let dir = Downloads.folder(base: base, group: group, config: config)
        let target = Downloads.target(in: dir, suggested: suggestedFilename, fallback: base)
        message = "downloading " + target.lastPathComponent
        updateStatus()
        downloadTargets[ObjectIdentifier(download)] = PendingDownload(
            target: target, source: tab?.url ?? download.originalRequest?.url?.absoluteString ?? "", group: group)
        completionHandler(target)
    }

    // MARK: MCP

    private static let mcpTools = McpProtocol.tools(image: "JPEG")

    /// Marks default keys, commands and menu entries that are new for the first few launches:
    /// a badge in the menu (macOS 14+), "NEW" on the Keys page, one line in the status bar.
    private func markNew() {
        var items = Novelty.items(keys: config.keys, commands: config.commands)
        var entries: [String: NSMenuItem] = [:]
        func walk(_ menu: NSMenu) {
            for item in menu.items where !item.isSeparatorItem {
                if let action = item.action, !item.title.isEmpty {
                    let id = "menu:" + NSStringFromSelector(action)
                    items[id] = item.title
                    entries[id] = item
                }
                if let sub = item.submenu { walk(sub) }
            }
        }
        if let menu = NSApp.mainMenu { walk(menu) }
        let marked = Novelty.launch(items)
        guard !marked.isEmpty else { return }
        if #available(macOS 14, *) {
            for id in marked { entries[id]?.badge = NSMenuItemBadge(string: "new") }
        }
        settings.newActions = Set(marked.filter { $0.hasPrefix("key:") }.compactMap { items[$0] })
        if let line = Novelty.summary(marked, items: items) { flash(line + "  (? lists all keys)") }
    }

    /// Loads the configured extensions in the background; problems show in the status line.
    private func startExtensions() {
        if #available(macOS 15.4, *), let h = extensionHost as? ExtensionHost {
            h.allTabs = { [weak self] in self?.allTabs ?? [] }
            h.activeTab = { [weak self] in self?.current }
            h.nsWindow = { [weak self] in self?.window }
            h.openTab = { [weak self] url, active in
                guard let self else { return nil }
                let t = self.newTab(url: url?.absoluteString ?? self.config.homepage)
                if active { self.select(t) }
                return t
            }
            h.activate = { [weak self] t in self?.reveal(t) }
            h.closeTab = { [weak self] t in self?.close(t) }
            h.loadURL = { [weak self] t, u in self?.navigate(t, to: u.absoluteString) }
            h.report = { [weak self] text in self?.flash(text) }
            h.isOff = { [weak self] url in self?.extensionsOff(url) ?? false }
            h.start(paths: config.extensions, inspectable: config.extensionsInspectable)
        }
    }

    private func startMcp() {
        guard config.mcpPort > 0, config.mcpPort < 65536 else { return }
        do {
            let token = try McpProtocol.loadToken()
            let server = McpServer(token: token, tools: Browser.mcpTools) { [weak self] name, args, reply in
                guard let self else { reply([["type": "text", "text": "browser is closing"]], true); return }
                self.mcpCall(name, args, reply)
            }
            try server.start(port: UInt16(config.mcpPort)) { [weak self] error in
                self?.message = "MCP server stopped: " + error
                self?.updateStatus()
            }
            mcp = server
        } catch {
            message = "MCP server not started: " + error.localizedDescription
            updateStatus()
        }
    }

    private func mcpInfo(_ tab: Tab) -> [String: Any] {
        var d: [String: Any] = [
            "id": tab.id, "title": tab.title, "url": tab.url,
            "live": tab.webView != nil, "current": tab === current,
            "project": placement(of: tab).name, "environment": markNames(tab.url)
        ]
        if let label = placement(tab.url).label { d["label"] = label }
        if workspaces.count > 1 {
            d["workspace"] = tabs.contains { $0 === tab } ? workspaces[workspaceIndex].name
                : workspaces.first { $0.tabs.contains { $0 === tab } }?.name ?? ""
        }
        if let st = tab.jiraStatus { d["jiraStatus"] = st.name }
        if let key = tab.jiraKey { d["jiraKey"] = key }
        if !tab.playing.isEmpty { d["playing"] = true }
        if let k = pageKey(tab.url), twice.contains(k), tabs.contains(where: { $0 === tab }) { d["duplicate"] = true }
        return d
    }

    private func mcpCall(_ name: String, _ args: [String: Any], _ reply: @escaping McpServer.Reply) {
        func ok(_ value: Any) { reply(McpProtocol.text(value), false) }
        func fail(_ text: String) { reply([["type": "text", "text": text]], true) }
        func target() -> Tab? {
            if let id = args["tab_id"] as? Int { return allTabs.first { $0.id == id } }
            return current
        }

        switch name {
        case "list_tabs":
            ok(allTabs.map { mcpInfo($0) })
        case "read_page":
            guard let tab = target() else { fail("no such tab"); return }
            guard !isExtensionPage(tab.url) else { fail("extension pages are not readable"); return }
            guard let wv = tab.webView else { fail("tab \(tab.id) is suspended; call select_tab first"); return }
            let limit = McpProtocol.readLimit(args)
            wv.evaluateJavaScript(McpProtocol.readScript, in: nil, in: .defaultClient) { result in
                guard case .success(let value) = result else { fail("could not read page"); return }
                let text = value as? String ?? ""
                ok(["id": tab.id, "title": tab.title, "url": tab.url, "loading": wv.isLoading,
                    "truncated": text.count > limit, "text": String(text.prefix(limit))])
            }
        case "open_url":
            guard let url = McpProtocol.webURL(args) else {
                fail("url must be an http or https URL")
                return
            }
            let show = args["select"] as? Bool ?? true
            if args["new_tab"] as? Bool ?? true || current == nil {
                let tab = newTab(url: url)
                if show { select(tab) }
                ok(mcpInfo(tab))
            } else if let c = current {
                navigate(c, to: url)
                ok(mcpInfo(c))
            }
        case "select_tab":
            guard let tab = target(), args["tab_id"] != nil else { fail("no such tab"); return }
            reveal(tab)
            ok(mcpInfo(tab))
        case "close_tab":
            guard let tab = target(), args["tab_id"] != nil else { fail("no such tab"); return }
            close(tab)
            ok(["closed": tab.id])
        case "screenshot":
            guard let tab = current, let wv = tab.webView else { fail("no current tab"); return }
            guard !isExtensionPage(tab.url) else { fail("extension pages are not readable"); return }
            let whole = args["window"] as? Bool ?? false
            wv.takeSnapshot(with: nil) { [weak self] image, error in
                var image = image
                if whole, let self, let page = image, let view = self.window.contentView,
                   let chrome = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    // The app draws its own views; the page comes from the web snapshot, since web content
                    // is rendered in another process. An open palette is hidden behind the page here.
                    view.cacheDisplay(in: view.bounds, to: chrome)
                    let full = NSImage(size: view.bounds.size)
                    full.lockFocus()
                    chrome.draw(in: view.bounds)
                    page.draw(in: wv.window === self.window ? wv.convert(wv.bounds, to: view) : self.container.frame)
                    full.unlockFocus()
                    image = full
                }
                guard let tiff = image?.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                      let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.6]) else {
                    fail("screenshot failed: " + (error?.localizedDescription ?? "no image"))
                    return
                }
                reply([["type": "image", "data": jpeg.base64EncodedString(), "mimeType": "image/jpeg"]], false)
            }
        default:
            fail("unknown tool: " + name)
        }
    }

    /// Where each running download is written, to mark the file when it is complete.
    private struct PendingDownload {
        var target: URL
        var source: String
        var group: String?
    }

    private var downloadTargets: [ObjectIdentifier: PendingDownload] = [:]

    func downloadDidFinish(_ download: WKDownload) {
        // Mark the file as downloaded from the internet, as Safari does, so macOS checks it
        // (Gatekeeper) before it is opened for the first time.
        guard let done = downloadTargets.removeValue(forKey: ObjectIdentifier(download)) else {
            flash("download finished")
            return
        }
        let value = String(format: "0081;%08x;Lean;", Int(Date().timeIntervalSince1970))
        _ = value.withCString { setxattr(done.target.path, "com.apple.quarantine", $0, strlen($0), 0, 0) }
        Downloads.record(DownloadEntry(path: done.target.path, source: done.source, group: done.group, date: Date()))
        let shown = done.group.map { "\($0)/" } ?? ""
        flash("downloaded \(shown)\(done.target.lastPathComponent)   gf lists downloads")
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        downloadTargets.removeValue(forKey: ObjectIdentifier(download))
        message = "download failed: " + error.localizedDescription
        updateStatus()
    }
}

/// Invisible view behind the page that holds the web views of `keepAlive` tabs while they are
/// off screen, so WebKit keeps their pages running. Lets every click through.
/// A web view that shows no tooltips while it waits in `parking`. A parked page is invisible and
/// gets no clicks, but WebKit still follows the mouse over it, so it showed its own tooltips over
/// the page on screen: titles from tabs of other workspaces.
final class LeanWebView: WKWebView {
    private var parked: Bool { superview is ParkingView }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        // A tooltip the page set while it was on screen goes with it.
        if parked { removeAllToolTips() }
    }

    /// WebKit's tooltip text (it owns its tooltip areas); none while parked.
    @objc(view:stringForToolTip:point:userData:)
    func parkedToolTip(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData: UnsafeMutableRawPointer?) -> String {
        if parked { return "" }
        let sel = #selector(parkedToolTip(_:stringForToolTip:point:userData:))
        guard let imp = class_getMethodImplementation(WKWebView.self, sel) else { return "" }
        typealias Original = @convention(c) (AnyObject, Selector, NSView, Int, NSPoint, UnsafeMutableRawPointer?) -> Unmanaged<NSString>?
        return unsafeBitCast(imp, to: Original.self)(self, sel, view, tag, point, userData)?.takeUnretainedValue() as String? ?? ""
    }
}

final class ParkingView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        alphaValue = 0
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func resizeSubviews(withOldSize oldSize: NSSize) { for v in subviews { v.frame = bounds } }
    override func accessibilityIsIgnored() -> Bool { true }
}

/// Overlay of the `kittens` action; lets every click through.
final class KittenView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
