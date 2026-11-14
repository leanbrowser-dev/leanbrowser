#!/bin/sh
# Regenerates Resources/Lean.icns from scripts/make-icon.swift. Run after changing the drawing.
set -e
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
swift scripts/make-icon.swift "$tmp/icon.png"
set_dir="$tmp/Lean.iconset"
mkdir "$set_dir"
for s in 16 32 128 256 512; do
    sips -z $s $s "$tmp/icon.png" --out "$set_dir/icon_${s}x${s}.png" >/dev/null
    d=$((s * 2))
    sips -z $d $d "$tmp/icon.png" --out "$set_dir/icon_${s}x${s}@2x.png" >/dev/null
done
mkdir -p Resources
iconutil -c icns "$set_dir" -o Resources/Lean.icns
cp "$tmp/icon.png" Resources/icon.png
rm -rf "$tmp"
echo "Wrote Resources/Lean.icns"
