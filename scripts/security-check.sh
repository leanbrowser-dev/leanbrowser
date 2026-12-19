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
    case "$listen" in
        *"*:"*|*"0.0.0.0"*) flag "Lean listens on a non-loopback address: $listen" ;;
        *) note "MCP listener" "$listen" ;;
    esac
else
    note "MCP listener" "Lean not running or MCP off"
fi

if [ -f Lean.app/Contents/MacOS/Lean ]; then
    newest=$(ls -t Sources/Lean/*.swift | head -1)
    [ "$newest" -nt Lean.app/Contents/MacOS/Lean ] && flag "Lean.app is older than $newest; run ./build.sh"
    note "Lean.app built" "$(stat -f '%Sm' -t '%Y-%m-%d %H:%M' Lean.app/Contents/MacOS/Lean)"
fi

# The hook folder may be set relative to the repository or as a full path; both count.
hooks=$(git config core.hooksPath 2>/dev/null)
case "$hooks" in /*) ;; ?*) hooks="$PWD/$hooks" ;; esac
if [ -n "$hooks" ] && [ "$(cd "$hooks" 2>/dev/null && pwd -P)" = "$(pwd -P)/scripts/hooks" ]; then
    note "Secret scan" "pre-commit hook active"
else
    flag "secret scan is off; run: git config core.hooksPath scripts/hooks"
fi

echo
echo "Advisories: https://support.apple.com/en-us/100100 (Apple security releases), https://webkit.org/security/"
exit $warn
