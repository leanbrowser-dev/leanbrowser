import Foundation

/// Actions that can be bound to key sequences in config.json.
enum Action: String, CaseIterable {
    case scrollDown, scrollUp, scrollHalfDown, scrollHalfUp, scrollTop, scrollBottom
    case back, forward, reload, hardReload
    case nextTab, prevTab, lastTab, nextProject, prevProject, closeTab, restoreTab, moveTabUp, moveTabDown
    case open, openNewTab, blankTab, editUrl, tabSearch, urlUp, urlRoot, nextPage, prevPage
    case hints, hintsNewTab, hintsCopy
    case insertMode, visualMode, focusInput, copyUrl, reloadConfig, defaultBrowser
    case setMark, jumpMark
    case toggleSidebar, overview, toggleGroup, foldAll, unfoldAll, moveGroupUp, moveGroupDown, resetGroupOrder, notes, downloads, messages, closedTabs, filterTabs, bookmark, bookmarks, removeBookmark, tabMemory, mediaTabs, save
    case pasteOpen, pasteOpenNewTab
    case find, findNext, findPrev
    case settings, showKeys, togglePaint, randomTheme, adblockSite, clearCache, zoomIn, zoomOut, zoomReset
    case extensionPopup, passbolt
    case splitRight, splitDown, paneLeft, paneRight, paneUp, paneDown, paneNext, closePane, closeOtherPanes
    case workspace, nextWorkspace, prevWorkspace, renameWorkspace, closeWorkspace, moveToWorkspace, moveAllToWorkspace, hideWorkspace
    case devTools, devConsole, restartTab
    case command, quit, saveSession
    case playPause, playPauseHere, fullscreenVideo, goToPlaying, jiraSearch, refreshJira, confluenceSearch, miracleSearch, closeDuplicates
    case kittens

    /// Names that config files may still use for an action that was renamed.
    static let renamed: [String: Action] = ["passFill": .extensionPopup]

    /// The action a name in config.json stands for, old names included.
    static func named(_ name: String) -> Action? { Action(rawValue: name) ?? renamed[name] }

    /// Actions that take the key typed after them as their argument (`ma`, `'a`).
    var takesKey: Bool { self == .setMark || self == .jumpMark }

    /// Actions that take a count (`5j`, `2H`) into their one call: a page scrolls or loads once,
    /// and running them several times in a row would act on the state before the first took effect.
    var counted: Bool {
        switch self {
        case .scrollDown, .scrollUp, .scrollHalfDown, .scrollHalfUp, .back, .forward, .urlUp, .nextWorkspace: return true
        default: return false
        }
    }

    /// Actions a count runs several times (`3J`, `2x`).
    var repeats: Bool {
        switch self {
        case .nextTab, .prevTab, .nextProject, .prevProject, .closeTab, .restoreTab,
             .moveTabUp, .moveTabDown, .findNext, .findPrev: return true
        default: return false
        }
    }
}

enum Mode: String {
    case normal = "NORMAL"
    case insert = "INSERT"
    case hint = "HINT"
    case visual = "VISUAL"
}

/// Turns key events into Vim-style key names and resolves multi-key sequences.
final class KeyMapper {
    private var bindings: [String: Action] = [:]
    /// The keys of an unfinished sequence.
    private var seq = ""
    /// The digits of a count typed before a sequence (`12` of `12j`).
    private var digits = ""
    /// The action that waits for its key (`m` of `ma`).
    private var awaiting: Action?
    /// What the status line shows while a sequence is unfinished.
    var pending: String { digits + seq }
    /// The count typed before the last action, 1 without one.
    private(set) var count = 1
    /// The key typed after the last action, for those with `takesKey`; empty otherwise.
    private(set) var argument = ""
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
        awaiting = nil
        if !pending.isEmpty {
            seq = ""
            digits = ""
            onPendingChange?()
        }
    }

    /// Keeps `text` on the status line and drops it when no key follows.
    private func wait(seq text: String) -> Result {
        seq = text
        onPendingChange?()
        cancelTimer = startTimer(1.2) { [weak self] in self?.reset() }
        return .wait
    }

    private func finish(_ a: Action, argument key: String = "") -> Result {
        count = min(Int(digits) ?? 1, 99)
        argument = key
        reset()
        return .action(a)
    }

    func feed(_ key: String) -> Result {
        cancelTimer?()
        if let a = awaiting {
            // Only a plain character names a mark; anything else drops the action.
            guard key.count == 1 else { reset(); return .wait }
            return finish(a, argument: key)
        }
        let next = seq + key
        if let a = bindings[next] {
            if a.takesKey {
                awaiting = a
                return wait(seq: next)
            }
            return finish(a)
        }
        if bindings.keys.contains(where: { $0.hasPrefix(next) && $0.count > next.count }) {
            return wait(seq: next)
        }
        if !seq.isEmpty {
            // Sequence broken: drop it and try the key on its own.
            reset()
            return feed(key)
        }
        // A count: digits before a key, unless the digit is bound itself. A leading 0 is none.
        if key.count == 1, let d = key.unicodeScalars.first, d.value >= 48, d.value <= 57,
           !(digits.isEmpty && key == "0"), digits.count < 2 {
            digits += key
            return wait(seq: "")
        }
        if !digits.isEmpty { reset() }
        return .none
    }
}
