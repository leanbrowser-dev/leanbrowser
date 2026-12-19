#!/bin/sh
# Reports whether the parts Lean depends on for security are current and locked down.
# Exit codes: 0 = ok, 2 = something needs attention.
cd "$(dirname "$0")/.."
warn=0
note() { printf '%-22s %s\n' "$1" "$2"; }
flag() { printf '%-22s %s\n' "ATTENTION" "$1"; warn=2; }

note "macOS" "$(sw_vers -productVersion) ($(sw_vers -buildVersion))"
note "Safari / WebKit" "$(defaults read /Applications/Safari.app/Contents/Info CFBundleShortVersionString 2>/dev/null) / $(defaults read /System/Library/Frameworks/WebKit.framework/Resources/Info CFBundleVersion 2>/dev/null)"

# Lean has no engine of its own: WebKit fixes arrive only through macOS and Safari updates.
updates=$(softwareupdate -l 2>&1)
if echo "$updates" | grep -q "No new software available"; then
    note "System updates" "none pending"
else
    flag "system updates pending; WebKit security fixes ship in them:"
    echo "$updates" | grep -E '^\s*\* Label|Title:' | sed 's/^/    /'
fi

token="${LEAN_CONFIG_DIR:-$HOME/.config/lean}/mcp-token"
if [ -f "$token" ]; then
    perms=$(stat -f '%Lp' "$token")
    [ "$perms" = "600" ] && note "MCP token file" "mode 600" || flag "MCP token file has mode $perms, expected 600"
fi

listen=$(lsof -nP -iTCP -sTCP:LISTEN 2>/dev/null | awk '$1=="Lean" {print $9}' | sort -u | tr '\n' ' ')
if [ -n "$listen" ]; then
    # Only this computer may reach it: anything but 127.0.0.1 and [::1] is open to a network,
    # the wildcards (*, 0.0.0.0, [::]) and a single LAN address alike.
    open=""
    set -f
    for address in $listen; do
        case "$address" in 127.0.0.1:*|"[::1]:"*) ;; *) open="$open $address" ;; esac
    done
    set +f
    if [ -n "$open" ]; then
        flag "Lean listens beyond this computer:$open"
    else
        note "MCP listener" "$listen"
    fi
else
    note "MCP listener" "Lean not running or MCP off"
fi

if [ -f Lean.app/Contents/MacOS/Lean ]; then
    # Everything compiled into the app: both Swift folders, the shared page scripts and keys.
    newer=$(find Sources shared Package.swift -type f \( -name '*.swift' -o -name '*.js' -o -name '*.json' \) \
        ! -name '*.generated.swift' -newer Lean.app/Contents/MacOS/Lean 2>/dev/null | head -1)
    [ -n "$newer" ] && flag "Lean.app is older than $newer; run ./build.sh"
    note "Lean.app built" "$(stat -f '%Sm' -t '%Y-%m-%d %H:%M' Lean.app/Contents/MacOS/Lean)"
fi

# The hook folder as git reads it: `~` expanded, a relative path taken from the top of the work
# tree. It counts when its pre-commit is this repository's (also from another checkout, such as
# the main one for a worktree) and git can run it. /bin/pwd gives the case as stored on disk.
hooks=$(git config --type=path core.hooksPath 2>/dev/null)
case "$hooks" in /*|"") ;; *) hooks="$(git rev-parse --show-toplevel)/$hooks" ;; esac
used=$([ -n "$hooks" ] && cd -P "$hooks" 2>/dev/null && /bin/pwd -P)
if [ -n "$used" ] && cmp -s "$used/pre-commit" scripts/hooks/pre-commit; then
    if [ -x "$used/pre-commit" ]; then
        note "Secret scan" "pre-commit hook active"
    else
        flag "secret scan is off: git skips $used/pre-commit, which cannot be run; run: chmod +x $used/pre-commit"
    fi
else
    flag "secret scan is off; run: git config core.hooksPath scripts/hooks"
fi

echo
echo "Advisories: https://support.apple.com/en-us/100100 (Apple security releases), https://webkit.org/security/"
exit $warn
