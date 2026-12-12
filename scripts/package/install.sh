#!/bin/bash
# Installs Masthead. Run it from Terminal:
#
#   bash install.sh                     into /Applications (or ~/Applications when that can't be written)
#   bash install.sh --to FOLDER         into another folder
#   bash install.sh --no-start          copy only: leaves a running Masthead alone and doesn't open the new one
#
# What it does, and nothing else:
#   1. quits a running Masthead, so the copy can be replaced
#   2. copies the Masthead.app next to this script into the folder, replacing an older Masthead.app there
#   3. clears the "downloaded" flag on that copy. Masthead is not notarised by Apple, so macOS would
#      otherwise refuse to open it
#   4. opens it
# It changes no settings: the hooks are added later, by you, from the app's Setup window.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SOURCE="$HERE/Masthead.app"
FOLDER=""
START=1
while [ $# -gt 0 ]; do
  case "$1" in
    --to) [ $# -ge 2 ] || { echo "--to needs a folder" >&2; exit 2; }; FOLDER="$2"; shift 2 ;;
    --no-start) START=0; shift ;;
    *) echo "usage: bash install.sh [--to FOLDER] [--no-start]" >&2; exit 2 ;;
  esac
done

[ -d "$SOURCE" ] || { echo "Masthead.app should be next to this script (unzip the whole folder first)." >&2; exit 1; }
MAJOR="$(sw_vers -productVersion | cut -d. -f1)"
[ "$MAJOR" -ge 14 ] || { echo "Masthead needs macOS 14 or later; this Mac has $(sw_vers -productVersion)." >&2; exit 1; }

if [ -z "$FOLDER" ]; then
  FOLDER="/Applications"
  [ -w "$FOLDER" ] || FOLDER="$HOME/Applications"
fi
mkdir -p "$FOLDER"
DEST="$FOLDER/Masthead.app"

if [ "$START" = 1 ]; then pkill -x Masthead 2>/dev/null && sleep 1 || true; fi
rm -rf "$DEST"
ditto "$SOURCE" "$DEST"
xattr -dr com.apple.quarantine "$DEST" 2>/dev/null || true

echo "Installed: $DEST"
if [ "$START" = 1 ]; then
  open "$DEST"
  echo "Masthead is starting: look for the binoculars in the menu bar, then choose Set Up Claude Code…"
fi
