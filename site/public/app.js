// The demo window: a small model of Lean's sidebar, keys and palette. No network, no storage
// except the picked theme.
(function () {
  "use strict";

  const THEMES = [
    ["gruvbox-dark", "Gruvbox Dark"], ["catppuccin-mocha", "Catppuccin Mocha"], ["tokyo-night", "Tokyo Night"],
    ["rose-pine", "Rosé Pine"], ["nord", "Nord"], ["everforest-dark", "Everforest Dark"],
    ["gruvbox-light", "Gruvbox Light"], ["catppuccin-latte", "Catppuccin Latte"], ["solarized-light", "Solarized Light"],
  ];
  const LIVE = 4; // tabs kept awake, as `liveTabs` in Lean's config

  const J = { progress: ["In Progress", "blue"], done: ["Done", "green"], todo: ["To Do", "dim"], review: ["In Review", "yellow"] };
  const groups = [
    { name: "shop", color: "accent", folded: false, tabs: [
      { title: "WEB-214 Checkout rounds VAT twice", url: "https://tracker.example.com/browse/WEB-214", jira: J.progress,
        text: "The order total is rounded per line and again on the sum, so some carts are one cent off.",
        links: ["Linked merge request !412", "WEB-198 Cart badge off by one", "Attach a screenshot", "Comment"] },
      { title: "WEB-198 Cart badge off by one", url: "https://tracker.example.com/browse/WEB-198", jira: J.done,
        text: "The badge counted the removed line until the next reload. Fixed in 4.12.",
        links: ["Release notes 4.12", "WEB-214 Checkout rounds VAT twice", "Reopen issue"] },
      { title: "WEB-231 Search ignores umlauts", url: "https://tracker.example.com/browse/WEB-231", jira: J.review,
        text: "Searching for “Kuchen” finds “Küchen”, searching for “Küchen” finds nothing.",
        links: ["Merge request !419", "Search analyzer settings", "Comment"] },
      { title: "!412 Round once, at the end", url: "https://git.example.com/shop/web/-/merge_requests/412",
        text: "Moves rounding from the line items to the order total. 3 files changed, pipeline passed.",
        links: ["Changes", "Pipeline #8841", "WEB-214", "Approve"] },
      { title: "Checkout", url: "https://shop.test.example.com/checkout", env: "TEST",
        text: "The test shop with the branch deployed. Payments go to the sandbox.",
        links: ["Cart", "Pay with test card", "Order history"] },
      { title: "vite", url: "http://localhost:5173/", env: "LOCAL",
        text: "The dev server of the shop front end.",
        links: ["/checkout", "/cart", "/search?q=Küchen"] },
    ] },
    { name: "infra", color: "blue", folded: false, tabs: [
      { title: "API latency", url: "https://grafana.example.com/d/api-latency", env: "PROD",
        text: "p95 is 182 ms over the last hour. One spike at 14:02 during the deploy.",
        links: ["Last 24 hours", "Errors by route", "Alert rules"] },
      { title: "Pipelines", url: "https://git.example.com/infra/cluster/-/pipelines",
        text: "12 pipelines today, 11 passed. The failed one is the nightly image scan.",
        links: ["Pipeline #8839 failed", "Schedules", "Runners"] },
      { title: "OPS-77 Rotate the registry token", url: "https://tracker.example.com/browse/OPS-77", jira: J.todo,
        text: "The token expires at the end of the month.",
        links: ["Runbook: registry", "Assign to me"] },
    ] },
    { name: "reading", color: "green", folded: false, tabs: [
      { title: "Ghostty themes", url: "https://ghostty.org/docs/features/theme",
        text: "Ghostty ships with hundreds of themes. Lean reads the same files.",
        links: ["List of themes", "Configuration reference"] },
      { title: "WKWebView", url: "https://developer.apple.com/documentation/webkit/wkwebview",
        text: "An object that displays interactive web content, such as for an in-app browser.",
        links: ["WKWebViewConfiguration", "WKContentWorld", "interactionState"] },
    ] },
  ];

  const $ = (id) => document.getElementById(id);
  const win = $("win");
  if (!win) return;
  const side = $("side"), pageInner = $("page-inner"), palette = $("palette"), paletteInput = $("palette-input"),
        paletteList = $("palette-list"), statusUrl = $("status-url"), statusEnv = $("status-env"),
        statusMsg = $("status-msg"), statusKeys = $("status-keys"), mode = $("mode"), progress = $("progress");

  const all = () => groups.flatMap((g) => g.tabs);
  const groupOf = (tab) => groups.find((g) => g.tabs.includes(tab));
  const visible = () => groups.flatMap((g) => (g.folded ? [] : g.tabs));
  let current = groups[0].tabs[0];
  let recent = [current, groups[0].tabs[3], groups[0].tabs[4], groups[1].tabs[0]]; // most recently used first
  let closed = [];
  let hints = null;   // label -> link element while hint mode is on
  let msgTimer = 0;

  const el = (tag, cls, text) => {
    const n = document.createElement(tag);
    if (cls) n.className = cls;
    if (text != null) n.textContent = text;
    return n;
  };
  const awake = (tab) => recent.slice(0, LIVE).includes(tab);

  function flash(text) {
    statusMsg.textContent = text;
    clearTimeout(msgTimer);
    msgTimer = setTimeout(() => { statusMsg.textContent = ""; }, 2200);
  }

  function renderSide() {
    side.textContent = "";
    for (const g of groups) {
      if (!g.tabs.length) continue;
      const head = el("button", "group-head" + (g.folded ? " folded" : ""));
      head.type = "button";
      const sw = el("span", "swatch");
      sw.style.background = `var(--${g.color})`;
      head.append(sw, el("span", "", g.name), el("span", "count", String(g.tabs.length)));
      head.addEventListener("click", () => { g.folded = !g.folded; renderSide(); });
      side.append(head);
      if (g.folded) continue;
      for (const t of g.tabs) {
        const live = awake(t);
        const row = el("button", "tab" + (t === current ? " on" : "") + (live ? "" : " asleep"));
        row.type = "button";
        // A Jira tab keeps the filled dot in its status colour when asleep, as in Lean.
        const dot = el("span", "dot", live || t.jira ? "●" : "○");
        if (t.jira) dot.style.color = `var(--${t.jira[1]})`;
        row.append(dot);
        if (t.env) row.append(el("span", "env " + t.env, t.env));
        row.append(el("span", "title", t.title));
        if (t.jira) {
          const s = el("span", "jira", t.jira[0]);
          s.style.color = `var(--${t.jira[1]})`;
          row.append(s);
        }
        row.addEventListener("click", () => select(t));
        side.append(row);
      }
    }
    const on = side.querySelector(".tab.on");
    if (on && side.scrollHeight > side.clientHeight) on.scrollIntoView({ block: "nearest" });
  }

  function renderPage() {
    const t = current;
    pageInner.textContent = "";
    pageInner.scrollTop = 0;
    if (!t) {
      pageInner.append(el("p", "where", "No tabs left. Press X to reopen the last one."));
      statusUrl.textContent = "";
      statusEnv.textContent = "";
      return;
    }
    if (t.jira) {
      const pill = el("span", "pill", t.jira[0]);
      pill.style.background = `var(--${t.jira[1]})`;
      pageInner.append(pill);
    }
    pageInner.append(el("h4", "", t.title), el("p", "where", t.url), el("p", "", t.text));
    const ul = el("ul");
    for (const l of t.links || []) {
      const li = el("li");
      const a = el("button", "link", l);
      a.type = "button";
      a.addEventListener("click", () => follow(l));
      li.append(a);
      ul.append(li);
    }
    pageInner.append(ul);
    statusUrl.textContent = t.url;
    statusEnv.textContent = "";
    if (t.env) statusEnv.append(el("span", "env " + t.env, t.env));
  }

  function select(tab, quiet) {
    if (!tab) return;
    const wasAsleep = !awake(tab);
    current = tab;
    recent = [tab, ...recent.filter((t) => t !== tab)];
    const g = groupOf(tab);
    if (g) g.folded = false;
    renderSide();
    renderPage();
    if (wasAsleep && !quiet) {
      progress.classList.remove("run");
      void progress.offsetWidth;
      progress.classList.add("run");
      flash("tab woke up");
    }
  }

  function step(d) {
    const v = visible();
    if (!v.length) return;
    const i = v.indexOf(current);
    select(v[(i + d + v.length) % v.length]);
  }
  function stepProject(d) {
    const gs = groups.filter((g) => g.tabs.length);
    if (!gs.length) return;
    const i = gs.indexOf(groupOf(current));
    const g = gs[(i + d + gs.length) % gs.length];
    select(g.tabs[0]);
    flash("project " + g.name);
  }
  function closeTab() {
    if (!current) return;
    const g = groupOf(current), i = g.tabs.indexOf(current);
    closed.push({ tab: current, group: g, index: i });
    g.tabs.splice(i, 1);
    recent = recent.filter((t) => t !== current);
    const next = g.tabs[Math.min(i, g.tabs.length - 1)] || recent[0] || all()[0] || null;
    current = null;
    if (next) select(next, true); else { renderSide(); renderPage(); }
    flash("tab closed, X reopens it");
  }
  function restoreTab() {
    const c = closed.pop();
    if (!c) { flash("nothing to reopen"); return; }
    c.group.tabs.splice(Math.min(c.index, c.group.tabs.length), 0, c.tab);
    select(c.tab, true);
    flash("tab reopened");
  }
  function follow(text) {
    // A link to something that is already open goes to that tab, as Lean does.
    const open = all().find((t) => t !== current && t.title.startsWith(text));
    if (open) { select(open); return; }
    const g = groupOf(current) || groups[0];
    const tab = { title: text, url: "https://example.com/" + encodeURIComponent(text.toLowerCase().replace(/\s+/g, "-")),
                  text: "Opened from a link, and sorted into the project it came from.", links: ["Back to where you were"] };
    g.tabs.splice(g.tabs.indexOf(current) + 1, 0, tab);
    select(tab, true);
    flash("opened in " + g.name);
  }
  function foldGroup() {
    const g = groupOf(current);
    if (!g) return;
    g.folded = !g.folded;
    renderSide();
    flash(g.folded ? g.name + " folded" : g.name + " unfolded");
  }
  function setTheme(id) {
    const t = THEMES.find((x) => x[0] === id) || THEMES[0];
    document.documentElement.dataset.theme = t[0];
    try { localStorage.setItem("lean-theme", t[0]); } catch (e) {}
    document.querySelectorAll("#themes button").forEach((x) => x.setAttribute("aria-pressed", String(x.dataset.theme === t[0])));
    flash("theme: " + t[1]);
  }
  function nextTheme() {
    const i = THEMES.findIndex((t) => t[0] === document.documentElement.dataset.theme);
    setTheme(THEMES[(i + 1) % THEMES.length][0]);
  }
  const themeTags = $("themes");
  if (themeTags) {
    for (const [id, name] of THEMES) {
      const b = el("button", "", name);
      b.type = "button";
      b.dataset.theme = id;
      b.setAttribute("aria-pressed", String(id === document.documentElement.dataset.theme));
      b.addEventListener("click", () => setTheme(id));
      themeTags.append(b);
    }
    themeTags.append(el("span", "more", "+ any Ghostty theme"));
  }
  const themeNext = $("theme-next");
  if (themeNext) themeNext.addEventListener("click", nextTheme);

  // Hint mode: a label on every link of the demo page; typing it follows the link.
  function startHints() {
    const links = [...pageInner.querySelectorAll(".link")];
    if (!links.length) return;
    hints = {};
    links.forEach((a, i) => {
      const label = "asdfghjkl"[i];
      if (!label) return;
      hints[label] = a;
      a.append(el("span", "hint", label.toUpperCase()));
    });
    mode.textContent = "HINT";
    mode.className = "mode hint-mode";
    flash("type a label, Esc cancels");
  }
  function endHints() {
    pageInner.querySelectorAll(".hint").forEach((h) => h.remove());
    hints = null;
    mode.textContent = "NORMAL";
    mode.className = "mode";
  }

  // Palette: tab search.
  let pick = 0, matches = [];
  function openPalette() {
    palette.hidden = false;
    paletteInput.value = "";
    mode.textContent = "SEARCH";
    mode.className = "mode search-mode";
    filterPalette();
    paletteInput.focus({ preventScroll: true });
  }
  function closePalette() {
    palette.hidden = true;
    mode.textContent = "NORMAL";
    mode.className = "mode";
    paletteInput.blur();
  }
  function filterPalette() {
    const q = paletteInput.value.trim().toLowerCase().split(/\s+/).filter(Boolean);
    matches = all().filter((t) => {
      const hay = (t.title + " " + t.url + " " + groupOf(t).name + " " + (t.jira ? t.jira[0] : "") + " " + (t.env || "")).toLowerCase();
      return q.every((w) => hay.includes(w));
    });
    pick = 0;
    drawPalette();
  }
  function drawPalette() {
    paletteList.textContent = "";
    if (!matches.length) { paletteList.append(el("li", "none", "No tab matches")); return; }
    matches.forEach((t, i) => {
      const li = el("li", i === pick ? "on" : "");
      const dot = el("span", "", "●");
      dot.style.color = t.jira ? `var(--${t.jira[1]})` : "var(--dim)";
      li.append(dot);
      if (t.env) li.append(el("span", "env " + t.env, t.env));
      li.append(el("span", "title", t.title), el("span", "proj", groupOf(t).name));
      li.addEventListener("mousedown", (e) => { e.preventDefault(); closePalette(); select(t); });
      paletteList.append(li);
    });
    const on = paletteList.querySelector(".on");
    if (on) on.scrollIntoView({ block: "nearest" });
  }
  paletteInput.addEventListener("input", filterPalette);
  paletteInput.addEventListener("blur", () => { if (!palette.hidden) closePalette(); });
  paletteInput.addEventListener("keydown", (e) => {
    const down = e.key === "ArrowDown" || (e.ctrlKey && (e.key === "j" || e.key === "n"));
    const up = e.key === "ArrowUp" || (e.ctrlKey && (e.key === "k" || e.key === "p"));
    if (e.key === "Escape") { closePalette(); }
    else if (e.key === "Enter") { const t = matches[pick]; closePalette(); if (t) select(t); }
    else if (down) { pick = Math.min(pick + 1, matches.length - 1); drawPalette(); }
    else if (up) { pick = Math.max(pick - 1, 0); drawPalette(); }
    else return;
    e.preventDefault();
  });

  // Scrolling moves the real page: the site is the page Lean is showing.
  const calm = matchMedia("(prefers-reduced-motion: reduce)").matches;
  const scrollBy = (dy) => window.scrollBy({ top: dy, behavior: calm ? "auto" : "smooth" });
  const scrollTo = (y) => window.scrollTo({ top: y, behavior: calm ? "auto" : "smooth" });

  const KEYS = {
    "J": () => step(1), "K": () => step(-1), "gt": () => step(1), "gT": () => step(-1),
    "]": () => stepProject(1), "[": () => stepProject(-1),
    "x": closeTab, "X": restoreTab, "za": foldGroup, "gC": nextTheme, "T": openPalette, "f": startHints,
    "gs": () => { win.classList.toggle("no-side"); },
    "j": () => scrollBy(90), "k": () => scrollBy(-90),
    "d": () => scrollBy(innerHeight / 2), "u": () => scrollBy(-innerHeight / 2),
    "gg": () => scrollTo(0), "G": () => scrollTo(document.documentElement.scrollHeight),
  };
  const DEMO_KEYS = new Set(["J", "K", "gt", "gT", "]", "[", "x", "X", "za", "gC", "T", "f", "gs"]);

  let buffer = "", bufferTimer = 0;
  function showBuffer() { statusKeys.textContent = buffer; }
  function run(seq) {
    const chip = document.querySelector(`.chips button[data-keys="${CSS.escape(seq)}"]`);
    if (chip) { chip.classList.add("pressed"); setTimeout(() => chip.classList.remove("pressed"), 180); }
    KEYS[seq]();
  }
  function demoOnScreen() {
    const r = win.getBoundingClientRect();
    return r.bottom > 80 && r.top < innerHeight - 80;
  }

  document.addEventListener("keydown", (e) => {
    if (e.metaKey || e.ctrlKey || e.altKey || e.isComposing) return;
    const t = e.target;
    if (t instanceof HTMLElement && (t.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(t.tagName))) return;
    if (hints) {
      if (e.key === "Escape") { endHints(); e.preventDefault(); return; }
      if (e.key.length !== 1) return;
      const a = hints[e.key.toLowerCase()];
      endHints();
      if (a) a.click();
      e.preventDefault();
      return;
    }
    if (e.key === "Escape") { buffer = ""; showBuffer(); return; }
    if (e.key.length !== 1 || e.key === " ") return;

    clearTimeout(bufferTimer);
    let seq = buffer + e.key;
    const isPrefix = (s) => Object.keys(KEYS).some((k) => k !== s && k.startsWith(s));
    if (!KEYS[seq] && !isPrefix(seq)) seq = e.key; // the pending key led nowhere; start again
    if (KEYS[seq] && !isPrefix(seq)) {
      buffer = "";
      // Keys that act on the demo only work while it is on screen, so nothing happens out of sight.
      if (!DEMO_KEYS.has(seq) || seq === "gC" || demoOnScreen()) { run(seq); e.preventDefault(); }
    } else if (isPrefix(seq)) {
      buffer = seq;
      bufferTimer = setTimeout(() => { buffer = ""; showBuffer(); }, 1200);
      e.preventDefault();
    } else {
      buffer = "";
    }
    showBuffer();
  });

  $("chips").addEventListener("click", (e) => {
    const b = e.target.closest("button[data-keys]");
    if (!b) return;
    if (hints) endHints();
    run(b.dataset.keys);
    b.blur();
  });

  renderSide();
  renderPage();
})();

// Bars of the benchmark charts.
document.querySelectorAll(".bars").forEach((bars) => {
  const max = Number(bars.dataset.max), unit = bars.dataset.unit;
  bars.querySelectorAll(".bar").forEach((bar) => {
    const v = Number(bar.dataset.v);
    const track = document.createElement("div");
    track.className = "track";
    const fill = document.createElement("div");
    fill.className = "fill";
    fill.style.width = (v / max) * 100 + "%";
    const num = document.createElement("span");
    num.className = "num";
    num.textContent = v.toLocaleString("en-US") + unit;
    track.append(fill, num);
    bar.append(track);
  });
});

// Copy the MCP command, without the prompt sign.
(function () {
  const btn = document.getElementById("copy"), pre = document.getElementById("mcp-cmd");
  if (!btn || !pre) return;
  btn.addEventListener("click", async () => {
    const text = pre.textContent.replace(/^\$\s*/, "");
    try {
      await navigator.clipboard.writeText(text);
      btn.textContent = "Copied";
    } catch (e) {
      btn.textContent = "Select and copy";
    }
    setTimeout(() => { btn.textContent = "Copy"; }, 1800);
  });
})();

// Alpha request form: prints its result like a command would.
(function () {
  const form = document.getElementById("alpha-form");
  if (!form) return;
  const out = document.getElementById("alpha-out"), submit = document.getElementById("alpha-submit");
  const line = (text, cls) => {
    const p = document.createElement("div");
    if (cls) p.className = cls;
    p.textContent = text;
    out.append(p);
    return p;
  };
  const clear = () => { out.textContent = ""; out.hidden = false; };
  const picked = (name) => (form.querySelector(`input[name="${name}"]:checked`) || {}).value || "";

  form.addEventListener("submit", async (e) => {
    e.preventDefault();
    const email = form.email.value.trim();
    clear();
    if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) {
      line("Enter an email address, such as you@example.com.", "bad");
      form.email.focus();
      return;
    }
    submit.disabled = true;
    line("sending…", "cmd");
    let res = null, data = {};
    try {
      res = await fetch("/api/alpha", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ email, browser: picked("browser"), vim: picked("vim"), note: form.note.value, website: form.website.value }),
      });
      data = await res.json().catch(() => ({}));
    } catch (err) {}
    submit.disabled = false;
    clear();
    if (res && res.ok && data.ok) {
      form.classList.add("done");
      line("$ lean alpha request --email " + email, "cmd");
      line("request received", "ok");
      if (data.confirm) {
        line("Check your inbox: a link to confirm is on its way.", "big");
        line("Your request counts once you open the link and press the button there. The link works for 48 hours. No mail? Look in the spam folder, or check the address and send again.", "dim");
      } else if (data.full) {
        line("The first round of 50 seats is taken. You are on the waiting list.", "big");
        line("Seats open up in later rounds, in the order the requests came in. If you had already asked, your place is unchanged.", "dim");
      } else {
        line("You are on the list for the first round.", "big");
        line("Invitations go out in small batches, in the order the requests came in. Watch your inbox.", "dim");
      }
    } else if (res && res.status === 400) {
      line(data.error || "That email address was not accepted. Check it and send again.", "bad");
    } else if (res && res.status === 429) {
      line(data.error || "The list takes no more requests right now. Try again later.", "bad");
    } else if (res) {
      line("The request was not saved. Try again in a minute, or write to hello@leanbrowser.dev.", "bad");
    } else {
      line("No connection to the server. Check your network and send again.", "bad");
    }
  });
})();

// The newest changes on the home page. The list is written by site/changes.py at every
// deployment; without it the row keeps only its link to the full page.
(function () {
  const box = document.getElementById("changes-latest");
  if (!box) return;
  fetch("/changes-latest.html")
    .then((r) => (r.ok && (r.headers.get("Content-Type") || "").includes("text/html") ? r.text() : ""))
    .then((text) => { if (text.trim().startsWith("<ol")) box.innerHTML = text; })
    .catch(() => {});
})();
