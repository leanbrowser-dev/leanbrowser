import CGtk

/// One line of the palette.
struct PaletteItem {
    let title: String
    let detail: String
    let run: () -> Void
    /// Index into a list the caller keeps (the downloads palette), else -1.
    var tag: Int = -1
    /// Sign in front of the row in its colour (the tab search: the sidebar's dot or Jira sign).
    var sign: (text: String, color: String)?
    /// Pango markup between the sign and the title: the marks of test and production systems.
    var lead = ""
    /// Pango markup at the right end of the row: the workspace a tab is in.
    var trailing = ""
}

/// The open/search overlay: a text field and the matching lines below it. The caller supplies
/// the lines for what was typed and what Return does when no line is picked.
final class Palette {
    let root: Widget
    private let entry: Widget
    private let list: Widget
    private var items: [PaletteItem] = []
    private var source: (String) -> [PaletteItem] = { _ in [] }
    private var fallback: ((String) -> Void)?
    private(set) var isOpen = false
    var onClose: (() -> Void)?
    /// Colour of the second column (the detail), set with the theme.
    var dim = "#928374"

    init() {
        root = O(gtk_box_new(GTK_ORIENTATION_VERTICAL, 0))!
        entry = O(gtk_entry_new())!
        list = O(gtk_list_box_new())!
        gtk_widget_add_css_class(P(root), "palette")
        gtk_widget_set_halign(P(root), GTK_ALIGN_CENTER)
        gtk_widget_set_valign(P(root), GTK_ALIGN_START)
        gtk_widget_set_margin_top(P(root), 90)
        gtk_widget_set_size_request(P(root), 760, -1)
        gtk_list_box_set_selection_mode(P(list), GTK_SELECTION_BROWSE)
        gtk_box_append(P(root), P(entry))
        gtk_box_append(P(root), P(list))
        gtk_widget_set_visible(P(root), 0)
        on(entry, "changed") { [weak self] in self?.update() }
        on(entry, "activate") { [weak self] in self?.activate() }
        onRow(list) { [weak self] row in
            guard let self, let row else { return }
            self.run(Int(gtk_list_box_row_get_index(P(row))))
        }
    }

    func show(placeholder: String, text: String = "", items: @escaping (String) -> [PaletteItem],
              fallback: ((String) -> Void)?) {
        source = items
        self.fallback = fallback
        isOpen = true
        gtk_entry_set_placeholder_text(P(entry), placeholder)
        gtk_editable_set_text(OpaquePointer(entry), text)
        gtk_widget_set_visible(P(root), 1)
        update()
        gtk_widget_grab_focus(P(entry))
        gtk_editable_set_position(OpaquePointer(entry), -1)
    }

    /// Whether the cursor is in the field. A tab shown behind it or a click into the page can take it.
    var hasFocus: Bool {
        guard let root = gtk_widget_get_root(P(entry)), let f = gtk_root_get_focus(root) else { return false }
        return OpaquePointer(f) == entry || gtk_widget_is_ancestor(f, P(entry)) != 0
    }

    /// Gives the field the cursor back, behind what was typed so far. True if it had lost it.
    @discardableResult
    func takeFocus() -> Bool {
        guard isOpen, !hasFocus else { return false }
        gtk_widget_grab_focus(P(entry))
        gtk_editable_set_position(OpaquePointer(entry), -1)
        return true
    }

    /// Hands the key `controller` is handling to the field, which has the cursor again: the key
    /// was on its way to the page and is typed here instead.
    func forwardKey(_ controller: OpaquePointer?) {
        let text = gtk_editable_get_delegate(OpaquePointer(entry)).map { OpaquePointer($0) } ?? entry
        _ = gtk_event_controller_key_forward(controller, P(text))
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        gtk_widget_set_visible(P(root), 0)
        onClose?()
    }

    /// The highlighted line.
    var selectedItem: PaletteItem? {
        guard let row = gtk_list_box_get_selected_row(P(list)) else { return nil }
        let i = Int(gtk_list_box_row_get_index(row))
        return i >= 0 && i < items.count ? items[i] : nil
    }

    /// Ctrl+J / Ctrl+K: the next or previous line.
    func moveSelection(_ by: Int) {
        guard !items.isEmpty else { return }
        let now = gtk_list_box_get_selected_row(P(list)).map { Int(gtk_list_box_row_get_index($0)) } ?? -1
        let next = max(0, min(items.count - 1, now + by))
        gtk_list_box_select_row(P(list), gtk_list_box_get_row_at_index(P(list), Int32(next)))
    }

    private var text: String { String(cString: gtk_editable_get_text(OpaquePointer(entry))) }

    /// Asks the source again for the same text, for lines that arrived later (the Jira search).
    /// The highlighted line stays where it was.
    func reload() {
        guard isOpen else { return }
        let at = gtk_list_box_get_selected_row(P(list)).map { Int(gtk_list_box_row_get_index($0)) } ?? 0
        update()
        if at > 0, at < items.count { gtk_list_box_select_row(P(list), gtk_list_box_get_row_at_index(P(list), Int32(at))) }
    }

    private func update() {
        items = Array(source(text).prefix(40))
        gtk_list_box_remove_all(P(list))
        for item in items {
            let label = gtk_label_new(nil)
            var markup = item.sign.map { "<span foreground=\"\($0.color)\" size=\"80%\">\(escape($0.text))</span>  " } ?? ""
            markup += item.lead + escape(item.title)
            markup += item.detail.isEmpty ? "" : "   <span foreground=\"\(dim)\" size=\"88%\">\(escape(item.detail))</span>"
            gtk_label_set_markup(OpaquePointer(label), markup)
            gtk_label_set_xalign(OpaquePointer(label), 0)
            gtk_label_set_ellipsize(OpaquePointer(label), PANGO_ELLIPSIZE_END)
            if item.trailing.isEmpty {
                gtk_list_box_append(P(list), label)
                continue
            }
            // The tag keeps its width at the right end; the text in front of it is what gets cut.
            let row = O(gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 10))
            gtk_widget_set_hexpand(label, 1)
            let end = gtk_label_new(nil)
            gtk_label_set_markup(OpaquePointer(end), item.trailing)
            gtk_box_append(P(row), label)
            gtk_box_append(P(row), end)
            gtk_list_box_append(P(list), P(row))
        }
        gtk_widget_set_visible(P(list), items.isEmpty ? 0 : 1)
        if !items.isEmpty { gtk_list_box_select_row(P(list), gtk_list_box_get_row_at_index(P(list), 0)) }
    }

    private func activate() {
        if let row = gtk_list_box_get_selected_row(P(list)) {
            run(Int(gtk_list_box_row_get_index(row)))
        } else {
            let t = text
            close()
            if !t.isEmpty { fallback?(t) }
        }
    }

    private func run(_ i: Int) {
        guard i >= 0, i < items.count else { return }
        let item = items[i]
        close()
        item.run()
    }
}

/// Text made safe for Pango markup.
func escape(_ s: String) -> String {
    takeString(g_markup_escape_text(s, -1)) ?? ""
}
