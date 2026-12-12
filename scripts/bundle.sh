#!/bin/bash
# Builds build/Masthead.app with notch-hook inside it, signed with the local certificate, or ad hoc without one (no developer account needed).
# Usage: scripts/bundle.sh [release|debug|test]
#   release  the app you run. It has no test hooks: it ignores MASTHEAD_TEST_MODE and the other MASTHEAD_* overrides
#            and refuses every debug-* command.
#   test     the copy the test scripts drive, in build/test/Masthead.app: the same optimised build with the test
#            hooks compiled in. Never the one your hooks point at.
#   debug    an unoptimised build in build/Masthead.app; debug builds have the test hooks too.
# For scripts/package.sh (release only): MASTHEAD_APP=PATH puts the app somewhere else, and
# MASTHEAD_ARCHS="arm64 x86_64" builds once per processor and joins the two into one app that runs on both.
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
APP="build/Masthead.app"
BUILD_ARGS=(-c "$CONFIG")
if [ "$CONFIG" = test ]; then
  APP="build/test/Masthead.app"
  BUILD_ARGS=(-c release --build-path .build/test-hooks -Xswiftc -DMASTHEAD_TEST_HOOKS)
elif [ "$CONFIG" = release ]; then
  APP="${MASTHEAD_APP:-$APP}"
fi
if [ "$CONFIG" = release ] && [ -n "${MASTHEAD_ARCHS:-}" ]; then
  BIN=".build/universal"
  rm -rf "$BIN"
  mkdir -p "$BIN"
  APP_SLICES=()
  HOOK_SLICES=()
  for ARCH in $MASTHEAD_ARCHS; do
    ARCH_ARGS=(-c release --triple "$ARCH-apple-macosx14.0" --build-path ".build/release-$ARCH")
    swift build "${ARCH_ARGS[@]}" --product Masthead
    swift build "${ARCH_ARGS[@]}" --product notch-hook
    SLICE="$(swift build "${ARCH_ARGS[@]}" --show-bin-path)"
    APP_SLICES+=("$SLICE/Masthead")
    HOOK_SLICES+=("$SLICE/notch-hook")
  done
  lipo -create "${APP_SLICES[@]}" -output "$BIN/Masthead"
  lipo -create "${HOOK_SLICES[@]}" -output "$BIN/notch-hook"
else
  swift build "${BUILD_ARGS[@]}" --product Masthead
  swift build "${BUILD_ARGS[@]}" --product notch-hook
  BIN="$(swift build "${BUILD_ARGS[@]}" --show-bin-path)"
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN/Masthead" "$APP/Contents/MacOS/Masthead"
cp "$BIN/notch-hook" "$APP/Contents/MacOS/notch-hook"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>dev.masthead.app</string>
  <key>CFBundleName</key><string>Masthead</string>
  <key>CFBundleDisplayName</key><string>Masthead</string>
  <key>CFBundleExecutable</key><string>Masthead</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.0.1</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSRemindersFullAccessUsageDescription</key><string>Masthead keeps your notch tasks in a Reminders list called Masthead, so they reach your iPhone too.</string>
  <key>NSRemindersUsageDescription</key><string>Masthead keeps your notch tasks in a Reminders list called Masthead, so they reach your iPhone too.</string>
  <key>NSCalendarsFullAccessUsageDescription</key><string>Masthead shows today's meetings in the notch, with a join button and a heads-up a minute before. It only reads your calendars.</string>
  <key>NSCalendarsUsageDescription</key><string>Masthead shows today's meetings in the notch, with a join button and a heads-up a minute before. It only reads your calendars.</string>
  <key>NSAppleEventsUsageDescription</key><string>Masthead switches to the terminal tab a coding agent runs in when you click a session, and plays, pauses and skips in Spotify or Music when you ask it to.</string>
</dict>
</plist>
PLIST

# The version lives in one place: the VERSION file.
VERSION="$(tr -d '[:space:]' < VERSION)"
plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$VERSION" "$APP/Contents/Info.plist"

# Sign with the local certificate when it exists, so macOS keeps the app's permissions across rebuilds.
# Without it the build is signed ad hoc and macOS asks for every permission again after each rebuild.
# A certificate made while the app was called Crowsnest still counts.
SIGN_AS="-"
for NAME in "${MASTHEAD_SIGN_IDENTITY:-Masthead Local Signing}" "Crowsnest Local Signing"; do
  if security find-identity -p codesigning | grep -q "\"$NAME\""; then SIGN_AS="$NAME"; break; fi
done
codesign --force --sign "$SIGN_AS" "$APP/Contents/MacOS/notch-hook"
codesign --force --sign "$SIGN_AS" "$APP"
echo "Built $PWD/$APP"
