import Foundation

/// A search that another system answers from inside the tab search: Jira's issues after the
/// prefix `j `, Confluence's pages after `c `. Text without a prefix is never sent anywhere.
struct RemoteSearch {
    struct Hit {
        var title: String
        var address: String
        /// The Jira issue key, for hits that are issues.
        var issueKey: String?
    }

    /// What is typed in front of the text, with its space: `j `.
    let prefix: String
    let name: String
    /// Sign of a found row in the list.
    let sign: String
    /// Said when nothing was found, followed by the text.
    let nothing: String
    /// Address of the system without a trailing slash: `https://example.atlassian.net/wiki`.
    let root: String
    private let confluence: Bool

    static func jira(_ config: Config) -> RemoteSearch? {
        guard !config.jiraHost.isEmpty, let root = root(config.address(for: config.jiraHost), keepPath: false) else { return nil }
        return RemoteSearch(prefix: "j ", name: "Jira", sign: "◇", nothing: "Jira: no issue found for ", root: root, confluence: false)
    }

    static func confluence(_ config: Config) -> RemoteSearch? {
        let host = config.confluenceAddress
        guard !host.isEmpty, let root = root(config.address(for: host), keepPath: true) else { return nil }
        return RemoteSearch(prefix: "c ", name: "Confluence", sign: "▤", nothing: "Confluence: no page found for ", root: root, confluence: true)
    }

    /// The searches a tab search may ask: those switched on, and the one asked for by its key.
    static func all(_ config: Config, asked: String?) -> [RemoteSearch] {
        var out: [RemoteSearch] = []
        if config.jiraSearch || asked == "j ", let s = jira(config) { out.append(s) }
        if config.confluenceSearch || asked == "c ", let s = confluence(config) { out.append(s) }
        return out
    }

    private static func root(_ address: String, keepPath: Bool) -> String? {
        guard var comps = URLComponents(string: address), comps.host != nil else { return nil }
        comps.query = nil
        comps.fragment = nil
        comps.user = nil
        comps.password = nil
        var path = keepPath ? comps.path : ""
        while path.hasSuffix("/") { path.removeLast() }
        comps.path = path
        return comps.string
    }

    /// What follows the prefix in `typed`, if it starts with it and is long enough to ask for.
    func query(in typed: String) -> String? {
        let text = typed.trimmingCharacters(in: .whitespaces)
        guard text.lowercased().hasPrefix(prefix) else { return nil }
        let q = text.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
        return q.count >= 2 ? q : nil
    }

    /// The address that answers `query`.
    func url(for query: String) -> URL? {
        guard var comps = URLComponents(string: root) else { return nil }
        if confluence {
            comps.path += "/rest/api/search"
            // Inside the quotes of a CQL text, a backslash and a quote need a backslash.
            let text = query.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            comps.queryItems = [URLQueryItem(name: "cql", value: "siteSearch ~ \"\(text)\" AND type in (page, blogpost)"),
                                URLQueryItem(name: "limit", value: "12")]
        } else {
            comps.path += "/rest/api/2/issue/picker"
            // Without `currentJQL` the picker only looks through the issues viewed lately; the
            // empty one stands for all issues.
            comps.queryItems = [URLQueryItem(name: "query", value: query), URLQueryItem(name: "currentJQL", value: ""),
                                URLQueryItem(name: "showSubTasks", value: "true")]
        }
        // A plus sign would arrive as a space.
        comps.percentEncodedQuery = comps.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return comps.url
    }

    /// The rows in an answer; nil when the answer is not one of this search.
    func hits(in data: Data) -> [Hit]? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var found: [Hit] = []
        if confluence {
            guard let results = json["results"] as? [[String: Any]] else { return nil }
            for r in results {
                let content = r["content"] as? [String: Any]
                // Only an address below the root is taken: the answer cannot send a row elsewhere.
                guard let path = (r["url"] as? String) ?? ((content?["_links"] as? [String: Any])?["webui"] as? String),
                      path.hasPrefix("/"), !path.hasPrefix("//") else { continue }
                var title = (content?["title"] as? String) ?? (r["title"] as? String) ?? ""
                title = title.replacingOccurrences(of: "@@@hl@@@", with: "").replacingOccurrences(of: "@@@endhl@@@", with: "")
                let space = (r["resultGlobalContainer"] as? [String: Any])?["title"] as? String
                if let space, !space.isEmpty { title += "  ·  " + space }
                let address = root + path
                if !found.contains(where: { $0.address == address }) { found.append(Hit(title: title, address: address)) }
            }
        } else {
            guard let sections = json["sections"] as? [[String: Any]] else { return nil }
            for issue in sections.flatMap({ $0["issues"] as? [[String: Any]] ?? [] }) {
                guard let key = issue["key"] as? String, !found.contains(where: { $0.issueKey == key }) else { continue }
                found.append(Hit(title: key + "  " + (issue["summaryText"] as? String ?? ""), address: root + "/browse/" + key, issueKey: key))
            }
        }
        return found
    }
}
