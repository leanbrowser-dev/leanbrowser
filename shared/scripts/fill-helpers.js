var here = location.hostname.toLowerCase().replace(/^\[|\]$/g, "").replace(/^www\./, "");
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
