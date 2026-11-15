import AppKit

/// The text of the notepad. The Vim keys are shared with the other apps (NoteKeys in
/// Sources/Core); this view only translates key events and does the edits they ask for.
final class NoteView: NSTextView, NoteText {
    typealias Mode = NoteMode

    let keys = NoteKeys()
    var mode: Mode { keys.mode }
    /// Called when the mode or the focus changes, to redraw the label.
    var onMode: (() -> Void)? {
        get { keys.onMode }
        set { keys.onMode = newValue }
    }
    /// Called when the keys leave the notepad: `true` closes it, `false` only gives the page the keys.
    var onLeave: ((Bool) -> Void)? {
        get { keys.onLeave }
        set { keys.onLeave = newValue }
    }

    /// Starts in normal mode with nothing selected; called when the notepad gets the keys.
    func reset() {
        keys.field = self
        keys.reset()
    }

    // The label shows whether the notepad has the keys.
    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        DispatchQueue.main.async { [weak self] in self?.onMode?() }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        DispatchQueue.main.async { [weak self] in self?.onMode?() }
        return ok
    }

    override func keyDown(with e: NSEvent) {
        // Cmd shortcuts (copy, paste, select all, undo) work as in any text field.
        if e.modifierFlags.contains(.command) { super.keyDown(with: e); return }
        keys.field = self
        let key: NoteKey
        switch e.keyCode {
        case 53: key = .escape
        case 36, 76: key = .enter
        case 51: key = .backspace
        default:
            if e.modifierFlags.contains(.control) {
                key = .control(e.charactersIgnoringModifiers?.lowercased() ?? "")
            } else if let c = e.characters, let first = c.unicodeScalars.first, first.value < 0xF700 {
                key = .char(c)
            } else {
                key = .other    // arrows, Page Up and the like
            }
        }
        if !keys.handle(key) { super.keyDown(with: e) }
    }

    // MARK: NoteText; NSTextView counts UTF-16, NoteKeys counts Unicode scalars.

    private func utf16(_ scalars: Int, in s: String) -> Int {
        let u = s.unicodeScalars
        let i = u.index(u.startIndex, offsetBy: min(max(0, scalars), u.count))
        return i.utf16Offset(in: s)
    }

    private func scalars(_ utf16: Int, in s: String) -> Int {
        let i = String.Index(utf16Offset: min(utf16, s.utf16.count), in: s)
        return s.unicodeScalars.distance(from: s.unicodeScalars.startIndex, to: i)
    }

    private func nsRange(_ r: Range<Int>, in s: String) -> NSRange {
        let lo = utf16(r.lowerBound, in: s)
        return NSRange(location: lo, length: utf16(r.upperBound, in: s) - lo)
    }

    var text: String { string }

    var selection: Range<Int> {
        let s = string, r = selectedRange()
        let lo = scalars(r.location, in: s)
        return lo..<max(lo, scalars(r.location + r.length, in: s))
    }

    func select(_ range: Range<Int>) {
        let r = nsRange(range, in: string)
        setSelectedRange(r)
        scrollRangeToVisible(r)
    }

    func replace(_ range: Range<Int>, with s: String) {
        let r = nsRange(range, in: string)
        guard shouldChangeText(in: r, replacementString: s) else { return }
        replaceCharacters(in: r, with: s)
        didChangeText()
        breakUndoCoalescing()
    }

    func undoEdit() { undoManager?.undo() }
    func redoEdit() { undoManager?.redo() }

    func copyText(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    func readClipboard(_ done: @escaping (String?) -> Void) {
        done(NSPasteboard.general.string(forType: .string))
    }
}

/// The notepad: a panel at the right edge of the window with one plain text file behind it:
/// `notes.md` in the config folder, or the file named by `noteFile`, which can sit in an
/// Obsidian vault. Nothing is built or read before it is first shown.
final class NotePanel: NSView, NSTextViewDelegate {
    /// `noteFile` from the config; see NoteFile.path.
    var path: String {
        get { note.path }
        set { note.path = newValue }
    }
    private let note = NoteFile()
    /// Called when the mode or the focus changes, so the status line can follow.
    var onMode: (() -> Void)?

    /// The mode of the notepad while it has the keys, else nil.
    var mode: NoteView.Mode? { hasFocus ? text?.mode : nil }

    private(set) var text: NoteView?
    private let label = NSTextField(labelWithString: "")
    private let scroll = NSScrollView()
    private var theme: Theme?
    private var font: NSFont?
    private var saveTimer: Timer?
    private var dirty = false
    /// `true` closes the notepad, `false` hands the keys back to the page.
    var onLeave: ((Bool) -> Void)?

    /// True while the notepad has the keys.
    var hasFocus: Bool { text != nil && window?.firstResponder === text }

    /// Builds the views on first use, reads the file if it changed on disk, and takes the keys.
    func focus() {
        build()
        guard let text else { return }
        // Another file since last time: the setting changed, or a daily note and a new day.
        if note.moved {
            flush()
            note.follow()
            text.string = ""
            text.undoManager?.removeAllActions()
        }
        reloadIfChanged()
        window?.makeFirstResponder(text)
        text.reset()
        updateLabel()
    }

    func apply(_ theme: Theme, font: NSFont) {
        self.theme = theme
        self.font = font
        guard let text else { return }
        wantsLayer = true
        layer?.backgroundColor = theme.sidebar.cgColor
        text.backgroundColor = theme.sidebar
        text.textColor = theme.foreground
        text.insertionPointColor = theme.accent
        text.selectedTextAttributes = [.backgroundColor: theme.selection]
        text.font = font
        updateLabel()
    }

    /// Writes unsaved text now; called when the notepad closes and when Lean quits.
    func flush() {
        saveTimer?.invalidate()
        saveTimer = nil
        guard dirty, let text else { return }
        note.write(text.string)
        dirty = false
    }

    func textDidChange(_ notification: Notification) {
        dirty = true
        saveTimer?.invalidate()
        saveTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: false) { [weak self] _ in self?.flush() }
    }

    private func build() {
        guard text == nil else { return }
        let view = NoteView(frame: NSRect(x: 0, y: 0, width: 300, height: 300))
        view.isRichText = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.textContainerInset = NSSize(width: 8, height: 8)
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.delegate = self
        view.onMode = { [weak self] in self?.updateLabel() }
        view.onLeave = { [weak self] close in self?.onLeave?(close) }
        text = view
        scroll.documentView = view
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        label.lineBreakMode = .byTruncatingTail
        for v in [label, scroll] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 4),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        if let theme, let font { apply(theme, font: font) }
    }

    /// Takes the file's text if it was changed elsewhere (in an editor, say) and nothing typed
    /// here is waiting to be saved.
    private func reloadIfChanged() {
        guard let text, !dirty, let new = note.changedText(current: text.string) else { return }
        text.string = new
        text.undoManager?.removeAllActions()
    }

    /// Above the text: the mode as a filled block while the notepad has the keys, as the status
    /// line shows it too, and the file's name.
    func updateLabel() {
        guard let text, let theme else { return }
        let size = max(10, (font?.pointSize ?? 12) - 1.5)
        let focused = hasFocus
        let fill = !focused ? theme.dim : text.mode == .normal ? theme.insert : text.mode == .insert ? theme.accent : theme.hint
        let out = NSMutableAttributedString(string: " \(focused ? text.mode.rawValue : "NOTES") ", attributes: [
            .foregroundColor: theme.sidebar, .backgroundColor: fill,
            .font: NSFont.monospacedSystemFont(ofSize: size, weight: .bold)])
        out.append(NSAttributedString(string: "   " + note.url.lastPathComponent, attributes: [
            .foregroundColor: theme.dim, .font: NSFont.monospacedSystemFont(ofSize: size, weight: .regular)]))
        label.attributedStringValue = out
        onMode?()
    }
}
