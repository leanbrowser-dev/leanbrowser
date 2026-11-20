(function () {
    if (window.__leanFocus) { return; }
    window.__leanFocus = true;
    // A box an extension puts into the page (Proton Pass at a login field) gets no scroll bars.
    // With scroll bars that take up room (a mouse is connected), a box that sizes itself to its
    // content flickers: the bar comes, the content gets narrower and shorter, the bar goes again.
    if (window !== window.top && /extension/.test(location.protocol)) {
        try {
            var bars = new CSSStyleSheet();
            bars.replaceSync("* { scrollbar-width: none !important; } *::-webkit-scrollbar { display: none !important; }");
            document.adoptedStyleSheets = Array.prototype.concat.call(document.adoptedStyleSheets, [bars]);
        } catch (e) {}
    }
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
    // Names this frame in its reports, so a late "no field" from one frame does not undo the
    // "field" another frame reported after it.
    var frame = Math.random().toString(36).slice(2);
    var top = window === window.top;
    function active() {
        var el = document.activeElement;
        while (el && el.shadowRoot && el.shadowRoot.activeElement) { el = el.shadowRoot.activeElement; }
        return el;
    }
    function report() {
        var el = active();
        // Focus that went into a frame is that frame's to report.
        if (el && (el.tagName === "IFRAME" || el.tagName === "FRAME")) { return; }
        // A frame that lost the focus still names its field as the active element.
        var on = editable(el) && (top || document.hasFocus());
        try {
            window.webkit.messageHandlers.lean.postMessage({ type: "focus", editable: on, frame: frame, top: top });
        } catch (e) {}
    }
    window.__leanReport = report;
    window.__leanBlur = function () { var el = active(); if (el && el.blur) { el.blur(); } };
    document.addEventListener("focusin", report, true);
    document.addEventListener("focusout", function () { setTimeout(report, 0); }, true);
    // A click into a field that has the focus already moves no focus, so it is reported too:
    // this gets typing back when Lean and the page disagree about where the focus is.
    document.addEventListener("mousedown", function () { setTimeout(report, 0); }, true);
})();
