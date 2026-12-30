import Foundation

/// A search that another system answers from inside the tab search: Jira's issues after the
/// prefix `j `, Confluence's pages after `c `, MirACLe's tickets and pages after `m ` (two
/// searches with one prefix). Text without a prefix is never sent anywhere.
struct RemoteSearch {
    struct Hit {
        var title: String
        var address: String
        /// The issue key, for hits that are Jira issues or MirACLe tickets.
        var issueKey: String?
    }

    /// One question to the other side: a GET with everything in the address, or, with `body`, a
    /// POST of that JSON, so what is in it stays out of the address and the server's access logs.
    struct Request {
        var url: URL
        var body: Data?
        /// Of the issue picker's answer only the section of `currentJQL` counts: its history
        /// section lists the issues viewed lately, whoever they are assigned to.
        var currentOnly = false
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
    private let kind: Kind

    private enum Kind { case jira, confluence, miracleTickets, miraclePages }

    static func jira(_ config: Config) -> RemoteSearch? {
        guard !config.jiraHost.isEmpty, let root = root(config.address(for: config.jiraHost), keepPath: false) else { return nil }
        return RemoteSearch(prefix: "j ", name: "Jira", sign: "◇", nothing: "Jira: no issue found for ", root: root, kind: .jira)
    }

    static func confluence(_ config: Config) -> RemoteSearch? {
        let host = config.confluenceAddress
        guard !host.isEmpty, let root = root(config.address(for: host), keepPath: true) else { return nil }
        return RemoteSearch(prefix: "c ", name: "Confluence", sign: "▤", nothing: "Confluence: no page found for ", root: root, kind: .confluence)
    }

    /// Both searches of MirACLe, tickets first; none without a `miracleHost`.
    static func miracle(_ config: Config) -> [RemoteSearch] {
        guard !config.miracleHost.isEmpty, let root = root(config.address(for: config.miracleHost), keepPath: false) else { return [] }
        return [Kind.miracleTickets, .miraclePages].map {
            RemoteSearch(prefix: "m ", name: "MirACLe", sign: $0 == .miracleTickets ? "◇" : "▤",
                         nothing: "MirACLe: nothing found for ", root: root, kind: $0)
        }
    }

    /// The searches a tab search may ask: those switched on, and the one asked for by its key.
    static func all(_ config: Config, asked: String?) -> [RemoteSearch] {
        var out: [RemoteSearch] = []
        if config.jiraSearch || asked == "j ", let s = jira(config) { out.append(s) }
        if config.confluenceSearch || asked == "c ", let s = confluence(config) { out.append(s) }
        if config.miracleSearch || asked == "m " { out += miracle(config) }
        return out
    }

    /// What the empty tab search says about `searches`, each prefix once.
    static func hint(_ searches: [RemoteSearch]) -> String {
        var seen: Set<String> = []
        return searches.filter { seen.insert($0.prefix).inserted }.map { "   ·   " + $0.prefix + "text: search " + $0.name }.joined()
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

    /// In a Jira query, an assignee in front of the text: `@me checkout`, `@anna checkout`,
    /// `@"Anna Huber" checkout`, or the assignee alone. `who` is nil without one; the whole is nil
    /// while a quoted name is not closed yet, so a half typed name is not asked for.
    static func assignee(in query: String) -> (who: String?, text: String)? {
        guard query.hasPrefix("@") else { return (nil, query) }
        let rest = query.dropFirst()
        let who: Substring, after: Substring
        if rest.hasPrefix("\"") {
            let name = rest.dropFirst()
            guard let close = name.firstIndex(of: "\"") else { return nil }
            who = name[..<close]
            after = name[name.index(after: close)...]
        } else {
            let end = rest.firstIndex(where: { $0.isWhitespace }) ?? rest.endIndex
            who = rest[..<end]
            after = rest[end...]
        }
        let name = who.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return nil }
        return (name, after.trimmingCharacters(in: .whitespaces))
    }

    /// A text as a JQL or CQL string: in quotes, with a backslash before a backslash or a quote.
    static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// The request that answers `query`. A Jira query with `@me` and a text goes to the issue
    /// picker, whose `currentJQL` names no one; one with a name, or an assignee alone, goes to the
    /// JQL search as a POST, so the name is not in the address.
    func request(for query: String) -> Request? {
        guard var comps = URLComponents(string: root) else { return nil }
        if kind == .miracleTickets || kind == .miraclePages {
            var text = query
            if query.hasPrefix("@") {
                // A person in front: MirACLe reads `@anna` and `@"Anna Huber"` itself, and calls
                // one's own tickets "meine". Pages have no assignee.
                guard kind == .miracleTickets, let (who, rest) = Self.assignee(in: query) else { return nil }
                if who?.lowercased() == "me" { text = "meine " + rest }
            }
            comps.path += kind == .miracleTickets ? "/api/v1/tickets" : "/api/v1/pages/search"
            comps.queryItems = [URLQueryItem(name: "q", value: text), URLQueryItem(name: "limit", value: "12")]
            return Self.address(comps).map { Request(url: $0) }
        }
        if kind == .confluence {
            comps.path += "/rest/api/search"
            comps.queryItems = [URLQueryItem(name: "cql", value: "siteSearch ~ \(Self.quoted(query)) AND type in (page, blogpost)"),
                                URLQueryItem(name: "limit", value: "12")]
            return Self.address(comps).map { Request(url: $0) }
        }
        guard let (who, text) = Self.assignee(in: query) else { return nil }
        let me = who?.lowercased() == "me"
        if who == nil || (me && !text.isEmpty) {
            comps.path += "/rest/api/2/issue/picker"
            // Without `currentJQL` the picker only looks through the issues viewed lately; the
            // empty one stands for all issues.
            comps.queryItems = [URLQueryItem(name: "query", value: text),
                                URLQueryItem(name: "currentJQL", value: me ? "assignee = currentUser()" : ""),
                                URLQueryItem(name: "showSubTasks", value: "true")]
            return Self.address(comps).map { Request(url: $0, currentOnly: me) }
        }
        // Jira Cloud has retired /rest/api/2/search; Jira Data Center has nothing newer.
        comps.path += comps.host?.hasSuffix(".atlassian.net") == true ? "/rest/api/3/search/jql" : "/rest/api/2/search"
        var jql = "assignee = " + (me ? "currentUser()" : Self.quoted(who ?? ""))
        if !text.isEmpty {
            // Words that start like the last one typed count too, as in the picker.
            let open = text.last.map { $0.isLetter || $0.isNumber } ?? false
            jql += " AND text ~ " + Self.quoted(open ? text + "*" : text)
        }
        jql += " ORDER BY updated DESC"
        let ask: [String: Any] = ["jql": jql, "maxResults": 12, "fields": ["summary"]]
        guard let url = comps.url, let body = try? JSONSerialization.data(withJSONObject: ask) else { return nil }
        return Request(url: url, body: body)
    }

    private static func address(_ comps: URLComponents) -> URL? {
        var comps = comps
        // A plus sign would arrive as a space.
        comps.percentEncodedQuery = comps.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return comps.url
    }

    /// What Jira says is wrong with a question it refused: `The value 'anna' does not exist for
    /// the field 'assignee'.`
    static func problem(in data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return (json["errorMessages"] as? [String])?.first ?? json["error"] as? String
    }

    /// Said when the other side wants another sign-in: MirACLe answers 401 or 403, or its login gate
    /// sends elsewhere. Jira and Confluence answer without one, only with less.
    func signIn(status: Int?) -> String? {
        guard kind == .miracleTickets || kind == .miraclePages, let status else { return nil }
        // Customers' accounts may only use the portal.
        if status == 403 { return name + ": this account may not search" }
        return status == 401 || (300..<400).contains(status) ? name + ": sign in at " + root + " first" : nil
    }

    /// The rows in an answer to `request`; nil when the answer is not one of this search.
    func hits(in data: Data, of request: Request) -> [Hit]? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var found: [Hit] = []
        if kind == .miracleTickets || kind == .miraclePages {
            guard let items = json["items"] as? [[String: Any]] else { return nil }
            for item in items {
                let title = item["title"] as? String ?? ""
                if kind == .miraclePages {
                    guard let id = item["id"] as? Int else { continue }
                    found.append(Hit(title: title, address: root + "/#seite/\(id)"))
                } else if let key = item["key"] as? String, Grouping.isMiracleKey(key) {
                    let status = (item["status"] as? String).map { "  ·  " + $0 } ?? ""
                    found.append(Hit(title: key + "  " + title + status, address: root + "/#ticket/" + key, issueKey: key))
                }
            }
        } else if kind == .confluence {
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
        } else if request.body != nil {
            // The JQL search.
            guard let issues = json["issues"] as? [[String: Any]] else { return nil }
            for issue in issues {
                guard let key = issue["key"] as? String, !found.contains(where: { $0.issueKey == key }) else { continue }
                let summary = (issue["fields"] as? [String: Any])?["summary"] as? String ?? ""
                found.append(Hit(title: key + "  " + summary, address: root + "/browse/" + key, issueKey: key))
            }
        } else {
            guard var sections = json["sections"] as? [[String: Any]] else { return nil }
            if request.currentOnly { sections = sections.filter { $0["id"] as? String == "cs" } }
            for issue in sections.flatMap({ $0["issues"] as? [[String: Any]] ?? [] }) {
                guard let key = issue["key"] as? String, !found.contains(where: { $0.issueKey == key }) else { continue }
                found.append(Hit(title: key + "  " + (issue["summaryText"] as? String ?? ""), address: root + "/browse/" + key, issueKey: key))
            }
        }
        return found
    }
}
