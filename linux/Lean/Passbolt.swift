import CGtk
import Foundation

/// The `passbolt` action on Linux: a hand-off, as on the Mac. The page's host name goes onto the
/// clipboard as the search term and `passboltUrl` opens in the browser that has the Passbolt
/// extension. Lean holds no Passbolt key and cannot read the vault; the password comes back by
/// copy and paste, and is wiped from the clipboard `clipboardClearSeconds` after returning to Lean.
///
/// `passboltApp` names that browser: a .desktop id ("microsoft-edge.desktop"), an application's
/// name as the launcher shows it ("Microsoft Edge", the default), or a command ("chromium",
/// "flatpak run com.brave.Browser"). `passboltProfile` adds --profile-directory for Chromium browsers.
final class Passbolt {
    private let window: Widget
    private let flash: (String) -> Void
    /// Hash of what was on the clipboard after the look-up, and when that was. Only a hash: the
    /// password itself is never kept.
    private var pending: (hash: Int, at: Date, clear: Int)?
    private var cancelClear: (() -> Void)?
    private var watching = false

    init(window: Widget, flash: @escaping (String) -> Void) {
        self.window = window
        self.flash = flash
    }

    private var clipboard: OpaquePointer { gtk_widget_get_clipboard(P(window))! }

    func lookup(pageUrl: String?, config: Config) {
        guard !config.passboltUrl.isEmpty, URL(string: config.passboltUrl) != nil else {
            flash("Passbolt: set passboltUrl in the config")
            return
        }
        var term = ""
        if let u = pageUrl.flatMap({ URL(string: $0) }), var host = u.host {
            if host.hasPrefix("www.") { host.removeFirst(4) }
            term = u.port.map { "\(host):\($0)" } ?? host
        }
        if term.isEmpty {
            // Nothing is copied: whatever the clipboard holds now is the baseline.
            clipboardText(window) { [weak self] text in self?.pending = ((text ?? "").hashValue, Date(), config.clipboardClearSeconds) }
        } else {
            gdk_clipboard_set_text(clipboard, term)
            pending = (term.hashValue, Date(), config.clipboardClearSeconds)
        }
        if !watching {
            // Connected at the first look-up, not at start.
            watching = true
            on1(window, "notify::is-active") { [weak self] _ in
                guard let self, gtk_window_is_active(P(self.window)) != 0 else { return }
                self.returned()
            }
        }
        if let error = launch(config.passboltApp, profile: config.passboltProfile, url: config.passboltUrl) {
            pending = nil
            flash("Passbolt: could not open \(config.passboltApp)" + (error.isEmpty ? "" : ": " + error))
            return
        }
        flash(term.isEmpty ? "Passbolt opened" : "Passbolt: \"\(term)\" copied, paste it into the search")
    }

    /// Back in Lean: if something else was copied meanwhile (the password), wipe the clipboard
    /// after a delay, unless it has changed again by then.
    private func returned() {
        guard let p = pending else { return }
        if Date().timeIntervalSince(p.at) > 300 { pending = nil; return }
        clipboardText(window) { [weak self] text in
            guard let self, let text, !text.isEmpty, text.hashValue != p.hash, self.pending != nil else { return }
            self.pending = nil
            let copied = text.hashValue
            let seconds = max(5, p.clear)
            self.flash("clipboard will be cleared in \(seconds) s")
            self.cancelClear?()
            self.cancelClear = after(Double(seconds)) { [weak self] in
                guard let self else { return }
                clipboardText(self.window) { [weak self] now in
                    guard let self, (now ?? "").hashValue == copied else { return }
                    gdk_clipboard_set_content(self.clipboard, nil)
                    self.flash("clipboard cleared")
                }
            }
        }
    }

    /// Opens `url` in `app`; nil on success, else GLib's message (possibly empty).
    private func launch(_ app: String, profile: String, url: String) -> String? {
        let name = app.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return "passboltApp is empty" }
        let context = gdk_display_get_app_launch_context(gdk_display_get_default())
        defer { g_object_unref(raw(context)) }
        var error: UnsafeMutablePointer<GError>?
        var info = Passbolt.installed(name)
        if info == nil || !profile.isEmpty {
            // A command line: the one typed, or the launcher entry's with the profile added.
            var line = name
            if let found = info, let c = g_app_info_get_commandline(found) {
                line = String(cString: c).split(separator: " ")
                    .filter { !($0.count == 2 && $0.hasPrefix("%")) }.joined(separator: " ")
            }
            if !profile.isEmpty { line += " " + (takeString(g_shell_quote("--profile-directory=" + profile)) ?? "") }
            if let found = info { g_object_unref(raw(found)) }
            info = g_app_info_create_from_commandline(line, nil, G_APP_INFO_CREATE_SUPPORTS_URIS, &error)
        }
        guard let info else { return message(error) }
        defer { g_object_unref(raw(info)) }
        let uri = strdup(url)
        let list = g_list_append(nil, uri)
        defer { g_list_free(list); free(uri) }
        if g_app_info_launch_uris(info, list, UnsafeMutablePointer<GAppLaunchContext>(context), &error) == 0 { return message(error) }
        return nil
    }

    private func message(_ error: UnsafeMutablePointer<GError>?) -> String {
        guard let error else { return "" }
        defer { g_error_free(error) }
        return error.pointee.message.map { String(cString: $0) } ?? ""
    }

    /// The installed application whose .desktop id or name is `name`, with a reference the caller releases.
    private static func installed(_ name: String) -> OpaquePointer? {
        let lower = name.lowercased()
        let id = lower.hasSuffix(".desktop") ? lower : lower + ".desktop"
        guard let all = g_app_info_get_all() else { return nil }
        defer { g_list_free_full(all) { g_object_unref($0) } }
        var node: UnsafeMutablePointer<GList>? = all
        var byName: OpaquePointer?
        while let n = node {
            let info = OpaquePointer(n.pointee.data)
            if let i = g_app_info_get_id(info), String(cString: i).lowercased() == id {
                g_object_ref(raw(info))
                return info
            }
            if byName == nil, let d = g_app_info_get_name(info), String(cString: d).lowercased() == lower { byName = info }
            node = n.pointee.next
        }
        if let byName { g_object_ref(raw(byName)) }
        return byName
    }
}
