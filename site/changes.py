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
X = {"app": 11, "site": 31, "linux": 51}
WIDTH = 64
# Branches shown as a lane of their own while they are not merged into main.
# Lanes besides app and site, each with the folder that marks its commits (see lane()). A branch
# of the same name that is not merged yet is shown on that lane too.
LANES = {"linux": "linux/"}
MONTHS = "Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec".split()


def parse(subject, first):
    """(type, scope, text) of a commit subject, or None for one that is not listed."""
    m = re.match(r"^(\w+)(?:\(([^)]*)\))?!?:\s*(.+)$", subject)
    kind, scope, text = (m.group(1).lower(), m.group(2) or "", m.group(3)) if m else ("", "", subject)
    if first:
        kind = "init"
    if kind not in SHOWN or "[private]" in subject:
        return None
    return kind, scope, text


def log(*revs):
    """(hash, time, day, subject, files) per commit, oldest first; merge commits are left out."""
    out = subprocess.run(
        ["git", "-C", str(SITE), "log", "--reverse", "--no-merges", "--date=short", "--name-only",
         "--format=%x00%h%x09%ct%x09%ad%x09%s", *revs],
        check=True, capture_output=True, text=True).stdout
    rows = []
    for block in out.split("\0")[1:]:
        head, _, rest = block.partition("\n")
        rows.append((*head.split("\t", 3), [f for f in rest.splitlines() if f]))
    return rows


def lane(scope, subject, files):
    """Which lane a commit belongs on. The scope decides if it names a lane; otherwise the files
    do: only website files -> site; files of a port's folder, with the port named in the subject
    or no macOS files touched -> that port; everything else -> app (the Mac and what is shared)."""
    if scope == "site" or scope in LANES:
        return scope
    if files and all(f.startswith("site/") for f in files):
        return "site"
    mac = any(f.startswith("Sources/Lean/") for f in files)
    for name, folder in LANES.items():
        if any(f.startswith(folder) for f in files) and (not mac or name in subject.lower()):
            return name
    return "app"


def version(short):
    """The version a build of that commit shows: every commit it contains, as in build.sh."""
    count = int(subprocess.run(["git", "-C", str(SITE), "rev-list", "--count", short],
                               check=True, capture_output=True, text=True).stdout)
    return count, "v0.%03d" % (count + OFFSET)


def branch(name):
    """The branch as a ref this clone has: the local one, else the one on the remote, else None."""
    for ref in (name, "origin/" + name):
        if subprocess.run(["git", "-C", str(SITE), "rev-parse", "--verify", "--quiet", ref + "^{commit}"],
                          capture_output=True).returncode == 0:
            return ref
    return None


def commits():
    """Listed commits, oldest first: everything on main, and what a branch named like a lane in
    LANES has on top of main while it is not merged."""
    main = branch("main") or "HEAD"
    found = [(c, "") for c in log(main)]
    for name in LANES:
        ref = branch(name)
        if ref:
            found += [(c, name) for c in log(f"{main}..{ref}")]
    rows = []
    for (short, stamp, day, subject, files), on_branch in found:
        count, ver = version(short)
        p = parse(subject, count == 1)
        if p:
            rows.append({"hash": short, "at": int(stamp), "day": day, "kind": p[0], "text": p[2],
                         "lane": on_branch or lane(p[1], subject, files), "version": ver})
    rows.sort(key=lambda r: r["at"])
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
    top, bottom = index == len(rows) - 1, index == 0
    parts = []

    def line(lane, up, down):
        if up:
            parts.append(f'<i class="ln {lane} u"></i>')
        if down:
            parts.append(f'<i class="ln {lane} d"></i>')

    def side(lane, to_top):
        """A lane that leaves the app lane at its first commit. The site lane then runs to the
        top (it is part of main); a branch ends at its newest commit."""
        where = [i for i, r in enumerate(rows) if r["lane"] == lane]
        if not where or index < where[0] or (not to_top and index > where[-1]):
            return
        last = index == (len(rows) - 1 if to_top else where[-1])
        if index == where[0]:
            parts.append(f'<svg class="br {lane}" viewBox="0 0 {WIDTH} 17" width="{WIDTH}" height="17">'
                         f'<path d="M{X[lane]} 0C{X[lane]} 10 {X["app"]} 7 {X["app"]} 17"/></svg>')
            line(lane, not last, False)
        else:
            line(lane, not last, True)

    # The app lane runs through every row, from the first commit to the newest.
    line("app", not top, not bottom)
    side("site", True)
    for name in LANES:
        side(name, False)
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
  <p class="dim">$ git log --graph <span class="legend"><i class="d-app"></i>app <i class="d-site"></i>website{legend}</span></p>
{listing}
  <p class="dim note">{count} changes. The version is the one a build of that commit shows in the
  Lean menu. Housekeeping commits are left out, which is why some numbers are missing. A branch
  counts its own commits, so a number can appear twice while two lines of work run side by side.</p>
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
        base=BASE, listing=listing(rows), count=len(rows), newest=newest, today=date.today().isoformat(),
        legend="".join(f' <i class="d-{b}"></i>{b.capitalize()}' for b in LANES if any(r["lane"] == b for r in rows))))
    (PUBLIC / "changes-latest.html").write_text(listing(rows, LATEST) + "\n")
    print(f"changes.py: {len(rows)} changes, newest {rows[-1]['version']} from {newest}")


if __name__ == "__main__":
    main()
