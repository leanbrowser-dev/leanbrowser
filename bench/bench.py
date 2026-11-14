#!/usr/bin/env python3
"""Benchmark Lean against Edge, Chrome, Comet and Safari.

Two measurements, each with a fresh throwaway profile per run (Safari: see below):

  startup  time from launching the app until a local test page has fired its load event
  memory   physical footprint of the whole process tree after opening the URLs in urls.txt

Lean is measured twice for memory: "lean" with the default liveTabs (older tabs suspended)
and "lean-all" with every tab kept live, which is the engine-to-engine comparison.

Safari has no throwaway profile and only one instance. It runs with the user's real profile and
extensions, reopens whatever it is set to reopen, and is skipped when it is already running.
Its tabs are brought to the front through AppleScript, which needs the Automation permission.

Comet ignores URLs on the command line on a fresh profile (it shows its onboarding page), so its
tabs are opened through the debugging port; its startup time includes that extra step.

Usage:  python3 bench/bench.py [--browsers lean,edge,chrome,comet,safari] [--runs 5] [--settle 15]
        python3 bench/bench.py --live     memory of the browsers that are running now; opens nothing
        python3 bench/bench.py --quick    Lean's startup time only, 3 runs with a local page
Only the Python standard library is used. Windows open and close on screen while it runs.
"""
import argparse
import ctypes
import json
import os
import shutil
import statistics
import struct
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
APPS = {
    "lean": os.path.join(ROOT, "Lean.app"),
    "edge": "/Applications/Microsoft Edge.app",
    "chrome": "/Applications/Google Chrome.app",
    "comet": "/Applications/Comet.app",
    "safari": "/Applications/Safari.app",
}
# Browsers that show an onboarding page on a fresh profile and ignore URLs on the command line.
# Their tabs are opened through the debugging port instead, so their startup time includes that step.
OPEN_VIA_CDP = {"comet"}
SAFARI_BINARY = "Safari.app/Contents/MacOS/Safari"
MCP_PORT = 8729
CDP_PORT = 9339
MCP_TOKEN = "bench" + "0" * 43
DEFAULT_LIVE_TABS = 8

libc = ctypes.CDLL("/usr/lib/libSystem.B.dylib")
libc.responsibility_get_pid_responsible_for_pid.restype = ctypes.c_int


# ---------- process accounting ----------

def processes():
    """Returns {pid: (ppid, command)} for all processes."""
    out = subprocess.run(["ps", "-axo", "pid=,ppid=,command="], capture_output=True, text=True).stdout
    table = {}
    for line in out.splitlines():
        parts = line.split(None, 2)
        if len(parts) == 3:
            table[int(parts[0])] = (int(parts[1]), parts[2])
    return table


def tree(main):
    """Pids that belong to the app: descendants plus helpers macOS attributes to it (WebKit XPC services)."""
    table = processes()
    found = {main}
    changed = True
    while changed:
        changed = False
        for pid, (ppid, _) in table.items():
            if pid not in found and ppid in found:
                found.add(pid)
                changed = True
    for pid in table:
        if pid not in found and libc.responsibility_get_pid_responsible_for_pid(pid) == main:
            found.add(pid)
    return [p for p in found if p in table]


def footprint(pid):
    """Physical footprint in bytes (the number Activity Monitor shows as Memory), or 0 if unreadable."""
    buf = ctypes.create_string_buffer(1024)
    if libc.proc_pid_rusage(pid, 2, buf) != 0:  # RUSAGE_INFO_V2
        return 0
    return struct.unpack_from("Q", buf, 72)[0]  # ri_phys_footprint


def measure(main):
    pids = tree(main)
    return sum(footprint(p) for p in pids) / (1024 * 1024), len(pids)


def safari_pid():
    for pid, (_, command) in processes().items():
        if command.split(" -")[0].endswith(SAFARI_BINARY):
            return pid
    return None


def safari_script(script, timeout):
    """Runs AppleScript against Safari. Returns False if it fails, e.g. without the Automation permission."""
    try:
        r = subprocess.run(["osascript", "-e", 'tell application "Safari"', "-e", script, "-e", "end tell"],
                           capture_output=True, timeout=timeout)
        return r.returncode == 0
    except subprocess.TimeoutExpired:
        return False


# ---------- local test page ----------

class Hits:
    def __init__(self):
        self.loaded = {}
        self.lock = threading.Lock()


def make_server(hits):
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_GET(self):
            path, _, query = self.path.partition("?")
            if path == "/loaded":
                with hits.lock:
                    hits.loaded.setdefault(query, time.time())
                body = b"ok"
                ctype = "text/plain"
            else:
                body = ("<!doctype html><title>bench</title><h1>bench %s</h1><script>"
                        "addEventListener('load',function(){fetch('/loaded?%s')})</script>" % (query, query)).encode()
                ctype = "text/html"
            self.send_response(200)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)

    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


# ---------- launching ----------

def launch(browser, urls, live_tabs=DEFAULT_LIVE_TABS):
    """Starts a fresh instance through LaunchServices. Returns (main pid, profile dir)."""
    profile = tempfile.mkdtemp(prefix="leanbench-")
    marker = "--user-data-dir=" + profile
    if browser == "safari":
        subprocess.run(["open", "-a", APPS[browser]] + urls, check=True)
        deadline = time.time() + 20
        while time.time() < deadline:
            pid = safari_pid()
            if pid:
                return pid, profile
            time.sleep(0.05)
        raise RuntimeError("could not find the safari process")
    if browser == "lean":
        with open(os.path.join(profile, "config.json"), "w") as f:
            json.dump({"liveTabs": live_tabs, "mcpPort": MCP_PORT, "projects": [], "jiraHost": ""}, f)
        with open(os.path.join(profile, "session.json"), "w") as f:
            json.dump({"tabs": [{"url": u, "title": u} for u in urls], "current": 0}, f)
        with open(os.path.join(profile, "mcp-token"), "w") as f:
            f.write(MCP_TOKEN)
        cmd = ["open", "-n", "-a", APPS[browser], "--env", "LEAN_CONFIG_DIR=" + profile,
               "--env", "LEAN_EPHEMERAL=1", "--args", marker]
    else:
        cmd = ["open", "-n", "-a", APPS[browser], "--args", marker, "--no-first-run",
               "--no-default-browser-check", "--remote-debugging-port=%d" % CDP_PORT] + urls
    subprocess.run(cmd, check=True)
    deadline = time.time() + 20
    while time.time() < deadline:
        for pid, (_, command) in processes().items():
            if marker in command and "--type=" not in command and not command.startswith("open "):
                if browser in OPEN_VIA_CDP:
                    open_via_cdp(urls, deadline)
                return pid, profile
        time.sleep(0.05)
    raise RuntimeError("could not find the %s process" % browser)


def open_via_cdp(urls, deadline):
    while time.time() < deadline:
        try:
            for u in urls:
                req = urllib.request.Request("http://127.0.0.1:%d/json/new?%s" % (CDP_PORT, u), method="PUT")
                urllib.request.urlopen(req, timeout=5).read()
            return
        except OSError:
            time.sleep(0.05)
    raise RuntimeError("debugging port did not open")


def quit_app(main, profile):
    if safari_pid() == main:
        # Otherwise Safari may bring the benchmark tabs back at its next start.
        safari_script("close every window", 10)
    pids = tree(main)
    for sig in (15, 9):
        for pid in pids:
            try:
                os.kill(pid, sig)
            except OSError:
                pass
        time.sleep(1.5)
    shutil.rmtree(profile, ignore_errors=True)


def mcp(name, arguments):
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                       "params": {"name": name, "arguments": arguments}}).encode()
    req = urllib.request.Request("http://127.0.0.1:%d/mcp" % MCP_PORT, data=body, headers={
        "Authorization": "Bearer " + MCP_TOKEN, "Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=10) as resp:
        return json.loads(json.load(resp)["result"]["content"][0]["text"])


def cycle_chromium(dwell):
    """Brings every tab to the front once, like the Lean run does. Returns False if the debug port is closed."""
    try:
        with urllib.request.urlopen("http://127.0.0.1:%d/json/list" % CDP_PORT, timeout=5) as resp:
            pages = [t for t in json.load(resp) if t.get("type") == "page"]
        for page in pages:
            urllib.request.urlopen("http://127.0.0.1:%d/json/activate/%s" % (CDP_PORT, page["id"]), timeout=5).read()
            time.sleep(dwell)
        return len(pages) > 0
    except Exception:
        return False


# ---------- benchmarks ----------

def bench_startup(browser, runs, server, hits):
    times = []
    for i in range(runs):
        run_id = "%s-%d-%d" % (browser, i, int(time.time() * 1000))
        url = "http://127.0.0.1:%d/page?%s" % (server.server_address[1], run_id)
        start = time.time()
        main, profile = launch(browser, [url])
        try:
            while run_id not in hits.loaded and time.time() - start < 30:
                time.sleep(0.005)
            if run_id in hits.loaded:
                times.append((hits.loaded[run_id] - start) * 1000)
        finally:
            quit_app(main, profile)
        print("  %s run %d: %s" % (browser, i + 1, "%.0f ms" % times[-1] if len(times) == i + 1 else "timeout"),
              file=sys.stderr)
    return times


def bench_memory(variant, urls, settle, dwell):
    browser = "lean" if variant.startswith("lean") else variant
    live = len(urls) + 1 if variant == "lean-all" else DEFAULT_LIVE_TABS
    main, profile = launch(browser, urls, live_tabs=live)
    cycled = True
    try:
        if browser == "lean":
            # Lean only loads a tab when it is shown, so visit every tab once.
            time.sleep(2)
            for tab in mcp("list_tabs", {}):
                mcp("select_tab", {"tab_id": tab["id"]})
                time.sleep(dwell)
        elif browser == "safari":
            time.sleep(4)
            cycled = safari_script(
                "repeat with t in tabs of window 1\nset current tab of window 1 to t\ndelay %s\nend repeat" % dwell,
                dwell * len(urls) + 20)
            if not cycled:
                time.sleep(dwell * len(urls))
        else:
            time.sleep(4)
            cycled = cycle_chromium(dwell)
            if not cycled:
                time.sleep(dwell * len(urls))
        time.sleep(settle)
        samples = []
        for _ in range(3):
            samples.append(measure(main))
            time.sleep(2)
        live_count = None
        if browser == "lean":
            live_count = sum(1 for t in mcp("list_tabs", {}) if t["live"])
        mb = statistics.median(s[0] for s in samples)
        procs = int(statistics.median(s[1] for s in samples))
        return {"variant": variant, "tabs": len(urls), "live_tabs": live_count, "memory_mb": round(mb),
                "processes": procs, "tabs_shown": cycled}
    finally:
        quit_app(main, profile)


def bench_live():
    """Memory of the browsers as they run right now. Launches nothing and opens no pages."""
    mains = {}
    for pid, (_, command) in processes().items():
        if "--type=" in command:
            continue
        for name, app in APPS.items():
            if name != "lean" and name not in mains and command.startswith(app + "/Contents/MacOS/"):
                mains[name] = pid
        if "lean" not in mains and command.split(" --")[0].endswith("/Lean.app/Contents/MacOS/Lean"):
            mains["lean"] = pid
    if not mains:
        print("no browser is running", file=sys.stderr)
        return 1
    print("| Browser | Memory | Processes | Tabs |\n|---|---|---|---|")
    for name, pid in sorted(mains.items()):
        mb, count = measure(pid)
        tabs = ""
        if name == "lean":
            # The running Lean's own tab list; the token is read from its file and never printed.
            try:
                token = open(os.path.expanduser("~/.config/lean/mcp-token")).read().strip()
                body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                   "params": {"name": "list_tabs", "arguments": {}}}).encode()
                req = urllib.request.Request("http://127.0.0.1:8719/mcp", data=body, headers={
                    "Authorization": "Bearer " + token, "Content-Type": "application/json"})
                with urllib.request.urlopen(req, timeout=5) as resp:
                    listed = json.loads(json.load(resp)["result"]["content"][0]["text"])
                tabs = "%d, %d live" % (len(listed), sum(1 for t in listed if t["live"]))
            except Exception:
                tabs = "?"
        print("| %s | %d MB | %d | %s |" % (name, mb, count, tabs))
    return 0


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--browsers", default="lean,edge,chrome,comet,safari")
    ap.add_argument("--runs", type=int, default=5, help="startup runs per browser")
    ap.add_argument("--settle", type=float, default=15, help="seconds to wait before measuring memory")
    ap.add_argument("--dwell", type=float, default=2.5, help="seconds per tab while loading")
    ap.add_argument("--urls", default=os.path.join(ROOT, "bench", "urls.txt"))
    ap.add_argument("--skip-startup", action="store_true")
    ap.add_argument("--skip-memory", action="store_true")
    ap.add_argument("--live", action="store_true", help="memory of the running browsers; opens nothing")
    ap.add_argument("--quick", action="store_true", help="Lean startup only, 3 runs, local page")
    args = ap.parse_args()
    if args.live:
        return bench_live()
    if args.quick:
        args.browsers, args.runs, args.skip_memory = "lean", 3, True

    browsers = [b for b in args.browsers.split(",") if b]
    for b in browsers:
        if b not in APPS or not os.path.exists(APPS[b]):
            print("not available: %s" % b, file=sys.stderr)
            return 1
    if "safari" in browsers and safari_pid():
        print("Safari is running; quit it first or leave it out with --browsers", file=sys.stderr)
        return 1
    with open(args.urls) as f:
        urls = [line.strip() for line in f if line.strip() and not line.startswith("#")]

    result = {"date": time.strftime("%Y-%m-%d %H:%M"), "startup_ms": {}, "memory": []}
    if not args.skip_startup:
        hits = Hits()
        server = make_server(hits)
        for b in browsers:
            print("startup: %s" % b, file=sys.stderr)
            result["startup_ms"][b] = [round(t) for t in bench_startup(b, args.runs, server, hits)]
        server.shutdown()
    if not args.skip_memory:
        variants = []
        for b in browsers:
            variants += ["lean", "lean-all"] if b == "lean" else [b]
        for v in variants:
            print("memory: %s (%d tabs)" % (v, len(urls)), file=sys.stderr)
            result["memory"].append(bench_memory(v, urls, args.settle, args.dwell))

    out_dir = os.path.join(ROOT, "bench", "results")
    os.makedirs(out_dir, exist_ok=True)
    out = os.path.join(out_dir, time.strftime("%Y%m%d-%H%M%S") + ".json")
    with open(out, "w") as f:
        json.dump(result, f, indent=2)

    if result["startup_ms"]:
        print("\n| Browser | Startup median | min | max | runs |\n|---|---|---|---|---|")
        for b, ts in result["startup_ms"].items():
            if ts:
                print("| %s | %d ms | %d ms | %d ms | %d |" % (b, statistics.median(ts), min(ts), max(ts), len(ts)))
            else:
                print("| %s | timeout | | | 0 |" % b)
    if result["memory"]:
        print("\n| Variant | Tabs | Live tabs | Memory | Processes | Every tab shown once |\n|---|---|---|---|---|---|")
        for m in result["memory"]:
            live = m["live_tabs"] if m["live_tabs"] is not None else m["tabs"]
            print("| %s | %d | %s | %d MB | %d | %s |" % (m["variant"], m["tabs"], live, m["memory_mb"],
                                                      m["processes"], "yes" if m["tabs_shown"] else "no"))
    print("\nsaved " + out, file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
