import Foundation

/// Actions that can be bound to key sequences in config.json.
enum Action: String, CaseIterable {
    case scrollDown, scrollUp, scrollHalfDown, scrollHalfUp, scrollTop, scrollBottom
    case back, forward, reload
    case nextTab, prevTab, nextProject, prevProject, closeTab, restoreTab, moveTabUp, moveTabDown
    case open, openNewTab, editUrl, tabSearch
    case hints, hintsNewTab
    case insertMode, copyUrl, reloadConfig
    case toggleSidebar, toggleGroup, foldAll, unfoldAll, notes, downloads, save
    case pasteOpen, pasteOpenNewTab
    case find, findNext, findPrev
    case settings, showKeys, togglePaint, randomTheme, adblockSite
    case extensionPopup, passbolt
    case splitRight, splitDown, paneLeft, paneRight, paneUp, paneDown, paneNext, closePane, closeOtherPanes
    case devTools, devConsole, restartTab
    case command, quit, saveSession
    case kittens

    /// Names that config files may still use for an action that was renamed.
    static let renamed: [String: Action] = ["passFill": .extensionPopup]

    /// The action a name in config.json stands for, old names included.
    static func named(_ name: String) -> Action? { Action(rawValue: name) ?? renamed[name] }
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
    /// Cancels the timer that drops an unfinished sequence.
    private var cancelTimer: (() -> Void)?
    var onPendingChange: (() -> Void)?
    /// Starts a one-shot timer on the platform's main loop and returns a function that cancels it.
    private let startTimer: (TimeInterval, @escaping () -> Void) -> () -> Void

    init(startTimer: @escaping (TimeInterval, @escaping () -> Void) -> () -> Void) {
        self.startTimer = startTimer
    }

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
            if let a = Action.named(name) { bindings[seq] = a } else { bad.append("\(seq)=\(name)") }
        }
        return bad.sorted()
    }


    func reset() {
        cancelTimer?()
        if !pending.isEmpty {
            pending = ""
            onPendingChange?()
        }
    }

    func feed(_ key: String) -> Result {
        cancelTimer?()
        let seq = pending + key
        if let a = bindings[seq] {
            reset()
            return .action(a)
        }
        if bindings.keys.contains(where: { $0.hasPrefix(seq) && $0.count > seq.count }) {
            pending = seq
            onPendingChange?()
            cancelTimer = startTimer(1.2) { [weak self] in self?.reset() }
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
