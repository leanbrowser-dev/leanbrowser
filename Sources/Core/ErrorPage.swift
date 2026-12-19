import Foundation

/// The page shown in place of one that could not be loaded. It reads like a compiler's error
/// message: what went wrong in plain words, the address with the part at fault marked, a hint,
/// and the keys that help (`r` loads the address again). It is drawn in the theme's colours and
/// the terminal's font.
enum ErrorPage {
    /// What went wrong. Each app sorts its engine's errors into these.
    enum Kind {
        case noHost, refused, timedOut, offline, lost, insecure, other
    }

    /// - Parameters:
    ///   - reason: the engine's own words for the error, shown as a note below.
    ///   - canGoBack: whether the tab has a page to go back to; without one the keys offer to close it.
    static func html(kind given: Kind, reason: String, url: String, theme t: ThemeColors, config: Config,
                     canGoBack: Bool) -> String {
        let at = Parts(url)
        // Without a host to name, the engine's own words say it best.
        let kind: Kind = at == nil && given != .offline ? .other : given
        let name = esc(at?.name ?? "")
        var title = "CANNOT OPEN PAGE", lead = esc(reason), hint = "", mark = true
        switch kind {
        case .noHost:
            title = "NO SUCH SERVER"
            lead = "Lean could not find a server called <b>\(name)</b>."
            hint = "No name server knows this address. Check the spelling, or search for it:"
        case .refused:
            let port = at.map { String($0.port) } ?? ""
            title = "CONNECTION REFUSED"
            lead = "<b>\(name)</b> turned the connection away."
            hint = "Nothing answers on port \(port) there. If it is a server of your own, start it, then retry."
        case .timedOut:
            title = "TIMED OUT"
            lead = "<b>\(name)</b> did not answer in time."
            hint = "The server may be down or busy, or the network slow. Retry in a moment."
        case .offline:
            title = "OFFLINE"
            lead = "Lean cannot reach the internet."
            hint = "Check the Wi-Fi or the cable, then retry."
            mark = false
        case .lost:
            title = "CONNECTION LOST"
            lead = "The connection to <b>\(name)</b> broke off before the page arrived."
            hint = "Retry. If it keeps happening, the network or the server is unsteady."
        case .insecure:
            title = "NOT SECURE"
            lead = "Lean could not open a secure connection to <b>\(name)</b>."
            hint = "Its certificate is not valid or not trusted, so Lean stops here. There is no way past this in Lean."
        case .other:
            mark = false
        }

        // The address as a code snippet, the host (with the port, when it was refused) underlined.
        var snippet = "", carets = 0
        if let at {
            let marked = kind == .refused ? at.name + at.portText : at.name
            let rest = kind == .refused ? at.after : at.portText + at.after
            carets = marked.count
            snippet = "<div class=\"snip\">\(esc(at.before))<span class=\"\(mark ? "bad" : "ok")\">\(esc(marked))</span>\(esc(rest))</div>"
        }
        var search = ""
        if kind == .noHost, let at {
            let engine = URLComponents(string: config.searchUrl)?.host.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? ""
            search = "<p class=\"go\">&rarr; <a class=\"s\" href=\"\(esc(config.searchAddress(for: at.name)))\">Search for \(name)</a>"
                + (engine.isEmpty ? "" : " <span>on \(esc(engine))</span>") + "</p>"
        }
        // Editing the address is left out: Cmd+L (Ctrl+L) does it, as in every browser.
        let keys: [(Action, String)] = [(.reload, "retry"), canGoBack ? (.back, "go back") : (.closeTab, "close tab")]
        let footer = keys.compactMap { action, label in
            key(action, in: config.keys).map { "<span><kbd>\(esc($0))</kbd>\(label)</span>" }
        }.joined()
        let note = kind == .other || reason.isEmpty ? "" : "<p class=\"note\"><b>note:</b> \(esc(reason))</p>"

        return """
        <!DOCTYPE html>
        <html id="lean-error" lang="en"><head><meta charset="utf-8"><style>\(style(t, carets: carets))</style></head>
        <body><main>
        <header><h1 class="t"><i>--</i> \(title)</h1><span class="d" aria-hidden="true"></span><span class="h">\(name)</span></header>
        <p class="lead">\(lead)</p>
        \(snippet)
        \(hint.isEmpty ? "" : "<p class=\"hint\"><u>Hint</u>: \(hint)</p>")
        \(search)
        \(note)
        \(footer.isEmpty ? "" : "<footer>\(footer)</footer>")
        </main></body></html>
        """
    }

    /// The stylesheet. Every rule starts with the page's id and colours are `!important`, so
    /// paint mode (`gp`), whose sheet recolours every page, leaves this one as it is.
    private static func style(_ t: ThemeColors, carets: Int) -> String {
        // Ghostty's font when there is one: the page is meant to look like the terminal.
        let family = (ThemeFile.ghostty("font-family") ?? "").filter { $0.isLetter || $0.isNumber || " -_".contains($0) }
        let mono = (family.isEmpty ? "" : "\"\(family)\",") + "ui-monospace,Menlo,monospace"
        let draw = "\(min(700, 120 + carets * 25))ms steps(\(max(1, carets)),end) .25s both"
        return """
        #lean-error{color-scheme:\(t.isDark ? "dark" : "light");--bg:\(t.background.hex);--fg:\(t.foreground.hex);\
        --dim:\(t.dim.hex);--accent:\(t.accent.hex);--err:\(t.error.hex);--sel:\(t.selection.hex);\
        --faint:color-mix(in srgb,var(--fg) 14%,transparent);--muted:color-mix(in srgb,var(--dim) 70%,var(--fg));\
        --chip:color-mix(in srgb,var(--fg) 13%,var(--bg));min-height:100%;\
        background:radial-gradient(90vmax 60vmax at 12% -8%,color-mix(in srgb,var(--err) 9%,transparent),transparent 65%),var(--bg)!important;\
        color:var(--fg)!important}
        #lean-error body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;\
        background:none!important;font:15px/1.65 \(mono);-webkit-font-smoothing:antialiased;font-variant-ligatures:none}
        #lean-error main{box-sizing:border-box;flex:none;width:min(80ch,100%);padding:2.5rem 2rem 12vh}
        #lean-error *{color:inherit!important;background-color:transparent!important}
        #lean-error ::selection{background:var(--sel)!important}
        #lean-error header{display:flex;gap:1ch;white-space:nowrap;margin-bottom:1.8em;color:var(--dim)!important}
        #lean-error h1{margin:0;font:inherit;font-weight:700;letter-spacing:.04em;color:var(--err)!important}
        #lean-error h1 i{font-style:normal;font-weight:400;color:var(--dim)!important}
        #lean-error header .d{flex:1;min-width:2ch;overflow:hidden;opacity:.55}
        #lean-error header .d::before{content:"\(String(repeating: "-", count: 300))"}
        #lean-error header .h{min-width:0;max-width:45%;overflow:hidden;text-overflow:ellipsis}
        #lean-error .lead{margin:0 0 1.1em;font-size:1.32em;line-height:1.45;text-wrap:balance;color:var(--fg)!important}
        #lean-error .lead b{font-weight:700;color:var(--fg)!important}
        #lean-error .snip{margin:0 0 1.4em 1ch;padding:.1em 0 1.35em 2.5ch;white-space:nowrap;overflow:hidden;\
        text-overflow:ellipsis;border-left:2px solid var(--faint)!important;color:var(--muted)!important}
        #lean-error .snip .ok{color:var(--fg)!important}
        #lean-error .snip .bad{position:relative;font-weight:700;color:var(--fg)!important}
        #lean-error .snip .bad::after{content:"\(String(repeating: "^", count: 300))";position:absolute;left:0;right:0;\
        top:1.15em;overflow:hidden;font-weight:400;color:var(--err)!important;animation:lean-draw \(draw)}
        @keyframes lean-draw{from{clip-path:inset(0 100% 0 0)}to{clip-path:inset(0)}}
        #lean-error .hint{margin:0 0 .9em;color:var(--fg)!important}
        #lean-error .hint u{text-underline-offset:.22em;color:var(--fg)!important}
        #lean-error .go{margin:0 0 1.4em 3.5ch;color:var(--muted)!important}
        #lean-error .go a.s{text-decoration:none;color:var(--accent)!important;\
        border-bottom:1px solid color-mix(in srgb,var(--accent) 40%,transparent)!important}
        #lean-error .go a.s:hover,#lean-error .go a.s:focus-visible{outline:none;border-bottom-color:var(--accent)!important}
        #lean-error .go span{color:var(--muted)!important}
        #lean-error .note{margin:0 0 2.4em;font-size:.87em;color:var(--muted)!important}
        #lean-error footer{display:flex;flex-wrap:wrap;gap:.7em 2.4em;padding-top:1.3em;font-size:.87em;\
        border-top:1px solid var(--faint)!important;color:var(--muted)!important}
        #lean-error kbd{margin-right:.75em;padding:.12em .5em;border-radius:4px;font:inherit;font-weight:700;\
        box-shadow:inset 0 -2px 0 var(--faint);color:var(--fg)!important;background:var(--chip)!important}
        @media (prefers-reduced-motion:reduce){#lean-error .snip .bad::after{animation:none}}
        @media (max-width:560px){#lean-error body{font-size:13px}#lean-error header .h{display:none}}
        """
    }

    /// The shortest key bound to `action`, a plain one before `<C-…>`; nil when none is.
    static func key(_ action: Action, in keys: [String: String]) -> String? {
        keys.filter { Action.named($0.value) == action }.map(\.key).min {
            ($0.hasPrefix("<") ? 1 : 0, $0.count, $0) < ($1.hasPrefix("<") ? 1 : 0, $1.count, $1)
        }
    }

    /// An address cut around its host: what comes before it (scheme, user), the host's name,
    /// the port as written (`:3000`, or empty) and the rest.
    private struct Parts {
        var before = "", name = "", portText = "", after = ""
        /// The port the connection went to, the scheme's own when none is written.
        var port = 443

        init?(_ url: String) {
            guard let c = URLComponents(string: url), let host = c.host, !host.isEmpty,
                  let sep = url.range(of: "://"),
                  let r = url.range(of: host, options: .caseInsensitive, range: sep.upperBound..<url.endIndex) else { return nil }
            var end = r.upperBound
            if let p = c.port, url[end...].hasPrefix(":\(p)") {
                end = url.index(end, offsetBy: ":\(p)".count)
            }
            before = String(url[..<r.lowerBound])
            name = String(url[r])
            portText = String(url[r.upperBound..<end])
            after = String(url[end...])
            port = c.port ?? (c.scheme?.lowercased() == "http" ? 80 : 443)
        }
    }

    /// `text` safe to put between tags and into a quoted attribute.
    private static func esc(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}
