#!/bin/sh
# Builds Lean for Linux: ./linux/build.sh, then ./linux/build.sh install for ~/.local.
# Needs the Swift toolchain (swift.org or swiftly) and the GTK 4 and WebKitGTK 6 headers:
#   Arch / Omarchy:  sudo pacman -S gtk4 webkitgtk-6.0
#   Debian / Ubuntu: sudo apt install libgtk-4-dev libwebkitgtk-6.0-dev
# The Swift runtime is linked in, so the program runs on machines without Swift.
set -e
cd "$(dirname "$0")/.."
python3 scripts/gen-shared.py
# Same version as build.sh on the Mac: v0.<commits + 37>, "+" and the time for uncommitted changes
# to what goes into the app.
COUNT=$(( $(git rev-list --count HEAD 2>/dev/null || echo 0) + 37 ))
VERSION="v$(printf '0.%03d' "$COUNT")"
APP_FILES="Sources/Core linux shared Package.swift scripts/gen-shared.py"
[ -n "$(git status --porcelain -- $APP_FILES 2>/dev/null)" ] && VERSION="$VERSION+ $(date +%H:%M)"
NEW="// Written by linux/build.sh.
let leanVersion = \"$VERSION\""
[ "$(cat linux/Lean/Version.generated.swift 2>/dev/null)" = "$NEW" ] || printf '%s\n' "$NEW" > linux/Lean/Version.generated.swift
SCRATCH="${LEAN_SCRATCH:-.build}"
swift build -c release --static-swift-stdlib --scratch-path "$SCRATCH"
mkdir -p linux/out
cp "$SCRATCH/release/Lean" linux/out/lean
strip linux/out/lean 2>/dev/null || true
echo "Built linux/out/lean $VERSION"
if [ "$1" = "install" ]; then
    mkdir -p "$HOME/.local/bin" "$HOME/.local/share/applications"
    cp linux/out/lean "$HOME/.local/bin/lean"
    sed "s|^Exec=.*|Exec=$HOME/.local/bin/lean %u|" linux/lean.desktop > "$HOME/.local/share/applications/dev.leanbrowser.Lean.desktop"
    echo "Installed ~/.local/bin/lean and the launcher entry"
    # Ubuntu 24.04+: WebKit's sandbox needs user namespaces, which AppArmor allows per program.
    if [ "$(cat /proc/sys/kernel/apparmor_restrict_unprivileged_userns 2>/dev/null)" = 1 ] && [ ! -e /etc/apparmor.d/lean ]; then
        echo "This system needs an AppArmor profile for Lean, or it stops at start:"
        echo "  sudo cp linux/apparmor-lean /etc/apparmor.d/lean && sudo apparmor_parser -r /etc/apparmor.d/lean"
    fi
fi
