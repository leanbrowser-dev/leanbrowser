import CGtk
import Foundation

/// Settings window (`g,` or Ctrl+,). As on the Mac, every control writes one key of config.json
/// and reloads the config, so changes apply at once and the file stays the single source of truth.
/// Esc and x close the window, like a tab. While a text field is being edited the field gets the
/// keys: x is typed, and the first Esc only ends the edit.
final class Settings {
    private let onChange: () -> Void
    private let parent: () -> Widget?
    /// Actions with a default key that is new (Novelty); their row carries a "NEW" mark.
    var newActions: Set<String> = []
    /// Colour of the "NEW" mark, set with the theme.
    var accent = "#7daea3"

    private var window: Widget?
    private var pages: Widget?
    private static let pageNames = ["General", "Tabs", "Style", "Keys", "Odd"]

    private var allThemes: [String] = []
    private var themes: [String] = []
    private var themeList: Widget?
    private var themeSource: Widget?
    private var themeLabel: Widget?
    private var swatches: [String: String] = [:]
    /// Set while the window itself moves a selection, so that is not taken for a choice.
    private var selecting = false

    private var keyList: Widget?
    private var keySearch: Widget?
    private var allKeyRows: [SettingsData.KeyRow] = []

    /// Search over all pages: settings that do not match are dimmed, the first page with a match is shown.
    private var settingSearch: Widget?
    private var searchHint: Widget?
    /// One setting each: its page, its text in lower case, and the widgets that show it.
    private var settingRows: [(page: Int, text: String, views: [Widget])] = []
    private var buildingPage = 0
    private var foundPages: [Int] = []
    /// Notes made by `note`; in a form they belong to the setting above them.
    private var notes: Set<OpaquePointer> = []

    /// The Mac's menu shortcuts, on Ctrl here; shown read-only at the end of the Keys page.
    private static let fixedKeys: [(String, String)] = [
        ("New tab", "Ctrl+T"), ("Edit URL", "Ctrl+L"), ("Search tabs", "Ctrl+K"),
        ("Reload", "Ctrl+R"), ("Find, next, previous", "Ctrl+F  Ctrl+G  Ctrl+Shift+G"),
        ("Show or hide sidebar", "Ctrl+Shift+S"), ("Settings", "Ctrl+,"),
        ("Developer tools, restart tab", "Ctrl+Shift+I  Ctrl+Shift+R"),
        ("Reopen closed tab", "Ctrl+Shift+T"), ("Look up in Passbolt", "Ctrl+Shift+P"),
        ("Split right, split down", "Ctrl+Shift+B  Ctrl+Shift+E"),
        ("Focus pane left, down, up, right", "Ctrl+Shift+H/J/K/L"),
        ("Close pane", "Ctrl+Shift+X"),
        ("Leave insert mode, close overlay", "Esc"),
        ("Repeat a key with a count", "5j  3J  2x  2H"),
        ("Marks: this page, any page, before the last jump", "ma 'a   mA 'A   ''"),
        ("Visual mode: extend the selection", "h l  w e b  j k  0 $  { }  gg G"),
        ("Visual mode: swap ends, copy, leave", "o  y  Esc"),
        ("Palette: move, pick", "Ctrl+J/K  Ctrl+N/P  arrows  Enter"),
        ("Find field: keep match, close", "Enter  Esc"), ("Open link in new tab", "Ctrl+click  middle click")
    ]

    init(parent: @escaping () -> Widget?, onChange: @escaping () -> Void) {
        self.parent = parent
        self.onChange = onChange
    }

    /// Opens the window; `page` names the tab to show ("Keys"), nil leaves the first one.
    func show(page: String? = nil) {
        if window == nil { build() }
        if let page, let i = Settings.pageNames.firstIndex(of: page) { gtk_notebook_set_current_page(P(pages), Int32(i)) }
        gtk_window_present(P(window))
        // No field has the cursor at first, so x and Esc close the window instead of being typed.
        gtk_window_set_focus(P(window), nil)
    }

    private var systemIsDark: Bool { Browser.systemIsDark }

    // MARK: writing

    private func set(_ key: String, _ value: Any) {
        Config.set(key, value)
        onChange()
    }

    // MARK: controls

    /// A text field; what it holds is written on Return and when the cursor leaves it.
    private func text(_ value: String, width: Int32 = 300, placeholder: String? = nil, _ commit: @escaping (String) -> Void) -> Widget {
        let e = O(gtk_entry_new())!
        gtk_editable_set_text(OpaquePointer(e), value)
        if let placeholder { gtk_entry_set_placeholder_text(P(e), placeholder) }
        gtk_widget_set_size_request(P(e), width, -1)
        gtk_widget_set_halign(P(e), GTK_ALIGN_START)
        var last = value
        let done = {
            let v = String(cString: gtk_editable_get_text(OpaquePointer(e))).trimmingCharacters(in: .whitespaces)
            if v != last { last = v; commit(v) }
        }
        on(e, "activate", done)
        let focus = gtk_event_controller_focus_new()
        on(O(focus), "leave", done)
        gtk_widget_add_controller(P(e), focus)
        return e
    }

    private func check(_ title: String, _ value: Bool, _ commit: @escaping (Bool) -> Void) -> Widget {
        let b = O(gtk_check_button_new_with_label(title))!
        gtk_check_button_set_active(P(b), value ? 1 : 0)
        on(b, "toggled") { commit(gtk_check_button_get_active(P(b)) != 0) }
        return b
    }

    private func popup(_ titles: [String], selected: Int, _ commit: @escaping (Int) -> Void) -> Widget {
        var strings: [UnsafePointer<CChar>?] = titles.map { UnsafePointer(strdup($0)) }
        strings.append(nil)
        let d = O(gtk_drop_down_new_from_strings(&strings))!
        for s in strings { free(UnsafeMutablePointer(mutating: s)) }
        gtk_drop_down_set_selected(P(d), guint(max(0, min(titles.count - 1, selected))))
        gtk_widget_set_halign(P(d), GTK_ALIGN_START)
        on1(d, "notify::selected") { [weak self] _ in
            if self?.selecting != true { commit(Int(gtk_drop_down_get_selected(P(d)))) }
        }
        return d
    }

    /// Slider with a value label on its right. Written once the drag rests, not per pixel.
    private func slider(_ value: Double, _ min: Double, _ max: Double, step: Double = 1, format: @escaping (Double) -> String,
                        _ commit: @escaping (Double) -> Void) -> Widget {
        let s = O(gtk_scale_new_with_range(GTK_ORIENTATION_HORIZONTAL, min, max, step))!
        gtk_range_set_value(P(s), value)
        gtk_scale_set_draw_value(P(s), 0)
        gtk_widget_set_size_request(P(s), 220, -1)
        let label = O(gtk_label_new(format(value)))!
        gtk_widget_add_css_class(P(label), "numeric")
        var cancel: (() -> Void)?
        on(s, "value-changed") {
            let v = gtk_range_get_value(P(s))
            gtk_label_set_text(OpaquePointer(label), format(v))
            cancel?()
            cancel = after(0.3) { commit(v) }
        }
        return row([s, label])
    }

    private func button(_ title: String, _ action: @escaping () -> Void) -> Widget {
        let b = O(gtk_button_new_with_label(title))!
        gtk_widget_set_halign(P(b), GTK_ALIGN_START)
        on(b, "clicked", action)
        return b
    }

    private func note(_ s: String) -> Widget {
        let l = O(gtk_label_new(s))!
        gtk_label_set_wrap(OpaquePointer(l), 1)
        gtk_label_set_xalign(OpaquePointer(l), 0)
        gtk_label_set_max_width_chars(OpaquePointer(l), 64)
        gtk_widget_add_css_class(P(l), "dim-label")
        gtk_widget_add_css_class(P(l), "small")
        notes.insert(l)
        return l
    }

    private func row(_ views: [Widget], spacing: Int32 = 8) -> Widget {
        let box = O(gtk_box_new(GTK_ORIENTATION_HORIZONTAL, spacing))!
        for v in views { gtk_box_append(P(box), P(v)) }
        return box
    }

    private func column(_ views: [Widget]) -> Widget {
        let box = O(gtk_box_new(GTK_ORIENTATION_VERTICAL, 10))!
        for v in views { gtk_box_append(P(box), P(v)) }
        gtk_widget_set_margin_top(P(box), 14)
        gtk_widget_set_margin_bottom(P(box), 14)
        gtk_widget_set_margin_start(P(box), 16)
        gtk_widget_set_margin_end(P(box), 16)
        return box
    }

    private func scrolled(_ child: Widget, height: Int32) -> Widget {
        let s = O(gtk_scrolled_window_new())!
        gtk_scrolled_window_set_child(P(s), P(child))
        gtk_scrolled_window_set_policy(P(s), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC)
        gtk_scrolled_window_set_has_frame(P(s), 1)
        gtk_widget_set_size_request(P(s), -1, height)
        gtk_widget_set_vexpand(P(s), 1)
        return s
    }

    /// Two-column form: right-aligned labels, controls on the right. An empty label continues the row above.
    private func form(_ rows: [(String, Widget)]) -> Widget {
        let grid = O(gtk_grid_new())!
        gtk_grid_set_row_spacing(P(grid), 10)
        gtk_grid_set_column_spacing(P(grid), 10)
        gtk_widget_set_margin_top(P(grid), 18)
        gtk_widget_set_margin_bottom(P(grid), 18)
        gtk_widget_set_margin_start(P(grid), 20)
        gtk_widget_set_margin_end(P(grid), 20)
        for (i, r) in rows.enumerated() {
            let label = O(gtk_label_new(r.0.isEmpty ? "" : r.0 + ":"))!
            gtk_label_set_xalign(OpaquePointer(label), 1)
            gtk_widget_set_valign(P(label), GTK_ALIGN_CENTER)
            gtk_grid_attach(P(grid), P(label), 0, Int32(i), 1, 1)
            gtk_grid_attach(P(grid), P(r.1), 1, Int32(i), 1, 1)
            // For the search: a row with a label or a control starts a setting; a note under it belongs to it.
            if r.0.isEmpty, notes.contains(r.1), let last = settingRows.indices.last, settingRows[last].page == buildingPage {
                settingRows[last].text += " " + words(in: [r.1])
                settingRows[last].views.append(r.1)
            } else {
                settingRows.append((buildingPage, words(in: [label, r.1]), [label, r.1]))
            }
        }
        let s = O(gtk_scrolled_window_new())!
        gtk_scrolled_window_set_child(P(s), P(grid))
        gtk_scrolled_window_set_policy(P(s), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC)
        return s
    }

    // MARK: window

    private func build() {
        let (c, _) = Config.load()
        let w = O(gtk_window_new())!
        window = w
        gtk_window_set_title(P(w), "Lean Settings — \(leanVersion)")
        gtk_window_set_default_size(P(w), 680, 660)
        gtk_widget_add_css_class(P(w), "settings")
        if let p = parent() {
            gtk_window_set_transient_for(P(w), P(p))
            gtk_window_set_destroy_with_parent(P(w), 1)
        }
        let nb = O(gtk_notebook_new())!
        pages = nb
        settingRows = []
        let makers: [() -> Widget] = [{ self.general(c) }, { self.tabsPage(c) }, { self.style(c) }, { self.keysPage() }, { self.odd(c) }]
        for (i, make) in makers.enumerated() {
            buildingPage = i
            gtk_notebook_append_page(P(nb), P(make()), gtk_label_new(Settings.pageNames[i]))
        }
        settingRows.append((3, "keys shortcuts bindings key sequence", []))
        let search = O(gtk_search_entry_new())!
        settingSearch = search
        gtk_search_entry_set_placeholder_text(P(search), "Search settings")
        gtk_widget_set_size_request(P(search), 260, -1)
        on(search, "search-changed") { [weak self] in self?.searchSettings() }
        on(search, "activate") { [weak self] in self?.nextFoundPage() }
        let hint = O(gtk_label_new(nil))!
        searchHint = hint
        gtk_label_set_ellipsize(OpaquePointer(hint), PANGO_ELLIPSIZE_END)
        gtk_widget_add_css_class(P(hint), "dim-label")
        gtk_widget_add_css_class(P(hint), "small")
        let top = row([search, hint], spacing: 10)
        gtk_widget_set_margin_top(P(top), 10)
        gtk_widget_set_margin_start(P(top), 16)
        gtk_widget_set_margin_end(P(top), 16)
        gtk_widget_set_margin_bottom(P(top), 6)
        gtk_widget_set_vexpand(P(nb), 1)
        let body = O(gtk_box_new(GTK_ORIENTATION_VERTICAL, 0))!
        gtk_box_append(P(body), P(top))
        gtk_box_append(P(body), P(nb))
        gtk_window_set_child(P(w), P(body))
        // A page that comes up must not put the cursor into its first field: x and / are keys then.
        // The search field keeps it while it shows the pages it found.
        on1(nb, "notify::page") { [weak self] _ in
            _ = after(0) { [weak self] in
                guard let self, let w = self.window else { return }
                if let f = gtk_window_get_focus(P(w)), let s = self.settingSearch,
                   OpaquePointer(f) == s || gtk_widget_is_ancestor(f, P(s)) != 0 { return }
                gtk_window_set_focus(P(w), nil)
            }
        }

        let keys = gtk_event_controller_key_new()
        gtk_event_controller_set_propagation_phase(keys, GTK_PHASE_CAPTURE)
        onKey(O(keys)) { [weak self] keyval, state in self?.handleKey(keyval, state) ?? false }
        gtk_widget_add_controller(P(w), keys)
        onBool(w, "close-request") { [weak self] in
            // Rebuilt on next open, so it shows what config.json says then.
            self?.window = nil
            self?.pages = nil
            self?.themeList = nil
            self?.themeSource = nil
            self?.themeLabel = nil
            self?.keyList = nil
            self?.keySearch = nil
            self?.settingSearch = nil
            self?.searchHint = nil
            self?.settingRows = []
            self?.notes = []
            return false
        }
    }

    private func handleKey(_ keyval: UInt32, _ state: UInt32) -> Bool {
        guard let w = window else { return false }
        if let focus = gtk_window_get_focus(P(w)) {
            // A drop-down's open list is a surface of its own; its keys are its own.
            if let native = gtk_widget_get_native(focus), OpaquePointer(native) != w { return false }
            let editing = UnsafeMutableRawPointer(focus).withMemoryRebound(to: GTypeInstance.self, capacity: 1) {
                g_type_check_instance_is_a($0, gtk_editable_get_type()) != 0
            }
            if editing {
                if keyval == 0xff1b { gtk_window_set_focus(P(w), nil); return true }
                return false
            }
        }
        let plain = state & (GDK_CONTROL_MASK.rawValue | GDK_ALT_MASK.rawValue | GDK_SUPER_MASK.rawValue) == 0
        if keyval == 0xff1b || (plain && keyval == 0x78) { gtk_window_close(P(w)); return true }
        if plain, keyval == 0x2f, let field = gtk_notebook_get_current_page(P(pages)) == 3 ? keySearch : settingSearch {
            gtk_widget_grab_focus(P(field))
            return true
        }
        return false
    }

    // MARK: search

    /// Every text the widgets show (labels, check box and button titles, drop-down entries), in lower case.
    private func words(in views: [Widget]) -> String {
        var out: [String] = []
        func collect(_ w: Widget) {
            if Settings.isA(w, gtk_label_get_type()) {
                out.append(String(cString: gtk_label_get_text(OpaquePointer(w))))
            } else if Settings.isA(w, gtk_drop_down_get_type()) {
                if let model = gtk_drop_down_get_model(P(w)), Settings.isA(OpaquePointer(model), gtk_string_list_get_type()) {
                    for i in 0..<g_list_model_get_n_items(model) {
                        if let s = gtk_string_list_get_string(OpaquePointer(model), i) { out.append(String(cString: s)) }
                    }
                }
                return
            } else if Settings.isA(w, gtk_editable_get_type()) {
                return  // what a field holds is a value, not the setting's name
            }
            var child = gtk_widget_get_first_child(P(w))
            while let c = child {
                collect(OpaquePointer(c))
                child = gtk_widget_get_next_sibling(c)
            }
        }
        views.forEach(collect)
        return out.joined(separator: " ").lowercased()
    }

    /// Dims what does not match the search and shows the first page that has a match.
    private func searchSettings() {
        guard let settingSearch, let pages else { return }
        let tokens = String(cString: gtk_editable_get_text(OpaquePointer(settingSearch))).lowercased()
            .split(separator: " ").map(String.init)
        foundPages = []
        for r in settingRows {
            let hit = tokens.allSatisfy { r.text.contains($0) }
            for v in r.views { gtk_widget_set_opacity(P(v), hit ? 1 : 0.25) }
            if hit, !tokens.isEmpty, !foundPages.contains(r.page) { foundPages.append(r.page) }
        }
        if let searchHint {
            gtk_label_set_text(OpaquePointer(searchHint), tokens.isEmpty ? "" : foundPages.isEmpty ? "nothing found"
                : "on: " + foundPages.map { Settings.pageNames[$0] }.joined(separator: ", "))
        }
        if let first = foundPages.first, !foundPages.contains(Int(gtk_notebook_get_current_page(P(pages)))) {
            gtk_notebook_set_current_page(P(pages), Int32(first))
        }
    }

    /// Return in the search field: the next page that has a match.
    private func nextFoundPage() {
        guard let pages, !foundPages.isEmpty else { return }
        let at = foundPages.firstIndex(of: Int(gtk_notebook_get_current_page(P(pages)))) ?? -1
        gtk_notebook_set_current_page(P(pages), Int32(foundPages[(at + 1) % foundPages.count]))
    }

    private static func isA(_ object: OpaquePointer?, _ type: GType) -> Bool {
        guard let object else { return false }
        return UnsafeMutableRawPointer(object).withMemoryRebound(to: GTypeInstance.self, capacity: 1) {
            g_type_check_instance_is_a($0, type) != 0
        }
    }

    // MARK: pages

    private func general(_ c: Config) -> Widget {
        let engines = SettingsData.searchEngines
        let custom = text(c.searchUrl) { [weak self] v in if v.contains("%s") { self?.set("searchUrl", v) } }
        let engine = popup(engines.map { $0.name } + ["Custom"],
                           selected: engines.firstIndex { $0.url == c.searchUrl } ?? engines.count) { [weak self] i in
            guard i < engines.count else { return }
            gtk_editable_set_text(OpaquePointer(custom), engines[i].url)
            self?.set("searchUrl", engines[i].url)
        }
        let zooms = SettingsData.zooms
        let zoom = popup(zooms.map { "\(Int($0 * 100)) %" },
                         selected: zooms.firstIndex { abs($0 - c.pageZoom) < 0.01 } ?? 2) { [weak self] i in
            self?.set("pageZoom", zooms[i])
        }
        return form([
            ("Homepage", text(c.homepage) { [weak self] v in self?.set("homepage", v.isEmpty ? "about:blank" : v) }),
            ("Notepad file", text(c.noteFile) { [weak self] v in self?.set("noteFile", v) }),
            ("", note("Empty: notes.md in ~/.config/lean. A path inside an Obsidian vault keeps the note there, such as ~/Vault/Lean.md; date codes make one note a day, such as ~/Vault/Daily/%Y-%m-%d.md.")),
            ("Search engine", engine),
            ("", custom),
            ("", note("The search URL; %s is replaced by what you typed.")),
            ("Page zoom", zoom),
            ("Scroll step", slider(Double(c.scrollStep), 20, 300, format: { "\(Int($0)) px" }) { [weak self] v in
                self?.set("scrollStep", Int(v))
            }),
            ("", check("Smooth scrolling", c.smoothScroll) { [weak self] v in self?.set("smoothScroll", v) }),
            ("", check("Sharp Google Docs", c.sharpGoogleDocs) { [weak self] v in self?.set("sharpGoogleDocs", v) }),
            ("", note("Google Docs draws documents at half the resolution for WebKit browsers. Lean tells docs.google.com it is Chrome, there only, so they are drawn sharp. Applies to pages loaded after the change.")),
            ("Ad blocking", check("Block ads and trackers", c.adblock) { [weak self] v in self?.set("adblock", v) }),
            ("", note("EasyList and EasyPrivacy, downloaded once a week from easylist.to and applied by WebKit itself. ga turns it off and on for the current site\(c.adblockAllow.isEmpty ? "" : " (off now on " + c.adblockAllow.joined(separator: ", ") + ")").")),
            ("", check("Skip YouTube's video ads", c.adblockYouTube) { [weak self] v in self?.set("adblockYouTube", v) }),
            ("", note("YouTube sends its ads from the same servers as its videos, so they cannot be blocked. Lean mutes an ad, jumps to its end and presses Skip; it may show for a moment. Applies to pages loaded after the change.")),
            ("Passbolt address", text(c.passboltUrl) { [weak self] v in self?.set("passboltUrl", v) }),
            ("Passbolt browser", text(c.passboltApp, width: 220) { [weak self] v in self?.set("passboltApp", v) }),
            ("", note("gb or Ctrl+Shift+P copies the site name and opens Passbolt in this browser, where its extension is: an application's name (Microsoft Edge), a .desktop id (chromium.desktop) or a command. Lean never reads the vault; a password you copy there is wiped from the clipboard \(c.clipboardClearSeconds) s after you return.")),
            ("Hint characters", text(c.hintChars, width: 160) { [weak self] v in
                if v.count >= 2 { self?.set("hintChars", v) }
            }),
            ("", button("Edit config.json") { [weak self] in launchFile(Config.file.path, folder: false, parent: self?.window) }),
            ("", note("Projects and URL rules are edited in config.json."))
        ])
    }

    private func tabsPage(_ c: Config) -> Widget {
        let idle = SettingsData.idleMinutes
        return form([
            ("Live tabs", slider(Double(c.liveTabs), 1, 40, format: { "\(Int($0))" }) { [weak self] v in
                self?.set("liveTabs", Int(v))
            }),
            ("", note("Tabs beyond this number are suspended and reload when selected. A live tab costs roughly 160 MB.")),
            ("Suspend idle tabs", popup(idle.map { $0 == 0 ? "Never" : "after \($0) minutes" },
                                        selected: idle.firstIndex(of: c.autoSuspendMinutes) ?? 0) { [weak self] i in
                self?.set("autoSuspendMinutes", idle[i])
            }),
            ("Keep alive", text(c.keepAlive.joined(separator: ", ")) { [weak self] v in
                self?.set("keepAlive", v.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
            }),
            ("", note("Sites whose tabs are never suspended, separated by commas, such as youtube.com, web.whatsapp.com. They do not count towards the live tabs. Write the host the site really runs on, as the address bar shows it: Gmail is mail.google.com, not gmail.com.")),
            ("Insert by hand", text(c.insertByHand.joined(separator: ", ")) { [weak self] v in
                self?.set("insertByHand", v.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
            }),
            ("", note("Sites where a text field does not switch to insert mode, such as spreadsheets that keep the keyboard in a hidden field. Press i to type there, Esc for your keys; in normal mode no key that types or deletes reaches the page. Entries with a slash match a part of the address.")),
            ("Only once", text(c.singleTab.joined(separator: ", ")) { [weak self] v in
                self?.set("singleTab", v.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
            }),
            ("", check("Open these sites in one tab only", c.singleTabOn) { [weak self] v in self?.set("singleTabOn", v) }),
            ("", note("Sites separated by commas, such as web.whatsapp.com. Opening one that is open already shows its tab instead of making a second one.")),
            ("Sidebar width", slider(Double(c.sidebarWidth), 150, 500, format: { "\(Int($0)) px" }) { [weak self] v in
                self?.set("sidebarWidth", Int(v))
            }),
            ("Jira host", text(c.jiraHost) { [weak self] v in self?.set("jiraHost", v) }),
            ("", check("Jira issues go into their project's group (WEB-214 into WEB)", c.groupIssuesByProject) { [weak self] v in
                self?.set("groupIssuesByProject", v)
            }),
            ("", check("Inside a group, keep Jira issues together and tabs of one system together", c.clusterTabs) { [weak self] v in
                self?.set("clusterTabs", v)
            }),
            ("", check("Suspended Jira tabs keep showing their last status", c.jiraStatusWhenSuspended) { [weak self] v in
                self?.set("jiraStatusWhenSuspended", v)
            }),
            ("", check("Tab search: j and a text searches Jira (the text is sent to the Jira host)", c.jiraSearch) { [weak self] v in
                self?.set("jiraSearch", v)
            }),
            ("Confluence host", text(c.confluenceHost) { [weak self] v in self?.set("confluenceHost", v) }),
            ("", check("Tab search: c and a text searches Confluence (the text is sent to the Confluence host)", c.confluenceSearch) { [weak self] v in
                self?.set("confluenceSearch", v)
            }),
            ("MirACLe host", text(c.miracleHost) { [weak self] v in self?.set("miracleHost", v) }),
            ("", check("Tab search: m and a text searches MirACLe (the text is sent to the MirACLe host)", c.miracleSearch) { [weak self] v in
                self?.set("miracleSearch", v)
            }),
            ("Tabs", check("Do not open a page that is open already: switch to its tab", c.noDuplicates) { [weak self] v in
                self?.set("noDuplicates", v)
            }),
            ("", check("Videos go on where they were after a reload or restart", c.resumeMedia) { [weak self] v in
                self?.set("resumeMedia", v)
            }),
            ("Closed tabs kept", slider(Double(c.closedTabs), 0, 200, format: { $0 < 1 ? "none" : "\(Int($0))" }) { [weak self] v in
                self?.set("closedTabs", Int(v.rounded()))
            }),
            ("", note("X opens the tab closed last again, gx or :closed lists them all. They are kept over a restart.")),
            ("MCP port", text(String(c.mcpPort), width: 80) { [weak self] v in
                if let p = Int(v), p >= 0, p < 65536 { self?.set("mcpPort", p) }
            }),
            ("", note("Port of the Claude Code endpoint on 127.0.0.1; 0 turns it off. Applies after a restart."))
        ])
    }

    private func odd(_ c: Config) -> Widget {
        form([
            ("Pages", check("Paint pages in the theme colours", c.paintPages) { [weak self] v in
                self?.set("paintPages", v)
            }),
            ("", note("Every page gets the theme's background, text and link colours. Crude on purpose: it overrides the page's own colours, so some sites look broken. Toggle with gp.")),
            ("Projects", check("Selection and loading bar take the project's colour", c.accentFromProject) { [weak self] v in
                self?.set("accentFromProject", v)
            }),
            ("Theme", button("Surprise me") { [weak self] in
                guard let self, let name = self.allThemes.randomElement() ?? ThemeFile.names().randomElement() else { return }
                self.set("theme", name)
                self.syncTheme()
            }),
            ("", note("Picks one of the Ghostty themes at random; gC does the same from the keyboard. \"Random at every start\" on the Style page makes it permanent."))
        ])
    }

    // MARK: keys page

    private func keysPage() -> Widget {
        let search = O(gtk_search_entry_new())!
        keySearch = search
        gtk_search_entry_set_placeholder_text(P(search), "Search actions or keys")
        on(search, "search-changed") { [weak self] in self?.showKeyRows() }
        let list = O(gtk_list_box_new())!
        keyList = list
        gtk_list_box_set_selection_mode(P(list), GTK_SELECTION_NONE)
        gtk_widget_add_css_class(P(list), "keys")
        let hint = note("Normal-mode keys can be changed here: type the sequences separated by spaces and press Enter. "
            + "Notation: j, gg, G, <C-d>, <Space>, <C-Tab>. An empty field unbinds the action. "
            + "The Ctrl shortcuts at the end are fixed.")
        let reset = button("Reset all keys to defaults") { [weak self] in
            Config.set("keys", [String: String]())
            self?.onChange()
            self?.loadKeyRows()
        }
        loadKeyRows()
        return column([search, scrolled(list, height: 300), hint, reset])
    }

    private func loadKeyRows() {
        allKeyRows = SettingsData.keyRows(bound: Config.load().0.keys, fixed: Settings.fixedKeys)
        showKeyRows()
    }

    private func showKeyRows() {
        guard let keyList, let keySearch else { return }
        gtk_list_box_remove_all(P(keyList))
        for r in SettingsData.filter(allKeyRows, String(cString: gtk_editable_get_text(OpaquePointer(keySearch)))) {
            let title = O(gtk_label_new(nil))!
            var markup = escape(r.title)
            if let a = r.action, newActions.contains(a) {
                markup += "  <span size=\"x-small\" weight=\"bold\" foreground=\"\(accent)\">NEW</span>"
            }
            gtk_label_set_markup(OpaquePointer(title), markup)
            gtk_label_set_xalign(OpaquePointer(title), 0)
            gtk_label_set_ellipsize(OpaquePointer(title), PANGO_ELLIPSIZE_END)
            gtk_widget_set_size_request(P(title), 290, -1)
            let keys: Widget
            if let action = r.action {
                let e = O(gtk_entry_new())!
                gtk_editable_set_text(OpaquePointer(e), r.keys)
                gtk_entry_set_placeholder_text(P(e), "not bound")
                gtk_entry_set_has_frame(P(e), 0)
                on(e, "activate") { [weak self] in
                    let typed = String(cString: gtk_editable_get_text(OpaquePointer(e)))
                    Config.bind(action, to: typed.split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init))
                    self?.onChange()
                    // A sequence taken from another action changes that row too. Later, as the
                    // rebuild removes the field this signal comes from.
                    _ = after(0) { [weak self] in self?.loadKeyRows() }
                }
                keys = e
            } else {
                keys = O(gtk_label_new(r.keys))!
                gtk_label_set_xalign(OpaquePointer(keys), 0)
                gtk_widget_add_css_class(P(keys), "dim-label")
                gtk_widget_add_css_class(P(title), "dim-label")
            }
            gtk_widget_add_css_class(P(keys), "mono")
            gtk_widget_set_hexpand(P(keys), 1)
            gtk_list_box_append(P(keyList), P(row([title, keys])))
        }
    }

    // MARK: style page

    private static let sources = ["Theme picked below", "Same theme as Ghostty", "Random at every start", "Current Omarchy theme"]

    private func style(_ c: Config) -> Widget {
        allThemes = ThemeFile.names()
        let source = popup(Settings.sources, selected: 0) { [weak self] i in
            guard let self else { return }
            switch i {
            case 1: self.set("theme", "ghostty")
            case 2: self.set("theme", "random")
            case 3: self.set("theme", "omarchy")
            default: self.set("theme", ThemeFile.resolve(Config.load().0.theme, systemIsDark: self.systemIsDark))
            }
            self.syncTheme()
        }
        themeSource = source

        let search = O(gtk_search_entry_new())!
        gtk_search_entry_set_placeholder_text(P(search), "Filter \(allThemes.count) themes")
        on(search, "search-changed") { [weak self] in
            self?.filter(String(cString: gtk_editable_get_text(OpaquePointer(search))))
            self?.syncTheme()
        }

        let list = O(gtk_list_box_new())!
        themeList = list
        gtk_list_box_set_selection_mode(P(list), GTK_SELECTION_BROWSE)
        // Moving through the list applies the theme at once, as a live preview.
        onRow(list, "row-selected") { [weak self] row in
            guard let self, !self.selecting, let row else { return }
            let i = Int(gtk_list_box_row_get_index(P(row)))
            guard i >= 0, i < self.themes.count else { return }
            self.set("theme", self.themes[i])
            self.selecting = true
            if let s = self.themeSource { gtk_drop_down_set_selected(P(s), 0) }
            self.selecting = false
            if let l = self.themeLabel { gtk_label_set_text(OpaquePointer(l), self.themes[i]) }
        }

        let label = O(gtk_label_new(""))!
        themeLabel = label
        gtk_label_set_ellipsize(OpaquePointer(label), PANGO_ELLIPSIZE_END)
        gtk_widget_add_css_class(P(label), "dim-label")
        gtk_widget_add_css_class(P(label), "small")
        let sides = row([button("Use for dark mode") { [weak self] in self?.setSide(dark: true) },
                         button("Use for light mode") { [weak self] in self?.setSide(dark: false) }, label])

        let family = text(c.fontFamily, width: 220, placeholder: "System font") { [weak self] v in self?.set("fontFamily", v) }
        let ghosttyFont = button("Use Ghostty font") { [weak self] in
            gtk_editable_set_text(OpaquePointer(family), "ghostty")
            self?.set("fontFamily", "ghostty")
        }
        let grid = O(gtk_grid_new())!
        gtk_grid_set_row_spacing(P(grid), 8)
        gtk_grid_set_column_spacing(P(grid), 10)
        var lower: [(String, Widget)] = [
            ("Sidebar font", row([family, ghosttyFont])),
            ("Font size", slider(c.fontSize, 10, 18, step: 0.5, format: { String(format: "%.1f px", $0) }) { [weak self] v in
                self?.set("fontSize", (v * 2).rounded() / 2)
            }),
            ("Opacity", slider(c.opacity * 100, 40, 100, format: { "\(Int($0)) %" }) { [weak self] v in
                self?.set("opacity", v.rounded() / 100)
            }),
            ("Frame on test and production pages", slider(Double(c.frameWidth), 0, 12, format: { $0 < 1 ? "off" : "\(Int($0)) px" }) { [weak self] v in
                self?.set("frameWidth", Int(v.rounded()))
            })
        ]
        // One colour per mark that frames its pages; an empty field means the mark's own colour.
        for env in c.environments where env.framesPage {
            let name = env.name
            let own = c.frameColors.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value ?? ""
            lower.append(("Frame colour for \(name)", text(own, width: 110, placeholder: env.color) { [weak self] v in
                var all = Config.load().0.frameColors.filter { $0.key.caseInsensitiveCompare(name) != .orderedSame }
                let hex = v.trimmingCharacters(in: .whitespaces)
                if !hex.isEmpty {
                    guard RGB(hex: hex) != nil else { return }
                    all[name] = hex
                }
                self?.set("frameColors", all)
            }))
        }
        for (i, r) in lower.enumerated() {
            let l = O(gtk_label_new(r.0 + ":"))!
            gtk_label_set_xalign(OpaquePointer(l), 1)
            gtk_grid_attach(P(grid), P(l), 0, Int32(i), 1, 1)
            gtk_grid_attach(P(grid), P(r.1), 1, Int32(i), 1, 1)
            settingRows.append((buildingPage, words(in: [l, r.1]), [l, r.1]))
        }
        filter("")
        syncTheme()
        let themes = scrolled(list, height: 220)
        // For the settings search: the theme part is one setting.
        settingRows.append((buildingPage, "theme themes colours colors ghostty omarchy random dark light appearance "
                            + words(in: [source, sides]), [source, search, themes, sides]))
        return column([source, search, themes, sides, grid])
    }

    /// Row of colour blocks: background, foreground, palette 1 to 6.
    private func swatch(_ name: String) -> String {
        if let s = swatches[name] { return s }
        let colors = ThemeFile.load(name, systemIsDark: systemIsDark).0.swatch.prefix(8)
        let s = colors.map { "<span background=\"\($0.hex)\">   </span>" }.joined()
        swatches[name] = s
        return s
    }

    private func filter(_ text: String) {
        guard let themeList else { return }
        themes = SettingsData.themes(allThemes, filter: text)
        selecting = true
        gtk_list_box_remove_all(P(themeList))
        for name in themes {
            let l = O(gtk_label_new(name))!
            gtk_label_set_xalign(OpaquePointer(l), 0)
            gtk_label_set_ellipsize(OpaquePointer(l), PANGO_ELLIPSIZE_END)
            gtk_widget_set_hexpand(P(l), 1)
            let s = O(gtk_label_new(nil))!
            gtk_label_set_markup(OpaquePointer(s), swatch(name))
            gtk_widget_add_css_class(P(s), "mono")
            gtk_list_box_append(P(themeList), P(row([l, s])))
        }
        selecting = false
    }

    /// Updates the source popup, the label and the selected row from config.json.
    private func syncTheme() {
        guard let themeList, let themeSource, let themeLabel else { return }
        let spec = Config.load().0.theme
        let lower = spec.lowercased()
        selecting = true
        gtk_drop_down_set_selected(P(themeSource), lower == "ghostty" ? 1 : lower == "random" ? 2 : lower == "omarchy" ? 3 : 0)
        let name = ThemeFile.resolve(spec, systemIsDark: systemIsDark)
        let text = lower == "omarchy" ? "the theme Omarchy shows now"
            : ThemeFile.pair(spec).map { "light: \($0.light)   dark: \($0.dark)" } ?? name
        gtk_label_set_text(OpaquePointer(themeLabel), text)
        if lower != "omarchy", let i = themes.firstIndex(of: name) {
            gtk_list_box_select_row(P(themeList), gtk_list_box_get_row_at_index(P(themeList), Int32(i)))
        } else {
            gtk_list_box_unselect_all(P(themeList))
        }
        selecting = false
    }

    private func setSide(dark: Bool) {
        guard let themeList, let row = gtk_list_box_get_selected_row(P(themeList)) else { return }
        let i = Int(gtk_list_box_row_get_index(row))
        guard i >= 0, i < themes.count else { return }
        let spec = Config.load().0.theme
        let current = ThemeFile.resolve(spec, systemIsDark: systemIsDark)
        var p = ThemeFile.pair(spec) ?? (light: current, dark: current)
        if dark { p.dark = themes[i] } else { p.light = themes[i] }
        set("theme", "light:\(p.light),dark:\(p.dark)")
        syncTheme()
    }
}
