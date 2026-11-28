(function () {
    // The one Lean script that runs in the page's own world, and only on docs.google.com (also
    // when a document is embedded in another site). Google Docs draws its text on canvases at half
    // the resolution for Safari and other WebKit browsers, which is blurry on a sharp screen; told
    // the browser is Chrome, it draws at full resolution. Nothing of Lean is reachable from here:
    // no message channel and no functions, only these navigator properties are changed.
    if (location.hostname !== "docs.google.com") { return; }
    var system = /Linux/.test(navigator.platform) ? "X11; Linux x86_64" : "Macintosh; Intel Mac OS X 10_15_7";
    var agent = "Mozilla/5.0 (" + system + ") AppleWebKit/537.36 (KHTML, like Gecko) Chrome/142.0.0.0 Safari/537.36";
    var values = { userAgent: agent, appVersion: agent.slice(8), vendor: "Google Inc." };
    Object.keys(values).forEach(function (name) {
        try {
            Object.defineProperty(Navigator.prototype, name, {
                configurable: true,
                get: function () { return values[name]; }
            });
        } catch (e) {}
    });
})();
