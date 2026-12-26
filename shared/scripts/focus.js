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
    // Proton Pass's box at a login field asks for its PIN, and its script puts the cursor into the
    // first digit, but WebKit keeps the keyboard with the page around the box: the box looks ready
    // and the digits go elsewhere. When the PIN field appears in such a box, Lean hands the
    // keyboard to it (focusWanted). Only for the PIN field, so a box of suggestions never takes the
    // keyboard from a field being typed in.
    // The field is there before the box is on screen (ebanking.easybank.at). Handed over that early,
    // the box has the keyboard but no digit the cursor, as Proton tries that only once. So Lean
    // waits for the box to show, and looks for up to two seconds whether a digit has the cursor.
    if (!top && /extension/.test(location.protocol)) {
        var asked = new WeakSet();
        var hand = function (pin, tries) {
            if (!pin.isConnected || !tries) { return; }
            if (window.innerHeight > 0 && pin.getClientRects().length) {
                if (!document.hasFocus()) {
                    try { window.webkit.messageHandlers.lean.postMessage({ type: "focusWanted" }); } catch (e) {}
                } else if (editable(active())) {
                    return;
                } else {
                    pin.focus();
                }
            }
            setTimeout(function () { hand(pin, tries - 1); }, 50);
        };
        var claim = function () {
            var pin = document.querySelector(".pass-pin--input input");
            if (!pin || asked.has(pin)) { return; }
            asked.add(pin);
            hand(pin, 40);
        };
        new MutationObserver(claim).observe(document, { childList: true, subtree: true });
        setTimeout(claim, 0);
    }
    window.__leanReport = report;
    window.__leanBlur = function () { var el = active(); if (el && el.blur) { el.blur(); } };
    document.addEventListener("focusin", report, true);
    document.addEventListener("focusout", function () { setTimeout(report, 0); }, true);
    // A click into a field that has the focus already moves no focus, so it is reported too:
    // this gets typing back when Lean and the page disagree about where the focus is.
    document.addEventListener("mousedown", function () { setTimeout(report, 0); }, true);
})();
