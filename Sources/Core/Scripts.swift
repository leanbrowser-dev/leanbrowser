import Foundation

/// JavaScript injected into pages. The scripts themselves are in shared/scripts and are the same
/// for every port; scripts/gen-shared.py compiles them into `Shared` when build.sh runs.
enum Scripts {
    /// Reports whether an editable element has focus, so the app can switch to insert mode.
    static let focus = Shared.focus

    /// Scrolling and link hints. Main frame only.
    static let page = Shared.page

    /// Body for callAsyncJavaScript; needs the argument `key`. Returns "name|categoryKey" or "".
    static let jiraStatus = Shared.jiraStatus

    /// Skips YouTube's video ads; does nothing on other sites. All frames, for embedded players.
    static let youtube = Shared.youtube

    /// Reports whether a frame plays something with sound, and starts it again on request. All frames.
    static let media = Shared.media

    /// `text` as a JavaScript string literal, for putting a typed key into a script call.
    static func literal(_ text: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [text]),
              let list = String(data: data, encoding: .utf8) else { return "''" }
        return String(list.dropFirst().dropLast())
    }
}
