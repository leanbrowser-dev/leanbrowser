// Documentation pages: the navigation on the left, "On this page" on the right, previous and
// next at the bottom, a copy button on code. The pages themselves are plain HTML.
(function () {
  "use strict";

  // The one list of pages. A new page goes here and nowhere else.
  const NAV = [
    ["Start", [["A look at Lean", "/docs/"], ["First steps", "/docs/first-steps"], ["Linux", "/docs/linux"]]],
    ["Use", [["Keys", "/docs/keys"], ["Command line", "/docs/command-line"],
             ["Projects and tabs", "/docs/projects"], ["Panes", "/docs/panes"], ["Workspaces", "/docs/workspaces"],
             ["Notepad and downloads", "/docs/notepad"]]],
    ["Customize", [["Configuration", "/docs/configuration"], ["Themes", "/docs/themes"]]],
    ["Connect", [["Claude Code", "/docs/claude-code"], ["Passwords", "/docs/passwords"]]],
    ["Reference", [["Security", "/docs/security"], ["Limits", "/docs/limits"]]],
  ];

  const el = (tag, cls, text) => {
    const n = document.createElement(tag);
    if (cls) n.className = cls;
    if (text != null) n.textContent = text;
    return n;
  };
  // "/docs/keys", "/docs/keys" and "/docs/index" all name their page the same way.
  const norm = (p) => p.replace(/index\.html$/, "").replace(/\.html$/, "").replace(/\/$/, "") || "/";
  const here = norm(location.pathname);

  const nav = document.getElementById("docs-nav");
  const flat = [];
  if (nav) {
    nav.textContent = "";
    const toggle = el("button", "docs-menu", "Menu");
    toggle.type = "button";
    toggle.setAttribute("aria-expanded", "false");
    const lists = el("div", "docs-lists");
    toggle.addEventListener("click", () => {
      const open = nav.classList.toggle("open");
      toggle.setAttribute("aria-expanded", String(open));
    });
    nav.append(toggle, lists);
    for (const [section, pages] of NAV) {
      lists.append(el("h2", "", section));
      const ul = el("ul");
      for (const [title, href] of pages) {
        flat.push([title, href]);
        const a = el("a", "", title);
        a.href = href;
        if (norm(href) === here) a.setAttribute("aria-current", "page");
        const li = el("li");
        li.append(a);
        ul.append(li);
      }
      lists.append(ul);
    }
  }

  // Previous and next page.
  const next = document.getElementById("docs-next");
  const at = flat.findIndex(([, href]) => norm(href) === here);
  if (next && at >= 0) {
    const link = (item, label, cls) => {
      if (!item) return el("span");
      const a = el("a", cls);
      a.href = item[1];
      a.append(el("span", "dim", label), el("b", "", item[0]));
      return a;
    };
    next.append(link(flat[at - 1], "Previous", "prev"), link(flat[at + 1], "Next", "next"));
  }

  // On this page.
  const toc = document.getElementById("docs-toc");
  const heads = [...document.querySelectorAll(".docs-body h2[id], .docs-body h3[id]")];
  if (toc && heads.length > 1) {
    toc.append(el("h2", "", "On this page"));
    const ul = el("ul");
    const links = new Map();
    for (const h of heads) {
      const a = el("a", h.tagName === "H3" ? "sub" : "", h.textContent);
      a.href = "#" + h.id;
      links.set(h, a);
      const li = el("li");
      li.append(a);
      ul.append(li);
    }
    toc.append(ul);
    // Mark the section that is at the top of the window.
    const mark = () => {
      let current = heads[0];
      for (const h of heads) if (h.getBoundingClientRect().top < 120) current = h;
      links.forEach((a, h) => a.classList.toggle("on", h === current));
    };
    addEventListener("scroll", mark, { passive: true });
    mark();
  }

  // Headings link to themselves, so a section can be shared.
  for (const h of heads) {
    const a = el("a", "anchor", "#");
    a.href = "#" + h.id;
    a.setAttribute("aria-label", "Link to this section");
    h.append(" ", a);
  }

  // Copy buttons on code blocks.
  for (const pre of document.querySelectorAll("pre.code")) {
    const b = el("button", "copy", "copy");
    b.type = "button";
    b.addEventListener("click", async () => {
      try {
        await navigator.clipboard.writeText(pre.firstChild.textContent);
        b.textContent = "copied";
      } catch (e) {
        b.textContent = "select and copy";
      }
      setTimeout(() => { b.textContent = "copy"; }, 1600);
    });
    pre.append(b);
  }

  // The keys that scroll any page in Lean scroll these pages too.
  const calm = matchMedia("(prefers-reduced-motion: reduce)").matches;
  const by = (dy) => scrollBy({ top: dy, behavior: calm ? "auto" : "smooth" });
  let pending = "";
  addEventListener("keydown", (e) => {
    if (e.metaKey || e.ctrlKey || e.altKey) return;
    const t = e.target;
    if (t instanceof HTMLElement && (t.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(t.tagName))) return;
    const seq = pending + e.key;
    pending = "";
    if (e.key === "j") by(90);
    else if (e.key === "k") by(-90);
    else if (e.key === "d") by(innerHeight / 2);
    else if (e.key === "u") by(-innerHeight / 2);
    else if (e.key === "G") scrollTo({ top: document.documentElement.scrollHeight, behavior: calm ? "auto" : "smooth" });
    else if (seq === "gg") scrollTo({ top: 0, behavior: calm ? "auto" : "smooth" });
    else if (e.key === "g") pending = "g";
    else if (e.key === "]" && flat[at + 1]) location.href = flat[at + 1][1];
    else if (e.key === "[" && flat[at - 1]) location.href = flat[at - 1][1];
  });
})();
