import CGtk
import Foundation

/// One tab. `view` is nil while the tab is suspended (or was restored and not shown yet).
final class Tab {
    var url: String
    var title: String
    /// Group the tab was moved into, if not the one its address belongs to.
    var group: String?
    var view: Widget?
    /// When the tab was last on screen; the oldest live tabs are suspended first.
    var shown = Date.distantPast
    var loading = false
    /// The page's process does not answer; gX restarts it.
    var unresponsive = false

    init(url: String, title: String) {
        self.url = url
        self.title = title
    }
}

/// The Linux window: sidebar, page stack, status line, palette. Behaviour follows the macOS
/// Browser.swift; what both share (config, keys, scripts, session format) is in Sources/Core.
final class Browser {
    private let app: OpaquePointer
    private var window: Widget!
    private var config = Config.defaults()
    private var tabs: [Tab] = []
    private var current: Tab?
    /// The tab that was current before this one, for `^`.
    private weak var lastTab: Tab?
    private let marks = Marks()
    /// The count of the key being run (`5j`, `2H`), for actions that take it into one call.
    private var times = 1
    private var closed: [SessionTab] = []
    private var collapsed: Set<String> = []
    private var mode: Mode = .normal
    private var insertForced = false
    private lazy var keys = KeyMapper { seconds, fire in after(seconds, fire) }

    private let ucm: OpaquePointer
    private let session: OpaquePointer
    private var sidebar: Widget!
    private var sidebarScroll: Widget!
    private var stack: Widget!
    private var status: Widget!
    private var findEntry: Widget!
    private let palette = Palette()
    /// The notepad at the right edge; hidden until gn.
    private let note = NotePanel()
    private lazy var settings = Settings(parent: { [weak self] in self?.window },
                                         onChange: { [weak self] in self?.loadConfig() })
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
    private weak var draggedTab: Tab?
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

    private static let sessionFile = Config.dir.appendingPathComponent("session.json")

    init(app: OpaquePointer) {
        self.app = app
        ucm = O(webkit_user_content_manager_new())!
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
        let w = O(gtk_application_window_new(P(app)))!
        window = w
        gtk_window_set_title(P(w), "Lean")
        gtk_window_set_default_size(P(w), 1280, 800)
        gtk_style_context_add_provider_for_display(gdk_display_get_default(), OpaquePointer(css),
                                                   guint(GTK_STYLE_PROVIDER_PRIORITY_APPLICATION))
        gtk_style_context_add_provider_for_display(gdk_display_get_default(), OpaquePointer(accentCss),
                                                   guint(GTK_STYLE_PROVIDER_PRIORITY_APPLICATION) + 1)

        // Lean's scripts run in their own world; the page cannot see them or the message channel.
        _ = webkit_user_content_manager_register_script_message_handler(P(ucm), "lean", leanWorld)
        on1(ucm, "script-message-received::lean") { [weak self] value in self?.message(OpaquePointer(value)) }
        adBlock.register(ucm)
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

        stack = O(gtk_stack_new())!
        gtk_widget_add_css_class(P(stack), "page")
        gtk_widget_set_hexpand(P(stack), 1)
        gtk_widget_set_vexpand(P(stack), 1)
        // A thin bar over the top of the page shows the load progress, as on the Mac.
        progress = O(gtk_progress_bar_new())!
        gtk_widget_add_css_class(P(progress), "load")
        gtk_widget_set_valign(P(progress), GTK_ALIGN_START)
        gtk_widget_set_can_target(P(progress), 0)
        gtk_widget_set_visible(P(progress), 0)
        let pageOverlay = gtk_overlay_new()
        gtk_widget_set_hexpand(pageOverlay, 1)
        gtk_overlay_set_child(OpaquePointer(pageOverlay), P(stack))
        gtk_overlay_add_overlay(OpaquePointer(pageOverlay), P(progress))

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
        gtk_paned_set_start_child(P(paned), P(sidebarScroll))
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
        onBool(w, "close-request") { [weak self] in self?.saveSession(); return false }

        loadConfig()
        restoreSession()
        if tabs.isEmpty { select(newTab(url: config.homepage)) }
        gtk_window_present(P(w))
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

    // MARK: config and theme

    /// (Re)installs the injected scripts; the YouTube one depends on the config.
    private func installScripts() {
        webkit_user_content_manager_remove_all_scripts(P(ucm))
        var scripts = [(Scripts.focus, WEBKIT_USER_CONTENT_INJECT_ALL_FRAMES), (Scripts.page, WEBKIT_USER_CONTENT_INJECT_TOP_FRAME)]
        if config.skipsYouTubeAds { scripts.append((Scripts.youtube, WEBKIT_USER_CONTENT_INJECT_ALL_FRAMES)) }
        for (source, frames) in scripts {
            let script = webkit_user_script_new_for_world(source, frames, WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_START,
                                                          leanWorld, nil, nil)
            webkit_user_content_manager_add_script(P(ucm), script)
            webkit_user_script_unref(script)
        }
    }

    private func loadConfig() {
        let (c, error) = Config.load()
        config = c
        installScripts()
        adBlock.apply(enabled: c.adblock, allow: c.adblockAllow)
        let (colors, themeError) = ThemeFile.load(c.theme, systemIsDark: Browser.systemIsDark)
        theme = colors
        let bad = keys.setBindings(c.keys)
        places = [:]
        gtk_paned_set_position(P(paned), Int32(max(120, c.sidebarWidth)))
        gtk_widget_set_size_request(P(note.root), Int32(max(200, c.noteWidth)), -1)
        note.file.path = c.noteFile
        applyTheme()
        for t in tabs { if let v = t.view { webkit_web_view_set_zoom_level(P(v), c.pageZoom) } }
        refresh()
        scheduleIdle()
        if let error { flash(error) } else if let themeError { flash(themeError) } else if !bad.isEmpty { flash("unknown actions in keys: " + bad.joined(separator: ", ")) }
    }

    private var theme = ThemeColors.fallback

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
        .status { background: \(chrome(t.background.blend(t.sidebar, 0.6))); color: \(t.dim.hex); padding: 3px 0;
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
        settings.accent = t.accent.hex
        note.theme = t
        if note.isVisible { note.updateLabel() }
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
        guard gtk_widget_get_visible(P(sidebarScroll)) != 0 else { return }
        let width = Int(gtk_paned_get_position(P(paned)))
        guard width >= 120, width != config.sidebarWidth else { return }
        config.sidebarWidth = width
        cancelWidthSave?()
        cancelWidthSave = after(0.6) { Config.set("sidebarWidth", width) }
    }

    // MARK: tabs

    @discardableResult
    private func newTab(url: String, title: String? = nil) -> Tab {
        let tab = Tab(url: url, title: title ?? url)
        if let cur = current, let i = tabs.firstIndex(where: { $0 === cur }) {
            tabs.insert(tab, at: i + 1)
        } else {
            tabs.append(tab)
        }
        refresh()
        return tab
    }

    private func select(_ tab: Tab) {
        if current !== tab { lastTab = current }
        current = tab
        tab.shown = Date()
        let view = liveView(tab)
        gtk_stack_set_visible_child(P(stack), P(view))
        suspendOld()
        updateAccent()
        updateProgress()
        if mode != .normal { setMode(.normal) }
        refresh()
        focusPage()
    }

    /// The tab's web view, made on first use.
    private func liveView(_ tab: Tab) -> Widget {
        if let v = tab.view { return v }
        let v = O(lean_web_view_new(P(ucm), P(session)))!
        tab.view = v
        let settings = webkit_web_view_get_settings(P(v))
        webkit_settings_set_enable_developer_extras(settings, 1)
        webkit_settings_set_javascript_can_open_windows_automatically(settings, 0)
        webkit_web_view_set_zoom_level(P(v), config.pageZoom)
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
            tab.url = String(cString: u)
            if tab === self.current { self.updateStatus() }
        }
        on1(v, "notify::is-loading") { [weak self, weak tab] _ in
            guard let self, let tab, let view = tab.view else { return }
            tab.loading = webkit_web_view_is_loading(P(view)) != 0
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
            if tab.unresponsive, tab === self.current { self.flash("page not responding: gX restarts it") }
        }
        // Pages open tabs only after a click; Ctrl+click and middle click open a new tab.
        onCreate(v) { [weak self] action in
            guard let self, let action, webkit_navigation_action_is_user_gesture(P(action)) != 0,
                  let request = webkit_navigation_action_get_request(P(action)),
                  let uri = webkit_uri_request_get_uri(request) else { return nil }
            self.newTab(url: String(cString: uri))
            return nil
        }
        onPolicy(v) { [weak self] decision, type in
            // What the engine cannot show is downloaded, as on the Mac.
            if type == WEBKIT_POLICY_DECISION_TYPE_RESPONSE.rawValue {
                guard webkit_response_policy_decision_is_mime_type_supported(P(decision)) == 0 else { return false }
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
            self.newTab(url: String(cString: uri))
            return true
        }
        gtk_stack_add_child(P(stack), P(v))
        webkit_web_view_load_uri(P(v), tab.url)
        return v
    }

    /// Keeps at most `liveTabs` web views; the ones not seen longest go first. The tab on screen stays.
    private func suspendOld() {
        // The sites in `keepAlive` are not counted and not suspended.
        let live = tabs.filter { $0.view != nil && !config.keepsAlive($0.url) }
        guard live.count > max(1, config.liveTabs) else { return }
        for tab in live.sorted(by: { $0.shown < $1.shown }).prefix(live.count - max(1, config.liveTabs)) where tab !== current {
            suspend(tab)
        }
    }

    private func suspend(_ tab: Tab) {
        guard let v = tab.view else { return }
        tab.view = nil
        tab.loading = false
        tab.unresponsive = false
        gtk_stack_remove(P(stack), P(v))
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
        for t in tabs where t !== current && t.view != nil && !t.loading && t.shown < limit && !config.keepsAlive(t.url) {
            suspend(t)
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
        guard let i = tabs.firstIndex(where: { $0 === tab }) else { return }
        closed.append(SessionTab(url: tab.url, title: tab.title, jiraStatus: nil, jiraColor: nil, group: tab.group))
        if closed.count > 30 { closed.removeFirst() }
        let order = visibleOrder()
        let pos = order.firstIndex { $0 === tab } ?? 0
        suspend(tab)
        tabs.remove(at: i)
        if tab === current {
            current = nil
            let rest = order.filter { $0 !== tab }
            if rest.isEmpty {
                select(newTab(url: config.homepage))
            } else {
                select(rest[min(pos, rest.count - 1)])
            }
        } else {
            refresh()
        }
        saveSession()
    }

    // MARK: sidebar

    /// Group of a tab: where it was moved, else the first project with a matching rule, else "Other".
    private func group(of tab: Tab) -> String {
        tab.group ?? group(ofURL: tab.url)
    }

    /// Where an address belongs: its group, the label of its rule, and its kind for `clusterTabs`.
    private struct Place {
        var group: String
        var label: String?
        var kind: String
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
        let key = Grouping.issueKey(url, jiraHost: config.jiraHost)
        if config.groupIssuesByProject, let key, let dash = key.lastIndex(of: "-") {
            let name = String(key[..<dash])
            group = config.projects.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.name ?? name
        }
        let p = Place(group: group, label: label, kind: key != nil ? "jira" : (label ?? URLComponents(string: url)?.host ?? ""))
        if places.count > 2000 { places.removeAll() }
        places[url] = p
        return p
    }

    private func group(ofURL url: String) -> String { place(url).group }

    private func label(of tab: Tab) -> String {
        if let l = place(tab.url).label { return l + "  " + tab.title }
        return tab.title.isEmpty ? tab.url : tab.title
    }

    /// A project's colour; a group no project names (one made from a Jira key) gets one by its name.
    private func color(ofGroup g: String) -> String {
        config.projects.first { $0.name == g }?.color ?? (g == "Other" ? theme.dim.hex : Grouping.autoColor(g))
    }

    /// The tabs of a group as the sidebar lists them: with `clusterTabs`, one kind together.
    private func members(_ g: String) -> [Tab] {
        let list = tabs.filter { group(of: $0) == g }
        return config.clusterTabs ? Grouping.clustered(list) { place($0.url).kind } : list
    }

    private func toggleGroup(_ g: String) {
        if collapsed.remove(g) == nil { collapsed.insert(g) }
        refresh()
        focusPage()
    }

    /// A dragged tab was dropped at height `y` of the sidebar. Dropped into another group it stays
    /// there whatever its address; dropped back into its own group it follows the address again.
    private func dropped(at y: Double) -> Bool {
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

    /// Group names in sidebar order: projects as in the config, then "Other", then the rest.
    private func groupOrder() -> [String] {
        var names = config.projects.map(\.name)
        for t in tabs { let g = group(of: t); if !names.contains(g) { names.append(g) } }
        if let i = names.firstIndex(of: "Other") { names.remove(at: i); names.append("Other") }
        return names.filter { g in tabs.contains { group(of: $0) == g } }
    }

    /// Tabs in the order the sidebar shows them; next and previous tab follow it.
    private func visibleOrder() -> [Tab] {
        groupOrder().flatMap { members($0) }
    }

    private func refresh() {
        guard sidebar != nil else { return }
        refreshing = true
        gtk_list_box_remove_all(P(sidebar))
        rowTabs = []
        rowGroups = []
        var selected: Int?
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
            rowTabs.append(nil)
            rowGroups.append(g)
            if folded { continue }
            for t in members {
                // As on the Mac: a filled dot for a live tab, a ring for a suspended one, in the group's colour.
                let live = t.view != nil
                let dot = live ? color : (RGB(hex: color).map { $0.blend(theme.sidebar, 0.35).hex } ?? color)
                let ink = live ? theme.foreground.hex : theme.dim.hex
                let l = gtk_label_new(nil)
                // ↻ while it loads, ✕ when its process does not answer.
                let sign = t.unresponsive ? "✕" : t.loading ? "↻" : live ? "●" : "○"
                gtk_label_set_markup(OpaquePointer(l), "<span foreground=\"\(dot)\" size=\"80%\">\(sign)</span>  "
                                     + "<span foreground=\"\(ink)\">\(escape(label(of: t)))</span>")
                gtk_label_set_xalign(OpaquePointer(l), 0)
                gtk_label_set_ellipsize(OpaquePointer(l), PANGO_ELLIPSIZE_END)
                gtk_widget_set_tooltip_text(l, t.url)
                let source = gtk_drag_source_new()
                gtk_drag_source_set_actions(source, GDK_ACTION_MOVE)
                gtk_drag_source_set_content(source, dragContent)
                on1(O(source), "drag-begin") { [weak self, weak t] _ in self?.draggedTab = t }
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
    }

    // MARK: status line

    private func setMode(_ m: Mode) {
        if mode == m { return }
        mode = m
        keys.reset()
        updateStatus()
    }

    private func updateStatus() {
        guard status != nil else { return }
        let fill = mode == .normal ? theme.insert : mode == .insert ? theme.accent : theme.hint
        // While the notepad has the keys it shows its own mode above its text; a second mode
        // block down here would only disagree with it.
        var text = note.mode != nil ? " " : " <span background=\"\(fill.hex)\" foreground=\"\(theme.background.hex)\"><b> \(mode.rawValue) </b></span>   "
        let live = tabs.filter { $0.view != nil }.count
        if current?.loading ?? false { text += "loading   " }
        text += "\(tabs.count) \(tabs.count == 1 ? "tab" : "tabs"), \(live) live   "
        if let f = flashText {
            text += "<span foreground=\"\(theme.foreground.hex)\">\(escape(f))</span>"
        } else if let c = current {
            text += escape(c.url)
        }
        if !keys.pending.isEmpty { text += "   <span foreground=\"\(theme.hint.hex)\">\(escape(keys.pending))</span>" }
        gtk_label_set_markup(OpaquePointer(status), text)
        if let c = current { gtk_window_set_title(P(window), (c.title.isEmpty ? c.url : c.title) + " · " + leanVersion) }
    }

    /// A short message in the status line.
    private func flash(_ s: String) {
        flashText = s
        cancelFlash?()
        cancelFlash = after(3) { [weak self] in self?.flashText = nil; self?.updateStatus() }
        updateStatus()
    }

    // MARK: keys

    private func focusPage() {
        if let v = current?.view { gtk_widget_grab_focus(P(v)) }
        if note.isVisible { note.updateLabel() }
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

    /// Messages from the page scripts; only the focus report so far.
    private func message(_ value: OpaquePointer?) {
        guard jsProperty(value, "type").string == "focus", case .bool(let editable) = jsProperty(value, "editable"),
              mode != .hint, mode != .visual, !insertForced, !palette.isOpen, !findOpen else { return }
        setMode(editable ? .insert : .normal)
    }

    private func handleKey(_ keyval: UInt32, _ state: UInt32) -> Bool {
        let ctrl = state & GDK_CONTROL_MASK.rawValue != 0
        if palette.isOpen {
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
            if ctrl, let c = Unicode.Scalar(gdk_keyval_to_unicode(gdk_keyval_to_lower(keyval))) {
                if c == "j" || c == "n" { palette.moveSelection(1); return true }
                if c == "k" || c == "p" { palette.moveSelection(-1); return true }
            }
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
                js("window.__lean && window.__lean.blur()")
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
            switch keys.feed(key) {
            case .action(let a):
                runKey(a)
                updateStatus()  // clears the first key of a sequence from the status line
                return true
            case .wait: updateStatus(); return true
            case .none:
                // A key bound in `keys` wins over the fixed shortcut.
                if let shortcut { run(shortcut); return true }
                return false
            }
        }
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
        case (",", false): return .settings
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
        if result.hasPrefix("open:") { newTab(url: String(result.dropFirst(5))) }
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
        case .reload: if let view { webkit_web_view_reload(P(view)) }
        case .nextTab, .prevTab:
            let order = visibleOrder()
            guard let c = current, let i = order.firstIndex(where: { $0 === c }), order.count > 1 else { break }
            select(order[(i + (action == .nextTab ? 1 : order.count - 1)) % order.count])
        case .nextProject, .prevProject:
            let groups = groupOrder()
            guard let c = current, let i = groups.firstIndex(of: group(of: c)), groups.count > 1 else { break }
            let g = groups[(i + (action == .nextProject ? 1 : groups.count - 1)) % groups.count]
            if let t = tabs.first(where: { group(of: $0) == g }) { select(t) }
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
            guard let c = closed.popLast() else { flash("no closed tab"); break }
            let tab = newTab(url: c.url, title: c.title)
            tab.group = c.group
            select(tab)
        case .moveTabUp, .moveTabDown:
            guard let c = current else { break }
            // With its neighbour as the sidebar lists them.
            let list = members(group(of: c))
            guard let at = list.firstIndex(where: { $0 === c }) else { break }
            let other = at + (action == .moveTabUp ? -1 : 1)
            guard other >= 0, other < list.count, let a = tabs.firstIndex(where: { $0 === c }),
                  let b = tabs.firstIndex(where: { $0 === list[other] }) else { break }
            tabs.swapAt(a, b)
            refresh()
        case .open: openPalette(text: "", newTab: false, placeholder: "Open in this tab")
        case .openNewTab: openPalette(text: "", newTab: true, placeholder: "Open in new tab")
        case .blankTab: run(.openNewTab, argument: "about:blank")
        case .editUrl: openPalette(text: current?.url ?? "", newTab: false, placeholder: "Edit URL")
        case .tabSearch: tabPalette()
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
                guard let self, let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
                self.run(action == .pasteOpen ? .open : .openNewTab, argument: text)
            }
        case .find: startFind()
        case .findNext: find(next: true)
        case .findPrev: find(next: false)
        case .reloadConfig:
            loadConfig()
            flash("config reloaded")
        case .toggleSidebar:
            gtk_widget_set_visible(P(sidebarScroll), gtk_widget_get_visible(P(sidebarScroll)) == 0 ? 1 : 0)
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
        case .restartTab:
            if let view { webkit_web_view_terminate_web_process(P(view)); webkit_web_view_reload(P(view)) }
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
        case .togglePaint, .extensionPopup, .passbolt,
             .splitRight, .splitDown, .paneLeft, .paneRight, .paneUp, .paneDown, .paneNext, .closePane,
             .closeOtherPanes, .kittens, .clearCache, .playPause, .goToPlaying, .jiraSearch, .closeDuplicates,
             .workspace, .nextWorkspace, .prevWorkspace, .renameWorkspace, .closeWorkspace, .moveToWorkspace:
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
        adBlock.apply(enabled: true, allow: list) { [weak self, weak tab] in
            if let v = tab?.view { webkit_web_view_reload(P(v)) }
            self?.flash(wasAllowed ? "Ads blocked on \(host)" : "Ads allowed on \(host); ga blocks them again")
        }
    }

    private func navigate(_ tab: Tab, to url: String) {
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

    private func tabPalette() {
        pickingDownloads = false
        palette.show(placeholder: "Search tabs", items: { [weak self] typed in
            guard let self else { return [] }
            let q = typed.lowercased()
            return self.visibleOrder().filter {
                q.isEmpty || $0.title.lowercased().contains(q) || $0.url.lowercased().contains(q)
            }.map { tab in
                PaletteItem(title: self.label(of: tab), detail: self.group(of: tab)) { [weak self] in self?.select(tab) }
            }
        }, fallback: nil)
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
            let tab = view.flatMap { v in self.tabs.first { $0.view == v } }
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
    /// manager, Shift+Return opens the page it came from, Alt+Return copies the path.
    private func downloadsPalette() {
        downloadChoices = Downloads.load()
        pickingDownloads = true
        let now = Date()
        // An empty list still opens, so gf visibly answers; its one line does nothing.
        let rows = downloadChoices.isEmpty ? [PaletteItem(title: "No downloads yet", detail: "gS saves what the tab shows", run: {})]
            : downloadChoices.enumerated().map { i, e in
            PaletteItem(title: (e.path as NSString).lastPathComponent, detail: Downloads.detail(e, now: now),
                        run: { [weak self] in self?.useDownload(e, .open) }, tag: i)
        }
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

    private var findOpen: Bool { findEntry != nil && gtk_widget_get_visible(P(findEntry)) != 0 }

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
    private func endFind(keep: Bool) {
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
        closed = s.closed ?? []
        for st in s.tabs {
            let t = Tab(url: st.url, title: st.title)
            t.group = st.group
            tabs.append(t)
        }
        if !tabs.isEmpty { select(tabs[max(0, min(s.current, tabs.count - 1))]) }
    }

    func present() { gtk_window_present(P(window)) }

    /// Saves the tabs and the notepad's text.
    func saveSession() {
        note.flush()
        let s = Session(tabs: tabs.map { SessionTab(url: $0.url, title: $0.title, jiraStatus: nil, jiraColor: nil, group: $0.group) },
                        current: tabs.firstIndex { $0 === current } ?? 0,
                        collapsed: collapsed.sorted(), closed: closed, layout: nil)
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
