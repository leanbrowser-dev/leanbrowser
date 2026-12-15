import CGtk
import Foundation

/// One page area. Its live web views sit in a stack, so switching tabs inside a pane only flips
/// the stack, as with a single pane; a frame drawn over it marks the focused pane among several.
final class Pane {
    /// Its number in the layout.
    var id: Int
    let root: Widget
    let stack: Widget
    private let frame: Widget
    /// The tab on screen in this pane.
    weak var tab: Tab?

    init(id: Int) {
        self.id = id
        stack = O(gtk_stack_new())!
        gtk_widget_set_hexpand(P(stack), 1)
        gtk_widget_set_vexpand(P(stack), 1)
        frame = O(gtk_box_new(GTK_ORIENTATION_VERTICAL, 0))!
        gtk_widget_add_css_class(P(frame), "pane-frame")
        gtk_widget_set_can_target(P(frame), 0)
        gtk_widget_set_visible(P(frame), 0)
        let overlay = gtk_overlay_new()
        gtk_overlay_set_child(OpaquePointer(overlay), P(stack))
        gtk_overlay_add_overlay(OpaquePointer(overlay), P(frame))
        root = O(overlay)!
        gtk_widget_add_css_class(P(root), "page")
        // The pane is moved between splits; it lives as long as this object.
        g_object_ref_sink(raw(root))
    }

    deinit { g_object_unref(raw(root)) }

    func mark(_ on: Bool) { gtk_widget_set_visible(P(frame), on ? 1 : 0) }

    /// The web views kept in this pane.
    var views: [Widget] {
        var list: [Widget] = []
        var child = gtk_widget_get_first_child(P(stack))
        while let c = child {
            list.append(O(c)!)
            child = gtk_widget_get_next_sibling(c)
        }
        return list
    }
}

/// The page area: one pane, or several in nested GtkPaned after splits. The layout itself is a
/// `PaneLayout` (Sources/Core); the widgets are rebuilt from it when a pane comes or goes, never
/// when a tab is switched.
final class Panes {
    /// Holds the top of the layout: a pane or a GtkPaned.
    let root: Widget
    private(set) var layout = PaneLayout()
    private(set) var all: [Pane]
    private(set) var focused: Pane
    /// The focus went into another pane (a click into its page).
    var onFocus: ((Pane) -> Void)?
    /// The splits on screen: their place in the layout and the chain of GtkPaned that shows them.
    private var splits: [(path: [Int], sideBySide: Bool, paneds: [Widget])] = []
    private var rebuilding = false

    init() {
        root = O(gtk_box_new(GTK_ORIENTATION_VERTICAL, 0))!
        gtk_widget_set_hexpand(P(root), 1)
        gtk_widget_set_vexpand(P(root), 1)
        let first = Pane(id: 0)
        all = [first]
        focused = first
        watch(first)
        gtk_box_append(P(root), P(first.root))
    }

    var count: Int { all.count }

    func pane(showing tab: Tab) -> Pane? { all.first { $0.tab === tab } }

    func isVisible(_ tab: Tab) -> Bool { all.contains { $0.tab === tab } }

    /// Shows the tab's web view in a pane (the focused one by default). A tab already on screen
    /// in another pane moves the focus there instead; a web view is in one place only.
    func show(_ tab: Tab, view: Widget, in target: Pane? = nil) {
        // Looked at now; the sidebar drops the mark at its next redraw.
        tab.unseen = false
        var pane = target ?? focused
        if target == nil, let shown = self.pane(showing: tab), shown !== focused {
            focused = shown
            pane = shown
            mark()
        }
        pane.tab = tab
        move(view, to: pane.stack)
        gtk_stack_set_visible_child(P(pane.stack), P(view))
    }

    /// Takes in a new web view, hidden in the focused pane until it is shown.
    func add(_ view: Widget) { gtk_stack_add_child(P(focused.stack), P(view)) }

    /// Takes a web view out of its pane, for suspending; the last reference goes with it.
    func remove(_ view: Widget) {
        if let parent = gtk_widget_get_parent(P(view)) { gtk_stack_remove(P(O(parent)), P(view)) }
    }

    /// Outlines the focused pane while there are several.
    func mark() {
        for p in all { p.mark(all.count > 1 && p === focused) }
    }

    /// Splits the focused pane; the new pane gets the focus and is returned, still empty.
    func split(sideBySide: Bool) -> Pane? {
        readShares()
        guard let id = layout.split(focused.id, sideBySide: sideBySide) else { return nil }
        let pane = Pane(id: id)
        watch(pane)
        // In reading order, as paneNext goes through them.
        all = layout.panes.compactMap { id in id == pane.id ? pane : all.first { $0.id == id } }
        focused = pane
        rebuild()
        return pane
    }

    /// Removes a pane; its web views stay live in the pane that gets the focus. Its tab stays open.
    func close(_ pane: Pane) {
        guard all.count > 1, let i = all.firstIndex(where: { $0 === pane }) else { return }
        readShares()
        layout.remove(pane.id)
        all.remove(at: i)
        if focused === pane {
            let order = layout.panes
            focused = all.first { $0.id == order[min(i, order.count - 1)] } ?? all[0]
        }
        for v in pane.views { move(v, to: focused.stack) }
        pane.tab = nil
        rebuild()
    }

    /// Puts a layout on screen with a pane per number; `focus` gets the focus. The focused pane
    /// stays the same object and keeps its stack, so a single pane becomes a single pane without
    /// any web view moving. The web views of the other panes go to it, live and hidden.
    func install(_ next: PaneLayout, focus: Int) {
        let keep = focused
        let wasSingle = all.count == 1
        for p in all where p !== keep {
            for v in p.views { move(v, to: keep.stack) }
            p.tab = nil
        }
        keep.id = focus
        let made = next.panes.map { id -> Pane in
            if id == focus { return keep }
            let p = Pane(id: id)
            watch(p)
            return p
        }
        layout = next
        all = made
        focused = keep
        if !(wasSingle && made.count == 1) { rebuild() }
    }

    /// One pane again, the focused one.
    func reset() { install(PaneLayout(), focus: 0) }

    /// The layout for the session, with the dividers as they are on screen.
    func saved(tabIndex: (Tab) -> Int?) -> PaneNode? {
        guard all.count > 1 else { return nil }
        readShares()
        return layout.saved(tab: { id in self.all.first { $0.id == id }?.tab.flatMap(tabIndex) }, focused: focused.id)
    }

    /// The nearest pane in a direction from the focused one.
    func nearest(dx: Double, dy: Double) -> Pane? {
        guard all.count > 1 else { return nil }
        func rect(_ p: Pane) -> PaneLayout.Rect? {
            var r = graphene_rect_t()
            guard gtk_widget_compute_bounds(P(p.root), P(root), &r) != 0 else { return nil }
            return PaneLayout.Rect(x: Double(r.origin.x), y: Double(r.origin.y), width: Double(r.size.width), height: Double(r.size.height))
        }
        guard let from = rect(focused) else { return nil }
        let others = all.filter { $0 !== focused }.compactMap { p in rect(p).map { (p.id, $0) } }
        guard let id = PaneLayout.nearest(from: from, among: others, dx: dx, dy: dy) else { return nil }
        return all.first { $0.id == id }
    }

    func focus(_ pane: Pane) {
        focused = pane
        mark()
    }

    // MARK: widgets

    /// The focus going into a pane's page (by a click) makes it the focused pane.
    private func watch(_ pane: Pane) {
        let controller = gtk_event_controller_focus_new()
        on(O(controller), "enter") { [weak self, weak pane] in
            guard let self, let pane, !self.rebuilding, pane !== self.focused, self.all.contains(where: { $0 === pane }) else { return }
            self.onFocus?(pane)
        }
        gtk_widget_add_controller(P(pane.root), controller)
    }

    /// Moves a web view into a pane's stack, keeping it alive on the way.
    private func move(_ view: Widget, to stack: Widget) {
        let parent = O(gtk_widget_get_parent(P(view)))
        if parent == stack { return }
        g_object_ref(raw(view))
        if let parent { gtk_stack_remove(P(parent), P(view)) }
        gtk_stack_add_child(P(stack), P(view))
        g_object_unref(raw(view))
    }

    /// Builds the widgets for the layout. The old GtkPaned go; the panes are kept.
    private func rebuild() {
        rebuilding = true
        defer { rebuilding = false }
        // The old GtkPaned let go of their parts first: one that outlives its removal (accessibility
        // may hold it a moment) would otherwise take its pane out of the new layout when it goes.
        let old = splits.flatMap(\.paneds)
        for p in old {
            g_object_ref(raw(p))
            gtk_paned_set_start_child(P(p), nil)
            gtk_paned_set_end_child(P(p), nil)
        }
        if let top = gtk_widget_get_first_child(P(root)) { gtk_box_remove(P(root), top) }
        for p in old { g_object_unref(raw(p)) }
        splits = []
        let byId = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        func build(_ n: PaneLayout.Node, _ path: [Int]) -> Widget {
            switch n {
            case .pane(let id): return byId[id]!.root
            case .split(let side, let parts, _):
                let widgets = parts.enumerated().map { build($0.element, path + [$0.offset]) }
                // GtkPaned has two children: the parts are chained, each paned holding one part
                // and the rest.
                var paneds: [Widget] = []
                var tail = widgets[widgets.count - 1]
                for w in widgets.dropLast().reversed() {
                    let p = O(gtk_paned_new(side ? GTK_ORIENTATION_HORIZONTAL : GTK_ORIENTATION_VERTICAL))!
                    gtk_widget_add_css_class(P(p), "panes")
                    gtk_paned_set_start_child(P(p), P(w))
                    gtk_paned_set_end_child(P(p), P(tail))
                    gtk_paned_set_shrink_start_child(P(p), 0)
                    gtk_paned_set_shrink_end_child(P(p), 0)
                    paneds.insert(p, at: 0)
                    tail = p
                }
                splits.append((path, side, paneds))
                return tail
            }
        }
        gtk_box_append(P(root), P(build(layout.root, [])))
        mark()
        applyShares()
    }

    /// Sets the dividers to the layout's shares. They need the area's size; before the window
    /// has one (at start) they are set as soon as it does.
    private func applyShares(tries: Int = 0) {
        let width = Double(gtk_widget_get_width(P(root))), height = Double(gtk_widget_get_height(P(root)))
        guard width > 0, height > 0 else {
            if tries < 40 { _ = after(0.05) { [weak self] in self?.applyShares(tries: tries + 1) } }
            return
        }
        let gap = 1.0
        func walk(_ n: PaneLayout.Node, _ path: [Int], _ w: Double, _ h: Double) {
            guard case .split(let side, let parts, let shares) = n,
                  let chain = splits.first(where: { $0.path == path })?.paneds else { return }
            let lengths = PaneLayout.lengths(shares, length: side ? w : h, gap: gap)
            for (i, p) in chain.enumerated() { gtk_paned_set_position(P(p), Int32(lengths[i])) }
            for (i, part) in parts.enumerated() {
                walk(part, path + [i], side ? lengths[i] : w, side ? h : lengths[i])
            }
        }
        walk(layout.root, [], width, height)
    }

    /// Reads the dividers back into the layout, so a rebuild or the session keeps them.
    private func readShares() {
        for s in splits {
            guard let last = s.paneds.last else { continue }
            let length = Double(s.sideBySide ? gtk_widget_get_width(P(last)) : gtk_widget_get_height(P(last)))
            guard length > 0 else { continue }
            var lengths = s.paneds.map { Double(gtk_paned_get_position(P($0))) }
            lengths.append(max(1, length - lengths[lengths.count - 1] - 1))
            guard lengths.allSatisfy({ $0 > 0 }) else { continue }
            layout.setShares(lengths, at: s.path)
        }
    }
}
