import AppKit
import UniformTypeIdentifiers

/// Settings window (Cmd+,). Every control writes one key of config.json and reloads the config,
/// so changes apply at once and the file stays the single source of truth.
/// The settings window closes on Esc and on x, like a tab. While a text field is being edited
/// the field gets the keys: x is typed, and the first Esc only ends the edit.
/// Top-down document view for a scrolling settings page, so a page starts at its top.
private final class SettingsPageView: NSView {
    override var isFlipped: Bool { true }
}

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
    /// Actions with a default key that is new (Novelty); their row carries a "NEW" mark.
    var newActions: Set<String> = []
    private var allKeyRows: [KeyRow] = []
    private let keySearch = NSSearchField()
    /// Search over all pages: rows that do not match are dimmed, the first page with a match is shown.
    private let settingSearch = NSSearchField()
    private let searchHint = NSTextField(labelWithString: "")
    /// One setting each: the page it is on, its text in lower case, and the views that show it.
    private var settingRows: [(page: String, text: String, views: [NSView])] = []
    private var buildingPage = ""
    private var foundPages: [String] = []

    private let commandTable = NSTableView()
    private var commandRows: [CommandRow] = []
    private var allCommandRows: [CommandRow] = []
    private let commandSearch = NSSearchField()

    /// One command with all names that do the same, what it does, and whether it is the user's own.
    private struct CommandRow {
        var names: String
        var does: String
        var own: Bool
    }

    /// What can follow a command that takes words.
    private static let commandArguments: [String: String] = [
        "open": "address or search", "openNewTab": "address or search", "jiraSearch": "text, @me, @name",
        "confluenceSearch": "text", "miracleSearch": "text, @me, @name", "bookmark": "keywords", "bookmarks": "text", "filterTabs": "words, many, open, done",
        "closeDuplicates": "ws", "workspace": "name or number", "renameWorkspace": "name", "moveToWorkspace": "name",
        "moveAllToWorkspace": "name", "clearCache": "all, cookies", "extensionPopup": "extension name"
    ]

    private struct KeyRow {
        var action: String?      // nil: fixed shortcut, shown read-only
        var title: String
        var keys: String
    }

    private static let actionTitles: [String: String] = [
        "scrollDown": "Scroll down", "scrollUp": "Scroll up", "scrollHalfDown": "Scroll half a page down",
        "scrollHalfUp": "Scroll half a page up", "scrollTop": "Scroll to top", "scrollBottom": "Scroll to bottom",
        "back": "Back", "forward": "Forward", "reload": "Reload", "hardReload": "Reload without the cache (the page is loaded anew from the site)", "nextTab": "Next tab", "prevTab": "Previous tab",
        "nextProject": "Next project", "prevProject": "Previous project", "closeTab": "Close tab",
        "blankTab": "New empty tab", "restoreTab": "Reopen closed tab", "moveTabUp": "Move tab up in its group", "moveTabDown": "Move tab down in its group", "open": "Open in this tab", "openNewTab": "Open in new tab",
        "editUrl": "Edit URL", "tabSearch": "Search tabs", "hints": "Link hints", "hintsNewTab": "Link hints, new tab",
        "hintsCopy": "Link hints, copy the link's address", "lastTab": "Tab used before this one",
        "urlUp": "One level up in the address", "urlRoot": "Start page of the site",
        "nextPage": "Follow the page's \"next\" link", "prevPage": "Follow the page's \"previous\" link",
        "focusInput": "Focus the first text field", "visualMode": "Visual mode: select text by keyboard",
        "setMark": "Set a mark (then a letter)", "jumpMark": "Jump to a mark (then a letter)",
        "insertMode": "Insert mode", "copyUrl": "Copy URL", "reloadConfig": "Reload config", "defaultBrowser": "Make Lean the default browser",
        "toggleSidebar": "Show or hide sidebar", "overview": "Overview of all tabs, by group or by issue status", "notes": "Notepad", "closedTabs": "Recently closed tabs", "tabMemory": "Live tabs by memory (:mem)", "mediaTabs": "Tabs with audio or video: start or stop one, or go to it", "bookmark": "Bookmark this page (:bm keywords)", "bookmarks": "Open a bookmark (:bo text)", "removeBookmark": "Remove the bookmark of this page", "filterTabs": "Filter the tabs in the sidebar (:filter text)", "adblockSite": "Ads on this site, on or off", "clearCache": "Clear this site's cache and reload", "zoomIn": "Zoom this site in", "zoomOut": "Zoom this site out", "zoomReset": "Zoom of this site back to 100 %", "downloads": "Downloads", "messages": "Past messages of the status line", "save": "Save what the tab shows", "toggleGroup": "Fold or unfold group", "moveGroupUp": "Move group up in the sidebar", "moveGroupDown": "Move group down in the sidebar", "resetGroupOrder": "Groups back in their usual order", "foldAll": "Fold all groups",
        "unfoldAll": "Unfold all groups", "pasteOpen": "Open clipboard", "pasteOpenNewTab": "Open clipboard in new tab",
        "find": "Find in page", "findNext": "Find next", "findPrev": "Find previous", "settings": "Settings", "showKeys": "Show keys",
        "togglePaint": "Paint pages in theme colours", "randomTheme": "Random theme",
        "extensionPopup": "Open the extension's popup (Proton Pass)",
        "passbolt": "Look up the site in Passbolt (other browser)",
        "splitRight": "Split: new pane to the right", "splitDown": "Split: new pane below",
        "paneLeft": "Focus pane to the left", "paneRight": "Focus pane to the right", "paneUp": "Focus pane above",
        "paneDown": "Focus pane below", "paneNext": "Focus next pane", "closePane": "Close pane (tab stays open)",
        "closeOtherPanes": "Close all other panes",
        "workspace": "Workspace: switch to it or make it (:ws name)",
        "nextWorkspace": "Next workspace (2gw: the second)", "prevWorkspace": "Previous workspace",
        "renameWorkspace": "Rename the workspace (:wsrename name)",
        "hideWorkspace": "Keep the workspace out of the tab search, or show it again",
        "closeWorkspace": "Close the workspace (its tabs move to the one before)",
        "moveToWorkspace": "Move the tab to a workspace (:wsmove name)",
        "moveAllToWorkspace": "Move all tabs to a workspace and close this one (:wsmoveall name)",
        "devTools": "Developer tools", "devConsole": "JavaScript console", "restartTab": "Restart tab (kills a stuck page)",
        "command": "Command line (:q, :tabnew ...)", "quit": "Quit Lean", "saveSession": "Save the session now",
        "jiraSearch": "Search issues in Jira", "refreshJira": "Update the status of all Jira and MirACLe tabs", "confluenceSearch": "Search pages in Confluence", "miracleSearch": "Search tickets and pages in MirACLe", "closeDuplicates": "Close tabs that show the same page twice", "playPause": "Pause or resume what is playing", "playPauseHere": "Play or pause the video on this page (the tab search where there is none)", "fullscreenVideo": "Show the video of this page in fullscreen, or leave fullscreen", "goToPlaying": "Go to the tab that is playing",
        "kittens": "Kittens, for 5 seconds"
    ]
    private static let fixedKeys: [(String, String)] = [
        ("New tab", "Cmd+T"), ("Edit URL", "Cmd+L"), ("Search tabs", "Cmd+K"), ("Close tab", "Cmd+W"),
        ("Reload", "Cmd+R"), ("Find, next, previous", "Cmd+F  Cmd+G  Cmd+Shift+G"),
        ("Show or hide sidebar", "Cmd+Shift+S"), ("Settings, config file", "Cmd+,  Cmd+Opt+,"),
        ("Extension popup", "Cmd+Shift+L"),
        ("Developer tools, console, restart tab", "Cmd+Opt+I  Cmd+Opt+C  Cmd+Shift+R"),
        ("Reopen closed tab", "Cmd+Shift+T"),
        ("Look up in Passbolt", "Cmd+Shift+P"),
        ("Split right, split down", "Cmd+D  Cmd+Shift+D"),
        ("Focus pane left, right, up, down", "Cmd+Opt+Arrows"),
        ("Close pane", "Cmd+Opt+W"),
        ("Leave insert mode, close overlay", "Esc"),
        ("Repeat a key with a count", "5j  3J  2x  2H"),
        ("Marks: this page, any page, before the last jump", "ma 'a   mA 'A   ''"),
        ("Visual mode: extend the selection", "h l  w e b  j k  0 $  { }  gg G"),
        ("Visual mode: swap ends, copy, leave", "o  y  Esc"),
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
        // The colour panel of a frame colour field belongs to the settings; it goes with them.
        if NSColorPanel.sharedColorPanelExists { NSColorPanel.shared.close() }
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

    /// Colour well for the frame of one mark, with a button that goes back to the mark's own colour.
    private func frameColorRow(_ env: Environment, _ c: Config) -> NSView {
        let well = NSColorWell()
        well.color = NSColor(hex: c.frameColor(of: env)) ?? NSColor(hex: env.color) ?? .systemRed
        well.widthAnchor.constraint(equalToConstant: 44).isActive = true
        well.heightAnchor.constraint(equalToConstant: 24).isActive = true
        func write(_ hex: String?) {
            var all = Config.load().0.frameColors.filter { $0.key.caseInsensitiveCompare(env.name) != .orderedSame }
            if let hex { all[env.name] = hex }
            set("frameColors", all)
        }
        _ = on(well) { [weak self] w in
            // The colour panel reports every step of a drag; write once it rests.
            self?.colorTimer?.invalidate()
            let hex = w.color.hex
            self?.colorTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: false) { _ in write(hex) }
        }
        let reset = button("Same as the mark") { [weak self] in
            self?.colorTimer?.invalidate()
            well.color = NSColor(hex: env.color) ?? well.color
            write(nil)
        }
        let row = NSStackView(views: [well, reset])
        row.spacing = 8
        return row
    }
    private var colorTimer: Timer?

    private func button(_ title: String, _ action: @escaping () -> Void) -> NSButton {
        let b = NSButton(title: title, target: nil, action: nil)
        b.bezelStyle = .rounded
        return on(b) { _ in action() }
    }

    /// Picks an app with a Safari web extension (or the .appex) and adds it to `extensions`.
    private func addExtension(_ current: [String]) {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application, .applicationExtension]
        panel.treatsFilePackagesAsDirectories = false
        panel.message = "Choose an app that comes with a Safari extension"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let alert = NSAlert()
        if #available(macOS 15.4, *), ExtensionHost.appex(at: url.path) != nil {
            if !current.contains(url.path) { set("extensions", current + [url.path]) }
            alert.messageText = "Added \(url.deletingPathExtension().lastPathComponent)"
            alert.informativeText = "It is loaded at the next start of Lean, with access to every website, as in Safari with \"Allow on every website\". Quit and reopen Lean now."
        } else {
            alert.messageText = "No Safari extension found"
            alert.informativeText = "\(url.lastPathComponent) contains no Safari web extension, or this Mac is older than macOS 15.4."
        }
        alert.runModal()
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
        // For the search: a row with a label, a checkbox or a button starts a setting; a note
        // under it belongs to it.
        for (i, row) in rows.enumerated() {
            let views = [grid.cell(atColumnIndex: 0, rowIndex: i).contentView, row.1].compactMap { $0 }
            let isNote = row.0.isEmpty && (row.1 as? NSTextField).map { !$0.isEditable } == true
            if isNote, !settingRows.isEmpty, settingRows[settingRows.count - 1].page == buildingPage {
                settingRows[settingRows.count - 1].text += " " + words(in: views)
                settingRows[settingRows.count - 1].views += views
            } else {
                settingRows.append((buildingPage, words(in: views), views))
            }
        }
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

    /// Every text a view shows (labels, titles, menu entries), in lower case.
    private func words(in views: [NSView]) -> String {
        var out: [String] = []
        func collect(_ v: NSView) {
            if let p = v as? NSPopUpButton { out += p.itemTitles }
            else if let b = v as? NSButton { out.append(b.title) }
            else if let t = v as? NSTextField, !t.isEditable { out.append(t.stringValue) }
            v.subviews.forEach(collect)
        }
        views.forEach(collect)
        return out.joined(separator: " ").lowercased()
    }

    /// Dims what does not match the search and shows the first page that has a match.
    private func searchSettings() {
        let tokens = settingSearch.stringValue.lowercased().split(separator: " ").map(String.init)
        foundPages = []
        for row in settingRows {
            let hit = tokens.allSatisfy { row.text.contains($0) }
            for v in row.views { v.alphaValue = hit ? 1 : 0.25 }
            if hit, !tokens.isEmpty, !foundPages.contains(row.page) { foundPages.append(row.page) }
        }
        searchHint.stringValue = tokens.isEmpty ? "" : foundPages.isEmpty ? "nothing found" : "on: " + foundPages.joined(separator: ", ")
        if let pages, let first = foundPages.first, !foundPages.contains(pages.selectedTabViewItem?.label ?? ""),
           let item = pages.tabViewItems.first(where: { $0.label == first }) {
            pages.selectTabViewItem(item)
        }
        // The first match on the page on screen is scrolled into view.
        if !tokens.isEmpty, let page = pages?.selectedTabViewItem?.label,
           let row = settingRows.first(where: { $0.page == page && tokens.allSatisfy($0.text.contains) }),
           let v = row.views.first {
            v.scrollToVisible(v.bounds.insetBy(dx: 0, dy: -30))
        }
    }

    /// A settings page in a scroll view: it scrolls when the window is lower than the page.
    private func scrollable(_ page: NSView) -> NSView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        let doc = SettingsPageView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        page.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(page)
        scroll.documentView = doc
        let clip = scroll.contentView
        // As high as the page needs, and at least as high as the window shows; no higher.
        let fit = doc.heightAnchor.constraint(equalTo: clip.heightAnchor)
        fit.priority = .defaultLow
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: doc.topAnchor),
            page.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            page.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
            doc.topAnchor.constraint(equalTo: clip.topAnchor),
            doc.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            doc.widthAnchor.constraint(equalTo: clip.widthAnchor),
            doc.heightAnchor.constraint(greaterThanOrEqualTo: clip.heightAnchor),
            fit
        ])
        return scroll
    }

    /// Return in the search field: the next page that has a match.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        guard control === settingSearch, sel == #selector(NSResponder.insertNewline(_:)), let pages, !foundPages.isEmpty else { return false }
        let at = foundPages.firstIndex(of: pages.selectedTabViewItem?.label ?? "") ?? -1
        let next = foundPages[(at + 1) % foundPages.count]
        if let item = pages.tabViewItems.first(where: { $0.label == next }) { pages.selectTabViewItem(item) }
        return true
    }


    // MARK: window

    private func build() {
        let (c, _) = Config.load()
        // Never taller than the screen: the pages scroll instead.
        let room = (NSScreen.main?.visibleFrame.height ?? 800) - 40
        let w = SettingsWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: min(596, room)),
                         styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.contentMinSize = NSSize(width: 560, height: 320)
        w.title = "Lean Settings — \(Config.version)"
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.center()

        w.search = { [weak self, weak w] in
            guard let self else { return false }
            let page = self.pages?.selectedTabViewItem?.label
            let field = page == "Keys" ? self.keySearch : page == "Commands" ? self.commandSearch : self.settingSearch
            return w?.makeFirstResponder(field) ?? false
        }
        let tabs = NSTabView()
        pages = tabs
        settingRows = []
        let makers: [(String, () -> NSView)] = [
            ("General", { self.general(c) }), ("Tabs", { self.tabsPage(c) }), ("Style", { self.style(c) }),
            ("Keys", { self.keysPage() }), ("Commands", { self.commandsPage(c) }), ("Odd", { self.odd(c) })
        ]
        for (title, make) in makers {
            buildingPage = title
            let item = NSTabViewItem()
            item.label = title
            // The Keys page scrolls its own table; the others scroll as a whole.
            item.view = title == "Keys" || title == "Commands" ? make() : scrollable(make())
            tabs.addTabViewItem(item)
        }
        settingRows.append(("Keys", "keys shortcuts bindings key sequence", []))
        settingRows.append(("Commands", "commands colon command line ex", []))
        settingSearch.stringValue = ""
        settingSearch.placeholderString = "Search settings"
        settingSearch.delegate = self
        settingSearch.translatesAutoresizingMaskIntoConstraints = false
        searchHint.stringValue = ""
        searchHint.font = NSFont.systemFont(ofSize: 11)
        searchHint.textColor = .secondaryLabelColor
        searchHint.translatesAutoresizingMaskIntoConstraints = false
        tabs.translatesAutoresizingMaskIntoConstraints = false
        let content = w.contentView!
        content.addSubview(tabs)
        content.addSubview(settingSearch)
        content.addSubview(searchHint)
        NSLayoutConstraint.activate([
            settingSearch.topAnchor.constraint(equalTo: content.topAnchor, constant: 10),
            settingSearch.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            settingSearch.widthAnchor.constraint(equalToConstant: 240),
            searchHint.leadingAnchor.constraint(equalTo: settingSearch.trailingAnchor, constant: 10),
            searchHint.centerYAnchor.constraint(equalTo: settingSearch.centerYAnchor),
            searchHint.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -16),
            tabs.topAnchor.constraint(equalTo: settingSearch.bottomAnchor, constant: 8),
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
            ("", check("Sharp Google Docs", c.sharpGoogleDocs) { [weak self] v in self?.set("sharpGoogleDocs", v) }),
            ("", note("Google Docs draws documents at half the resolution for WebKit browsers. Lean tells docs.google.com it is Chrome, there only, so they are drawn sharp. Applies to pages loaded after the change.")),
            ("Ad blocking", check("Block ads and trackers", c.adblock) { [weak self] v in self?.set("adblock", v) }),
            ("", note("EasyList and EasyPrivacy, downloaded once a week from easylist.to and applied by WebKit itself. ga turns it off and on for the current site\(c.adblockAllow.isEmpty ? "" : " (off now on " + c.adblockAllow.joined(separator: ", ") + ")").")),
            ("", check("Skip YouTube's video ads", c.adblockYouTube) { [weak self] v in self?.set("adblockYouTube", v) }),
            ("", note("YouTube sends its ads from the same servers as its videos, so they cannot be blocked. Lean mutes an ad, jumps to its end and presses Skip; it may show for a moment. Applies to pages loaded after the change.")),
            ("Extensions", note(c.extensions.isEmpty
                ? "None. Safari web extensions run in Lean (macOS 15.4 and later), such as Proton Pass from the app \"Proton Pass for Safari\". gl or Cmd+Shift+L opens the popup."
                : c.extensions.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
                  + ". gl or Cmd+Shift+L opens the popup. Remove one in config.json; changes apply at the next start.")),
            ("", button("Add Safari extension…") { [weak self] in self?.addExtension(c.extensions) }),
            ("Extensions off on", text(c.extensionsOff.joined(separator: ", ")) { [weak self] v in
                self?.set("extensionsOff", v.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
            }),
            ("", note("Where extensions get no access, so Proton Pass shows nothing there, separated by commas: projects (every project), a project's name, a mark such as TEST or LOCAL, or a domain. Applies to pages loaded from then on.")),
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
            ("Keep alive", text(c.keepAlive.joined(separator: ", ")) { [weak self] v in
                self?.set("keepAlive", v.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
            }),
            ("", note("Sites whose tabs are never suspended, separated by commas, such as youtube.com, web.whatsapp.com. They do not count towards the live tabs. Write the host the site really runs on, as the address bar shows it: Gmail is mail.google.com, not gmail.com.")),
            ("Insert by hand", text(c.insertByHand.joined(separator: ", ")) { [weak self] v in
                self?.set("insertByHand", v.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
            }),
            ("", note("Sites where a text field does not switch to insert mode, such as spreadsheets that keep the keyboard in a hidden field. Press i to type there, Esc for your keys; in normal mode no key that types or deletes reaches the page. Entries with a slash match a part of the address.")),
            ("", check("Do not open the same page twice", c.noDuplicates) { [weak self] v in self?.set("noDuplicates", v) }),
            ("", check("List bookmarks in the tab search", c.bookmarksInSearch) { [weak self] v in self?.set("bookmarksInSearch", v) }),
            ("", note(":bm keywords saves the page, :bo text opens a bookmark, :bmdel removes it. Without this box, bookmarks show only with :bo or after b and a space in the tab search.")),
            ("", note("Opening a Jira issue or an address that is open already shows its tab. Opening it again right away makes the second tab. Tabs that show a page twice have a ⧉ in the sidebar; :dedupe closes the extra ones, :dedupe ws over all workspaces.")),
            ("Only once", text(c.singleTab.joined(separator: ", ")) { [weak self] v in
                self?.set("singleTab", v.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
            }),
            ("", check("Open these sites in one tab only", c.singleTabOn) { [weak self] v in self?.set("singleTabOn", v) }),
            ("", note("Sites separated by commas, such as web.whatsapp.com. Opening one that is open already shows its tab instead of making a second one.")),
            ("", check("Videos go on where they were after a reload or restart", c.resumeMedia) { [weak self] v in
                self?.set("resumeMedia", v)
            }),
            ("Closed tabs kept", slider(Double(c.closedTabs), 0, 200, format: { $0 < 1 ? "none" : "\(Int($0))" }) { [weak self] v in
                self?.set("closedTabs", Int(v.rounded()))
            }),
            ("", note("X opens the tab closed last again, gx or :closed lists them all. They are kept over a restart.")),
            ("Sidebar width", slider(Double(c.sidebarWidth), 150, 500, format: { "\(Int($0)) pt" }) { [weak self] v in
                self?.set("sidebarWidth", Int(v))
            }),
            ("Jira host", text(c.jiraHost) { [weak self] v in self?.set("jiraHost", v) }),
            ("", check("Tab search finds issues in Jira after the prefix j", c.jiraSearch) { [weak self] v in self?.set("jiraSearch", v) }),
            ("", note("Type j and a space, then a key or words (j checkout); @me or @name in front finds only that person's issues (j @me checkout, j @\"Anna Huber\"). Only what follows the prefix is sent to Jira, with your sign-in there; the issues are listed under the tabs.")),
            ("Confluence host", text(c.confluenceHost) { [weak self] v in self?.set("confluenceHost", v) }),
            ("", check("Tab search finds pages in Confluence after the prefix c", c.confluenceSearch) { [weak self] v in self?.set("confluenceSearch", v) }),
            ("", note("Type c and a space, then words (c release plan). Only what follows the prefix is sent to Confluence, with your sign-in there. With a Jira host at atlassian.net the host can stay empty: its wiki is used.")),
            ("MirACLe host", text(c.miracleHost) { [weak self] v in self?.set("miracleHost", v) }),
            ("", check("Tab search finds tickets and pages in MirACLe after the prefix m", c.miracleSearch) { [weak self] v in self?.set("miracleSearch", v) }),
            ("", note("Type m and a space, then a key or words (m checkout); @me or @name in front finds only that person's tickets (m @me offen). Only what follows the prefix is sent to MirACLe, with your sign-in there. Ticket tabs show their status like Jira issues.")),
            ("", check("Suspended tabs keep their issue status", c.jiraStatusWhenSuspended) { [weak self] v in
                self?.set("jiraStatusWhenSuspended", v)
            }),
            ("", note("The status is the one from when the tab was last loaded; it refreshes when you open the tab.")),
            ("", check("Jira issues and MirACLe tickets go into their project's group (WEB-214 into WEB)", c.groupIssuesByProject) { [weak self] v in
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

    // MARK: commands page

    /// The commands of the config, defaults and own ones: one row per thing they do, with every
    /// name for it, sorted by the first name.
    private func loadCommandRows(_ c: Config) {
        var names: [String: [String]] = [:]
        for (name, spec) in c.commands { names[spec, default: []].append(name) }
        allCommandRows = names.map { spec, list in
            let sorted = list.sorted { ($0.count, $0) < ($1.count, $1) }
            var does = spec
            if let (action, fixed) = Config.commandAction(spec) {
                does = Settings.actionTitles[action.rawValue] ?? action.rawValue
                if !fixed.isEmpty { does += ": " + fixed }
                else if let words = Settings.commandArguments[action.rawValue] { does += "  [" + words + "]" }
            }
            let own = sorted.contains { Config.defaultCommands[$0] != spec }
            return CommandRow(names: sorted.map { ":" + $0 }.joined(separator: " "), does: does, own: own)
        }.sorted { $0.names < $1.names }
        filterCommands()
    }

    /// Every word has to match a name (with or without the colon) or what the command does.
    private func filterCommands() {
        let tokens = commandSearch.stringValue.lowercased().split(separator: " ")
            .map { $0.hasPrefix(":") ? String($0.dropFirst()) : String($0) }.filter { !$0.isEmpty }
        commandRows = tokens.isEmpty ? allCommandRows : allCommandRows.filter { r in
            let text = (r.names + " " + r.does).lowercased()
            return tokens.allSatisfy { text.contains($0) }
        }
        commandTable.reloadData()
    }

    private func commandsPage(_ c: Config) -> NSView {
        commandSearch.stringValue = ""
        for (id, title, width) in [("n", "Command", 230.0), ("d", "Does", 320.0)] where commandTable.tableColumns.count < 2 {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            col.title = title
            col.width = width
            commandTable.addTableColumn(col)
        }
        commandTable.rowHeight = 24
        commandTable.dataSource = self
        commandTable.delegate = self
        commandTable.style = .plain
        commandTable.selectionHighlightStyle = .none
        commandTable.usesAlternatingRowBackgroundColors = true
        let scroll = NSScrollView()
        scroll.documentView = commandTable
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let hint = note("Type : in normal mode, then the command; words in brackets can follow it. Every action also works "
            + "under its own name (:foldAll). Own commands go into \"commands\" in the config file (Cmd+Opt+,); "
            + "their rows are in the accent colour.")
        commandSearch.placeholderString = "Search commands"
        commandSearch.delegate = self
        let stack = NSStackView(views: [commandSearch, scroll, hint])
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
            commandSearch.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 280)
        ])
        loadCommandRows(c)
        return box
    }

    private func commandCell(_ column: NSTableColumn?, _ row: Int) -> NSView? {
        let r = commandRows[row]
        let cell = NSTableCellView()
        let names = column?.identifier.rawValue == "n"
        let field = NSTextField(labelWithString: names ? r.names : r.does)
        if names { field.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular) }
        if r.own { field.textColor = .controlAccentColor }
        field.toolTip = names ? r.names : r.does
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
            if let a = r.action, newActions.contains(a) {
                let text = NSMutableAttributedString(string: r.title + "  ")
                text.append(NSAttributedString(string: "NEW", attributes: [
                    .font: NSFont.systemFont(ofSize: 9, weight: .bold), .foregroundColor: NSColor.controlAccentColor,
                    .baselineOffset: 1]))
                field.attributedStringValue = text
            }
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
        var lowerRows: [[NSView]] = [
            [NSTextField(labelWithString: "Sidebar font:"), fontRow],
            [NSTextField(labelWithString: "Font size:"),
             slider(c.fontSize, 10, 18, format: { String(format: "%.1f pt", $0) }) { [weak self] v in
                 self?.set("fontSize", (v * 2).rounded() / 2)
             }],
            [NSTextField(labelWithString: "Opacity:"),
             slider(c.opacity * 100, 40, 100, format: { "\(Int($0)) %" }) { [weak self] v in
                 self?.set("opacity", (v).rounded() / 100)
             }],
            [NSTextField(labelWithString: "Frame on test and production pages:"),
             slider(Double(c.frameWidth), 0, 12, format: { $0 < 1 ? "off" : "\(Int($0)) pt" }) { [weak self] v in
                 self?.set("frameWidth", Int(v.rounded()))
             }]
        ]
        // One colour per mark that frames its pages (TEST, PROD, or what the config defines).
        for env in c.environments where env.framesPage {
            lowerRows.append([NSTextField(labelWithString: "Frame colour for \(env.name):"), frameColorRow(env, c)])
        }
        let lower = NSGridView(views: lowerRows)
        lower.column(at: 0).xPlacement = .trailing
        lower.rowAlignment = .firstBaseline
        lower.rowSpacing = 8

        // For the settings search: the theme part as one setting, each row below as its own.
        settingRows.append((buildingPage, "theme themes colours colors ghostty random dark light appearance " + words(in: [themeSource, sides]),
                            [themeSource, search, scroll, sides]))
        for r in 0..<lower.numberOfRows {
            let views = (0..<lower.numberOfColumns).compactMap { lower.cell(atColumnIndex: $0, rowIndex: r).contentView }
            settingRows.append((buildingPage, words(in: views), views))
        }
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
        if field === commandSearch { filterCommands(); return }
        if field === settingSearch { searchSettings(); return }
        filter(field.stringValue)
        syncTheme()
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        tableView === keyTable ? keyRows.count : tableView === commandTable ? commandRows.count : themes.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === keyTable { return keyCell(tableColumn, row) }
        if tableView === commandTable { return commandCell(tableColumn, row) }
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
