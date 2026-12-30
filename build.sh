#!/bin/bash
# Builds Pip.app = tiny menu bar agent + PipCore.app helper (ad-hoc signed).
# For team distribution, sign with a Developer ID and notarize.
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
# Transcriber helper: separate package (FluidAudio needs macOS 14+). Skip with SKIP_TRANSCRIBE=1 for quick UI builds.
if [ -z "${SKIP_TRANSCRIBE:-}" ]; then ( cd Transcribe && swift build -c release ); ( cd tinyasr && cargo build --release ); fi

APP=Pip.app
CORE="$APP/Contents/Helpers/PipCore.app"
rm -rf SkimaRecorder.app Replay.app "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$CORE/Contents/MacOS" "$CORE/Contents/Resources"
if [ ! -f Resources/AppIcon.icns ]; then
  swift tools/make_icon.swift /tmp/replay.iconset && iconutil -c icns /tmp/replay.iconset -o Resources/AppIcon.icns
fi
# Main icon without the 1024 px slice (only used for huge previews): ~190 KB less to download. The Dock uses the 512 px one.
TMPA=$(mktemp -d); iconutil -c iconset Resources/AppIcon.icns -o "$TMPA/full.iconset"; rm -f "$TMPA/full.iconset/icon_512x512@2x.png"
iconutil -c icns "$TMPA/full.iconset" -o "$APP/Contents/Resources/AppIcon.icns"; rm -rf "$TMPA"
# The helper never shows in the Dock, so it gets a small icon (saves ~370 KB of download).
TMPI=$(mktemp -d); iconutil -c iconset Resources/AppIcon.icns -o "$TMPI/full.iconset"; mkdir "$TMPI/small.iconset"
for n in icon_16x16 icon_16x16@2x icon_32x32 icon_32x32@2x icon_128x128 icon_128x128@2x; do cp "$TMPI/full.iconset/$n.png" "$TMPI/small.iconset/"; done
iconutil -c icns "$TMPI/small.iconset" -o "$CORE/Contents/Resources/AppIcon.icns"; rm -rf "$TMPI"
cp .build/release/Pip "$APP/Contents/MacOS/Pip"
cp .build/release/PipCore "$CORE/Contents/MacOS/PipCore"
strip "$APP/Contents/MacOS/Pip" "$CORE/Contents/MacOS/PipCore"
if [ -f Transcribe/.build/release/PipTranscribe ]; then
  cp Transcribe/.build/release/PipTranscribe "$APP/Contents/Helpers/PipTranscribe"
  strip -x "$APP/Contents/Helpers/PipTranscribe"   # smaller download
fi

if [ -f tinyasr/target/release/pip-tinyasr ]; then cp tinyasr/target/release/pip-tinyasr "$APP/Contents/Helpers/pip-tinyasr"; fi

plist() { # $1=path $2=bundle id $3=executable $4=extra keys $5=LSUIElement line (empty = shows in the Dock)
cat > "$1" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$2</string>
<key>CFBundleName</key><string>Pip</string>
<key>CFBundleDisplayName</key><string>Pip</string>
<key>CFBundleExecutable</key><string>$3</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.3</string>
<key>NSSupportsAutomaticTermination</key><false/>
<key>NSSupportsSuddenTermination</key><false/>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
$5
<key>NSHighResolutionCapable</key><true/>
$4
</dict></plist>
PL
}
# The core keeps the original bundle id so any Screen Recording / Microphone grants carry over.
# macOS checks privacy permissions against the OUTER app, so both plists carry the usage description.
MIC='<key>NSMicrophoneUsageDescription</key><string>Records your voice on sales calls.</string>'
plist "$APP/Contents/Info.plist" "ai.skima.replay" "Pip" "$MIC" ""
plist "$CORE/Contents/Info.plist" "ai.skima.recorder" "PipCore" "$MIC" "<key>LSUIElement</key><true/>"

# Ad-hoc signing normally pins the permission grant to the exact binary hash, so every rebuild loses it.
# Pinning the requirement to the bundle identifier instead keeps Screen Recording/Microphone grants across
# rebuilds. DEV BUILDS ONLY: for the team, sign with a Developer ID and notarize.
# The core is signed with the SAME identity as the outer app: macOS attributes its permission requests to the
# outer app, so the helper has to satisfy the outer app's requirement (its bundle id stays distinct).
if [ -n "${SIGN_ID:-}" ]; then
  # Release: Developer ID + hardened runtime, so Gatekeeper opens it after notarization.
  ENT=Resources/Pip.entitlements
  CS=(codesign --force --timestamp --options runtime --entitlements "$ENT" --sign "$SIGN_ID")
  [ -f "$APP/Contents/Helpers/PipTranscribe" ] && "${CS[@]}" "$APP/Contents/Helpers/PipTranscribe"
  [ -f "$APP/Contents/Helpers/pip-tinyasr" ] && "${CS[@]}" "$APP/Contents/Helpers/pip-tinyasr"
  "${CS[@]}" "$CORE"
  "${CS[@]}" "$APP"
else
  # Local dev: ad-hoc, with an identifier-based requirement so Screen Recording grants survive rebuilds.
  codesign --force --sign - -i ai.skima.replay -r="designated => identifier \"ai.skima.replay\"" "$CORE"
  [ -f "$APP/Contents/Helpers/PipTranscribe" ] && codesign --force --sign - -i ai.skima.replay -r="designated => identifier \"ai.skima.replay\"" "$APP/Contents/Helpers/PipTranscribe"
  [ -f "$APP/Contents/Helpers/pip-tinyasr" ] && codesign --force --sign - -i ai.skima.replay -r="designated => identifier \"ai.skima.replay\"" "$APP/Contents/Helpers/pip-tinyasr"
  codesign --force --sign - -r="designated => identifier \"ai.skima.replay\"" "$APP"
fi
codesign --verify --deep --strict "$APP"
echo "Built $APP  (agent $(du -sh "$APP/Contents/MacOS/Pip" | cut -f1), total $(du -sh "$APP" | cut -f1))"
