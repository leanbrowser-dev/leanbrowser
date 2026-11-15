/// JavaScript injected into pages. The scripts themselves are in shared/scripts and are the same
/// for every port; scripts/gen-shared.py compiles them into `Shared` when build.sh runs.
enum Scripts {
    /// Reports whether an editable element has focus, so the app can switch to insert mode.
    static let focus = Shared.focus

    /// Scrolling and link hints. Main frame only.
    static let page = Shared.page

    /// Body for callAsyncJavaScript; needs `user`, `pass`, `expect` (host as PassStore.host gives
    /// it) and `scheme` ("https:"). Fills the login form of the main frame. Returns "both", "pass",
    /// "user", "none", or "moved" if the page is not the expected one. The check runs inside the
    /// document that would get the secret (fill-helpers.js), so a page that was replaced or is
    /// still loading cannot receive what was approved for another one.
    static let fillLogin = Shared.fillHelpers + "\n" + Shared.fillLogin

    /// Body for callAsyncJavaScript; needs `code`, `expect` and `scheme`. Fills a one-time code field.
    /// Returns "filled", "none", or "moved" if the page is not the expected one.
    static let fillCode = Shared.fillHelpers + "\n" + Shared.fillCode

    /// Body for callAsyncJavaScript; needs the argument `key`. Returns "name|categoryKey" or "".
    static let jiraStatus = Shared.jiraStatus
}
