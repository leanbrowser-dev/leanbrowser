#!/usr/bin/env python3
"""Download links for alpha testers, and the builds behind them. Python standard library only;
talks to Cloudflare through `npx wrangler` (logged in) and to GitHub through `gh`.

    python3 site/testers.py add "Name"        a new link for one tester; prints it
    python3 site/testers.py list              every link: who, when made, downloads, last download
    python3 site/testers.py revoke CODE       the link stops working (the entry is kept, marked)
    python3 site/testers.py restore CODE      undoes revoke
    python3 site/testers.py upload [TAG]      puts a GitHub release (default: the newest) behind
                                              all links; testers see it at once
    python3 site/testers.py build             which build the links lead to now
    python3 site/testers.py prune             removes the stored parts of every older build
                                              (asks before deleting)

Links look like https://www.leanbrowser.dev/get/<code>; see functions/get/[[path]].js.
Old builds stay in KV after an upload, so a link keeps working while it is replaced; `prune` removes them.
"""
import base64
import hashlib
import json
import secrets
import subprocess
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path

SITE = Path(__file__).resolve().parent
REPO = "leanbrowser-dev/leanbrowser"
BASE = "https://www.leanbrowser.dev/get/"
PART = 20 * 1024 * 1024          # KV takes at most 25 MiB per value
KV = ["--binding", "DOWNLOADS", "--remote"]


def wrangler(*args, data=None):
    # Three tries: a large upload sometimes ends in "fetch failed" and goes through on the next.
    for _ in range(3):
        r = subprocess.run(["npx", "--yes", "wrangler", *args], cwd=SITE, capture_output=True, text=True, input=data)
        if r.returncode == 0:
            break
    if r.returncode != 0:
        sys.exit(f"wrangler {' '.join(args[:3])} failed:\n{(r.stderr or r.stdout).strip()[-800:]}")
    return r.stdout


def get(key):
    r = subprocess.run(["npx", "--yes", "wrangler", "kv", "key", "get", key, *KV], cwd=SITE, capture_output=True, text=True)
    if r.returncode != 0 or not r.stdout.strip() or "Value not found" in r.stdout:
        return None
    try:
        return json.loads(r.stdout)
    except ValueError:
        return None


def put(key, value):
    with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as f:
        json.dump(value, f)
    try:
        wrangler("kv", "key", "put", key, "--path", f.name, *KV)
    finally:
        Path(f.name).unlink()


def keys(prefix):
    return [k["name"] for k in json.loads(wrangler("kv", "key", "list", "--prefix", prefix, *KV))]


def now():
    return datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M UTC")


def add(name):
    code = base64.b32encode(secrets.token_bytes(17)).decode().lower()[:26]
    put(f"code:{code}", {"name": name, "created": now(), "revoked": False})
    print(f"{name}: {BASE}{code}")
    if not get("build:latest"):
        print("note: no build is uploaded yet; run `upload` before sending the link")


def entries():
    for key in keys("code:"):
        code = key[5:]
        yield code, get(key) or {}, get(f"use:{code}") or {}


def list_():
    rows = list(entries())
    if not rows:
        print("No links yet.  python3 site/testers.py add \"Name\"")
        return
    for code, t, u in sorted(rows, key=lambda r: r[1].get("created", "")):
        state = "REVOKED" if t.get("revoked") else "active"
        used = f"{u.get('downloads', 0)} downloads, last {u['last'][:16].replace('T', ' ')} ({u.get('file')})" if u.get("last") else "not used yet"
        print(f"{t.get('name', '?'):24} {state:8} made {t.get('created', '?')[:10]}  {used}\n    {BASE}{code}")


def set_revoked(code, value):
    t = get(f"code:{code}")
    if not t:
        sys.exit(f"No link with code {code}.")
    t["revoked"] = value
    put(f"code:{code}", t)
    print(f"{t['name']}: {'revoked' if value else 'active again'}")


def upload(tag=None):
    if not tag:
        tag = subprocess.run(["gh", "release", "list", "-R", REPO, "--limit", "1", "--json", "tagName", "--jq", ".[0].tagName"],
                             capture_output=True, text=True, check=True).stdout.strip()
    old = get("build:latest")
    with tempfile.TemporaryDirectory() as tmp:
        print(f"downloading release {tag} ...")
        subprocess.run(["gh", "release", "download", tag, "-R", REPO, "-D", tmp], check=True)
        files = []
        for path in sorted(Path(tmp).iterdir()):
            data = path.read_bytes()
            parts = max(1, -(-len(data) // PART))
            for i in range(parts):
                part = Path(tmp) / f".part{i}"
                part.write_bytes(data[i * PART:(i + 1) * PART])
                wrangler("kv", "key", "put", f"file:{tag}/{path.name}:{i}", "--path", str(part), *KV)
                part.unlink()
            files.append({"name": path.name, "size": len(data), "sha256": hashlib.sha256(data).hexdigest(), "parts": parts})
            print(f"  {path.name}  {len(data) / 1e6:.1f} MB in {parts} part(s)")
    # Order: Mac, Arch package, Linux x86_64, Linux arm64, checksums.
    rank = lambda f: (0 if "macos" in f["name"] else 1 if f["name"].endswith(".pkg.tar.zst") else
                      2 if "x86_64" in f["name"] else 3 if "aarch64" in f["name"] else 4)
    put("build:latest", {"version": tag, "date": now()[:10], "files": sorted(files, key=rank)})
    print(f"\nAll links now lead to {tag}.")
    if old and old.get("version") != tag:
        print(f"The parts of {old['version']} are still stored. To remove them:  python3 site/testers.py prune")


def prune():
    b = get("build:latest")
    if not b:
        sys.exit("No build uploaded yet; nothing to keep, nothing removed.")
    old = [k for k in keys("file:") if not k.startswith(f"file:{b['version']}/")]
    if not old:
        print(f"Only the parts of {b['version']} are stored; nothing to remove.")
        return
    versions = sorted({k.split("/")[0][5:] for k in old})
    print(f"Keeps {b['version']} (what the links serve). Removes {len(old)} parts of {', '.join(versions)}:")
    for k in old:
        print(f"  {k}")
    with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as f:
        json.dump(old, f)
    try:
        # Not captured: wrangler asks for confirmation before it deletes.
        subprocess.run(["npx", "--yes", "wrangler", "kv", "bulk", "delete", f.name, *KV], cwd=SITE, check=True)
    finally:
        Path(f.name).unlink()


def build():
    b = get("build:latest")
    if not b:
        print("No build uploaded yet.  python3 site/testers.py upload")
        return
    print(f"{b['version']}, uploaded {b['date']}")
    for f in b["files"]:
        print(f"  {f['name']:40} {f['size'] / 1e6:6.1f} MB  {f['sha256'][:16]}")


def main():
    a = sys.argv[1:]
    if a[:1] == ["add"] and len(a) == 2:
        add(a[1])
    elif a[:1] == ["list"]:
        list_()
    elif a[:1] in (["revoke"], ["restore"]) and len(a) == 2:
        set_revoked(a[1].rsplit("/", 1)[-1], a[0] == "revoke")
    elif a[:1] == ["upload"] and len(a) <= 2:
        upload(a[1] if len(a) == 2 else None)
    elif a[:1] == ["prune"]:
        prune()
    elif a[:1] == ["build"]:
        build()
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
