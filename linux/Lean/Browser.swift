import CGtk
import Foundation

/// One tab. `view` is nil while the tab is suspended (or was restored and not shown yet).
final class Tab {
    var url: String
    var title: String
    /// Group the tab was moved into, if not the one its address belongs to.
    var group: String?
    /// The kind of tabs the user put this tab next to; with `clusterTabs` it stays with them.
    var kind: String?
    /// The address the sidebar sorted this tab by before its page began to load (see
    /// `Browser.listedURL`).
    var listedURL: String?
    var view: Widget?
    /// When the tab was last on screen; the oldest live tabs are suspended first.
    var shown = Date.distantPast
    /// When `suspendIdle` last found the tab on screen; `shown` is when it came there.
    var seen = Date.distantPast
    /// Opened behind the current tab and not looked at yet. The sidebar sets its title apart, so
    /// it can be found wherever its group put it; the first look ends it.
    var unseen = false
    var loading = false
    /// The page's process does not answer; gX restarts it.
    var unresponsive = false
    /// The tab's own content manager, so a message from its scripts is known to come from it.
    /// Made with the web view, dropped when the tab is suspended.
    var ucm: OpaquePointer?
    /// Frames of the page that play something with sound, by the id their script reports.
    var playing: Set<String> = []
    /// Frames of the page that have a video, for Space (`playPauseHere`); true for the top frame.
    var videos: [String: Bool] = [:]
    /// When the tab last started playing; the newest one is "the" playing tab.
    var playingSince = Date.distantPast
    /// `playPause` stopped it; it can start again and stays alive until then.
    var paused = false
    /// When the page of this `keepAlive` tab was last loaded again after its process ended.
    var revived = Date.distantPast
    /// Where a longer video in this tab was, so a reload or restart returns to it.
    var mediaPosition: (url: String, time: Double, duration: Double)?
    /// The Jira issue the tab shows and its last known status (name, colour).
    var jiraKey: String?
    var jiraStatus: (name: String, color: String)?
    /// Address that could not be loaded while the error page stands in for it; `r` loads it again.
    var failedURL: String?
    /// Back and forward history while the tab has no web view (suspended, or reopened with X or gx);
    /// given to the next web view, like the Mac's `interactionState`.
    var history: History?

    init(url: String, title: String) {
        self.url = url
        self.title = title
    }

    /// Takes the address the web view reports. The error page reports the failed address; any
    /// other one means the tab has moved on.
    func took(_ reported: String) {
        if let failed = failedURL {
            if reported == "about:blank" || reported == failed { url = failed; return }
            failedURL = nil
        }
        url = reported
    }
}

/// A web view's back and forward list (WebKitWebViewSessionState). It is WebKitGTK's own binary
/// format, so it lives in memory only and is not written to session.json, as on the Mac.
final class History {
    let state: OpaquePointer
    init?(_ view: Widget) {
        guard let s = webkit_web_view_get_session_state(P(view)) else { return nil }
        state = s
    }
    deinit { webkit_web_view_session_state_unref(state) }

    /// Gives the history to a new web view and loads its current page; false if it holds no page.
    func restore(into view: Widget) -> Bool {
        webkit_web_view_restore_session_state(P(view), state)
        guard let list = webkit_web_view_get_back_forward_list(P(view)),
              let item = webkit_back_forward_list_get_current_item(list) else { return false }
        webkit_web_view_go_to_back_forward_list_item(P(view), item)
        return true
    }
}

/// The Linux window: sidebar, page stack, status line, palette. Behaviour follows the macOS
/// Browser.swift; what both share (config, keys, scripts, session format) is in Sources/Core.
final class Browser {
    private let app: OpaquePointer
    private var window: Widget!
    var config = Config.defaults()
    var tabs: [Tab] = []
    var current: Tab?
    /// The tab that was current before this one, for `^`.
    private weak var lastTab: Tab?
    private let marks = Marks()
    /// The count of the key being run (`5j`, `2H`), for actions that take it into one call.
    var times = 1
    /// Closed tabs, oldest first, with their history if they were closed since the start.
    private var closed: [(tab: SessionTab, history: History?)] = []
    var collapsed: Set<String> = []
    private var mode: Mode = .normal
    private var insertForced = false
    private lazy var keys = KeyMapper { seconds, fire in after(seconds, fire) }

    private let session: OpaquePointer
    /// Random per launch: lets media.js pass commands to the frames below the top one (see there).
    /// Lives in Lean's script world only.
    private let mediaKey = (0..<4).map { _ in String(UInt64.random(in: 0...UInt64.max), radix: 36) }.joined()
    private var sidebar: Widget!
    private var sidebarScroll: Widget!
    /// The page area: one pane, or several after splits (Panes.swift).
    let panes = Panes()
    /// Workspace chips above the sidebar, and the workspaces (Workspaces.swift).
    let strip = WorkspaceStrip()
    var spaces = WorkspaceList<Tab>()
    /// The sidebar: the chips and the tab list.
    var sideColumn: Widget!
    private var status: Widget!
    private var findEntry: Widget!
    let palette = Palette()
    /// Every tab of the workspace as cards over the panes (`go`, OverviewPanel.swift).
    let overview = OverviewPanel()
    /// The tabs `X` in the overview asked to close, until the next key says yes or no.
    private var closingColumn: [Tab]?
    /// The window's key controller, so a key bound for the page can be handed to the palette.
    private var keyController: OpaquePointer?
    /// The notepad at the right edge; hidden until gn.
    private let note = NotePanel()
    private lazy var settings = Settings(parent: { [weak self] in self?.window },
                                         onChange: { [weak self] in self?.loadConfig() })
    /// Passbolt hand-off (`gb`) and the kitten rain; made when first used.
    private lazy var passbolt = Passbolt(window: window) { [weak self] in self?.flash($0) }
    private lazy var kittens = Kittens()
    /// The paint script last run in the open tabs, so a config reload repaints only on a change.
    private var paintSource = ""
    private let css = gtk_css_provider_new()
    /// Selection and loading bar colour; changes with the tab when `accentFromProject` is on.
    private let accentCss = gtk_css_provider_new()
    private var accentKey = ""
    private var paned: Widget!
    private var progress: Widget!
    private var cancelWidthSave: (() -> Void)?
    private var cancelIdle: (() -> Void)?
    /// Tab of each sidebar row; nil for group headers.
    private var rowTabs: [Tab?] = []
    /// Group of each sidebar row.
    private var rowGroups: [String] = []
    weak var draggedTab: Tab?
    /// The group whose header is being dragged.
    private var draggedGroup: String?
    /// Order of the sidebar groups after groups were moved by hand; empty for the usual order.
    /// One order for all workspaces.
    private var movedGroups: [String] = []
    private let dragContent = lean_drag_content()
    private var refreshing = false
    private var flashText: String?
    private var cancelFlash: (() -> Void)?
    /// Ad and tracker lists; every content manager is registered with it.
    private lazy var adBlock: AdBlock = {
        let a = AdBlock()
        a.report = { [weak self] text in self?.flash(text) }
        return a
    }()
    private var mcp: McpServer?

    private static let sessionFile = Config.dir.appendingPathComponent("session.json")

    init(app: OpaquePointer) {
        self.app = app
        // Cookies and site data in ~/.local/share/lean, cache in ~/.cache/lean.
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let env = ProcessInfo.processInfo.environment
        let data = (env["XDG_DATA_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "/.local/share") + "/lean"
        let cache = (env["XDG_CACHE_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "/.cache") + "/lean"
        session = O(webkit_network_session_new(data, cache))!
    }

    // MARK: start

    func start() {
        try? FileManager.default.createDirectory(at: Config.dir, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: Config.dir.path)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Browser.sessionFile.path)
        let w = O(gtk_application_window_new(P(app)))!
        window = w
        gtk_window_set_title(P(w), "Lean")
        gtk_window_set_default_size(P(w), 1280, 800)
        gtk_style_context_add_provider_for_display(gdk_display_get_default(), OpaquePointer(css),
                                                   guint(GTK_STYLE_PROVIDER_PRIORITY_APPLICATION))
        gtk_style_context_add_provider_for_display(gdk_display_get_default(), OpaquePointer(accentCss),
                                                   guint(GTK_STYLE_PROVIDER_PRIORITY_APPLICATION) + 1)
        gtk_style_context_add_provider_for_display(gdk_display_get_default(), OpaquePointer(frameCss),
                                                   guint(GTK_STYLE_PROVIDER_PRIORITY_APPLICATION) + 1)

        on1(session, "download-started") { [weak self] download in self?.downloadStarted(OpaquePointer(download)) }

        sidebar = O(gtk_list_box_new())!
        gtk_widget_add_css_class(P(sidebar), "sidebar")
        gtk_list_box_set_selection_mode(P(sidebar), GTK_SELECTION_SINGLE)
        onRow(sidebar) { [weak self] row in
            guard let self, let row else { return }
            let i = Int(gtk_list_box_row_get_index(P(row)))
            guard i >= 0, i < self.rowTabs.count else { return }
            if let tab = self.rowTabs[i] { self.select(tab) } else { self.toggleGroup(self.rowGroups[i]) }
        }
        // Tabs are dragged inside the sidebar: onto a tab to go before it, onto a header into that group.
        let drop = lean_drop_target_new()
        onDrop(O(drop)) { [weak self] _, y in self?.dropped(at: y) ?? false }
        gtk_widget_add_controller(P(sidebar), P(O(drop)))
        sidebarScroll = O(gtk_scrolled_window_new())!
        gtk_scrolled_window_set_child(P(sidebarScroll), P(sidebar))
        gtk_scrolled_window_set_policy(P(sidebarScroll), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC)
        gtk_widget_add_css_class(P(sidebarScroll), "sidebar")
        gtk_widget_set_size_request(P(sidebarScroll), 120, -1)

        // A thin bar over the top of the page shows the load progress, as on the Mac.
        progress = O(gtk_progress_bar_new())!
        gtk_widget_add_css_class(P(progress), "load")
        gtk_widget_set_valign(P(progress), GTK_ALIGN_START)
        gtk_widget_set_can_target(P(progress), 0)
        gtk_widget_set_visible(P(progress), 0)
        let pageOverlay = gtk_overlay_new()
        gtk_widget_set_hexpand(pageOverlay, 1)
        gtk_widget_add_css_class(pageOverlay, "page-frame")
        gtk_overlay_set_child(OpaquePointer(pageOverlay), P(panes.root))
        gtk_overlay_add_overlay(OpaquePointer(pageOverlay), P(progress))
        // Over all panes, under neither the sidebar nor the status line, which stay as they are.
        gtk_overlay_add_overlay(OpaquePointer(pageOverlay), P(overview.root))
        overview.source = { [weak self] in self?.overviewItems() ?? ("", []) }
        overview.onOpen = { [weak self] id in self?.openFromOverview(id) }
        // The same marks as in the sidebar, in front of a card's key.
        overview.marks = { [weak self] url in self?.marks(url, dimmed: false, compact: true) ?? "" }

        status = O(gtk_label_new(nil))!
        gtk_label_set_xalign(OpaquePointer(status), 0)
        gtk_label_set_ellipsize(OpaquePointer(status), PANGO_ELLIPSIZE_END)
        gtk_widget_add_css_class(P(status), "status")
        // Clicking the status line opens the address for editing.
        let statusClick = gtk_gesture_click_new()
        onClick(O(statusClick)) { [weak self] in self?.run(.editUrl) }
        gtk_widget_add_controller(P(status), P(O(statusClick)))

        findEntry = O(gtk_search_entry_new())!
        gtk_widget_add_css_class(P(findEntry), "find")
        gtk_widget_set_visible(P(findEntry), 0)
        on(findEntry, "search-changed") { [weak self] in self?.find(next: nil) }
        on(findEntry, "activate") { [weak self] in self?.endFind(keep: true) }

        // As on the Mac: the sidebar runs the full height; find field and status line sit under the page.
        let pageRow = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)
        gtk_box_append(P(O(pageRow)), pageOverlay)
        gtk_box_append(P(O(pageRow)), P(note.root))
        note.keys.onLeave = { [weak self] close in self?.leaveNote(close: close) }
        note.onMode = { [weak self] in self?.updateStatus() }
        let pageColumn = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)
        gtk_widget_set_hexpand(pageColumn, 1)
        gtk_box_append(P(O(pageColumn)), pageRow)
        gtk_box_append(P(O(pageColumn)), P(findEntry))
        gtk_box_append(P(O(pageColumn)), P(status))
        // The sidebar's right edge can be dragged; the width goes into the config, as on the Mac.
        let column = gtk_paned_new(GTK_ORIENTATION_HORIZONTAL)
        paned = O(column)!
        sideColumn = makeSideColumn(sidebarScroll)
        gtk_paned_set_start_child(P(paned), P(sideColumn))
        gtk_paned_set_end_child(P(paned), pageColumn)
        gtk_paned_set_resize_start_child(P(paned), 0)
        gtk_paned_set_shrink_start_child(P(paned), 0)
        gtk_paned_set_shrink_end_child(P(paned), 0)
        on1(paned, "notify::position") { [weak self] _ in self?.sidebarDragged() }
        // Tiling window managers (Hyprland on Omarchy, sway, niri) place and close windows by key;
        // GTK's own title bar would only take space there. Elsewhere it stays, slim and themed.
        if Browser.tilingWindowManager { gtk_window_set_decorated(P(w), 0) }
        let overlay = gtk_overlay_new()
        gtk_overlay_set_child(OpaquePointer(overlay), column)
        gtk_overlay_add_overlay(OpaquePointer(overlay), P(palette.root))
        gtk_window_set_child(P(w), overlay)
        palette.onClose = { [weak self] in self?.focusPage() }

        // Keys reach Lean before the page (capture phase), as on the Mac.
        let keyController = gtk_event_controller_key_new()
        gtk_event_controller_set_propagation_phase(keyController, GTK_PHASE_CAPTURE)
        onKey(O(keyController)) { [weak self] keyval, state in self?.handleKey(keyval, state) ?? false }
        gtk_widget_add_controller(P(w), keyController)
        self.keyController = O(keyController)
        onBool(w, "close-request") { [weak self] in self?.saveSession(); return false }

        loadConfig()
        restoreSession()
        if tabs.isEmpty { select(newTab(url: config.homepage)) }
        gtk_window_present(P(w))
        startMcp()
        // After the window is up, as on the Mac. Linux has no menu bar, so new keys and commands
        // are named in the status line and marked on the Keys page of the settings.
        _ = after(0.3) { [weak self] in
            guard let self else { return }
            let items = Novelty.items(keys: self.config.keys, commands: self.config.commands)
            let marked = Novelty.launch(items)
            self.settings.newActions = Set(marked.filter { $0.hasPrefix("key:") }.compactMap { items[$0] })
            if let line = Novelty.summary(marked, items: items) { self.flash(line + "  (? lists all keys)") }
        }
    }

    /// The MCP server for Claude Code (Mcp.swift); `mcpPort` is read at start only.
    private func startMcp() {
        mcp = McpServer.start(port: config.mcpPort, browser: McpBrowser(
            // Every workspace's tabs, as on the Mac; showing one switches to its workspace.
            tabs: { [unowned self] in self.allTabs },
            current: { [unowned self] in self.current },
            details: { [unowned self] in self.mcpDetails($0) },
            open: { [unowned self] url, show in
                let t = self.newTab(url: url)
                if show { self.select(t) }
                return t
            },
            navigate: { [unowned self] in self.navigate($0, to: $1) },
            select: { [unowned self] in self.reveal($0) },
            // A tab of another workspace is closed there, without switching to it, as on the Mac.
            close: { [unowned self] in self.close($0) },
            window: { [unowned self] in self.window },
            report: { [unowned self] in self.flash($0) }))
    }

    // MARK: config and theme

    /// (Re)installs the injected scripts of every live tab; the YouTube one depends on the config.
    private func installScripts() {
        for t in allTabs { if let u = t.ucm { configure(u) } }
    }

    /// A tab's content manager: Lean's scripts, all in Lean's own world, where the page cannot see
    /// them or the message channel. Called when the tab's web view is made and when the config
    /// changes. Content filters (ad blocking) belong here as well.
    private func configure(_ ucm: OpaquePointer) {
        webkit_user_content_manager_remove_all_scripts(P(ucm))
        var scripts = [(Scripts.focus, WEBKIT_USER_CONTENT_INJECT_ALL_FRAMES), (Scripts.page, WEBKIT_USER_CONTENT_INJECT_TOP_FRAME),
                       ("window.__leanKey = \(Scripts.literal(mediaKey));", WEBKIT_USER_CONTENT_INJECT_ALL_FRAMES),
                       (Scripts.media, WEBKIT_USER_CONTENT_INJECT_ALL_FRAMES)]
        if config.skipsYouTubeAds { scripts.append((Scripts.youtube, WEBKIT_USER_CONTENT_INJECT_ALL_FRAMES)) }
        if config.paintPages { scripts.append((paint(on: true), WEBKIT_USER_CONTENT_INJECT_ALL_FRAMES)) }
        for (source, frames) in scripts {
            let script = webkit_user_script_new_for_world(source, frames, WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_START,
                                                          leanWorld, nil, nil)
            webkit_user_content_manager_add_script(P(ucm), script)
            webkit_user_script_unref(script)
        }
        // The one exception to Lean's world (decided 28.11.2026): Google Docs reads the browser's
        // name from the page's own navigator. The script holds nothing of Lean.
        if config.sharpGoogleDocs {
            let script = webkit_user_script_new(Scripts.googleDocs, WEBKIT_USER_CONTENT_INJECT_ALL_FRAMES,
                                                WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_START, nil, nil)
            webkit_user_content_manager_add_script(P(ucm), script)
            webkit_user_script_unref(script)
        }
    }

    /// Reads config.json again. False when it reported a problem in the status line.
    @discardableResult
    private func loadConfig() -> Bool {
        let (c, error) = Config.load()
        config = c
        adBlock.apply(enabled: c.adblock, allow: c.adblockExceptions(c.adblockAllow))
        let (colors, themeError) = ThemeFile.load(c.theme, systemIsDark: Browser.systemIsDark)
        theme = colors
        installScripts()
        applyPaint()
        let bad = keys.setBindings(c.keys)
        places = [:]
        pageKeys = [:]
        gtk_paned_set_position(P(paned), Int32(max(120, c.sidebarWidth)))
        gtk_widget_set_size_request(P(note.root), Int32(max(200, c.noteWidth)), -1)
        note.file.path = c.noteFile
        applyTheme()
        frameKey = "-"
        updateFrame()
        for t in allTabs { applyZoom(t) }
        refresh()
        scheduleIdle()
        if let error {
            flash(error)
        } else if let themeError {
            flash(themeError)
        } else if !bad.isEmpty {
            flash("unknown actions in keys: " + bad.joined(separator: ", "))
        } else if let name = c.commands.keys.sorted().first(where: { Config.commandAction(c.commands[$0] ?? "") == nil }) {
            flash("unknown action in commands: \(name)=\(c.commands[name] ?? "")")
        } else {
            return true
        }
        return false
    }

    // MARK: zoom

    /// The same file and format as on the Mac, so both share it.
    private static let zoomFile = Config.dir.appendingPathComponent("zoom.json")
    /// The zoom steps of Ctrl++ and Ctrl+-, as shares of `pageZoom`.
    private static let zoomSteps: [Double] = [0.5, 0.67, 0.75, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3]
    /// Zoom of a site, by host, on top of `pageZoom`; sites at 100 % are not listed. Kept in zoom.json.
    private lazy var siteZoom: [String: Double] = (try? Data(contentsOf: Self.zoomFile))
        .flatMap { try? JSONDecoder().decode([String: Double].self, from: $0) } ?? [:]
    /// What is left of a Ctrl-scroll that was not yet a whole zoom step.
    private var zoomScroll: Double = 0

    private func applyZoom(_ tab: Tab) {
        guard let v = tab.view else { return }
        let site = URL(string: tab.url)?.host.flatMap { siteZoom[$0.lowercased()] } ?? 1
        let zoom = config.pageZoom * site
        if abs(webkit_web_view_get_zoom_level(P(v)) - zoom) > 0.001 { webkit_web_view_set_zoom_level(P(v), zoom) }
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

    /// Ctrl with the scroll wheel zooms; returns whether the scroll was taken.
    private func zoomScrolled(_ controller: OpaquePointer?, _ dy: Double) -> Bool {
        guard gtk_event_controller_get_current_event_state(P(controller)).rawValue & GDK_CONTROL_MASK.rawValue != 0 else {
            zoomScroll = 0
            return false
        }
        // A wheel sends whole notches; a touchpad sends small amounts, summed until one is whole.
        zoomScroll += dy
        while abs(zoomScroll) >= 1 {
            changeZoom(zoomScroll < 0 ? 1 : -1)
            zoomScroll -= zoomScroll > 0 ? 1 : -1
        }
        return true
    }

    var theme = ThemeColors.fallback

    /// Paint mode (`gp`): the theme colours over every page, as on the Mac.
    private func paint(on: Bool) -> String {
        Scripts.paint(on: on, background: theme.background.hex, foreground: theme.foreground.hex,
                      dim: theme.dim.hex, accent: theme.accent.hex, field: theme.sidebar.hex)
    }

    /// Paints or unpaints the pages that are open, when the script has changed.
    private func applyPaint() {
        let source = paint(on: config.paintPages)
        guard source != paintSource else { return }
        paintSource = source
        for t in tabs { if let v = t.view { evaluate(v, source) } }
    }

    /// True on window managers that tile and have no use for a title bar.
    static var tilingWindowManager: Bool {
        let env = ProcessInfo.processInfo.environment
        if env["HYPRLAND_INSTANCE_SIGNATURE"] != nil || env["SWAYSOCK"] != nil || env["NIRI_SOCKET"] != nil { return true }
        let desktop = (env["XDG_CURRENT_DESKTOP"] ?? "").lowercased()
        return ["hyprland", "sway", "niri", "river", "i3", "bspwm", "dwm", "qtile"].contains { desktop.contains($0) }
    }

    /// The system's dark preference (GNOME's color-scheme, which Omarchy sets too); false if unknown.
    static var systemIsDark: Bool {
        guard let source = g_settings_schema_source_get_default(),
              let schema = g_settings_schema_source_lookup(source, "org.gnome.desktop.interface", 1) else { return false }
        defer { g_settings_schema_unref(schema) }
        guard g_settings_schema_has_key(schema, "color-scheme") != 0, let settings = g_settings_new("org.gnome.desktop.interface") else { return false }
        defer { g_object_unref(raw(OpaquePointer(settings))) }
        return takeString(g_settings_get_string(settings, "color-scheme")) == "prefer-dark"
    }

    /// Mac points and CSS pixels are the same size; GTK's "pt" would be a third larger.
    private func applyTheme() {
        let t = theme
        lean_prefer_dark(t.isDark ? 1 : 0)
        let size = config.fontSize
        let family = config.fontFamily.lowercased() == "ghostty" ? (ThemeFile.ghostty("font-family") ?? "") : config.fontFamily
        let font = family.isEmpty ? "" : "font-family: \"\(family)\";"
        // `opacity` below 1: sidebar and status line let the desktop through (the compositor blurs
        // it, if it is set to); the page stays solid. Needs a compositor, or the window would be black.
        let display = gdk_display_get_default()
        let alpha = min(1, max(0.3, config.opacity))
        let clear = alpha < 1 && gdk_display_is_composited(display) != 0 && gdk_display_is_rgba(display) != 0
        func chrome(_ c: RGB) -> String {
            clear ? "rgba(\(Int((c.r * 255).rounded())),\(Int((c.g * 255).rounded())),\(Int((c.b * 255).rounded())),\(alpha))" : c.hex
        }
        let style = """
        window { background: \(clear ? "transparent" : t.background.hex); color: \(t.foreground.hex); }
        window.settings { background: \(t.background.hex); }
        .settings .small { font-size: 11px; }
        .settings .mono { font-family: monospace; }
        .settings list.keys row { padding: 1px 8px; }
        .page { background: \(t.background.hex); color: \(t.foreground.hex); }
        paned > separator { min-width: 1px; background: \(chrome(t.sidebar)); background-image: none; }
        progressbar.load, progressbar.load trough { min-height: 3px; background: none; border: none; box-shadow: none;
                                                    padding: 0; margin: 0; }
        progressbar.load progress { min-height: 3px; border: none; border-radius: 0; margin: 0; }
        * { outline: none; -gtk-icon-shadow: none; }
        headerbar { background: \(t.sidebar.hex); color: \(t.dim.hex); min-height: 26px; padding: 0 6px;
                    border: none; box-shadow: none; }
        headerbar .title { font-size: \(size)px; font-weight: bold; }
        headerbar button { min-height: 16px; min-width: 16px; padding: 2px; color: \(t.dim.hex); background: none; }
        scrolledwindow.sidebar { background: \(chrome(t.sidebar)); }
        list.sidebar { background: none; }
        list.sidebar { padding: 6px 0; \(font) font-size: \(size)px; }
        list.sidebar row { background: none; color: \(t.foreground.hex); padding: 3px 8px; margin: 0 6px;
                           border-radius: 5px; min-height: 0; }
        list.sidebar row:hover { background: \(t.sidebar.blend(t.selection, 0.5).hex); }
        list.sidebar row.group { padding: 10px 8px 3px 8px; font-size: \(max(9, size - 1.5))px; font-weight: bold; }
        list.sidebar row.group:hover { background: none; }
        scrollbar { background: none; border: none; }
        scrollbar slider { background: \(t.dim.hex); opacity: 0.5; min-width: 4px; min-height: 4px; border-radius: 2px; }
        .status { background: \(chrome(t.background.blend(t.sidebar, 0.6))); color: \(t.foreground.hex); padding: 3px 0;
                  font-family: monospace; font-size: \(max(9, size - 1.5))px; }
        searchentry.find { background: \(t.sidebar.hex); color: \(t.foreground.hex); border: none; border-radius: 0;
                           box-shadow: none; padding: 4px 8px; font-size: \(size)px; }
        .palette { background: \(t.sidebar.hex); border: 1px solid \(t.selection.hex); border-radius: 8px; padding: 8px;
                   box-shadow: 0 12px 40px rgba(0,0,0,0.45); }
        .palette entry { background: none; color: \(t.foreground.hex); border: none; box-shadow: none; outline: none;
                         font-size: \(size + 3)px; padding: 6px 8px; caret-color: \(t.accent.hex); min-height: 0; }
        .palette entry text selection { background: \(t.selection.hex); }
        .palette list { background: none; margin-top: 6px; }
        .palette row { background: none; color: \(t.foreground.hex); padding: 5px 10px; border-radius: 5px; font-size: \(size + 1)px; }
        .palette row:selected { background: \(t.selection.hex); }
        .pane-frame { border: 2px solid \(t.accent.hex); }
        paned.panes > separator { min-width: 1px; min-height: 1px; background: \(t.sidebar.hex); }
        .workspaces { padding: 6px 6px 0 6px; background: \(chrome(t.sidebar)); }
        .workspaces .chip { padding: 2px 8px; border-radius: 5px; color: \(t.dim.hex); font-size: \(max(9, size - 1.5))px; font-weight: bold; }
        .workspaces .chip.active { background: \(t.accent.hex); color: \(t.background.hex); }
        .workspaces .chip:drop(active) { box-shadow: inset 0 0 0 1px \(t.accent.hex); }
        .note { background: \(t.sidebar.hex); }
        .note-label { padding: 7px 8px 4px 10px; font-family: monospace; font-size: \(max(9, size - 1.5))px; }
        .note textview, .note textview text { background: \(t.sidebar.hex); color: \(t.foreground.hex);
                                              caret-color: \(t.accent.hex); }
        .note textview { font-family: \(family.isEmpty ? "monospace" : "\"\(family)\""); font-size: \(size + 0.5)px; }
        .note textview text selection { background: \(t.selection.hex); color: \(t.foreground.hex); }
        """
        gtk_css_provider_load_from_string(css, style)
        accentKey = ""
        updateAccent()
        palette.dim = t.dim.hex
        overview.style(t, size: size, font: font)
        settings.accent = t.accent.hex
        note.theme = t
        if note.isVisible { note.updateLabel() }
        // The active workspace chip's text takes the new background colour.
        updateStrip()
    }

    /// Selection and loading bar: the theme's colours, or with `accentFromProject` the current group's.
    private func updateAccent() {
        var selection = theme.selection
        var bar = theme.accent
        if config.accentFromProject, let c = current, group(of: c) != "Other", let color = RGB(hex: color(ofGroup: group(of: c))) {
            selection = theme.sidebar.blend(color, 0.4)
            bar = color
        }
        let key = selection.hex + bar.hex
        if key == accentKey { return }
        accentKey = key
        gtk_css_provider_load_from_string(accentCss, """
        list.sidebar row:selected { background: \(selection.hex); }
        progressbar.load progress { background: \(bar.hex); }
        """)
    }

    /// The dragged sidebar edge: remembered at once, written to the config when the drag rests.
    private func sidebarDragged() {
        guard gtk_widget_get_visible(P(sideColumn)) != 0 else { return }
        let width = Int(gtk_paned_get_position(P(paned)))
        guard width >= 120, width != config.sidebarWidth else { return }
        config.sidebarWidth = width
        cancelWidthSave?()
        cancelWidthSave = after(0.6) { Config.set("sidebarWidth", width) }
    }

    // MARK: tabs

    @discardableResult
    func newTab(url: String, title: String? = nil) -> Tab {
        // A once-only site or a page that is open already: its tab, not a second one.
        if let has = singleTab(for: url) { return showSingle(has) }
        if let has = duplicate(of: url) { return showDuplicate(has) }
        let tab = Tab(url: url, title: title ?? url)
        // Until it is shown; a tab selected straight away is redrawn before anything is painted.
        tab.unseen = true
        if let cur = current, let i = tabs.firstIndex(where: { $0 === cur }) {
            tabs.insert(tab, at: i + 1)
        } else {
            tabs.append(tab)
        }
        refresh()
        return tab
    }

    /// A link opened behind the current tab (Ctrl+click, middle click, a hint). Its group decides
    /// where it is listed, which can be far from this tab; the status line says which group that is.
    private func openBehind(_ url: String) {
        let tab = newTab(url: url)
        guard tab.unseen else { return }
        let g = group(of: tab)
        flash(current.map { group(of: $0) } == g ? "opened behind, in this group" : "opened behind, in " + g)
    }

    func select(_ tab: Tab) {
        if current !== tab { lastTab = current }
        current = tab
        tab.shown = Date()
        let view = liveView(tab)
        panes.show(tab, view: view)
        suspendOld()
        updateJira(tab, force: true)
        updateAccent()
        updateFrame()
        updateProgress()
        if mode != .normal { setMode(.normal) }
        refresh()
        focusPage()
    }

    /// The tab's web view, made on first use.
    func liveView(_ tab: Tab) -> Widget {
        if let v = tab.view { return v }
        let ucm = O(webkit_user_content_manager_new())!
        tab.ucm = ucm
        _ = webkit_user_content_manager_register_script_message_handler(P(ucm), "lean", leanWorld)
        on1(ucm, "script-message-received::lean") { [weak self, weak tab] value in
            guard let self, let tab else { return }
            self.message(OpaquePointer(value), from: tab)
        }
        configure(ucm)
        // The ad-blocking lists compiled so far, and every list compiled later.
        adBlock.register(ucm)
        let v = O(lean_web_view_new(P(ucm), P(session)))!
        tab.view = v
        let settings = webkit_web_view_get_settings(P(v))
        webkit_settings_set_enable_developer_extras(settings, 1)
        webkit_settings_set_javascript_can_open_windows_automatically(settings, 0)
        applyZoom(tab)
        // Ctrl with the scroll wheel zooms the site; taken before the page scrolls.
        let scroll = gtk_event_controller_scroll_new(GTK_EVENT_CONTROLLER_SCROLL_VERTICAL)
        gtk_event_controller_set_propagation_phase(scroll, GTK_PHASE_CAPTURE)
        onScroll(O(scroll)) { [weak self] _, dy in self?.zoomScrolled(O(scroll), dy) ?? false }
        gtk_widget_add_controller(P(v), scroll)
        on1(v, "notify::title") { [weak self, weak tab] _ in
            guard let self, let tab, let view = tab.view else { return }
            if let t = webkit_web_view_get_title(P(view)) {
                let s = String(cString: t)
                if !s.isEmpty, s != tab.title { tab.title = s; self.refresh() }
            }
        }
        on1(v, "notify::uri") { [weak self, weak tab] _ in
            // A page that turns into a download leaves the address empty for a moment; keep the old one.
            guard let self, let tab, let view = tab.view, let u = webkit_web_view_get_uri(P(view)), u.pointee != 0 else { return }
            tab.took(String(cString: u))
            self.applyZoom(tab)
            self.updateJira(tab, force: false)
            if tab === self.current { self.updateStatus(); self.updateFrame() }
        }
        // A page that cannot be loaded gets Lean's error page, as on the Mac, in place of WebKit's.
        onLoadFailed(v) { [weak self, weak tab] event, failing, error in
            guard let self, let tab, let view = tab.view, let error, event == WEBKIT_LOAD_STARTED.rawValue else { return false }
            let e = error.pointee
            // Cancelled (another load took its place) or turned into a download: not a failure.
            if e.domain == webkit_network_error_quark(), e.code == Int32(WEBKIT_NETWORK_ERROR_CANCELLED.rawValue) { return false }
            if e.domain == webkit_policy_error_quark(),
               e.code == Int32(WEBKIT_POLICY_ERROR_FRAME_LOAD_INTERRUPTED_BY_POLICY_CHANGE.rawValue) { return false }
            let url = failing.isEmpty ? tab.url : failing
            if !url.isEmpty, url != "about:blank" {
                tab.failedURL = url
                tab.url = url
            }
            let reason = e.message.map { String(cString: $0) } ?? "The page could not be loaded."
            let page = ErrorPage.html(kind: Self.errorKind(e), reason: reason, url: url, theme: self.theme,
                                      config: self.config, canGoBack: webkit_web_view_can_go_back(P(view)) != 0)
            webkit_web_view_load_alternate_html(P(view), page, url, url)
            return true
        }
        on1(v, "notify::is-loading") { [weak self, weak tab] _ in
            guard let self, let tab, let view = tab.view else { return }
            tab.loading = webkit_web_view_is_loading(P(view)) != 0
            // The status is asked from the issue's page, so only once that page is there.
            if !tab.loading, tab.jiraKey != nil { self.updateJira(tab, force: true) }
            if !tab.loading { self.replaceBareError(view) }
            self.refresh()
            if tab === self.current { self.updateProgress() }
        }
        on1(v, "notify::estimated-load-progress") { [weak self, weak tab] _ in
            // Only moves the bar; no sidebar rebuild per progress step.
            if let self, let tab, tab === self.current { self.updateProgress() }
        }
        on1(v, "notify::is-web-process-responsive") { [weak self, weak tab] _ in
            guard let self, let tab, let view = tab.view else { return }
            tab.unresponsive = webkit_web_view_get_is_web_process_responsive(P(view)) == 0
            self.refresh()
            if tab.unresponsive, tab === self.current { self.flash("page not responding: gX or Ctrl+Shift+R restarts it") }
        }
        // The page's process ended (crash, out of memory). The view would stay blank: a tab on
        // screen loads again, another one is suspended and loads when shown. Not when Lean ended
        // it itself (restart), which takes care of the tab.
        onInt(v, "web-process-terminated") { [weak self, weak tab] reason in
            guard let self, let tab, reason != WEBKIT_WEB_PROCESS_TERMINATED_BY_API.rawValue else { return }
            let why = reason == WEBKIT_WEB_PROCESS_EXCEEDED_MEMORY_LIMIT.rawValue
                ? "page process used too much memory, ended by WebKit" : "page process crashed or was ended by the system"
            // Not from inside the signal of the view that is being thrown away.
            _ = after(0) { [weak self, weak tab] in
                guard let self, let tab, tab.view == v else { return }
                self.processEnded(tab, why: why)
            }
        }
        // Pages open tabs only after a click; Ctrl+click and middle click open a new tab.
        onCreate(v) { [weak self] action in
            guard let self, let action, webkit_navigation_action_is_user_gesture(P(action)) != 0,
                  let request = webkit_navigation_action_get_request(P(action)),
                  let uri = webkit_uri_request_get_uri(request) else { return nil }
            self.openBehind(String(cString: uri))
            return nil
        }
        onPolicy(v) { [weak self] decision, type in
            // What the engine cannot show, or what the server marks as an attachment, is
            // downloaded, as on the Mac.
            if type == WEBKIT_POLICY_DECISION_TYPE_RESPONSE.rawValue {
                var attachment = false
                if let response = webkit_response_policy_decision_get_response(P(decision)),
                   let headers = webkit_uri_response_get_http_headers(response),
                   let value = soup_message_headers_get_one(headers, "Content-Disposition") {
                    attachment = String(cString: value).trimmingCharacters(in: .whitespaces)
                        .lowercased().hasPrefix("attachment")
                }
                guard attachment || webkit_response_policy_decision_is_mime_type_supported(P(decision)) == 0
                else { return false }
                webkit_policy_decision_download(P(decision))
                return true
            }
            guard let self, type == WEBKIT_POLICY_DECISION_TYPE_NAVIGATION_ACTION.rawValue,
                  let action = webkit_navigation_policy_decision_get_navigation_action(P(decision)) else { return false }
            let ctrl = webkit_navigation_action_get_modifiers(action) & GDK_CONTROL_MASK.rawValue != 0
            let middle = webkit_navigation_action_get_mouse_button(action) == 2
            guard webkit_navigation_action_get_navigation_type(action) == WEBKIT_NAVIGATION_TYPE_LINK_CLICKED,
                  ctrl || middle, let request = webkit_navigation_action_get_request(action),
                  let uri = webkit_uri_request_get_uri(request) else { return false }
            webkit_policy_decision_ignore(P(decision))
            self.openBehind(String(cString: uri))
            return true
        }
        panes.add(v)
        let history = tab.history
        tab.history = nil
        if history?.restore(into: v) != true { webkit_web_view_load_uri(P(v), tab.url) }
        return v
    }

    /// A bare error page a server sent (404 and the like) gives way to Lean's, as on the Mac.
    private func replaceBareError(_ view: Widget) {
        guard let resource = webkit_web_view_get_main_resource(P(view)),
              let response = webkit_web_resource_get_response(resource),
              let uri = webkit_web_view_get_uri(P(view)) else { return }
        let status = Int(webkit_uri_response_get_status_code(response))
        guard status >= 400 else { return }
        evaluate(view, ErrorPage.replaceScript(status: status, url: String(cString: uri), theme: theme, config: config,
                                               canGoBack: webkit_web_view_can_go_back(P(view)) != 0))
    }

    /// What the error page says went wrong. WebKitGTK passes on the error of GLib's resolver,
    /// sockets or TLS.
    private static func errorKind(_ e: GError) -> ErrorPage.Kind {
        let code = e.code
        if e.domain == g_resolver_error_quark() {
            return code == Int32(G_RESOLVER_ERROR_TEMPORARY_FAILURE.rawValue) ? .offline : .noHost
        }
        if e.domain == g_tls_error_quark() { return .insecure }
        guard e.domain == g_io_error_quark() else { return .other }
        switch code {
        case Int32(G_IO_ERROR_CONNECTION_REFUSED.rawValue): return .refused
        case Int32(G_IO_ERROR_TIMED_OUT.rawValue): return .timedOut
        case Int32(G_IO_ERROR_NETWORK_UNREACHABLE.rawValue), Int32(G_IO_ERROR_HOST_UNREACHABLE.rawValue): return .offline
        case Int32(G_IO_ERROR_CONNECTION_CLOSED.rawValue), Int32(G_IO_ERROR_BROKEN_PIPE.rawValue): return .lost
        default: return .other
        }
    }

    /// Keeps at most `liveTabs` web views; the ones not seen longest go first. As on the Mac, every
    /// pane on screen takes one of them, and its tab is never suspended.
    private func suspendOld() {
        // The sites in `keepAlive` are not counted and not suspended; tabs of other workspaces count.
        // So are tabs that play something, or that playPause stopped: suspending them would end it.
        let live = allTabs.filter { $0.view != nil && $0 !== current && !panes.isVisible($0) && !config.keepsAlive($0.url) && $0.playing.isEmpty && !$0.paused }
        let over = live.count + panes.count - max(1, config.liveTabs)
        guard over > 0 else { return }
        for tab in live.sorted(by: { $0.shown < $1.shown }).prefix(over) {
            suspend(tab, why: "more than \(config.liveTabs) live tabs (liveTabs)")
        }
    }

    /// Drops the tab's web view and its page process; the tab loads again when it is shown. `why`
    /// goes into the messages (g<) for a tab that is put to sleep without being asked to.
    private func suspend(_ tab: Tab, why: String? = nil) {
        guard let v = tab.view else { return }
        if let why { log((tab.title.isEmpty ? tab.url : tab.title) + ": suspended, " + why + "; reloads when shown") }
        tab.history = History(v)
        tab.view = nil
        tab.loading = false
        tab.unresponsive = false
        tab.playing = []
        tab.videos = [:]
        tab.paused = false
        panes.remove(v)
        if let u = tab.ucm {
            webkit_user_content_manager_unregister_script_message_handler(P(u), "lean", leanWorld)
            g_object_unref(raw(u))
        }
        tab.ucm = nil
    }

    /// Throws the tab's web view and its web process away and loads the page again in a new one.
    /// Works on a page that hangs, because nothing is asked of the page.
    private func restart(_ tab: Tab) {
        guard let v = tab.view else { return }
        webkit_web_view_terminate_web_process(P(v))
        suspend(tab)
        // A fresh start, as on the Mac: the old history would bring back what broke.
        tab.history = nil
        if tab === current { select(tab) } else if let pane = panes.pane(showing: tab) { panes.show(tab, view: liveView(tab), in: pane) }
        flash("tab restarted")
    }

    /// A tab whose page process ended: see `web-process-terminated` in `liveView`.
    private func processEnded(_ tab: Tab, why: String) {
        let name = tab.title.isEmpty ? tab.url : tab.title
        suspend(tab)
        // A fresh start, as on the Mac and after a restart.
        tab.history = nil
        // A `keepAlive` site loads again at once (at most once a minute, should it crash again and again).
        if tab !== current, !panes.isVisible(tab), config.keepsAlive(tab.url), Date().timeIntervalSince(tab.revived) > 60 {
            tab.revived = Date()
            _ = liveView(tab)
            log(name + ": " + why + "; loaded again in the background (keepAlive)")
            refresh()
        } else if tab === current {
            select(tab)
            flash(name + ": " + why + "; reloaded")
        } else if let pane = panes.pane(showing: tab) {
            panes.show(tab, view: liveView(tab), in: pane)
            log(name + ": " + why + "; reloaded")
            refresh()
        } else {
            log(name + ": " + why + "; reloads when shown")
            refresh()
        }
    }

    /// `autoSuspendMinutes`: once a minute, tabs not shown for that long give up their web view.
    private func scheduleIdle() {
        cancelIdle?()
        cancelIdle = nil
        guard config.autoSuspendMinutes > 0 else { return }
        cancelIdle = after(60) { [weak self] in
            guard let self else { return }
            self.cancelIdle = nil
            self.suspendIdle()
            self.scheduleIdle()
        }
    }

    private func suspendIdle() {
        let limit = Date().addingTimeInterval(-Double(config.autoSuspendMinutes) * 60)
        var changed = false
        for t in allTabs where panes.isVisible(t) { t.seen = Date() }
        for t in allTabs where t !== current && !panes.isVisible(t) && t.view != nil && !t.loading && max(t.shown, t.seen) < limit
            && !config.keepsAlive(t.url) && t.playing.isEmpty && !t.paused {
            suspend(t, why: "not shown for \(config.autoSuspendMinutes) min (autoSuspendMinutes)")
            changed = true
        }
        if changed { refresh() }
    }

    /// The loading bar of the tab on screen.
    private func updateProgress() {
        guard let v = current?.view, webkit_web_view_is_loading(P(v)) != 0 else {
            gtk_widget_set_visible(P(progress), 0)
            return
        }
        gtk_progress_bar_set_fraction(P(progress), max(0.06, webkit_web_view_get_estimated_load_progress(P(v))))
        gtk_widget_set_visible(P(progress), 1)
    }

    private func close(_ tab: Tab) {
        guard let i = tabs.firstIndex(where: { $0 === tab }) else {
            // A tab of a workspace that is not on screen (closed over MCP): closed there, in the background.
            guard let w = spaces.holding(tab, same: { $0 === $1 }), let at = spaces.all[w].tabs.firstIndex(where: { $0 === tab }) else { return }
            closed.append((sessionTab(tab), tab.view.flatMap { History($0) } ?? tab.history))
            if closed.count > config.closedTabs { closed.removeFirst(closed.count - config.closedTabs) }
            suspend(tab)
            spaces.all[w].tabs.remove(at: at)
            // The saved splits name tabs by position, which has shifted; the selected tab stays selected.
            spaces.all[w].layout = nil
            if spaces.all[w].current > at { spaces.all[w].current -= 1 }
            saveSession()
            return
        }
        closed.append((sessionTab(tab), tab.view.flatMap { History($0) } ?? tab.history))
        if closed.count > config.closedTabs { closed.removeFirst(closed.count - config.closedTabs) }
        // A tab shown in another pane takes that pane with it.
        if let pane = panes.pane(showing: tab), pane !== panes.focused { closePane(pane) }
        let next = neighbour(of: tab)
        suspend(tab)
        tabs.remove(at: i)
        if tab === current {
            current = nil
            panes.focused.tab = nil
            if next == nil, panes.count > 1 {
                closePane(panes.focused)
            } else {
                select(next ?? newTab(url: config.homepage))
            }
        } else {
            refresh()
        }
        saveSession()
    }

    // MARK: sidebar

    /// Group of a tab: where it was moved, else the first project with a matching rule, else "Other".
    func group(of tab: Tab) -> String {
        tab.group ?? group(ofURL: listedURL(tab))
    }

    /// The address the sidebar lists a tab by: while its page loads, the one it had before, so
    /// a tab does not move about on the way through redirects and sign-in pages.
    private func listedURL(_ tab: Tab) -> String {
        if !tab.loading || tab.view == nil || tab.listedURL == nil { tab.listedURL = tab.url }
        return tab.listedURL ?? tab.url
    }

    /// Where an address belongs: its group, the label of its rule, and its kind for `clusterTabs`.
    private struct Place {
        var group: String
        var label: String?
        var kind: String
        /// Indexes into `config.environments`: the marks (TEST, PROD, LOCAL) of the address.
        var envs: [Int] = []
    }

    /// Places by address, so a sidebar rebuild does not parse every address again. Cleared on config load.
    private var places: [String: Place] = [:]

    private func place(_ url: String) -> Place {
        if let p = places[url] { return p }
        var group = "Other"
        var label: String?
        search: for p in config.projects {
            for r in p.rules where !r.pattern.isEmpty && url.contains(r.pattern) {
                group = p.name
                label = r.label.flatMap { $0.isEmpty ? nil : $0 }
                break search
            }
        }
        // A Jira issue belongs to the project in its key: WEB-214 goes to WEB, not to Jira.
        let key = Grouping.issueKey(url, jiraHost: config.jiraHost, miracleHost: config.miracleHost)
        if config.groupIssuesByProject, let key, let dash = key.lastIndex(of: "-") {
            let name = String(key[..<dash])
            group = config.projects.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.name ?? name
        }
        let p = Place(group: group, label: label, kind: key != nil ? "jira" : (label ?? URLComponents(string: url)?.host ?? ""),
                      envs: environmentIndexes(url))
        if places.count > 2000 { places.removeAll() }
        places[url] = p
        return p
    }

    private func group(ofURL url: String) -> String { place(url).group }

    /// The marks whose patterns are in the host (with port); one per axis, the first that matches.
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

    private func environments(_ url: String) -> [Environment] {
        place(url).envs.compactMap { $0 < config.environments.count ? config.environments[$0] : nil }
    }

    /// What `list_tabs` says about a tab besides its id, title, address and state; the same fields as on the Mac.
    func mcpDetails(_ tab: Tab) -> [String: Any] {
        var d: [String: Any] = ["project": group(of: tab), "environment": environments(tab.url).map(\.name).joined(separator: " ")]
        if let label = place(tab.url).label { d["label"] = label }
        if spaces.count > 1 {
            d["workspace"] = tabs.contains { $0 === tab } ? spaces.currentName
                : spaces.all.first { $0.tabs.contains { $0 === tab } }?.name ?? ""
        }
        if let st = tab.jiraStatus { d["jiraStatus"] = st.name }
        if let key = tab.jiraKey { d["jiraKey"] = key }
        if !tab.playing.isEmpty { d["playing"] = true }
        // A page open twice in the workspace on screen, as the sidebar's sign.
        if let k = pageKey(tab.url), tabs.contains(where: { $0 === tab }),
           tabs.contains(where: { $0 !== tab && pageKey($0.url) == k }) { d["duplicate"] = true }
        return d
    }

    /// The marks as Pango markup: a small tag in the mark's colour; `compact` shows a mark that has
    /// a symbol as that symbol (the sidebar), else every mark as a tag (the status line).
    private func marks(_ url: String, dimmed: Bool, compact: Bool) -> String {
        let list = environments(url)
        if list.isEmpty { return "" }
        let ordered = compact ? list.filter { $0.symbol?.isEmpty == false } + list.filter { $0.symbol?.isEmpty != false } : list
        return ordered.map { e -> String in
            let color = RGB(hex: e.color) ?? theme.accent
            let ink = dimmed ? color.blend(theme.sidebar, 0.35) : color
            if compact, let symbol = e.symbol, !symbol.isEmpty {
                return "<span foreground=\"\(ink.hex)\">\(escape(symbol))</span>"
            }
            return badge(e.name, color, dimmed: dimmed)
        }.joined(separator: " ") + " "
    }

    /// A small tag in `color` as Pango markup: a mark (TEST, PROD) or a workspace in the tab search.
    private func badge(_ text: String, _ color: RGB, dimmed: Bool) -> String {
        let ink = dimmed ? color.blend(theme.sidebar, 0.35) : color
        let fill = theme.sidebar.blend(color, dimmed ? 0.14 : 0.24)
        return "<span background=\"\(fill.hex)\" foreground=\"\(ink.hex)\" size=\"72%\" weight=\"bold\" letter_spacing=\"600\"> \(escape(text.uppercased())) </span>"
    }

    /// A page on a test or production system gets a frame in that mark's colour (`frameWidth`).
    private let frameCss = gtk_css_provider_new()
    private var frameKey = ""

    private func updateFrame() {
        var key = ""
        if config.frameWidth > 0, let c = current, let env = environments(c.url).first(where: { $0.framesPage }),
           let color = RGB(hex: config.frameColor(of: env)) ?? RGB(hex: env.color) {
            key = "\(config.frameWidth)px solid \(color.hex)"
        }
        if key == frameKey { return }
        frameKey = key
        gtk_css_provider_load_from_string(frameCss, key.isEmpty ? "" : ".page-frame { border: \(key); }")
    }

    // MARK: Jira status

    /// Sign and colour of an issue: a diamond in the status colour while it is open or in progress
    /// (yellow while in review), a tick when done, a small x in grey when cancelled.
    private func jiraLook(_ status: (name: String, color: String)) -> (sign: String, color: String) {
        let name = status.name.lowercased()
        if Grouping.jiraDropped(name) { return ("✕", theme.dim.hex) }
        if status.color.lowercased() == "#22a06b" { return ("✓", status.color) }
        if name.contains("review") { return ("◆", "#E2B203") }
        return ("◆", status.color)
    }

    /// The colour of a Jira status by its category key, as Jira shows it.
    private static func jiraColor(_ category: String) -> String {
        ["new": "#8590A2", "indeterminate": "#1D7AFC", "done": "#22A06B"][category] ?? "#8590A2"
    }

    /// Asks Jira (from the tab's page, with its sign-in) for the status of the issue the tab shows.
    private func updateJira(_ tab: Tab, force: Bool) {
        guard let key = Grouping.issueKey(tab.url, jiraHost: config.jiraHost, miracleHost: config.miracleHost) else {
            if tab.jiraKey != nil || tab.jiraStatus != nil { tab.jiraKey = nil; tab.jiraStatus = nil; refresh() }
            return
        }
        if !force && key == tab.jiraKey { return }
        tab.jiraKey = key
        guard let view = tab.view else { return }
        let miracle = Grouping.miracleKey(tab.url, host: config.miracleHost) != nil
        callAsync(view, "const key = \(Scripts.literal(key));\n" + (miracle ? Scripts.miracleStatus : Scripts.jiraStatus)) { [weak self, weak tab] result in
            guard let self, let tab, tab.jiraKey == key,
                  let status = result.string.flatMap({ IssueStatus.read(script: $0, miracle: miracle) }) else { return }
            tab.jiraStatus = (status.name, Browser.jiraColor(status.category))
            self.refresh()
        }
    }

    func label(of tab: Tab) -> String {
        if let l = place(tab.url).label { return l + "  " + tab.title }
        return tab.title.isEmpty ? tab.url : tab.title
    }

    /// A project's colour; a group no project names (one made from a Jira key) gets one by its name.
    private func color(ofGroup g: String) -> String {
        config.projects.first { $0.name == g }?.color ?? (g == "Other" ? theme.dim.hex : Grouping.autoColor(g))
    }

    /// The tabs of a group as the sidebar lists them: with `clusterTabs`, one kind together and
    /// the systems in the order local, test, live.
    private func members(_ g: String) -> [Tab] {
        let list = tabs.filter { group(of: $0) == g }
        guard config.clusterTabs else { return list }
        return Grouping.clustered(list, kind: { $0.kind ?? place(listedURL($0)).kind },
                                  rank: { Grouping.environmentRank(environments(listedURL($0)).map(\.name)) })
    }

    /// The kind a tab is listed with inside its group: the one it was put next to by hand, else
    /// the one of its address.
    private func kind(of tab: Tab) -> String { tab.kind ?? place(tab.url).kind }

    /// A tab placed by hand next to `near` stays with that tab's kind, so sorting one kind
    /// together (`clusterTabs`) does not move it away again.
    private func keepPlace(_ tab: Tab, near: Tab?) {
        guard let near, near !== tab else { return }
        let wanted = kind(of: near)
        tab.kind = wanted == place(tab.url).kind ? nil : wanted
    }

    private func toggleGroup(_ g: String) {
        if collapsed.remove(g) == nil { collapsed.insert(g) }
        refresh()
        focusPage()
    }

    /// A dragged tab was dropped at height `y` of the sidebar. Dropped into another group it stays
    /// there whatever its address; dropped back into its own group it follows the address again.
    private func dropped(at y: Double) -> Bool {
        if let group = draggedGroup {
            draggedGroup = nil
            return droppedGroup(group, at: y)
        }
        guard let tab = draggedTab, !rowTabs.isEmpty, let from = tabs.firstIndex(where: { $0 === tab }) else { return false }
        draggedTab = nil
        // Below the last row: the end of the last group.
        var i = rowTabs.count - 1
        var before: Tab?
        if let row = gtk_list_box_get_row_at_y(P(sidebar), Int32(y)) {
            i = min(Int(gtk_list_box_row_get_index(row)), rowTabs.count - 1)
            before = rowTabs[i]
        }
        if before === tab { return false }
        let g = rowGroups[i]
        let last = members(g).last
        tab.group = g == place(tab.url).group ? nil : g
        keepPlace(tab, near: before ?? last)
        tabs.remove(at: from)
        if let before, let at = tabs.firstIndex(where: { $0 === before }) {
            tabs.insert(tab, at: at)
        } else if let last, last !== tab, let at = tabs.firstIndex(where: { $0 === last }) {
            tabs.insert(tab, at: at + 1)
        } else {
            tabs.insert(tab, at: min(from, tabs.count))
        }
        refresh()
        saveSession()
        return true
    }

    /// A dragged group header was dropped at height `y` of the sidebar: on a row of a group above
    /// it, the group goes in front of that group; on a group below it, after it.
    private func droppedGroup(_ group: String, at y: Double) -> Bool {
        let names = groupOrder()
        guard let from = names.firstIndex(of: group) else { return false }
        // Below the last row: the end.
        guard let row = gtk_list_box_get_row_at_y(P(sidebar), Int32(y)) else {
            moveGroup(group, before: nil)
            return true
        }
        let i = Int(gtk_list_box_row_get_index(row))
        guard i >= 0, i < rowGroups.count, let to = names.firstIndex(of: rowGroups[i]), to != from else { return false }
        moveGroup(group, before: to < from ? names[to] : (to + 1 < names.count ? names[to + 1] : nil))
        return true
    }

    /// Puts `group` in front of the group `before` (nil: at the end) and keeps that order.
    private func moveGroup(_ group: String, before: String?) {
        var order = groupOrder()
        guard group != before, let from = order.firstIndex(of: group) else { return }
        order.remove(at: from)
        order.insert(group, at: before.flatMap { order.firstIndex(of: $0) } ?? order.count)
        // Moved groups without a tab at the moment keep their place behind the neighbour they had.
        for (i, name) in movedGroups.enumerated() where !order.contains(name) {
            let prev = movedGroups[..<i].last { order.contains($0) }
            order.insert(name, at: prev.flatMap { order.firstIndex(of: $0) }.map { $0 + 1 } ?? 0)
        }
        movedGroups = order
        refresh()
        saveSession()
    }

    /// Moves the group of the current tab one place up (-1) or down (1).
    private func moveCurrentGroup(_ delta: Int) {
        let names = groupOrder()
        guard let cur = current, let i = names.firstIndex(of: group(of: cur)), names.indices.contains(i + delta) else { return }
        // Down: in front of the group after the next one.
        moveGroup(names[i], before: delta < 0 ? names[i - 1] : (i + 2 < names.count ? names[i + 2] : nil))
    }

    /// Group names in sidebar order: projects as in the config, then "Other", then the rest;
    /// groups moved by hand where they were put.
    private func groupOrder() -> [String] {
        var names = config.projects.map(\.name)
        for t in tabs { let g = group(of: t); if !names.contains(g) { names.append(g) } }
        if let i = names.firstIndex(of: "Other") { names.remove(at: i); names.append("Other") }
        return Grouping.ordered(names.filter { g in tabs.contains { group(of: $0) == g } }, moved: movedGroups)
    }

    /// Tabs in the order the sidebar shows them; next and previous tab follow it.
    func visibleOrder() -> [Tab] {
        groupOrder().flatMap { members($0) }
    }

    func refresh() {
        guard sidebar != nil else { return }
        refreshing = true
        gtk_list_box_remove_all(P(sidebar))
        rowTabs = []
        rowGroups = []
        var selected: Int?
        // Pages open in more than one tab; :dedupe closes the extra ones.
        var seen: Set<String> = []
        var twice: Set<String> = []
        for t in tabs { if let k = pageKey(t.url), !seen.insert(k).inserted { twice.insert(k) } }
        for g in groupOrder() {
            let members = members(g)
            let folded = collapsed.contains(g)
            let color = color(ofGroup: g)
            let header = gtk_label_new(nil)
            let name = escape((folded ? "▸ " : "▾ ") + g.uppercased() + (folded ? "  \(members.count)" : ""))
            gtk_label_set_markup(OpaquePointer(header), "<span foreground=\"\(color)\" letter_spacing=\"800\">\(name)</span>")
            gtk_label_set_xalign(OpaquePointer(header), 0)
            gtk_list_box_append(P(sidebar), header)
            let headerRow = gtk_list_box_get_row_at_index(P(sidebar), Int32(rowTabs.count))
            gtk_list_box_row_set_selectable(headerRow, 0)
            // Not selectable, but a click folds the group.
            gtk_widget_add_css_class(P(O(headerRow)), "group")
            // Dragging the header moves the whole group.
            let headerSource = gtk_drag_source_new()
            gtk_drag_source_set_actions(headerSource, GDK_ACTION_MOVE)
            gtk_drag_source_set_content(headerSource, dragContent)
            on1(O(headerSource), "drag-begin") { [weak self] _ in self?.draggedTab = nil; self?.draggedGroup = g }
            gtk_widget_add_controller(header, P(O(headerSource)))
            rowTabs.append(nil)
            rowGroups.append(g)
            // Tabs of one system in a row (one label or host, one environment): the first says how many.
            var runCounts: [ObjectIdentifier: Int] = [:]
            for (i, n) in Grouping.runs(members, key: { t in
                Grouping.runKey(kind: t.kind ?? place(listedURL(t)).kind, environments: environments(listedURL(t)).map(\.name))
            }) { runCounts[ObjectIdentifier(members[i])] = n }
            // A folded group still lists the tabs not looked at yet.
            for t in members where !folded || t.unseen {
                // As on the Mac: a filled dot for a live tab, a ring for a suspended one, in the group's colour.
                let live = t.view != nil
                let dot = live ? color : (RGB(hex: color).map { $0.blend(theme.sidebar, 0.35).hex } ?? color)
                // A suspended tab's title is italic and a step down from the text colour: the
                // theme's dim colour was hard to read on the sidebar in dark themes, and colour
                // alone leaves too little room between readable and different.
                // A tab opened behind and not looked at yet stands out instead, in the accent
                // colour: it is suspended too, and dimmed it would be lost among the others.
                let ink = t.unseen ? theme.accent.hex : live ? theme.foreground.hex : theme.foreground.blend(theme.sidebar, 0.3).hex
                let l = gtk_label_new(nil)
                // ↻ while it loads, ✕ when its process does not answer. A Jira issue carries the
                // sign of its status, so a finished one is not taken for a green project dot.
                let jira = live || config.jiraStatusWhenSuspended ? t.jiraStatus : nil
                let look = jira.map { jiraLook($0) }
                let sign = t.unresponsive ? "✕" : t.loading ? "↻" : look?.sign ?? (live ? "●" : "○")
                var markup = "<span foreground=\"\(look?.color ?? dot)\" size=\"80%\">\(sign)</span>  "
                markup += marks(t.url, dimmed: !live, compact: true)
                if !t.playing.isEmpty { markup += "<span foreground=\"\(theme.accent.hex)\">♪</span> " }
                if !twice.isEmpty, let k = pageKey(t.url), twice.contains(k) { markup += "<span foreground=\"\(theme.hint.hex)\">◫</span> " }
                let style = t.unseen ? " weight=\"bold\"" : live ? "" : " style=\"italic\""
                if let n = runCounts[ObjectIdentifier(t)] {
                    // The first of several tabs of one system says how many there are, behind its label.
                    let count = "<span foreground=\"\(theme.hint.hex)\"> ×\(n)</span>"
                    if let l = place(t.url).label {
                        markup += "<span foreground=\"\(ink)\"\(style)>\(escape(l))</span>" + count
                            + "<span foreground=\"\(ink)\"\(style)>  \(escape(t.title))</span>"
                    } else {
                        markup += "<span foreground=\"\(ink)\"\(style)>\(escape(label(of: t)))</span>" + count
                    }
                } else {
                    markup += "<span foreground=\"\(ink)\"\(style)>\(escape(label(of: t)))</span>"
                }
                if let st = jira, let look { markup += "  <span foreground=\"\(look.color)\" size=\"85%\">\(escape(st.name))</span>" }
                gtk_label_set_markup(OpaquePointer(l), markup)
                gtk_label_set_xalign(OpaquePointer(l), 0)
                gtk_label_set_ellipsize(OpaquePointer(l), PANGO_ELLIPSIZE_END)
                gtk_widget_set_tooltip_text(l, t.url)
                let source = gtk_drag_source_new()
                gtk_drag_source_set_actions(source, GDK_ACTION_MOVE)
                gtk_drag_source_set_content(source, dragContent)
                on1(O(source), "drag-begin") { [weak self, weak t] _ in self?.draggedGroup = nil; self?.draggedTab = t }
                gtk_widget_add_controller(l, P(O(source)))
                gtk_list_box_append(P(sidebar), l)
                if t === current { selected = rowTabs.count }
                rowTabs.append(t)
                rowGroups.append(g)
            }
        }
        if let selected { gtk_list_box_select_row(P(sidebar), gtk_list_box_get_row_at_index(P(sidebar), Int32(selected))) }
        refreshing = false
        updateStatus()
        overview.changed()
    }

    // MARK: status line

    private func setMode(_ m: Mode) {
        if mode == m { return }
        mode = m
        keys.reset()
        updateStatus()
    }

    func updateStatus() {
        guard status != nil else { return }
        let fill = mode == .normal ? theme.insert : mode == .insert ? theme.accent : theme.hint
        // While the notepad has the keys it shows its own mode above its text; a second mode
        // block down here would only disagree with it.
        var text = note.mode != nil ? " " : " <span background=\"\(fill.hex)\" foreground=\"\(theme.background.hex)\"><b> \(mode.rawValue) </b></span>   "
        let live = tabs.filter { $0.view != nil }.count
        if let w = workspaceTag { text += escape(w) }
        if current?.loading ?? false { text += "loading   " }
        text += "\(tabs.count) \(tabs.count == 1 ? "tab" : "tabs"), \(live) live   "
        // What plays out of sight, so the source of a sound is never a search.
        if let t = playingTabs.first(where: { $0 !== current }) {
            let name = title(t)
            text += escape("♪ " + (name.count > 40 ? String(name.prefix(39)) + "…" : name)) + "   "
        }
        if let f = flashText {
            text += "<span foreground=\"\(theme.foreground.hex)\">\(escape(f))</span>"
        } else if let c = current {
            text += marks(c.url, dimmed: false, compact: false) + escape(c.url)
        }
        if !keys.pending.isEmpty { text += "   <span foreground=\"\(theme.hint.hex)\">\(escape(keys.pending))</span>" }
        gtk_label_set_markup(OpaquePointer(status), text)
        if let c = current { gtk_window_set_title(P(window), (c.title.isEmpty ? c.url : c.title) + " · " + leanVersion) }
    }

    /// The last messages of the status line, oldest first, for `messages` (g<).
    private var messageLog: [(at: Date, text: String)] = []

    /// Puts a note into the list of `messages` (g<) without showing it: for what happens to tabs
    /// in the background, which would cover the status line of the tab on screen.
    func log(_ s: String) {
        messageLog.append((Date(), s))
        if messageLog.count > 100 { messageLog.removeFirst() }
    }

    /// A short message in the status line.
    func flash(_ s: String) {
        log(s)
        flashText = s
        cancelFlash?()
        cancelFlash = after(3) { [weak self] in self?.flashText = nil; self?.updateStatus() }
        updateStatus()
    }

    // MARK: keys

    private func focusPage() {
        // An open tab search or address field keeps the cursor, whatever happens behind it.
        if palette.isOpen { palette.takeFocus(); return }
        // So does the overview: a tab shown behind it must not take its keys.
        if overview.isOpen { overview.focus(); return }
        if let v = current?.view { gtk_widget_grab_focus(P(v)) }
        if note.isVisible { note.updateLabel() }
    }

    // MARK: overview

    /// A tab's handle in the overview. Its address, not its position: positions shift when a tab
    /// closes, and the selection has to stay on the same tab across rebuilds.
    private func overviewID(_ tab: Tab) -> Int { Int(bitPattern: ObjectIdentifier(tab)) }

    private func overviewTab(_ id: Int) -> Tab? { tabs.first { overviewID($0) == id } }

    /// The workspace on screen for the overview: every tab in sidebar order, folded groups and
    /// the sidebar's filter left out of account.
    private func overviewItems() -> (workspace: String, items: [Overview.Item]) {
        let items = visibleOrder().map { t in
            let g = group(of: t)
            // As in the sidebar: a suspended tab's last status only with `jiraStatusWhenSuspended`.
            let live = t.view != nil
            let jira = live || config.jiraStatusWhenSuspended ? t.jiraStatus : nil
            // A suspended tab restored from the session has not looked up its key yet.
            return Overview.Item(id: overviewID(t), title: label(of: t), url: t.url, group: g, groupColor: color(ofGroup: g),
                                 issue: t.jiraKey ?? Grouping.issueKey(t.url, jiraHost: config.jiraHost, miracleHost: config.miracleHost),
                                 status: jira?.name, statusColor: jira?.color,
                                 current: t === current, live: live, marks: environments(t.url).map(\.name))
        }
        return (spaces.currentName, items)
    }

    private func openOverview() {
        if palette.isOpen { palette.close() }
        if findOpen { endFind(keep: false) }
        if mode == .hint { js("window.__lean && window.__lean.hintCancel()") }
        if mode == .visual { js("window.__lean && window.__lean.visualCancel()") }
        setMode(.normal)
        overview.show()
    }

    private func closeOverview() {
        closingColumn = nil
        overview.hide()
        focusPage()
    }

    private func openFromOverview(_ id: Int) {
        guard let tab = overviewTab(id) else { return }
        closeOverview()
        select(tab)
    }

    /// Keys while the overview is open: its own, then Lean's keys as usual (`go` closes it, `gs`
    /// hides the sidebar). Keys that act on the page behind it do nothing. nil hands the key on
    /// (Ctrl+Tab and the Ctrl shortcuts).
    private func overviewKey(_ keyval: UInt32, _ state: UInt32) -> Bool? {
        let ctrl = state & GDK_CONTROL_MASK.rawValue != 0
        let enter = keyval == 0xff0d || keyval == 0xff8d
        if overview.filterHasFocus {
            // Return or Esc leave the field and keep the filter; everything else is typed there.
            if keyval == 0xff1b || enter { overview.leaveFilter(); return true }
            return ctrl ? nil : false
        }
        if let column = closingColumn {
            closingColumn = nil
            if keyval == 0x79 {  // y
                for t in column { close(t) }
                flash("closed \(column.count) \(column.count == 1 ? "tab" : "tabs")")
            } else {
                flash("nothing closed")
            }
            return true
        }
        if ctrl { return nil }
        // Inside a sequence (`g` typed) the key belongs to the sequence: `go`, `gs`.
        if keys.pending.isEmpty {
            switch keyval {
            case 0xff1b: closeOverview(); return true
            case 0x68, 0xff51, 0xff96: overview.move(dx: -1, dy: 0); return true  // h, Left
            case 0x6c, 0xff53, 0xff98: overview.move(dx: 1, dy: 0); return true   // l, Right
            case 0x6a, 0xff54, 0xff99: overview.move(dx: 0, dy: 1); return true   // j, Down
            case 0x6b, 0xff52, 0xff97: overview.move(dx: 0, dy: -1); return true  // k, Up
            case 0xff0d, 0xff8d:
                if let id = overview.selected { openFromOverview(id) }
                return true
            case 0x78:  // x: the selected tab, which can come back with restoreTab
                guard let id = overview.selected, let tab = overviewTab(id) else { return true }
                overview.selected = overview.neighbourOfSelected()
                close(tab)
                overview.rebuild()
                return true
            case 0x58:  // X: the selected tab's column, after a yes
                guard let column = overview.selectedColumn else { return true }
                let list = column.cards.compactMap { overviewTab($0.id) }
                guard !list.isEmpty else { return true }
                closingColumn = list
                flash("close \(list.count) \(list.count == 1 ? "tab" : "tabs") of “\(column.name)”? y/n")
                return true
            case 0xff09: overview.toggleBy(); return true  // Tab
            case 0x2f: overview.focusFilter(); return true  // /
            default: break
            }
        }
        guard let key = Browser.keyName(keyval, state) else { return true }
        if key == "<Esc>" { keys.reset(); updateStatus(); return true }
        switch keys.feed(key) {
        case .action(let a):
            switch a {
            case .scrollDown, .scrollUp, .scrollHalfDown, .scrollHalfUp, .scrollTop, .scrollBottom,
                 .hints, .hintsNewTab, .hintsCopy, .insertMode, .visualMode, .focusInput, .find, .findNext, .findPrev:
                break
            default:
                runKey(a)
            }
        case .wait, .none: break
        }
        updateStatus()
        return true
    }

    // MARK: notepad

    /// Shows the notepad and gives it the keys. From there Esc returns to the page and q closes it.
    private func showNote() {
        note.focus()
    }

    private func leaveNote(close: Bool) {
        if close { note.hide() }
        setMode(.normal)
        focusPage()
    }

    private func js(_ source: String, _ done: ((JSResult) -> Void)? = nil) {
        evaluate(current?.view, source, done)
    }

    /// The frame whose text field has the focus, as the page reported it.
    private var insertFrame: String?

    /// Messages from the page scripts of `tab`: focus, and what plays where.
    private func message(_ value: OpaquePointer?, from tab: Tab) {
        switch jsProperty(value, "type").string {
        case "focus":
            guard tab === current, case .bool(let editable) = jsProperty(value, "editable"),
                  mode != .hint, mode != .visual, !insertForced, !palette.isOpen, !findOpen else { return }
            let frame = jsProperty(value, "frame").string ?? ""
            var top = true
            if case .bool(let t) = jsProperty(value, "top") { top = t }
            if editable, config.insertsByHand(tab.url) {
                // A spreadsheet's hidden field: the keys stay Lean's until `i`.
                insertFrame = nil
                setMode(.normal)
            } else if editable {
                insertFrame = frame
                setMode(.insert)
            } else if top || insertFrame == nil || insertFrame == frame {
                // "No field" counts from the page itself or from the frame that had the field; from
                // another frame it can arrive after the field's own report and would undo it.
                insertFrame = nil
                setMode(.normal)
            }
        case "media":
            guard let frame = jsProperty(value, "frame").string, case .bool(let on) = jsProperty(value, "playing") else { return }
            if on {
                if tab.playing.isEmpty { tab.playingSince = Date() }
                tab.playing.insert(frame)
                tab.paused = false
            } else {
                tab.playing.remove(frame)
            }
            refresh()
        case "mediaVideo":
            guard let frame = jsProperty(value, "frame").string, case .bool(let present) = jsProperty(value, "present") else { return }
            var top = false
            if case .bool(let t) = jsProperty(value, "top") { top = t }
            tab.videos[frame] = present ? top : nil
        case "mediaPosition", "mediaAsk":
            guard config.resumeMedia, let url = jsProperty(value, "url").string,
                  case .number(let duration) = jsProperty(value, "duration") else { return }
            if case .number(let time) = jsProperty(value, "time") {
                // Near the start or the end there is nothing to return to.
                if time > 10 && time < duration - 10 { tab.mediaPosition = (url, time, duration) }
                else if let p = tab.mediaPosition, sameMedia(p.url, url) { tab.mediaPosition = nil }
            } else {
                // Always answered, also with "nothing kept" (-1): the page reports positions only after it.
                // Lean reaches only the top frame here; media.js passes the answer down to the one asking.
                let kept = tab.mediaPosition.flatMap { sameMedia($0.url, url) && abs($0.duration - duration) < 2 ? $0.time : nil }
                evaluate(tab.view, "window.__leanMedia && window.__leanMedia.all('seek', [\(kept ?? -1), \(duration)])")
            }
        default: break
        }
    }

    // MARK: media

    /// Whether two addresses show the same video: same site and path, and the same `v` where
    /// there is one. YouTube adds and drops other parameters while it loads.
    private func sameMedia(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        guard let x = URLComponents(string: a), let y = URLComponents(string: b),
              x.host == y.host, x.path == y.path else { return false }
        func video(_ c: URLComponents) -> String? { c.queryItems?.first { $0.name == "v" }?.value }
        return video(x) == video(y)
    }

    /// Tabs that play something with sound, the one that started last first.
    private var playingTabs: [Tab] {
        let known = allTabs.filter { !$0.playing.isEmpty }.sorted { $0.playingSince > $1.playingSince }
        // What WebKit hears but the page script does not see: a player that keeps its video in
        // its shadow root (joyn.at and others).
        let unseen = allTabs.filter { t in
            t.playing.isEmpty && t.view.map { webkit_web_view_is_playing_audio(P($0)) != 0 } ?? false
        }
        return known + unseen
    }

    private func title(_ t: Tab) -> String { t.title.isEmpty ? t.url : t.title }

    /// gm: pauses every playing tab, or starts again what this last paused.
    private func playPause() {
        let now = playingTabs
        if !now.isEmpty {
            for t in now {
                t.paused = true
                // pauseDeep also finds a video inside a player's shadow root.
                evaluate(t.view, "window.__leanMedia && window.__leanMedia.all('\(t.playing.isEmpty ? "pauseDeep" : "pause")')")
            }
            flash("Paused: " + title(now[0]))
            return
        }
        let paused = allTabs.filter { $0.paused && $0.view != nil }
        guard !paused.isEmpty else { flash("Nothing is playing"); return }
        for t in paused {
            evaluate(t.view, "window.__leanMedia && window.__leanMedia.all('resume')")
            t.paused = false
        }
        flash("Playing: " + title(paused[0]))
    }

    /// Space: plays or pauses the video of the page in front; the tab search on a page that never
    /// reported a video. Lean reaches only the top frame: when nothing happens there, the frames
    /// below are told through media.js.
    private func playPauseHere() {
        guard let tab = current, let view = tab.view, !(tab.videos.isEmpty && tab.playing.isEmpty) else {
            run(.tabSearch); return
        }
        evaluate(view, "window.__leanMedia ? window.__leanMedia.toggle() : ''") { [weak self] result in
            guard let self, (result.string ?? "").isEmpty else { return }
            // A frame below with a video, or one playing that is not the top one: pass it on.
            if tab.videos.values.contains(false) || !tab.playing.isEmpty {
                evaluate(view, "window.__leanMedia && window.__leanMedia.all('toggle')")
            } else {
                self.run(.tabSearch)
            }
        }
    }

    /// gv: leaves fullscreen, or shows the main video of the page in fullscreen. Without one, the
    /// biggest embedded frame (a player from another site): Lean can only run this in the top frame.
    private func fullscreenVideo() {
        guard let view = current?.view else { return }
        evaluate(view, "window.__leanMedia ? window.__leanMedia.fullscreen(true) : ''") { [weak self] result in
            if (result.string ?? "").isEmpty { self?.flash("No video on this page") }
        }
    }

    /// gM: shows the tab that is playing (not the one in front), or the one `playPause` stopped.
    private func goToPlaying() {
        let target = playingTabs.first { $0 !== current } ?? allTabs.first { $0.paused && $0 !== current }
        guard let target else { flash(playingTabs.isEmpty ? "Nothing is playing" : "This tab is the one playing"); return }
        reveal(target)
    }

    // MARK: duplicates and once-only sites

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
        // The workspace on screen only: another workspace may have the same page on purpose.
        guard config.noDuplicates, let key = pageKey(url),
              let has = tabs.first(where: { $0 !== except && pageKey($0.url) == key }) else { return nil }
        if let r = refusedDuplicate, r.key == key, Date().timeIntervalSince(r.at) < 6 {
            refusedDuplicate = nil
            return nil
        }
        refusedDuplicate = (key, Date())
        return has
    }

    private func showDuplicate(_ tab: Tab) -> Tab {
        reveal(tab)
        flash("already open: switched to its tab (open it again for a second one)")
        return tab
    }

    /// The tab of a once-only site (`singleTab`) that is open already.
    private func singleTab(for url: String, except: Tab? = nil) -> Tab? {
        guard config.singleTabOn, let entry = config.singleTab.first(where: { Config.site($0, covers: url) }) else { return nil }
        return allTabs.first { $0 !== except && Config.site(entry, covers: $0.url) }
    }

    private func showSingle(_ tab: Tab) -> Tab {
        reveal(tab)
        flash((URLComponents(string: tab.url)?.host ?? "this site") + " is already open: switched to its tab")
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
            for (i, w) in spaces.all.enumerated() where i != spaces.index && !w.hidden { pool += w.tabs }
        }
        let here = Set(tabs.map { ObjectIdentifier($0) })
        var byPage: [String: [Tab]] = [:]
        for t in pool { if let k = pageKey(t.url) { byPage[k, default: []].append(t) } }
        var count = 0
        for group in byPage.values where group.count > 1 {
            // A tab on screen in another pane stays before a live one that is not on screen.
            func rank(_ t: Tab) -> Int {
                t === current ? 4 : panes.isVisible(t) ? 3 : here.contains(ObjectIdentifier(t)) ? 2 : t.view != nil ? 1 : 0
            }
            let keep = group.max { (rank($0), $0.shown) < (rank($1), $1.shown) }
            for t in group where t !== keep { close(t); count += 1 }
        }
        let none = scope == "ws" && spaces.count > 1 ? "no page is open twice in the workspaces" : "no page is open twice"
        flash(count == 0 ? none : count == 1 ? "closed 1 duplicate tab; X brings it back" : "closed \(count) duplicate tabs; X brings them back")
    }

    // MARK: cache

    /// gc: removes what WebKit cached for the current tab's site and loads the page anew.
    /// `everything` (`:cc all`) also removes cookies and storage, which signs the site out.
    private func clearCache(everything: Bool, cookiesOnly: Bool = false) {
        guard let tab = current, tab.view != nil, let host = URLComponents(string: tab.url)?.host?.lowercased() else {
            flash("Clear cache: no site in this tab")
            return
        }
        if cookiesOnly { clearCookies(tab, host: host); return }
        let manager = webkit_network_session_get_website_data_manager(P(session))
        let types = everything ? WEBKIT_WEBSITE_DATA_ALL : WebKitWebsiteDataTypes(rawValue:
            WEBKIT_WEBSITE_DATA_MEMORY_CACHE.rawValue | WEBKIT_WEBSITE_DATA_DISK_CACHE.rawValue
            | WEBKIT_WEBSITE_DATA_OFFLINE_APPLICATION_CACHE.rawValue | WEBKIT_WEBSITE_DATA_SERVICE_WORKER_REGISTRATIONS.rawValue
            | WEBKIT_WEBSITE_DATA_DOM_CACHE.rawValue)
        let (fetched, data) = asyncCallback { [weak self, weak tab] _, res in
            let all = webkit_website_data_manager_fetch_finish(manager, res, nil)
            // A record is named after the site (example.com), which covers its subdomains.
            var mine: UnsafeMutablePointer<GList>?
            var site = host
            var node = all
            while let n = node {
                if let c = webkit_website_data_get_name(OpaquePointer(n.pointee.data)) {
                    let name = String(cString: c).lowercased()
                    if host == name || host.hasSuffix("." + name) { mine = g_list_append(mine, n.pointee.data); site = name }
                }
                node = n.pointee.next
            }
            let done = { [weak self, weak tab] in
                g_list_free(mine)
                g_list_free_full(all) { webkit_website_data_unref(OpaquePointer($0)) }
                if let v = tab?.view { webkit_web_view_reload_bypass_cache(P(v)) }
                self?.flash(everything ? "Cache, cookies and storage of \(site) removed" : "Cache of \(site) removed")
            }
            guard mine != nil else { done(); return }
            let (removed, data2) = asyncCallback { _, res2 in
                _ = webkit_website_data_manager_remove_finish(manager, res2, nil)
                done()
            }
            webkit_website_data_manager_remove(manager, types, mine, nil, removed, data2)
        }
        webkit_website_data_manager_fetch(manager, types, nil, fetched, data)
    }

    /// `:cc cookies`: removes only the cookies the tab's page gets, its host's and those of the
    /// domains above it. Other hosts of the same site keep theirs, and stay signed in.
    private func clearCookies(_ tab: Tab, host: String) {
        let manager = webkit_network_session_get_cookie_manager(P(session))
        let (got, data) = asyncCallback { [weak self, weak tab] _, res in
            let list = webkit_cookie_manager_get_cookies_finish(manager, res, nil)
            var cookies: [gpointer] = []
            var node = list
            while let n = node { if let c = n.pointee.data { cookies.append(c) }; node = n.pointee.next }
            var left = cookies.count
            let done = { [weak self, weak tab] in
                g_list_free_full(list) { soup_cookie_free(OpaquePointer($0)) }
                if let v = tab?.view { webkit_web_view_reload_bypass_cache(P(v)) }
                self?.flash(cookies.isEmpty ? "No cookies for \(host)" : "\(cookies.count) cookies of \(host) removed")
            }
            guard left > 0 else { done(); return }
            for c in cookies {
                let (deleted, data2) = asyncCallback { _, res2 in
                    _ = webkit_cookie_manager_delete_cookie_finish(manager, res2, nil)
                    left -= 1
                    if left == 0 { done() }
                }
                webkit_cookie_manager_delete_cookie(manager, OpaquePointer(c), nil, deleted, data2)
            }
        }
        webkit_cookie_manager_get_cookies(manager, tab.url, nil, got, data)
    }

    private func handleKey(_ keyval: UInt32, _ state: UInt32) -> Bool {
        let ctrl = state & GDK_CONTROL_MASK.rawValue != 0
        if palette.isOpen {
            // The field lost the cursor (a page or a click took it): a key gets it back and is
            // typed there, instead of going to the page.
            let lost = palette.takeFocus()
            if keyval == 0xff1b { palette.close(); return true }
            // Downloads palette: Ctrl+Return shows the file in its folder, Shift+Return opens the
            // page it came from, Alt+Return copies its path.
            if pickingDownloads, keyval == 0xff0d || keyval == 0xff8d, let i = palette.selectedItem?.tag,
               i >= 0, i < downloadChoices.count {
                let use: DownloadUse? = ctrl ? .reveal : state & GDK_SHIFT_MASK.rawValue != 0 ? .source
                    : state & GDK_ALT_MASK.rawValue != 0 ? .copyPath : nil
                if let use {
                    palette.close()
                    useDownload(downloadChoices[i], use)
                    return true
                }
            }
            // As on the Mac: the arrow keys and Tab move through the lines. Left to GTK, Down
            // took the focus out of the text field and Return then did nothing.
            switch keyval {
            case 0xff54, 0xff99: palette.moveSelection(1); return true   // Down, KP_Down
            case 0xff52, 0xff97: palette.moveSelection(-1); return true  // Up, KP_Up
            case 0xff09 where !ctrl: palette.moveSelection(1); return true   // Tab
            case 0xfe20 where !ctrl: palette.moveSelection(-1); return true  // Shift+Tab
            default: break
            }
            if ctrl, let c = Unicode.Scalar(gdk_keyval_to_unicode(gdk_keyval_to_lower(keyval))) {
                if c == "j" || c == "n" { palette.moveSelection(1); return true }
                if c == "k" || c == "p" { palette.moveSelection(-1); return true }
            }
            // GTK picked the page as the key's target before the field took the cursor back.
            if lost { palette.forwardKey(keyController); return true }
            return false
        }
        if findOpen {
            if keyval == 0xff1b { endFind(keep: false); return true }
            return false
        }
        // Super and Alt belong to the window manager (Hyprland) and to the page.
        if state & (GDK_ALT_MASK.rawValue | GDK_SUPER_MASK.rawValue) != 0 { return false }
        // The notepad has its own keys; only Ctrl+Tab stays Lean's.
        let ctrlTab = ctrl && (keyval == 0xff09 || keyval == 0xfe20)
        if note.hasFocus, !ctrlTab { return note.handleKey(keyval, state) }
        if overview.isOpen, let handled = overviewKey(keyval, state) { return handled }
        guard let key = Browser.keyName(keyval, state) else { return false }
        let shortcut = mode == .hint || mode == .visual ? nil : Browser.shortcut(keyval, state)

        if key == "<C-Tab>" || key == "<C-S-Tab>" {
            keys.reset()
            guard case .action(let a) = keys.feed(key) else { return false }
            if mode == .hint { js("window.__lean && window.__lean.hintCancel()"); setMode(.normal) }
            if mode == .visual { js("window.__lean && window.__lean.visualCancel()"); setMode(.normal) }
            run(a)
            return true
        }

        switch mode {
        case .insert:
            if key == "<Esc>" {
                insertForced = false
                // A spreadsheet keeps its field: without it, its arrow keys stop working.
                if !config.insertsByHand(current?.url ?? "") { js("window.__lean && window.__lean.blur()") }
                setMode(.normal)
                return true
            }
            if let shortcut { run(shortcut); return true }
            return false
        case .hint:
            if key.count == 1, config.hintChars.contains(key.lowercased()) {
                js("window.__lean ? window.__lean.hintKey('\(key.lowercased())') : 'none'") { [weak self] value in
                    self?.hintResult(value.string ?? "none")
                }
            } else {
                js("window.__lean && window.__lean.hintCancel()")
                setMode(.normal)
            }
            return true
        case .visual:
            if key == "<Esc>" || key == "v" {
                js("window.__lean && window.__lean.visualCancel()")
                setMode(.normal)
            } else if key.count == 1 {
                js("window.__lean ? window.__lean.visualKey(\(Scripts.literal(key))) : 'exit'") { [weak self] value in
                    self?.visualResult(value.string ?? "exit")
                }
            }
            return true
        case .normal:
            if key == "<Esc>" {
                keys.reset()
                return false
            }
            // Key names leave Shift out, so Ctrl+Shift+P would be <C-p> (previous tab) and
            // Ctrl+Shift+I <C-i> (forward). With Ctrl and Shift held the shortcut goes first.
            if let shortcut, ctrl, state & GDK_SHIFT_MASK.rawValue != 0 {
                keys.reset()
                run(shortcut)
                updateStatus()
                return true
            }
            switch keys.feed(key) {
            case .action(let a):
                runKey(a)
                updateStatus()  // clears the first key of a sequence from the status line
                return true
            case .wait: updateStatus(); return true
            case .none:
                // A key bound in `keys` wins over the fixed shortcut.
                if let shortcut { run(shortcut); return true }
                // On a spreadsheet a free key would land in a cell: only keys that move get through.
                if config.insertsByHand(current?.url ?? ""), Browser.types(keyval, state) { return true }
                return false
            }
        }
    }

    /// Whether a key types or deletes text: a character without Ctrl, Backspace, Delete.
    static func types(_ keyval: UInt32, _ state: UInt32) -> Bool {
        if keyval == 0xff08 || keyval == 0xffff { return true }
        if state & GDK_CONTROL_MASK.rawValue != 0 { return false }
        let c = gdk_keyval_to_unicode(keyval)
        return c >= 0x20 && c != 0x7f
    }

    /// The Mac's menu shortcuts with Ctrl in place of Cmd; Linux has no menu bar. Ctrl+W is left
    /// out: it starts the pane keys, and in a text field a Vim hand types it to delete a word.
    static func shortcut(_ keyval: UInt32, _ state: UInt32) -> Action? {
        guard state & GDK_CONTROL_MASK.rawValue != 0,
              let c = Unicode.Scalar(gdk_keyval_to_unicode(gdk_keyval_to_lower(keyval))) else { return nil }
        let shift = state & GDK_SHIFT_MASK.rawValue != 0
        switch (Character(c), shift) {
        case ("t", false): return .openNewTab
        case ("t", true): return .restoreTab
        case ("l", false): return .editUrl
        case ("k", false): return .tabSearch
        case ("r", false): return .reload
        case ("r", true): return .restartTab
        case ("f", false): return .find
        case ("g", false): return .findNext
        case ("g", true): return .findPrev
        case ("s", true): return .toggleSidebar
        case ("i", true): return .devTools
        case ("p", true): return .passbolt
        case (",", false): return .settings
        // Zoom of the current site. Plus is Shift and = on an American keyboard, its own key on a German one.
        case ("+", _), ("=", _): return .zoomIn
        case ("-", _): return .zoomOut
        case ("0", _): return .zoomReset
        // Panes. The Mac's Cmd+D is Vimium's <C-d> here, its Cmd+Opt+arrows need Alt (Hyprland's)
        // and Ctrl+arrows move by word in a text field. Split down is Ghostty's Linux key; its
        // split right, Ctrl+Shift+O, would be <C-o> (back) in normal mode, as Ctrl+Shift+W would
        // start the pane keys. Focus goes by Vim's h j k l.
        case ("b", true): return .splitRight
        case ("e", true): return .splitDown
        case ("h", true): return .paneLeft
        case ("j", true): return .paneDown
        case ("k", true): return .paneUp
        case ("l", true): return .paneRight
        case ("x", true): return .closePane
        default: return nil
        }
    }

    /// Vim-style name of a key, as `KeyMapper.name(for:)` gives it on the Mac.
    static func keyName(_ keyval: UInt32, _ state: UInt32) -> String? {
        if keyval == 0xff1b { return "<Esc>" }
        if state & GDK_CONTROL_MASK.rawValue != 0 {
            if keyval == 0xff09 { return "<C-Tab>" }
            if keyval == 0xfe20 { return "<C-S-Tab>" }  // ISO_Left_Tab: Shift+Tab
            let u = gdk_keyval_to_unicode(gdk_keyval_to_lower(keyval))
            guard u > 32, u < 127, let s = Unicode.Scalar(u) else { return nil }
            return "<C-\(Character(s))>"
        }
        let u = gdk_keyval_to_unicode(keyval)
        if u == 32 { return "<Space>" }
        guard u > 32, u != 127, let s = Unicode.Scalar(u) else { return nil }
        return String(Character(s))
    }

    private func hintResult(_ result: String) {
        if result == "pending" { return }
        if result.hasPrefix("open:") { openBehind(String(result.dropFirst(5))) }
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
        gdk_clipboard_set_text(gtk_widget_get_clipboard(P(window)), text)
        flash(note)
    }

    private func scroll(_ kind: String) {
        js("window.__lean && window.__lean.scroll('\(kind)', \(config.scrollStep), \(config.smoothScroll), \(times))")
    }

    /// Several steps through the tab's history at once (`2H`); as far as it goes when there are fewer.
    private func history(_ steps: Int) {
        guard let view = current?.view, let list = webkit_web_view_get_back_forward_list(P(view)) else { return }
        var n = steps
        while n != 0 {
            if let item = webkit_back_forward_list_get_nth_item(list, Int32(n)) {
                webkit_web_view_go_to_back_forward_list_item(P(view), item)
                return
            }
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
            for _ in 0..<(action.repeats ? count : 1) { run(action) }
        }
    }

    /// `ma` remembers the scroll position, `'a` returns to it; uppercase marks also remember the
    /// page. `''` goes back to where the page was before the last jump.
    private func mark(_ action: Action, _ key: String) {
        guard let c = current else { return }
        if action == .jumpMark, key == "'" || key == "`" {
            js("window.__lean ? window.__lean.jumpBack(\(config.smoothScroll)) : false") { [weak self] value in
                if case .bool(true) = value { return }
                self?.flash("no earlier position")
            }
            return
        }
        guard Marks.valid(key) else { flash("marks are letters: a-z for this page, A-Z for any page"); return }
        if action == .setMark {
            let url = c.url
            js("window.__lean ? window.__lean.scrollY() : 0") { [weak self] value in
                var y = 0.0
                if case .number(let n) = value { y = n }
                self?.marks.set(key, url: url, y: y)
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

    // MARK: actions

    private func run(_ action: Action, argument: String = "") {
        if !argument.isEmpty {
            if action == .openNewTab || (action == .open && current == nil) {
                select(newTab(url: config.address(for: argument)))
                return
            }
            if action == .open, let c = current {
                navigate(c, to: config.address(for: argument))
                return
            }
        }
        let view = current?.view
        switch action {
        case .scrollDown: scroll("down")
        case .scrollUp: scroll("up")
        case .scrollHalfDown: scroll("halfDown")
        case .scrollHalfUp: scroll("halfUp")
        case .scrollTop: scroll("top")
        case .scrollBottom: scroll("bottom")
        case .back: if times > 1 { history(-times) } else if let view { webkit_web_view_go_back(P(view)) }
        case .forward: if times > 1 { history(times) } else if let view { webkit_web_view_go_forward(P(view)) }
        case .reload:
            // Reloading the error page would show it again; load the address that failed.
            if let c = current, let failed = c.failedURL { navigate(c, to: failed) } else if let view { webkit_web_view_reload(P(view)) }
        case .hardReload:
            // Every file of the page is fetched again, not taken from the cache; nothing is deleted.
            if let c = current, let failed = c.failedURL { navigate(c, to: failed) } else if let view { webkit_web_view_reload_bypass_cache(P(view)) }
        case .nextTab, .prevTab:
            let order = visibleOrder()
            guard let c = current, let i = order.firstIndex(where: { $0 === c }), order.count > 1 else { break }
            select(order[(i + (action == .nextTab ? 1 : order.count - 1)) % order.count])
        case .nextProject, .prevProject:
            let groups = groupOrder()
            guard let c = current, let i = groups.firstIndex(of: group(of: c)), groups.count > 1 else { break }
            let g = groups[(i + (action == .nextProject ? 1 : groups.count - 1)) % groups.count]
            // The project's most recently used tab; among tabs never shown, the first.
            if let t = tabs.filter({ group(of: $0) == g }).max(by: { $0.shown < $1.shown }) { select(t) }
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
                if case .bool(true) = value { return }
                self?.flash(next ? "no link to a next page" : "no link to a previous page")
            }
        case .focusInput:
            js("window.__lean ? window.__lean.focusInput() : false") { [weak self] value in
                if case .bool(true) = value { return }
                self?.flash("no text field on this page")
            }
        case .visualMode:
            js("window.__lean ? window.__lean.visual() : false") { [weak self] value in
                if case .bool(true) = value { self?.setMode(.visual) } else { self?.flash("no text on screen to select") }
            }
        case .setMark, .jumpMark: flash(action == .setMark ? "m needs a letter: ma" : "' needs a letter: 'a")
        case .closeTab: if let c = current { close(c) }
        case .restoreTab:
            if closed.isEmpty { flash("no closed tab") } else { restoreClosed(at: closed.count - 1) }
        case .closedTabs: closedPalette()
        case .moveTabUp, .moveTabDown:
            guard let c = current else { break }
            // With its neighbour as the sidebar lists them.
            let list = members(group(of: c))
            guard let at = list.firstIndex(where: { $0 === c }) else { break }
            let other = at + (action == .moveTabUp ? -1 : 1)
            guard other >= 0, other < list.count, let a = tabs.firstIndex(where: { $0 === c }),
                  let b = tabs.firstIndex(where: { $0 === list[other] }) else { break }
            keepPlace(c, near: list[other])
            tabs.swapAt(a, b)
            refresh()
        case .open: openPalette(text: "", newTab: false, placeholder: "Open in this tab")
        case .openNewTab: openPalette(text: "", newTab: true, placeholder: "Open in new tab")
        case .blankTab: run(.openNewTab, argument: "about:blank")
        case .editUrl: openPalette(text: current?.url ?? "", newTab: false, placeholder: "Edit URL")
        case .tabSearch: tabPalette(text: "", remote: nil)
        case .command: commandPalette()
        case .hints, .hintsNewTab, .hintsCopy:
            let chars = config.hintChars.filter { $0.isLetter || $0.isNumber }
            let kind = action == .hintsNewTab ? "tab" : action == .hintsCopy ? "copy" : ""
            js("window.__lean ? window.__lean.hints('\(chars)', '\(kind)') : 0") { [weak self] value in
                if let n = value.int, n > 0 { self?.setMode(.hint) }
            }
        case .insertMode:
            insertForced = true
            setMode(.insert)
        case .copyUrl:
            guard let c = current else { break }
            gdk_clipboard_set_text(gtk_widget_get_clipboard(P(window)), c.url)
            flash("copied " + c.url)
        case .pasteOpen, .pasteOpenNewTab:
            readClipboard { [weak self] text in
                guard let self else { return }
                // The first line only: a copied block of text is not one address.
                guard let line = (text ?? "").split(whereSeparator: \.isNewline).first.map(String.init)?
                    .trimmingCharacters(in: .whitespaces), !line.isEmpty else {
                    self.flash("clipboard is empty")
                    return
                }
                self.run(action == .pasteOpen ? .open : .openNewTab, argument: line)
            }
        case .find: startFind()
        case .findNext: find(next: true)
        case .findPrev: find(next: false)
        case .reloadConfig:
            // A problem in the file stays in the status line instead of "config reloaded".
            if loadConfig() { flash("config reloaded") }
        case .toggleSidebar:
            gtk_widget_set_visible(P(sideColumn), gtk_widget_get_visible(P(sideColumn)) == 0 ? 1 : 0)
            updateStatus()
        case .overview:
            if overview.isOpen { closeOverview() } else { openOverview() }
        case .toggleGroup:
            if let c = current { toggleGroup(group(of: c)) }
        case .foldAll:
            collapsed = Set(groupOrder())
            refresh()
        case .unfoldAll:
            collapsed = []
            refresh()
        case .devTools, .devConsole:
            if let view, let inspector = webkit_web_view_get_inspector(P(view)) { webkit_web_inspector_show(inspector) }
            // WebKitGTK can only show the inspector; opening its console tab is not in its API.
            if action == .devConsole, view != nil { flash("Ctrl+Alt+C in the inspector shows the console") }
        case .restartTab: if let c = current { restart(c) }
        case .notes: showNote()
        case .downloads: downloadsPalette()
        case .save: saveCurrent()
        case .saveSession:
            saveSession()
            flash("session saved")
        case .quit:
            saveSession()
            g_application_quit(P(app))
        case .adblockSite: toggleAdblockSite()
        case .settings: settings.show()
        case .showKeys: settings.show(page: "Keys")
        case .randomTheme:
            if let name = ThemeFile.names().randomElement() {
                Config.set("theme", name)
                loadConfig()
                flash("theme: " + name)
            } else {
                flash("no themes found: put Ghostty theme files into ~/.config/lean/themes")
            }
        case .clearCache:
            let how = argument.lowercased().trimmingCharacters(in: .whitespaces)
            clearCache(everything: how == "all", cookiesOnly: how == "cookies")
        case .playPause: playPause()
        case .playPauseHere: playPauseHere()
        case .fullscreenVideo: fullscreenVideo()
        case .goToPlaying: goToPlaying()
        case .closeDuplicates: closeDuplicates(argument)
        case .jiraSearch:
            if config.jiraHost.isEmpty { flash("Jira search: set jiraHost first"); break }
            tabPalette(text: "j " + argument, remote: "j ")
        case .confluenceSearch:
            if RemoteSearch.confluence(config) == nil { flash("Confluence search: set confluenceHost first"); break }
            tabPalette(text: "c " + argument, remote: "c ")
        case .miracleSearch:
            if RemoteSearch.miracle(config).isEmpty { flash("MirACLe search: set miracleHost first"); break }
            tabPalette(text: "m " + argument, remote: "m ")
        case .togglePaint:
            Config.set("paintPages", !config.paintPages)
            loadConfig()
            flash(config.paintPages ? "pages painted in theme colours" : "pages in their own colours")
        case .passbolt: passbolt.lookup(pageUrl: current?.url, config: config)
        case .kittens: if !kittens.show(over: window) { flash("kittens need the window's overlay") }
        case .splitRight, .splitDown, .paneLeft, .paneRight, .paneUp, .paneDown, .paneNext, .closePane, .closeOtherPanes,
             .workspace, .nextWorkspace, .prevWorkspace, .renameWorkspace, .closeWorkspace, .moveToWorkspace, .moveAllToWorkspace, .hideWorkspace:
            _ = runPanes(action, argument: argument)
        case .zoomIn: changeZoom(1)
        case .zoomOut: changeZoom(-1)
        case .zoomReset: changeZoom(0)
        case .messages: messagesPalette()
        case .refreshJira: refreshJira()
        case .defaultBrowser: makeDefaultBrowser()
        case .moveGroupUp: moveCurrentGroup(-1)
        case .moveGroupDown: moveCurrentGroup(1)
        case .resetGroupOrder:
            movedGroups = []
            refresh()
            saveSession()
            flash("groups in their usual order")
        case .extensionPopup:
            flash("extensions do not exist on Linux: WebKitGTK cannot load them")
        case .filterTabs, .bookmark, .bookmarks, .removeBookmark, .tabMemory, .mediaTabs:
            flash("\(action.rawValue) is not in the Linux version yet")
        }
    }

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
            if let v = tab?.view { webkit_web_view_reload(P(v)) }
            self?.flash(wasAllowed ? "Ads blocked on \(host)" : "Ads allowed on \(host); ga blocks them again")
        }
    }

    private func navigate(_ tab: Tab, to url: String) {
        if let has = singleTab(for: url, except: tab) { _ = showSingle(has); return }
        if let has = duplicate(of: url, except: tab) { _ = showDuplicate(has); return }
        tab.url = url
        if let v = tab.view { webkit_web_view_load_uri(P(v), url) } else { select(tab) }
        focusPage()
    }

    // MARK: palette

    private func openPalette(text: String, newTab: Bool, placeholder: String) {
        pickingDownloads = false
        palette.show(placeholder: placeholder, text: text, items: { [weak self] typed in
            guard let self else { return [] }
            var items: [PaletteItem] = []
            let t = typed.trimmingCharacters(in: .whitespaces)
            if !t.isEmpty {
                // What was typed comes first, so Return opens it.
                let url = self.config.address(for: t)
                items.append(PaletteItem(title: t, detail: url == t ? "" : url) { [weak self] in self?.openTyped(url, newTab: newTab) })
            }
            let q = t.lowercased()
            for p in self.config.projects {
                for r in p.rules {
                    for u in r.urls where q.isEmpty || u.lowercased().contains(q) || (r.label ?? "").lowercased().contains(q) {
                        items.append(PaletteItem(title: r.label ?? u, detail: p.name + "  " + u) { [weak self] in
                            self?.openTyped(u, newTab: newTab)
                        })
                    }
                }
            }
            return items
        }, fallback: { [weak self] typed in
            guard let self else { return }
            self.openTyped(self.config.address(for: typed), newTab: newTab)
        })
    }

    private func openTyped(_ url: String, newTab: Bool) {
        if newTab || current == nil { select(self.newTab(url: url)) } else if let c = current { navigate(c, to: url) }
    }

    /// The tab search. With a search of Jira, Confluence or MirACLe on (`jiraSearch`,
    /// `confluenceSearch`, `miracleSearch`, or `remote` for gj, gk and gK), text after its prefix (`j `, `c `, `m `) is also looked up there;
    /// what is found comes below the tabs.
    private func tabPalette(text: String, remote: String?) {
        pickingDownloads = false
        let searches = RemoteSearch.all(config, asked: remote)
        remoteQuery = ""
        remoteRows = []
        let hint = RemoteSearch.hint(searches)
        palette.show(placeholder: "Search tabs" + hint, text: text, items: { [weak self] typed in
            guard let self else { return [] }
            var q = typed.lowercased()
            let asked = searches.filter { q.hasPrefix($0.prefix) }
            if let search = asked.first {
                q = String(q.dropFirst(search.prefix.count)).trimmingCharacters(in: .whitespaces)
                self.searchRemote(asked, typed: typed)
            }
            // With several workspaces every row says where its tab is, the one on screen too:
            // the same page can be open in more than one.
            let here = self.spaces.count > 1 ? self.spaces.index : nil
            let rows = self.visibleOrder().compactMap { tab in
                self.tabItem(tab, workspace: here, query: q) { [weak self] in self?.select(tab) }
            }
            return rows + self.otherWorkspaceItems(q) + (asked.isEmpty ? [] : self.remoteRows.flatMap { $0 })
        }, fallback: nil)
    }

    /// A tab as a row of the tab search, as the sidebar shows it: the Jira sign in the status
    /// colour or the group's dot, and the marks of test and production systems. `workspace` adds
    /// that workspace's name as a tag in its colour at the end of the row. Nil if the tab does
    /// not match every word of `query` (lowercased) in its title, address, group, Jira status,
    /// marks or workspace, so `prod shop` finds the shop on the production host.
    func tabItem(_ tab: Tab, workspace: Int?, query: String, run: @escaping () -> Void) -> PaletteItem? {
        let live = tab.view != nil
        let jira = live || config.jiraStatusWhenSuspended ? tab.jiraStatus : nil
        let detail = group(of: tab) + (jira.map { "  " + $0.name } ?? "")
        let place = workspace.flatMap { spaces.all.indices.contains($0) ? spaces.all[$0].name : nil }
        let words = query.split(whereSeparator: \.isWhitespace)
        if !words.isEmpty {
            let marks = environments(tab.url).map(\.name).joined(separator: " ")
            let hay = [tab.title, tab.url, label(of: tab), detail, marks, place ?? ""].joined(separator: " ").lowercased()
            if !words.allSatisfy({ hay.contains($0) }) { return nil }
        }
        var item = PaletteItem(title: label(of: tab), detail: detail, run: run)
        let color = color(ofGroup: group(of: tab))
        let dot = live ? color : (RGB(hex: color).map { $0.blend(theme.sidebar, 0.35).hex } ?? color)
        let look = jira.map { jiraLook($0) }
        item.sign = (look?.sign ?? (live ? "●" : "○"), look?.color ?? dot)
        item.lead = marks(tab.url, dimmed: false, compact: true)
        if let workspace, let place {
            // Each workspace in its own colour, the one of its chip.
            let colors = Grouping.distinctColors(spaces.names)
            let tint = colors.indices.contains(workspace) ? RGB(hex: colors[workspace]) : nil
            item.trailing = badge(place, tint ?? theme.accent, dimmed: false)
        }
        return item
    }

    // MARK: Jira and Confluence search

    /// The search and text asked last (`j checkout`), so the same text is asked once.
    private var remoteQuery = ""
    /// What each search asked found, in the order of the searches.
    private var remoteRows: [[PaletteItem]] = []
    private var remoteEmpty = 0
    private var cancelRemote: (() -> Void)?
    private var remoteCancellable: OpaquePointer?
    /// For the search in Jira, Confluence and MirACLe and gJ only: no cookie jar and no cache of its own; redirects
    /// are refused per request, so the cookies never travel to another address than the one asked.
    private lazy var soup: OpaquePointer = O(soup_session_new())!

    /// Asks Jira's issue picker, Confluence's search or MirACLe (its tickets and its pages) for what
    /// followed the prefix once the typing pauses. Text without a prefix is never sent anywhere: a
    /// tab search can be for something private. The request carries the cookies Lean's own store
    /// has for that address and goes there only; without a sign-in there nothing is asked.
    /// `searches` share one prefix.
    private func searchRemote(_ searches: [RemoteSearch], typed: String) {
        guard let first = searches.first else { return }
        let query = first.query(in: typed) ?? ""
        let asked = first.prefix + query
        guard asked != remoteQuery else { return }
        remoteQuery = asked
        remoteRows = []
        remoteEmpty = 0
        cancelRemote?()
        if let c = remoteCancellable { g_cancellable_cancel(P(c)); g_object_unref(raw(c)); remoteCancellable = nil }
        guard !query.isEmpty else { return }
        let asks = searches.compactMap { s in s.request(for: query).map { (search: s, ask: $0) } }
        guard !asks.isEmpty else { return }
        remoteRows = asks.map { _ in [] }
        cancelRemote = after(0.3) { [weak self] in
            guard let self, self.palette.isOpen, self.remoteQuery == asked else { return }
            let cancellable = O(g_cancellable_new())!
            self.remoteCancellable = cancellable
            for (i, one) in asks.enumerated() {
                self.cookieHeader(for: one.ask.url.absoluteString, cancellable: cancellable) { [weak self] header in
                    guard let self, let header, self.palette.isOpen, self.remoteQuery == asked else { return }
                    self.askRemote(one.search, at: i, ask: one.ask, cookie: header, query: query, asked: asked, cancellable: cancellable)
                }
            }
        }
    }

    /// The Cookie header Lean's own store has for `url`, as a browser would send it there; nil
    /// when it has none.
    private func cookieHeader(for url: String, cancellable: OpaquePointer?, _ done: @escaping (String?) -> Void) {
        let cookies = webkit_network_session_get_cookie_manager(P(session))
        let (gotCookies, data) = asyncCallback { _, res in
            let list = webkit_cookie_manager_get_cookies_finish(cookies, res, nil)
            var slist: UnsafeMutablePointer<GSList>?
            var node = list
            while let n = node { slist = g_slist_append(slist, n.pointee.data); node = n.pointee.next }
            let header = slist == nil ? nil : takeString(soup_cookies_to_cookie_header(slist))
            g_slist_free(slist)
            g_list_free_full(list) { soup_cookie_free(OpaquePointer($0)) }
            done(header?.isEmpty == false ? header : nil)
        }
        webkit_cookie_manager_get_cookies(cookies, url, P(cancellable), gotCookies, data)
    }

    /// Asks `url` for JSON with `cookie`; with `post`, sends that JSON to it. Redirects are
    /// refused, so the cookies never travel to another address; `done` gets the HTTP status and
    /// the body.
    private func getRemote(_ url: String, cookie: String, post: Data? = nil, cancellable: OpaquePointer?,
                           _ done: @escaping (Int, Data) -> Void) {
        guard let message = soup_message_new(post == nil ? "GET" : "POST", url) else { done(0, Data()); return }
        soup_message_set_flags(message, SOUP_MESSAGE_NO_REDIRECT)
        let headers = soup_message_get_request_headers(message)
        soup_message_headers_append(headers, "Cookie", cookie)
        soup_message_headers_append(headers, "Accept", "application/json")
        if let post {
            soup_message_headers_append(headers, "X-Atlassian-Token", "no-check")
            let bytes = post.withUnsafeBytes { g_bytes_new($0.baseAddress, gsize($0.count)) }
            soup_message_set_request_body_from_bytes(message, "application/json", bytes)
            g_bytes_unref(bytes)
        }
        let (finished, data) = asyncCallback { obj, res in
            let bytes = soup_session_send_and_read_finish(P(obj), res, nil)
            let status = Int(soup_message_get_status(message).rawValue)
            g_object_unref(raw(O(message)))
            var body = Data()
            if let bytes {
                var size = 0
                if let p = g_bytes_get_data(bytes, &size) { body = Data(bytes: p, count: size) }
                g_bytes_unref(bytes)
            }
            done(status, body)
        }
        soup_session_send_and_read_async(P(soup), message, G_PRIORITY_DEFAULT, P(cancellable), finished, data)
    }

    private func askRemote(_ search: RemoteSearch, at index: Int, ask: RemoteSearch.Request, cookie: String, query: String, asked: String,
                           cancellable: OpaquePointer) {
        getRemote(ask.url.absoluteString, cookie: cookie, post: ask.body, cancellable: cancellable) { [weak self] status, body in
            guard let self, self.palette.isOpen, self.remoteQuery == asked else { return }
            // A JQL Jira refuses, such as a name it knows no one by, is said in the status line.
            if status == 400, let problem = RemoteSearch.problem(in: body) { self.flash(search.name + ": " + problem); return }
            if let problem = search.signIn(status: status) { self.flash(problem); return }
            guard status == 200, let found = search.hits(in: body, of: ask), self.remoteRows.indices.contains(index) else { return }
            // What is open as a tab is in the list already.
            let open = Set(self.tabs.map { self.pageKey($0.url) ?? $0.url })
            self.remoteRows[index] = found.filter { hit in
                !open.contains(self.pageKey(hit.address) ?? hit.address)
            }.prefix(12).map { hit in
                PaletteItem(title: search.sign + " " + hit.title, detail: search.name + " · " + hit.address) { [weak self] in
                    self?.openTyped(hit.address, newTab: true)
                }
            }
            self.palette.reload()
            // Said in the status line, so an empty list is not taken for a search that did not run.
            if found.isEmpty { self.remoteEmpty += 1 }
            if self.remoteEmpty == self.remoteRows.count { self.flash(search.nothing + query) }
        }
    }

    /// gJ: asks Jira and MirACLe for the status of every issue that is open as a tab, in all
    /// workspaces and suspended tabs included, without loading a page. Only the issue keys are
    /// sent, each to its own host, with the cookies of Lean's own store, as the search does.
    private func refreshJira() {
        if config.jiraHost.isEmpty, config.miracleHost.isEmpty { flash("Issue status: set jiraHost or miracleHost first"); return }
        var byPage: [String: [Tab]] = [:]
        for t in allTabs { if let k = IssueStatus.page(t.url, config: config) { byPage[k, default: []].append(t) } }
        guard !byPage.isEmpty else { flash("Issue status: no issue is open as a tab"); return }
        let total = byPage.count
        flash("Issue status: asking for \(total) issues…")
        // The requests to one host all go below the same path, so one lookup of its cookies serves them.
        let hosts = Dictionary(grouping: IssueStatus.asks(for: Array(byPage.keys), config: config)) { $0.url.host ?? "" }
        var left = hosts.values.reduce(0) { $0 + $1.count }, updated = 0, signedIn = false
        for asks in hosts.values {
            cookieHeader(for: asks[0].url.absoluteString, cancellable: nil) { [weak self] header in
                guard let self else { return }
                let finish = { (count: Int) in
                    left -= count
                    guard left == 0 else { return }
                    guard signedIn else { self.flash("Issue status: not signed in to Jira or MirACLe in Lean"); return }
                    self.refresh()
                    self.saveSession()
                    let missed = total - updated
                    self.flash("Issue status: \(updated) of \(total) issues updated" + (missed > 0 ? "; \(missed) not answered (signed in? issue gone?)" : ""))
                }
                guard let header else { finish(asks.count); return }
                signedIn = true
                for ask in asks {
                    self.getRemote(ask.url.absoluteString, cookie: header, cancellable: nil) { [weak self] status, body in
                        guard let self else { return }
                        for (page, state) in status == 200 ? ask.read(body) : [:] {
                            guard let tabs = byPage[page] else { continue }
                            updated += 1
                            // A tab that went elsewhere meanwhile keeps what it has.
                            for t in tabs where IssueStatus.page(t.url, config: self.config) == page {
                                t.jiraKey = Grouping.issueKey(t.url, jiraHost: self.config.jiraHost, miracleHost: self.config.miracleHost)
                                t.jiraStatus = (state.name, Browser.jiraColor(state.category))
                            }
                        }
                        finish(1)
                    }
                }
            }
        }
    }

    private func commandPalette() {
        pickingDownloads = false
        palette.show(placeholder: ":", items: { [weak self] typed in
            guard let self else { return [] }
            let word = typed.split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
            let rest = typed.split(separator: " ", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
            var names = self.config.commands.keys.sorted()
            for a in Action.allCases where self.config.commands[a.rawValue] == nil && a != .command { names.append(a.rawValue) }
            let exact = names.filter { $0 == word }
            let matches = exact + names.filter { $0 != word && (word.isEmpty || $0.hasPrefix(word)) }
            return matches.map { name in
                PaletteItem(title: name, detail: self.config.commands[name] ?? "action") { [weak self] in
                    self?.runCommand(name, typed: rest.trimmingCharacters(in: .whitespaces))
                }
            }
        }, fallback: { [weak self] typed in
            let word = typed.split(separator: " ", maxSplits: 1).first.map(String.init) ?? typed
            let rest = typed.split(separator: " ", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
            self?.runCommand(word, typed: rest)
        })
    }

    private func runCommand(_ name: String, typed: String) {
        switch config.command(name, typed: typed) {
        case .run(let action, let argument): run(action, argument: argument)
        case .failed(let message): flash(message)
        }
    }

    // MARK: closed tabs

    /// Opens the closed tab at this place of the list again.
    private func restoreClosed(at i: Int) {
        guard i >= 0, i < closed.count else { return }
        let c = closed.remove(at: i)
        // A once-only site or a page that is open again by now: its tab is shown instead.
        if let has = singleTab(for: c.tab.url) { _ = showSingle(has); return }
        if config.noDuplicates, let key = pageKey(c.tab.url), let has = tabs.first(where: { pageKey($0.url) == key }) {
            closed.insert(c, at: i)
            _ = showDuplicate(has)
            return
        }
        let tab = newTab(url: c.tab.url, title: c.tab.title)
        tab.group = c.tab.group
        tab.kind = c.tab.kind
        restoreExtras(tab, c.tab)
        // Back and forward work again, if it was closed since the start.
        tab.history = c.history
        select(tab)
    }

    /// gx: the closed tabs, the one closed last on top. Return opens one again.
    private func closedPalette() {
        pickingDownloads = false
        let none = config.closedTabs == 0 ? "Closed tabs are not kept (Settings, Tabs)" : "No closed tabs"
        // Each row finds its tab by address and title when picked, as the list may have changed.
        let rows = closed.isEmpty ? [PaletteItem(title: none, detail: "", run: {})]
            : closed.reversed().map(\.tab).map { c in
            PaletteItem(title: c.title.isEmpty ? c.url : c.title, detail: c.url) { [weak self] in
                guard let self, let at = self.closed.lastIndex(where: { $0.tab.url == c.url && $0.tab.title == c.title }) else { return }
                self.restoreClosed(at: at)
            }
        }
        palette.show(placeholder: "Closed tabs, newest first   Return open again", items: { typed in
            let words = typed.lowercased().split(separator: " ").map(String.init)
            return rows.filter { r in words.allSatisfy { (r.title + " " + r.detail).lowercased().contains($0) } }
        }, fallback: nil)
    }

    // MARK: messages

    /// g<: the messages the status line showed, newest first, since each is gone after a few
    /// seconds. Return copies one.
    private func messagesPalette() {
        pickingDownloads = false
        let time = DateFormatter()
        time.dateFormat = "HH:mm:ss"
        let rows = messageLog.isEmpty ? [PaletteItem(title: "No messages yet", detail: "", run: {})]
            : messageLog.reversed().map { m in
            var item = PaletteItem(title: m.text, detail: time.string(from: m.at)) { [weak self] in self?.copy(m.text, flash: "copied message") }
            item.sign = ("●", theme.dim.hex)
            return item
        }
        palette.show(placeholder: "Messages of the status line   Return copy", items: { typed in
            let words = typed.lowercased().split(separator: " ").map(String.init)
            return rows.filter { r in words.allSatisfy { (r.title + " " + r.detail).lowercased().contains($0) } }
        }, fallback: nil)
    }

    // MARK: downloads

    private var downloadChoices: [DownloadEntry] = []
    private var pickingDownloads = false
    private enum DownloadUse { case open, reveal, source, copyPath }

    private static var downloadsDir: URL {
        if let d = g_get_user_special_dir(G_USER_DIRECTORY_DOWNLOAD) { return URL(fileURLWithPath: String(cString: d)) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
    }

    /// A download began: the tab it came from decides the folder, as on the Mac.
    private func downloadStarted(_ download: OpaquePointer?) {
        guard let download else { return }
        var target: URL?
        var group: String?
        var source = ""
        var failed = false
        onDestination(download) { [weak self] suggested in
            guard let self else { return false }
            // The tab is known by now; a download that has none is placed by its own address.
            let view = webkit_download_get_web_view(P(download)).map { OpaquePointer($0) }
            let tab = view.flatMap { v in self.allTabs.first { $0.view == v } }
            let address = webkit_download_get_request(P(download)).flatMap { webkit_uri_request_get_uri($0) }
                .map { String(cString: $0) } ?? ""
            let page = tab.map { $0.url }.flatMap { $0.isEmpty ? nil : $0 }
            source = page ?? address
            let name = tab?.group ?? self.group(ofURL: source)
            group = name == "Other" ? nil : name
            let base = Browser.downloadsDir
            let t = Downloads.target(in: Downloads.folder(base: base, group: group, config: self.config),
                                     suggested: suggested, fallback: base)
            target = t
            webkit_download_set_allow_overwrite(P(download), 0)
            webkit_download_set_destination(P(download), t.path)
            self.flash("downloading " + t.lastPathComponent)
            return true
        }
        on1(download, "failed") { [weak self] error in
            failed = true
            let text = error.map { String(cString: UnsafeMutablePointer<GError>(OpaquePointer($0)).pointee.message) } ?? ""
            self?.flash("download failed: " + text)
        }
        on(download, "finished") { [weak self] in
            guard let self, !failed, let t = target else { return }
            Downloads.record(DownloadEntry(path: t.path, source: source, group: group, date: Date()))
            self.flash("downloaded \(group.map { "\($0)/" } ?? "")\(t.lastPathComponent)   gf lists downloads")
        }
    }

    /// gf: past downloads, newest first. Return opens the file, Ctrl+Return shows it in the file
    /// manager, Shift+Return opens the page it came from, Alt+Return copies the path. After the
    /// newest download come the Downloads folder and each project's folder; Return opens one.
    private func downloadsPalette() {
        downloadChoices = Downloads.load()
        pickingDownloads = true
        let now = Date()
        // An empty list still opens, so gf visibly answers; its one line does nothing.
        var rows = downloadChoices.isEmpty ? [PaletteItem(title: "No downloads yet", detail: "gS saves what the tab shows", run: {})]
            : downloadChoices.enumerated().map { i, e in
            var item = PaletteItem(title: (e.path as NSString).lastPathComponent, detail: Downloads.detail(e, now: now),
                                   run: { [weak self] in self?.useDownload(e, .open) }, tag: i)
            // The colour of the project the download went to, as its group has in the sidebar.
            if let p = e.group.flatMap({ g in config.projects.first { $0.name == g } }) { item.sign = ("●", p.color) }
            return item
        }
        // Right after the newest download: Return still opens that one, the folder is one Ctrl+J
        // away, and the list's 40 lines never cut the folders off.
        let folders = Downloads.folders(base: Browser.downloadsDir, config: config).enumerated().map { k, f in
            var item = PaletteItem(title: "📁 " + (k == 0 ? "Downloads folder" : f.name + " folder"), detail: Downloads.shortPath(f.url)) { [weak self] in
                launchFile(f.url.path, folder: false, parent: self?.window)
            }
            if k > 0, let p = config.projects.first(where: { $0.name == f.name }) { item.sign = ("●", p.color) }
            return item
        }
        rows.insert(contentsOf: folders, at: min(1, rows.count))
        palette.show(placeholder: "Downloads   Return open  Ctrl+Return folder  Shift+Return page  Alt+Return copy path", items: { typed in
            let words = typed.lowercased().split(separator: " ").map(String.init)
            return rows.filter { r in words.allSatisfy { (r.title + " " + r.detail).lowercased().contains($0) } }
        }, fallback: nil)
    }

    /// gS: downloads what the tab shows (an image, a PDF, the page itself), with the tab's
    /// cookies, into the group folder and the gf list like any other download.
    private func saveCurrent() {
        guard let tab = current, let v = tab.view, let u = webkit_web_view_get_uri(P(v)),
              let scheme = URLComponents(string: String(cString: u))?.scheme, ["http", "https", "file"].contains(scheme) else {
            flash("nothing to save")
            return
        }
        // The session keeps the running download; this reference is ours to drop.
        if let d = webkit_web_view_download_uri(P(v), u) { g_object_unref(raw(O(d))) }
    }

    private func useDownload(_ e: DownloadEntry, _ use: DownloadUse) {
        let exists = FileManager.default.fileExists(atPath: e.path)
        switch use {
        case .open:
            if exists { launchFile(e.path, folder: false, parent: window) } else { flash("file is gone: " + e.path) }
        case .reveal:
            launchFile(exists ? e.path : (e.path as NSString).deletingLastPathComponent, folder: exists, parent: window)
        case .source:
            if e.source.isEmpty { flash("page unknown") } else { select(newTab(url: e.source)) }
        case .copyPath:
            gdk_clipboard_set_text(gtk_widget_get_clipboard(P(window)), e.path)
            flash("copied " + e.path)
        }
    }

    // MARK: find

    var findOpen: Bool { findEntry != nil && gtk_widget_get_visible(P(findEntry)) != 0 }

    private func startFind() {
        gtk_widget_set_visible(P(findEntry), 1)
        gtk_widget_grab_focus(P(findEntry))
    }

    /// Searches for the text in the find field; `next` nil starts over.
    private func find(next: Bool?) {
        guard let v = current?.view, let fc = webkit_web_view_get_find_controller(P(v)) else { return }
        let text = String(cString: gtk_editable_get_text(findEntry))
        switch next {
        case nil:
            if text.isEmpty { webkit_find_controller_search_finish(fc); return }
            let options = WEBKIT_FIND_OPTIONS_CASE_INSENSITIVE.rawValue | WEBKIT_FIND_OPTIONS_WRAP_AROUND.rawValue
            webkit_find_controller_search(fc, text, options, guint(Int32.max))
        case true?: webkit_find_controller_search_next(fc)
        case false?: webkit_find_controller_search_previous(fc)
        }
    }

    /// Return keeps the matches for n and N; Esc clears them.
    func endFind(keep: Bool) {
        gtk_widget_set_visible(P(findEntry), 0)
        if !keep, let v = current?.view, let fc = webkit_web_view_get_find_controller(P(v)) {
            webkit_find_controller_search_finish(fc)
        }
        focusPage()
    }

    // MARK: clipboard

    private func readClipboard(_ done: @escaping (String?) -> Void) { clipboardText(window, done) }

    // MARK: session

    private func restoreSession() {
        guard let data = try? Data(contentsOf: Browser.sessionFile),
              let s = try? JSONDecoder().decode(Session.self, from: data) else { return }
        collapsed = Set(s.collapsed ?? [])
        movedGroups = s.groupOrder ?? []
        closed = (s.closed ?? []).map { ($0, nil) }
        func tab(_ st: SessionTab) -> Tab {
            let t = Tab(url: st.url, title: st.title)
            t.group = st.group
            t.kind = st.kind
            restoreExtras(t, st)
            return t
        }
        tabs = s.tabs.map(tab)
        guard !tabs.isEmpty else { return }
        spaces = WorkspaceList(session: s, tab: tab)
        updateStrip()
        if let layout = s.layout, restoreLayout(layout) { return }
        select(tabs[max(0, min(s.current, tabs.count - 1))])
    }

    func present() { gtk_window_present(P(window)) }

    /// :defaultbrowser: asks xdg-settings to give web links to Lean's launcher entry (the one
    /// `linux/build.sh install` and the Arch package install). Runs off the main loop, since
    /// xdg-settings can take a moment; links then reach the running Lean as `lean <url>`.
    private func makeDefaultBrowser() {
        let desktop = "dev.leanbrowser.Lean.desktop"
        flash("making Lean the default browser…")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            p.arguments = ["xdg-settings", "set", "default-web-browser", desktop]
            let errors = Pipe()
            p.standardError = errors
            p.standardOutput = FileHandle.nullDevice
            var result: String
            do {
                try p.run()
                let said = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                p.waitUntilExit()
                if p.terminationStatus == 0 {
                    result = "Lean is the default browser now"
                } else if p.terminationStatus == 127 {
                    result = "default browser: xdg-settings is missing (package xdg-utils)"
                } else {
                    result = "default browser not set" + (said.isEmpty ? " (is \(desktop) installed? linux/build.sh install)" : ": " + said)
                }
            } catch {
                result = "default browser not set: " + error.localizedDescription
            }
            _ = after(0) { self?.flash(result) }
        }
    }

    /// An address from another program (`lean <url>`, a link with Lean as the default browser):
    /// a new tab in the group its address belongs to, or the tab that has it already.
    func openExternal(_ uri: String) {
        guard let scheme = URLComponents(string: uri)?.scheme?.lowercased(), ["http", "https", "file"].contains(scheme) else {
            flash("not opened: " + uri)
            return
        }
        // Started for this address: it takes the place of the empty start tab.
        if tabs.count == 1, let only = tabs.first, only === current, only.url == config.homepage {
            navigate(only, to: uri)
            return
        }
        select(newTab(url: uri))
    }

    /// What a saved tab brings besides its address: the Jira status and where its video was.
    private func restoreExtras(_ tab: Tab, _ saved: SessionTab) {
        if let name = saved.jiraStatus, let color = saved.jiraColor { tab.jiraStatus = (name, color) }
        tab.unseen = saved.unseen ?? false
        if let u = saved.mediaURL, let t = saved.mediaTime, let d = saved.mediaDuration { tab.mediaPosition = (u, t, d) }
    }

    private func sessionTab(_ t: Tab) -> SessionTab {
        SessionTab(url: t.url, title: t.title, jiraStatus: t.jiraStatus?.name, jiraColor: t.jiraStatus?.color, group: t.group, kind: t.kind,
                   unseen: t.unseen ? true : nil, mediaURL: t.mediaPosition?.url, mediaTime: t.mediaPosition?.time, mediaDuration: t.mediaPosition?.duration)
    }

    /// Saves the tabs and the notepad's text.
    func saveSession() {
        note.flush()
        let saved = { (t: Tab) in self.sessionTab(t) }
        var s = Session(tabs: tabs.map(saved),
                        current: tabs.firstIndex { $0 === current } ?? 0,
                        collapsed: collapsed.sorted(), closed: closed.map(\.tab), layout: savedLayout())
        spaces.save(into: &s, tab: saved)
        s.groupOrder = movedGroups.isEmpty ? nil : movedGroups
        do {
            try FileManager.default.createDirectory(at: Config.dir, withIntermediateDirectories: true)
            try JSONEncoder().encode(s).write(to: Browser.sessionFile, options: .atomic)
            // Tab addresses and titles are nobody else's business.
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Browser.sessionFile.path)
        } catch {
            FileHandle.standardError.write(Data("Lean: could not save session: \(error.localizedDescription)\n".utf8))
        }
    }
}
