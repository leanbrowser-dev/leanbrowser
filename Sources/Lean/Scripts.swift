/// JavaScript injected into pages.
enum Scripts {
    /// Reports whether an editable element has focus, so the app can switch to insert mode.
    static let focus = """
    (function () {
        if (window.__leanFocus) { return; }
        window.__leanFocus = true;
        function editable(el) {
            if (!el) { return false; }
            var t = el.tagName;
            if (t === "TEXTAREA" || t === "SELECT") { return true; }
            if (t === "INPUT") {
                var ty = (el.type || "text").toLowerCase();
                return ["checkbox", "radio", "button", "submit", "reset", "file", "image", "range", "color"].indexOf(ty) < 0;
            }
            return !!el.isContentEditable;
        }
        function report() {
            var el = document.activeElement;
            while (el && el.shadowRoot && el.shadowRoot.activeElement) { el = el.shadowRoot.activeElement; }
            try {
                window.webkit.messageHandlers.lean.postMessage({ type: "focus", editable: editable(el) });
            } catch (e) {}
        }
        window.__leanReport = report;
        document.addEventListener("focusin", report, true);
        document.addEventListener("focusout", function () { setTimeout(report, 0); }, true);
    })();
    """

    /// Scrolling and link hints. Main frame only.
    static let page = """
    (function () {
        if (window.__lean) { return; }
        var hintState = null;

        function scrollTarget() {
            var el = document.elementFromPoint(window.innerWidth / 2, window.innerHeight / 2);
            while (el && el !== document.body && el !== document.documentElement) {
                var s = getComputedStyle(el);
                if ((s.overflowY === "auto" || s.overflowY === "scroll") && el.scrollHeight > el.clientHeight + 4) {
                    return el;
                }
                el = el.parentElement;
            }
            return document.scrollingElement || document.documentElement;
        }

        function clearHints() {
            if (hintState) { hintState.box.remove(); hintState = null; }
        }

        function labels(count, chars) {
            var len = 1;
            while (Math.pow(chars.length, len) < count) { len++; }
            var out = [];
            for (var i = 0; i < count; i++) {
                var n = i, s = "";
                for (var j = 0; j < len; j++) { s = chars[n % chars.length] + s; n = Math.floor(n / chars.length); }
                out.push(s);
            }
            return out;
        }

        window.__lean = {
            scroll: function (kind, step, smooth) {
                var t = scrollTarget();
                var h = window.innerHeight;
                var b = smooth ? "smooth" : "instant";
                step = step || 70;
                if (kind === "down") { t.scrollBy({top: step, behavior: b}); }
                else if (kind === "up") { t.scrollBy({top: -step, behavior: b}); }
                else if (kind === "halfDown") { t.scrollBy({top: h / 2, behavior: b}); }
                else if (kind === "halfUp") { t.scrollBy({top: -h / 2, behavior: b}); }
                else if (kind === "top") { t.scrollTo({top: 0, behavior: b}); }
                else if (kind === "bottom") { t.scrollTo({top: t.scrollHeight, behavior: b}); }
            },
            blur: function () {
                if (document.activeElement && document.activeElement.blur) { document.activeElement.blur(); }
            },
            hints: function (chars, newTab) {
                clearHints();
                var sel = "a[href], button, input:not([type=hidden]), select, textarea, summary, [role=button], [role=link], [role=tab], [role=menuitem], [onclick], [tabindex]:not([tabindex='-1'])";
                var found = [];
                document.querySelectorAll(sel).forEach(function (el) {
                    var r = el.getBoundingClientRect();
                    if (r.width < 3 || r.height < 3) { return; }
                    if (r.bottom < 0 || r.top > window.innerHeight || r.right < 0 || r.left > window.innerWidth) { return; }
                    var s = getComputedStyle(el);
                    if (s.visibility === "hidden" || s.display === "none") { return; }
                    found.push({ el: el, r: r });
                });
                if (found.length === 0) { return 0; }
                var box = document.createElement("div");
                box.style.cssText = "position:fixed;left:0;top:0;width:0;height:0;z-index:2147483647;";
                var ls = labels(found.length, chars);
                var items = found.map(function (f, i) {
                    var tag = document.createElement("span");
                    tag.textContent = ls[i].toUpperCase();
                    tag.style.cssText = "position:fixed;left:" + Math.max(0, f.r.left) + "px;top:" + Math.max(0, f.r.top) +
                        "px;background:#fabd2f;color:#1d2021;font:bold 11px Menlo,monospace;padding:1px 3px;" +
                        "border:1px solid #b57614;border-radius:3px;line-height:1.2;";
                    box.appendChild(tag);
                    return { label: ls[i], el: f.el, tag: tag };
                });
                document.documentElement.appendChild(box);
                hintState = { box: box, items: items, typed: "", newTab: !!newTab };
                return items.length;
            },
            hintKey: function (ch) {
                if (!hintState) { return "none"; }
                hintState.typed += ch.toLowerCase();
                var typed = hintState.typed;
                var left = hintState.items.filter(function (i) { return i.label.indexOf(typed) === 0; });
                hintState.items.forEach(function (i) { i.tag.style.display = i.label.indexOf(typed) === 0 ? "" : "none"; });
                if (left.length === 0) { clearHints(); return "none"; }
                if (left.length === 1 && left[0].label === typed) {
                    var el = left[0].el;
                    var newTab = hintState.newTab;
                    clearHints();
                    if (newTab && el.href) { return "open:" + el.href; }
                    var t = el.tagName;
                    if (t === "INPUT" || t === "TEXTAREA" || t === "SELECT" || el.isContentEditable) { el.focus(); }
                    else { el.click(); }
                    return "done";
                }
                return "pending";
            },
            hintCancel: function () { clearHints(); }
        };
    })();
    """

    /// Starts every fill script; needs `expect` (host as PassStore.host gives it) and `scheme`
    /// ("https:"). The check runs inside the document that would get the secret, so a page that
    /// was replaced or is still loading cannot receive what was approved for another one.
    private static let fillHelpers = """
        var here = location.hostname.toLowerCase().replace(/^\\[|\\]$/g, "").replace(/^www\\./, "");
        if (here !== expect || location.protocol !== scheme) { return "moved"; }
        function vis(e) {
            var r = e.getBoundingClientRect(), s = getComputedStyle(e);
            return r.width > 0 && r.height > 0 && s.visibility !== "hidden" && s.display !== "none"
                && !e.disabled && !e.readOnly;
        }
        function put(e, v) {
            e.focus();
            Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value").set.call(e, v);
            e.dispatchEvent(new Event("input", {bubbles: true}));
            e.dispatchEvent(new Event("change", {bubbles: true}));
        }
        var inputs = Array.from(document.querySelectorAll("input")).filter(vis);
        function textual(e) { return ["text", "email", "tel", ""].indexOf((e.getAttribute("type") || "").toLowerCase()) >= 0; }
    """

    /// Body for callAsyncJavaScript; needs `user` and `pass`. Fills the login form of the main frame.
    /// Returns "both", "pass", "user", "none", or "moved" if the page is not the expected one. Covers one-step forms and the user-name step of two-step logins.
    static let fillLogin = fillHelpers + """
        var pw = inputs.filter(function (e) { return e.type === "password"; })[0];
        var named = /user|email|login|account|ident/i;
        function looksLikeUser(e) {
            return textual(e) && (e.type === "email" || /username|email/.test(e.autocomplete || "")
                || named.test(e.name || "") || named.test(e.id || ""));
        }
        var userField = null;
        if (pw) {
            var scope = pw.form ? inputs.filter(function (e) { return e.form === pw.form; }) : inputs;
            var before = scope.slice(0, scope.indexOf(pw)).filter(textual);
            userField = before.filter(looksLikeUser).pop() || before.pop() || null;
        } else {
            var a = document.activeElement;
            var texts = inputs.filter(textual);
            userField = (a && a.tagName === "INPUT" && textual(a) && vis(a)) ? a
                : (texts.filter(looksLikeUser)[0] || (texts.length === 1 ? texts[0] : null));
        }
        var did = "none";
        if (userField && user) { put(userField, user); did = "user"; }
        if (pw && pass) { put(pw, pass); did = did === "user" ? "both" : "pass"; }
        return did;
    """

    /// Body for callAsyncJavaScript; needs `code`. Fills a one-time code field.
    /// Returns "filled", "none", or "moved" if the page is not the expected one.
    static let fillCode = fillHelpers + """
        var otp = /otp|totp|code|token|2fa|mfa|verif/i;
        var a = document.activeElement;
        var target = (a && a.tagName === "INPUT" && vis(a) && a.type !== "password") ? a
            : inputs.filter(function (e) {
                return e.autocomplete === "one-time-code" || otp.test(e.name || "") || otp.test(e.id || "");
            })[0];
        if (!target) { return "none"; }
        put(target, code);
        return "filled";
    """

    /// Body for callAsyncJavaScript; needs the argument `key`. Returns "name|categoryKey" or "".
    static let jiraStatus = """
    try {
        const r = await fetch("/rest/api/3/issue/" + encodeURIComponent(key) + "?fields=status", { credentials: "same-origin" });
        if (!r.ok) { return ""; }
        const j = await r.json();
        return j.fields.status.name + "|" + j.fields.status.statusCategory.key;
    } catch (e) { return ""; }
    """
}
