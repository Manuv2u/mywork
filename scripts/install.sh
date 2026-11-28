#!/bin/bash
# Build MyWork.app and install it to /Applications (or ~/Applications if not writable).
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
echo "▸ Building (release)…"
swift build -c release
BIN="$(swift build -c release --show-bin-path)/MyWork"
APP="$ROOT/dist/MyWork.app"
rm -rf "$ROOT/dist" && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/MyWork"

echo "▸ Icon…"
TMP="$(mktemp -d)"
if [ -f "$ROOT/assets/AppIcon.png" ]; then
  # Use the provided logo artwork (square-crop to the centre if needed).
  W=$(sips -g pixelWidth "$ROOT/assets/AppIcon.png" | awk '/pixelWidth/{print $2}'); H=$(sips -g pixelHeight "$ROOT/assets/AppIcon.png" | awk '/pixelHeight/{print $2}')
  S=$(( W < H ? W : H )); sips -c $S $S "$ROOT/assets/AppIcon.png" --out "$TMP/icon.png" >/dev/null; sips -z 1024 1024 "$TMP/icon.png" >/dev/null
else
  "$BIN" --render-icon "$TMP/icon.png"
fi
ICONSET="$TMP/MyWork.iconset"; mkdir -p "$ICONSET"
for s in 16 32 64 128 256 512; do
  sips -z $s $s "$TMP/icon.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$TMP/icon.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/MyWork.icns"
rm -rf "$TMP"

VERSION="1.0.$(date +%Y%m%d%H%M)"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>MyWork</string>
  <key>CFBundleDisplayName</key><string>MyWork</string>
  <key>CFBundleIdentifier</key><string>local.mywork.app</string>
  <key>CFBundleExecutable</key><string>MyWork</string>
  <key>CFBundleIconFile</key><string>MyWork</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSCalendarsFullAccessUsageDescription</key><string>MyWork reads your calendars (read-only) to show meetings and calculate free time. Events are never modified.</string>
  <key>NSCalendarsUsageDescription</key><string>MyWork reads your calendars (read-only) to show meetings and calculate free time.</string>
  <key>NSHumanReadableCopyright</key><string>Personal tool – read-only, local only</string>
</dict></plist>
PLIST

echo "▸ Signing (ad-hoc, local only)…"
codesign --force --deep --sign - "$APP"

DEST="/Applications"
[ -w "$DEST" ] || { DEST="$HOME/Applications"; mkdir -p "$DEST"; }
pkill -x MyWork 2>/dev/null || true
rm -rf "$DEST/MyWork.app"
cp -R "$APP" "$DEST/"
echo "✓ Installed $DEST/MyWork.app"
[ "${1:-}" = "--open" ] && open "$DEST/MyWork.app"
exit 0
