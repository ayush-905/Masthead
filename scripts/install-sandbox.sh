#!/bin/bash
# Makes a throwaway folder whose Claude Code sessions send permission requests to Masthead.
# Only sessions started inside that folder use the hook; ~/.claude/settings.json is not touched.
# Usage: scripts/install-sandbox.sh [folder]   (default ~/masthead-sandbox)
set -euo pipefail
cd "$(dirname "$0")/.."

SANDBOX="${1:-$HOME/masthead-sandbox}"
HOOK="$PWD/build/Masthead.app/Contents/MacOS/notch-hook"
[ -x "$HOOK" ] || { echo "Run scripts/bundle.sh first" >&2; exit 1; }

mkdir -p "$SANDBOX/.claude"
cd "$SANDBOX"
[ -d .git ] || git init -q
[ -f README.md ] || printf '# Masthead sandbox\n\nClaude Code sessions started here ask the Masthead notch before running tools.\n' > README.md

# The same installer the Setup window uses, aimed at this folder's own settings file.
rm -f .claude/settings.json
"$HOOK" debug-install-settings "$SANDBOX/.claude/settings.json"
echo "Sandbox ready: $SANDBOX"
echo "Try it: cd \"$SANDBOX\" && claude"
