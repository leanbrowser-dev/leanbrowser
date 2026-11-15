import CGtk
import Foundation

/// The notepad at the right edge, as on the Mac: a GtkTextView with the shared Vim keys
/// (NoteKeys) and the shared file handling (NoteFile) behind it.
final class NotePanel: NoteText {
    let root: Widget
    private let label: Widget
    private let view: Widget
    private let buffer: OpaquePointer
    let keys = NoteKeys()
    let file = NoteFile()
    var theme = ThemeColors.fallback
    /// Called when the mode or the focus changes, so the status line can follow.
    var onMode: (() -> Void)?
    private var dirty = false
    private var loading = false
    private var cancelSave: (() -> Void)?

    init() {
        root = O(gtk_box_new(GTK_ORIENTATION_VERTICAL, 0))!
        gtk_widget_add_css_class(P(root), "note")
        label = O(gtk_label_new(nil))!
        gtk_label_set_xalign(OpaquePointer(label), 0)
        gtk_label_set_ellipsize(OpaquePointer(label), PANGO_ELLIPSIZE_END)
        gtk_widget_add_css_class(P(label), "note-label")
        view = O(gtk_text_view_new())!
        gtk_text_view_set_wrap_mode(P(view), GTK_WRAP_WORD_CHAR)
        gtk_text_view_set_left_margin(P(view), 8)
        gtk_text_view_set_right_margin(P(view), 8)
        gtk_text_view_set_top_margin(P(view), 4)
        gtk_text_view_set_bottom_margin(P(view), 8)
        buffer = O(gtk_text_view_get_buffer(P(view)))!
        let scroll = gtk_scrolled_window_new()
        gtk_scrolled_window_set_child(OpaquePointer(scroll), P(view))
        gtk_scrolled_window_set_policy(OpaquePointer(scroll), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC)
        gtk_widget_set_vexpand(scroll, 1)
        gtk_box_append(P(root), P(label))
        gtk_box_append(P(root), scroll)
        gtk_widget_set_visible(P(root), 0)

        keys.field = self
        keys.onMode = { [weak self] in self?.updateLabel() }
        on(buffer, "changed") { [weak self] in self?.changed() }
        on1(view, "notify::has-focus") { [weak self] _ in self?.updateLabel() }
    }

    var isVisible: Bool { gtk_widget_get_visible(P(root)) != 0 }
    /// True while the notepad has the keys.
    var hasFocus: Bool { gtk_widget_has_focus(P(view)) != 0 }
    /// The mode of the notepad while it has the keys, else nil.
    var mode: NoteMode? { hasFocus ? keys.mode : nil }

    /// Shows the notepad, reads the file if it changed on disk, and takes the keys.
    func focus() {
        gtk_widget_set_visible(P(root), 1)
        // Another file since last time: the setting changed, or a daily note and a new day.
        if file.moved {
            flush()
            file.follow()
            load("")
        }
        if !dirty, let new = file.changedText(current: text) { load(new) }
        gtk_widget_grab_focus(P(view))
        keys.reset()
        updateLabel()
    }

    func hide() {
        flush()
        gtk_widget_set_visible(P(root), 0)
    }

    /// Writes unsaved text now; called when the notepad closes and when Lean quits.
    func flush() {
        cancelSave?()
        cancelSave = nil
        guard dirty else { return }
        file.write(text)
        dirty = false
    }

    private func changed() {
        if loading { return }
        dirty = true
        cancelSave?()
        cancelSave = after(1) { [weak self] in self?.flush() }
    }

    /// New text from the file, not undoable.
    private func load(_ s: String) {
        loading = true
        gtk_text_buffer_begin_irreversible_action(P(buffer))
        gtk_text_buffer_set_text(P(buffer), s, -1)
        gtk_text_buffer_end_irreversible_action(P(buffer))
        loading = false
        select(0..<0)
    }

    /// The key as NoteKeys sees it; false lets the text view handle it.
    func handleKey(_ keyval: UInt32, _ state: UInt32) -> Bool {
        let key: NoteKey
        switch keyval {
        case 0xff1b: key = .escape
        case 0xff0d, 0xff8d: key = .enter
        case 0xff08: key = .backspace
        case 0xff09: key = .char("\t")
        default:
            let u = gdk_keyval_to_unicode(keyval)
            if state & GDK_CONTROL_MASK.rawValue != 0 {
                let c = gdk_keyval_to_unicode(gdk_keyval_to_lower(keyval))
                key = .control(Unicode.Scalar(c).map { String(Character($0)) } ?? "")
            } else if u >= 32, u != 127, let s = Unicode.Scalar(u) {
                key = .char(String(Character(s)))
            } else {
                key = .other
            }
        }
        return keys.handle(key)
    }

    /// Above the text: the mode as a filled block while the notepad has the keys, and the file's name.
    func updateLabel() {
        let t = theme
        let focused = hasFocus
        let fill = !focused ? t.dim : keys.mode == .normal ? t.insert : keys.mode == .insert ? t.accent : t.hint
        let name = file.url.lastPathComponent
        let markup = "<span background=\"\(fill.hex)\" foreground=\"\(t.sidebar.hex)\"><b> \(focused ? keys.mode.rawValue : "NOTES") </b></span>"
            + "   <span foreground=\"\(t.dim.hex)\">\(escape(name))</span>"
        gtk_label_set_markup(OpaquePointer(label), markup)
        onMode?()
    }

    // MARK: NoteText; GTK's offsets count characters, as NoteKeys does.

    private func iter(_ offset: Int) -> GtkTextIter {
        var it = GtkTextIter()
        gtk_text_buffer_get_iter_at_offset(P(buffer), &it, Int32(offset))
        return it
    }

    var text: String {
        var a = GtkTextIter(), b = GtkTextIter()
        gtk_text_buffer_get_bounds(P(buffer), &a, &b)
        return takeString(gtk_text_buffer_get_text(P(buffer), &a, &b, 1)) ?? ""
    }

    var selection: Range<Int> {
        var a = GtkTextIter(), b = GtkTextIter()
        gtk_text_buffer_get_selection_bounds(P(buffer), &a, &b)
        let lo = Int(gtk_text_iter_get_offset(&a)), hi = Int(gtk_text_iter_get_offset(&b))
        return min(lo, hi)..<max(lo, hi)
    }

    func select(_ range: Range<Int>) {
        var a = iter(range.lowerBound), b = iter(range.upperBound)
        gtk_text_buffer_select_range(P(buffer), &a, &b)
        gtk_text_view_scroll_mark_onscreen(P(view), gtk_text_buffer_get_insert(P(buffer)))
    }

    func replace(_ range: Range<Int>, with s: String) {
        gtk_text_buffer_begin_user_action(P(buffer))
        var a = iter(range.lowerBound), b = iter(range.upperBound)
        gtk_text_buffer_delete(P(buffer), &a, &b)
        gtk_text_buffer_insert(P(buffer), &a, s, -1)
        gtk_text_buffer_end_user_action(P(buffer))
    }

    func undoEdit() { gtk_text_buffer_undo(P(buffer)) }
    func redoEdit() { gtk_text_buffer_redo(P(buffer)) }

    func copyText(_ s: String) { gdk_clipboard_set_text(gtk_widget_get_clipboard(P(view)), s) }

    func readClipboard(_ done: @escaping (String?) -> Void) { clipboardText(view, done) }
}
