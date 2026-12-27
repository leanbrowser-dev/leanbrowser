(function () {
    // Tells Lean whether this frame plays something with sound, so the tab can be marked,
    // found and paused.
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

    // Tells Lean once that this frame has a video, so Space can play and pause it there and
    // opens the tab search on pages without one, with no question to the page.
    var video = false;
    function hasVideo(present) {
        if (present === video) { return; }
        video = present;
        try {
            window.webkit.messageHandlers.lean.postMessage({ type: "mediaVideo", frame: frame, present: present, top: window === window.top });
        } catch (e) {}
    }
    // A video someone would play. Muted loops are GIFs as MP4 (WhatsApp, Slack, X), not that.
    function real(el) { return el instanceof HTMLVideoElement && !(el.muted && el.loop); }
    function videoSeen(event) {
        if (real(event.target)) { hasVideo(true); }
    }

    window.addEventListener("pagehide", function () {
        media().forEach(position);
        playing.clear();
        report();
        hasVideo(false);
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

    // Where Lean moved a video to, until the move has held. Players such as joyn.at's put the
    // video back to its start once their ad is over; the move is made again then, and nothing
    // is reported meanwhile, or the start would overwrite the position kept.
    var target = new WeakMap();
    function hold(event) {
        var el = event.target, t = target.get(el);
        if (t === undefined || !lasting(el)) { return; }
        if (Math.abs(el.currentTime - t.time) < 5) {
            // Playing at the right place for a moment: the move has held.
            if (!el.paused && ++t.seen > 3) { target.delete(el); }
            return;
        }
        if (el.currentTime < 5 && t.tries < 5) { t.tries++; t.seen = 0; el.currentTime = t.time; }
        else { target.delete(el); }
    }

    function position(el) {
        if (target.has(el)) { return; }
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
    function stopped(event) {
        if (event.target instanceof HTMLMediaElement) { position(event.target); }
    }

    // Media events do not bubble, but they pass the document while capturing. timeupdate as
    // well: after an ad, YouTube puts the video into the same element, and the other events can
    // pass while the player still counts as showing the ad.
    var handlers = [
        [update, ["play", "playing", "pause", "ended", "emptied", "volumechange"]],
        [videoSeen, ["loadedmetadata", "play"]],
        [ask, ["loadedmetadata", "durationchange", "playing", "timeupdate"]],
        [stopped, ["pause", "seeked", "ended"]],
        [hold, ["playing", "timeupdate"]]
    ];
    var listening = new WeakSet();
    function listen(root) {
        listening.add(root);
        handlers.forEach(function (h) {
            h[1].forEach(function (name) { root.addEventListener(name, h[0], true); });
        });
    }
    listen(document);

    // Media events do not leave a shadow root either, so a player that keeps its video in one
    // (joyn.at) is listened to inside it. Such roots are found by looking through the page a few
    // times after it loads and after a click in it; Space and gm look as well.
    var hidden = new Set();

    // Every video and audio element of the page, also those in open shadow roots.
    function deep() {
        var found = [];
        (function walk(root) {
            root.querySelectorAll("*").forEach(function (el) {
                if (el instanceof HTMLMediaElement) {
                    found.push(el);
                    if (root !== document && !hidden.has(el)) { hidden.add(el); seen(el); }
                }
                if (el.shadowRoot) {
                    if (!listening.has(el.shadowRoot)) { listen(el.shadowRoot); }
                    walk(el.shadowRoot);
                }
            });
        })(document);
        return found;
    }

    // What the events would have told about an element found late.
    function seen(el) {
        var event = { target: el };
        if (el.readyState >= 1) { videoSeen(event); ask(event); }
        if (!el.paused) { videoSeen(event); update(event); }
    }

    // The media elements known without looking through the shadow roots again.
    function media() {
        var found = Array.from(document.querySelectorAll("video, audio"));
        hidden.forEach(function (el) {
            if (el.isConnected) { found.push(el); } else { hidden.delete(el); }
        });
        return found;
    }

    [1000, 4000, 12000, 30000].forEach(function (t) { setTimeout(deep, t); });
    var again = 0;
    window.addEventListener("click", function () {
        clearTimeout(again);
        again = setTimeout(deep, 1500);
    }, true);

    setInterval(function () {
        var all = media();
        all.forEach(function (el) {
            if (!el.paused && !el.ended) { position(el); }
        });
        // Pages that never unload (WhatsApp, other web apps) remove their videos instead.
        if (video && !all.some(real)) { hasVideo(false); }
    }, 10000);

    // The biggest video on screen, if it is big enough to be what the page is about.
    function mainVideo(media, any) {
        var best = null, size = 0;
        media.forEach(function (el) {
            if (!any && !(el instanceof HTMLVideoElement)) { return; }
            var r = el.getBoundingClientRect();
            var w = Math.min(r.right, innerWidth) - Math.max(r.left, 0);
            var h = Math.min(r.bottom, innerHeight) - Math.max(r.top, 0);
            if (r.width < 160 || r.height < 90 || w <= 0 || h <= 0) { return; }
            if (w * h > size) { size = w * h; best = el; }
        });
        return best;
    }

    // The player around a video: the outermost element of the same size, so the site's own
    // controls stay over the video in fullscreen. Crosses shadow roots (joyn.at), and passes
    // over elements without a box of their own (display: contents, such as the <slot> joyn.at
    // puts its video in), which measure 0x0. Netflix gives its video a height of its own, so no
    // box around it has the same size: there it is the element that holds the whole player.
    function player(el) {
        var netflix = /(^|\.)netflix\.com$/.test(location.hostname) && el.closest(".watch-video");
        if (netflix) { return netflix; }
        var r = el.getBoundingClientRect(), best = el, at = el;
        for (var i = 0; i < 20; i++) {
            var up = at.parentElement || (at.getRootNode && at.getRootNode().host);
            if (!up || up === document.body || up === document.documentElement) { break; }
            at = up;
            if (getComputedStyle(up).display === "contents") { continue; }
            var u = up.getBoundingClientRect();
            if (Math.abs(u.width - r.width) > 3 || Math.abs(u.height - r.height) > 3) { break; }
            best = up;
        }
        return best;
    }

    var commands = {
        // Space: pauses what plays in this frame, or plays the main video on screen, or what
        // this paused last. Answers what it did ("paused", "played"), "" for nothing.
        toggle: function () {
            var media = deep();
            var on = media.filter(function (el) { return !el.paused && !el.ended; });
            if (on.length) {
                last = on;
                on.forEach(function (el) { try { el.pause(); } catch (e) {} });
                return "paused";
            }
            var main = mainVideo(media);
            var again = main ? [main] : last.filter(function (el) { return el.isConnected; });
            if (!again.length) { return ""; }
            again.forEach(function (el) { try { el.play(); } catch (e) {} });
            return "played";
        },
        // gv: leaves fullscreen, or shows the main video of this frame (or what plays in it) in
        // fullscreen. Without one and with `frames` (Linux, where the command runs in the top
        // frame only) the biggest embedded frame instead, which is usually a player.
        // Answers "left", "entered", "" for nothing.
        fullscreen: function (frames) {
            var d = document;
            if (d.fullscreenElement || d.webkitFullscreenElement) {
                try { (d.exitFullscreen || d.webkitExitFullscreen).call(d); } catch (e) {}
                return "left";
            }
            var media = deep();
            var el = mainVideo(media) || media.filter(function (m) {
                return m instanceof HTMLVideoElement && !m.paused && !m.ended;
            })[0];
            // YouTube's own button: its player fills the screen only when it is asked itself, and
            // its video sits in a box without a height, where `player` stops. The bare video
            // would cover the controls, with no way to skip. The second name is in embedded players.
            if (el && /(^|\.)youtube(-nocookie)?\.com$/.test(location.hostname)) {
                var own = Array.from(d.querySelectorAll(".ytp-fullscreen-button, button.fullscreen-icon")).filter(function (b) {
                    return b.getClientRects().length && !b.disabled && b.getAttribute("aria-disabled") !== "true";
                })[0];
                if (own) {
                    own.click();
                    return "entered";
                }
            }
            if (el) {
                el = player(el);
            } else if (frames) {
                el = mainVideo(Array.from(d.querySelectorAll("iframe")), true);
            }
            if (!el) { return ""; }
            try { (el.requestFullscreen || el.webkitRequestFullscreen).call(el); } catch (e) { return ""; }
            return "entered";
        },
        pause: function () {
            var now = Array.from(playing);
            if (now.length) { last = now; }
            now.forEach(function (el) { try { el.pause(); } catch (e) {} });
        },
        // For players the events above never reach (a video inside a player's shadow root):
        // looks through the page and the open shadow roots in it and pauses what plays there.
        pauseDeep: function () {
            var found = deep().filter(function (el) { return !el.paused && !el.ended; });
            if (found.length) { last = found; }
            found.forEach(function (el) { try { el.pause(); } catch (e) {} });
        },
        resume: function () {
            last.forEach(function (el) { try { el.play(); } catch (e) {} });
        },
        // Lean's answer to a question: the position to go to, or -1 if it has none.
        seek: function (time, duration) {
            media().forEach(function (el) {
                if (!isFinite(el.duration) || Math.abs(el.duration - duration) >= 2) { return; }
                answered.set(el, el.duration);
                if (time >= 0 && lasting(el) && Math.abs(el.currentTime - time) > 5) {
                    el.currentTime = time;
                    target.set(el, { time: time, tries: 0, seen: 0 });
                }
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
        // Whether something with sound plays here, also in open shadow roots. WebKit counts
        // muted loops as playing too; Lean asks this before taking its word.
        audible: function () { return deep().some(audible); },
        toggle: commands.toggle,
        fullscreen: commands.fullscreen,
        // A command for this frame and every frame below it.
        all: function (name, args) {
            if (!Object.prototype.hasOwnProperty.call(commands, name)) { return; }
            commands[name].apply(null, args || []);
            relay(name, args);
        }
    };
})();
