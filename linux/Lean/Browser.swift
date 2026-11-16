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
    private let css = gtk_css_provider_new()
    /// Tab of each sidebar row; nil for group headers.
    private var rowTabs: [Tab?] = []
    private var refreshing = false
    private var flashText: String?
    private var cancelFlash: (() -> Void)?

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

        // Lean's scripts run in their own world; the page cannot see them or the message channel.
        let focusScript = webkit_user_script_new_for_world(Scripts.focus, WEBKIT_USER_CONTENT_INJECT_ALL_FRAMES,
                                                           WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_START, leanWorld, nil, nil)
        let pageScript = webkit_user_script_new_for_world(Scripts.page, WEBKIT_USER_CONTENT_INJECT_TOP_FRAME,
                                                          WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_START, leanWorld, nil, nil)
        webkit_user_content_manager_add_script(P(ucm), focusScript)
        webkit_user_content_manager_add_script(P(ucm), pageScript)
        webkit_user_script_unref(focusScript)
        webkit_user_script_unref(pageScript)
        _ = webkit_user_content_manager_register_script_message_handler(P(ucm), "lean", leanWorld)
        on1(ucm, "script-message-received::lean") { [weak self] value in self?.message(OpaquePointer(value)) }
        on1(session, "download-started") { [weak self] download in self?.downloadStarted(OpaquePointer(download)) }

        sidebar = O(gtk_list_box_new())!
        gtk_widget_add_css_class(P(sidebar), "sidebar")
        gtk_list_box_set_selection_mode(P(sidebar), GTK_SELECTION_SINGLE)
        onRow(sidebar) { [weak self] row in
            guard let self, let row else { return }
            let i = Int(gtk_list_box_row_get_index(P(row)))
            if i < self.rowTabs.count, let tab = self.rowTabs[i] { self.select(tab) }
        }
        sidebarScroll = O(gtk_scrolled_window_new())!
        gtk_scrolled_window_set_child(P(sidebarScroll), P(sidebar))
        gtk_scrolled_window_set_policy(P(sidebarScroll), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC)
        gtk_widget_add_css_class(P(sidebarScroll), "sidebar")

        stack = O(gtk_stack_new())!
        gtk_widget_add_css_class(P(stack), "page")
        gtk_widget_set_hexpand(P(stack), 1)
        gtk_widget_set_vexpand(P(stack), 1)

        status = O(gtk_label_new(nil))!
        gtk_label_set_xalign(OpaquePointer(status), 0)
        gtk_label_set_ellipsize(OpaquePointer(status), PANGO_ELLIPSIZE_END)
        gtk_widget_add_css_class(P(status), "status")

        findEntry = O(gtk_search_entry_new())!
        gtk_widget_add_css_class(P(findEntry), "find")
        gtk_widget_set_visible(P(findEntry), 0)
        on(findEntry, "search-changed") { [weak self] in self?.find(next: nil) }
        on(findEntry, "activate") { [weak self] in self?.endFind(keep: true) }

        // As on the Mac: the sidebar runs the full height; find field and status line sit under the page.
        let pageRow = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)
        gtk_box_append(P(O(pageRow)), P(stack))
        gtk_box_append(P(O(pageRow)), P(note.root))
        note.keys.onLeave = { [weak self] close in self?.leaveNote(close: close) }
        note.onMode = { [weak self] in self?.updateStatus() }
        let pageColumn = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)
        gtk_widget_set_hexpand(pageColumn, 1)
        gtk_box_append(P(O(pageColumn)), pageRow)
        gtk_box_append(P(O(pageColumn)), P(findEntry))
        gtk_box_append(P(O(pageColumn)), P(status))
        let column = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)
        gtk_box_append(P(O(column)), P(sidebarScroll))
        gtk_box_append(P(O(column)), pageColumn)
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
        // After the window is up, as on the Mac. Linux has no menu bar and no key overview yet,
        // so new keys and commands are only named in the status line.
        _ = after(0.3) { [weak self] in
            guard let self else { return }
            let items = Novelty.items(keys: self.config.keys, commands: self.config.commands)
            if let line = Novelty.summary(Novelty.launch(items), items: items) { self.flash(line) }
        }
    }

    // MARK: config and theme

    private func loadConfig() {
        let (c, error) = Config.load()
        config = c
        let (colors, themeError) = ThemeFile.load(c.theme, systemIsDark: Browser.systemIsDark)
        theme = colors
        let bad = keys.setBindings(c.keys)
        gtk_widget_set_size_request(P(sidebarScroll), Int32(max(120, c.sidebarWidth)), -1)
        gtk_widget_set_size_request(P(note.root), Int32(max(200, c.noteWidth)), -1)
        note.file.path = c.noteFile
        applyTheme()
        for t in tabs { if let v = t.view { webkit_web_view_set_zoom_level(P(v), c.pageZoom) } }
        refresh()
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
        let style = """
        window, .page { background: \(t.background.hex); color: \(t.foreground.hex); }
        * { outline: none; -gtk-icon-shadow: none; }
        headerbar { background: \(t.sidebar.hex); color: \(t.dim.hex); min-height: 26px; padding: 0 6px;
                    border: none; box-shadow: none; }
        headerbar .title { font-size: \(size)px; font-weight: bold; }
        headerbar button { min-height: 16px; min-width: 16px; padding: 2px; color: \(t.dim.hex); background: none; }
        scrolledwindow.sidebar, list.sidebar { background: \(t.sidebar.hex); }
        list.sidebar { padding: 6px 0; \(font) font-size: \(size)px; }
        list.sidebar row { background: none; color: \(t.foreground.hex); padding: 3px 8px; margin: 0 6px;
                           border-radius: 5px; min-height: 0; }
        list.sidebar row:hover { background: \(t.sidebar.blend(t.selection, 0.5).hex); }
        list.sidebar row:selected { background: \(t.selection.hex); }
        list.sidebar row.group { padding: 10px 8px 3px 8px; font-size: \(max(9, size - 1.5))px; font-weight: bold; }
        list.sidebar row.group:hover { background: none; }
        scrollbar { background: none; border: none; }
        scrollbar slider { background: \(t.dim.hex); opacity: 0.5; min-width: 4px; min-height: 4px; border-radius: 2px; }
        .status { background: \(t.background.blend(t.sidebar, 0.6).hex); color: \(t.dim.hex); padding: 3px 0;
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
        palette.dim = t.dim.hex
        note.theme = t
        if note.isVisible { note.updateLabel() }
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
        current = tab
        tab.shown = Date()
        let view = liveView(tab)
        gtk_stack_set_visible_child(P(stack), P(view))
        suspendOld()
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
        let live = tabs.filter { $0.view != nil }
        guard live.count > max(1, config.liveTabs) else { return }
        for tab in live.sorted(by: { $0.shown < $1.shown }).prefix(live.count - max(1, config.liveTabs)) where tab !== current {
            suspend(tab)
        }
    }

    private func suspend(_ tab: Tab) {
        guard let v = tab.view else { return }
        tab.view = nil
        gtk_stack_remove(P(stack), P(v))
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

    private func group(ofURL url: String) -> String {
        for p in config.projects {
            for r in p.rules where !r.pattern.isEmpty && url.contains(r.pattern) { return p.name }
        }
        return "Other"
    }

    private func label(of tab: Tab) -> String {
        for p in config.projects {
            for r in p.rules where !r.pattern.isEmpty && tab.url.contains(r.pattern) {
                if let l = r.label, !l.isEmpty { return l + "  " + tab.title }
            }
        }
        return tab.title.isEmpty ? tab.url : tab.title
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
        groupOrder().flatMap { g in tabs.filter { group(of: $0) == g } }
    }

    private func refresh() {
        guard sidebar != nil else { return }
        refreshing = true
        gtk_list_box_remove_all(P(sidebar))
        rowTabs = []
        var selected: Int?
        for g in groupOrder() {
            let members = tabs.filter { group(of: $0) == g }
            let folded = collapsed.contains(g)
            let color = config.projects.first { $0.name == g }?.color ?? theme.dim.hex
            let header = gtk_label_new(nil)
            let name = escape((folded ? "▸ " : "▾ ") + g.uppercased() + (folded ? "  \(members.count)" : ""))
            gtk_label_set_markup(OpaquePointer(header), "<span foreground=\"\(color)\" letter_spacing=\"800\">\(name)</span>")
            gtk_label_set_xalign(OpaquePointer(header), 0)
            gtk_list_box_append(P(sidebar), header)
            let headerRow = gtk_list_box_get_row_at_index(P(sidebar), Int32(rowTabs.count))
            gtk_list_box_row_set_selectable(headerRow, 0)
            gtk_list_box_row_set_activatable(headerRow, 0)
            gtk_widget_add_css_class(P(O(headerRow)), "group")
            rowTabs.append(nil)
            if folded { continue }
            for t in members {
                // As on the Mac: a filled dot for a live tab, a ring for a suspended one, in the group's colour.
                let live = t.view != nil
                let dot = live ? color : (RGB(hex: color).map { $0.blend(theme.sidebar, 0.35).hex } ?? color)
                let ink = live ? theme.foreground.hex : theme.dim.hex
                let l = gtk_label_new(nil)
                gtk_label_set_markup(OpaquePointer(l), "<span foreground=\"\(dot)\" size=\"80%\">\(live ? "●" : "○")</span>  "
                                     + "<span foreground=\"\(ink)\">\(escape(label(of: t)))</span>")
                gtk_label_set_xalign(OpaquePointer(l), 0)
                gtk_label_set_ellipsize(OpaquePointer(l), PANGO_ELLIPSIZE_END)
                gtk_widget_set_tooltip_text(l, t.url)
                gtk_list_box_append(P(sidebar), l)
                if t === current { selected = rowTabs.count }
                rowTabs.append(t)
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
              mode != .hint, !insertForced, !palette.isOpen, !findOpen else { return }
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

        if key == "<C-Tab>" || key == "<C-S-Tab>" {
            keys.reset()
            guard case .action(let a) = keys.feed(key) else { return false }
            if mode == .hint { js("window.__lean && window.__lean.hintCancel()"); setMode(.normal) }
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
        case .normal:
            if key == "<Esc>" {
                keys.reset()
                return false
            }
            switch keys.feed(key) {
            case .action(let a):
                run(a)
                updateStatus()  // clears the first key of a sequence from the status line
                return true
            case .wait: updateStatus(); return true
            case .none: return false
            }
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
        setMode(.normal)
        js("window.__leanReport && window.__leanReport()")
    }

    private func scroll(_ kind: String) {
        js("window.__lean && window.__lean.scroll('\(kind)', \(config.scrollStep), \(config.smoothScroll))")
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
        case .back: if let view { webkit_web_view_go_back(P(view)) }
        case .forward: if let view { webkit_web_view_go_forward(P(view)) }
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
        case .closeTab: if let c = current { close(c) }
        case .restoreTab:
            guard let c = closed.popLast() else { flash("no closed tab"); break }
            let tab = newTab(url: c.url, title: c.title)
            tab.group = c.group
            select(tab)
        case .moveTabUp, .moveTabDown:
            guard let c = current else { break }
            let g = group(of: c)
            let members = tabs.indices.filter { group(of: tabs[$0]) == g }
            guard let at = members.firstIndex(where: { tabs[$0] === c }) else { break }
            let other = at + (action == .moveTabUp ? -1 : 1)
            guard other >= 0, other < members.count else { break }
            tabs.swapAt(members[at], members[other])
            refresh()
        case .open: openPalette(text: "", newTab: false, placeholder: "Open in this tab")
        case .openNewTab: openPalette(text: "", newTab: true, placeholder: "Open in new tab")
        case .editUrl: openPalette(text: current?.url ?? "", newTab: false, placeholder: "Edit URL")
        case .tabSearch: tabPalette()
        case .command: commandPalette()
        case .hints, .hintsNewTab:
            let chars = config.hintChars.filter { $0.isLetter || $0.isNumber }
            js("window.__lean ? window.__lean.hints('\(chars)', \(action == .hintsNewTab)) : 0") { [weak self] value in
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
            if let c = current { let g = group(of: c); if collapsed.remove(g) == nil { collapsed.insert(g) }; refresh() }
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
        case .settings, .showKeys, .togglePaint, .randomTheme, .extensionPopup, .passbolt,
             .splitRight, .splitDown, .paneLeft, .paneRight, .paneUp, .paneDown, .paneNext, .closePane,
             .closeOtherPanes, .kittens, .adblockSite:
            flash("\(action.rawValue) is not in the Linux version yet")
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
