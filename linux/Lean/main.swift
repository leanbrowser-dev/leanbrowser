import CGtk
import Foundation

// Lean for Linux: GTK 4 and WebKitGTK. One window; a second start brings the first one forward.
let app = O(gtk_application_new("dev.leanbrowser.Lean", G_APPLICATION_DEFAULT_FLAGS))!
var browser: Browser?
on(app, "activate") {
    if let browser {
        browser.present()
        return
    }
    let b = Browser(app: app)
    browser = b
    b.start()
}
on(app, "shutdown") { browser?.saveSession() }
exit(g_application_run(P(app), CommandLine.argc, CommandLine.unsafeArgv))
