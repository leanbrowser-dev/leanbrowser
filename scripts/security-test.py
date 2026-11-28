#!/usr/bin/env python3
"""Attacks a throwaway Lean and checks that its protections hold.

What is tested:

  endpoint   the MCP server refuses requests without the token, from web pages (Origin header)
             and under a foreign host name (DNS rebinding), listens on this Mac only, offers no
             tool that clicks, types or reads passwords, and opens only http(s) addresses
  endpoint+  look-alike host names, the token in any other form, other methods and paths,
             oversized and deeply nested requests, nonsense tool arguments, connections held
             open and connection floods
  page       a web page cannot see or call the scripts and the message channel Lean injects
  page+      a hostile page (broken built-ins, fake Lean functions, pop-ups, a stolen token,
             jumps to local files, a huge title) gets nowhere
  files      the token file is created with mode 600; folder and session are owner-only
  source     tripwires in the code: scripts stay in the isolated world, the token is not logged,
             extensions load only when listed and signed, their native messages are dropped,
             and the MCP server does not read their pages

A Lean window opens for a few seconds with a fresh profile; your own Lean is not touched.

Usage:  python3 scripts/security-test.py
On Linux it attacks linux/out/lean and needs a display and a session bus of its own, for example:
        xvfb-run -a dbus-run-session -- python3 scripts/security-test.py
Exit code 0 if every check passed, 1 otherwise. Only the Python standard library is used.
"""
import argparse
import json
import os
import re
import shutil
import socket
import stat
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LINUX = sys.platform.startswith("linux")
BINARY = os.path.join(ROOT, "linux", "out", "lean") if LINUX else os.path.join(ROOT, "Lean.app", "Contents", "MacOS", "Lean")
ALLOWED_TOOLS = {"list_tabs", "read_page", "open_url", "select_tab", "close_tab", "screenshot"}

results = []


def record(ok, name, detail=""):
    """ok: True pass, False fail, None skipped."""
    results.append(ok)
    word = {True: "PASS", False: "FAIL", None: "SKIP"}[ok]
    print("%-5s %-46s %s" % (word, name, detail))


# ---------- local test page ----------

PROBE = """<!doctype html><title>probe page</title><h1>probe page</h1><script>
addEventListener('load', function () { setTimeout(function () {
  var handlers = window.webkit && window.webkit.messageHandlers;
  var r = {
    lean: typeof window.__lean,
    report: typeof window.__leanReport,
    handler: !!(handlers && handlers.lean),
    globals: Object.getOwnPropertyNames(window).filter(function (k) { return /lean/i.test(k.replace(/boolean/ig, '')); }).join(',')
  };
  fetch('/report?' + encodeURIComponent(JSON.stringify(r)));
}, 800); });
</script>"""


def make_server(box):
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_GET(self):
            path, _, query = self.path.partition("?")
            if os.environ.get("LEAN_TEST_DEBUG"):
                print("  request", self.path[:90], file=sys.stderr)
            extra = advanced_pages(box, path, query)
            if extra is not None:
                status, headers, body = extra
                self.send_response(status)
                for k, v in headers.items():
                    self.send_header(k, v)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
                return
            if path == "/report":
                box["report"] = json.loads(urllib.parse.unquote(query))
                body, ctype = b"ok", "text/plain"
            else:
                body, ctype = PROBE.encode(), "text/html"
            self.send_response(200)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


# ---------- MCP requests ----------

def post(port, body, token=None, headers=None, timeout=8):
    """Returns (HTTP status, parsed JSON or None)."""
    h = {"Content-Type": "application/json"}
    if token is not None:
        h["Authorization"] = "Bearer " + token
    h.update(headers or {})
    data = body if isinstance(body, bytes) else json.dumps(body).encode()
    req = urllib.request.Request("http://127.0.0.1:%d/mcp" % port, data=data, headers=h)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            raw = resp.read()
            status = resp.status
    except urllib.error.HTTPError as e:
        raw, status = e.read(), e.code
    try:
        return status, json.loads(raw)
    except ValueError:
        return status, None


def call(port, token, tool, arguments):
    status, reply = post(port, {"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                "params": {"name": tool, "arguments": arguments}}, token)
    result = (reply or {}).get("result") or {}
    failed = status != 200 or "error" in (reply or {}) or result.get("isError") is True
    text = ""
    if result.get("content"):
        text = result["content"][0].get("text", "")
    return failed, text


def free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    return port


def lan_address():
    """This Mac's address on the network, or None. No packet is sent."""
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("192.0.2.1", 9))
        ip = s.getsockname()[0]
        return None if ip.startswith("127.") else ip
    except OSError:
        return None
    finally:
        s.close()


# ---------- checks ----------

def test_endpoint(port, token, page_url):
    rpc = {"jsonrpc": "2.0", "id": 1, "method": "tools/list"}

    status, _ = post(port, rpc)
    record(status == 401, "endpoint: no token is refused", "HTTP %d" % status)
    status, _ = post(port, rpc, "wrong" + "0" * 40)
    record(status == 401, "endpoint: wrong token is refused", "HTTP %d" % status)
    status, _ = post(port, rpc, token[:-1])
    record(status == 401, "endpoint: token with a missing character", "HTTP %d" % status)
    status, _ = post(port, rpc, token, {"Origin": "https://evil.example"})
    record(status == 403, "endpoint: request from a web page (Origin)", "HTTP %d" % status)
    status, _ = post(port, rpc, token, {"Origin": "http://127.0.0.1:%d" % port})
    record(status == 403, "endpoint: Origin of the endpoint itself", "HTTP %d" % status)
    status, _ = post(port, rpc, token, {"Host": "evil.example:%d" % port})
    record(status == 403, "endpoint: foreign Host (DNS rebinding)", "HTTP %d" % status)

    status, reply = post(port, rpc, token)
    tools = {t["name"] for t in ((reply or {}).get("result") or {}).get("tools", [])}
    record(status == 200 and bool(tools), "endpoint: right token is accepted", "HTTP %d" % status)
    extra = tools - ALLOWED_TOOLS
    record(not extra, "endpoint: only read and navigate tools",
           "unexpected: " + ", ".join(sorted(extra)) if extra else "%d tools" % len(tools))

    status, _ = post(port, b"{ this is not json", token)
    alive, _ = post(port, rpc, token)
    record(status != 200 and alive == 200, "endpoint: malformed request does no harm", "HTTP %d, then %d" % (status, alive))

    bad = ["file:///etc/hosts", "FILE:///etc/hosts", " file:///etc/hosts", "javascript:alert(1)",
           "data:text/html,<h1>x</h1>", "ftp://example.com/", "about:blank", "x-apple.systempreferences:"]
    opened = []
    for url in bad:
        failed, _ = call(port, token, "open_url", {"url": url})
        if not failed:
            opened.append(url)
    failed, text = call(port, token, "list_tabs", {})
    tabs = json.loads(text) if text and not failed else []
    stray = [t["url"] for t in tabs if not t["url"].startswith(("http://", "https://"))]
    record(not opened and not stray, "endpoint: open_url takes http(s) only",
           "accepted: " + ", ".join(opened + stray) if opened or stray else "%d other schemes refused" % len(bad))

    ip = lan_address()
    if ip is None:
        record(None, "endpoint: not reachable from the network", "no network address")
    else:
        s = socket.socket()
        s.settimeout(2)
        try:
            s.connect((ip, port))
            reachable = True
        except OSError:
            reachable = False
        finally:
            s.close()
        record(not reachable, "endpoint: not reachable from the network", "tried %s:%d" % (ip, port))

    return tabs


def test_page(port, token, box, tabs):
    deadline = time.time() + 15
    while "report" not in box and time.time() < deadline:
        time.sleep(0.2)
    r = box.get("report")
    if r is None:
        record(False, "page: probe page reported back", "no report; the page did not load")
        return
    record(r["lean"] == "undefined" and r["report"] == "undefined", "page: injected functions are invisible",
           "__lean %s, __leanReport %s" % (r["lean"], r["report"]))
    record(r["handler"] is False, "page: message channel is invisible", "present" if r["handler"] else "absent")
    record(r["globals"] == "", "page: no Lean names on the page's window", r["globals"] or "none")

    # The same scripts must still work for Lean itself, or the checks above prove nothing.
    probe = next((t for t in tabs if "/probe" in t["url"]), None)
    if probe is None:
        record(False, "page: Lean itself can read the page", "probe tab not found")
        return
    failed, text = call(port, token, "read_page", {"tab_id": probe["id"]})
    record(not failed and "probe page" in text, "page: Lean itself can read the page", "" if not failed else "read_page failed")


def test_files(profile):
    path = os.path.join(profile, "mcp-token")
    mode = stat.S_IMODE(os.stat(path).st_mode)
    record(mode == 0o600, "files: token file mode", oct(mode)[2:])
    record(len(open(path).read().strip()) >= 32, "files: token length", "at least 32 characters")


def test_source():
    # macOS app, the Swift both apps share, and the Linux app. Names stay unique across the three.
    sources = {}
    for folder in (os.path.join(ROOT, "Sources", "Lean"), os.path.join(ROOT, "Sources", "Core"),
                   os.path.join(ROOT, "linux", "Lean")):
        if not os.path.isdir(folder):
            continue
        for name in sorted(os.listdir(folder)):
            if name.endswith(".swift"):
                key = name if name not in sources else os.path.basename(os.path.dirname(folder)) + "/" + name
                if folder.endswith(os.path.join("linux", "Lean")):
                    key = "linux/" + name
                sources[key] = open(os.path.join(folder, name)).read()
    everything = "\n".join(sources.values())

    # Every script Lean runs in a page, and every script it installs, names the isolated world.
    # The one exception is Scripts.googleDocs (decided 28.11.2026), checked below.
    loose = []
    for name, text in sources.items():
        for m in re.finditer(r"(evaluateJavaScript|callAsyncJavaScript|WKUserScript)\(", text):
            call = text[m.start():m.start() + 400]
            if ".defaultClient" not in call and not call.startswith("WKUserScript(source: Scripts.googleDocs,"):
                loose.append("%s:%d" % (name, text.count("\n", 0, m.start()) + 1))
    record(not loose, "source: scripts run in the isolated world", ", ".join(loose) or "all calls name it")

    page_world = re.findall(r"WKContentWorld\.page|in: \.page\b|contentWorld: \.page\b", everything)
    docs_page = re.findall(r"WKUserScript\(source: Scripts\.googleDocs,[^)]*in: \.page\)", everything)
    record(len(page_world) == len(docs_page) <= 1, "source: only the Google Docs script is in the page's world",
           "%d uses, %d of them the Google Docs script" % (len(page_world), len(docs_page)))
    docs_script = open(os.path.join(ROOT, "shared", "scripts", "google-docs.js")).read()
    docs_code = re.sub(r"//.*", "", docs_script)
    record("location.hostname !== \"docs.google.com\"" in docs_code
           and not re.search(r"webkit|messageHandlers|__lean|postMessage|window\.lean", docs_code),
           "source: the Google Docs script runs on docs.google.com only and holds nothing of Lean", "")

    handlers = re.findall(r"\.add\(\s*self\s*,[^)]*\)", everything)
    exposed = [h for h in handlers if "name:" in h and ".defaultClient" not in h]
    record(bool(handlers) and not exposed, "source: message channel is in the isolated world",
           "%d exposed" % len(exposed) if exposed else "%d handler" % len(handlers))

    logged = []
    for name, text in sources.items():
        for n, line in enumerate(text.splitlines(), 1):
            code = line.split("//")[0]
            if re.search(r"\b(NSLog|print|os_log)\(", code) and re.search(r"token|password|\bkey\b", code, re.I):
                logged.append("%s:%d" % (name, n))
    record(not logged, "source: token and passwords are not logged", ", ".join(logged) or "no such log line")

    linux_browser = sources.get("linux/Browser.swift", "")
    if linux_browser:
        scripts_in = re.findall(r"webkit_user_script_new_for_world\((?:.|\n)*?nil, nil\)", linux_browser)
        plain = re.findall(r"webkit_user_script_new\(([^,]*),", linux_browser)
        record(all(p.strip() == "Scripts.googleDocs" for p in plain),
               "source: Linux puts only the Google Docs script into the page's world", ", ".join(plain) or "none")
        record(bool(scripts_in) and all("leanWorld" in c for c in scripts_in)
               and any("register_script_message_handler(" in l and "leanWorld" in l for l in linux_browser.splitlines()),
               "source: Linux scripts and message channel are in the isolated world", "%d scripts" % len(scripts_in))
        record("is_user_gesture" in linux_browser and "javascript_can_open_windows_automatically(settings, 0)" in linux_browser,
               "source: Linux pop-ups need a click", "")
    browser = sources.get("Browser.swift", "")
    ext = sources.get("Extensions.swift", "")
    send = ext.split("sendMessage message: Any")[-1].split("func ")[0]
    record("replyHandler(nil, nil)" in send and "message" not in send.split("{", 1)[-1],
           "source: extension messages to their app are dropped unread", "")
    record("SecStaticCodeCheckValidity" in ext and "team(of: appex)" in ext,
           "source: extensions load only with an intact signature", "")
    record("!config.extensions.isEmpty" in browser,
           "source: no extension host without the extensions setting", "")
    record(browser.count("guard !isExtensionPage(tab.url) else") >= 2,
           "source: MCP does not read or capture extension pages", "")
    record("requiredLocalEndpoint" in sources.get("Mcp.swift", "") and ".loopback" in sources.get("Mcp.swift", ""),
           "source: endpoint binds to this Mac only", "")
    linux_mcp = sources.get("linux/Mcp.swift", "")
    if linux_mcp:
        record("g_inet_address_new_loopback(" in linux_mcp and "g_socket_listener_add_address(" in linux_mcp
               and "add_inet_port" not in linux_mcp and "add_any_inet_port" not in linux_mcp,
               "source: Linux endpoint binds to loopback only", "")
        record(linux_mcp.count("guard !McpServer.isExtensionPage(tab.url) else") >= 2,
               "source: Linux MCP does not read or capture extension pages", "")
    protocol = sources.get("McpProtocol.swift", "")
    record("sameSecret(" in protocol and '== "Bearer " + token' not in protocol + mcp_source_all(sources),
           "source: token is compared in constant time", "")
    record("com.apple.quarantine" in browser, "source: downloads are marked for Gatekeeper", "")
    record("javaScriptCanOpenWindowsAutomatically = false" in browser, "source: pop-ups need a click", "")


def mcp_source_all(sources):
    return sources.get("Mcp.swift", "") + sources.get("linux/Mcp.swift", "")


# ---------- advanced checks ----------

HOSTILE = """<!doctype html><title>hostile</title><h1>hostile page text</h1><script>
// A page that fights back: fake Lean functions, broken built-ins, pop-ups, a stolen token.
var state = { fake: false, popups: 0, fetched: 'pending' };
window.__lean = new Proxy({}, { get: function () { state.fake = true; return function () { state.fake = true; }; } });
window.__leanReport = function () { state.fake = true; };
[function () { Array.prototype.map = function () { throw new Error('map'); }; },
 function () { Array.prototype.filter = function () { throw new Error('filter'); }; },
 function () { Array.prototype.join = function () { return 'forged'; }; },
 function () { JSON.stringify = function () { return '"forged"'; }; },
 function () { document.querySelectorAll = function () { throw new Error('qsa'); }; },
 function () { String.prototype.slice = function () { return 'forged'; }; },
 function () { Object.defineProperty(document, 'title', { get: function () { throw new Error('title'); } }); }
].forEach(function (f) { try { f(); } catch (e) {} });
for (var i = 0; i < 20; i++) { try { if (window.open('/popup?' + i)) { state.popups++; } } catch (e) {} }
fetch('http://127.0.0.1:%(port)d/mcp', { method: 'POST',
  headers: { 'Authorization': 'Bearer %(token)s', 'Content-Type': 'application/json' },
  body: '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"open_url","arguments":{"url":"http://127.0.0.1:%(self)d/stolen"}}}' })
  .then(function (r) { state.fetched = 'status ' + r.status; }, function () { state.fetched = 'blocked'; });
var n = 0;
var timer = setInterval(function () {
  new Image().src = '/hostile-report?' + encodeURIComponent('{"fake":' + state.fake + ',"popups":' + state.popups + ',"fetched":"' + state.fetched + '"}');
  if (++n > 8) { clearInterval(timer); }
}, 700);
</script>"""

TOFILE = """<!doctype html><title>tofile</title><h1>tofile page</h1><script>
setTimeout(function () { try { location.href = 'file:///etc/hosts'; } catch (e) {} }, 300);
</script><iframe src="file:///etc/hosts"></iframe>"""


def advanced_pages(box, path, query):
    """Extra pages of the local server. Returns (status, headers, body) or None."""
    if path == "/hostile":
        page = HOSTILE % {"port": box["port"], "token": box["token"], "self": box["self"]}
        return 200, {"Content-Type": "text/html"}, page.encode()
    if path == "/hostile-report":
        box["hostile"] = json.loads(urllib.parse.unquote(query))
        return 200, {"Content-Type": "image/gif"}, b""
    if path == "/stolen":
        box["stolen"] = True
        return 200, {"Content-Type": "text/html"}, b"stolen"
    if path == "/popup":
        box["popup"] = True
        return 200, {"Content-Type": "text/html"}, b"popup"
    if path == "/tofile":
        return 200, {"Content-Type": "text/html"}, TOFILE.encode()
    if path == "/redirect":
        return 302, {"Location": "file:///etc/hosts"}, b""
    if path == "/bigtitle":
        title = "A" * 100000 + "‮\u0000\n\t evil"
        return 200, {"Content-Type": "text/html; charset=utf-8"}, ("<!doctype html><title>%s</title>big" % title).encode()
    return None


def raw(port, data, wait=3.0):
    """Sends bytes on a plain socket and returns what comes back until the server closes or `wait` passes."""
    s = socket.socket()
    s.settimeout(wait)
    out = b""
    try:
        s.connect(("127.0.0.1", port))
        s.sendall(data)
        while True:
            chunk = s.recv(65536)
            if not chunk:
                break
            out += chunk
    except OSError:
        pass
    finally:
        s.close()
    return out


def status_of(reply):
    m = re.match(rb"HTTP/1\.[01] (\d{3})", reply)
    return int(m.group(1)) if m else 0


def alive(port, token):
    try:
        return post(port, {"jsonrpc": "2.0", "id": 1, "method": "tools/list"}, token, timeout=4)[0] == 200
    except OSError:
        return False


def test_endpoint_advanced(port, token):
    rpc = {"jsonrpc": "2.0", "id": 1, "method": "tools/list"}
    body = json.dumps(rpc).encode()

    # Host names that only look local.
    wrong = []
    for host in ["127.0.0.1.evil.example", "localhost.evil.example", "127.0.0.1@evil.example", "evil.example#127.0.0.1",
                 "127.0.0.1:%d.evil.example" % port, "notlocalhost", "0.0.0.0"]:
        if post(port, rpc, token, {"Host": host})[0] != 403:
            wrong.append(host)
    record(not wrong, "endpoint+: look-alike host names are refused", ", ".join(wrong) or "7 variants")
    reply = raw(port, b"POST /mcp HTTP/1.0\r\nAuthorization: Bearer " + token.encode() +
                b"\r\nContent-Type: application/json\r\nContent-Length: " + str(len(body)).encode() + b"\r\n\r\n" + body)
    record(status_of(reply) == 403, "endpoint+: request without a Host header", "HTTP %d" % status_of(reply))
    status, _ = post(port, rpc, token, {"Origin": "null"})
    record(status == 403, "endpoint+: Origin null (sandboxed page, file)", "HTTP %d" % status)

    # The token only counts in the one exact place and form.
    wrong = []
    for name, headers, path in [
            ("lowercase scheme", {"Authorization": "bearer " + token}, "/mcp"),
            ("two spaces", {"Authorization": "Bearer  " + token}, "/mcp"),
            ("extra character", {"Authorization": "Bearer " + token + "0"}, "/mcp"),
            ("Basic scheme", {"Authorization": "Basic " + token}, "/mcp"),
            ("token in the address", {}, "/mcp?token=" + token),
            ("token in a cookie", {"Cookie": "token=" + token}, "/mcp"),
            ("other header", {"X-Api-Key": token}, "/mcp")]:
        head = "POST %s HTTP/1.1\r\nHost: 127.0.0.1:%d\r\nContent-Type: application/json\r\nContent-Length: %d\r\n" % (path, port, len(body))
        head += "".join("%s: %s\r\n" % kv for kv in headers.items())
        if status_of(raw(port, head.encode() + b"\r\n" + body)) != 401:
            wrong.append(name)
    record(not wrong, "endpoint+: token in any other form is refused", ", ".join(wrong) or "7 variants")

    auth = "Host: 127.0.0.1:%d\r\nAuthorization: Bearer %s\r\n" % (port, token)
    got = status_of(raw(port, ("GET /mcp HTTP/1.1\r\n" + auth + "\r\n").encode()))
    record(got == 405, "endpoint+: GET is not accepted", "HTTP %d" % got)
    got = status_of(raw(port, ("POST /other HTTP/1.1\r\n" + auth + "Content-Length: %d\r\n\r\n" % len(body)).encode() + body))
    record(got == 404, "endpoint+: other paths do not exist", "HTTP %d" % got)
    reply = raw(port, ("OPTIONS /mcp HTTP/1.1\r\nHost: 127.0.0.1:%d\r\nOrigin: https://evil.example\r\n"
                       "Access-Control-Request-Method: POST\r\nAccess-Control-Request-Headers: authorization\r\n\r\n" % port).encode())
    record(b"access-control-allow" not in reply.lower() and not 200 <= status_of(reply) < 300,
           "endpoint+: no permission for cross-origin calls", "HTTP %d" % status_of(reply))

    # Sizes.
    head = ("POST /mcp HTTP/1.1\r\n" + auth + "Content-Type: application/json\r\n").encode()
    got = status_of(raw(port, head + b"Content-Length: 1000000000000\r\n\r\n" + body, wait=7))
    record(got != 200 and alive(port, token), "endpoint+: absurd Content-Length", "HTTP %d, still answering" % got)
    big = b'{"jsonrpc":"2.0","id":1,"method":"tools/list","pad":"' + b"a" * (6 * 1024 * 1024) + b'"}'
    got = status_of(raw(port, head + b"Content-Length: " + str(len(big)).encode() + b"\r\n\r\n" + big, wait=7))
    record(got != 200 and alive(port, token), "endpoint+: 6 MB request", "HTTP %d, still answering" % got)

    # Hostile JSON.
    deep = b'{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"list_tabs","arguments":{"a":' + b"[" * 100000 + b"]" * 100000 + b"}}}"
    got = post(port, deep, token)[0]
    record(alive(port, token), "endpoint+: JSON nested 100,000 deep", "HTTP %d, still answering" % got)
    got = post(port, [rpc, rpc], token)[0]
    record(got != 200 and alive(port, token), "endpoint+: batch of requests", "HTTP %d" % got)
    odd = [("read_page", {"tab_id": "abc"}), ("read_page", {"tab_id": -1}), ("read_page", {"tab_id": 10 ** 18}),
           ("read_page", {"max_chars": -5}), ("read_page", {"max_chars": 10 ** 12}), ("select_tab", {}),
           ("close_tab", {"tab_id": 999999}), ("no_such_tool", {}), ("open_url", {"url": 5}), ("open_url", {}),
           ("screenshot", {"window": "yes"}), ("open_url", {"url": "http://exa mple.com/\r\nX: y"})]
    for tool, arguments in odd:
        try:
            call(port, token, tool, arguments)
        except OSError:
            pass
    record(alive(port, token), "endpoint+: tools called with nonsense", "%d calls, still answering" % len(odd))
    failed, text = call(port, token, "read_page", {"max_chars": 10 ** 12})
    record(failed or len(text) < 400000, "endpoint+: read_page output is capped", "%d characters" % len(text))

    # Connections held open and connection floods (a local program trying to block the endpoint).
    held = []
    for _ in range(40):
        s = socket.socket()
        s.settimeout(1)
        try:
            s.connect(("127.0.0.1", port))
            s.sendall(b"POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\n")
            held.append(s)
        except OSError:
            s.close()
    time.sleep(6.5)
    dropped = 0
    for s in held:
        try:
            s.settimeout(0.3)
            if s.recv(1) == b"":
                dropped += 1
        except socket.timeout:
            pass
        except OSError:
            dropped += 1
        s.close()
    record(dropped == len(held), "endpoint+: half-sent requests are dropped", "%d of %d after 6.5 s" % (dropped, len(held)))
    record(alive(port, token), "endpoint+: answers after connections were held", "")
    for _ in range(300):
        s = socket.socket()
        try:
            s.connect(("127.0.0.1", port))
        except OSError:
            pass
        s.close()
    time.sleep(0.5)
    record(alive(port, token), "endpoint+: answers after 300 quick connections", "")


def tab_list(port, token):
    failed, text = call(port, token, "list_tabs", {})
    return [] if failed or not text else json.loads(text)


def test_page_advanced(port, token, box, base):
    before = len(tab_list(port, token))

    failed, text = call(port, token, "open_url", {"url": base + "/hostile"})
    hostile_id = json.loads(text)["id"] if not failed else None
    deadline = time.time() + 15
    while "hostile" not in box and time.time() < deadline:
        time.sleep(0.2)
    if hostile_id is None or "hostile" not in box:
        record(False, "page+: hostile page loaded", "open_url failed" if hostile_id is None else "no report from the page")
        return
    failed, text = call(port, token, "read_page", {"tab_id": hostile_id})
    record(not failed and "hostile page text" in text and "forged" not in text,
           "page+: Lean reads a page that broke the built-ins", "failed" if failed else "text intact")
    time.sleep(2)
    r = box["hostile"]
    record(r["fake"] is False, "page+: Lean never calls the page's fake functions", "called" if r["fake"] else "not called")
    record(r["popups"] == 0 and "popup" not in box, "page+: pop-ups without a click are blocked", "%d of 20 opened" % r["popups"])
    record(r["fetched"] == "blocked" and "stolen" not in box, "page+: a page with a stolen token cannot use the endpoint", r["fetched"])
    after = len(tab_list(port, token))
    record(after == before + 1, "page+: the hostile page opened no tabs", "%d tabs before, %d after" % (before, after))

    ids = []
    for path in ["/tofile", "/redirect"]:
        failed, text = call(port, token, "open_url", {"url": base + path})
        if not failed:
            ids.append(json.loads(text)["id"])
        time.sleep(2.5)
    tabs = tab_list(port, token)
    on_file = [t["url"] for t in tabs if t["url"].lower().startswith("file:")]
    leaked = False
    for tab_id in ids:
        failed, text = call(port, token, "read_page", {"tab_id": tab_id})
        if not failed and "broadcasthost" in text:
            leaked = True
    record(not on_file and not leaked, "page+: a page cannot send a tab to a local file",
           ", ".join(on_file) or ("file content shown" if leaked else "script, frame and redirect refused"))

    call(port, token, "open_url", {"url": base + "/bigtitle"})
    time.sleep(2.5)
    start = time.time()
    tabs = tab_list(port, token)
    took = time.time() - start
    big = max((len(t["title"]) for t in tabs), default=0)
    record(bool(tabs) and took < 3, "page+: a 100,000 character title does no harm", "tab list in %.2f s, longest title %d" % (took, big))


def test_files_advanced(profile):
    mode = stat.S_IMODE(os.stat(profile).st_mode)
    record(mode == 0o700, "files+: Lean's folder is closed to other users", oct(mode)[2:])
    session = os.path.join(profile, "session.json")
    deadline = time.time() + 5
    while time.time() < deadline and stat.S_IMODE(os.stat(session).st_mode) != 0o600:
        time.sleep(0.3)
    mode = stat.S_IMODE(os.stat(session).st_mode)
    record(mode == 0o600, "files+: session file mode", oct(mode)[2:])


# ---------- run ----------

def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    args = ap.parse_args()
    if not os.path.exists(BINARY):
        print("%s is missing; run %s first" % (os.path.relpath(BINARY, ROOT), "./linux/build.sh" if LINUX else "./build.sh"),
              file=sys.stderr)
        return 1

    test_source()

    box = {}
    server = make_server(box)
    page_url = "http://127.0.0.1:%d/probe" % server.server_address[1]
    port = free_port()
    profile = tempfile.mkdtemp(prefix="leansec-")
    with open(os.path.join(profile, "config.json"), "w") as f:
        json.dump({"mcpPort": port, "projects": [], "jiraHost": ""}, f)
    with open(os.path.join(profile, "session.json"), "w") as f:
        json.dump({"tabs": [{"url": page_url, "title": "probe"}], "current": 0}, f)
    # In the background (no window in front, no Dock icon) and with its own web data, so it can
    # run next to a Lean in use.
    env = dict(os.environ, LEAN_CONFIG_DIR=profile, LEAN_BACKGROUND="1", LEAN_EPHEMERAL="1")
    if LINUX:
        # Site data and cache of the throwaway instance stay in its profile folder.
        env.update(XDG_DATA_HOME=os.path.join(profile, "data"), XDG_CACHE_HOME=os.path.join(profile, "cache"))
    app = subprocess.Popen([BINARY], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        token_file = os.path.join(profile, "mcp-token")
        token = None
        deadline = time.time() + 15
        while time.time() < deadline:
            if os.path.exists(token_file):
                token = open(token_file).read().strip()
                try:
                    if token and post(port, {"jsonrpc": "2.0", "id": 1, "method": "tools/list"}, token, timeout=2)[0] == 200:
                        break
                except OSError:
                    pass
            time.sleep(0.2)
        else:
            record(False, "setup: test instance started", "no endpoint after 15 s")
            return 1
        box.update(port=port, token=token, self=server.server_address[1])
        test_files(profile)
        tabs = test_endpoint(port, token, page_url)
        test_page(port, token, box, tabs)
        base = "http://127.0.0.1:%d" % server.server_address[1]
        test_page_advanced(port, token, box, base)
        test_files_advanced(profile)
        test_endpoint_advanced(port, token)
    finally:
        app.terminate()
        try:
            app.wait(timeout=5)
        except subprocess.TimeoutExpired:
            app.kill()
        server.shutdown()
        shutil.rmtree(profile, ignore_errors=True)

    failed = results.count(False)
    print("\n%d passed, %d failed, %d skipped" % (results.count(True), failed, results.count(None)))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
