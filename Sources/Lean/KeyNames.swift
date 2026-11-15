import AppKit

extension KeyMapper {
    /// Vim-style name of a key event, or nil for keys that are never mapped (arrows, return, tab ...).
    static func name(for e: NSEvent) -> String? {
        if e.keyCode == 53 { return "<Esc>" }
        let flags = e.modifierFlags
        if flags.contains(.control) {
            if e.keyCode == 48 { return flags.contains(.shift) ? "<C-S-Tab>" : "<C-Tab>" }
            guard let c = e.charactersIgnoringModifiers?.lowercased(), c.count == 1,
                  let u = c.unicodeScalars.first, u.value > 32, u.value < 127 else { return nil }
            return "<C-\(c)>"
        }
        guard let chars = e.characters, chars.count == 1, let u = chars.unicodeScalars.first else { return nil }
        if u.value == 32 { return "<Space>" }
        if u.value < 32 || u.value == 127 || u.value >= 0xF700 { return nil }
        return chars
    }
}
