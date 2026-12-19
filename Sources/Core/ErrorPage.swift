import Foundation

/// The page shown in place of one that could not be loaded, and of a bare error page a server
/// sent (a 404 with no design of its own). It reads like a compiler's error message: what went
/// wrong in plain words, the address with the part at fault marked, a hint, and the keys that
/// help (`r` loads the address again). It is drawn in the theme's colours and the terminal's font.
enum ErrorPage {
    /// What went wrong. Each app sorts its engine's errors into these; `http` is a status of 400
    /// or more that a server answered with.
    enum Kind: Equatable {
        case noHost, refused, timedOut, offline, lost, insecure, other
        case http(Int)
    }

    /// The page as a document, for a load that failed.
    /// - Parameters:
    ///   - reason: the engine's own words for the error, shown as a note below.
    ///   - canGoBack: whether the tab has a page to go back to; without one the keys offer to close it.
    static func html(kind: Kind, reason: String, url: String, theme: ThemeColors, config: Config,
                     canGoBack: Bool) -> String {
        let p = page(kind: kind, reason: reason, url: url, theme: theme, config: config, canGoBack: canGoBack)
        return "<!DOCTYPE html>\n<html id=\"lean-error\" lang=\"en\"><head><meta charset=\"utf-8\">"
            + (p.title.isEmpty ? "" : "<title>\(esc(p.title))</title>")
            + "<style>\(p.css)</style></head><body>\(p.body)</body></html>"
    }

    /// A script for Lean's isolated world that puts the page in place of the one a server sent
    /// with `status`, if that one is bare: text only (no stylesheet, script or picture) and short,
    /// such as an empty body or nginx's "404 Not Found". A site's own designed page stays. The
    /// server's text goes into the note. The page is replaced where it is, so history keeps one
    /// entry and `r` asks the server again; the stylesheet is adopted rather than written into the
    /// page, so the site's Content-Security-Policy cannot drop it. Answers whether it replaced the page.
    static func replaceScript(status: Int, url: String, theme: ThemeColors, config: Config,
                              canGoBack: Bool) -> String {
        let p = page(kind: .http(status), reason: "", url: url, theme: theme, config: config, canGoBack: canGoBack)
        let html = "<html id=\"lean-error\" lang=\"en\"><head><title>\(esc(p.title))</title></head><body>\(p.body)</body></html>"
        return """
        (function (html, css) {
            var d = document, b = d.body, root = d.documentElement;
            if (!root || root.id === "lean-error" || !/^text\\/(html|plain)$/.test(d.contentType)) { return false; }
            // What extensions add to a page are custom elements (a dash in the name): not the server's.
            function server(e) {
                for (; e; e = e.parentElement) { if (e.localName.indexOf("-") > 0) { return false; } }
                return true;
            }
            var designed = Array.prototype.some.call(d.querySelectorAll("link[rel~=stylesheet i],style,script,"
                + "img,picture,svg,video,audio,canvas,iframe,object,embed,form,input"), server);
            var count = b ? Array.prototype.filter.call(b.getElementsByTagName("*"), server).length : 0;
            var said = b ? b.innerText.replace(/\\s+/g, " ").trim() : "";
            if (designed || count > 30 || said.length > 1000) { return false; }
            d.replaceChild(d.adoptNode(new DOMParser().parseFromString(html, "text/html").documentElement), root);
            var note = d.getElementById("lean-said");
            if (note && said) { note.textContent = "the server says \\u201c" + said.slice(0, 240) + "\\u201d"; }
            var sheet = new CSSStyleSheet();
            sheet.replaceSync(css);
            d.adoptedStyleSheets = [sheet];
            return true;
        })(\(Scripts.literal(html)), \(Scripts.literal(p.css)))
        """
    }

    /// The page's title (for the tab), stylesheet and body.
    private struct Page {
        var title = "", css = "", body = ""
    }

    private static func page(kind given: Kind, reason: String, url: String, theme t: ThemeColors, config: Config,
                             canGoBack: Bool) -> Page {
        let at = Parts(url)
        let path = URLComponents(string: url)?.path ?? ""
        // Without a host to name, the engine's own words say it best.
        let kind: Kind = at == nil && given != .offline ? .other : given
        let name = esc(at?.name ?? "")
        var title = "CANNOT OPEN PAGE", docTitle = "", lead = esc(reason), hint = "", mark = true
        var note = reason.isEmpty ? "" : esc(reason)
        var links: [String] = []
        var keys: [(Action, String)] = [(.reload, "retry")]
        switch kind {
        case .noHost:
            title = "NO SUCH SERVER"
            lead = "Lean could not find a server called <b>\(name)</b>."
            hint = "No name server knows this address. Check the spelling, or search for it:"
            if let at { links.append(search(at.name, for: at.name, config: config)) }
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
            if lead.isEmpty { lead = "The page could not be loaded." }
            note = ""
            mark = false
        case .http(let code):
            let phrase = phrases[code] ?? (code >= 500 ? "Server Error" : "Error")
            title = "\(code) \(phrase.uppercased())"
            docTitle = "\(code) \(phrase)"
            note = "<span id=\"lean-said\">the server sent no text</span>"
            switch code {
            case 404:
                lead = "<b>\(name)</b> has no page at this address."
                hint = "It may have moved, or the address may be wrong. Start from the site's front page"
            case 410:
                lead = "<b>\(name)</b> took this page down for good."
                hint = "It is gone for good. Start from the site's front page"
            case 401:
                lead = "<b>\(name)</b> wants you to sign in first."
                hint = "Sign in on the site, then retry."
            case 403:
                lead = "<b>\(name)</b> does not let you see this page."
                hint = "It may be private, or open only to some visitors. Start from the site's front page:"
            case 429:
                lead = "<b>\(name)</b> wants you to slow down."
                hint = "Too many requests came from here in a short time. Wait a moment, then retry."
            case 502, 504:
                lead = "The server behind <b>\(name)</b> did not answer properly."
                hint = "It may be restarting or down. Retry in a moment."
            case 503:
                lead = "<b>\(name)</b> is not available right now."
                hint = "It may be busy or down for maintenance. Retry in a moment."
            case 500...:
                lead = "<b>\(name)</b> failed while making this page."
                hint = "Something broke on the server, not in Lean. Retry in a moment."
            default:
                lead = "<b>\(name)</b> turned this request down."
            }
            if [403, 404, 410].contains(code), let at {
                let front = at.before + at.name + at.portText + "/"
                links.append("<p class=\"go\">&rarr; <a class=\"s\" href=\"\(esc(front))\">Open \(name)</a> <span>front page</span></p>")
                // Search engines know nothing of local servers (localhost, an address, a name without a dot).
                let local = !at.name.contains(".") || at.name.allSatisfy { $0.isNumber || ".:[]".contains($0) }
                let w = words(path)
                if code != 403, !local, !w.isEmpty {
                    links.append(search("site:\(at.name) \(w)", for: "\(at.name) for \u{201C}\(w)\u{201D}", config: config))
                    hint += ", or search it:"
                } else if code != 403 {
                    hint += ":"
                }
                if path.split(separator: "/").count > 1 { keys.append((.urlUp, "go up")) }
            }
        }
        keys.append(canGoBack ? (.back, "go back") : (.closeTab, "close tab"))

        // The address as a code snippet with the part at fault underlined: the host, with the
        // port when it was refused, or the path the server has nothing at.
        var snippet = "", carets = 0
        if let at {
            // Before, marked, after.
            var parts = [at.before, at.name, at.portText + at.after]
            if kind == .refused {
                parts = [at.before, at.name + at.portText, at.after]
            } else if case .http(let code) = kind, (400..<500).contains(code), ![401, 408, 429].contains(code),
                      at.after.count > 1 {
                // The path is at fault when the server has nothing there; else the server is.
                parts = [at.before + at.name + at.portText, at.after, ""]
            }
            carets = parts[1].count
            snippet = "<div class=\"snip\">\(esc(parts[0]))<span class=\"\(mark ? "bad" : "ok")\">\(esc(parts[1]))</span>\(esc(parts[2]))</div>"
        }
        // Editing the address is left out: Cmd+L (Ctrl+L) does it, as in every browser.
        let footer = keys.compactMap { action, label in
            key(action, in: config.keys).map { "<span><kbd>\(esc($0))</kbd>\(label)</span>" }
        }.joined()

        let body = """
        <main>
        <header><h1 class="t"><i>--</i> \(title)</h1><span class="d" aria-hidden="true"></span><span class="h">\(name)</span></header>
        <p class="lead">\(lead)</p>
        \(snippet)
        \(hint.isEmpty ? "" : "<p class=\"hint\"><u>Hint</u>: \(hint)</p>")
        \(links.isEmpty ? "" : "<div class=\"links\">\(links.joined())</div>")
        \(note.isEmpty ? "" : "<p class=\"note\"><b>note:</b> \(note)</p>")
        \(footer.isEmpty ? "" : "<footer>\(footer)</footer>")
        </main>
        """
        return Page(title: docTitle, css: style(t, carets: carets), body: body)
    }

    /// A link to a search with `searchUrl`, labelled "Search `label`" and the engine's name.
    private static func search(_ query: String, for label: String, config: Config) -> String {
        let engine = URLComponents(string: config.searchUrl)?.host.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? ""
        return "<p class=\"go\">&rarr; <a class=\"s\" href=\"\(esc(config.searchAddress(for: query)))\">Search \(esc(label))</a>"
            + (engine.isEmpty ? "" : " <span>on \(esc(engine))</span>") + "</p>"
    }

    /// The words of a path, for searching the site: `/wetter/salzburg-stadt.html` gives
    /// `wetter salzburg stadt`. Numbers alone are left out; at most 60 characters.
    private static func words(_ path: String) -> String {
        let parts = path.split(separator: "/").map { segment -> String in
            var s = String(segment)
            if let dot = s.lastIndex(of: "."), s.distance(from: dot, to: s.endIndex) <= 6 { s = String(s[..<dot]) }
            return String(s.map { "-_+".contains($0) ? " " : $0 }).trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty && !$0.allSatisfy(\.isNumber) }
        return String(parts.joined(separator: " ").prefix(60)).trimmingCharacters(in: .whitespaces)
    }

    /// Reason phrases of the statuses the page explains, and of a few other common ones.
    private static let phrases: [Int: String] = [
        400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed",
        408: "Request Timeout", 410: "Gone", 429: "Too Many Requests", 451: "Unavailable For Legal Reasons",
        500: "Internal Server Error", 501: "Not Implemented", 502: "Bad Gateway", 503: "Service Unavailable",
        504: "Gateway Timeout",
    ]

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
        #lean-error .links{margin:0 0 1.4em}
        #lean-error .go{margin:0 0 .3em 3.5ch;color:var(--muted)!important}
        #lean-error .go a.s{text-decoration:none;color:var(--accent)!important;\
        border-bottom:1px solid color-mix(in srgb,var(--accent) 40%,transparent)!important}
        #lean-error .go a.s:hover,#lean-error .go a.s:focus-visible{outline:none;border-bottom-color:var(--accent)!important}
        #lean-error .go span{white-space:nowrap;color:var(--muted)!important}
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
