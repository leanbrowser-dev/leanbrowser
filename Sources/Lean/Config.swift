import AppKit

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
}

struct Project: Codable {
    var name: String
    var color: String
    var rules: [Rule]
}

struct Config: Codable {
    var liveTabs: Int = 8
    var sidebarWidth: Int = 270
    /// Width of the notepad at the right edge, in points.
    var noteWidth: Int = 380
    /// File of the notepad; empty for `notes.md` in the config folder. See `NotePanel.path`.
    var noteFile: String = ""
    var homepage: String = "about:blank"
    var searchUrl: String = "https://duckduckgo.com/?q=%s"
    var jiraHost: String = ""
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
    /// Pixels per `j` / `k`.
    var scrollStep: Int = 70
    var smoothScroll: Bool = false
    /// Zoom factor of pages, 1 = 100 %.
    var pageZoom: Double = 1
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
    /// Fill logins from Proton Pass through its `pass-cli`.
    var protonPass: Bool = false
    /// Minutes without a fill after which the Proton Pass session is signed out; 0 never.
    var passLogoutMinutes: Int = 60
    /// Sign the Proton Pass session out when Lean quits.
    var passLogoutOnQuit: Bool = true
    /// Ask for Touch ID (or the login password) before the vault is used.
    var passTouchId: Bool = true
    /// Minutes one confirmation holds.
    var passAuthMinutes: Int = 5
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

    static let defaultKeys: [String: String] = [
        "j": "scrollDown", "k": "scrollUp",
        "d": "scrollHalfDown", "u": "scrollHalfUp",
        "<C-d>": "scrollHalfDown", "<C-u>": "scrollHalfUp",
        "gg": "scrollTop", "G": "scrollBottom",
        "H": "back", "L": "forward", "<C-o>": "back", "<C-i>": "forward",
        "r": "reload",
        "J": "nextTab", "K": "prevTab",
        "gt": "nextTab", "gT": "prevTab", "<C-Tab>": "nextTab", "<C-S-Tab>": "prevTab",
        "<C-n>": "nextTab", "<C-p>": "prevTab",
        "]": "nextProject", "[": "prevProject",
        "x": "closeTab", "X": "restoreTab",
        "o": "open", "O": "openNewTab", "t": "openNewTab",
        "T": "tabSearch", "<Space>": "tabSearch",
        "f": "hints", "F": "hintsNewTab",
        "i": "insertMode",
        "yy": "copyUrl",
        "/": "find", "n": "findNext", "N": "findPrev",
        "p": "pasteOpen", "P": "pasteOpenNewTab",
        "ge": "editUrl",
        "gr": "reloadConfig",
        "gs": "toggleSidebar", "gn": "notes",
        "g,": "settings", "?": "showKeys", "gp": "togglePaint", "gC": "randomTheme",
        "gl": "passFill", "gL": "passTotp", "gb": "passbolt",
        "<<": "moveTabUp", ">>": "moveTabDown",
        "<C-w>v": "splitRight", "<C-w>s": "splitDown", "<C-w>w": "paneNext",
        "<C-w>h": "paneLeft", "<C-w>l": "paneRight", "<C-w>k": "paneUp", "<C-w>j": "paneDown",
        "<C-w>c": "closePane", "<C-w>o": "closeOtherPanes",
        "gd": "devTools", "gD": "devConsole", "gX": "restartTab",
        ":": "command",
        "za": "toggleGroup", "zM": "foldAll", "zR": "unfoldAll"
    ]

    static let defaultCommands: [String: String] = [
        "q": "closeTab", "quit": "closeTab", "wq": "closeTab", "x": "closeTab",
        "bd": "closeTab", "tabc": "closeTab", "tabclose": "closeTab",
        "qa": "quit", "qall": "quit", "wqa": "quit", "xa": "quit",
        "w": "saveSession", "write": "saveSession",
        "e": "open", "edit": "open", "o": "open", "open": "open",
        "tabnew": "openNewTab", "tabe": "openNewTab", "tabedit": "openNewTab", "t": "openNewTab",
        "tabn": "nextTab", "tabnext": "nextTab", "bn": "nextTab",
        "tabp": "prevTab", "tabprevious": "prevTab", "bp": "prevTab",
        "b": "tabSearch", "ls": "tabSearch", "buffers": "tabSearch", "tabs": "tabSearch",
        "u": "restoreTab", "undo": "restoreTab",
        "sp": "splitDown", "split": "splitDown", "vs": "splitRight", "vsplit": "splitRight",
        "close": "closePane", "on": "closeOtherPanes", "only": "closeOtherPanes",
        "set": "settings", "note": "notes", "notes": "notes", "h": "showKeys", "help": "showKeys", "keys": "showKeys", "so": "reloadConfig", "source": "reloadConfig",
        "colo": "randomTheme", "colorscheme": "randomTheme",
        "reload": "reload", "back": "back", "forward": "forward", "y": "copyUrl", "yank": "copyUrl",
        "devtools": "devTools", "console": "devConsole", "restart": "restartTab",
        "kittens": "kittens",
        "pass": "passFill", "totp": "passTotp", "passbolt": "passbolt"
    ]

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
    var homepage: String?
    var searchUrl: String?
    var jiraHost: String?
    var hintChars: String?
    var theme: String?
    var mcpPort: Int?
    var fontFamily: String?
    var fontSize: Double?
    var opacity: Double?
    var scrollStep: Int?
    var smoothScroll: Bool?
    var pageZoom: Double?
    var autoSuspendMinutes: Int?
    var paintPages: Bool?
    var accentFromProject: Bool?
    var groupIssuesByProject: Bool?
    var clusterTabs: Bool?
    var jiraStatusWhenSuspended: Bool?
    var protonPass: Bool?
    var passLogoutMinutes: Int?
    var passLogoutOnQuit: Bool?
    var passTouchId: Bool?
    var passAuthMinutes: Int?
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
        if let v = homepage { c.homepage = v }
        if let v = searchUrl { c.searchUrl = v }
        if let v = jiraHost { c.jiraHost = v }
        if let v = hintChars, v.count >= 2 { c.hintChars = v }
        if let v = mcpPort { c.mcpPort = v }
        if let v = theme, !v.isEmpty { c.theme = v }
        if let v = fontFamily { c.fontFamily = v }
        if let v = fontSize { c.fontSize = min(24, max(9, v)) }
        if let v = opacity { c.opacity = min(1, max(0.3, v)) }
        if let v = scrollStep { c.scrollStep = max(1, v) }
        if let v = smoothScroll { c.smoothScroll = v }
        if let v = pageZoom { c.pageZoom = min(3, max(0.3, v)) }
        if let v = autoSuspendMinutes { c.autoSuspendMinutes = max(0, v) }
        if let v = paintPages { c.paintPages = v }
        if let v = accentFromProject { c.accentFromProject = v }
        if let v = groupIssuesByProject { c.groupIssuesByProject = v }
        if let v = clusterTabs { c.clusterTabs = v }
        if let v = jiraStatusWhenSuspended { c.jiraStatusWhenSuspended = v }
        if let v = protonPass { c.protonPass = v }
        if let v = passLogoutMinutes { c.passLogoutMinutes = v }
        if let v = passLogoutOnQuit { c.passLogoutOnQuit = v }
        if let v = passTouchId { c.passTouchId = v }
        if let v = passAuthMinutes { c.passAuthMinutes = v }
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

extension NSColor {
    /// "#rrggbb"
    var hex: String {
        let c = usingColorSpace(.sRGB) ?? self
        return String(format: "#%02x%02x%02x", Int(round(c.redComponent * 255)), Int(round(c.greenComponent * 255)),
                      Int(round(c.blueComponent * 255)))
    }

    /// Parses "#RRGGBB".
    convenience init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(srgbRed: CGFloat((v >> 16) & 0xFF) / 255,
                  green: CGFloat((v >> 8) & 0xFF) / 255,
                  blue: CGFloat(v & 0xFF) / 255,
                  alpha: 1)
    }
}
