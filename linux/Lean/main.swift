import CGtk
import Foundation

// Lean for Linux: GTK 4 and WebKitGTK. One window; a second start brings the first one forward.
// `lean <url>` (and links from other programs, with Lean as the default browser) opens the
// address in a tab of the running Lean.
let app = O(gtk_application_new("dev.leanbrowser.Lean", G_APPLICATION_HANDLES_OPEN))!
var browser: Browser?

/// The window, made on first use.
func window() -> Browser {
    if let browser { return browser }
    let b = Browser(app: app)
    browser = b
    b.start()
    return b
}
on(app, "activate") { window().present() }
onOpen(app) { uris in
    let b = window()
    for uri in uris { b.openExternal(uri) }
    b.present()
}
on(app, "shutdown") { browser?.saveSession() }
exit(g_application_run(P(app), CommandLine.argc, CommandLine.unsafeArgv))
