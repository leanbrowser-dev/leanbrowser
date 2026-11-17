#!/usr/bin/env python3
"""Retakes the screenshots in site/public/shots.

Starts a throwaway Lean (its own config folder and web data) on invented pages served from this
script, puts it into each state with key presses, and photographs its window. Your own Lean and
its tabs are not touched; the test window is on screen for about a minute.

Needs two macOS permissions for the terminal this runs in (System Settings, Privacy & Security):
Accessibility, to type into the window, and Screen Recording, to photograph it.

    ./build.sh && python3 site/shots/retake.py            # all pictures
    python3 site/shots/retake.py --keep                   # leave the test Lean open afterwards

Only the Python standard library and the Swift compiler of the Command Line Tools are used.
"""
import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
BINARY = os.path.join(ROOT, "Lean.app", "Contents", "MacOS", "Lean")
OUT = os.path.join(ROOT, "site", "public", "shots")
PORT = 8790
SIZE = (1000, 625)          # points; the pictures are twice that in pixels
DOMAIN = "local.lean.browser"
FRAME_KEY = "NSWindow Frame LeanMain"

STYLE = """<style>
body{margin:0;font:15px/1.6 -apple-system,Helvetica,sans-serif;color:#1f2328;background:#fff}
header{display:flex;gap:26px;align-items:baseline;padding:14px 20px;border-bottom:1px solid #d8dee4}
header b{font-size:17px} header span{margin-left:auto;color:#57606a}
main{padding:22px 20px;max-width:560px} h1{font-size:26px;margin:4px 0 14px} h2{font-size:17px;margin:24px 0 8px}
a{color:#0b57d0} .crumb{color:#57606a} .pill{background:#2f6fed;color:#fff;font-weight:600;padding:3px 9px;border-radius:4px;font-size:13px}
dl{display:grid;grid-template-columns:93px 1fr;gap:6px 0;margin:16px 0} dt{color:#57606a} dd{margin:0;font-weight:600}
.box{border:1px solid #d8dee4;border-radius:8px;padding:10px 14px;margin:8px 0} .box b{display:block}
table{border-collapse:collapse;width:100%} td,th{text-align:left;padding:9px 8px;border-bottom:1px solid #d8dee4}
.btn{display:inline-block;padding:8px 13px;border-radius:6px;border:1px solid #d0d7de;background:#f6f8fa;font-size:15px}
.btn.go{background:#2c8a3f;color:#fff;border-color:#2c8a3f} code{font:13px Menlo,monospace}
.bars{display:flex;align-items:flex-end;gap:3px;height:90px;margin:18px 0 10px} .bars i{flex:1;background:#5aa2f0} .bars i.hot{background:#e5484d}
</style>"""

ISSUES = {
    "WEB-214": ("Checkout rounds VAT twice", "In Progress", "indeterminate"),
    "WEB-198": ("Cart badge off by one", "Done", "done"),
    "WEB-231": ("Search ignores umlauts", "In Review", "indeterminate"),
    "OPS-77": ("Rotate the registry token", "To Do", "new"),
}


def tracker(key):
    title, status, _ = ISSUES.get(key, ("Issue", "To Do", "new"))
    return """<!doctype html><title>%s %s</title>%s
<header><b>Tracker</b><a href="/board">Board</a><a href="/backlog">Backlog</a><a href="/releases">Releases</a><span>Ada L.</span></header>
<main><div class="crumb">Shop / %s</div><h1>%s</h1><span class="pill">%s</span> &nbsp;Bug, priority high
<dl><dt>Assignee</dt><dd>Ada L.</dd><dt>Reporter</dt><dd>Grace H.</dd><dt>Sprint</dt><dd>Sprint 42</dd><dt>Fix version</dt><dd>4.13</dd></dl>
<h2>Description</h2><p>The order total is rounded per line and again on the sum, so some carts are one cent off. Seen with three items at 19.99 and 7 %% VAT.</p>
<h2>Links</h2><ul><li><a href="http://git.localhost:%d/shop/merge_requests/412">Merge request !412: Round once, at the end</a></li>
<li><a href="/browse/WEB-198">WEB-198 Cart badge off by one</a></li><li><a href="http://test.shop.localhost:%d/checkout">Test shop: checkout</a></li></ul>
<h2>Activity</h2><div class="box"><b>Grace H.</b>Reproduced on test with the cart from the report. Total shows 64.16, invoice says 64.17.</div>
<div class="box"><b>Ada L.</b>The rounding happens in <code>LineItem.total()</code> and again in <code>Order.total()</code>. Moving it to the order. <a href="#c">Add a comment</a></div></main>""" % (
        key, title, STYLE, key, title, status, PORT, PORT)


CHECKOUT = """<!doctype html><title>Checkout</title>%s
<header><b>Kitchen &amp; Co.</b><a href="/products">Products</a><a href="/search">Search</a><span><a href="/cart">Cart (3)</a></span></header>
<main><h1>Checkout</h1><table><tr><th>Item</th><th>Qty</th><th>Price</th></tr>
<tr><td>Cast iron pan 28 cm</td><td>1</td><td>19.99</td></tr><tr><td>Wooden spoon, set of 3</td><td>1</td><td>19.99</td></tr>
<tr><td>Linen tea towel</td><td>1</td><td>19.99</td></tr><tr><th>Total incl. 7 %% VAT</th><th></th><th>64.17</th></tr></table>
<p><a href="/cart">Change the cart</a> or <a href="/voucher">add a voucher</a>.</p>
<a class="btn go" href="/pay">Pay with test card</a> <a class="btn" href="/orders">Order history</a></main>""" % STYLE

BARS = "".join('<i%s style="height:%d%%"></i>' % (' class="hot"' if i == 31 else "", 100 if i == 31 else 24 + (i * 37) % 31)
               for i in range(48))
DASHBOARD = """<!doctype html><title>API latency</title>%s
<header><b>Dashboards</b><a href="/d/api-latency">API latency</a><a href="/d/errors">Errors by route</a><a href="/alerts">Alert rules</a><span>Last 1 hour</span></header>
<main><h1>API latency</h1><p>p95 is <b>182 ms</b> over the last hour. One spike at 14:02 during the deploy.</p>
<div class="bars">%s</div><p><a href="/d/api-latency?h=24">Last 24 hours</a>, <a href="/d/errors">Errors by route</a>, <a href="/alerts">Alert rules</a></p></main>""" % (STYLE, BARS)

MERGE = """<!doctype html><title>!412 Round once, at the end</title>%s
<header><b>Git</b><a href="/shop">shop</a><a href="/shop/merge_requests">Merge requests</a><span>Ada L.</span></header>
<main><div class="crumb">shop / merge requests / !412</div><h1>Round once, at the end</h1><span class="pill">Open</span> &nbsp;2 files changed
<p>Rounds the order total once instead of per line. Fixes WEB-214.</p></main>""" % STYLE

seen = set()


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        host = self.headers.get("Host", "").split(":")[0]
        path = self.path.split("?")[0]
        kind = "text/html; charset=utf-8"
        if path.startswith("/rest/api/3/issue/"):
            key = path.rsplit("/", 1)[1]
            _, status, category = ISSUES.get(key, ("", "To Do", "new"))
            body = json.dumps({"fields": {"status": {"name": status, "statusCategory": {"key": category}}}})
            kind = "application/json"
        elif host.startswith("tracker."):
            body = tracker(path.rsplit("/", 1)[1] if path.startswith("/browse/") else "WEB-214")
        elif host.startswith("test.shop."):
            body = CHECKOUT
        elif host.startswith("dash."):
            body = DASHBOARD
        else:
            body = MERGE
        seen.add(host + path)
        data = body.encode()
        self.send_response(200)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


def config(theme):
    return {
        "theme": theme, "adblock": False, "mcpPort": 0, "homepage": "about:blank", "sidebarWidth": 236,
        "jiraHost": "tracker.localhost", "extensions": [],
        "projects": [
            {"name": "SHOP", "color": "#e78a4e", "rules": [{"pattern": "shop.localhost"}, {"pattern": "git.localhost"},
                                                          {"pattern": "localhost:5173", "label": "vite"}]},
            {"name": "INFRA", "color": "#89b482", "rules": [{"pattern": "dash.localhost"}, {"pattern": "ci.localhost"}]},
            {"name": "READING", "color": "#d8a657", "rules": [{"pattern": "ghostty.org"}, {"pattern": "webkit.org"}]},
        ],
        "environments": [
            {"name": "TEST", "color": "#e78a4e", "patterns": ["test."]},
            {"name": "PROD", "color": "#ea6962", "patterns": ["dash.localhost"]},
            {"name": "LOCAL", "color": "#7daea3", "patterns": ["localhost:5173"], "symbol": "⌂"},
        ],
    }


def session():
    t = "http://tracker.localhost:%d/browse/" % PORT

    def issue(key, color):
        return {"url": t + key, "title": "%s %s" % (key, ISSUES[key][0]), "jiraStatus": ISSUES[key][1], "jiraColor": color}

    tabs = [
        {"url": "http://git.localhost:%d/shop/merge_requests/412" % PORT, "title": "!412 Round once, at the end"},
        {"url": "http://test.shop.localhost:%d/checkout" % PORT, "title": "Checkout"},
        {"url": "http://localhost:5173/", "title": "Kitchen & Co. (dev)"},
        {"url": "http://dash.localhost:%d/d/api-latency" % PORT, "title": "API latency"},
        {"url": "http://ci.localhost:%d/pipelines" % PORT, "title": "Pipelines"},
        {"url": "https://ghostty.org/docs/config/reference#theme", "title": "Theme - Ghostty"},
        {"url": "https://webkit.org/blog/", "title": "Blog | WebKit"},
        issue("OPS-77", "#8590A2"), issue("WEB-214", "#1D7AFC"), issue("WEB-198", "#22A06B"), issue("WEB-231", "#E2B203"),
    ]
    layout = {"sideBySide": True, "sizes": [0.55, 0.45], "parts": [
        {"tab": 8, "focused": True},
        {"sideBySide": False, "sizes": [0.5, 0.5], "parts": [{"tab": 1}, {"tab": 3}]}]}
    other = [
        {"name": "Billing", "current": 0, "tabs": [{"url": "http://git.localhost:%d/billing" % PORT, "title": "billing"}]},
        {"name": "Reading", "current": 0, "tabs": [{"url": "https://webkit.org/blog/", "title": "Blog | WebKit"}]},
    ]
    return {"tabs": tabs, "current": 8, "layout": layout, "workspace": "Shop", "workspaceIndex": 0, "workspaces": other}


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--keep", action="store_true", help="leave the test Lean running at the end")
    args = ap.parse_args()
    if not os.path.exists(BINARY):
        sys.exit("Lean.app is missing; run ./build.sh first")

    work = tempfile.mkdtemp(prefix="lean-shots-")
    tool = os.path.join(work, "window")
    subprocess.run(["swiftc", "-O", "-o", tool, os.path.join(HERE, "window.swift")], check=True, stderr=subprocess.DEVNULL)

    def helper(*a):
        return subprocess.run([tool] + [str(x) for x in a], capture_output=True, text=True).stdout.strip()

    perm = helper("perm")
    if "accessibility=true" not in perm:
        sys.exit("The terminal needs the Accessibility permission (System Settings, Privacy & Security).")
    if "screen=true" not in perm:
        helper("request")
        sys.exit("The terminal needs the Screen Recording permission (System Settings, Privacy & Security).\n"
                 "macOS has just been asked for it; allow it, restart the terminal and run this again.")

    server = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    profile = os.path.join(work, "profile")
    os.mkdir(profile, 0o700)

    def write_config(theme):
        with open(os.path.join(profile, "config.json"), "w") as f:
            json.dump(config(theme), f)

    write_config("Gruvbox Dark")
    with open(os.path.join(profile, "session.json"), "w") as f:
        json.dump(session(), f)

    # The test window's size would be remembered for your own Lean; it is put back at the end.
    frame = subprocess.run(["defaults", "read", DOMAIN, FRAME_KEY], capture_output=True, text=True)
    env = dict(os.environ, LEAN_CONFIG_DIR=profile, LEAN_EPHEMERAL="1")
    app = subprocess.Popen([BINARY], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    pid = app.pid

    def keys(*names):
        helper("keys", pid, *names)
        time.sleep(0.5)

    def shoot(name, settings=False):
        time.sleep(0.6)
        rows = [r.split() for r in helper("ids", pid).splitlines()]
        rows = [r for r in rows if (int(r[1]) == SIZE[0]) != settings]
        if not rows:
            print("FAIL  %s: window not found" % name)
            return
        path = os.path.join(OUT, name + ".png")
        subprocess.run(["screencapture", "-x", "-o", "-l", rows[0][0], path], check=True)
        print("ok    %s" % name)

    try:
        deadline = time.time() + 20
        while time.time() < deadline and not {"tracker.localhost/browse/WEB-214", "dash.localhost/d/api-latency"} <= seen:
            time.sleep(0.2)
        time.sleep(1.5)
        helper("size", pid, *SIZE)
        time.sleep(1.5)

        shoot("panes")
        keys("ctrl+w", "o")
        time.sleep(0.8)
        shoot("main")
        keys("T")
        shoot("search")
        keys("esc")
        keys("f")
        shoot("hints")
        keys("esc")
        keys(":", "w", "s")
        shoot("command")
        keys("esc")
        for theme, name in (("Catppuccin Mocha", "mocha"), ("TokyoNight", "tokyo"), ("Gruvbox Light", "light")):
            write_config(theme)
            keys("g", "r")
            time.sleep(1.0)
            shoot(name)
        write_config("Gruvbox Dark")
        keys("g", "r")
        time.sleep(0.8)
        keys("g", ",")
        time.sleep(1.0)
        helper("press", pid, "Style")
        helper("size", pid, 640, 745, "Lean Settings")
        shoot("settings", settings=True)
    finally:
        if args.keep:
            print("The test Lean stays open (pid %d); its files are in %s" % (pid, work))
        else:
            app.terminate()
            time.sleep(0.8)
            shutil.rmtree(work, ignore_errors=True)
        if frame.returncode == 0:
            subprocess.run(["defaults", "write", DOMAIN, FRAME_KEY, frame.stdout.strip()])
        else:
            subprocess.run(["defaults", "delete", DOMAIN, FRAME_KEY], stderr=subprocess.DEVNULL)


if __name__ == "__main__":
    main()
