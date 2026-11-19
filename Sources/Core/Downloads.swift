import Foundation

/// One finished download, as the downloads palette (gf) lists it.
struct DownloadEntry: Codable {
    var path: String
    /// Address of the tab it came from.
    var source: String
    /// Sidebar group of that tab; nil for "Other".
    var group: String?
    var date: Date
}

/// Where downloads go and the list of past ones, shared by every app. Nothing here runs at
/// start: the folder is chosen when a download begins, the list is read when gf opens it.
enum Downloads {
    static let logFile = Config.dir.appendingPathComponent("downloads.json")
    /// Entries kept in the list; older ones drop out (the files stay).
    static let keep = 300

    /// The folder for a download from a tab in `group`: the group's own `downloads` folder, else
    /// a folder named after the group in `base` (the Downloads folder), else `base` itself.
    static func folder(base: URL, group: String?, config: Config) -> URL {
        guard config.downloadsByGroup, let group, group != "Other",
              let project = config.projects.first(where: { $0.name == group }) else { return base }
        if let own = project.downloads?.trimmingCharacters(in: .whitespaces), !own.isEmpty {
            return URL(fileURLWithPath: (own as NSString).expandingTildeInPath, isDirectory: true)
        }
        let name = safeName(group)
        return name.isEmpty ? base : base.appendingPathComponent(name, isDirectory: true)
    }

    /// The folders gf offers to open: the Downloads folder itself, then the folder of each project
    /// that has received a download (only folders that exist). Read when gf opens, never at start.
    static func folders(base: URL, config: Config) -> [(name: String, url: URL)] {
        var out: [(name: String, url: URL)] = [("Downloads", base)]
        for p in config.projects {
            let dir = folder(base: base, group: p.name, config: config)
            var isDir: ObjCBool = false
            guard dir.standardizedFileURL != base.standardizedFileURL, !out.contains(where: { $0.url == dir }),
                  FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { continue }
            out.append((p.name, dir))
        }
        return out
    }

    /// A path with the home folder as `~`, for the palette.
    static func shortPath(_ url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return url.path.hasPrefix(home + "/") ? "~" + url.path.dropFirst(home.count) : url.path
    }

    /// A free file name in `dir` for what the server suggested: "report.pdf", then "report 1.pdf".
    /// Creates `dir` if needed; falls back to `fallback` (the Downloads folder) if it cannot.
    static func target(in dir: URL, suggested: String, fallback: URL) -> URL {
        var dir = dir
        if (try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)) == nil { dir = fallback }
        var name = safeName((suggested as NSString).lastPathComponent)
        if name.isEmpty { name = "download" }
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var url = dir.appendingPathComponent(name)
        var n = 1
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        return url
    }

    /// A name that stays one file or folder: no slashes, no leading dots, no control characters.
    static func safeName(_ s: String) -> String {
        var out = String(s.unicodeScalars.map { c -> Character in
            c == "/" || c == ":" || c == "\\" || c.value < 32 ? "-" : Character(c)
        })
        while out.hasPrefix(".") { out.removeFirst() }
        return out.trimmingCharacters(in: .whitespaces)
    }

    /// Past downloads, newest first.
    static func load() -> [DownloadEntry] {
        guard let data = try? Data(contentsOf: logFile) else { return [] }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return ((try? dec.decode([DownloadEntry].self, from: data)) ?? []).sorted { $0.date > $1.date }
    }

    /// Adds a finished download to the list. The list names files and the pages they came from,
    /// so it is private, like the session.
    static func record(_ entry: DownloadEntry) {
        let list = Array(([entry] + load()).prefix(keep))
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted]
        guard let data = try? enc.encode(list) else { return }
        try? FileManager.default.createDirectory(at: Config.dir, withIntermediateDirectories: true)
        try? data.write(to: logFile, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: logFile.path)
    }

    /// The palette's second column: group, age and the site it came from.
    static func detail(_ e: DownloadEntry, now: Date = Date()) -> String {
        var parts: [String] = []
        if let g = e.group { parts.append(g) }
        parts.append(age(e.date, now: now))
        if let host = URLComponents(string: e.source)?.host { parts.append(host) }
        if !FileManager.default.fileExists(atPath: e.path) { parts.append("gone") }
        return parts.joined(separator: " · ")
    }

    private static func age(_ d: Date, now: Date) -> String {
        let s = Int(now.timeIntervalSince(d))
        if s < 60 { return "just now" }
        if s < 3600 { return "\(s / 60) min ago" }
        if s < 86400 { return "\(s / 3600) h ago" }
        if s < 86400 * 14 { return "\(s / 86400) d ago" }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }
}
