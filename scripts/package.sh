#!/bin/bash
# Packs Masthead for a release, in build/dist:
#   Masthead-<version>.dmg   the app and a link to Applications, to drag across
#   Masthead-<version>.zip   a folder with
#       Masthead.app    the app you run (never the copy with test hooks), for Apple silicon and Intel Macs
#       install.sh      copies it to /Applications and clears the "downloaded" flag
#       INSTALL.txt     what it is, how to install, what it does on the Mac, how to remove it
#       mods/           the optional usage mod
# The version comes from the VERSION file.
#
# The app is signed the way scripts/bundle.sh signs it: with the local certificate, or ad hoc. It is NOT notarised
# by Apple, so macOS won't open a downloaded copy until the person chooses "Open Anyway" in System Settings, or
# install.sh has cleared the flag; the README and INSTALL.txt say so. Notarising needs a Developer ID certificate.
set -euo pipefail
cd "$(dirname "$0")/.."

DIST="build/dist"
STAGE="$DIST/Masthead"
rm -rf "$DIST"
mkdir -p "$STAGE"

MASTHEAD_APP="$STAGE/Masthead.app" MASTHEAD_ARCHS="arm64 x86_64" scripts/bundle.sh release

VERSION="$(plutil -extract CFBundleShortVersionString raw "$STAGE/Masthead.app/Contents/Info.plist")"
DAY="$(date +%Y-%m-%d)"
sed -e "s/@VERSION@/$VERSION/g" -e "s/@DATE@/$DAY/g" scripts/package/INSTALL.txt > "$STAGE/INSTALL.txt"
cp scripts/package/install.sh "$STAGE/install.sh"
chmod +x "$STAGE/install.sh"

# The usage mod without its tests.
mkdir -p "$STAGE/mods/masthead-usage/hooks"
cp -R mods/.claude-plugin "$STAGE/mods/"
cp -R mods/masthead-usage/.claude-plugin "$STAGE/mods/masthead-usage/"
cp mods/masthead-usage/hooks/hooks.json mods/masthead-usage/hooks/register.ts "$STAGE/mods/masthead-usage/hooks/"

# Nothing of this Mac travels along, and the signature must still hold.
find "$STAGE" -name .DS_Store -delete
xattr -cr "$STAGE"
codesign --verify --deep --strict "$STAGE/Masthead.app"

ZIP="$DIST/Masthead-$VERSION.zip"
ditto -c -k --norsrc --keepParent "$STAGE" "$ZIP"

# The disk image: the same app beside a link to Applications.
IMAGE_STAGE="$DIST/image"
mkdir -p "$IMAGE_STAGE"
ditto "$STAGE/Masthead.app" "$IMAGE_STAGE/Masthead.app"
ln -s /Applications "$IMAGE_STAGE/Applications"
DMG="$DIST/Masthead-$VERSION.dmg"
hdiutil create -quiet -volname "Masthead $VERSION" -srcfolder "$IMAGE_STAGE" -ov -format UDZO "$DMG"
rm -rf "$IMAGE_STAGE"

for FILE in "$DMG" "$ZIP"; do
  echo "Packed $PWD/$FILE ($(du -h "$FILE" | cut -f1 | tr -d ' '))  sha256 $(shasum -a 256 "$FILE" | cut -d' ' -f1)"
done
