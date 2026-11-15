import Foundation

// The notepad's behaviour, shared by every app: the Vim keys and the file behind it. Each app
// only shows a text field (NoteText) and translates its key events into NoteKey.

enum NoteMode: String {
    case normal = "NORMAL"
    case insert = "INSERT"
    case visual = "VISUAL"
}

/// A key as the notepad sees it.
enum NoteKey: Equatable {
    /// A typed character, Shift applied.
    case char(String)
    /// Ctrl plus a letter, in lower case.
    case control(String)
    case escape, enter, backspace
    /// Arrows, Page Up and the like; always left to the text field.
    case other
}

/// What the notepad needs from the system's text field. Positions count Unicode scalars, which
/// are GTK's character offsets; the Mac converts from UTF-16.
protocol NoteText: AnyObject {
    var text: String { get }
    /// The cursor (an empty range) or the selection.
    var selection: Range<Int> { get }
    func select(_ range: Range<Int>)
    /// Replaces a range as one undoable step.
    func replace(_ range: Range<Int>, with s: String)
    func undoEdit()
    func redoEdit()
    func copyText(_ s: String)
    func readClipboard(_ done: @escaping (String?) -> Void)
}

/// A small set of Vim keys. It is an imitation, not Vim: one register (the system clipboard),
/// no counts, no text objects, no command line.
///
/// Normal mode:  h j k l  w b  0 $  gg G     move
///               i a I A o O                  to insert mode
///               x  dd  D  yy  p P            delete, yank, paste (clipboard)
///               u  Ctrl+r                    undo, redo
///               v  V                         select; then y, d or x
///               Esc                          back to the page        q   close the notepad
/// Insert mode:  Esc returns to normal mode; everything else is typed.
final class NoteKeys {
    weak var field: NoteText?

    private(set) var mode: NoteMode = .normal {
        didSet { if mode != oldValue { onMode?() } }
    }
    /// Called when the mode changes, to redraw the label.
    var onMode: (() -> Void)?
    /// Called when the keys leave the notepad: `true` closes it, `false` only gives the page the keys.
    var onLeave: ((Bool) -> Void)?

    /// First key of a two-key command (g, d, y).
    private var pending = ""
    /// Visual mode: where the selection started and where the cursor is; `linewise` after V.
    private var anchor = 0
    private var head = 0
    private var linewise = false
    /// The column j and k keep across shorter lines, as in Vim.
    private var column: Int?
    /// The text as scalars, read once per key.
    private var s: [Unicode.Scalar] = []

    /// Starts in normal mode with nothing selected; called when the notepad gets the keys.
    func reset() {
        pending = ""
        collapse()
        mode = .normal
    }

    /// Handles a key; false means the text field should handle it itself.
    func handle(_ key: NoteKey) -> Bool {
        guard let field else { return false }
        if mode == .insert {
            if key == .escape { mode = .normal; return true }
            return false
        }
        switch key {
        case .escape:
            if mode == .visual { collapse(); mode = .normal }
            else if !pending.isEmpty { pending = "" }
            else { onLeave?(false) }
            return true
        case .enter, .backspace:
            return true     // they type nothing outside insert mode
        case .other:
            column = nil
            return false
        case .control(let c):
            if c == "r" { field.redoEdit(); return true }
            return false
        case .char(let c):
            s = Array(field.text.unicodeScalars)
            command(pending + c, field)
            return true
        }
    }

    // MARK: commands

    private func command(_ c: String, _ f: NoteText) {
        pending = ""
        let visual = mode == .visual
        let at = visual ? min(head, s.count) : min(f.selection.lowerBound, s.count)
        if c != "j", c != "k" { column = nil }
        switch c {
        case "g", "d", "y":
            if visual, c != "g" { take(cut: c == "d", f) } else { pending = c }
        case "h": move(max(lineStart(at), at - 1), f)
        case "l": move(min(lineEnd(at), at + 1), f)
        case "j", "k": move(vertical(at, down: c == "j"), f)
        case "w": move(wordForward(at), f)
        case "b": move(wordBackward(at), f)
        case "0": move(lineStart(at), f)
        case "$": move(lineEnd(at), f)
        case "gg": move(0, f)
        case "G": move(s.count, f)
        case "v", "V":
            let lines = c == "V"
            if visual, linewise == lines {
                collapse()
                mode = .normal
            } else {
                if !visual { anchor = at; head = at }
                linewise = lines
                mode = .visual
                showSelection(f)
            }
        case "x":
            if visual { take(cut: true, f) } else if !isLineEnd(at) { f.replace(at..<at + 1, with: "") }
        case "D":
            let end = lineEnd(at)
            if end > at {
                f.copyText(string(at..<end))
                f.replace(at..<end, with: "")
            }
        case "dd":
            guard !s.isEmpty else { break }
            let start = lineStart(at), end = lineEnd(at)
            f.copyText(string(start..<end) + "\n")
            // The line with its line end; the last line takes the line end before it.
            var range = start..<end
            if end < s.count { range = start..<end + 1 } else if start > 0 { range = start - 1..<end }
            f.replace(range, with: "")
            s = Array(f.text.unicodeScalars)
            let p = lineStart(min(range.lowerBound, s.count))
            f.select(p..<p)
        case "yy":
            f.copyText(string(lineStart(at)..<lineEnd(at)) + "\n")
        case "p", "P":
            var at = at
            if visual {
                let r = f.selection
                f.replace(r, with: "")
                at = r.lowerBound
                f.select(at..<at)
                linewise = false
                mode = .normal
                s = Array(f.text.unicodeScalars)
            }
            paste(at: at, before: c == "P", f)
        case "u": f.undoEdit()
        case "i": insert(at, f)
        case "a": insert(isLineEnd(at) ? at : at + 1, f)
        case "I": insert(lineStart(at), f)
        case "A": insert(lineEnd(at), f)
        case "o":
            let end = lineEnd(at)
            f.replace(end..<end, with: "\n")
            insert(end + 1, f)
        case "O":
            let start = lineStart(at)
            f.replace(start..<start, with: "\n")
            insert(start, f)
        case "q": onLeave?(true)
        default: break
        }
    }

    /// A motion: moves the cursor, or in visual mode the selection's moving end.
    private func move(_ p: Int, _ f: NoteText) {
        if mode == .visual {
            head = p
            showSelection(f)
        } else {
            f.select(p..<p)
        }
    }

    private func insert(_ p: Int, _ f: NoteText) {
        f.select(p..<p)
        mode = .insert
    }

    private func collapse() {
        guard let f = field else { return }
        let r = f.selection
        let p = mode == .visual ? min(head, r.upperBound) : r.lowerBound
        if !r.isEmpty || mode == .visual { f.select(p..<p) }
        linewise = false
    }

    /// Visual mode selects from anchor to cursor, the character under the cursor included; after
    /// V whole lines with their line ends.
    private func showSelection(_ f: NoteText) {
        let lo = min(anchor, head), hi = max(anchor, head)
        if linewise {
            let end = lineEnd(hi)
            f.select(lineStart(lo)..<(end < s.count ? end + 1 : end))
        } else {
            f.select(lo..<min(hi + 1, s.count))
        }
    }

    /// Visual y, d and x: copies (and cuts) the selection, then back to normal mode.
    private func take(cut: Bool, _ f: NoteText) {
        var r = f.selection
        var p = r.lowerBound
        if !r.isEmpty {
            var copied = string(r)
            // Whole lines always end with a line end, so p pastes them as lines, even the last one.
            if linewise, !copied.hasSuffix("\n") {
                copied += "\n"
                if r.lowerBound > 0 { r = r.lowerBound - 1..<r.upperBound }
            }
            f.copyText(copied)
            if cut {
                f.replace(r, with: "")
                s = Array(f.text.unicodeScalars)
                if linewise { p = lineStart(min(r.lowerBound, s.count)) }
            }
        }
        f.select(p..<p)
        linewise = false
        mode = .normal
    }

    /// Pastes the clipboard as plain text. Text that ends with a line end is a whole line and
    /// goes below the current line (above with `before`), as after `yy` in Vim.
    private func paste(at: Int, before: Bool, _ f: NoteText) {
        f.readClipboard { [weak self, weak f] clip in
            guard let self, let f, let clip, !clip.isEmpty else { return }
            self.s = Array(f.text.unicodeScalars)
            let at = min(at, self.s.count)
            if clip.hasSuffix("\n") {
                if before {
                    let p = self.lineStart(at)
                    f.replace(p..<p, with: clip)
                    f.select(p..<p)
                } else {
                    let end = self.lineEnd(at)
                    if end < self.s.count {
                        f.replace(end + 1..<end + 1, with: clip)
                        f.select(end + 1..<end + 1)
                    } else {
                        f.replace(end..<end, with: "\n" + clip.dropLast())
                        f.select(end + 1..<end + 1)
                    }
                }
            } else {
                let p = !before && !self.isLineEnd(at) ? at + 1 : at
                f.replace(p..<p, with: clip)
                let after = p + clip.unicodeScalars.count
                f.select(after..<after)
            }
        }
    }

    // MARK: positions

    private func string(_ r: Range<Int>) -> String {
        var v = String.UnicodeScalarView()
        v.append(contentsOf: s[max(0, r.lowerBound)..<min(r.upperBound, s.count)])
        return String(v)
    }

    private func isLineEnd(_ p: Int) -> Bool { p >= s.count || s[p] == "\n" }

    private func lineStart(_ p: Int) -> Int {
        var i = min(p, s.count)
        while i > 0, s[i - 1] != "\n" { i -= 1 }
        return i
    }

    private func lineEnd(_ p: Int) -> Int {
        var i = p
        while i < s.count, s[i] != "\n" { i += 1 }
        return i
    }

    /// j and k: the same column on the next or previous line, or its end if it is shorter.
    private func vertical(_ p: Int, down: Bool) -> Int {
        let start = lineStart(p)
        let col = column ?? p - start
        column = col
        if down {
            let end = lineEnd(p)
            guard end < s.count else { return p }
            return min(end + 1 + col, lineEnd(end + 1))
        }
        guard start > 0 else { return p }
        let prevStart = lineStart(start - 1)
        return min(prevStart + col, start - 1)
    }

    /// 0 for spaces and line ends, 1 for letters, digits and _, 2 for everything else.
    private func kind(_ c: Unicode.Scalar) -> Int {
        if c.properties.isWhitespace { return 0 }
        if c == "_" || c.properties.isAlphabetic || ("0"..."9").contains(c) { return 1 }
        return 2
    }

    /// w: past the rest of the word and the spaces after it.
    private func wordForward(_ p: Int) -> Int {
        var i = p
        guard i < s.count else { return i }
        let k = kind(s[i])
        if k != 0 { while i < s.count, kind(s[i]) == k { i += 1 } }
        while i < s.count, kind(s[i]) == 0 { i += 1 }
        return i
    }

    /// b: back to the start of this or the previous word.
    private func wordBackward(_ p: Int) -> Int {
        var i = min(p, s.count)
        while i > 0, kind(s[i - 1]) == 0 { i -= 1 }
        guard i > 0 else { return 0 }
        let k = kind(s[i - 1])
        while i > 0, kind(s[i - 1]) == k { i -= 1 }
        return i
    }
}

/// The file behind the notepad: `notes.md` in the config folder, or the file named by
/// `noteFile`, which can sit in an Obsidian vault.
final class NoteFile {
    static let standard = Config.dir.appendingPathComponent("notes.md")

    /// `noteFile` from the config: empty for the standard file, else a path. "~" is the home
    /// folder, and date codes as in `date` (%Y-%m-%d) are filled in, for one note a day.
    var path = ""
    /// The file the text on screen belongs to.
    private(set) var url = NoteFile.standard
    /// Modification date of the file as it was last read or written.
    private var known: Date?

    /// The file the setting names now.
    func target() -> URL {
        var p = path.trimmingCharacters(in: .whitespaces)
        if p.isEmpty { return NoteFile.standard }
        if p.contains("%") {
            var now = time(nil)
            var parts = tm()
            localtime_r(&now, &parts)
            var out = [CChar](repeating: 0, count: 1024)
            if strftime(&out, out.count, p, &parts) > 0 { p = String(cString: out) }
        }
        return URL(fileURLWithPath: (p as NSString).expandingTildeInPath)
    }

    /// True when the setting changed or a daily note has a new day. Save the old text first,
    /// then call `follow()` and empty the text field.
    var moved: Bool { target() != url }

    func follow() {
        url = target()
        known = nil
    }

    /// The file's text if it changed on disk (in an editor, say) since it was last read or
    /// written, else nil. `current` is the text on screen; only call this with nothing unsaved.
    func changedText(current: String) -> String? {
        let now = modified()
        if now == known, known != nil || !current.isEmpty { return nil }
        known = now
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    func write(_ text: String) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let own = url == NoteFile.standard
        // Not written atomically: a vault's sync or Obsidian itself may be watching this very file.
        try? Data(text.utf8).write(to: url, options: own ? .atomic : [])
        // Lean's own file is private; a file in a vault keeps the vault's permissions.
        if own { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
        known = modified()
    }

    private func modified() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }
}
