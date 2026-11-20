import Foundation

/// The page shown in place of one that could not be loaded; `r` loads the address again.
enum ErrorPage {
    static func html(reason: String, url: String) -> String {
        let esc: (String) -> String = {
            $0.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        }
        return """
        <html><body style="font:14px -apple-system,system-ui,sans-serif;margin:60px;color:#888">
        <h2 style="color:#cc241d">Cannot open page</h2><p>\(esc(reason))</p>
        <p><code>\(esc(url))</code></p><p>Press r to retry.</p></body></html>
        """
    }
}
