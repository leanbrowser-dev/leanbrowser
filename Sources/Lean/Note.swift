import AppKit

/// The text of the notepad, with a small set of Vim keys. It is an imitation, not Vim: one
/// register (the system clipboard), no counts, no text objects, no command line.
///
/// Normal mode:  h j k l  w b  0 $  gg G     move
///               i a I A o O                  to insert mode
///               x  dd  D  yy  p P            delete, yank, paste (clipboard)
///               u  Ctrl+r                    undo, redo
///               v  V                         select; then y, d or x
///               Esc                          back to the page        q   close the notepad
/// Insert mode:  Esc returns to normal mode; everything else is typed.
final class NoteView: NSTextView {
    enum Mode: String {
        case normal = "NORMAL"
        case insert = "INSERT"
        case visual = "VISUAL"
    }

    private(set) var mode: Mode = .normal {
        didSet { if mode != oldValue { onMode?() } }
    }
    /// Called when the mode changes, to redraw the label.
    var onMode: (() -> Void)?
    /// Called when the keys leave the notepad: `true` closes it, `false` only gives the page the keys.
    var onLeave: ((Bool) -> Void)?
    /// First key of a two-key command (g, d, y).
    private var pending = ""

    /// Starts in normal mode with nothing selected; called when the notepad gets the keys.
    func reset() {
        pending = ""
        collapse()
        mode = .normal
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
        let escape = e.keyCode == 53
        if mode == .insert {
            if escape { mode = .normal } else { super.keyDown(with: e) }
            return
        }
        if escape {
            if mode == .visual { collapse(); mode = .normal }
            else if !pending.isEmpty { pending = "" }
            else { onLeave?(false) }
            return
        }
        guard let key = e.characters, let first = key.unicodeScalars.first else { return }
        // Arrow keys, Page Up and the like move as usual.
        if first.value >= 0xF700 || e.keyCode == 36 || e.keyCode == 51 {
            if mode == .normal, e.keyCode == 36 || e.keyCode == 51 { return }   // Return and Delete type nothing here
            super.keyDown(with: e)
            return
        }
        if e.modifierFlags.contains(.control) {
            if e.charactersIgnoringModifiers == "r" { undoManager?.redo() }
            return
        }
        command(pending + key)
    }

    private func command(_ c: String) {
        pending = ""
        let visual = mode == .visual
        switch c {
        case "g", "d", "y":
            if visual, c != "g" { cutOrCopy(cut: c == "d") } else { pending = c }
        case "h": go(#selector(moveLeft(_:)), #selector(moveLeftAndModifySelection(_:)))
        case "l": go(#selector(moveRight(_:)), #selector(moveRightAndModifySelection(_:)))
        case "j": go(#selector(moveDown(_:)), #selector(moveDownAndModifySelection(_:)))
        case "k": go(#selector(moveUp(_:)), #selector(moveUpAndModifySelection(_:)))
        case "w":
            go(#selector(moveWordForward(_:)), #selector(moveWordForwardAndModifySelection(_:)))
            if !visual { skipSpaces() }
        case "b": go(#selector(moveWordBackward(_:)), #selector(moveWordBackwardAndModifySelection(_:)))
        case "0": go(#selector(moveToBeginningOfParagraph(_:)), #selector(moveToBeginningOfParagraphAndModifySelection(_:)))
        case "$": go(#selector(moveToEndOfParagraph(_:)), #selector(moveToEndOfParagraphAndModifySelection(_:)))
        case "gg": go(#selector(moveToBeginningOfDocument(_:)), #selector(moveToBeginningOfDocumentAndModifySelection(_:)))
        case "G": go(#selector(moveToEndOfDocument(_:)), #selector(moveToEndOfDocumentAndModifySelection(_:)))
        case "v":
            if visual { collapse(); mode = .normal } else { mode = .visual }
        case "V":
            selectParagraph(nil)
            mode = .visual
        case "x":
            if visual { cutOrCopy(cut: true) } else if !atLineEnd { deleteForward(nil) }
        case "D":
            moveToEndOfParagraphAndModifySelection(nil)
            if selectedRange().length > 0 { cut(nil) }
        case "dd":
            selectParagraph(nil)
            if selectedRange().length > 0 { cut(nil) }
        case "yy":
            let at = selectedRange().location
            selectParagraph(nil)
            copy(nil)
            setSelectedRange(NSRange(location: at, length: 0))
        case "p", "P":
            if visual { delete(nil); mode = .normal }
            paste(before: c == "P")
        case "u": undoManager?.undo()
        case "i": insert()
        case "a":
            if !atLineEnd { moveRight(nil) }
            insert()
        case "I":
            moveToBeginningOfParagraph(nil)
            insert()
        case "A":
            moveToEndOfParagraph(nil)
            insert()
        case "o":
            moveToEndOfParagraph(nil)
            insertNewline(nil)
            insert()
        case "O":
            moveToBeginningOfParagraph(nil)
            insertNewline(nil)
            moveUp(nil)
            insert()
        case "q": onLeave?(true)
        default: break
        }
    }

    private func insert() {
        collapse()
        mode = .insert
    }

    /// One motion: plain in normal mode, extending the selection in visual mode.
    private func go(_ plain: Selector, _ extending: Selector) {
        doCommand(by: mode == .visual ? extending : plain)
    }

    private func collapse() {
        let r = selectedRange()
        if r.length > 0 { setSelectedRange(NSRange(location: r.location, length: 0)) }
    }

    private var atLineEnd: Bool {
        let s = string as NSString
        let at = selectedRange().location
        return at >= s.length || s.character(at: at) == 10
    }

    /// After a word motion: on to the start of the next word, as `w` does in Vim.
    private func skipSpaces() {
        let s = string as NSString
        var at = selectedRange().location
        while at < s.length, s.character(at: at) == 32 || s.character(at: at) == 9 { at += 1 }
        setSelectedRange(NSRange(location: at, length: 0))
    }

    private func cutOrCopy(cut: Bool) {
        let start = selectedRange().location
        if selectedRange().length > 0 {
            if cut { self.cut(nil) } else { copy(nil) }
        }
        setSelectedRange(NSRange(location: min(start, (string as NSString).length), length: 0))
        mode = .normal
    }

    /// Pastes the clipboard as plain text. Text that ends with a line end is a whole line and
    /// goes below the current line (above with `before`), as after `yy` in Vim.
    private func paste(before: Bool) {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        if text.hasSuffix("\n") {
            if before {
                moveToBeginningOfParagraph(nil)
            } else {
                moveToEndOfParagraph(nil)
                if selectedRange().location >= (string as NSString).length { insertNewline(nil) } else { moveRight(nil) }
            }
            let at = selectedRange().location
            insertText(text, replacementRange: selectedRange())
            setSelectedRange(NSRange(location: at, length: 0))
        } else {
            if !before, !atLineEnd { moveRight(nil) }
            insertText(text, replacementRange: selectedRange())
        }
    }
}

/// The notepad: a panel at the right edge of the window with one plain text file behind it:
/// `notes.md` in the config folder, or the file named by `noteFile`, which can sit in an
/// Obsidian vault. Nothing is built or read before it is first shown.
final class NotePanel: NSView, NSTextViewDelegate {
    static let standard = Config.dir.appendingPathComponent("notes.md")

    /// `noteFile` from the config: empty for the standard file, else a path. "~" is the home
    /// folder, and date codes as in `date` (%Y-%m-%d) are filled in, for one note a day.
    var path = ""
    /// The file the text on screen belongs to.
    private var file = NotePanel.standard
    /// Called when the mode or the focus changes, so the status line can follow.
    var onMode: (() -> Void)?

    /// The mode of the notepad while it has the keys, else nil.
    var mode: NoteView.Mode? { hasFocus ? text?.mode : nil }

    private func target() -> URL {
        var p = path.trimmingCharacters(in: .whitespaces)
        if p.isEmpty { return NotePanel.standard }
        if p.contains("%") {
            var now = time(nil)
            var parts = tm()
            localtime_r(&now, &parts)
            var out = [CChar](repeating: 0, count: 1024)
            if strftime(&out, out.count, p, &parts) > 0 { p = String(cString: out) }
        }
        return URL(fileURLWithPath: (p as NSString).expandingTildeInPath)
    }

    private(set) var text: NoteView?
    private let label = NSTextField(labelWithString: "")
    private let scroll = NSScrollView()
    private var theme: Theme?
    private var font: NSFont?
    private var saveTimer: Timer?
    private var dirty = false
    /// Modification date of the file as this panel last read or wrote it.
    private var known: Date?
    /// `true` closes the notepad, `false` hands the keys back to the page.
    var onLeave: ((Bool) -> Void)?

    /// True while the notepad has the keys.
    var hasFocus: Bool { text != nil && window?.firstResponder === text }

    /// Builds the views on first use, reads the file if it changed on disk, and takes the keys.
    func focus() {
        build()
        guard let text else { return }
        // Another file since last time: the setting changed, or a daily note and a new day.
        let wanted = target()
        if wanted != file {
            flush()
            file = wanted
            known = nil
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
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Not written atomically: a vault's sync or Obsidian itself may be watching this very file.
        try? Data(text.string.utf8).write(to: file, options: file == NotePanel.standard ? .atomic : [])
        // Lean's own file is private; a file in a vault keeps the vault's permissions.
        if file == NotePanel.standard {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
        known = modified()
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

    private func modified() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
    }

    /// Takes the file's text if it was changed elsewhere (in an editor, say) and nothing typed
    /// here is waiting to be saved.
    private func reloadIfChanged() {
        guard let text, !dirty else { return }
        let now = modified()
        if now == known, known != nil || !text.string.isEmpty { return }
        text.string = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        text.undoManager?.removeAllActions()
        known = now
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
        out.append(NSAttributedString(string: "   " + file.lastPathComponent, attributes: [
            .foregroundColor: theme.dim, .font: NSFont.monospacedSystemFont(ofSize: size, weight: .regular)]))
        label.attributedStringValue = out
        onMode?()
    }
}
