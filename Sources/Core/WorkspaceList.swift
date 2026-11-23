import Foundation

/// A set of tabs with its own folded groups and split layout. All workspaces share the logins.
/// The fields after the name are current only while the workspace is off screen; the one on
/// screen keeps its tabs, current tab, folded groups and panes in the browser itself.
struct Workspace<Tab> {
    var name: String
    var tabs: [Tab] = []
    var current = 0
    var collapsed: Set<String> = []
    var layout: PaneNode?
    /// Left out of the tab search while another workspace is on screen, so its tabs do not show
    /// up by accident, in a screen share for example.
    var hidden = false
}

/// The workspaces in order and which one is on screen; the bookkeeping that does not depend on
/// the system. Generic over the browser's tab type.
struct WorkspaceList<Tab> {
    static var firstName: String { "Main" }

    var all: [Workspace<Tab>] = [Workspace(name: WorkspaceList.firstName)]
    /// The workspace on screen.
    var index = 0

    init() {}

    var count: Int { all.count }
    var names: [String] { all.map(\.name) }
    var currentName: String { all[index].name }

    /// Index of the workspace with this name or number (from 1). An unknown name makes a new
    /// workspace at the end if `make` is set.
    mutating func find(_ text: String, make: Bool) -> Int? {
        let name = text.trimmingCharacters(in: .whitespaces)
        if name.isEmpty { return nil }
        if let n = Int(name) { return all.indices.contains(n - 1) ? n - 1 : nil }
        if let i = all.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) { return i }
        guard make else { return nil }
        all.append(Workspace(name: String(name.prefix(24))))
        return all.count - 1
    }

    /// `:ws` without a name: the workspaces with their numbers.
    var listing: String {
        all.enumerated().map { "\($0.offset + 1) \($0.element.name)" }.joined(separator: " · ") + "   (:ws name switches or makes one)"
    }

    /// Renames workspace `i`; the message to show if the name cannot be taken.
    mutating func rename(_ i: Int, to text: String) -> String? {
        let name = String(text.trimmingCharacters(in: .whitespaces).prefix(24))
        guard all.indices.contains(i) else { return nil }
        guard !name.isEmpty, Int(name) == nil else { return "a workspace name is text, not empty and not a number" }
        if let taken = find(name, make: false), taken != i { return "there is a workspace " + name }
        all[i].name = name
        return nil
    }

    /// Where the tabs of a closed workspace go: to the one before it, the first one's to the second.
    static func closeTarget(_ i: Int) -> Int { i == 0 ? 1 : i - 1 }

    /// The off-screen workspace holding a tab, by identity.
    func holding(_ tab: Tab, same: (Tab, Tab) -> Bool) -> Int? {
        all.indices.first { $0 != index && all[$0].tabs.contains { same($0, tab) } }
    }

    // MARK: session

    /// Rebuilds the list from a saved session; the workspace on screen is a placeholder at its
    /// place, its tabs are `session.tabs`.
    init(session s: Session, tab: (SessionTab) -> Tab) {
        var list = (s.workspaces ?? []).filter { !$0.tabs.isEmpty }.map { w in
            Workspace(name: w.name, tabs: w.tabs.map(tab), current: w.current,
                      collapsed: Set(w.collapsed ?? []), layout: w.layout, hidden: w.hidden ?? false)
        }
        index = max(0, min(list.count, s.workspaceIndex ?? 0))
        list.insert(Workspace(name: s.workspace ?? WorkspaceList.firstName, hidden: s.workspaceHidden ?? false), at: index)
        all = list
    }

    /// Adds the workspaces to a session that holds the one on screen. A single workspace named
    /// Main leaves the fields out, as builds from before workspaces wrote it.
    func save(into s: inout Session, tab: (Tab) -> SessionTab) {
        let others = all.enumerated().filter { $0.offset != index }.map { _, w in
            SessionSpace(name: w.name, tabs: w.tabs.map(tab), current: w.current,
                         collapsed: w.collapsed.sorted(), layout: w.layout, hidden: w.hidden ? true : nil)
        }
        let name = all[index].name
        s.workspaceHidden = all[index].hidden ? true : nil
        s.workspace = others.isEmpty && name == WorkspaceList.firstName ? nil : name
        s.workspaceIndex = others.isEmpty ? nil : index
        s.workspaces = others.isEmpty ? nil : others
    }
}
