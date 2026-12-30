import Foundation

/// The status of issues that are open as tabs, asked for without loading a page: Jira issues one
/// by one, MirACLe tickets up to 200 in one question. An issue is named by its page key
/// (`Grouping.pageKey`): `jira:WEB-214`, `miracle:WEB-214`. The same key can exist in both.
enum IssueStatus {
    typealias Status = (name: String, category: String)

    struct Ask {
        var url: URL
        /// The statuses in the answer, by page key.
        var read: (Data) -> [String: Status]
    }

    /// The page key of the issue an address shows, if it shows one.
    static func page(_ url: String, config: Config) -> String? {
        guard Grouping.issueKey(url, jiraHost: config.jiraHost, miracleHost: config.miracleHost) != nil else { return nil }
        return Grouping.pageKey(url, jiraHost: config.jiraHost, miracleHost: config.miracleHost)
    }

    /// The questions for `pages`. Only the issue keys are sent, each to the host it is on.
    static func asks(for pages: [String], config: Config) -> [Ask] {
        func keys(_ prefix: String) -> [String] {
            pages.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }.sorted()
        }
        var out: [Ask] = []
        if let root = RemoteSearch.jira(config)?.root {
            for key in keys("jira:") {
                guard let url = URL(string: root + "/rest/api/2/issue/" + key + "?fields=status,resolution") else { continue }
                out.append(Ask(url: url) { data in jira(data).map { ["jira:" + key: $0] } ?? [:] })
            }
        }
        let tickets = keys("miracle:")
        if let root = RemoteSearch.miracle(config).first?.root {
            // MirACLe reads at most 200 keys of one question.
            for start in stride(from: 0, to: tickets.count, by: 200) {
                let part = tickets[start..<min(start + 200, tickets.count)].joined(separator: ",")
                guard let url = URL(string: root + "/api/v1/tickets/brief?keys=" + part) else { continue }
                out.append(Ask(url: url, read: miracle))
            }
        }
        return out
    }

    private static func jira(_ data: Data) -> Status? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let fields = json["fields"] as? [String: Any],
              let s = fields["status"] as? [String: Any], let name = s["name"] as? String else { return nil }
        let resolution = (fields["resolution"] as? [String: Any])?["name"] as? String
        return (Grouping.jiraName(status: name, resolution: resolution), (s["statusCategory"] as? [String: Any])?["key"] as? String ?? "")
    }

    private static func miracle(_ data: Data) -> [String: Status] {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [:] }
        var out: [String: Status] = [:]
        for t in list {
            if let key = t["key"] as? String, let name = t["status"] as? String {
                out["miracle:" + key] = (name, miracleCategory(name))
            }
        }
        return out
    }

    /// What the page script (`jira-status.js`, `miracle-status.js`) answered: `name|category|resolution`
    /// from Jira, the name alone from MirACLe.
    static func read(script text: String, miracle: Bool) -> Status? {
        if text.isEmpty { return nil }
        if miracle { return (text, miracleCategory(text)) }
        let parts = text.split(separator: "|").map(String.init)
        guard let name = parts.first else { return nil }
        return (Grouping.jiraName(status: name, resolution: parts.count > 2 ? parts[2] : nil), parts.count > 1 ? parts[1] : "")
    }

    /// MirACLe has six fixed statuses and no categories; these are the ones Jira would give them.
    static func miracleCategory(_ status: String) -> String {
        switch status {
        case "Geschlossen": return "done"
        case "In Arbeit", "Im Test", "Bereit für Live": return "indeterminate"
        default: return "new"   // "In Klärung", "Offen"
        }
    }
}
