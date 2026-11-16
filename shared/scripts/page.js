(function () {
    if (window.__lean) { return; }
    var hintState = null;
    var visualState = null;
    // Where the page was before the last jump (gg, G, a mark), for ''.
    var lastY = null;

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

    function jump(y, smooth) {
        var t = scrollTarget();
        lastY = t.scrollTop;
        t.scrollTo({top: y, behavior: smooth ? "smooth" : "instant"});
    }

    function visible(el) {
        var r = el.getBoundingClientRect();
        if (r.width < 3 || r.height < 3) { return false; }
        var s = getComputedStyle(el);
        return s.visibility !== "hidden" && s.display !== "none";
    }

    // A range over the first word that is on screen, to start visual mode from.
    function firstWord() {
        for (var y = 4; y < window.innerHeight; y += 14) {
            for (var x = 8; x < window.innerWidth; x += 60) {
                var r = document.caretRangeFromPoint(x, y);
                if (!r || r.startContainer.nodeType !== 3) { continue; }
                if (!/\S/.test(r.startContainer.data.slice(r.startOffset))) { continue; }
                var box = r.startContainer.parentElement;
                if (!box || box.closest("script, style, noscript") || !visible(box)) { continue; }
                // The caret lands between two letters; start at the beginning of that word.
                var text = r.startContainer.data, at = r.startOffset;
                while (at < text.length && /\s/.test(text[at])) { at++; }
                while (at > 0 && /\S/.test(text[at - 1])) { at--; }
                r.setStart(r.startContainer, at);
                r.collapse(true);
                return r;
            }
        }
        return null;
    }

    // Scrolls so that the moving end of the selection stays on screen.
    function revealFocus(sel) {
        if (!sel.focusNode) { return; }
        var r = document.createRange();
        try { r.setStart(sel.focusNode, sel.focusOffset); } catch (e) { return; }
        var rect = r.getClientRects()[0];
        if (!rect) {
            var el = sel.focusNode.nodeType === 1 ? sel.focusNode : sel.focusNode.parentElement;
            if (!el) { return; }
            rect = el.getBoundingClientRect();
        }
        var margin = 40;
        if (rect.top < margin) { scrollTarget().scrollBy({top: rect.top - margin, behavior: "instant"}); }
        else if (rect.bottom > window.innerHeight - margin) {
            scrollTarget().scrollBy({top: rect.bottom - window.innerHeight + margin, behavior: "instant"});
        }
    }

    // Visual mode keys: [direction, granularity] for Selection.modify.
    var moves = {
        "h": ["backward", "character"], "l": ["forward", "character"],
        "j": ["forward", "line"], "k": ["backward", "line"],
        "w": ["forward", "word"], "e": ["forward", "word"], "b": ["backward", "word"],
        "0": ["backward", "lineboundary"], "^": ["backward", "lineboundary"], "$": ["forward", "lineboundary"],
        "}": ["forward", "paragraph"], "{": ["backward", "paragraph"],
        "G": ["forward", "documentboundary"], "gg": ["backward", "documentboundary"]
    };

    var nextWords = /^(next|next page|more|newer|weiter|n\u00e4chste( seite)?|suivant|siguiente|\u203a|\u00bb|>|>>|\u2192)$/i;
    var prevWords = /^(prev|previous|previous page|back|older|zur\u00fcck|vorherige( seite)?|pr\u00e9c\u00e9dent|anterior|\u2039|\u00ab|<|<<|\u2190)$/i;

    window.__lean = {
        scroll: function (kind, step, smooth, times) {
            var t = scrollTarget();
            var h = window.innerHeight * (times || 1);
            var b = smooth ? "smooth" : "instant";
            step = (step || 70) * (times || 1);
            if (kind === "down") { t.scrollBy({top: step, behavior: b}); }
            else if (kind === "up") { t.scrollBy({top: -step, behavior: b}); }
            else if (kind === "halfDown") { t.scrollBy({top: h / 2, behavior: b}); }
            else if (kind === "halfUp") { t.scrollBy({top: -h / 2, behavior: b}); }
            else if (kind === "top") { jump(0, smooth); }
            else if (kind === "bottom") { jump(t.scrollHeight, smooth); }
        },
        scrollY: function () { return scrollTarget().scrollTop; },
        scrollToY: function (y, smooth) { jump(y, smooth); },
        // Back to where the page was before the last jump; a second call returns again.
        jumpBack: function (smooth) {
            if (lastY === null) { return false; }
            jump(lastY, smooth);
            return true;
        },
        // gi: focuses the first text field on screen, or else the first on the page.
        focusInput: function () {
            var sel = "input:not([type=hidden]):not([type=checkbox]):not([type=radio]):not([type=button])" +
                ":not([type=submit]):not([type=reset]):not([type=file]):not([type=image]):not([type=range])" +
                ":not([type=color]):not([disabled]):not([readonly]), textarea:not([disabled]):not([readonly]), " +
                "[contenteditable=''], [contenteditable=true], [role=textbox], [role=searchbox]";
            var first = null, onScreen = null;
            var all = document.querySelectorAll(sel);
            for (var i = 0; i < all.length && !onScreen; i++) {
                if (!visible(all[i])) { continue; }
                first = first || all[i];
                var r = all[i].getBoundingClientRect();
                if (r.bottom > 0 && r.top < window.innerHeight) { onScreen = all[i]; }
            }
            var el = onScreen || first;
            if (!el) { return false; }
            el.focus();
            if (el.select && el.tagName === "INPUT") { try { el.select(); } catch (e) {} }
            return true;
        },
        // The page's link to its next or previous page: rel=next/prev first, then a link named so.
        follow: function (next) {
            var rel = next ? "next" : "prev";
            var el = document.querySelector("a[rel~=" + rel + "][href], link[rel~=" + rel + "][href]");
            if (!el) {
                var words = next ? nextWords : prevWords;
                var all = document.querySelectorAll("a[href], button, [role=button], [role=link]");
                // The last match wins: pagers sit below the content.
                for (var i = all.length - 1; i >= 0 && !el; i--) {
                    var text = (all[i].getAttribute("aria-label") || all[i].textContent || "").trim();
                    if (text.length < 24 && words.test(text) && visible(all[i])) { el = all[i]; }
                }
            }
            if (!el) { return false; }
            if (el.tagName === "LINK") { location.href = el.href; } else { el.click(); }
            return true;
        },
        // v: selects by keyboard. Starts from the page's selection (a find match, say) or the first word on screen.
        visual: function () {
            var sel = getSelection();
            if (sel.rangeCount === 0 || sel.isCollapsed) {
                var r = firstWord();
                if (!r) { return false; }
                sel.removeAllRanges();
                sel.addRange(r);
                sel.modify("extend", "forward", "word");
            }
            visualState = { pending: "" };
            return true;
        },
        // Returns "pending", "exit" or "yank:" and the selected text.
        visualKey: function (key) {
            var sel = getSelection();
            if (!visualState || sel.rangeCount === 0) { visualState = null; return "exit"; }
            key = visualState.pending + key;
            visualState.pending = "";
            if (key === "g") { visualState.pending = "g"; return "pending"; }
            if (key === "y") {
                var text = sel.toString();
                sel.removeAllRanges();
                visualState = null;
                return "yank:" + text;
            }
            if (key === "o") {
                sel.setBaseAndExtent(sel.focusNode, sel.focusOffset, sel.anchorNode, sel.anchorOffset);
            } else if (moves[key]) {
                sel.modify("extend", moves[key][0], moves[key][1]);
            } else {
                return "pending";
            }
            revealFocus(sel);
            return "pending";
        },
        visualCancel: function () {
            if (visualState) { getSelection().removeAllRanges(); }
            visualState = null;
        },
        blur: function () {
            if (document.activeElement && document.activeElement.blur) { document.activeElement.blur(); }
        },
        // kind: "" follows the link, "tab" opens it in a new tab, "copy" copies its address.
        hints: function (chars, kind) {
            clearHints();
            var sel = kind === "copy" ? "a[href]" : "a[href], button, input:not([type=hidden]), select, textarea, summary, [role=button], [role=link], [role=tab], [role=menuitem], [onclick], [tabindex]:not([tabindex='-1'])";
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
            hintState = { box: box, items: items, typed: "", kind: kind || "" };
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
                var kind = hintState.kind;
                clearHints();
                if (kind === "copy") { return "copy:" + el.href; }
                if (kind === "tab" && el.href) { return "open:" + el.href; }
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
