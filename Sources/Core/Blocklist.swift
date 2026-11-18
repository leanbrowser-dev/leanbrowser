import Foundation

/// Turns ad block lists in the Adblock Plus syntax (EasyList, EasyPrivacy) into WebKit's content
/// blocker rules (JSON), which WKWebView on macOS and WebKitGTK on Linux both compile and apply
/// themselves. The converter takes the part of the syntax that WebKit can express and drops the
/// rest; it never produces a rule that blocks more than the original.
///
/// Kept:     ||host^ and other address patterns with * ^ | anchors; @@ exceptions;
///           $third-party, $script, $image, $stylesheet, $font, $media, $xmlhttprequest,
///           $websocket, $ping, $subdocument, $other, $popup, $match-case, $domain=;
///           @@...$document / $elemhide / $generichide as "everything allowed on this site";
///           ##selector (everywhere), a.com,b.com##selector, ~a.com##selector, site#@#selector.
/// Dropped:  regular expressions (/…/), $redirect, $csp, $removeparam and other rewriting options,
///           script and HTML filters (#$#, #?#, ##+js, ##^), procedural selectors (:has-text and
///           the like), domain lists that mix included and excluded sites, wildcard domains
///           (google.*), anything with characters outside ASCII.
/// Never emit an optional group before `$` in a url-filter (such as `([/:?=&]|$)`): it made
/// WebKit's compile ten times slower, on the Mac and in WebKitGTK alike.
enum Blocklist {
    struct Result {
        /// The rules as WebKit's JSON.
        var json: String
        var rules: Int
        /// Lines of the source that could not be expressed and were left out (comments not counted).
        var skipped: Int
    }

    /// WebKit refuses lists with more rules than this.
    static let maxRules = 150_000

    /// Converts one list. `allow` holds host names on which nothing is blocked or hidden at all
    /// (the user's per-site switch); their rules go last, so they win over everything before.
    static func convert(_ source: String, allow: [String] = []) -> Result {
        var blocking: [[String: Any]] = []
        var exceptions: [[String: Any]] = []
        var siteAllow: [String] = []
        // Selector -> rule index and sites excluded by #@# lines, for the generic hiding rules.
        var generic: [String: Int] = [:]
        var hiding: [[String: Any]] = []
        var unhide: [String: [String]] = [:]
        var skipped = 0

        for raw in source.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("!") || line.hasPrefix("[") { continue }
            if !line.allSatisfy({ $0.isASCII }) { skipped += 1; continue }

            if let cosmetic = cosmeticParts(line) {
                switch cosmetic.kind {
                case .hide:
                    guard let sel = selector(cosmetic.selector) else { skipped += 1; continue }
                    if cosmetic.domains.isEmpty {
                        if generic[sel] == nil {
                            generic[sel] = hiding.count
                            hiding.append(["trigger": ["url-filter": ".*"], "action": ["type": "css-display-none", "selector": sel]])
                        }
                    } else {
                        guard let trigger = domainTrigger(cosmetic.domains) else { skipped += 1; continue }
                        var t = trigger
                        t["url-filter"] = ".*"
                        hiding.append(["trigger": t, "action": ["type": "css-display-none", "selector": sel]])
                    }
                case .unhide:
                    // Only "site#@#selector" against a generic "##selector" can be expressed: the
                    // generic rule then leaves those sites out.
                    let sites = cosmetic.domains.compactMap(domain)
                    if sites.isEmpty || sites.count != cosmetic.domains.count { skipped += 1; continue }
                    unhide[cosmetic.selector.trimmingCharacters(in: .whitespaces), default: []] += sites
                case .unsupported:
                    skipped += 1
                }
                continue
            }

            guard let rule = network(line) else { skipped += 1; continue }
            switch rule {
            case .block(let r): blocking.append(r)
            case .allow(let r): exceptions.append(r)
            case .allowSite(let host): siteAllow.append(host)
            }
        }

        for (sel, sites) in unhide {
            guard let i = generic[sel], var trigger = hiding[i]["trigger"] as? [String: Any] else { continue }
            trigger["unless-domain"] = Array(Set(sites.map { "*" + $0 })).sorted()
            hiding[i]["trigger"] = trigger
        }

        let everywhere = Array(Set((siteAllow + allow.compactMap(domain)).map { "*" + $0 })).sorted()
        var all = blocking + hiding + exceptions
        // Too many for WebKit: generic hiding rules go first, then the rest from the end.
        if all.count + (everywhere.isEmpty ? 0 : 1) > maxRules {
            let over = all.count + 1 - maxRules
            skipped += over
            all = Array(all.prefix(maxRules - 1))
        }
        if !everywhere.isEmpty {
            all.append(["trigger": ["url-filter": ".*", "if-domain": everywhere], "action": ["type": "ignore-previous-rules"]])
        }
        let data = (try? JSONSerialization.data(withJSONObject: all, options: [.withoutEscapingSlashes])) ?? Data("[]".utf8)
        return Result(json: String(decoding: data, as: UTF8.self), rules: all.count, skipped: skipped)
    }

    /// Adds the user's per-site switch to a converted list: one rule at the end that undoes every
    /// rule before it on pages of these sites. Done separately, so a switch costs a compile, not a
    /// new conversion.
    static func withAllow(_ json: String, _ hosts: [String]) -> String {
        let sites = Array(Set(hosts.compactMap(domain).map { "*" + $0 })).sorted()
        guard !sites.isEmpty, json.hasSuffix("]"),
              let data = try? JSONSerialization.data(withJSONObject: ["trigger": ["url-filter": ".*", "if-domain": sites],
                                                                      "action": ["type": "ignore-previous-rules"]],
                                                     options: [.withoutEscapingSlashes]) else { return json }
        let rule = String(decoding: data, as: UTF8.self)
        return json == "[]" ? "[" + rule + "]" : String(json.dropLast()) + "," + rule + "]"
    }

    // MARK: network rules

    private enum Network {
        case block([String: Any])
        case allow([String: Any])
        /// "@@||site^$document": nothing is blocked or hidden on pages of that site.
        case allowSite(String)
    }

    /// Resource types of WebKit, by the option names of the list syntax.
    private static let types: [String: [String]] = [
        "script": ["script"], "image": ["image", "svg-document"], "stylesheet": ["style-sheet"], "css": ["style-sheet"],
        "font": ["font"], "media": ["media"], "xmlhttprequest": ["fetch", "raw"], "xhr": ["fetch", "raw"],
        "websocket": ["websocket"], "ping": ["ping"], "beacon": ["ping"], "subdocument": ["document"], "frame": ["document"],
        "other": ["other", "raw"], "object": ["other"], "popup": ["popup"],
    ]
    private static let allTypes = ["image", "svg-document", "style-sheet", "script", "font", "media", "fetch",
                                   "websocket", "ping", "other", "raw", "document", "popup"]
    /// Options that change what a rule does in ways WebKit cannot copy; such rules are left out.
    private static let unsupported: Set<String> = [
        "redirect", "redirect-rule", "csp", "removeparam", "queryprune", "rewrite", "replace", "header", "permissions",
        "badfilter", "empty", "mp4", "genericblock", "sitekey", "webrtc", "denyallow", "to", "method", "strict1p",
        "strict3p", "urlskip", "uritransform", "urltransform", "cookie", "stealth", "jsonprune", "hls", "network",
        "app", "extension", "content", "jsinject", "urlblock", "inline-script", "inline-font", "specifichide",
    ]

    private static func network(_ line: String) -> Network? {
        var text = Substring(line)
        let isException = text.hasPrefix("@@")
        if isException { text = text.dropFirst(2) }

        var options: [String] = []
        if let dollar = text.lastIndex(of: "$") {
            let tail = text[text.index(after: dollar)...]
            // A "$" inside an address is rare; options are plain words, "=", "~", "|", ",".
            if !tail.isEmpty, tail.allSatisfy({ $0.isLetter || $0.isNumber || "-_~=|,.*".contains($0) }) {
                options = tail.split(separator: ",").map { $0.lowercased() }
                text = text[..<dollar]
            }
        }
        let pattern = String(text)
        // Regular expressions: their syntax goes beyond what WebKit accepts.
        if pattern.count > 1, pattern.hasPrefix("/"), pattern.hasSuffix("/") { return nil }

        var trigger: [String: Any] = [:]
        var include = Set<String>(), exclude = Set<String>()
        var pageLevel = false
        var blocksDocument = false
        for option in options {
            let negated = option.hasPrefix("~")
            let name = negated ? String(option.dropFirst()) : option
            let key = name.split(separator: "=", maxSplits: 1).first.map(String.init) ?? name
            if unsupported.contains(key) { return nil }
            switch key {
            case "third-party", "3p":
                trigger["load-type"] = [negated ? "first-party" : "third-party"]
            case "first-party", "1p":
                trigger["load-type"] = [negated ? "third-party" : "first-party"]
            case "match-case":
                trigger["url-filter-is-case-sensitive"] = true
            case "important", "all":
                break
            case "domain", "from":
                guard let value = name.split(separator: "=", maxSplits: 1).last, name.contains("="),
                      let d = domainTrigger(value.split(separator: "|").map(String.init)) else { return nil }
                trigger.merge(d) { _, new in new }
            case "document", "doc", "elemhide", "ehide", "generichide", "ghide":
                if isException { pageLevel = true } else if key == "document" || key == "doc" { blocksDocument = true } else { return nil }
            default:
                guard let t = types[key] else { return nil }
                if negated { exclude.formUnion(t) } else { include.formUnion(t) }
            }
        }
        // Blocking whole pages would leave the user in front of an error page; not done.
        if blocksDocument { return nil }
        if pageLevel {
            // "@@||example.com^$document": the site itself is the exception.
            guard let host = anchoredHost(pattern) else { return nil }
            return .allowSite(host)
        }
        if !include.isEmpty || !exclude.isEmpty {
            let chosen = (include.isEmpty ? Set(allTypes) : include).subtracting(exclude)
            if chosen.isEmpty { return nil }
            trigger["resource-type"] = allTypes.filter(chosen.contains)
            if include.contains("document") && include.count == 1 { trigger["load-context"] = ["child-frame"] }
        }
        guard let filter = urlFilter(pattern) else { return nil }
        // A bare "*" or a two-letter piece would block almost everything.
        if filter == ".*", trigger["if-domain"] == nil, !isException { return nil }
        if filter == ".*", isException, trigger["if-domain"] == nil, trigger["resource-type"] == nil { return nil }
        trigger["url-filter"] = filter
        let rule: [String: Any] = ["trigger": trigger, "action": ["type": isException ? "ignore-previous-rules" : "block"]]
        return isException ? .allow(rule) : .block(rule)
    }

    /// The address pattern as one of the regular expressions WebKit accepts: literal characters
    /// escaped, "*" as ".*", "^" as a separator, "||" as "this host or one below it".
    static func urlFilter(_ pattern: String) -> String? {
        var p = Substring(pattern)
        var out = ""
        if p.hasPrefix("||") {
            out = "^[^:]+://+([^/]+\\.)?"
            p = p.dropFirst(2)
        } else if p.hasPrefix("|") {
            out = "^"
            p = p.dropFirst()
        }
        var endAnchor = false
        if p.hasSuffix("|") {
            endAnchor = true
            p = p.dropLast()
        }
        if p.isEmpty || p == "*" { return out.isEmpty ? ".*" : out + ".*" }
        if p.count < 3, out.isEmpty { return nil }
        var chars = Array(p)
        // Leading and trailing "*" mean nothing for an unanchored search.
        while chars.first == "*", out.isEmpty { chars.removeFirst() }
        while chars.last == "*", !endAnchor { chars.removeLast() }
        if chars.isEmpty { return nil }
        for c in chars {
            switch c {
            case "*": out += ".*"
            case "^":
                // A separator. In the list syntax the end of the address counts too, but an
                // optional group before "$" makes WebKit's compile ten times slower; a host is
                // always followed by "/" or ":", so for "||host^" nothing is lost.
                out += "[/:?=&]"
            case ".", "+", "?", "(", ")", "[", "]", "{", "}", "\\", "$", "|": out += "\\" + String(c)
            default:
                guard c.isASCII, !c.isWhitespace else { return nil }
                out.append(c)
            }
        }
        if endAnchor { out += "$" }
        return out
    }

    /// "example.com" from "||example.com^" or "||example.com/"; nil for anything else.
    private static func anchoredHost(_ pattern: String) -> String? {
        guard pattern.hasPrefix("||") else { return nil }
        var host = pattern.dropFirst(2)
        while let last = host.last, "^/|*".contains(last) { host = host.dropLast() }
        return domain(String(host))
    }

    // MARK: hiding rules

    private enum CosmeticKind { case hide, unhide, unsupported }

    /// Splits "a.com,~b.com##.ad" into its sites and selector; nil if the line is no hiding rule.
    private static func cosmeticParts(_ line: String) -> (kind: CosmeticKind, domains: [String], selector: String)? {
        for (marker, kind) in [("#@#", CosmeticKind.unhide), ("##", .hide), ("#?#", .unsupported), ("#$#", .unsupported),
                               ("#@?#", .unsupported), ("#@$#", .unsupported), ("#%#", .unsupported)] {
            guard let r = line.range(of: marker) else { continue }
            let sites = line[..<r.lowerBound]
            // "#" can also be part of an address pattern; a site list never holds "/" or "|".
            if sites.contains("/") || sites.contains("|") || sites.contains("$") { return nil }
            let domains = sites.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
            return (kind, domains, String(line[r.upperBound...]))
        }
        return nil
    }

    /// Procedural and other pieces that only uBlock Origin or Adblock Plus themselves understand.
    private static let proceduralMarks = [":-abp-", ":has-text(", ":contains(", ":xpath(", ":matches-css", ":upward(",
                                          ":remove(", ":style(", ":min-text-length(", ":watch-attr(", ":matches-path(",
                                          ":matches-attr(", ":matches-prop(", ":others(", ":if(", ":if-not(", ":nth-ancestor(",
                                          ":remove-attr(", ":remove-class(", ":shadow", ":-uBO", ":matches-media("]

    private static func selector(_ text: String) -> String? {
        let sel = text.trimmingCharacters(in: .whitespaces)
        if sel.isEmpty || sel.hasPrefix("+js(") || sel.hasPrefix("^") || sel.hasPrefix("%") { return nil }
        if proceduralMarks.contains(where: { sel.contains($0) }) { return nil }
        // Unbalanced brackets or quotes would make WebKit reject the whole list.
        var depth = (0, 0)
        var quote: Character?
        for c in sel {
            if let q = quote { if c == q { quote = nil }; continue }
            switch c {
            case "\"", "'": quote = c
            case "(": depth.0 += 1
            case ")": depth.0 -= 1
            case "[": depth.1 += 1
            case "]": depth.1 -= 1
            case "{", "}": return nil
            default: break
            }
            if depth.0 < 0 || depth.1 < 0 { return nil }
        }
        return depth == (0, 0) && quote == nil ? sel : nil
    }

    // MARK: domains

    /// A site as WebKit wants it: lowercase ASCII, no wildcard.
    static func domain(_ text: String) -> String? {
        var d = text.trimmingCharacters(in: .whitespaces).lowercased()
        if d.hasPrefix("www.") { d.removeFirst(4) }
        guard !d.isEmpty, d.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }),
              !d.hasPrefix("."), !d.hasSuffix(".") else { return nil }
        return d
    }

    /// "a.com|b.com" or "~a.com|~b.com" as if-domain or unless-domain. A list that mixes both kinds
    /// cannot be one WebKit trigger; nil then, and the rule is left out.
    private static func domainTrigger(_ items: [String]) -> [String: Any]? {
        var plus: [String] = [], minus: [String] = []
        for item in items where !item.isEmpty {
            if item.hasPrefix("~") {
                // An exclusion that cannot be written would make the rule apply to more sites.
                guard let d = domain(String(item.dropFirst())) else { return nil }
                minus.append("*" + d)
            } else {
                guard let d = domain(item) else { continue }
                plus.append("*" + d)
            }
        }
        if !plus.isEmpty, !minus.isEmpty { return nil }
        if !plus.isEmpty { return ["if-domain": plus] }
        if !minus.isEmpty { return ["unless-domain": minus] }
        return nil
    }
}
