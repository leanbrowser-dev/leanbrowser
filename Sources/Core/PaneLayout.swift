import Foundation

/// The split layout of the page area as a tree of pane numbers, apart from the widgets that show
/// it. A split holds two or more parts side by side or stacked, each with its share of the space.
/// Saved as `PaneNode` (Session.swift), the same on every system.
struct PaneLayout {
    indirect enum Node: Equatable {
        case pane(Int)
        case split(sideBySide: Bool, parts: [Node], shares: [Double])
    }

    static let maxPanes = 6

    private(set) var root: Node = .pane(0)
    private var next = 1

    init() {}

    /// The pane numbers in reading order.
    var panes: [Int] {
        func walk(_ n: Node) -> [Int] {
            switch n {
            case .pane(let p): return [p]
            case .split(_, let parts, _): return parts.flatMap(walk)
            }
        }
        return walk(root)
    }

    var count: Int { panes.count }

    /// Splits pane `id`; the new pane comes right after it and its number is returned. In a split
    /// of the same direction the new pane joins it, and all its parts get the same share.
    mutating func split(_ id: Int, sideBySide: Bool) -> Int? {
        guard count < PaneLayout.maxPanes, panes.contains(id) else { return nil }
        let new = next
        next += 1
        func walk(_ n: Node) -> Node {
            switch n {
            case .pane(let p):
                return p == id ? .split(sideBySide: sideBySide, parts: [.pane(id), .pane(new)], shares: [0.5, 0.5]) : n
            case .split(let dir, var parts, let shares):
                if dir == sideBySide, let i = parts.firstIndex(of: .pane(id)) {
                    parts.insert(.pane(new), at: i + 1)
                    return .split(sideBySide: dir, parts: parts, shares: PaneLayout.equal(parts.count))
                }
                return .split(sideBySide: dir, parts: parts.map(walk), shares: shares)
            }
        }
        root = walk(root)
        return new
    }

    /// Removes a pane; its space goes to the others of its split. A split left with one part
    /// gives way to that part. The last pane stays (false).
    @discardableResult
    mutating func remove(_ id: Int) -> Bool {
        guard count > 1, panes.contains(id) else { return false }
        func walk(_ n: Node) -> Node? {
            switch n {
            case .pane(let p): return p == id ? nil : n
            case .split(let dir, let parts, let shares):
                var kept: [Node] = []
                var share: [Double] = []
                for (i, part) in parts.enumerated() {
                    guard let r = walk(part) else { continue }
                    let s = i < shares.count ? shares[i] : 1 / Double(parts.count)
                    // A part that is now a split in the same direction is merged into this one.
                    if case .split(let d, let sub, let subShares) = r, d == dir {
                        kept += sub
                        share += subShares.map { $0 * s }
                    } else {
                        kept.append(r)
                        share.append(s)
                    }
                }
                if kept.count < 2 { return kept.first }
                return .split(sideBySide: dir, parts: kept, shares: PaneLayout.normalized(share))
            }
        }
        root = walk(root) ?? .pane(panes.first { $0 != id } ?? 0)
        return true
    }

    /// Sets the shares of the split at `path` (the part indexes leading to it from the top),
    /// as read from the dividers on screen.
    mutating func setShares(_ shares: [Double], at path: [Int]) {
        func walk(_ n: Node, _ path: ArraySlice<Int>) -> Node {
            guard case .split(let dir, var parts, let old) = n else { return n }
            guard let first = path.first else {
                return .split(sideBySide: dir, parts: parts, shares: shares.count == parts.count ? PaneLayout.normalized(shares) : old)
            }
            guard parts.indices.contains(first) else { return n }
            parts[first] = walk(parts[first], path.dropFirst())
            return .split(sideBySide: dir, parts: parts, shares: old)
        }
        root = walk(root, path[...])
    }

    // MARK: session

    /// The layout as saved in the session, with each pane's tab index; nil for a single pane.
    /// A pane whose tab has no index is left out.
    func saved(tab: (Int) -> Int?, focused: Int) -> PaneNode? {
        guard count > 1 else { return nil }
        func walk(_ n: Node) -> PaneNode? {
            switch n {
            case .pane(let p):
                guard let t = tab(p) else { return nil }
                return PaneNode(tab: t, focused: p == focused ? true : nil)
            case .split(let dir, let parts, let shares):
                let made = parts.compactMap(walk)
                guard made.count == parts.count, made.count > 1 else { return made.first }
                return PaneNode(sideBySide: dir, parts: made, sizes: shares.map { ($0 * 1000).rounded() / 1000 })
            }
        }
        return walk(root)
    }

    /// A saved layout for `tabCount` restored tabs: the layout, the tab index of each pane and
    /// the pane that had the focus. Nil when it does not fit (an index out of range or used twice,
    /// too many panes, a single pane).
    static func restored(_ saved: PaneNode, tabCount: Int) -> (layout: PaneLayout, tabs: [Int: Int], focused: Int)? {
        var indexes: [Int] = []
        func collect(_ n: PaneNode) { if let t = n.tab { indexes.append(t) }; n.parts?.forEach(collect) }
        collect(saved)
        guard saved.parts != nil, indexes.count > 1, indexes.count <= maxPanes, Set(indexes).count == indexes.count,
              indexes.allSatisfy({ $0 >= 0 && $0 < tabCount }) else { return nil }
        var layout = PaneLayout()
        var tabs: [Int: Int] = [:]
        var focused: Int?
        var id = 0
        func build(_ n: PaneNode) -> Node? {
            if let t = n.tab {
                defer { id += 1 }
                tabs[id] = t
                if n.focused == true { focused = id }
                return .pane(id)
            }
            let parts = (n.parts ?? []).compactMap(build)
            guard parts.count > 1 else { return parts.first }
            let sizes = n.sizes ?? []
            let shares = sizes.count == parts.count && sizes.allSatisfy({ $0 > 0 }) ? normalized(sizes) : equal(parts.count)
            return .split(sideBySide: n.sideBySide ?? true, parts: parts, shares: shares)
        }
        guard let root = build(saved), id > 1 else { return nil }
        layout.root = root
        layout.next = id
        return (layout, tabs, focused ?? 0)
    }

    // MARK: moving the focus

    /// A pane's place on screen; y grows downwards.
    struct Rect {
        var x, y, width, height: Double
        init(x: Double, y: Double, width: Double, height: Double) {
            self.x = x; self.y = y; self.width = width; self.height = height
        }
    }

    /// The nearest pane in a direction from `from` (dx 1 is right, dy -1 is up): ahead of it, and
    /// rather straight ahead than off to the side.
    static func nearest(from: Rect, among others: [(Int, Rect)], dx: Double, dy: Double) -> Int? {
        let fx = from.x + from.width / 2, fy = from.y + from.height / 2
        var best: (Int, Double)?
        for (id, r) in others {
            let cx = r.x + r.width / 2, cy = r.y + r.height / 2
            let along = (cx - fx) * dx + (cy - fy) * dy
            let across = abs((cx - fx) * dy) + abs((cy - fy) * dx)
            guard along > 1 else { continue }
            let score = along + across * 2
            if best == nil || score < best!.1 { best = (id, score) }
        }
        return best?.0
    }

    // MARK: shares

    static func equal(_ n: Int) -> [Double] { Array(repeating: 1 / Double(max(1, n)), count: n) }

    static func normalized(_ shares: [Double]) -> [Double] {
        let total = shares.reduce(0, +)
        return total > 0 ? shares.map { $0 / total } : equal(shares.count)
    }

    /// Pixel lengths of the parts of a split `length` long with `gaps` between them (the dividers).
    static func lengths(_ shares: [Double], length: Double, gap: Double) -> [Double] {
        let room = max(0, length - gap * Double(max(0, shares.count - 1)))
        return normalized(shares).map { ($0 * room).rounded() }
    }
}
