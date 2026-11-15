#!/bin/sh
# Puts the site online: rebuilds the page of changes from the git history, then uploads a copy
# of public/ in which the stylesheet and scripts carry a version in their address.
# Commit first, so the newest change is on the page.
#
#     ./site/deploy.sh
#
# Why the version: Cloudflare tells browsers to keep .css and .js files for hours. Without it, a
# visitor gets the new pages with the old stylesheet until that time is over. The address changes
# only when the file's content does, so unchanged files stay cached.
set -e
cd "$(dirname "$0")"
python3 changes.py
rm -rf .dist
cp -R public .dist
python3 - <<'PY'
import hashlib, pathlib, re
root = pathlib.Path(".dist")
stamp = {}
for name in ("style.css", "app.js", "docs/docs.js"):
    stamp["/" + name] = hashlib.sha256((root / name).read_bytes()).hexdigest()[:10]
pages = list(root.rglob("*.html"))
for page in pages:
    text = page.read_text()
    for path, version in stamp.items():
        text = re.sub(r'((?:href|src)=")' + re.escape(path) + r'(?:\?v=[0-9a-f]+)?"', r"\g<1>" + path + "?v=" + version + '"', text)
    page.write_text(text)
print("deploy.sh: versions", ", ".join(f"{p} {v}" for p, v in stamp.items()), "in", len(pages), "pages")
PY
npx wrangler pages deploy .dist --branch main --commit-dirty=true "$@"
rm -rf .dist
