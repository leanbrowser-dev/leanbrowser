import AppKit
import LocalAuthentication

/// Settings window (Cmd+,). Every control writes one key of config.json and reloads the config,
/// so changes apply at once and the file stays the single source of truth.
/// The settings window closes on Esc and on x, like a tab. While a text field is being edited
/// the field gets the keys: x is typed, and the first Esc only ends the edit.
private final class SettingsWindow: NSWindow {
    /// Called for "/": puts the cursor into the search field of the Keys page.
    var search: (() -> Bool)?

    override func keyDown(with e: NSEvent) {
        let plain = e.modifierFlags.intersection([.command, .control, .option]).isEmpty
        if e.keyCode == 53 || (plain && e.charactersIgnoringModifiers == "x") { close(); return }
        if plain, e.charactersIgnoringModifiers == "/", search?() == true { return }
        super.keyDown(with: e)
    }

    override func cancelOperation(_ sender: Any?) { close() }
}

final class Settings: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private let onChange: () -> Void
    private var window: NSWindow?
    private var handlers: [ObjectIdentifier: (NSControl) -> Void] = [:]

    private var allThemes: [String] = []
    private var themes: [String] = []
    private let themeTable = NSTableView()
    private let themeSource = NSPopUpButton()
    private let themeLabel = NSTextField(labelWithString: "")
    private var selecting = false
    private let keyTable = NSTableView()
    private var keyRows: [KeyRow] = []
    private var allKeyRows: [KeyRow] = []
    private let keySearch = NSSearchField()

    private struct KeyRow {
        var action: String?      // nil: fixed shortcut, shown read-only
        var title: String
        var keys: String
    }

    private static let actionTitles: [String: String] = [
        "scrollDown": "Scroll down", "scrollUp": "Scroll up", "scrollHalfDown": "Scroll half a page down",
        "scrollHalfUp": "Scroll half a page up", "scrollTop": "Scroll to top", "scrollBottom": "Scroll to bottom",
        "back": "Back", "forward": "Forward", "reload": "Reload", "nextTab": "Next tab", "prevTab": "Previous tab",
        "nextProject": "Next project", "prevProject": "Previous project", "closeTab": "Close tab",
        "restoreTab": "Reopen closed tab", "moveTabUp": "Move tab up in its group", "moveTabDown": "Move tab down in its group", "open": "Open in this tab", "openNewTab": "Open in new tab",
        "editUrl": "Edit URL", "tabSearch": "Search tabs", "hints": "Link hints", "hintsNewTab": "Link hints, new tab",
        "insertMode": "Insert mode", "copyUrl": "Copy URL", "reloadConfig": "Reload config",
        "toggleSidebar": "Show or hide sidebar", "notes": "Notepad", "adblockSite": "Ads on this site, on or off", "toggleGroup": "Fold or unfold group", "foldAll": "Fold all groups",
        "unfoldAll": "Unfold all groups", "pasteOpen": "Open clipboard", "pasteOpenNewTab": "Open clipboard in new tab",
        "find": "Find in page", "findNext": "Find next", "findPrev": "Find previous", "settings": "Settings", "showKeys": "Show keys",
        "togglePaint": "Paint pages in theme colours", "randomTheme": "Random theme",
        "passFill": "Fill login from Proton Pass", "passTotp": "Fill one-time code from Proton Pass",
        "passbolt": "Look up the site in Passbolt (other browser)",
        "splitRight": "Split: new pane to the right", "splitDown": "Split: new pane below",
        "paneLeft": "Focus pane to the left", "paneRight": "Focus pane to the right", "paneUp": "Focus pane above",
        "paneDown": "Focus pane below", "paneNext": "Focus next pane", "closePane": "Close pane (tab stays open)",
        "closeOtherPanes": "Close all other panes",
        "devTools": "Developer tools", "devConsole": "JavaScript console", "restartTab": "Restart tab (kills a stuck page)",
        "command": "Command line (:q, :tabnew ...)", "quit": "Quit Lean", "saveSession": "Save the session now",
        "kittens": "Kittens, for 5 seconds"
    ]
    private static let fixedKeys: [(String, String)] = [
        ("New tab", "Cmd+T"), ("Edit URL", "Cmd+L"), ("Search tabs", "Cmd+K"), ("Close tab", "Cmd+W"),
        ("Reload", "Cmd+R"), ("Find, next, previous", "Cmd+F  Cmd+G  Cmd+Shift+G"),
        ("Show or hide sidebar", "Cmd+Shift+S"), ("Settings, config file", "Cmd+,  Cmd+Opt+,"),
        ("Fill login, one-time code", "Cmd+Shift+L  Cmd+Shift+O"),
        ("Developer tools, console, restart tab", "Cmd+Opt+I  Cmd+Opt+C  Cmd+Shift+R"),
        ("Reopen closed tab", "Cmd+Shift+T"),
        ("Look up in Passbolt", "Cmd+Shift+P"),
        ("Split right, split down", "Cmd+D  Cmd+Shift+D"),
        ("Focus pane left, right, up, down", "Cmd+Opt+Arrows"),
        ("Close pane", "Cmd+Opt+W"),
        ("Leave insert mode, close overlay", "Esc"),
        ("Palette: move, pick", "Ctrl+J/K  Ctrl+N/P  arrows  Enter"),
        ("Find field: keep match, close", "Enter  Esc"), ("Open link in new tab", "Cmd+click")
    ]

    private static let searchEngines: [(String, String)] = [
        ("DuckDuckGo", "https://duckduckgo.com/?q=%s"),
        ("Google", "https://www.google.com/search?q=%s"),
        ("Kagi", "https://kagi.com/search?q=%s"),
        ("Brave", "https://search.brave.com/search?q=%s"),
        ("Startpage", "https://www.startpage.com/sp/search?query=%s"),
        ("Ecosia", "https://www.ecosia.org/search?q=%s")
    ]
    /// Shown on top of the theme list when the filter is empty.
    private static let favourites = [
        "Gruvbox Material Dark", "Gruvbox Dark", "Gruvbox Light", "Catppuccin Mocha", "Catppuccin Macchiato",
        "Catppuccin Frappe", "Catppuccin Latte", "TokyoNight", "TokyoNight Storm", "Nord", "Dracula",
        "Rose Pine", "Rose Pine Moon", "Rose Pine Dawn", "Kanagawa Wave", "Everforest Dark Hard",
        "Solarized Dark Higher Contrast", "Monokai Pro", "One Dark Two", "GitHub Dark", "Ayu Mirage"
    ]

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
    }

    private weak var pages: NSTabView?

    /// Opens the window; `page` names the tab to show ("Keys"), nil leaves the one last seen.
    func show(page: String? = nil) {
        if window == nil { build() }
        if let page, let pages, let item = pages.tabViewItems.first(where: { $0.label == page }) {
            pages.selectTabViewItem(item)
        }
        window?.makeKeyAndOrderFront(nil)
        // No field has the cursor at first, so x and Esc close the window instead of being typed.
        window?.makeFirstResponder(nil)
    }

    func windowWillClose(_ notification: Notification) {
        // Rebuilt on next open, so it shows what config.json says then.
        window = nil
        handlers = [:]
    }

    // MARK: writing

    private func set(_ key: String, _ value: Any) {
        Config.set(key, value)
        onChange()
    }

    @objc private func changed(_ sender: NSControl) {
        handlers[ObjectIdentifier(sender)]?(sender)
    }

    private func on<T: NSControl>(_ control: T, _ handler: @escaping (T) -> Void) -> T {
        control.target = self
        control.action = #selector(changed(_:))
        handlers[ObjectIdentifier(control)] = { c in if let c = c as? T { handler(c) } }
        return control
    }

    // MARK: controls

    private func text(_ value: String, width: CGFloat = 300, _ commit: @escaping (String) -> Void) -> NSTextField {
        let f = NSTextField(string: value)
        f.widthAnchor.constraint(equalToConstant: width).isActive = true
        return on(f) { commit($0.stringValue.trimmingCharacters(in: .whitespaces)) }
    }

    private func check(_ title: String, _ value: Bool, _ commit: @escaping (Bool) -> Void) -> NSButton {
        let b = NSButton(checkboxWithTitle: title, target: nil, action: nil)
        b.state = value ? .on : .off
        return on(b) { commit($0.state == .on) }
    }

    /// The Touch ID switch. Turning it off needs the same confirmation it guards; turning it on does not.
    private func touchIdCheck(_ value: Bool) -> NSButton {
        var box: NSButton?
        let b = check("Ask for Touch ID before filling", value) { [weak self] on in
            if on { self?.set("passTouchId", true); return }
            let context = LAContext()
            var error: NSError?
            guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { box?.state = .on; return }
            context.evaluatePolicy(.deviceOwnerAuthentication,
                                   localizedReason: "turn off the Touch ID check for Proton Pass") { ok, _ in
                DispatchQueue.main.async {
                    if ok { self?.set("passTouchId", false) } else { box?.state = .on }
                }
            }
        }
        box = b
        return b
    }

    private func popup(_ titles: [String], selected: Int, _ commit: @escaping (Int) -> Void) -> NSPopUpButton {
        let p = NSPopUpButton()
        p.addItems(withTitles: titles)
        p.selectItem(at: max(0, min(titles.count - 1, selected)))
        return on(p) { commit($0.indexOfSelectedItem) }
    }

    /// Slider with a value label on its right.
    private func slider(_ value: Double, _ min: Double, _ max: Double, format: @escaping (Double) -> String,
                        _ commit: @escaping (Double) -> Void) -> NSView {
        let label = NSTextField(labelWithString: format(value))
        label.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        let s = NSSlider(value: value, minValue: min, maxValue: max, target: nil, action: nil)
        s.widthAnchor.constraint(equalToConstant: 220).isActive = true
        s.isContinuous = true
        _ = on(s) { s in
            label.stringValue = format(s.doubleValue)
            // Write once per drag, not per pixel.
            if NSApp.currentEvent?.type != .leftMouseDragged { commit(s.doubleValue) }
        }
        let row = NSStackView(views: [s, label])
        row.spacing = 8
        return row
    }

    private func button(_ title: String, _ action: @escaping () -> Void) -> NSButton {
        let b = NSButton(title: title, target: nil, action: nil)
        b.bezelStyle = .rounded
        return on(b) { _ in action() }
    }

    /// Asks for a Proton personal access token and stores it in the Keychain. The token is never
    /// written to the config or shown again.
    private func askToken() {
        let alert = NSAlert()
        alert.messageText = "Proton Pass access token"
        alert.informativeText = "Paste the token from pass-cli pat create (pst_…::…). It is stored in the macOS Keychain, readable by Lean only. Leave empty to remove a stored token."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let token = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !token.isEmpty, !(token.hasPrefix("pst_") && token.contains("::")) {
            let bad = NSAlert()
            bad.messageText = "That does not look like a Proton access token"
            bad.informativeText = "A token starts with pst_ and contains ::. Nothing was saved."
            bad.runModal()
            return
        }
        let ok = PassStore.setToken(token.isEmpty ? nil : token)
        let done = NSAlert()
        done.messageText = ok ? (token.isEmpty ? "Token removed" : "Token saved") : "The token could not be saved to the Keychain"
        done.runModal()
    }

    private func note(_ s: String) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: s)
        l.font = NSFont.systemFont(ofSize: 11)
        l.textColor = .secondaryLabelColor
        l.preferredMaxLayoutWidth = 420
        return l
    }

    /// Two-column form: right-aligned labels, controls on the right. An empty label continues the row above.
    private func form(_ rows: [(String, NSView)]) -> NSView {
        let grid = NSGridView(views: rows.map { [NSTextField(labelWithString: $0.0.isEmpty ? "" : $0.0 + ":"), $0.1] })
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = 10
        grid.columnSpacing = 10
        grid.translatesAutoresizingMaskIntoConstraints = false
        let box = NSView()
        box.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: box.topAnchor, constant: 18),
            grid.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 20),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: box.trailingAnchor, constant: -20),
            grid.bottomAnchor.constraint(lessThanOrEqualTo: box.bottomAnchor, constant: -18)
        ])
        return box
    }

    // MARK: window

    private func build() {
        let (c, _) = Config.load()
        let w = SettingsWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 560),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Lean Settings — \(Config.version)"
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.center()

        w.search = { [weak self, weak w] in
            guard let self, self.pages?.selectedTabViewItem?.label == "Keys" else { return false }
            return w?.makeFirstResponder(self.keySearch) ?? false
        }
        let tabs = NSTabView()
        pages = tabs
        for (title, view) in [("General", general(c)), ("Tabs", tabsPage(c)), ("Style", style(c)), ("Keys", keysPage()), ("Odd", odd(c))] {
            let item = NSTabViewItem()
            item.label = title
            item.view = view
            tabs.addTabViewItem(item)
        }
        tabs.translatesAutoresizingMaskIntoConstraints = false
        let content = w.contentView!
        content.addSubview(tabs)
        NSLayoutConstraint.activate([
            tabs.topAnchor.constraint(equalTo: content.topAnchor, constant: 10),
            tabs.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10),
            tabs.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10),
            tabs.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10)
        ])
        window = w
    }

    private func general(_ c: Config) -> NSView {
        let engines = Settings.searchEngines
        let custom = text(c.searchUrl) { [weak self] v in if v.contains("%s") { self?.set("searchUrl", v) } }
        let engine = popup(engines.map { $0.0 } + ["Custom"],
                           selected: engines.firstIndex { $0.1 == c.searchUrl } ?? engines.count) { [weak self] i in
            guard i < engines.count else { return }
            custom.stringValue = engines[i].1
            self?.set("searchUrl", engines[i].1)
        }
        let zooms = [0.8, 0.9, 1.0, 1.1, 1.25, 1.5, 1.75, 2.0]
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
            ("Ad blocking", check("Block ads and trackers", c.adblock) { [weak self] v in self?.set("adblock", v) }),
            ("", note("EasyList and EasyPrivacy, downloaded once a week from easylist.to and applied by WebKit itself. ga turns it off and on for the current site\(c.adblockAllow.isEmpty ? "" : " (off now on " + c.adblockAllow.joined(separator: ", ") + ")"). YouTube's own ads are not blocked.")),
            ("Proton Pass", check("Fill logins with gl or Cmd+Shift+L", c.protonPass) { [weak self] v in
                self?.set("protonPass", v)
            }),
            ("", note(PassStore.binary == nil
                ? "pass-cli was not found. Install Proton's Pass CLI (brew install protonpass/tap/pass-cli)."
                : "Lean keeps its own Proton session, encrypted with a key in the Keychain; the first gl opens Proton's login in your browser. gL or Cmd+Shift+O fills the one-time code.")),
            ("", button(PassStore.hasToken() ? "Replace access token…" : "Set access token…") { [weak self] in self?.askToken() }),
            ("", note(PassStore.hasToken()
                ? "An access token is stored in the Keychain: Lean signs in by itself, without the web login. Leave the field empty to remove it."
                : "Optional: with a Proton personal access token (pass-cli pat create) Lean signs in by itself, without the web login and second factor.")),
            ("", touchIdCheck(c.passTouchId)),
            ("Sign out after", text(String(c.passLogoutMinutes), width: 60) { [weak self] v in
                if let m = Int(v), m >= 0 { self?.set("passLogoutMinutes", m) }
            }),
            ("", check("minutes without a fill (0 = never); also sign out when Lean quits", c.passLogoutOnQuit) { [weak self] v in
                self?.set("passLogoutOnQuit", v)
            }),
            ("Passbolt address", text(c.passboltUrl) { [weak self] v in self?.set("passboltUrl", v) }),
            ("", note("gb or Cmd+Shift+P copies the site name and opens Passbolt in \(c.passboltApp). Lean never reads the vault; a password you copy there is wiped from the clipboard \(c.clipboardClearSeconds) s after you return.")),
            ("Hint characters", text(c.hintChars, width: 160) { [weak self] v in
                if v.count >= 2 { self?.set("hintChars", v) }
            }),
            ("", button("Edit config.json") { NSWorkspace.shared.open(Config.file) }),
            ("", note("Projects and URL rules are edited in config.json."))
        ])
    }

    private func tabsPage(_ c: Config) -> NSView {
        let idle = [0, 5, 15, 30, 60, 120]
        return form([
            ("Live tabs", slider(Double(c.liveTabs), 1, 40, format: { "\(Int($0))" }) { [weak self] v in
                self?.set("liveTabs", Int(v))
            }),
            ("", note("Tabs beyond this number are suspended and reload when selected. A live tab costs roughly 160 MB.")),
            ("Suspend idle tabs", popup(idle.map { $0 == 0 ? "Never" : "after \($0) minutes" },
                                        selected: idle.firstIndex(of: c.autoSuspendMinutes) ?? 0) { [weak self] i in
                self?.set("autoSuspendMinutes", idle[i])
            }),
            ("Sidebar width", slider(Double(c.sidebarWidth), 150, 500, format: { "\(Int($0)) pt" }) { [weak self] v in
                self?.set("sidebarWidth", Int(v))
            }),
            ("Jira host", text(c.jiraHost) { [weak self] v in self?.set("jiraHost", v) }),
            ("", check("Suspended tabs keep their Jira status", c.jiraStatusWhenSuspended) { [weak self] v in
                self?.set("jiraStatusWhenSuspended", v)
            }),
            ("", note("The status is the one from when the tab was last loaded; it refreshes when you open the tab.")),
            ("", check("Jira issues go into their project's group (WEB-214 into WEB)", c.groupIssuesByProject) { [weak self] v in
                self?.set("groupIssuesByProject", v)
            }),
            ("", check("Inside a group, keep Jira issues together and tabs of one system together", c.clusterTabs) { [weak self] v in
                self?.set("clusterTabs", v)
            }),
            ("MCP port", text(String(c.mcpPort), width: 80) { [weak self] v in
                if let p = Int(v), p >= 0, p < 65536 { self?.set("mcpPort", p) }
            }),
            ("", note("Port of the Claude Code endpoint on 127.0.0.1; 0 turns it off. Applies after a restart."))
        ])
    }

    private func odd(_ c: Config) -> NSView {
        form([
            ("Pages", check("Paint pages in the theme colours", c.paintPages) { [weak self] v in
                self?.set("paintPages", v)
            }),
            ("", note("Every page gets the theme's background, text and link colours. Crude on purpose: it overrides the page's own colours, so some sites look broken. Toggle with gp.")),
            ("Projects", check("Selection and loading bar take the project's colour", c.accentFromProject) { [weak self] v in
                self?.set("accentFromProject", v)
            }),
            ("Theme", button("Surprise me") { [weak self] in
                guard let self, let name = self.allThemes.randomElement() ?? Theme.names().randomElement() else { return }
                self.set("theme", name)
                self.syncTheme()
            }),
            ("", note("Picks one of the Ghostty themes at random; gC does the same from the keyboard. \"Random at every start\" on the Style page makes it permanent."))
        ])
    }

    // MARK: keys page

    private func loadKeyRows() {
        let bound = Config.load().0.keys
        keyRows = Action.allCases.map { a in
            let seqs = bound.filter { $0.value == a.rawValue }.keys
                .sorted { ($0.lowercased(), $0) < ($1.lowercased(), $1) }
            return KeyRow(action: a.rawValue, title: Settings.actionTitles[a.rawValue] ?? a.rawValue,
                          keys: seqs.joined(separator: "  "))
        }
        keyRows += Settings.fixedKeys.map { KeyRow(action: nil, title: $0.0, keys: $0.1) }
        allKeyRows = keyRows
        filterKeys()
    }

    /// Words match the action's title or name without regard to case; a key sequence matches from its
    /// start and exactly as typed, so "G" finds scrollBottom and "g" the sequences that begin with g.
    private func filterKeys() {
        let tokens = keySearch.stringValue.split(separator: " ").map(String.init)
        keyRows = tokens.isEmpty ? allKeyRows : allKeyRows.filter { r in
            let text = (r.title + " " + (r.action ?? "")).lowercased()
            let seqs = r.keys.split(separator: " ").map(String.init)
            return tokens.allSatisfy { t in
                // One or two characters, or <C-x> notation, can only be a key; a word would match half the list.
                if t.count <= 2 || t.hasPrefix("<") { return r.action != nil && seqs.contains { $0.hasPrefix(t) } }
                return text.contains(t.lowercased()) || seqs.contains { $0.hasPrefix(t) }
                    || (r.action == nil && r.keys.lowercased().contains(t.lowercased()))
            }
        }
        keyTable.reloadData()
    }

    private func keysPage() -> NSView {
        keySearch.stringValue = ""
        // The table outlives the window, which is rebuilt on every open; add its columns once.
        for (id, title, width) in [("a", "Action", 250.0), ("k", "Keys", 300.0)] where keyTable.tableColumns.count < 2 {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            col.title = title
            col.width = width
            keyTable.addTableColumn(col)
        }
        keyTable.rowHeight = 24
        keyTable.dataSource = self
        keyTable.delegate = self
        keyTable.style = .plain
        keyTable.selectionHighlightStyle = .none
        keyTable.usesAlternatingRowBackgroundColors = true
        let scroll = NSScrollView()
        scroll.documentView = keyTable
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let hint = note("Normal-mode keys can be changed here: type the sequences separated by spaces and press Enter. "
            + "Notation: j, gg, G, <C-d>, <Space>, <C-Tab>. An empty field unbinds the action. "
            + "The Cmd shortcuts at the end are fixed.")
        let reset = button("Reset all keys to defaults") { [weak self] in
            Config.set("keys", [String: String]())
            self?.onChange()
            self?.loadKeyRows()
        }
        keySearch.placeholderString = "Search actions or keys"
        keySearch.delegate = self
        let stack = NSStackView(views: [keySearch, scroll, hint, reset])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        let box = NSView()
        box.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: box.topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -14),
            keySearch.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 280)
        ])
        loadKeyRows()
        return box
    }

    @objc private func keyEdited(_ sender: NSTextField) {
        let row = keyTable.row(for: sender)
        guard row >= 0, row < keyRows.count, let action = keyRows[row].action else { return }
        let seqs = sender.stringValue.split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init)
        Config.bind(action, to: seqs)
        onChange()
        // A sequence taken from another action changes that row too.
        DispatchQueue.main.async { [weak self] in self?.loadKeyRows() }
    }

    private func keyCell(_ column: NSTableColumn?, _ row: Int) -> NSView? {
        let r = keyRows[row]
        let cell = NSTableCellView()
        let field: NSTextField
        if column?.identifier.rawValue == "a" {
            field = NSTextField(labelWithString: r.title)
            if r.action == nil { field.textColor = .secondaryLabelColor }
        } else if r.action == nil {
            field = NSTextField(labelWithString: r.keys)
            field.textColor = .secondaryLabelColor
            field.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        } else {
            field = NSTextField(string: r.keys)
            field.isBordered = false
            field.drawsBackground = false
            field.focusRingType = .none
            field.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
            field.placeholderString = "not bound"
            field.target = self
            field.action = #selector(keyEdited(_:))
        }
        field.lineBreakMode = .byTruncatingTail
        field.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(field)
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
            field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
            field.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    // MARK: style page

    private func style(_ c: Config) -> NSView {
        allThemes = Theme.names()

        themeSource.removeAllItems()
        themeSource.addItems(withTitles: ["Theme picked below", "Same theme as Ghostty", "Random at every start"])
        _ = on(themeSource) { [weak self] p in
            guard let self else { return }
            switch p.indexOfSelectedItem {
            case 1: self.set("theme", "ghostty")
            case 2: self.set("theme", "random")
            default: self.set("theme", Theme.resolve(Config.load().0.theme))
            }
            self.syncTheme()
        }

        let search = NSSearchField()
        search.placeholderString = "Filter \(allThemes.count) themes"
        search.delegate = self

        if themeTable.tableColumns.isEmpty {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("t"))
            col.resizingMask = .autoresizingMask
            themeTable.addTableColumn(col)
        }
        themeTable.headerView = nil
        themeTable.rowHeight = 22
        themeTable.dataSource = self
        themeTable.delegate = self
        themeTable.style = .plain
        let scroll = NSScrollView()
        scroll.documentView = themeTable
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        let dark = button("Use for dark mode") { [weak self] in self?.setSide(dark: true) }
        let light = button("Use for light mode") { [weak self] in self?.setSide(dark: false) }
        let sides = NSStackView(views: [dark, light, themeLabel])
        sides.spacing = 8
        themeLabel.font = NSFont.systemFont(ofSize: 11)
        themeLabel.textColor = .secondaryLabelColor
        themeLabel.lineBreakMode = .byTruncatingTail
        themeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let family = text(c.fontFamily, width: 220) { [weak self] v in self?.set("fontFamily", v) }
        family.placeholderString = "System font"
        let ghosttyFont = button("Use Ghostty font") { [weak self] in
            family.stringValue = "ghostty"
            self?.set("fontFamily", "ghostty")
        }
        let fontRow = NSStackView(views: [family, ghosttyFont])
        fontRow.spacing = 8
        let lower = NSGridView(views: [
            [NSTextField(labelWithString: "Sidebar font:"), fontRow],
            [NSTextField(labelWithString: "Font size:"),
             slider(c.fontSize, 10, 18, format: { String(format: "%.1f pt", $0) }) { [weak self] v in
                 self?.set("fontSize", (v * 2).rounded() / 2)
             }],
            [NSTextField(labelWithString: "Opacity:"),
             slider(c.opacity * 100, 40, 100, format: { "\(Int($0)) %" }) { [weak self] v in
                 self?.set("opacity", (v).rounded() / 100)
             }]
        ])
        lower.column(at: 0).xPlacement = .trailing
        lower.rowAlignment = .firstBaseline
        lower.rowSpacing = 8

        let stack = NSStackView(views: [themeSource, search, scroll, sides, lower])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        let box = NSView()
        box.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: box.topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -14),
            search.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 200)
        ])
        filter("")
        syncTheme()
        return box
    }

    /// Updates the source popup, the label and the selected row from config.json.
    private func syncTheme() {
        let spec = Config.load().0.theme
        let lower = spec.lowercased()
        themeSource.selectItem(at: lower == "ghostty" ? 1 : (lower == "random" ? 2 : 0))
        let name = Theme.resolve(spec)
        themeLabel.stringValue = Theme.pair(spec).map { "light: \($0.light)   dark: \($0.dark)" } ?? name
        selecting = true
        if let row = themes.firstIndex(of: name) {
            themeTable.selectRowIndexes([row], byExtendingSelection: false)
            themeTable.scrollRowToVisible(row)
        } else {
            themeTable.deselectAll(nil)
        }
        selecting = false
    }

    private func setSide(dark: Bool) {
        let row = themeTable.selectedRow
        guard row >= 0, row < themes.count else { return }
        let spec = Config.load().0.theme
        let current = Theme.resolve(spec)
        var p = Theme.pair(spec) ?? (light: current, dark: current)
        if dark { p.dark = themes[row] } else { p.light = themes[row] }
        set("theme", "light:\(p.light),dark:\(p.dark)")
        syncTheme()
    }

    private func filter(_ text: String) {
        let tokens = text.lowercased().split(separator: " ")
        if tokens.isEmpty {
            let fav = Settings.favourites.filter { allThemes.contains($0) }
            themes = fav + allThemes.filter { !fav.contains($0) }
        } else {
            themes = allThemes.filter { name in tokens.allSatisfy { name.lowercased().contains($0) } }
        }
        selecting = true
        themeTable.reloadData()
        selecting = false
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSSearchField else { return }
        if field === keySearch { filterKeys(); return }
        filter(field.stringValue)
        syncTheme()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { tableView === keyTable ? keyRows.count : themes.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === keyTable { return keyCell(tableColumn, row) }
        let name = themes[row]
        let cell = NSTableCellView()
        let label = NSTextField(labelWithString: name)
        label.lineBreakMode = .byTruncatingTail
        let swatch = SwatchView()
        swatch.colors = Theme.load(name).0.swatch
        for v in [label, swatch] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(v)
        }
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: swatch.leadingAnchor, constant: -8),
            swatch.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
            swatch.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            swatch.widthAnchor.constraint(equalToConstant: 8 * 18),
            swatch.heightAnchor.constraint(equalToConstant: 14)
        ])
        return cell
    }

    /// Moving through the list applies the theme at once, as a live preview.
    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = themeTable.selectedRow
        guard notification.object as? NSTableView === themeTable, !selecting, row >= 0, row < themes.count else { return }
        set("theme", themes[row])
        themeSource.selectItem(at: 0)
        themeLabel.stringValue = themes[row]
    }
}

/// Row of colour blocks: background, foreground, palette 1 to 6.
private final class SwatchView: NSView {
    var colors: [NSColor] = []

    override func draw(_ dirtyRect: NSRect) {
        guard !colors.isEmpty else { return }
        let w = bounds.width / 8
        for (i, c) in colors.prefix(8).enumerated() {
            c.setFill()
            NSRect(x: CGFloat(i) * w, y: 0, width: w, height: bounds.height).fill()
        }
        NSColor.separatorColor.setStroke()
        NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5)).stroke()
    }
}
