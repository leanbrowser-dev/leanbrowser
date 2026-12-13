import AppKit
import CryptoKit
import Security
import WebKit

/// Whether a tab shows one of an extension's own pages (popup, settings, sign-in hand-off).
func isExtensionPage(_ url: String) -> Bool { url.hasPrefix("webkit-extension:") }

/// What Browser tells the extension host and asks of it; free of the macOS 15.4 types, so Browser
/// can hold a host while still running on older systems.
protocol ExtensionEvents: AnyObject {
    func opened(_ t: Tab)
    func closed(_ t: Tab)
    func activated(_ t: Tab, previous: Tab?)
    func changed(_ t: Tab)
    func performAction(_ name: String) -> String?
    func configuration(for url: String) -> WKWebViewConfiguration?
    func navigating(to url: URL)
    /// The window of the extension popup while it is open; keys typed meanwhile belong there.
    var popupWindow: NSWindow? { get }
}

/// Safari web extensions listed in `extensions`, run by WebKit's own extension support
/// (WKWebExtension, macOS 15.4 and later). Lean shows its one window and its tabs to them through
/// the small adapters below, opens their popup on `extensionPopup` and opens their pages in tabs.
///
/// Lean answers none of their native messages: those are meant for the app the extension came
/// with, and some carry secrets (Proton Pass sends its session there). They are dropped unread.
@available(macOS 15.4, *)
final class ExtensionHost: NSObject, WKWebExtensionControllerDelegate, ExtensionEvents {
    let controller: WKWebExtensionController
    private(set) var contexts: [WKWebExtensionContext] = []
    let window = ExtensionWindow()
    private var adapters: [Int: ExtensionTab] = [:]

    // Set by Browser.
    var allTabs: () -> [Tab] = { [] }
    var activeTab: () -> Tab? = { nil }
    var openTab: (URL?, Bool) -> Tab? = { _, _ in nil }
    var activate: (Tab) -> Void = { _ in }
    var closeTab: (Tab) -> Void = { _ in }
    var loadURL: (Tab, URL) -> Void = { _, _ in }
    var nsWindow: () -> NSWindow? = { nil }
    var report: (String) -> Void = { _ in }
    /// Whether extensions are to stay out of this address (`extensionsOff`).
    var isOff: (String) -> Bool = { _ in false }
    /// Hosts the extensions are currently denied.
    private var denied: Set<String> = []
    /// What was loaded from each configured path, to notice when its app is updated.
    private var loaded: [String: (ctx: WKWebExtensionContext, stamp: String)] = [:]
    private var reloading: Set<String> = []
    private var inspectable = false
    private var windowOpened = false
    private var watch: Timer?

    override init() {
        // Extension storage (and so a password manager's sign-in) lives in this store; a fixed
        // identifier keeps it across launches and apart from WebKit's default one.
        let id = UUID(uuidString: "5E1A7C3B-9D2F-4E8A-B6C1-0F3D2A1B9C77")!
        controller = WKWebExtensionController(configuration: .init(identifier: id))
        super.init()
        controller.delegate = self
        window.host = self
    }

    func adapter(_ t: Tab) -> ExtensionTab {
        if let a = adapters[t.id] { return a }
        let a = ExtensionTab(t, host: self)
        adapters[t.id] = a
        return a
    }

    /// The Safari web extension at `path`: the .appex itself, or the first one inside an app.
    static func appex(at path: String) -> URL? {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        if url.pathExtension == "appex" { return url }
        let plugins = url.appendingPathComponent("Contents/PlugIns")
        let found = (try? FileManager.default.contentsOfDirectory(at: plugins, includingPropertiesForKeys: nil)) ?? []
        return found.first { u in
            guard u.pathExtension == "appex", let info = Bundle(url: u)?.infoDictionary,
                  let ext = info["NSExtension"] as? [String: Any] else { return false }
            return ext["NSExtensionPointIdentifier"] as? String == "com.apple.Safari.web-extension"
        }
    }

    /// The developer team that signed the bundle, if its signature is intact. An unsigned or
    /// altered bundle is not loaded.
    static func team(of url: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), nil) == errSecSuccess
        else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return nil }
        return dict[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// Version and modification time of the extension's Info.plist; changes when its app is
    /// updated. Nil while the bundle is missing (in the middle of an update).
    static func stamp(of appex: URL) -> String? {
        let plist = appex.appendingPathComponent("Contents/Info.plist")
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: plist.path),
              let date = attrs[.modificationDate] as? Date,
              let info = NSDictionary(contentsOf: plist) else { return nil }
        let version = info["CFBundleVersion"] as? String ?? ""
        return "\(version) \(date.timeIntervalSince1970)"
    }

    /// Loads every configured extension. Runs after the window is up, off the start-up path.
    func start(paths: [String], inspectable: Bool = false) {
        let report = self.report
        self.report = { NSLog("Lean: %@", $0); report($0) }
        self.inspectable = inspectable
        for path in paths { load(path) }
        // An app update replaces the extension's files under the running one: its popup then
        // comes up empty. Checked once a minute and before the popup opens.
        watch = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.reloadUpdated() }
        }
    }

    /// Loads the extension at `path`, in place of the one loaded from there before if any.
    /// `done` runs once it is loaded. Returns false if loading could not start.
    @discardableResult
    private func load(_ path: String, replacing old: WKWebExtensionContext? = nil, done: (() -> Void)? = nil) -> Bool {
        guard let appex = Self.appex(at: path) else { report("extension not found: \(path)"); return false }
        guard let stamp = Self.stamp(of: appex), let team = Self.team(of: appex),
              let bundle = Bundle(url: appex), let bundleId = bundle.bundleIdentifier else {
            // During an update the bundle is half written: the old one stays, the next check tries again.
            if old == nil { report("extension not loaded, its signature is missing or broken: \(path)") }
            return false
        }
        reloading.insert(path)
        Task { @MainActor in
            defer { reloading.remove(path) }
            do {
                let ext = try await WKWebExtension(appExtensionBundle: bundle)
                let ctx = WKWebExtensionContext(for: ext)
                // Safari's id for the extension: its sites address it by this name.
                ctx.uniqueIdentifier = "\(bundleId) (\(team))"
                // A fixed address per extension keeps its storage (and sign-in) across launches and updates.
                let digest = Array(Insecure.MD5.hash(data: Data(ctx.uniqueIdentifier.utf8)))
                let uuid = NSUUID(uuidBytes: digest).uuidString.lowercased()
                ctx.baseURL = URL(string: "webkit-extension://\(uuid)/")!
                for p in ext.requestedPermissions { ctx.setPermissionStatus(.grantedExplicitly, for: p) }
                for m in ext.allRequestedMatchPatterns { ctx.setPermissionStatus(.grantedExplicitly, for: m) }
                for host in denied {
                    if let u = URL(string: "https://\(host)/") { ctx.setPermissionStatus(.deniedExplicitly, for: u) }
                }
                // `extensionsInspectable`: the extension's background page and popup show up in
                // Safari's Develop menu under Lean, for finding out why something fails. Off by default.
                ctx.isInspectable = inspectable
                if let old {
                    popover?.close()
                    try? controller.unload(old)
                    contexts.removeAll { $0 === old }
                }
                try controller.load(ctx)
                contexts.append(ctx)
                loaded[path] = (ctx, stamp)
                let name = ext.displayName ?? path
                NSLog("Lean: extension loaded: %@", name)
                if old != nil {
                    let version = ext.version.map { " \($0)" } ?? ""
                    report("\(name) was updated to\(version) and reloaded")
                }
                if !windowOpened {
                    windowOpened = true
                    controller.didOpenWindow(window)
                    controller.didFocusWindow(window)
                }
                // Tabs that were loading before the extension was: their hosts are settled now.
                for t in allTabs() { if let u = URL(string: t.url) { navigating(to: u) } }
                for t in allTabs() { ctx.didOpenTab(adapter(t)) }
                if let a = activeTab() { ctx.didActivateTab(adapter(a), previousActiveTab: nil) }
                done?()
            } catch {
                report("extension not loaded: \(path): \(error.localizedDescription)")
            }
        }
        return true
    }

    /// Reloads every extension whose app was updated since it was loaded. `then` runs once all
    /// of them are loaded again. Returns whether any is being reloaded.
    @discardableResult
    private func reloadUpdated(then: (() -> Void)? = nil) -> Bool {
        var pending = 0
        for (path, entry) in loaded where !reloading.contains(path) {
            guard let appex = Self.appex(at: path), let now = Self.stamp(of: appex), now != entry.stamp else { continue }
            let started = load(path, replacing: entry.ctx) {
                pending -= 1
                if pending == 0 { then?() }
            }
            if started { pending += 1 }
        }
        return pending > 0
    }

    /// Called before a tab loads an address: takes the extensions' access to its host away, or
    /// gives it back. WebKit keeps access per host, so the newest address of a host decides.
    func navigating(to url: URL) {
        guard !contexts.isEmpty, let host = url.host?.lowercased(), url.scheme == "http" || url.scheme == "https" else { return }
        let off = isOff(url.absoluteString)
        if off == denied.contains(host) { return }
        for ctx in contexts { ctx.setPermissionStatus(off ? .deniedExplicitly : .grantedExplicitly, for: url) }
        if off { denied.insert(host) } else { denied.remove(host) }
    }

    /// The configuration a tab showing `url` needs: an extension's own pages only load in its.
    func configuration(for url: String) -> WKWebViewConfiguration? {
        guard let u = URL(string: url), u.scheme == "webkit-extension" else { return nil }
        return controller.extensionContext(for: u)?.webViewConfiguration
    }

    // Events from Browser. The controller passes them to every loaded extension.
    func opened(_ t: Tab) { if !contexts.isEmpty { controller.didOpenTab(adapter(t)) } }
    func closed(_ t: Tab) {
        if !contexts.isEmpty, let a = adapters[t.id] { controller.didCloseTab(a, windowIsClosing: false) }
        adapters[t.id] = nil
    }
    func activated(_ t: Tab, previous: Tab?) {
        guard !contexts.isEmpty else { return }
        controller.didActivateTab(adapter(t), previousActiveTab: previous.map { adapter($0) })
    }
    func changed(_ t: Tab) {
        if !contexts.isEmpty, let a = adapters[t.id] { controller.didChangeTabProperties([.URL, .title, .loading], for: a) }
    }

    /// The toolbar button of the extension whose name contains `name` (the first one if empty).
    /// Returns an error text or nil.
    func performAction(_ name: String) -> String? {
        guard !contexts.isEmpty else { return "no extension loaded; add one under Settings → General → Extensions" }
        // An extension updated since it was loaded shows an empty popup: load the new one first.
        if reloadUpdated(then: { [weak self] in _ = self?.performAction(name) }) { return nil }
        let ctx = name.isEmpty ? contexts.first : contexts.first {
            ($0.webExtension.displayName ?? "").localizedCaseInsensitiveContains(name)
        }
        guard let ctx else { return "no extension called \(name)" }
        ctx.performAction(for: activeTab().map { adapter($0) })
        return nil
    }

    var loadedNames: [String] { contexts.map { $0.webExtension.displayName ?? $0.uniqueIdentifier } }

    // MARK: delegate

    func webExtensionController(_ c: WKWebExtensionController, openWindowsFor ctx: WKWebExtensionContext) -> [any WKWebExtensionWindow] {
        [window]
    }

    func webExtensionController(_ c: WKWebExtensionController, focusedWindowFor ctx: WKWebExtensionContext) -> (any WKWebExtensionWindow)? {
        window
    }

    func webExtensionController(_ c: WKWebExtensionController, openNewTabUsing cfg: WKWebExtension.TabConfiguration,
                                for ctx: WKWebExtensionContext,
                                completionHandler: @escaping ((any WKWebExtensionTab)?, (any Error)?) -> Void) {
        guard let t = openTab(cfg.url, cfg.shouldBeActive) else { completionHandler(nil, nil); return }
        completionHandler(adapter(t), nil)
    }

    /// Lean has one window: a new one becomes new tabs in it.
    func webExtensionController(_ c: WKWebExtensionController, openNewWindowUsing cfg: WKWebExtension.WindowConfiguration,
                                for ctx: WKWebExtensionContext,
                                completionHandler: @escaping ((any WKWebExtensionWindow)?, (any Error)?) -> Void) {
        for u in cfg.tabURLs { _ = openTab(u, true) }
        completionHandler(window, nil)
    }

    func webExtensionController(_ c: WKWebExtensionController, openOptionsPageFor ctx: WKWebExtensionContext,
                                completionHandler: @escaping ((any Error)?) -> Void) {
        _ = openTab(ctx.optionsPageURL, true)
        completionHandler(nil)
    }

    // Permissions: adding an extension to the list is the consent; what it asks for later is
    // granted the same way Safari grants an extension the user turned on for all websites.
    func webExtensionController(_ c: WKWebExtensionController, promptForPermissions p: Set<WKWebExtension.Permission>,
                                in tab: (any WKWebExtensionTab)?, for ctx: WKWebExtensionContext,
                                completionHandler: @escaping (Set<WKWebExtension.Permission>, Date?) -> Void) {
        completionHandler(p, nil)
    }

    func webExtensionController(_ c: WKWebExtensionController, promptForPermissionToAccess urls: Set<URL>,
                                in tab: (any WKWebExtensionTab)?, for ctx: WKWebExtensionContext,
                                completionHandler: @escaping (Set<URL>, Date?) -> Void) {
        completionHandler(urls, nil)
    }

    func webExtensionController(_ c: WKWebExtensionController, promptForPermissionMatchPatterns m: Set<WKWebExtension.MatchPattern>,
                                in tab: (any WKWebExtensionTab)?, for ctx: WKWebExtensionContext,
                                completionHandler: @escaping (Set<WKWebExtension.MatchPattern>, Date?) -> Void) {
        completionHandler(m, nil)
    }

    /// Shows the popup at the top right of the window.
    func webExtensionController(_ c: WKWebExtensionController, presentActionPopup action: WKWebExtension.Action,
                                for ctx: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        guard let pop = action.popupPopover, let view = nsWindow()?.contentView else { completionHandler(nil); return }
        let b = view.bounds
        pop.show(relativeTo: NSRect(x: b.maxX - 40, y: b.maxY - 4, width: 1, height: 1), of: view, preferredEdge: .minY)
        popover = pop
        // What is typed into the popup (Proton Pass's PIN) goes into the undo list of Lean's
        // window, which a popover shares. A web view takes its entries out of that list only when
        // it leaves its window, and WebKit lets go of the popup's web view without taking it out
        // of the popover, so Cmd+Z later called the freed web view and Lean crashed. Taken out of
        // the window as the popover closes (`popupClosing`), the web view removes its entries itself.
        NotificationCenter.default.addObserver(self, selector: #selector(popupClosing(_:)), name: NSPopover.willCloseNotification, object: pop)
        // The popup's page can arrive after the popover shows, and Lean's window can take the keys
        // back after the key or click that opened it. Proton Pass puts the cursor into its PIN
        // field only once its page has the focus, so the focus is handed over again for a moment,
        // until the page holds it. Never in another window and never once the popover is gone.
        func focus() {
            guard pop.isShown, let win = pop.contentViewController?.view.window else { return }
            guard let wv = action.popupWebView ?? webView(in: pop.contentViewController?.view) else { return }
            if !win.isKeyWindow { win.makeKey() }
            if let r = win.firstResponder as? NSView, r === wv || r.isDescendant(of: wv) { return }
            win.makeFirstResponder(wv)
        }
        focus()
        for delay in [0.0, 0.1, 0.25, 0.5, 0.8, 1.2, 1.6] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { focus() }
        }
        completionHandler(nil)
    }

    private weak var popover: NSPopover?

    /// The popup's popover starts closing: its web view leaves the window, so WebKit takes what
    /// was typed there out of the window's undo list while the web view still exists.
    @objc private func popupClosing(_ n: Notification) {
        NotificationCenter.default.removeObserver(self, name: NSPopover.willCloseNotification, object: n.object)
        (n.object as? NSPopover)?.contentViewController?.view.removeFromSuperview()
    }

    /// The first web view inside `view`, for a popup whose page was not ready when it showed.
    private func webView(in view: NSView?) -> WKWebView? {
        guard let view else { return nil }
        if let wv = view as? WKWebView { return wv }
        for sub in view.subviews { if let wv = webView(in: sub) { return wv } }
        return nil
    }

    var popupWindow: NSWindow? {
        guard let p = popover, p.isShown else { return nil }
        return p.contentViewController?.view.window
    }

    /// Messages for the extension's own app. Dropped unread; extensions fall back without them.
    func webExtensionController(_ c: WKWebExtensionController, sendMessage message: Any,
                                toApplicationWithIdentifier id: String?, for ctx: WKWebExtensionContext,
                                replyHandler: @escaping (Any?, (any Error)?) -> Void) {
        replyHandler(nil, nil)
    }

    func webExtensionController(_ c: WKWebExtensionController, connectUsing port: WKWebExtension.MessagePort,
                                for ctx: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        completionHandler(NSError(domain: "Lean", code: 1, userInfo: [NSLocalizedDescriptionKey: "Lean has no native host"]))
    }
}

/// A Lean tab as an extension sees it. Suspended tabs have no web view and are left alone.
@available(macOS 15.4, *)
final class ExtensionTab: NSObject, WKWebExtensionTab {
    weak var tab: Tab?
    weak var host: ExtensionHost?
    init(_ t: Tab, host: ExtensionHost) { tab = t; self.host = host }

    func window(for c: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { host?.window }
    func indexInWindow(for c: WKWebExtensionContext) -> Int {
        guard let tab, let host else { return NSNotFound }
        return host.allTabs().firstIndex { $0 === tab } ?? NSNotFound
    }
    func webView(for c: WKWebExtensionContext) -> WKWebView? { tab?.webView }
    func title(for c: WKWebExtensionContext) -> String? { tab?.title }
    func url(for c: WKWebExtensionContext) -> URL? { tab.flatMap { URL(string: $0.url) } }
    func isLoadingComplete(for c: WKWebExtensionContext) -> Bool { !(tab?.webView?.isLoading ?? false) }
    func isSelected(for c: WKWebExtensionContext) -> Bool { tab != nil && host?.activeTab() === tab }
    func activate(for c: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        if let tab { host?.activate(tab) }
        completionHandler(nil)
    }
    func loadURL(_ url: URL, for c: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        if let tab { host?.loadURL(tab, url) }
        completionHandler(nil)
    }
    func close(for c: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        if let tab { host?.closeTab(tab) }
        completionHandler(nil)
    }
    func shouldGrantPermissionsOnUserGesture(for c: WKWebExtensionContext) -> Bool { true }
}

/// Lean's one window as an extension sees it.
@available(macOS 15.4, *)
final class ExtensionWindow: NSObject, WKWebExtensionWindow {
    weak var host: ExtensionHost?
    func tabs(for c: WKWebExtensionContext) -> [any WKWebExtensionTab] {
        guard let host else { return [] }
        return host.allTabs().map { host.adapter($0) }
    }
    func activeTab(for c: WKWebExtensionContext) -> (any WKWebExtensionTab)? {
        guard let host, let t = host.activeTab() else { return nil }
        return host.adapter(t)
    }
    func windowType(for c: WKWebExtensionContext) -> WKWebExtension.WindowType { .normal }
    func windowState(for c: WKWebExtensionContext) -> WKWebExtension.WindowState { .normal }
    func isPrivate(for c: WKWebExtensionContext) -> Bool { false }
    func frame(for c: WKWebExtensionContext) -> CGRect { host?.nsWindow()?.frame ?? .zero }
    func screenFrame(for c: WKWebExtensionContext) -> CGRect { host?.nsWindow()?.screen?.frame ?? .zero }
    func focus(for c: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        host?.nsWindow()?.makeKeyAndOrderFront(nil)
        completionHandler(nil)
    }
}
