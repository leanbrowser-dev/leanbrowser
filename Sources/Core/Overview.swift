import Foundation

/// The overview (`go`): every tab of the workspace on screen at once, in columns by sidebar
/// group or by Jira status. What goes into which column, in which order, what a card says and
/// where the selection moves is decided here, the same on every system; the platforms draw it.
enum Overview {
    /// How the tabs are split into columns. `Tab` in the overview switches between the two.
    enum By: String {
        case groups, status
        var other: By { self == .groups ? .status : .groups }
        var label: String { self == .groups ? "By group" : "By issue status" }
    }

    /// One tab as the platform hands it in, in sidebar order. Equatable, so a sidebar redraw that
    /// changed nothing the overview shows (a load, a scroll) does not build the board again.
    struct Item: Equatable {
        /// The platform's handle for the tab (its id, or its address), stable while it is open.
        let id: Int
        /// The title as the sidebar shows it.
        let title: String
        let url: String
        let group: String
        /// "#rrggbb" of the sidebar group.
        let groupColor: String
        /// Jira issue key (`AUA-1234`), nil for other pages.
        let issue: String?
        /// Jira status name and its colour ("#rrggbb"), nil while not known.
        let status: String?
        let statusColor: String?
        let current: Bool
        /// Has a page loaded; false for a suspended tab, which the card shows dimmed.
        let live: Bool
        /// Names of the tab's marks (LOCAL, TEST, PROD …), so the filter finds `prod`.
        let marks: [String]

        init(id: Int, title: String, url: String, group: String, groupColor: String, issue: String? = nil,
             status: String? = nil, statusColor: String? = nil, current: Bool = false, live: Bool = true,
             marks: [String] = []) {
            self.id = id; self.title = title; self.url = url; self.group = group; self.groupColor = groupColor
            self.issue = issue; self.status = status; self.statusColor = statusColor; self.current = current; self.live = live
            self.marks = marks
        }
    }

    /// What a card shows: the issue key (dimmed, monospaced) before a short title, a second line
    /// below it, and a dot in front.
    struct Card {
        let id: Int
        let key: String?
        let title: String
        let detail: String
        let dot: String
        let current: Bool
        let live: Bool
        /// The full title, for a tooltip.
        let full: String
        /// The tab's address, for the marks the platform draws in front of the key.
        let url: String
    }

    struct Pip {
        let label: String
        let count: Int
        let color: String
    }

    struct Column {
        let name: String
        let color: String
        let cards: [Card]
        /// Groups only: how many issues of the column are in progress, in testing and so on.
        let summary: [Pip]
    }

    // MARK: Jira status

    /// The columns of `.status`, in this order. Tabs that are no Jira issue come last.
    static let buckets: [(name: String, color: String)] = [
        ("To do", "#8590A2"), ("In progress", "#1D7AFC"), ("Testing", "#E2B203"), ("Ready to deploy", "#6CC3E0"),
        ("Waiting", "#F87168"), ("Done", "#22A06B"), ("No status", "#8590A2"), ("Not an issue", "#8590A2"),
    ]

    /// The column of `.status` for a tab. Jira's own status names differ per project, so the name
    /// decides where it says enough (testing, deployment, waiting), else Jira's category, which
    /// the status colour carries: grey to do, blue in progress, green done.
    static func bucket(issue: String?, status: String?, statusColor: String?) -> String {
        guard issue != nil else { return "Not an issue" }
        guard let status, !status.isEmpty else { return "No status" }
        let n = status.lowercased()
        let done = statusColor?.lowercased() == "#22a06b"
        if done || Grouping.jiraDropped(status) { return "Done" }
        if ["hold", "waiting", "wartet", "blocked", "blockiert", "pending"].contains(where: n.contains) { return "Waiting" }
        if ["deploy", "release", "freigabe", "bereit für live"].contains(where: n.contains) { return "Ready to deploy" }
        if ["test", "qa", "abnahme", "uat", "verif"].contains(where: n.contains) { return "Testing" }
        if statusColor?.lowercased() == "#1d7afc" { return "In progress" }
        // Only for a status Jira files elsewhere (grey also stands for an unknown category). Not
        // "develop": "Selected for Development" is still to do.
        if ["progress", "review", "arbeit", "doing"].contains(where: n.contains) { return "In progress" }
        return "To do"
    }

    static func bucketColor(_ name: String) -> String {
        buckets.first { $0.name == name }?.color ?? "#8590A2"
    }

    // MARK: cards

    /// The title without what the key already says: `[AUA-1234] Fix it - Jira` is `Fix it`. A
    /// count of unread messages in front (`(63) YouTube`) goes as well.
    static func shortTitle(_ title: String, issue: String?) -> String {
        var t = title.trimmingCharacters(in: .whitespaces)
        if let r = t.range(of: #"^\(\d+\)\s*"#, options: .regularExpression) { t.removeSubrange(r) }
        if let issue {
            for prefix in ["[" + issue + "]", issue + ":", issue] where t.hasPrefix(prefix) {
                t = String(t.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                break
            }
            // With a space in front, so a title that is only "- Jira" after the key loses it too.
            t = " " + t
            for suffix in [" - Jira Service Management", " - Jira", " · MirACLe"] where t.hasSuffix(suffix) {
                t = String(t.dropLast(suffix.count))
                break
            }
            t = t.trimmingCharacters(in: .whitespaces)
        }
        return t.isEmpty ? title : t
    }

    static func card(_ item: Item, by: By) -> Card {
        let host = URLComponents(string: item.url)?.host ?? item.url
        let detail: String
        if item.issue != nil {
            let status = item.status ?? "no status"
            detail = by == .status ? status + " · " + item.group : status
        } else {
            detail = by == .status ? host + " · " + item.group : host
        }
        return Card(id: item.id, key: item.issue, title: shortTitle(item.title, issue: item.issue), detail: detail,
                    dot: item.statusColor ?? item.groupColor, current: item.current, live: item.live, full: item.title,
                    url: item.url)
    }

    // MARK: columns

    /// Whether a tab passes the overview's filter: the same words as `:filter` (`open`, `done`,
    /// terms joined by `+`), looked for in title, address, group, issue key, status and marks.
    static func passes(_ item: Item, filter: String) -> Bool {
        if filter.trimmingCharacters(in: .whitespaces).isEmpty { return true }
        let text = ([item.title, item.url, item.group, item.issue ?? "", item.status ?? ""] + item.marks).joined(separator: " ")
        return Grouping.passes(filter: filter, text: text, jiraStatus: item.status,
                               jiraDone: item.statusColor?.lowercased() == "#22a06b")
    }

    /// The columns for `items` (in sidebar order): one per sidebar group in that order, or one per
    /// Jira status bucket. Empty columns are left out.
    static func columns(_ items: [Item], by: By, filter: String = "") -> [Column] {
        let shown = items.filter { passes($0, filter: filter) }
        switch by {
        case .groups:
            var order: [String] = []
            var lists: [String: [Item]] = [:]
            for i in shown {
                if lists[i.group] == nil { order.append(i.group) }
                lists[i.group, default: []].append(i)
            }
            return order.map { name in
                let list = lists[name] ?? []
                return Column(name: name, color: list.first?.groupColor ?? "#8590A2",
                              cards: list.map { card($0, by: by) }, summary: summary(list))
            }
        case .status:
            return buckets.compactMap { b in
                let list = shown.filter { bucket(issue: $0.issue, status: $0.status, statusColor: $0.statusColor) == b.name }
                return list.isEmpty ? nil : Column(name: b.name, color: b.color, cards: list.map { card($0, by: by) }, summary: [])
            }
        }
    }

    /// Counts for a group's header: `8 in progress · 4 testing · 2 deploy · 1 done`.
    static func summary(_ items: [Item]) -> [Pip] {
        let shown: [(bucket: String, label: String)] = [
            ("In progress", "in progress"), ("Testing", "testing"), ("Ready to deploy", "deploy"), ("Waiting", "waiting"), ("Done", "done"),
        ]
        return shown.compactMap { s in
            let n = items.filter { bucket(issue: $0.issue, status: $0.status, statusColor: $0.statusColor) == s.bucket }.count
            return n == 0 ? nil : Pip(label: s.label, count: n, color: bucketColor(s.bucket))
        }
    }

    // MARK: layout and selection

    /// Lanes for the columns, as a board of `lanes` lanes side by side: each column goes into the
    /// lane that is shortest so far (a column is `height(index)` high). Returns the column indexes
    /// of each lane, top to bottom.
    static func lanes(count: Int, lanes: Int, height: (Int) -> Double) -> [[Int]] {
        let n = max(1, lanes)
        var out = Array(repeating: [Int](), count: n)
        var filled = Array(repeating: 0.0, count: n)
        for c in 0..<count {
            let lane = filled.indices.min { filled[$0] < filled[$1] } ?? 0
            out[lane].append(c)
            filled[lane] += height(c)
        }
        return out
    }

    /// How many lanes fit into `width` with columns `columnWidth` wide and `gap` between them.
    static func laneCount(width: Double, columnWidth: Double = 270, gap: Double = 14) -> Int {
        max(1, Int((width + gap) / (columnWidth + gap)))
    }

    /// Where the selection goes: `dy` moves inside the column, `dx` to the column before or after
    /// it (to the same row or the last one there). nil `from`, or a tab that is not shown, starts
    /// at the current tab if it is shown, else at the first card.
    static func move(from: Int?, in columns: [Column], dx: Int, dy: Int) -> Int? {
        let ids = columns.map { $0.cards.map(\.id) }
        guard !ids.allSatisfy(\.isEmpty) else { return nil }
        guard let from, let ci = ids.firstIndex(where: { $0.contains(from) }), let ri = ids[ci].firstIndex(of: from) else {
            return columns.flatMap(\.cards).first(where: \.current)?.id ?? ids.first { !$0.isEmpty }?.first
        }
        if dy != 0 {
            return ids[ci][max(0, min(ids[ci].count - 1, ri + dy))]
        }
        let to = max(0, min(ids.count - 1, ci + dx))
        return ids[to][min(ri, ids[to].count - 1)]
    }

    /// Where the selection goes on a board laid out in `lanes` (column indexes per lane, top to
    /// bottom, as `lanes(count:lanes:height:)` gives them): `dy` moves down or up the lane, on into
    /// the column below or above; `dx` to the lane beside it, to the card at about the same height.
    /// With a single lane `dx` goes to the column before or after, as `move(from:in:dx:dy:)`.
    static func move(from: Int?, in columns: [Column], lanes: [[Int]], dx: Int, dy: Int) -> Int? {
        let filled = lanes.filter { !$0.isEmpty }
        guard filled.count > 1 || dy != 0, let from else { return move(from: from, in: columns, dx: dx, dy: dy) }
        // Each lane's cards top to bottom, with a height in rows: a header counts as one row and
        // the gap below a column as a third of one, as near as the platforms draw them.
        var found: (lane: Int, index: Int)?
        let stacks: [[(id: Int, y: Double)]] = filled.enumerated().map { l, lane in
            var y = 0.0
            var out: [(id: Int, y: Double)] = []
            for c in lane where columns.indices.contains(c) {
                y += 1
                for card in columns[c].cards {
                    if card.id == from { found = (l, out.count) }
                    out.append((card.id, y))
                    y += 1
                }
                y += 0.35
            }
            return out
        }
        guard let at = found else { return move(from: from, in: columns, dx: dx, dy: dy) }
        if dy != 0 {
            let list = stacks[at.lane]
            return list[max(0, min(list.count - 1, at.index + dy))].id
        }
        var l = at.lane + dx
        // A lane with nothing in it (all filtered away) is passed over.
        while stacks.indices.contains(l), stacks[l].isEmpty { l += dx }
        guard stacks.indices.contains(l) else { return from }
        let y = stacks[at.lane][at.index].y
        return stacks[l].min { abs($0.y - y) < abs($1.y - y) }?.id
    }

    /// The cards of the column the selected tab is in, for closing a whole column.
    static func column(of id: Int, in columns: [Column]) -> Column? {
        columns.first { $0.cards.contains { $0.id == id } }
    }
}
