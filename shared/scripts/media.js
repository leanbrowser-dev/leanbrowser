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

    var commands = {
        pause: function () {
            var now = Array.from(playing);
            if (now.length) { last = now; }
            now.forEach(function (el) { try { el.pause(); } catch (e) {} });
        },
        // For players the events above never reach (a video inside a player's shadow root):
        // looks through the page and the open shadow roots in it and pauses what plays there.
        pauseDeep: function () {
            var found = [];
            (function walk(root) {
                root.querySelectorAll("*").forEach(function (el) {
                    if (el instanceof HTMLMediaElement && !el.paused && !el.ended) { found.push(el); }
                    if (el.shadowRoot) { walk(el.shadowRoot); }
                });
            })(document);
            if (found.length) { last = found; }
            found.forEach(function (el) { try { el.pause(); } catch (e) {} });
        },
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

    // Linux: WebKitGTK runs Lean's scripts in the top frame only, so a command is passed on to
    // the frames below. Each frame takes it only from its parent and with the key Lean put into
    // this world at start (`__leanKey`); without that key (the Mac) nothing is passed on.
    function relay(name, args) {
        for (var i = 0; i < window.frames.length; i++) {
            try { window.frames[i].postMessage({ leanMedia: name, args: args, key: window.__leanKey }, "*"); } catch (e) {}
        }
    }
    window.addEventListener("message", function (event) {
        var d = event.data;
        if (!window.__leanKey || !d || d.key !== window.__leanKey || event.source !== window.parent
            || !Object.prototype.hasOwnProperty.call(commands, d.leanMedia)) { return; }
        commands[d.leanMedia].apply(null, d.args || []);
        relay(d.leanMedia, d.args);
    });

    window.__leanMedia = {
        resume: commands.resume,
        seek: commands.seek,
        pause: commands.pause,
        pauseDeep: commands.pauseDeep,
        // A command for this frame and every frame below it.
        all: function (name, args) {
            if (!Object.prototype.hasOwnProperty.call(commands, name)) { return; }
            commands[name].apply(null, args || []);
            relay(name, args);
        }
    };
})();
