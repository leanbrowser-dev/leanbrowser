import CGtk
import Foundation

/// The overview (`go`): every tab of the workspace on screen as cards in columns, over the panes.
/// What goes where comes from `Overview` (Core); this draws it and keeps the selection. The
/// browser hands in the tabs (`source`) and does what a key asks for with the selected one.
final class OverviewPanel {
    let root: Widget
    private let title: Widget
    private let meta: Widget
    private let entry: Widget
    private let modeLabel: Widget
    private let scroll: Widget
    private let board: Widget
    private(set) var isOpen = false
    /// Groups or Jira status; stays as it was when the overview is opened again.
    private(set) var by: Overview.By = .groups
    /// The selected card's tab (`Overview.Item.id`); nil starts at the current tab.
    var selected: Int?
    /// The workspace's name and its tabs in sidebar order, asked for at every rebuild.
    var source: () -> (workspace: String, items: [Overview.Item]) = { ("", []) }
    /// A card was double-clicked.
    var onOpen: ((Int) -> Void)?
    /// The marks of an address (LOCAL, TEST, PROD) as Pango markup, as the sidebar shows them.
    var marks: (String) -> String = { _ in "" }
    private(set) var columns: [Overview.Column] = []
    private var cards: [Int: Widget] = [:]
    private var width = 0
    private var laneCount = 0
    /// The column indexes of each lane on the board, for `h j k l`.
    private var lanes: [[Int]] = []
    /// What the board was last built from, so a sidebar redraw that changed nothing shown is skipped.
    private var built: (workspace: String, items: [Overview.Item])?
    private var cancelRebuild: (() -> Void)?
    private var cancelScroll: (() -> Void)?
    private var theme = ThemeColors.fallback
    private var styled = false
    private let css = gtk_css_provider_new()
    /// The column colours as CSS classes; GTK has no style attribute on a widget.
    private let colorCss = gtk_css_provider_new()
    private var colorKey = ""

    private static let columnWidth = 270.0
    private static let gap = 14.0
    /// Space left and right of the board.
    private static let margin = 16

    init() {
        root = O(gtk_box_new(GTK_ORIENTATION_VERTICAL, 0))!
        gtk_widget_add_css_class(P(root), "overview")
        // So the keys stay here, not with the page under the overview.
        gtk_widget_set_focusable(P(root), 1)

        title = O(gtk_label_new(nil))!
        gtk_widget_add_css_class(P(title), "ov-title")
        gtk_label_set_ellipsize(OpaquePointer(title), PANGO_ELLIPSIZE_END)
        meta = O(gtk_label_new(nil))!
        gtk_widget_add_css_class(P(meta), "ov-meta")
        gtk_label_set_ellipsize(OpaquePointer(meta), PANGO_ELLIPSIZE_END)
        entry = O(gtk_entry_new())!
        gtk_widget_add_css_class(P(entry), "ov-filter")
        gtk_entry_set_placeholder_text(P(entry), "/ filter: title, key, group, status, host")
        gtk_editable_set_width_chars(OpaquePointer(entry), 14)
        gtk_widget_set_hexpand(P(entry), 1)
        modeLabel = O(gtk_label_new(nil))!
        gtk_widget_add_css_class(P(modeLabel), "ov-mode")
        let row = O(gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 12))!
        gtk_box_append(P(row), P(title))
        gtk_box_append(P(row), P(meta))
        gtk_box_append(P(row), P(entry))
        gtk_box_append(P(row), P(modeLabel))
        let keys = O(gtk_label_new("h j k l move · ⏎ open · x close · X close column · Tab group/status · / filter · Esc back"))!
        gtk_widget_add_css_class(P(keys), "ov-keys")
        gtk_label_set_xalign(OpaquePointer(keys), 0)
        gtk_label_set_ellipsize(OpaquePointer(keys), PANGO_ELLIPSIZE_END)
        let top = O(gtk_box_new(GTK_ORIENTATION_VERTICAL, 6))!
        gtk_widget_add_css_class(P(top), "ov-top")
        gtk_box_append(P(top), P(row))
        gtk_box_append(P(top), P(keys))
        gtk_box_append(P(root), P(top))

        // GTK 4 has no signal for a widget's new size, but a drawing area has: this empty one,
        // as wide as the board, tells when the lanes need counting again.
        let sizer = O(gtk_drawing_area_new())!
        gtk_widget_set_hexpand(P(sizer), 1)
        gtk_box_append(P(root), P(sizer))

        board = O(gtk_box_new(GTK_ORIENTATION_HORIZONTAL, Int32(Self.gap)))!
        gtk_widget_set_margin_start(P(board), Int32(Self.margin))
        gtk_widget_set_margin_end(P(board), Int32(Self.margin))
        gtk_widget_set_margin_top(P(board), 14)
        gtk_widget_set_margin_bottom(P(board), 24)
        gtk_widget_set_valign(P(board), GTK_ALIGN_START)
        gtk_widget_set_halign(P(board), GTK_ALIGN_START)
        scroll = O(gtk_scrolled_window_new())!
        gtk_scrolled_window_set_child(P(scroll), P(board))
        // Sideways only when the window is narrower than one column.
        gtk_scrolled_window_set_policy(P(scroll), GTK_POLICY_AUTOMATIC, GTK_POLICY_AUTOMATIC)
        gtk_widget_set_vexpand(P(scroll), 1)
        gtk_box_append(P(root), P(scroll))
        gtk_widget_set_visible(P(root), 0)

        on(entry, "changed") { [weak self] in self?.rebuild() }
        onResize(sizer) { [weak self] w, _ in
            guard let self else { return }
            self.width = w
            if self.isOpen, self.lanes(for: w) != self.laneCount { self.rebuild() }
        }
    }

    // MARK: open and close

    func show() {
        guard !isOpen else { return }
        // Emptied while still closed, so clearing it does not build the board a second time.
        gtk_editable_set_text(OpaquePointer(entry), "")
        isOpen = true
        selected = nil
        gtk_widget_set_visible(P(root), 1)
        rebuild()
        focus()
    }

    func hide() {
        guard isOpen else { return }
        isOpen = false
        cancelRebuild?()
        cancelRebuild = nil
        cancelScroll?()
        gtk_widget_set_visible(P(root), 0)
        // The cards are made again on the next open; no need to keep them meanwhile.
        clearBoard()
        columns = []
        built = nil
    }

    /// Takes the keys, unless the filter field has them.
    func focus() {
        guard isOpen, !filterHasFocus else { return }
        gtk_widget_grab_focus(P(root))
    }

    /// The tabs changed: rebuilt shortly, once for a burst of changes (closing a column, a page
    /// that sets its title several times while it loads).
    func changed() {
        guard isOpen, cancelRebuild == nil else { return }
        cancelRebuild = after(0.05) { [weak self] in
            guard let self else { return }
            self.cancelRebuild = nil
            let now = self.source()
            if let built = self.built, built.workspace == now.workspace, built.items == now.items { return }
            self.rebuild()
        }
    }

    // MARK: filter

    var filterHasFocus: Bool {
        guard let root = gtk_widget_get_root(P(entry)), let f = gtk_root_get_focus(root) else { return false }
        return OpaquePointer(f) == entry || gtk_widget_is_ancestor(f, P(entry)) != 0
    }

    func focusFilter() {
        gtk_widget_grab_focus(P(entry))
        gtk_editable_set_position(OpaquePointer(entry), -1)
    }

    /// Back to the cards; what was typed keeps filtering.
    func leaveFilter() {
        gtk_widget_grab_focus(P(root))
    }

    private var filter: String { String(cString: gtk_editable_get_text(OpaquePointer(entry))) }

    // MARK: selection

    func toggleBy() {
        by = by.other
        rebuild()
    }

    /// `h j k l`: the selection one card or one column further.
    func move(dx: Int, dy: Int) {
        guard let next = Overview.move(from: selected, in: columns, lanes: lanes, dx: dx, dy: dy) else { return }
        select(next)
    }

    /// The column the selected card is in, for `X`.
    var selectedColumn: Overview.Column? {
        selected.flatMap { Overview.column(of: $0, in: columns) }
    }

    /// The card to select once the selected one is closed: the one below it, else the one above,
    /// else nil (the column goes, and the selection starts again at the current tab).
    func neighbourOfSelected() -> Int? {
        guard let id = selected, let column = Overview.column(of: id, in: columns),
              let i = column.cards.firstIndex(where: { $0.id == id }) else { return nil }
        if i + 1 < column.cards.count { return column.cards[i + 1].id }
        return i > 0 ? column.cards[i - 1].id : nil
    }

    private func select(_ id: Int) {
        if let old = selected, let w = cards[old] { gtk_widget_remove_css_class(P(w), "selected") }
        selected = id
        if let w = cards[id] { gtk_widget_add_css_class(P(w), "selected") }
        scrollToSelection()
    }

    /// Scrolls the board just far enough that the selected card is in sight.
    private func scrollToSelection() {
        guard let id = selected, let w = cards[id] else { return }
        var r = graphene_rect_t()
        guard gtk_widget_compute_bounds(P(w), P(board), &r) != 0 else { return }
        let adj = gtk_scrolled_window_get_vadjustment(P(scroll))
        let value = gtk_adjustment_get_value(adj), page = gtk_adjustment_get_page_size(adj)
        // The board's top margin belongs to the content above the first card.
        let top = Double(r.origin.y) + 14 - 8, bottom = Double(r.origin.y + r.size.height) + 14 + 8
        if top < value {
            gtk_adjustment_set_value(adj, top)
        } else if bottom > value + page {
            gtk_adjustment_set_value(adj, bottom - page)
        }
    }

    // MARK: building

    private func lanes(for width: Int) -> Int {
        Overview.laneCount(width: Double(width - 2 * Self.margin), columnWidth: Self.columnWidth, gap: Self.gap)
    }

    private func clearBoard() {
        while let child = gtk_widget_get_first_child(P(board)) { gtk_box_remove(P(board), child) }
        cards = [:]
    }

    /// Makes the board again from the tabs as they are now.
    func rebuild() {
        guard isOpen else { return }
        cancelRebuild?()
        cancelRebuild = nil
        let (workspace, items) = source()
        built = (workspace, items)
        lanes = []
        columns = Overview.columns(items, by: by, filter: filter)
        if selectedColumn == nil {
            selected = Overview.move(from: nil, in: columns, dx: 0, dy: 0)
        }

        let issues = items.filter { $0.issue != nil }.count
        let groups = Set(items.map(\.group)).count
        gtk_label_set_text(OpaquePointer(title), "Overview · " + workspace)
        gtk_label_set_text(OpaquePointer(meta), "\(items.count) \(items.count == 1 ? "tab" : "tabs") · \(issues) Jira \(issues == 1 ? "issue" : "issues") · \(groups) \(groups == 1 ? "group" : "groups")")
        gtk_label_set_text(OpaquePointer(modeLabel), by.label)

        clearBoard()
        styleColors()
        if columns.isEmpty {
            let empty = gtk_label_new(items.isEmpty ? "No tabs" : "No tab matches the filter")
            gtk_widget_add_css_class(empty, "ov-empty")
            gtk_box_append(P(board), empty)
            laneCount = lanes(for: width)
            return
        }
        // Before the first layout the width is not known yet; the drawing area reports it then.
        laneCount = lanes(for: width > 0 ? width : Int(gtk_widget_get_width(P(root))))
        // Heights are guessed from the number of cards: a header and two lines per card.
        let placed = Overview.lanes(count: columns.count, lanes: laneCount) { Double(40 + 46 * self.columns[$0].cards.count) }
        lanes = placed
        for lane in placed where !lane.isEmpty {
            let box = gtk_box_new(GTK_ORIENTATION_VERTICAL, Int32(Self.gap))
            gtk_widget_set_size_request(box, Int32(Self.columnWidth), -1)
            for c in lane { gtk_box_append(P(O(box)), P(column(columns[c]))) }
            gtk_box_append(P(board), box)
        }
        // The new cards have no place on the board until GTK lays them out.
        cancelScroll?()
        cancelScroll = after(0.05) { [weak self] in self?.scrollToSelection() }
    }

    private func column(_ c: Overview.Column) -> Widget {
        let box = O(gtk_box_new(GTK_ORIENTATION_VERTICAL, 0))!
        gtk_widget_add_css_class(P(box), "ov-col")
        gtk_widget_add_css_class(P(box), Self.colorClass(c.color))
        let head = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 8)
        gtk_widget_add_css_class(head, "ov-head")
        let name = gtk_label_new(nil)
        gtk_label_set_markup(OpaquePointer(name), "<b>\(escape(c.name))</b>  <span foreground=\"\(theme.dim.hex)\" size=\"88%\">\(c.cards.count)</span>")
        gtk_label_set_ellipsize(OpaquePointer(name), PANGO_ELLIPSIZE_END)
        gtk_label_set_xalign(OpaquePointer(name), 0)
        gtk_box_append(P(O(head)), name)
        if !c.summary.isEmpty {
            // One label, so a long summary is cut instead of widening the column.
            let fill = theme.sidebar.blend(theme.foreground, 0.08).hex
            let pips = gtk_label_new(nil)
            gtk_label_set_markup(OpaquePointer(pips), c.summary.map {
                "<span foreground=\"\(Self.safe($0.color, theme.dim))\" background=\"\(fill)\"> \($0.count) \(escape($0.label)) </span>"
            }.joined(separator: " "))
            gtk_widget_add_css_class(pips, "ov-pips")
            gtk_label_set_ellipsize(OpaquePointer(pips), PANGO_ELLIPSIZE_END)
            gtk_label_set_xalign(OpaquePointer(pips), 1)
            gtk_widget_set_hexpand(pips, 1)
            gtk_box_append(P(O(head)), pips)
        }
        gtk_box_append(P(box), head)
        let list = gtk_box_new(GTK_ORIENTATION_VERTICAL, 1)
        gtk_widget_add_css_class(list, "ov-cards")
        for card in c.cards { gtk_box_append(P(O(list)), P(self.card(card))) }
        gtk_box_append(P(box), list)
        return box
    }

    private func card(_ c: Overview.Card) -> Widget {
        let box = O(gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 8))!
        gtk_widget_add_css_class(P(box), "ov-card")
        if c.current { gtk_widget_add_css_class(P(box), "current") }
        if !c.live { gtk_widget_add_css_class(P(box), "suspended") }
        if c.id == selected { gtk_widget_add_css_class(P(box), "selected") }
        gtk_widget_set_tooltip_text(P(box), c.full)
        let dot = gtk_label_new(nil)
        gtk_label_set_markup(OpaquePointer(dot), "<span foreground=\"\(Self.safe(c.dot, theme.dim))\" size=\"70%\">●</span>")
        gtk_widget_set_valign(dot, GTK_ALIGN_START)
        gtk_box_append(P(box), dot)
        let text = gtk_box_new(GTK_ORIENTATION_VERTICAL, 1)
        gtk_widget_set_hexpand(text, 1)
        let line = gtk_label_new(nil)
        var markup = marks(c.url)
        markup += c.key.map { "<span font_family=\"monospace\" size=\"88%\" foreground=\"\(theme.dim.hex)\">\(escape($0))</span>  " } ?? ""
        // A suspended tab: italic and a step down from the text colour, as in the sidebar.
        markup += c.live ? escape(c.title)
            : "<span style=\"italic\" foreground=\"\(theme.foreground.blend(theme.sidebar, 0.3).hex)\">\(escape(c.title))</span>"
        gtk_label_set_markup(OpaquePointer(line), markup)
        let detail = gtk_label_new(c.detail)
        gtk_widget_add_css_class(detail, "ov-detail")
        for l in [line, detail] {
            gtk_label_set_xalign(OpaquePointer(l), 0)
            gtk_label_set_ellipsize(OpaquePointer(l), PANGO_ELLIPSIZE_END)
            gtk_label_set_single_line_mode(OpaquePointer(l), 1)
            // Without it a long title asks for its full width and pushes the column wider.
            gtk_label_set_max_width_chars(OpaquePointer(l), 1)
            gtk_widget_set_hexpand(l, 1)
            gtk_box_append(P(O(text)), l)
        }
        gtk_box_append(P(box), text)
        let click = gtk_gesture_click_new()
        let id = c.id
        onPress(O(click)) { [weak self] n in
            guard let self else { return }
            self.select(id)
            self.focus()
            if n >= 2 { self.onOpen?(id) }
        }
        gtk_widget_add_controller(P(box), P(O(click)))
        cards[id] = box
        return box
    }

    // MARK: theme

    /// A colour from outside (the config, Jira) as "#rrggbb", or `fallback` if it is none.
    private static func safe(_ hex: String, _ fallback: RGB) -> String {
        (RGB(hex: hex) ?? fallback).hex
    }

    private static func colorClass(_ hex: String) -> String {
        "ovc-" + (RGB(hex: hex)?.hex.dropFirst() ?? "none")
    }

    /// One class per column colour on the board, loaded only when a new colour turns up.
    private func styleColors() {
        let colors = Set(columns.map { RGB(hex: $0.color)?.hex ?? theme.dim.hex }).sorted()
        let key = colors.joined()
        guard key != colorKey else { return }
        colorKey = key
        let style = colors.map { ".overview .ov-col.ovc-\($0.dropFirst()) { border-top-color: \($0); }" }.joined(separator: "\n")
        gtk_css_provider_load_from_string(colorCss, style)
    }

    /// Colours and font of the theme, as the sidebar and the palette have them.
    func style(_ t: ThemeColors, size: Double, font: String) {
        if !styled, let display = gdk_display_get_default() {
            styled = true
            gtk_style_context_add_provider_for_display(display, OpaquePointer(css), guint(GTK_STYLE_PROVIDER_PRIORITY_APPLICATION))
            gtk_style_context_add_provider_for_display(display, OpaquePointer(colorCss), guint(GTK_STYLE_PROVIDER_PRIORITY_APPLICATION) + 1)
        }
        theme = t
        let raised = t.sidebar.blend(t.foreground, 0.08)
        let faint = t.dim.blend(t.background, 0.35)
        let small = max(9, size - 1.5)
        gtk_css_provider_load_from_string(css, """
        .overview { background: \(t.background.hex); color: \(t.foreground.hex); \(font) font-size: \(size)px; }
        .overview .ov-top { padding: 12px 16px 10px 16px; border-bottom: 1px solid \(raised.hex); }
        .overview .ov-title { font-size: \(size + 2.5)px; font-weight: bold; }
        .overview .ov-meta { color: \(t.dim.hex); font-size: \(small)px; }
        .overview entry.ov-filter { background: \(t.sidebar.hex); color: \(t.foreground.hex); border: 1px solid \(t.selection.hex);
                                    border-radius: 6px; box-shadow: none; outline: none; min-height: 0; padding: 3px 8px;
                                    font-size: \(small)px; caret-color: \(t.accent.hex); }
        .overview entry.ov-filter:focus-within { border-color: \(t.accent.hex); }
        .overview entry.ov-filter text selection { background: \(t.selection.hex); }
        .overview .ov-mode { background: \(t.selection.hex); border-radius: 6px; padding: 1px 9px; font-size: \(small)px; }
        .overview .ov-keys { color: \(faint.hex); font-size: \(max(9, size - 2))px; }
        .overview .ov-empty { color: \(faint.hex); padding: 40px; }
        .overview .ov-col { background: \(t.sidebar.hex); border: 1px solid \(raised.hex); border-top: 3px solid \(t.dim.hex);
                            border-radius: 8px; }
        .overview .ov-head { padding: 7px 10px; font-size: \(small)px; }
        .overview .ov-pips { font-size: \(max(8, size - 3))px; }
        .overview .ov-cards { padding: 0 6px 6px 6px; }
        .overview .ov-card { padding: 5px 7px; border-radius: 5px; border: 1px solid transparent; }
        .overview .ov-card:hover { background: \(raised.hex); }
        .overview .ov-card.current { background: \(t.selection.hex); }
        .overview .ov-card.selected { border-color: \(t.accent.hex); }
        .overview .ov-detail { color: \(t.dim.hex); font-size: \(small)px; }
        """)
        if isOpen { rebuild() }
    }
}
