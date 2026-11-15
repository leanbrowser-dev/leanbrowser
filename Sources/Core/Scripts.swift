/// JavaScript injected into pages. The scripts themselves are in shared/scripts and are the same
/// for every port; scripts/gen-shared.py compiles them into `Shared` when build.sh runs.
enum Scripts {
    /// Reports whether an editable element has focus, so the app can switch to insert mode.
    static let focus = Shared.focus

    /// Scrolling and link hints. Main frame only.
    static let page = Shared.page

    /// Body for callAsyncJavaScript; needs the argument `key`. Returns "name|categoryKey" or "".
    static let jiraStatus = Shared.jiraStatus
}
