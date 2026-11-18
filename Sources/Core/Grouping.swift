import Foundation

/// How tabs are sorted into sidebar groups and ordered inside them; the same on every system.
enum Grouping {
    /// Colours for groups that no project names, such as one made from a Jira issue key.
    static let autoColors = ["#d8a657", "#a9b665", "#7daea3", "#d3869b", "#89b482", "#e78a4e", "#ea6962"]

    /// The colour such a group always gets, picked by its name.
    static func autoColor(_ name: String) -> String {
        autoColors[name.unicodeScalars.reduce(0) { $0 + Int($1.value) } % autoColors.count]
    }

    private static let issuePattern = try? NSRegularExpression(pattern: "/browse/([A-Z][A-Z0-9_]+-[0-9]+)")

    /// What makes two tabs the same page: the Jira issue they show, else the address without a
    /// trailing slash and without the part after `#` (kept when it is a route, `#/…` or `#!…`).
    /// nil for addresses that are no page of their own: empty tabs, internal pages.
    static func pageKey(_ url: String, jiraHost: String) -> String? {
        if let key = issueKey(url, jiraHost: jiraHost) { return "jira:" + key }
        guard var comps = URLComponents(string: url), let scheme = comps.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = comps.host else { return nil }
        if let f = comps.fragment, !(f.hasPrefix("/") || f.hasPrefix("!")) { comps.fragment = nil }
        var path = comps.path
        while path.hasSuffix("/") { path.removeLast() }
        comps.path = path
        comps.scheme = scheme
        comps.host = host.lowercased()
        return comps.string
    }

    /// The Jira issue an address on `jiraHost` shows (`WEB-214`), if any.
    static func issueKey(_ url: String, jiraHost: String) -> String? {
        guard !jiraHost.isEmpty, let comps = URLComponents(string: url), comps.host == jiraHost else { return nil }
        if let sel = comps.queryItems?.first(where: { $0.name == "selectedIssue" })?.value, !sel.isEmpty {
            return sel.uppercased()
        }
        let range = NSRange(url.startIndex..., in: url)
        if let m = issuePattern?.firstMatch(in: url, range: range), let r = Range(m.range(at: 1), in: url) {
            return String(url[r])
        }
        return nil
    }

    /// `clusterTabs`: tabs of one kind (Jira issues, one system) stay together. Kinds are ordered
    /// by their first tab, so the order the user made is kept as far as possible.
    static func clustered<T>(_ list: [T], kind: (T) -> String) -> [T] {
        guard list.count > 2 else { return list }
        var order: [String] = []
        var byKind: [String: [T]] = [:]
        for t in list {
            let k = kind(t)
            if byKind[k] == nil { order.append(k) }
            byKind[k, default: []].append(t)
        }
        return order.count > 1 ? order.flatMap { byKind[$0] ?? [] } : list
    }
}
