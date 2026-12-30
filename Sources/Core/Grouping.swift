import Foundation

/// How tabs are sorted into sidebar groups and ordered inside them; the same on every system.
enum Grouping {
    /// Colours for groups that no project names, such as one made from a Jira issue key.
    static let autoColors = ["#d8a657", "#a9b665", "#7daea3", "#d3869b", "#89b482", "#e78a4e", "#ea6962"]

    /// The colour such a group always gets, picked by its name.
    static func autoColor(_ name: String) -> String {
        autoColors[name.unicodeScalars.reduce(0) { $0 + Int($1.value) } % autoColors.count]
    }

    /// A colour for each of `names`, all different while the colours last: each name takes the
    /// colour it would get by itself, or the next free one when an earlier name has it.
    static func distinctColors(_ names: [String]) -> [String] {
        var out: [String] = []
        for name in names {
            let start = autoColors.firstIndex(of: autoColor(name)) ?? 0
            let free = (0..<autoColors.count).map { autoColors[(start + $0) % autoColors.count] }.first { !out.contains($0) }
            out.append(free ?? autoColors[start])
        }
        return out
    }

    private static let issuePattern = try? NSRegularExpression(pattern: "/browse/([A-Z][A-Z0-9_]+-[0-9]+)")

    /// What makes two tabs the same page: the Jira issue they show, else the address without a
    /// trailing slash and without the part after `#` (kept when it is a route, `#/…` or `#!…`).
    /// nil for addresses that are no page of their own: empty tabs, internal pages.
    /// In MirACLe every ticket and page has the same address up to the `#`, so there it counts.
    static func pageKey(_ url: String, jiraHost: String, miracleHost: String) -> String? {
        if let key = jiraKey(url, host: jiraHost) { return "jira:" + key }
        if let key = miracleKey(url, host: miracleHost) { return "miracle:" + key }
        guard var comps = URLComponents(string: url), let scheme = comps.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = comps.host else { return nil }
        if let f = comps.fragment, !(f.hasPrefix("/") || f.hasPrefix("!")), f.isEmpty || !isOn(miracleHost, comps) { comps.fragment = nil }
        // Parts of the query that name no other page: a number against caching (`_dc` of ExtJS and
        // with it Pimcore, `_` of jQuery) and a parameter without a value (`perspective=`).
        if let items = comps.queryItems {
            let kept = items.filter { !["_dc", "_"].contains($0.name) && !($0.value ?? "").isEmpty }
            comps.queryItems = kept.isEmpty ? nil : kept
        }
        var path = comps.path
        while path.hasSuffix("/") { path.removeLast() }
        comps.path = path
        comps.scheme = scheme
        comps.host = host.lowercased()
        return comps.string
    }

    /// Whether a tab at `url` counts as the page of a quick-launch entry, although it has moved on
    /// from the entry's address: `/admin` is also open at `/admin/login` or `/admin/?perspective=x`.
    /// The start page of a host (`/`) stands for all of it only if `wholeHost`: the entry of one app
    /// does, while a site such as Jira or GitLab has many pages, and its entry means the start page.
    static func entry(_ entry: String, covers url: String, wholeHost: Bool) -> Bool {
        guard let e = URLComponents(string: entry), let u = URLComponents(string: url), let host = e.host,
              e.scheme?.lowercased() == u.scheme?.lowercased(), host.lowercased() == u.host?.lowercased(),
              e.port == u.port else { return false }
        var path = e.path
        while path.hasSuffix("/") { path.removeLast() }
        let start = path.isEmpty && (e.query ?? "").isEmpty && (e.fragment ?? "").isEmpty
        if start { return wholeHost }
        guard u.path == path || u.path.hasPrefix(path + "/") else { return false }
        // What the entry asks for (`tags=NKG`, `#/orders`) has to be there; the tab may have more.
        if let f = e.fragment, !f.isEmpty, u.fragment != f { return false }
        let has = u.queryItems ?? []
        return (e.queryItems ?? []).allSatisfy { has.contains($0) }
    }

    /// The groups of the sidebar in the order the user gave them. `names` is the usual order
    /// (projects as in the config, then issue groups, then "Other"); `moved` is the order after
    /// groups were moved by hand. A group `moved` does not know keeps its usual neighbour: it
    /// comes after the nearest group before it that `moved` knows.
    static func ordered(_ names: [String], moved: [String]) -> [String] {
        guard !moved.isEmpty else { return names }
        var out = moved.filter { names.contains($0) }
        var last: String?
        for name in names {
            if !out.contains(name) {
                let at = last.flatMap { out.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
                out.insert(name, at: at)
            }
            last = name
        }
        return out
    }

    /// The Jira issue or MirACLe ticket an address shows (`WEB-214`), if any.
    static func issueKey(_ url: String, jiraHost: String, miracleHost: String) -> String? {
        jiraKey(url, host: jiraHost) ?? miracleKey(url, host: miracleHost)
    }

    /// Whether an address is on `host`, which may name a port (`jira.example.com:8080`).
    private static func isOn(_ host: String, _ comps: URLComponents) -> Bool {
        guard !host.isEmpty, let h = comps.host else { return false }
        return h == host || comps.port.map({ "\(h):\($0)" }) == host
    }

    /// The MirACLe ticket an address on `host` shows: `…/#ticket/WEB-214`, for customers
    /// `…/portal#ticket/WEB-214`.
    static func miracleKey(_ url: String, host: String) -> String? {
        guard let comps = URLComponents(string: url), isOn(host, comps), ["", "/", "/portal"].contains(comps.path),
              let f = comps.fragment, f.hasPrefix("ticket/") else { return nil }
        let key = f.dropFirst("ticket/".count).uppercased()
        return isMiracleKey(key) ? key : nil
    }

    static func isMiracleKey(_ key: String) -> Bool {
        key.range(of: "^[A-Z][A-Z0-9]{1,7}-[0-9]{1,9}$", options: .regularExpression) != nil
    }

    /// The Jira issue an address on `host` shows, if any.
    private static func jiraKey(_ url: String, host: String) -> String? {
        guard let comps = URLComponents(string: url), isOn(host, comps) else { return nil }
        if let sel = comps.queryItems?.first(where: { $0.name == "selectedIssue" })?.value, !sel.isEmpty {
            return sel.uppercased()
        }
        let range = NSRange(url.startIndex..., in: url)
        if let m = issuePattern?.firstMatch(in: url, range: range), let r = Range(m.range(at: 1), in: url) {
            return String(url[r])
        }
        // An issue opened inside a list: a service desk queue (`…/queues/custom/12/WEB-214`) or
        // the issue search (`/issues/WEB-214`). The wiki of the same site has its own addresses.
        let path = comps.path
        if !path.hasPrefix("/wiki"), let last = path.split(separator: "/").last.map(String.init),
           last.range(of: "^[A-Z][A-Z0-9_]+-[0-9]+$", options: .regularExpression) != nil {
            return last
        }
        return nil
    }

    /// `clusterTabs`: tabs of one kind (Jira issues, one system) stay together. Kinds are ordered
    /// by their first tab, so the order the user made is kept as far as possible.
    /// Whether a Jira status or resolution name says the issue was dropped and not done.
    static func jiraDropped(_ name: String) -> Bool {
        let n = name.lowercased()
        return ["cancel", "abgebrochen", "storn", "reject", "abgelehnt", "won't", "won’t", "wont", "declin", "verworfen",
                "duplicat", "duplikat", "cannot reproduce", "obsolet", "invalid"].contains { n.contains($0) }
    }

    /// The status name to keep for an issue. Jira often closes a cancelled issue as "Closed" or
    /// "Done" and says why only in the resolution ("Won't Do"); that resolution is added then.
    static func jiraName(status: String, resolution: String?) -> String {
        guard let resolution, !resolution.isEmpty, jiraDropped(resolution), !jiraDropped(status) else { return status }
        return status + " (" + resolution + ")"
    }

    /// Whether a tab passes the sidebar filter: every word has to match. A word can name several
    /// terms joined by `+` (`mam+shopware+pim`), of which one has to match. `open`, `closed`,
    /// `done` and `cancelled` ask for the Jira state of an issue tab, `many` for a tab counted ×N
    /// with others of its system; any other term is looked for
    /// in `text` (title, address, group, marks, status name).
    /// `many` asks for a tab that is one of several of one system in a row (the ones counted ×N).
    static func passes(filter: String, text: String, jiraStatus: String?, jiraDone: Bool, many: Bool = false) -> Bool {
        let hay = text.lowercased()
        let dropped = jiraStatus.map { jiraDropped($0) } ?? false
        func matches(_ term: Substring) -> Bool {
            switch term {
            case "open": return jiraStatus != nil && !jiraDone && !dropped
            case "closed": return jiraStatus != nil && (jiraDone || dropped)
            case "done": return jiraStatus != nil && jiraDone && !dropped
            case "cancelled", "canceled": return dropped
            case "many": return many
            default: return hay.contains(term)
            }
        }
        for word in filter.lowercased().split(separator: " ") {
            let terms = word.split(separator: "+")
            // A lone "+" is no term at all.
            if !terms.isEmpty, !terms.contains(where: matches) { return false }
        }
        return true
    }

    /// `rank` puts the systems of a group in the order of their environment (`environmentRank`):
    /// local ones first, then test, then live. Only kinds that have a rank move, and only among
    /// the places such kinds had; Jira issues and pages without a mark stay where they were.
    /// Tabs of one kind next to each other in a list (the same rule label or host, in the same
    /// environment): for the first of each run of two or more, its index and the run's length.
    /// `key` gives nil for a tab that counts alone, such as a Jira issue.
    static func runs<T>(_ list: [T], key: (T) -> String?) -> [Int: Int] {
        var out: [Int: Int] = [:]
        var i = 0
        while i < list.count {
            var j = i + 1
            if let k = key(list[i]) {
                while j < list.count, key(list[j]) == k { j += 1 }
                if j - i > 1 { out[i] = j - i }
            }
            i = j
        }
        return out
    }

    /// The key `runs` counts a tab by: its kind and its environments; none for a Jira issue.
    /// Whether a filter has the word `many`, alone or as one of several terms joined by `+`.
    static func asksMany(_ filter: String) -> Bool {
        filter.lowercased().split(separator: " ").contains { $0.split(separator: "+").contains("many") }
    }

    static func runKey(kind: String, environments: [String]) -> String? {
        kind.isEmpty || kind == "jira" ? nil : kind + "|" + environments.joined(separator: ",")
    }

    static func clustered<T>(_ list: [T], kind: (T) -> String, rank: (T) -> Int? = { _ in nil }) -> [T] {
        guard list.count > 2 else { return list }
        var order: [String] = []
        var byKind: [String: [T]] = [:]
        for t in list {
            let k = kind(t)
            if byKind[k] == nil { order.append(k) }
            byKind[k, default: []].append(t)
        }
        // Inside one system, too, local, test, live, so the tabs of one environment are next to
        // each other; tabs without an environment go last. Otherwise the order stays.
        for (k, ts) in byKind where ts.count > 1 {
            byKind[k] = ts.enumerated().map { ($0.offset, rank($0.element) ?? 3, $0.element) }
                .sorted { ($0.1, $0.0) < ($1.1, $1.0) }.map { $0.2 }
        }
        guard order.count > 1 else { return order.flatMap { byKind[$0] ?? [] } }
        let ranks = order.map { byKind[$0]?.first.flatMap(rank) }
        let places = ranks.indices.filter { ranks[$0] != nil }
        // Stable: kinds of the same environment keep the order they had.
        let sorted = places.sorted { (ranks[$0]!, $0) < (ranks[$1]!, $1) }.map { order[$0] }
        for (place, k) in zip(places, sorted) { order[place] = k }
        return order.flatMap { byKind[$0] ?? [] }
    }

    /// Where a system of an environment goes inside its group: local, test, live. nil for a mark
    /// that says nothing about where a system runs (a platform such as SHOP), or for none.
    static func environmentRank(_ names: [String]) -> Int? {
        for name in names {
            switch name.uppercased() {
            case "LOCAL", "LOCALHOST": return 0
            case "DEV", "TEST", "QA", "STAGE", "STAGING", "UAT", "ACCEPTANCE", "DEMO": return 1
            case "PROD", "PRODUCTION", "LIVE": return 2
            default: continue
            }
        }
        return nil
    }
}
