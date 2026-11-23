import AppKit
import Carbon.HIToolbox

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
        // A dead key (^ and ´ on a German keyboard) arrives without a character; it is named by
        // what the key stands for, so `^` can be mapped there too.
        let typed = e.characters ?? ""
        guard let chars = typed.isEmpty ? deadKey(e.keyCode, shift: flags.contains(.shift), option: flags.contains(.option)) : typed,
              chars.count == 1, let u = chars.unicodeScalars.first else { return nil }
        if u.value == 32 { return "<Space>" }
        if u.value < 32 || u.value == 127 || u.value >= 0xF700 { return nil }
        return chars
    }

    /// The character a key stands for in the current keyboard layout, with dead keys taken as
    /// plain characters. `layout` picks another layout by its id (for tests).
    static func deadKey(_ code: UInt16, shift: Bool, option: Bool, layout: String? = nil) -> String? {
        var source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue()
        if let layout {
            let filter = [kTISPropertyInputSourceID as String: layout] as CFDictionary
            source = (TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource])?.first
        }
        guard let source, let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var state: UInt32 = 0
        var length = 0
        var out = [UniChar](repeating: 0, count: 4)
        let modifiers = UInt32(((shift ? shiftKey : 0) | (option ? optionKey : 0)) >> 8)
        let status = data.withUnsafeBytes { bytes -> OSStatus in
            guard let keys = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return -1 }
            return UCKeyTranslate(keys, code, UInt16(kUCKeyActionDown), modifiers, UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysMask), &state, out.count, &length, &out)
        }
        guard status == noErr, length > 0 else { return nil }
        return String(utf16CodeUnits: out, count: length)
    }
}
