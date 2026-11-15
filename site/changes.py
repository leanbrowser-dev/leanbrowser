#!/usr/bin/env python3
"""Writes the page of changes (public/changes.html) and the short list for the home page
(public/changes-latest.html) from the git history, drawn as a git graph with one lane for the
app and one for the website.

Both files are generated and not committed; deploy.sh runs this before every upload.

What becomes public: the first line of a commit message, its short hash, its date and the
version it produced. Never the body. Only commits of the types in SHOWN are listed; put
"[private]" anywhere in a subject to keep that commit off the page.

    python3 site/changes.py
"""
import html
import re
import subprocess
import sys
from datetime import date
from pathlib import Path

SITE = Path(__file__).resolve().parent
PUBLIC = SITE / "public"
BASE = "https://www.leanbrowser.dev"
# build.sh stamps a build with "v0.<commits + OFFSET>"; keep the two in step.
OFFSET = 37
SHOWN = {"feat", "fix", "perf", "refactor", "init"}
LATEST = 6
# Where the two lanes run, in pixels from the left of the graph column (see .graph in style.css).
X = {"app": 11, "site": 31}
MONTHS = "Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec".split()


def commits():
    out = subprocess.run(
        ["git", "-C", str(SITE), "log", "--reverse", "--date=short", "--format=%h%x09%ad%x09%s"],
        check=True, capture_output=True, text=True).stdout
    rows = []
    for number, line in enumerate(out.splitlines(), start=1):
        short, day, subject = line.split("\t", 2)
        m = re.match(r"^(\w+)(?:\(([^)]*)\))?!?:\s*(.+)$", subject)
        kind, scope, text = (m.group(1).lower(), m.group(2) or "", m.group(3)) if m else ("init", "", subject)
        if number == 1:
            kind = "init"
        if kind not in SHOWN or "[private]" in subject:
            continue
        rows.append({
            "hash": short, "day": day, "kind": kind, "text": text,
            "lane": "site" if scope == "site" else "app",
            "version": "v0.%03d" % (number + OFFSET),
        })
    return rows


def check(rows):
    """Stops before anything that looks like an address or a link reaches the page."""
    for r in rows:
        if re.search(r"[\w.+-]+@[\w-]+\.[\w.-]+|https?://|\b\d{1,3}(\.\d{1,3}){3}\b", r["text"]):
            sys.exit(f"changes.py: commit {r['hash']} has an address or a link in its subject; "
                     "reword it or add [private], then run again.")


def graph(row, index, rows):
    """The lanes of one row. `rows` is oldest first. Lines are boxes that stretch with the row,
    so they meet the rows above and below whatever the height of the text."""
    first_site = next((i for i, r in enumerate(rows) if r["lane"] == "site"), None)
    top, bottom = index == len(rows) - 1, index == 0
    parts = []

    def line(lane, up, down):
        if up:
            parts.append(f'<i class="ln {lane} u"></i>')
        if down:
            parts.append(f'<i class="ln {lane} d"></i>')

    # The app lane runs through every row, from the first commit to the newest.
    line("app", not top, not bottom)
    # The site lane leaves the app lane at the first site commit and runs up from there.
    if first_site is not None:
        if index == first_site:
            parts.append('<svg class="br" viewBox="0 0 44 17" width="44" height="17">'
                         f'<path d="M{X["site"]} 0C{X["site"]} 10 {X["app"]} 7 {X["app"]} 17"/></svg>')
            line("site", not top, False)
        elif index > first_site:
            line("site", not top, True)
    parts.append(f'<i class="dot {row["lane"]}"></i>')
    return f'<span class="g" aria-hidden="true">{"".join(parts)}</span>'


def item(row, index, rows):
    y, m, d = row["day"].split("-")
    when = f"{int(d)} {MONTHS[int(m) - 1]} {y}"
    e = html.escape
    return (f'<li class="k-{row["kind"]}">{graph(row, index, rows)}'
            f'<span class="ver">{row["version"]}</span>'
            f'<span class="kind">{row["kind"]}</span>'
            f'<span class="what" title="{e(row["text"], quote=True)}"><i class="where">{row["lane"]}</i>{e(row["text"])}</span>'
            f'<time datetime="{row["day"]}">{when}</time>'
            f'<code>{row["hash"]}</code></li>')


def listing(rows, count=None):
    """Newest first. With `count`, only the newest rows, drawn as part of the whole graph."""
    order = list(range(len(rows) - 1, -1, -1))
    if count:
        order = order[:count]
    return '<ol class="graph" reversed>\n' + "\n".join(item(rows[i], i, rows) for i in order) + "\n</ol>"


PAGE = """<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Lean | Changes</title>
<meta name="description" content="Every change to Lean and to this website, as a git graph: {count} changes, the newest from {newest}.">
<link rel="canonical" href="{base}/changes">
<meta name="robots" content="index, follow">
<meta name="theme-color" content="#1d2021">
<meta property="og:type" content="website">
<meta property="og:site_name" content="Lean">
<meta property="og:title" content="Lean | Changes">
<meta property="og:description" content="Every change to Lean and to this website, as a git graph.">
<meta property="og:url" content="{base}/changes">
<meta property="og:image" content="{base}/card.png">
<meta name="twitter:card" content="summary_large_image">
<link rel="apple-touch-icon" href="/apple-touch-icon.png">
<link rel="icon" href="/favicon.ico" sizes="32x32">
<link rel="icon" type="image/png" sizes="96x96" href="/favicon.png">
<link rel="stylesheet" href="/style.css">
<script>
(function () {{
  var t = null;
  try {{ t = localStorage.getItem("lean-theme"); }} catch (e) {{}}
  if (!t) t = matchMedia("(prefers-color-scheme: light)").matches ? "gruvbox-light" : "gruvbox-dark";
  document.documentElement.dataset.theme = t;
}})();
</script>
</head>
<body>
<div class="col">
<header class="top">
  <a class="brand" href="/"><img src="/icon.png" alt="" width="22" height="22">LEAN</a>
  <nav><a href="/">Home</a><a href="/docs/">Docs</a><a href="/changes" aria-current="page">Changes</a><a class="hot" href="/#alpha">Closed alpha / request access</a></nav>
</header>
<main class="doc">
  <h1>Changes</h1>
  <p class="dim">$ git log --graph <span class="legend"><i class="d-app"></i>app <i class="d-site"></i>website</span></p>
{listing}
  <p class="dim note">{count} changes. The version is the one a build of that commit shows in the
  Lean menu. Housekeeping commits are left out, which is why some numbers are missing.</p>
</main>
<footer>
  <span>Built in Austria by one person <a class="quiet-link" href="/imprint" rel="nofollow">Imprint</a></span>
  <span>updated {today}</span>
</footer>
</div>
</body>
</html>
"""


def main():
    rows = commits()
    if not rows:
        sys.exit("changes.py: no commits to show")
    check(rows)
    newest = rows[-1]["day"]
    (PUBLIC / "changes.html").write_text(PAGE.format(
        base=BASE, listing=listing(rows), count=len(rows), newest=newest, today=date.today().isoformat()))
    (PUBLIC / "changes-latest.html").write_text(listing(rows, LATEST) + "\n")
    print(f"changes.py: {len(rows)} changes, newest {rows[-1]['version']} from {newest}")


if __name__ == "__main__":
    main()
