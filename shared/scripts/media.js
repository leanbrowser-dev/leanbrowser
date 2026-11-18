(function () {
    // Tells Lean whether this frame plays something with sound, so the tab can be marked,
    // found and paused. Media events do not bubble, but they pass the document while capturing.
    if (window.__leanMedia) { return; }
    var frame = Math.random().toString(36).slice(2);
    var playing = new Set();
    // What played last, for resuming after a pause from Lean.
    var last = [];
    var sent = false;

    function audible(el) { return !el.paused && !el.ended && !el.muted && el.volume > 0; }

    function report() {
        var now = playing.size > 0;
        if (now) { last = Array.from(playing); }
        if (now === sent) { return; }
        sent = now;
        try {
            window.webkit.messageHandlers.lean.postMessage({ type: "media", frame: frame, playing: now });
        } catch (e) {}
    }

    function update(event) {
        var el = event.target;
        if (!(el instanceof HTMLMediaElement)) { return; }
        if (audible(el)) { playing.add(el); } else { playing.delete(el); }
        report();
    }

    ["play", "playing", "pause", "ended", "emptied", "volumechange"].forEach(function (name) {
        document.addEventListener(name, update, true);
    });
    window.addEventListener("pagehide", function () { playing.clear(); report(); });

    window.__leanMedia = {
        resume: function () {
            last.forEach(function (el) { try { el.play(); } catch (e) {} });
        }
    };
})();
