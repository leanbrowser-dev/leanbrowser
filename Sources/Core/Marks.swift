import Foundation

/// Steps from an address to the ones above it (`gu`, `gU`).
enum Address {
    /// One level up: without the last part of the path, or without query and fragment when the
    /// path is already the root. nil when there is nothing above.
    static func up(_ url: String) -> String? {
        guard var c = URLComponents(string: url), c.host?.isEmpty == false else { return nil }
        var parts = c.percentEncodedPath.split(separator: "/")
        if parts.isEmpty {
            if c.query == nil && c.fragment == nil { return nil }
        } else {
            parts.removeLast()
        }
        c.percentEncodedPath = "/" + parts.joined(separator: "/")
        c.query = nil
        c.fragment = nil
        return c.string
    }

    /// `levels` steps up, or as far as the address goes; nil when there is nothing above.
    static func up(_ url: String, levels: Int) -> String? {
        var result: String?
        for _ in 0..<max(1, levels) {
            guard let next = up(result ?? url) else { break }
            result = next
        }
        return result
    }

    /// The start page of the address's site; nil when the address is that page already.
    static func root(_ url: String) -> String? {
        guard var c = URLComponents(string: url), c.host?.isEmpty == false else { return nil }
        if c.percentEncodedPath.split(separator: "/").isEmpty && c.query == nil && c.fragment == nil { return nil }
        c.percentEncodedPath = "/"
        c.query = nil
        c.fragment = nil
        return c.string
    }

    /// The address without its fragment: what counts as one page for marks.
    static func page(_ url: String) -> String {
        url.firstIndex(of: "#").map { String(url[..<$0]) } ?? url
    }
}

/// Marks (`ma`, `'a`). A lowercase mark is a scroll position on one page and is kept until Lean
/// quits. An uppercase mark is a page and a position; those are saved in marks.json, which is
/// read on first use, not at startup.
final class Marks {
    struct Place: Codable {
        var url: String
        var y: Double
    }

    static let file = Config.dir.appendingPathComponent("marks.json")

    /// Page address -> mark -> scroll position.
    private var local: [String: [String: Double]] = [:]
    private lazy var global: [String: Place] = {
        guard let data = try? Data(contentsOf: Marks.file) else { return [:] }
        return (try? JSONDecoder().decode([String: Place].self, from: data)) ?? [:]
    }()

    /// Whether `key` can name a mark: one ASCII letter.
    static func valid(_ key: String) -> Bool {
        key.count == 1 && key.unicodeScalars.allSatisfy { ($0.value >= 65 && $0.value <= 90) || ($0.value >= 97 && $0.value <= 122) }
    }

    private static func isGlobal(_ key: String) -> Bool { key == key.uppercased() }

    func set(_ key: String, url: String, y: Double) {
        guard Marks.valid(key) else { return }
        if Marks.isGlobal(key) {
            global[key] = Place(url: url, y: y)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(global) {
                try? data.write(to: Marks.file, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Marks.file.path)
            }
        } else {
            local[Address.page(url), default: [:]][key] = y
        }
    }

    /// Where the mark points, seen from the page at `url`. For a lowercase mark the result's
    /// address is that page; nil when the mark is not set.
    func place(_ key: String, url: String) -> Place? {
        guard Marks.valid(key) else { return nil }
        if Marks.isGlobal(key) { return global[key] }
        return local[Address.page(url)]?[key].map { Place(url: url, y: $0) }
    }
}
