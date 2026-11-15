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
