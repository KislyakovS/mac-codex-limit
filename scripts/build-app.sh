#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
configuration="${1:-release}"
swift build -c "$configuration" --product CodexLimits
bin="$(swift build -c "$configuration" --show-bin-path)"
icon_work="$(mktemp -d)"
trap 'rm -rf "$icon_work"' EXIT
mkdir "$icon_work/AppIcon.iconset"
mark=Sources/CodexLimits/Resources/OpenAIMark.svg
swift Packaging/RenderIcon.swift "$icon_work/AppIcon.iconset" "$mark"
iconutil -c icns "$icon_work/AppIcon.iconset" -o "$icon_work/AppIcon.icns"

app="$PWD/dist/Codex Limits.app"
mkdir -p "$app/Contents/"{MacOS,Resources}
install -m 755 "$bin/CodexLimits" "$app/Contents/MacOS/CodexLimits"
install -m 644 Packaging/Info.plist "$app/Contents/Info.plist"
install -m 644 "$icon_work/AppIcon.icns" "$app/Contents/Resources/AppIcon.icns"
install -m 644 "$mark" "$app/Contents/Resources/OpenAIMark.svg"
codesign --force --sign - "$app"
printf '%s\n' "$app"
