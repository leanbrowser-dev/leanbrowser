(function () {
    // YouTube sends its video ads from the same servers as the videos, so no list can block them.
    // This skips them instead: the ad is muted, moved to its end, and its Skip button pressed.
    if (window.__leanYouTube) { return; }
    if (!/(^|\.)youtube(-nocookie)?\.com$/.test(location.hostname)) { return; }
    window.__leanYouTube = true;

    // The viewer's own sound and speed, kept while an ad is being skipped.
    var saved = null;
    var watched = null;
    var observer = new MutationObserver(check);

    // Ad slots around the player and in the lists.
    try {
        var sheet = new CSSStyleSheet();
        sheet.replaceSync("ytd-ad-slot-renderer, ytd-in-feed-ad-layout-renderer, ytd-promoted-sparkles-web-renderer, " +
            "ytd-banner-promo-renderer, ytd-statement-banner-renderer, #masthead-ad, #player-ads, " +
            ".ytp-ad-overlay-container, .ytp-ad-message-container { display: none !important; }");
        document.adoptedStyleSheets = document.adoptedStyleSheets.concat(sheet);
    } catch (e) {}

    function check() {
        var player = watched && watched.isConnected ? watched : document.querySelector("#movie_player, .html5-video-player");
        if (!player) { return; }
        if (player !== watched) {
            observer.disconnect();
            observer.observe(player, { attributes: true, attributeFilter: ["class"] });
            watched = player;
        }
        var video = player.querySelector("video");
        if (!video) { return; }
        if (!player.classList.contains("ad-showing") && !player.classList.contains("ad-interrupting")) {
            if (saved) {
                video.muted = saved.muted;
                if (saved.fast) { video.playbackRate = saved.rate; }
                saved = null;
            }
            return;
        }
        if (!saved) { saved = { muted: video.muted, rate: video.playbackRate, fast: false }; }
        video.muted = true;
        var skip = player.querySelector(".ytp-skip-ad-button, .ytp-ad-skip-button, .ytp-ad-skip-button-modern, .ytp-ad-skip-button-slot button");
        if (skip) { skip.click(); }
        if (isFinite(video.duration) && video.duration > 0) {
            if (video.currentTime < video.duration - 0.3) { video.currentTime = video.duration - 0.1; }
        } else if (!saved.fast) {
            // No length yet: run it as fast as the player allows until there is one.
            saved.fast = true;
            video.playbackRate = 16;
        }
    }

    // The observer reacts at once when an ad starts; the timer finds the player, which YouTube
    // builds late and rebuilds between videos, and catches the second ad of a pair.
    setInterval(check, 500);
    check();
})();
