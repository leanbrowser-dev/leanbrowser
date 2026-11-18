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
    window.addEventListener("pagehide", function () {
        document.querySelectorAll("video, audio").forEach(position);
        playing.clear();
        report();
    });

    // Position of a longer video or recording, so Lean can return to it after a reload or a
    // restart. Short clips, live streams and YouTube's ads are left alone.
    function lasting(el) {
        if (!isFinite(el.duration) || el.duration < 60) { return false; }
        return !(el.closest && el.closest(".ad-showing, .ad-interrupting"));
    }

    function post(body) {
        body.frame = frame;
        body.url = location.href;
        try { window.webkit.messageHandlers.lean.postMessage(body); } catch (e) {}
    }

    // Lean has answered for these (by their length). Before that nothing is reported: a video
    // that starts at 0:00 would otherwise overwrite the position it is about to be moved to.
    var answered = new WeakMap();

    function position(el) {
        if (lasting(el) && el.currentTime > 0 && Math.abs((answered.get(el) || 0) - el.duration) < 2) {
            post({ type: "mediaPosition", time: el.currentTime, duration: el.duration });
        }
    }

    // Asks once per loaded video whether Lean has a position for it.
    var asked = new WeakMap();
    function ask(event) {
        var el = event.target;
        if (!(el instanceof HTMLMediaElement) || !lasting(el)) { return; }
        if (Math.abs((asked.get(el) || 0) - el.duration) < 2) { return; }
        asked.set(el, el.duration);
        post({ type: "mediaAsk", duration: el.duration });
    }
    // timeupdate as well: after an ad, YouTube puts the video into the same element, and the
    // other events can pass while the player still counts as showing the ad.
    ["loadedmetadata", "durationchange", "playing", "timeupdate"].forEach(function (name) {
        document.addEventListener(name, ask, true);
    });
    ["pause", "seeked", "ended"].forEach(function (name) {
        document.addEventListener(name, function (event) {
            if (event.target instanceof HTMLMediaElement) { position(event.target); }
        }, true);
    });
    setInterval(function () {
        document.querySelectorAll("video, audio").forEach(function (el) {
            if (!el.paused && !el.ended) { position(el); }
        });
    }, 10000);

    window.__leanMedia = {
        resume: function () {
            last.forEach(function (el) { try { el.play(); } catch (e) {} });
        },
        // Lean's answer to a question: the position to go to, or -1 if it has none.
        seek: function (time, duration) {
            document.querySelectorAll("video, audio").forEach(function (el) {
                if (!isFinite(el.duration) || Math.abs(el.duration - duration) >= 2) { return; }
                answered.set(el, el.duration);
                if (time >= 0 && lasting(el) && Math.abs(el.currentTime - time) > 5) { el.currentTime = time; }
            });
        }
    };
})();
