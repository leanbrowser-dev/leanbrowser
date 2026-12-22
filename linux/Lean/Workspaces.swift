import CGtk
import Foundation

/// The row of workspace chips above the sidebar's tab groups. The chip of the workspace on screen
/// is filled; a click switches, a right click offers rename, close and new, a tab dragged from the
/// sidebar onto a chip moves there. Hidden while there is a single workspace.
final class WorkspaceStrip {
    let root: Widget
    var onPick: ((Int) -> Void)?
    var onMenu: ((Int) -> Void)?
    var onDropTab: ((Int) -> Bool)?
    private var shown: [String] = []
    private var active = -1

    /// The chips' own colours; above the theme's stylesheet, so they win over its chip colours.
    private let css = gtk_css_provider_new()

    init() {
        gtk_style_context_add_provider_for_display(gdk_display_get_default(), OpaquePointer(css),
                                                   guint(GTK_STYLE_PROVIDER_PRIORITY_APPLICATION + 1))
        root = O(gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 4))!
        gtk_widget_add_css_class(P(root), "workspaces")
        gtk_widget_set_visible(P(root), 0)
    }

    /// `background` is the text colour of the active chip, which is filled with its own colour.
    func set(names: [String], active: Int, background: String) {
        gtk_widget_set_visible(P(root), names.count > 1 ? 1 : 0)
        let key = names + [background]
        guard key != shown || active != self.active else { return }
        shown = key
        self.active = active
        while let c = gtk_widget_get_first_child(P(root)) { gtk_box_remove(P(root), c) }
        // Each workspace has its own colour, as on the Mac: the active chip is filled with it,
        // the others have their name in it.
        let colors = Grouping.distinctColors(names)
        gtk_css_provider_load_from_string(css, colors.enumerated().map { i, c in
            ".workspaces .chip.ws\(i) { color: \(c); } .workspaces .chip.ws\(i).active { background: \(c); color: \(background); } "
                + ".workspaces .chip.ws\(i):drop(active) { box-shadow: inset 0 0 0 1px \(c); }"
        }.joined(separator: "\n"))
        for (i, name) in names.enumerated() {
            let chip = gtk_label_new(name)
            gtk_label_set_ellipsize(OpaquePointer(chip), PANGO_ELLIPSIZE_END)
            gtk_widget_add_css_class(chip, "chip")
            gtk_widget_add_css_class(chip, "ws\(i)")
            if i == active { gtk_widget_add_css_class(chip, "active") }
            gtk_widget_set_tooltip_text(chip, "\(i + 1) \(name)")
            let click = gtk_gesture_click_new()
            gtk_gesture_single_set_button(P(O(click)), 0)
            onPressed(O(click)) { [weak self] button in
                if button == 3 { self?.onMenu?(i) } else if button == 1 { self?.onPick?(i) }
            }
            gtk_widget_add_controller(chip, P(O(click)))
            let drop = lean_drop_target_new()
            onDrop(O(drop)) { [weak self] _, _ in self?.onDropTab?(i) ?? false }
            gtk_widget_add_controller(chip, P(O(drop)))
            gtk_box_append(P(root), chip)
        }
    }
}

/// pressed of a GtkGestureClick, with the mouse button.
private func onPressed(_ gesture: OpaquePointer?, _ f: @escaping (UInt32) -> Void) {
    final class Holder { let f: (UInt32) -> Void; init(_ f: @escaping (UInt32) -> Void) { self.f = f } }
    let data = Unmanaged.passRetained(Holder(f)).toOpaque()
    let thunk: @convention(c) (OpaquePointer?, Int32, Double, Double, gpointer?) -> Void = { g, _, _, _, d in
        Unmanaged<Holder>.fromOpaque(d!).takeUnretainedValue().f(gtk_gesture_single_get_current_button(g))
    }
    let release: GClosureNotify = { d, _ in if let d { Unmanaged<Holder>.fromOpaque(d).release() } }
    g_signal_connect_data(raw(gesture), "pressed", unsafeBitCast(thunk, to: GCallback.self), data, release, GConnectFlags(rawValue: 0))
}

// MARK: panes and workspaces in the browser

extension Browser {
    /// The sidebar column: the workspace chips above the tab list.
    func makeSideColumn(_ list: Widget) -> Widget {
        let column = O(gtk_box_new(GTK_ORIENTATION_VERTICAL, 0))!
        gtk_widget_add_css_class(P(column), "sidebar")
        gtk_box_append(P(column), P(strip.root))
        gtk_box_append(P(column), P(list))
        gtk_widget_set_vexpand(P(list), 1)
        strip.onPick = { [weak self] i in self?.switchWorkspace(to: i) }
        strip.onMenu = { [weak self] i in self?.workspaceMenu(i) }
        strip.onDropTab = { [weak self] i in
            guard let self, let tab = self.draggedTab, i != self.spaces.index else { return false }
            self.draggedTab = nil
            self.move(tab, toWorkspace: i)
            return true
        }
        panes.onFocus = { [weak self] pane in self?.focus(pane) }
        return column
    }

    /// The pane and workspace actions; true if `action` is one of them.
    func runPanes(_ action: Action, argument: String) -> Bool {
        switch action {
        case .splitRight: split(sideBySide: true)
        case .splitDown: split(sideBySide: false)
        case .paneLeft: focusPane(dx: -1, dy: 0)
        case .paneRight: focusPane(dx: 1, dy: 0)
        case .paneUp: focusPane(dx: 0, dy: -1)
        case .paneDown: focusPane(dx: 0, dy: 1)
        case .paneNext:
            if panes.count > 1, let i = panes.all.firstIndex(where: { $0 === panes.focused }) {
                focus(panes.all[(i + 1) % panes.count])
            }
        case .closePane:
            if panes.count > 1 { closePane(panes.focused) } else { flash("only one pane") }
        case .closeOtherPanes:
            for p in panes.all where p !== panes.focused { closePane(p) }
        case .workspace: openWorkspace(argument)
        case .nextWorkspace: if times > 1 { openWorkspace(String(times)) } else { stepWorkspace(1) }
        case .prevWorkspace: stepWorkspace(-1)
        case .renameWorkspace: renameWorkspace(spaces.index, to: argument)
        case .moveAllToWorkspace:
            // A workspace without tabs does not exist, so the emptied one is closed.
            let from = spaces.index
            guard let i = spaces.find(argument, make: true) else { flash(":wsmoveall needs a workspace: its name or number"); break }
            if i == from {
                flash("the tabs are in that workspace")
            } else if spaces.all[i].tabs.isEmpty {
                // A new name, or a workspace without tabs: the same as giving this one that name.
                let name = spaces.all[i].name
                spaces.all.remove(at: i)
                if i < spaces.index { spaces.index -= 1 }
                renameWorkspace(spaces.index, to: name)
            } else {
                closeWorkspace(from, into: i)
            }
        case .hideWorkspace:
            spaces.all[spaces.index].hidden.toggle()
            flash(spaces.all[spaces.index].hidden ? spaces.currentName + " is left out of the tab search while another workspace is on screen"
                  : spaces.currentName + " is in the tab search again")
            updateStrip()
            saveSession()
        case .closeWorkspace: closeWorkspace(spaces.index)
        case .moveToWorkspace:
            guard let c = current else { break }
            guard let i = spaces.find(argument, make: true) else { flash(":wsmove needs a workspace: its name or number"); break }
            updateStrip()
            if i == spaces.index { flash("the tab is in that workspace") } else { move(c, toWorkspace: i) }
        default: return false
        }
        return true
    }

    // MARK: panes

    func focus(_ pane: Pane) {
        panes.focus(pane)
        if let tab = pane.tab { select(tab) }
    }

    /// Splits the focused pane. The new pane shows the most recently used tab that is not on
    /// screen, or a new tab if every tab is.
    func split(sideBySide: Bool) {
        guard panes.count < PaneLayout.maxPanes else { flash("no more than \(PaneLayout.maxPanes) panes"); return }
        let other = tabs.filter { !panes.isVisible($0) }.max { $0.shown < $1.shown } ?? newTab(url: config.homepage)
        guard panes.split(sideBySide: sideBySide) != nil else { return }
        select(other)
    }

    /// Removes a pane. Its tab stays open in the sidebar.
    func closePane(_ pane: Pane) {
        guard panes.count > 1 else { return }
        let wasFocused = pane === panes.focused
        panes.close(pane)
        if wasFocused, let tab = panes.focused.tab { select(tab) } else { refresh() }
    }

    func focusPane(dx: Double, dy: Double) {
        if let p = panes.nearest(dx: dx, dy: dy) { focus(p) }
    }

    /// The tab to show when `tab` leaves the sidebar: the one the user was on before it, else
    /// the neighbour below, else above; tabs on screen in other panes are skipped.
    func neighbour(of tab: Tab) -> Tab? {
        let order = visibleOrder()
        guard let o = order.firstIndex(where: { $0 === tab }) else { return nil }
        let candidates = (Array(order[(o + 1)...]) + order[..<o].reversed())
            .filter { t in tabs.contains { $0 === t } && !panes.isVisible(t) }
        let before = candidates.filter { $0.shown > .distantPast }.max { $0.shown < $1.shown }
        return before ?? candidates.first
    }

    /// Rebuilds saved splits. False, leaving the single pane, if the layout does not fit the tabs.
    func restoreLayout(_ saved: PaneNode) -> Bool {
        guard let r = PaneLayout.restored(saved, tabCount: tabs.count) else { return false }
        panes.focused.tab = nil
        panes.install(r.layout, focus: r.focused)
        for p in panes.all where p !== panes.focused {
            guard let i = r.tabs[p.id] else { continue }
            let tab = tabs[i]
            tab.shown = Date()
            panes.show(tab, view: liveView(tab), in: p)
        }
        if let i = r.tabs[r.focused] { select(tabs[i]) } else if let first = tabs.first { select(first) }
        return true
    }

    func savedLayout() -> PaneNode? {
        panes.saved { t in self.tabs.firstIndex { $0 === t } }
    }

    // MARK: workspaces

    /// The tabs of every workspace.
    var allTabs: [Tab] {
        spaces.count == 1 ? tabs : spaces.all.enumerated().flatMap { $0.offset == spaces.index ? tabs : $0.element.tabs }
    }

    func updateStrip() {
        strip.set(names: spaces.all.map { $0.hidden ? $0.name + " ⊘" : $0.name }, active: spaces.index, background: theme.background.hex)
    }

    /// The workspace's name for the status line, while the chips are hidden with the sidebar.
    var workspaceTag: String? {
        spaces.count > 1 && gtk_widget_get_visible(P(sideColumn)) == 0 ? "[" + spaces.currentName + "]   " : nil
    }

    /// `:ws name` switches to the workspace, making it if there is none of that name; `:ws 2`
    /// switches by position; `:ws` alone lists them.
    func openWorkspace(_ text: String) {
        if text.trimmingCharacters(in: .whitespaces).isEmpty { flash(spaces.listing); return }
        guard let i = spaces.find(text, make: true) else { flash("no workspace " + text); return }
        updateStrip()
        switchWorkspace(to: i)
    }

    func stepWorkspace(_ delta: Int) {
        guard spaces.count > 1 else { flash("only one workspace; :ws name makes another"); return }
        switchWorkspace(to: (spaces.index + delta + spaces.count) % spaces.count)
    }

    /// Takes the workspace on screen off it and shows another one. Its tabs stay as they are,
    /// live or suspended, so coming back is immediate.
    func switchWorkspace(to i: Int) {
        guard spaces.all.indices.contains(i), i != spaces.index else { return }
        if palette.isOpen { palette.close() }
        if findOpen { endFind(keep: false) }
        let was = spaces.index
        spaces.all[was].tabs = tabs
        spaces.all[was].current = tabs.firstIndex { $0 === current } ?? 0
        spaces.all[was].collapsed = collapsed
        spaces.all[was].layout = savedLayout()
        panes.focused.tab = nil
        panes.reset()
        current = nil
        spaces.index = i
        let next = spaces.all[i]
        spaces.all[i].tabs = []
        tabs = next.tabs
        collapsed = next.collapsed
        updateStrip()
        if tabs.isEmpty {
            select(newTab(url: config.homepage))
        } else if let layout = next.layout, restoreLayout(layout) {
            // The splits are back, with their tabs. A tab moved here since is in none of them.
            if tabs.indices.contains(next.current), !panes.isVisible(tabs[next.current]) { select(tabs[next.current]) }
        } else {
            select(tabs[max(0, min(tabs.count - 1, next.current))])
        }
        if gtk_widget_get_visible(P(strip.root)) == 0 || gtk_widget_get_visible(P(sideColumn)) == 0 { flash("workspace: " + next.name) }
        saveSession()
    }

    /// Selects a tab, switching to its workspace first if it is in another one.
    func reveal(_ tab: Tab) {
        if !tabs.contains(where: { $0 === tab }), let i = spaces.holding(tab, same: { $0 === $1 }) { switchWorkspace(to: i) }
        if tabs.contains(where: { $0 === tab }) { select(tab) }
    }

    /// Moves a tab of the workspace on screen into another one, where it becomes the selected tab.
    func move(_ tab: Tab, toWorkspace i: Int) {
        guard spaces.all.indices.contains(i), i != spaces.index, tabs.contains(where: { $0 === tab }) else { return }
        // A tab shown in another pane takes that pane with it.
        if let pane = panes.pane(showing: tab), pane !== panes.focused { closePane(pane) }
        let next = neighbour(of: tab)
        tabs.removeAll { $0 === tab }
        spaces.all[i].tabs.append(tab)
        spaces.all[i].current = spaces.all[i].tabs.count - 1
        // The saved splits name tabs by position; the moved tab is added at the end, so they hold.
        if tab === current {
            current = nil
            panes.focused.tab = nil
            if next == nil, panes.count > 1 {
                closePane(panes.focused)
            } else {
                select(next ?? newTab(url: config.homepage))
            }
        } else {
            refresh()
        }
        flash("moved to " + spaces.all[i].name)
        saveSession()
    }

    func renameWorkspace(_ i: Int, to text: String) {
        if let problem = spaces.rename(i, to: text) { flash(problem); return }
        updateStrip()
        updateStatus()
        saveSession()
    }

    /// Closes a workspace; its tabs move to the one before it (the first one's to the second).
    func closeWorkspace(_ i: Int, into target: Int? = nil) {
        guard spaces.all.indices.contains(i) else { return }
        guard spaces.count > 1 else { flash("the only workspace stays"); return }
        let into = target ?? WorkspaceList<Tab>.closeTarget(i)
        guard spaces.all.indices.contains(into), into != i else { return }
        if i == spaces.index { switchWorkspace(to: into) }
        let moved = spaces.all[i].tabs
        if into == spaces.index { tabs.append(contentsOf: moved) } else { spaces.all[into].tabs.append(contentsOf: moved) }
        let name = spaces.all[into].name
        spaces.all.remove(at: i)
        if i < spaces.index { spaces.index -= 1 }
        updateStrip()
        refresh()
        flash("\(moved.count) tab\(moved.count == 1 ? "" : "s") moved to " + name)
        saveSession()
    }

    /// Right click on a chip: rename, close or a new workspace, offered in the palette.
    func workspaceMenu(_ i: Int) {
        guard spaces.all.indices.contains(i) else { return }
        let name = spaces.all[i].name
        let into = spaces.all.indices.contains(WorkspaceList<Tab>.closeTarget(i)) ? spaces.all[WorkspaceList<Tab>.closeTarget(i)].name : ""
        let items = [
            PaletteItem(title: "Rename…", detail: name) { [weak self] in self?.askWorkspaceName(i) },
            PaletteItem(title: "Close", detail: "tabs move to " + into) { [weak self] in self?.closeWorkspace(i) },
            PaletteItem(title: "New workspace…", detail: "") { [weak self] in self?.askWorkspaceName(nil) },
        ]
        palette.show(placeholder: "Workspace " + name, items: { typed in
            let q = typed.lowercased()
            return items.filter { q.isEmpty || $0.title.lowercased().contains(q) }
        }, fallback: nil)
    }

    /// Asks for a name in the palette: for a new workspace (nil) or to rename one.
    func askWorkspaceName(_ i: Int?) {
        palette.show(placeholder: i == nil ? "New workspace: name" : "Rename workspace", text: i.map { spaces.all[$0].name } ?? "",
                     items: { _ in [] }, fallback: { [weak self] text in
            guard let self else { return }
            if let i {
                self.renameWorkspace(i, to: text)
            } else if Int(text.trimmingCharacters(in: .whitespaces)) != nil {
                self.flash("a workspace name is text, not a number")
            } else {
                self.openWorkspace(text)
            }
        })
    }

    /// The tab search also finds the tabs of the other workspaces, each row with the workspace's
    /// tag at its end; typing the workspace's name finds them too. Picking one switches there.
    func otherWorkspaceItems(_ query: String) -> [PaletteItem] {
        var items: [PaletteItem] = []
        // A hidden workspace is left out: its tabs are only found while it is on screen itself.
        for (i, w) in spaces.all.enumerated() where i != spaces.index && !w.hidden {
            items += w.tabs.compactMap { tab in tabItem(tab, workspace: i, query: query) { [weak self] in self?.reveal(tab) } }
        }
        return items
    }
}
