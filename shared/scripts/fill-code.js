var otp = /otp|totp|code|token|2fa|mfa|verif/i;
var a = document.activeElement;
var target = (a && a.tagName === "INPUT" && vis(a) && a.type !== "password") ? a
    : inputs.filter(function (e) {
        return e.autocomplete === "one-time-code" || otp.test(e.name || "") || otp.test(e.id || "");
    })[0];
if (!target) { return "none"; }
put(target, code);
return "filled";
