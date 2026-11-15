import AppKit

/// Actions that can be bound to key sequences in config.json.
enum Action: String, CaseIterable {
    case scrollDown, scrollUp, scrollHalfDown, scrollHalfUp, scrollTop, scrollBottom
    case back, forward, reload
    case nextTab, prevTab, nextProject, prevProject, closeTab, restoreTab, moveTabUp, moveTabDown
    case open, openNewTab, editUrl, tabSearch
    case hints, hintsNewTab
    case insertMode, copyUrl, reloadConfig
    case toggleSidebar, toggleGroup, foldAll, unfoldAll, notes
    case pasteOpen, pasteOpenNewTab
    case find, findNext, findPrev
    case settings, showKeys, togglePaint, randomTheme
    case passFill, passTotp, passbolt
    case splitRight, splitDown, paneLeft, paneRight, paneUp, paneDown, paneNext, closePane, closeOtherPanes
    case devTools, devConsole, restartTab
    case command, quit, saveSession
    case kittens
}

enum Mode: String {
    case normal = "NORMAL"
    case insert = "INSERT"
    case hint = "HINT"
}

/// Turns key events into Vim-style key names and resolves multi-key sequences.
final class KeyMapper {
    private var bindings: [String: Action] = [:]
    private(set) var pending = ""
    private var timer: Timer?
    var onPendingChange: (() -> Void)?

    enum Result {
        case action(Action)
        case wait
        case none
    }

    /// Replaces the bindings. Returns the entries that name an unknown action.
    func setBindings(_ keys: [String: String]) -> [String] {
        bindings = [:]
        var bad: [String] = []
        for (seq, name) in keys {
            if name == "none" { continue }
            if let a = Action(rawValue: name) { bindings[seq] = a } else { bad.append("\(seq)=\(name)") }
        }
        return bad.sorted()
    }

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

    func reset() {
        timer?.invalidate()
        if !pending.isEmpty {
            pending = ""
            onPendingChange?()
        }
    }

    func feed(_ key: String) -> Result {
        timer?.invalidate()
        let seq = pending + key
        if let a = bindings[seq] {
            reset()
            return .action(a)
        }
        if bindings.keys.contains(where: { $0.hasPrefix(seq) && $0.count > seq.count }) {
            pending = seq
            onPendingChange?()
            timer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: false) { [weak self] _ in self?.reset() }
            return .wait
        }
        if !pending.isEmpty {
            // Sequence broken: drop it and try the key on its own.
            reset()
            return feed(key)
        }
        return .none
    }
}
