#!/bin/bash
# Restarts Masthead from build/, logging to build/masthead.log.
set -euo pipefail
cd "$(dirname "$0")/.."
pkill -x Masthead 2>/dev/null && sleep 0.5 || true
: > build/masthead.log
open -n build/Masthead.app --stdout "$PWD/build/masthead.log" --stderr "$PWD/build/masthead.log"
HOOK="build/Masthead.app/Contents/MacOS/notch-hook"
for _ in $(seq 1 50); do
  "$HOOK" status >/dev/null 2>&1 && { echo "Masthead is running; log: $PWD/build/masthead.log"; exit 0; }
  sleep 0.1
done
echo "Masthead did not start; see build/masthead.log" >&2
exit 1
