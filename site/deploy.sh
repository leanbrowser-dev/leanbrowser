#!/bin/sh
# Puts the site online: rebuilds the page of changes from the git history, then uploads.
# Commit first, so the newest change is on the page.
#
#     ./site/deploy.sh
set -e
cd "$(dirname "$0")"
python3 changes.py
npx wrangler pages deploy --branch main --commit-dirty=true "$@"
