import Foundation

/// One URL rule inside a project. `pattern` is a plain substring tested against the URL.
struct Rule: Codable {
    var pattern: String
    /// Optional fixed label shown in the sidebar instead of the page title prefix.
    var label: String?
    /// Quick-launch entries in the palette. In the config file `url` is one address or a list of them.
    var urls: [String] = []

    init(pattern: String, label: String?, url: String?) {
        self.pattern = pattern
        self.label = label
        self.urls = url.map { [$0] } ?? []
    }

    private enum CodingKeys: String, CodingKey { case pattern, label, url }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pattern = try c.decode(String.self, forKey: .pattern)
        label = try c.decodeIfPresent(String.self, forKey: .label)
        if let list = try? c.decode([String].self, forKey: .url) {
            urls = list
        } else if let one = try c.decodeIfPresent(String.self, forKey: .url) {
            urls = [one]
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(pattern, forKey: .pattern)
        try c.encodeIfPresent(label, forKey: .label)
        if urls.count == 1 { try c.encode(urls[0], forKey: .url) } else if urls.count > 1 { try c.encode(urls, forKey: .url) }
    }
}

/// A kind of system, such as TEST or PROD, recognised by text in the host name and marked in the
/// sidebar and the status line.
struct Environment: Codable {
    var name: String
    var color: String
    /// Pieces of text looked for in the host (with port), lowercased.
    var patterns: [String]
    /// Optional single character. The sidebar and tab search then show it in place of the badge,
    /// which keeps frequent marks such as LOCAL quiet; the status line shows the full badge.
    var symbol: String?
    /// Marks with the same axis exclude each other (first match wins); a tab gets one mark per
    /// axis. Default "where" (LOCAL, TEST, PROD); use another, such as "what", for the platform.
    var axis: String?
    /// Whether pages of this kind get a frame in the mark's colour. Without a value: yes for a
    /// mark on the axis "where" that has no symbol (TEST, PROD), no for the others.
    var frame: Bool?

    var framesPage: Bool { frame ?? ((axis ?? "where") == "where" && (symbol ?? "").isEmpty) }
}

struct Project: Codable {
    var name: String
    var color: String
    var rules: [Rule]
    /// Optional folder for this group's downloads, such as "~/Work/AUA/Downloads".
    var downloads: String?
}

struct Config: Codable {
    var liveTabs: Int = 8
    var sidebarWidth: Int = 270
    /// Width of the notepad at the right edge, in points.
    var noteWidth: Int = 380
    /// File of the notepad; empty for `notes.md` in the config folder. See `NotePanel.path`.
    var noteFile: String = ""
    /// Downloads from a tab in a project group go to a folder named after the group inside the
    /// Downloads folder (or to the group's own `downloads` folder); other tabs to Downloads itself.
    var downloadsByGroup: Bool = true
    var homepage: String = "about:blank"
    var searchUrl: String = "https://duckduckgo.com/?q=%s"
    var jiraHost: String = ""
    /// In the tab search, text after the prefix `j ` is looked up in Jira (`j checkout`, `j @me checkout`,
    /// `j @"Anna Huber"`). Off unless
    /// turned on: what is typed after the prefix is sent to `jiraHost`.
    var jiraSearch: Bool = false
    /// Where Confluence is: a host, with its path where it has one (`wiki.example.com`,
    /// `example.atlassian.net/wiki`). Empty: with a `jiraHost` at atlassian.net, the wiki of that site.
    var confluenceHost: String = ""
    /// In the tab search, text after the prefix `c ` is looked up in Confluence (`c release plan`).
    /// Off unless turned on: what is typed after the prefix is sent to Confluence.
    var confluenceSearch: Bool = false
    /// Where MirACLe is (tickets and pages in one program): `miracle.example.com`. Its tickets then
    /// count as issues like Jira's: status, project group, overview.
    var miracleHost: String = ""
    /// In the tab search, text after the prefix `m ` is looked up in MirACLe, tickets and pages
    /// (`m checkout`, `m @me offen`). Off unless turned on: what is typed after the prefix is sent there.
    var miracleSearch: Bool = false
    var hintChars: String = "asdfghjkl"
    /// Ghostty theme name (file in ~/.config/lean/themes, ~/.config/ghostty/themes, or Ghostty's own),
    /// `light:Name,dark:Name` to follow the macOS appearance, `ghostty` to use the theme of the
    /// Ghostty config, or `random` for a different one at every start.
    var theme: String = "Gruvbox Material Dark"
    /// Font of sidebar and status line; empty means the system font.
    var fontFamily: String = ""
    var fontSize: Double = 12.5
    /// Opacity of the window chrome (sidebar, status line), 0.3 to 1. Below 1 the desktop shows through, blurred.
    var opacity: Double = 1
    /// Width in points of the frame around a page on a test or production system; 0 turns it off.
    var frameWidth: Int = 3
    /// Mark name -> "#rrggbb" for the frame of that mark's pages; a mark without an entry uses its own colour.
    var frameColors: [String: String] = [:]
    /// A longer video goes on where it was after a reload, a restart or a wake from suspension.
    var resumeMedia: Bool = true
    /// How many closed tabs are kept for `restoreTab` (X) and the list `closedTabs` (gx); 0 keeps none.
    var closedTabs: Int = 25
    /// Pixels per `j` / `k`.
    var scrollStep: Int = 70
    var smoothScroll: Bool = false
    /// Zoom factor of pages, 1 = 100 %.
    var pageZoom: Double = 1
    /// Sites whose tabs are never suspended, neither by `liveTabs` nor by `autoSuspendMinutes`:
    /// a domain ("youtube.com", which covers its subdomains) or, with a slash in it, a part of
    /// the address ("example.com/chat").
    var keepAlive: [String] = []
    /// Sites (written like `keepAlive`) where a focused text field does not switch to insert mode:
    /// spreadsheets and editors keep the keyboard in a hidden field all the time, so every key
    /// would go into a cell. WhatsApp puts the cursor into its message box with every chat.
    /// There `i` switches to insert mode, and in normal mode no key that types or deletes reaches
    /// the page.
    var insertByHand: [String] = Config.insertByHandSites
    static let insertByHandSites = [
        "officeapps.live.com", "excel.cloud.microsoft", "word.cloud.microsoft", "powerpoint.cloud.microsoft",
        "/_layouts/15/doc.aspx", "/_layouts/15/doc2.aspx", "sharepoint.com/:x:", "sharepoint.com/:w:",
        "sharepoint.com/:p:", "onedrive.live.com/edit", "docs.google.com/spreadsheets",
        "docs.google.com/document", "docs.google.com/presentation", "web.whatsapp.com",
    ]
    /// Opening a page that is open already shows its tab instead of making a second one. The same
    /// page: the same Jira issue, or the same address (see `Grouping.pageKey`).
    var noDuplicates: Bool = false
    /// Whether the tab search lists the bookmarks below the tabs. Off: only with the prefix `b `
    /// or `:bo`, so no bookmark shows by accident.
    var bookmarksInSearch: Bool = false
    /// Sites that are to be open in one tab only (written like `keepAlive`): opening one again
    /// shows the tab that has it. `singleTabOn` turns the rule off without losing the list.
    var singleTab: [String] = []
    var singleTabOn: Bool = true
    /// Suspends tabs that were not shown for this many minutes; 0 turns it off.
    var autoSuspendMinutes: Int = 0
    /// Repaints pages in the theme colours (crude: overrides the page's own colours).
    var paintPages: Bool = false
    /// Selection and loading bar take the colour of the current tab's project.
    var accentFromProject: Bool = false
    /// Jira issue tabs go into the sidebar group of the project in their key (WEB-214 into WEB).
    var groupIssuesByProject: Bool = true
    /// Inside a sidebar group, list tabs of one kind together: Jira issues, tabs of one system.
    var clusterTabs: Bool = true
    /// Block ads and trackers with EasyList and EasyPrivacy (WebKit's content blocker).
    var adblock: Bool = true
    /// Sites on which nothing is blocked; `adblockSite` (ga) adds and removes the current one.
    var adblockAllow: [String] = []
    /// Skip YouTube's own video ads, which no list can block. Needs `adblock`.
    var adblockYouTube: Bool = true
    /// Google Docs is told the browser is Chrome, so it draws documents sharp instead of at half
    /// the resolution it gives WebKit. The only script in the page's world (see Scripts.googleDocs).
    var sharpGoogleDocs: Bool = true
    /// Block on YouTube too (off): YouTube stops playback when it notices blocked requests, so the
    /// content blocker leaves youtube.com alone and the YouTube script skips its video ads instead.
    var adblockOnYouTube: Bool = false
    /// The sites the content blocker leaves alone: `list` (normally `adblockAllow`), plus YouTube
    /// unless `adblockOnYouTube`.
    func adblockExceptions(_ list: [String]) -> [String] {
        adblockOnYouTube ? list : list + ["youtube.com", "youtube-nocookie.com"]
    }
    /// Whether the YouTube script is to be injected: both settings on and YouTube not in `adblockAllow`.
    var skipsYouTubeAds: Bool {
        adblock && adblockYouTube && !adblockAllow.contains { $0.lowercased().hasSuffix("youtube.com") }
    }
    /// Where extensions get no access, so a password manager shows nothing there: `projects`
    /// (every address that belongs to a project), the name of a project or of a mark from
    /// `environments` (`TEST`, `LOCAL`), a domain, or a part of an address with a slash in it.
    var extensionsOff: [String] = []
    /// Extensions can be inspected with Safari's Develop menu (background page, popup); for debugging.
    var extensionsInspectable: Bool = false
    /// Safari web extensions to load (macOS 15.4 and later): paths to an app that contains one,
    /// such as "/Applications/Proton Pass for Safari.app", or to the .appex itself. Read at start.
    var extensions: [String] = []
    /// Address of the Passbolt web app. The `passbolt` action opens it in another browser, where the
    /// Passbolt extension lives; Lean itself never reads the vault. Empty turns the action off.
    var passboltUrl: String = ""
    /// Application that has the Passbolt extension.
    var passboltApp: String = "Microsoft Edge"
    /// Optional browser profile folder for Chromium browsers, such as "Profile 4".
    var passboltProfile: String = ""
    /// Seconds after returning to Lean until a password copied in the other browser is wiped from the clipboard.
    var clipboardClearSeconds: Int = 30
    /// Suspended Jira tabs keep showing the status they had when last loaded.
    var jiraStatusWhenSuspended: Bool = true
    /// Port of the local MCP server on 127.0.0.1; 0 turns it off. Read at start only.
    var mcpPort: Int = 8719
    var projects: [Project] = []
    /// Checked in order against a tab's host; the first one with a matching pattern marks the tab.
    var environments: [Environment] = [
        Environment(name: "TEST", color: "#d8a657",
                    patterns: ["test.", "-test", "staging", "stage.", "dev.", "-dev", "demo", "acceptance", "sandbox"]),
        Environment(name: "PROD", color: "#ea6962", patterns: []),
        Environment(name: "LOCAL", color: "#7daea3", patterns: ["localhost", "127.0.0.1", "[::1]"], symbol: "⌂")
    ]
    /// Key sequence -> action name. See Action in Keys.swift for the action names.
    var keys: [String: String] = [:]
    /// Command typed after `:` -> action name, optionally followed by an argument for `open` and
    /// `openNewTab`. `%s` in the argument stands for what was typed after the command.
    var commands: [String: String] = [:]

    /// Config directory; LEAN_CONFIG_DIR overrides it (used by the benchmark).
    /// Version of this build, such as "v0.014". Written into Info.plist by `build.sh` from the number
    /// of commits; "+" at the end means the build has uncommitted changes.
    static let version = Bundle.main.object(forInfoDictionaryKey: "LeanVersion") as? String ?? "v0.000"

    static let dir: URL = {
        if let p = ProcessInfo.processInfo.environment["LEAN_CONFIG_DIR"], !p.isEmpty {
            return URL(fileURLWithPath: p, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/lean")
    }()
    static let file = dir.appendingPathComponent("config.json")

    /// Default keys and commands: shared/defaults.json, the same for every port.
    static let defaultKeys = Shared.defaultKeys
    static let defaultCommands = Shared.defaultCommands

    static func defaults() -> Config {
        var c = Config()
        c.keys = defaultKeys
        c.commands = defaultCommands
        // No Jira host and no projects by default: both are personal and belong in config.json.
        return c
    }

    /// Loads the config, writing the defaults on first run. Returns an error text if the file is invalid.
    static func load() -> (Config, String?) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: file.path) {
            let c = defaults()
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try? enc.encode(c).write(to: file)
            return (c, nil)
        }
        do {
            let data = try Data(contentsOf: file)
            var c = try JSONDecoder().decode(PartialConfig.self, from: data).merged()
            if c.liveTabs < 1 { c.liveTabs = 1 }
            return (c, nil)
        } catch {
            return (defaults(), "config.json invalid, using defaults: \(error.localizedDescription)")
        }
    }
}

extension Config {
    /// Colour of the frame around pages of this mark: the one set in `frameColors`, else the mark's.
    func frameColor(of env: Environment) -> String {
        frameColors.first { $0.key.caseInsensitiveCompare(env.name) == .orderedSame }?.value ?? env.color
    }
}

extension Config {
    /// Changes one top-level key in config.json and leaves the rest of the file as the user wrote it.
    static func set(_ key: String, _ value: Any) {
        _ = load()  // writes the defaults on first run
        guard let data = try? Data(contentsOf: file),
              var dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        dict[key] = value
        if let out = try? JSONSerialization.data(withJSONObject: dict,
                                                 options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
            // The file may be a symlink into a synced folder; an atomic write to the link itself
            // would replace it with a plain file, so write to what it points at.
            try? out.write(to: file.resolvingSymlinksInPath(), options: .atomic)
        }
    }
}

extension Config {
    /// The `keys` entries as written in config.json, without the defaults merged in.
    static func userKeys() -> [String: String] {
        guard let data = try? Data(contentsOf: file),
              let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [:] }
        return dict["keys"] as? [String: String] ?? [:]
    }

    /// Binds exactly `sequences` to `action`, written as the smallest change against the defaults:
    /// a removed default becomes "none", a sequence that already is the default needs no entry.
    static func bind(_ action: String, to sequences: [String]) {
        var user = userKeys()
        let effective = defaultKeys.merging(user) { _, u in u }
        let old = Set(effective.filter { $0.value == action }.keys)
        let new = Set(sequences)
        for s in old.subtracting(new) {
            if defaultKeys[s] != nil { user[s] = "none" } else { user[s] = nil }
        }
        for s in new {
            if defaultKeys[s] == action { user[s] = nil } else { user[s] = action }
        }
        set("keys", user)
    }
}

/// Config with every field optional, so a hand-edited file may leave fields out.
private struct PartialConfig: Codable {
    var liveTabs: Int?
    var sidebarWidth: Int?
    var noteWidth: Int?
    var noteFile: String?
    var downloadsByGroup: Bool?
    var homepage: String?
    var searchUrl: String?
    var jiraHost: String?
    var jiraSearch: Bool?
    var confluenceHost: String?
    var confluenceSearch: Bool?
    var miracleHost: String?
    var miracleSearch: Bool?
    var hintChars: String?
    var theme: String?
    var mcpPort: Int?
    var fontFamily: String?
    var fontSize: Double?
    var opacity: Double?
    var frameWidth: Int?
    var frameColors: [String: String]?
    var resumeMedia: Bool?
    var closedTabs: Int?
    var scrollStep: Int?
    var smoothScroll: Bool?
    var pageZoom: Double?
    var autoSuspendMinutes: Int?
    var keepAlive: [String]?
    var insertByHand: [String]?
    var singleTab: [String]?
    var noDuplicates: Bool?
    var bookmarksInSearch: Bool?
    var singleTabOn: Bool?
    var paintPages: Bool?
    var accentFromProject: Bool?
    var groupIssuesByProject: Bool?
    var clusterTabs: Bool?
    var jiraStatusWhenSuspended: Bool?
    var adblock: Bool?
    var adblockAllow: [String]?
    var adblockYouTube: Bool?
    var sharpGoogleDocs: Bool?
    var adblockOnYouTube: Bool?
    var extensions: [String]?
    var extensionsOff: [String]?
    var extensionsInspectable: Bool?
    var passboltUrl: String?
    var passboltApp: String?
    var passboltProfile: String?
    var clipboardClearSeconds: Int?
    var projects: [Project]?
    var environments: [Environment]?
    var keys: [String: String]?
    var commands: [String: String]?

    func merged() -> Config {
        var c = Config.defaults()
        if let v = liveTabs { c.liveTabs = v }
        if let v = sidebarWidth { c.sidebarWidth = v }
        if let v = noteWidth { c.noteWidth = v }
        if let v = noteFile { c.noteFile = v }
        if let v = downloadsByGroup { c.downloadsByGroup = v }
        if let v = homepage { c.homepage = v }
        if let v = searchUrl { c.searchUrl = v }
        if let v = jiraHost { c.jiraHost = v }
        if let v = jiraSearch { c.jiraSearch = v }
        if let v = confluenceHost { c.confluenceHost = v }
        if let v = confluenceSearch { c.confluenceSearch = v }
        if let v = miracleHost { c.miracleHost = v }
        if let v = miracleSearch { c.miracleSearch = v }
        if let v = hintChars, v.count >= 2 { c.hintChars = v }
        if let v = mcpPort { c.mcpPort = v }
        if let v = theme, !v.isEmpty { c.theme = v }
        if let v = fontFamily { c.fontFamily = v }
        if let v = fontSize { c.fontSize = min(24, max(9, v)) }
        if let v = opacity { c.opacity = min(1, max(0.3, v)) }
        if let v = frameWidth { c.frameWidth = min(12, max(0, v)) }
        if let v = frameColors { c.frameColors = v }
        if let v = resumeMedia { c.resumeMedia = v }
        if let v = closedTabs { c.closedTabs = min(500, max(0, v)) }
        if let v = scrollStep { c.scrollStep = max(1, v) }
        if let v = smoothScroll { c.smoothScroll = v }
        if let v = pageZoom { c.pageZoom = min(3, max(0.3, v)) }
        if let v = autoSuspendMinutes { c.autoSuspendMinutes = max(0, v) }
        if let v = keepAlive { c.keepAlive = v }
        if let v = insertByHand { c.insertByHand = v }
        if let v = singleTab { c.singleTab = v }
        if let v = noDuplicates { c.noDuplicates = v }
        if let v = bookmarksInSearch { c.bookmarksInSearch = v }
        if let v = singleTabOn { c.singleTabOn = v }
        if let v = paintPages { c.paintPages = v }
        if let v = accentFromProject { c.accentFromProject = v }
        if let v = groupIssuesByProject { c.groupIssuesByProject = v }
        if let v = clusterTabs { c.clusterTabs = v }
        if let v = jiraStatusWhenSuspended { c.jiraStatusWhenSuspended = v }
        if let v = adblock { c.adblock = v }
        if let v = adblockAllow { c.adblockAllow = v }
        if let v = adblockYouTube { c.adblockYouTube = v }
        if let v = sharpGoogleDocs { c.sharpGoogleDocs = v }
        if let v = adblockOnYouTube { c.adblockOnYouTube = v }
        if let v = extensions { c.extensions = v }
        if let v = extensionsOff { c.extensionsOff = v }
        if let v = extensionsInspectable { c.extensionsInspectable = v }
        if let v = passboltUrl { c.passboltUrl = v }
        if let v = passboltApp { c.passboltApp = v }
        if let v = passboltProfile { c.passboltProfile = v }
        if let v = clipboardClearSeconds { c.clipboardClearSeconds = v }
        if let v = projects { c.projects = v }
        if let v = environments { c.environments = v }
        // Defaults stay active for sequences the file does not mention; map a sequence to "none" to unbind it.
        if let v = keys { c.keys = Config.defaultKeys.merging(v) { _, user in user } }
        // Same for commands: merged over the defaults, "none" removes one.
        if let v = commands {
            c.commands = Config.defaultCommands.merging(v) { _, user in user }.filter { $0.value != "none" }
        }
        return c
    }
}

extension Config {
    /// The address for what was typed into the palette or after `:open`: a URL as it is, a host
    /// name with https:// (http:// for localhost and IP addresses), anything else as a search.
    /// Whether `keepAlive` names the site of this address.
    func keepsAlive(_ url: String) -> Bool {
        keepAlive.contains { Config.site($0, covers: url) }
    }

    /// Whether `insertByHand` names one of these addresses (the tab's, the frame's with the field).
    func insertsByHand(_ urls: String...) -> Bool {
        urls.contains { url in insertByHand.contains { Config.site($0, covers: url) } }
    }

    /// Whether a site entry of a list setting covers an address: a domain covers itself and its
    /// subdomains; an entry with a slash in it matches as a part of the address.
    static func site(_ entry: String, covers url: String) -> Bool {
        var e = entry.trimmingCharacters(in: .whitespaces).lowercased()
        if e.isEmpty { return false }
        let address = url.lowercased()
        if e.contains("/") { return address.contains(e) }
        if e.hasPrefix("www.") { e.removeFirst(4) }
        let host = URLComponents(string: address)?.host ?? ""
        return host == e || host.hasSuffix("." + e)
    }

    /// Host and path of Confluence, empty when none is known. A site at atlassian.net has its
    /// wiki under `/wiki`, so `jiraHost` there is enough.
    var confluenceAddress: String {
        var h = confluenceHost.trimmingCharacters(in: .whitespaces)
        if h.isEmpty, jiraHost.hasSuffix(".atlassian.net") { h = jiraHost }
        while h.hasSuffix("/") { h.removeLast() }
        if h.hasSuffix(".atlassian.net") { h += "/wiki" }
        return h
    }

    func address(for text: String) -> String {
        if text.contains("://") || text.hasPrefix("about:") { return text }
        let hostLike = !text.contains(" ") && (text.contains(".") || text.hasPrefix("localhost") || text.contains(":"))
        if hostLike {
            let host = text.split(separator: "/").first.map(String.init) ?? text
            let name = host.split(separator: ":").first.map(String.init) ?? host
            let isIp = name.allSatisfy { $0.isNumber || $0 == "." }
            return ((name == "localhost" || isIp) ? "http://" : "https://") + text
        }
        return searchAddress(for: text)
    }

    /// The address of a search for `text` with `searchUrl`.
    func searchAddress(for text: String) -> String {
        let q = text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)?
            .replacingOccurrences(of: "&", with: "%26").replacingOccurrences(of: "+", with: "%2B") ?? text
        return searchUrl.replacingOccurrences(of: "%s", with: q)
    }
}

/// What a `:` command comes to.
enum CommandResult {
    case run(Action, argument: String)
    case failed(String)
}

extension Config {
    /// A value of `commands`: an action name, optionally followed by an argument.
    static func commandAction(_ spec: String) -> (action: Action, argument: String)? {
        let parts = spec.split(separator: " ", maxSplits: 1).map(String.init)
        guard let first = parts.first, let action = Action.named(first) else { return nil }
        return (action, parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : "")
    }

    /// `:name typed`: `name` is a key of `commands` or an action name. `%s` in a command's
    /// argument stands for what was typed after it.
    func command(_ name: String, typed: String) -> CommandResult {
        guard let (action, fixed) = Config.commandAction(commands[name] ?? name), action != .command else {
            return .failed("not a command: " + name)
        }
        var argument = typed.isEmpty ? fixed : typed
        if fixed.contains("%s") {
            guard !typed.isEmpty else { return .failed(":" + name + " needs an argument") }
            let safe = typed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? typed
            argument = fixed.replacingOccurrences(of: "%s", with: safe)
        }
        return .run(action, argument: argument)
    }
}
