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
