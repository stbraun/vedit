#!/bin/sh
# Builds resrc/AppIcon.icns (all macOS icon sizes) and resrc/AppIcon.png
# (1024 px, for the README) from scripts/make-icon.swift.
#
# Usage: scripts/make-icon.sh   or: make icon
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p resrc "$work/AppIcon.iconset"
swift scripts/make-icon.swift "$work/icon-1024.png" >/dev/null
for size in 16 32 128 256 512; do
  sips -z $size $size "$work/icon-1024.png" --out "$work/AppIcon.iconset/icon_${size}x${size}.png" >/dev/null
  double=$((size * 2))
  sips -z $double $double "$work/icon-1024.png" --out "$work/AppIcon.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$work/AppIcon.iconset" -o resrc/AppIcon.icns
cp "$work/icon-1024.png" resrc/AppIcon.png
echo "Wrote $(pwd)/resrc/AppIcon.icns and resrc/AppIcon.png"
