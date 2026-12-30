import Foundation

/// What a settings window lists, whatever toolkit draws it: the names of the actions, the search
/// engines and theme favourites on offer, and how the Keys page and the theme list are filtered.
enum SettingsData {
    static let actionTitles: [String: String] = [
        "scrollDown": "Scroll down", "scrollUp": "Scroll up", "scrollHalfDown": "Scroll half a page down",
        "scrollHalfUp": "Scroll half a page up", "scrollTop": "Scroll to top", "scrollBottom": "Scroll to bottom",
        "back": "Back", "forward": "Forward", "reload": "Reload", "hardReload": "Reload without the cache (the page is loaded anew from the site)", "nextTab": "Next tab", "prevTab": "Previous tab",
        "nextProject": "Next project", "prevProject": "Previous project", "closeTab": "Close tab",
        "restoreTab": "Reopen closed tab", "moveTabUp": "Move tab up in its group", "moveTabDown": "Move tab down in its group",
        "open": "Open in this tab", "openNewTab": "Open in new tab", "blankTab": "New empty tab",
        "editUrl": "Edit URL", "tabSearch": "Search tabs", "hints": "Link hints", "hintsNewTab": "Link hints, new tab",
        "hintsCopy": "Link hints, copy the link's address", "lastTab": "Tab used before this one",
        "urlUp": "One level up in the address", "urlRoot": "Start page of the site",
        "nextPage": "Follow the page's \"next\" link", "prevPage": "Follow the page's \"previous\" link",
        "focusInput": "Focus the first text field", "visualMode": "Visual mode: select text by keyboard",
        "setMark": "Set a mark (then a letter)", "jumpMark": "Jump to a mark (then a letter)",
        "insertMode": "Insert mode", "copyUrl": "Copy URL", "reloadConfig": "Reload config", "defaultBrowser": "Make Lean the default browser",
        "toggleSidebar": "Show or hide sidebar", "overview": "Overview of all tabs, by group or by issue status", "notes": "Notepad", "closedTabs": "Recently closed tabs", "tabMemory": "Live tabs by memory (:mem)", "mediaTabs": "Tabs with audio or video: start or stop one, or go to it", "bookmark": "Bookmark this page (:bm keywords)", "bookmarks": "Open a bookmark (:bo text)", "removeBookmark": "Remove the bookmark of this page", "filterTabs": "Filter the tabs in the sidebar (:filter text)", "adblockSite": "Ads on this site, on or off", "clearCache": "Clear this site's cache and reload", "zoomIn": "Zoom this site in", "zoomOut": "Zoom this site out", "zoomReset": "Zoom of this site back to 100 %", "downloads": "Downloads", "messages": "Past messages of the status line", "save": "Save what the tab shows",
        "toggleGroup": "Fold or unfold group", "moveGroupUp": "Move group up in the sidebar", "moveGroupDown": "Move group down in the sidebar", "resetGroupOrder": "Groups back in their usual order", "foldAll": "Fold all groups",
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

    static let searchEngines: [(name: String, url: String)] = [
        ("DuckDuckGo", "https://duckduckgo.com/?q=%s"),
        ("Google", "https://www.google.com/search?q=%s"),
        ("Kagi", "https://kagi.com/search?q=%s"),
        ("Brave", "https://search.brave.com/search?q=%s"),
        ("Startpage", "https://www.startpage.com/sp/search?query=%s"),
        ("Ecosia", "https://www.ecosia.org/search?q=%s")
    ]

    static let zooms = [0.8, 0.9, 1.0, 1.1, 1.25, 1.5, 1.75, 2.0]
    /// Choices for `autoSuspendMinutes`; 0 is never.
    static let idleMinutes = [0, 5, 15, 30, 60, 120]

    /// Shown on top of the theme list when the filter is empty.
    static let favouriteThemes = [
        "Gruvbox Material Dark", "Gruvbox Dark", "Gruvbox Light", "Catppuccin Mocha", "Catppuccin Macchiato",
        "Catppuccin Frappe", "Catppuccin Latte", "TokyoNight", "TokyoNight Storm", "Nord", "Dracula",
        "Rose Pine", "Rose Pine Moon", "Rose Pine Dawn", "Kanagawa Wave", "Everforest Dark Hard",
        "Solarized Dark Higher Contrast", "Monokai Pro", "One Dark Two", "GitHub Dark", "Ayu Mirage"
    ]

    /// The theme list for what was typed into its filter: favourites first while it is empty.
    static func themes(_ all: [String], filter: String) -> [String] {
        let tokens = filter.lowercased().split(separator: " ")
        if tokens.isEmpty {
            let fav = favouriteThemes.filter { all.contains($0) }
            return fav + all.filter { !fav.contains($0) }
        }
        return all.filter { name in tokens.allSatisfy { name.lowercased().contains($0) } }
    }

    /// One line of the Keys page.
    struct KeyRow {
        /// nil: a fixed shortcut, shown read-only.
        var action: String?
        var title: String
        var keys: String
    }

    /// Every action with the sequences bound to it, then the system's fixed shortcuts.
    static func keyRows(bound: [String: String], fixed: [(String, String)]) -> [KeyRow] {
        var rows = Action.allCases.map { a -> KeyRow in
            let seqs = bound.filter { $0.value == a.rawValue }.keys.sorted { ($0.lowercased(), $0) < ($1.lowercased(), $1) }
            return KeyRow(action: a.rawValue, title: actionTitles[a.rawValue] ?? a.rawValue, keys: seqs.joined(separator: "  "))
        }
        rows += fixed.map { KeyRow(action: nil, title: $0.0, keys: $0.1) }
        return rows
    }

    /// Words match the action's title or name without regard to case; a key sequence matches from its
    /// start and exactly as typed, so "G" finds scrollBottom and "g" the sequences that begin with g.
    static func filter(_ rows: [KeyRow], _ search: String) -> [KeyRow] {
        let tokens = search.split(separator: " ").map(String.init)
        if tokens.isEmpty { return rows }
        return rows.filter { r in
            let text = (r.title + " " + (r.action ?? "")).lowercased()
            let seqs = r.keys.split(separator: " ").map(String.init)
            return tokens.allSatisfy { t in
                // One or two characters, or <C-x> notation, can only be a key; a word would match half the list.
                if t.count <= 2 || t.hasPrefix("<") { return r.action != nil && seqs.contains { $0.hasPrefix(t) } }
                return text.contains(t.lowercased()) || seqs.contains { $0.hasPrefix(t) }
                    || (r.action == nil && r.keys.lowercased().contains(t.lowercased()))
            }
        }
    }
}
