import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    let browser = Browser()

    /// Addresses another program sent before the window was there.
    private var waiting: [URL] = []
    private var started = false

    /// A link clicked in another program, with Lean as the default browser.
    func application(_ application: NSApplication, open urls: [URL]) {
        if started { urls.forEach { browser.openFromOutside($0) } } else { waiting.append(contentsOf: urls) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        browser.start()
        started = true
        waiting.forEach { browser.openFromOutside($0) }
        waiting = []
        if !background { NSApp.activate(ignoringOtherApps: true) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        browser.saveSession()
        browser.note.flush()
    }

    private func item(_ title: String, _ action: Selector?, _ key: String, target: AnyObject? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = target
        return i
    }

    @objc private func about() {
        NSApp.orderFrontStandardAboutPanel(options: [.applicationVersion: Config.version, .version: ""])
    }

    private func buildMenu() {
        let main = NSMenu()

        let app = NSMenu()
        app.addItem(item("About Lean", #selector(about), "", target: self))
        let version = item("Version \(Config.version)", nil, "")
        version.isEnabled = false
        app.addItem(version)
        app.addItem(.separator())
        app.addItem(item("Settings…", #selector(Browser.menuSettings), ",", target: browser))
        let configFile = item("Edit Config File", #selector(Browser.menuEditConfig), ",", target: browser)
        configFile.keyEquivalentModifierMask = [.command, .option]
        app.addItem(configFile)
        app.addItem(item("Reload Config", #selector(Browser.loadConfig), "", target: browser))
        app.addItem(item("Make Lean the Default Browser", #selector(Browser.menuDefaultBrowser), "", target: browser))
        app.addItem(.separator())
        app.addItem(item("Hide Lean", #selector(NSApplication.hide(_:)), "h"))
        app.addItem(item("Quit Lean", #selector(NSApplication.terminate(_:)), "q"))

        let file = NSMenu(title: "File")
        file.addItem(item("New Tab", #selector(Browser.menuNewTab), "t", target: browser))
        file.addItem(item("Open Location", #selector(Browser.menuOpenLocation), "l", target: browser))
        file.addItem(item("Search Tabs", #selector(Browser.menuTabSearch), "k", target: browser))
        file.addItem(item("Close Tab", #selector(Browser.menuCloseTab), "w", target: browser))
        file.addItem(item("Reopen Closed Tab", #selector(Browser.menuRestoreTab), "T", target: browser))
        file.addItem(item("Reload", #selector(Browser.menuReload), "r", target: browser))
        file.addItem(item("Toggle Sidebar", #selector(Browser.menuToggleSidebar), "S", target: browser))
        file.addItem(item("New Workspace…", #selector(Browser.menuNewWorkspace), "", target: browser))
        file.addItem(.separator())
        // Cmd shortcuts, because a login page usually starts in insert mode.
        file.addItem(item("Extension Popup", #selector(Browser.menuExtensionPopup), "L", target: browser))
        file.addItem(item("Look Up in Passbolt", #selector(Browser.menuPassbolt), "P", target: browser))

        let develop = NSMenu(title: "Develop")
        for (title, sel, key) in [("Developer Tools", #selector(Browser.menuDevTools), "i"),
                                  ("JavaScript Console", #selector(Browser.menuDevConsole), "c")] {
            let i = item(title, sel, key, target: browser)
            i.keyEquivalentModifierMask = [.command, .option]
            develop.addItem(i)
        }
        develop.addItem(.separator())
        develop.addItem(item("Restart Tab", #selector(Browser.menuRestartTab), "R", target: browser))

        // Same shortcuts as Ghostty's splits.
        let panes = NSMenu(title: "Panes")
        panes.addItem(item("Split Right", #selector(Browser.menuSplitRight), "d", target: browser))
        panes.addItem(item("Split Down", #selector(Browser.menuSplitDown), "D", target: browser))
        panes.addItem(.separator())
        let arrows: [(String, Selector, Int)] = [
            ("Focus Pane Left", #selector(Browser.menuPaneLeft), NSLeftArrowFunctionKey),
            ("Focus Pane Right", #selector(Browser.menuPaneRight), NSRightArrowFunctionKey),
            ("Focus Pane Above", #selector(Browser.menuPaneUp), NSUpArrowFunctionKey),
            ("Focus Pane Below", #selector(Browser.menuPaneDown), NSDownArrowFunctionKey)
        ]
        for (title, sel, key) in arrows {
            let i = item(title, sel, String(UnicodeScalar(key)!), target: browser)
            i.keyEquivalentModifierMask = [.command, .option]
            panes.addItem(i)
        }
        panes.addItem(.separator())
        let closePane = item("Close Pane", #selector(Browser.menuClosePane), "w", target: browser)
        closePane.keyEquivalentModifierMask = [.command, .option]
        panes.addItem(closePane)
        panes.addItem(item("Close Other Panes", #selector(Browser.menuCloseOtherPanes), "", target: browser))

        let edit = NSMenu(title: "Edit")
        edit.addItem(item("Undo", Selector(("undo:")), "z"))
        edit.addItem(item("Redo", Selector(("redo:")), "Z"))
        edit.addItem(.separator())
        edit.addItem(item("Cut", #selector(NSText.cut(_:)), "x"))
        edit.addItem(item("Copy", #selector(NSText.copy(_:)), "c"))
        edit.addItem(item("Paste", #selector(NSText.paste(_:)), "v"))
        edit.addItem(item("Select All", #selector(NSText.selectAll(_:)), "a"))
        edit.addItem(.separator())
        edit.addItem(item("Find", #selector(Browser.menuFind), "f", target: browser))
        edit.addItem(item("Find Next", #selector(Browser.menuFindNext), "g", target: browser))
        edit.addItem(item("Find Previous", #selector(Browser.menuFindPrev), "G", target: browser))

        // Zoom of the current site. The plus key differs by keyboard: its own key on a German
        // one, Shift and = on an American one, where Cmd and = alone is the habit.
        let view = NSMenu(title: "View")
        view.addItem(item("Zoom In", #selector(Browser.menuZoomIn), "+", target: browser))
        let zoomInToo = item("Zoom In", #selector(Browser.menuZoomIn), "=", target: browser)
        zoomInToo.isHidden = true
        zoomInToo.allowsKeyEquivalentWhenHidden = true
        view.addItem(zoomInToo)
        view.addItem(item("Zoom Out", #selector(Browser.menuZoomOut), "-", target: browser))
        view.addItem(item("Actual Size", #selector(Browser.menuZoomReset), "0", target: browser))

        for (title, menu) in [("Lean", app), ("File", file), ("Edit", edit), ("View", view), ("Panes", panes), ("Develop", develop)] {
            let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            top.submenu = menu
            main.addItem(top)
        }
        NSApp.mainMenu = main
    }
}

/// LEAN_BACKGROUND=1: no Dock icon, no menu bar, never in front; the window is invisible and lets
/// clicks through. For tests that drive a throwaway instance over MCP while the user works.
let background = ProcessInfo.processInfo.environment["LEAN_BACKGROUND"] == "1"

let delegate = AppDelegate()
NSApplication.shared.delegate = delegate
NSApplication.shared.setActivationPolicy(background ? .accessory : .regular)
NSApplication.shared.run()
