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
