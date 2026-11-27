import Foundation

/// A saved page. Bookmarks have no bar and no menu: they are found by typing, with `:bo`, or
/// with the prefix `b ` in the tab search.
struct Bookmark: Codable {
    var url: String
    var title: String
    /// Keywords given when it was saved, lowercased.
    var words: [String]
    var added: Date
}

enum Bookmarks {
    /// Its own file, not config.json: it changes often and holds addresses that are nobody else's business.
    static let file = Config.dir.appendingPathComponent("bookmarks.json")
    /// What the tab search is given in front of a text to look through the bookmarks only.
    static let prefix = "b "

    static func load() -> [Bookmark] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([Bookmark].self, from: data)) ?? []
    }

    static func save(_ list: [Bookmark]) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(list) else { return }
        try? FileManager.default.createDirectory(at: Config.dir, withIntermediateDirectories: true)
        // The file may be a symlink into a synced folder; write to what it points at.
        try? data.write(to: file.resolvingSymlinksInPath(), options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.resolvingSymlinksInPath().path)
    }

    static func keywords(_ text: String) -> [String] {
        var seen: Set<String> = []
        return text.lowercased().split(separator: " ").map(String.init).filter { seen.insert($0).inserted }
    }

    /// Saves a page, or updates the one that is the same page: new keywords are added to its own,
    /// and the title follows the page. `key` says what counts as the same page (the default: the
    /// very same address). Returns whether it was there before.
    @discardableResult
    static func add(url: String, title: String, words: String, to list: inout [Bookmark], now: Date = Date(),
                    key: (String) -> String = { $0 }) -> Bool {
        let new = keywords(words)
        let wanted = key(url)
        if let i = list.firstIndex(where: { key($0.url) == wanted }) {
            list[i].title = title
            list[i].words += new.filter { !list[i].words.contains($0) }
            return true
        }
        list.append(Bookmark(url: url, title: title, words: new, added: now))
        return false
    }

    /// The bookmarks that have every word of `query` in their keywords, title or address, newest first.
    static func find(_ query: String, in list: [Bookmark]) -> [Bookmark] {
        let wanted = keywords(query)
        return list.filter { b in
            let hay = (b.words.joined(separator: " ") + " " + b.title + " " + b.url).lowercased()
            return wanted.allSatisfy { hay.contains($0) }
        }.sorted { $0.added > $1.added }
    }

    /// The text of `typed` behind the prefix, or nil if it does not start with it.
    static func query(in typed: String) -> String? {
        let t = typed.lowercased()
        if t == "b" { return "" }
        return t.hasPrefix(prefix) ? String(typed.dropFirst(prefix.count)) : nil
    }
}
