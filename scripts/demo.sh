#!/bin/bash
# A two-minute tour of Masthead's cards and alerts, on a separate copy of the app: its own socket, activity log and
# settings, so nothing here reaches your real log, wrap-up or Codex rules. Your running Masthead is paused during
# the demo and started again at the end. You answer the cards yourself; answers only go back to this script.
# The separate copy is the build with test hooks: run scripts/bundle.sh test first.
#
#   scripts/demo.sh             the tour, waiting for your clicks
#   DEMO_AUTO=1 scripts/demo.sh answers every card itself after a moment (used to check the script)
#   DEMO_HEADLESS=1             with DEMO_AUTO: no panels, and the running Masthead is left alone
set -uo pipefail
cd "$(dirname "$0")/.."

APP="build/test/Masthead.app"
HOOK="$PWD/$APP/Contents/MacOS/notch-hook"
[ -x "$HOOK" ] || { echo "Run scripts/bundle.sh test first" >&2; exit 1; }
OUT="$(mktemp -d)"
export MASTHEAD_SOCKET="$OUT/demo.sock"
AUTO="${DEMO_AUTO:-}"
HEADLESS="${DEMO_HEADLESS:-}"
WAIT=120
DEMO_PID=""

say() { printf '\n\033[1m%s\033[0m\n' "$1"; }
finish() {
  [ -n "$DEMO_PID" ] && kill "$DEMO_PID" 2>/dev/null
  rm -rf "$OUT"
  if [ -z "$HEADLESS" ]; then
    unset MASTHEAD_SOCKET
    scripts/run.sh >/dev/null && echo "Your Masthead is running again."
  fi
}
trap finish EXIT

if [ -z "$HEADLESS" ]; then
  REAL=$(env -u MASTHEAD_SOCKET "$HOOK" status 2>/dev/null | sed -n 's/^pending=//p')
  if [ -n "$REAL" ] && [ "$REAL" != "0" ]; then echo "Masthead has a request waiting; answer it first."; exit 1; fi
  pkill -x Masthead 2>/dev/null; sleep 0.5
fi
PANELS=(--env MASTHEAD_TEST_PANELS=1)
[ -n "$HEADLESS" ] && PANELS=()
open -n "$APP" --env "MASTHEAD_SOCKET=$MASTHEAD_SOCKET" --env "MASTHEAD_ACTIVITY_PATH=$OUT/demo.sqlite" \
  --env MASTHEAD_TEST_MODE=1 ${PANELS[@]+"${PANELS[@]}"} --stdout "$OUT/app.log" --stderr "$OUT/app.log"
for _ in $(seq 1 50); do "$HOOK" status >/dev/null 2>&1 && break; sleep 0.1; done
DEMO_PID=$("$HOOK" status | sed -n 's/^pid=//p')
[ -n "$DEMO_PID" ] || { echo "The demo copy didn't start."; exit 1; }

INIT='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"demo","version":"1"}}}'
claude_event() { printf '{"session_id":"%s","hook_event_name":"%s","cwd":"%s"%s}' "$1" "$2" "$3" "${4:-}" | env -u __CFBundleIdentifier "$HOOK" claude-event; }
codex_event() { printf '{"session_id":"%s","hook_event_name":"%s","cwd":"%s"%s}' "$1" "$2" "$3" "${4:-}" | env -u __CFBundleIdentifier "$HOOK" codex-event; }
tool() { printf '%s\n%s\n' "$INIT" "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"$1\",\"arguments\":$2}}" | "$HOOK" mcp >/dev/null; }
auto() { [ -n "$AUTO" ] && { sleep 2; "$HOOK" debug-answer "$@" >/dev/null; }; }

say "1/6  Sessions: hover over the notch (or press ⌃⌥N) to see them. Opening it for you for a few seconds."
claude_event demo-api UserPromptSubmit /Users/you/code/api-service ',"prompt":"Add pagination to the employees endpoint"'
tool notch_progress '{"message":"Running 214 tests","title":"Tests","percent":35}'
codex_event demo-web UserPromptSubmit /Users/you/code/web-app ',"prompt":"Fix the header on mobile"'
claude_event demo-docs SessionStart /Users/you/code/docs
printf '{"session_id":"demo-docs","cwd":"/Users/you/code/docs","model":{"display_name":"Opus"},"cost":{"total_cost_usd":2.84},"rate_limits":{"five_hour":{"used_percentage":46,"resets_at":%s},"seven_day":{"used_percentage":28,"resets_at":%s}}}' \
  $(( $(date +%s) + 7200 )) $(( $(date +%s) + 400000 )) | "$HOOK" statusline >/dev/null
claude_event demo-docs Stop /Users/you/code/docs ',"last_assistant_message":"Updated the API guide and fixed 3 broken links."'
"$HOOK" debug-expand on >/dev/null; sleep 3
tool notch_progress '{"message":"Running 214 tests","title":"Tests","percent":70}'
sleep 4; "$HOOK" debug-expand off >/dev/null; sleep 1

say "2/6  An agent asks you a question (notch_ask). Click an answer, or press ⌃⌥N then 1, 2 or 3."
( printf '%s\n%s\n' "$INIT" '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"notch_ask","arguments":{"question":"The cache can live in Postgres or Redis. Which should I use?","options":["Postgres: one less service to run","Redis: faster, but another dependency","Ask me later"],"detail":"Both pass the tests; Redis is about 3x faster on the hot path.","timeout_seconds":120}}}'; sleep $WAIT ) \
  | "$HOOK" mcp > "$OUT/ask" & ASK=$!
auto 1
for _ in $(seq 1 $(( WAIT * 10 ))); do grep -q '"id":2' "$OUT/ask" 2>/dev/null && break; sleep 0.1; done
python3 -c 'import sys,json
for l in open(sys.argv[1]):
    m=json.loads(l)
    if m.get("id")==2: print("   The agent got:", m["result"]["content"][0]["text"])' "$OUT/ask"
pkill -P $ASK 2>/dev/null; kill $ASK 2>/dev/null

say "3/6  A plan to approve. Approve it, or type a note and Send back: Claude gets your note."
printf '%s' '{"session_id":"demo-api","cwd":"/Users/you/code/api-service","tool_name":"ExitPlanMode","tool_input":{"plan":"## Add pagination to the employees endpoint\n\n1. Add `page` and `size` query params (defaults **1** and **50**)\n2. Pass limit and offset through to the repository\n3. Return `total` alongside the rows\n4. Add tests for page 0, a huge size and the last page"}}' \
  | "$HOOK" claude-permission --timeout $WAIT > "$OUT/plan" & PLAN=$!
auto deny-notes "Also cap size at 200"
wait $PLAN
python3 -c 'import sys,json
t=open(sys.argv[1]).read().strip()
if not t: print("   No answer in time; Claude Code would ask in its own window.")
else:
    d=json.loads(t)["hookSpecificOutput"]["decision"]
    print("   Claude gets:", "approved" if d["behavior"]=="allow" else d.get("message"))' "$OUT/plan"

say "4/6  A risky command from Codex. Allow asks for Touch ID (or your password); Deny never does."
printf '%s' '{"session_id":"demo-web","cwd":"/Users/you/code/web-app","turn_id":"t1","tool_name":"Bash","tool_input":{"command":"git push --force origin main","description":null}}' \
  | "$HOOK" codex-permission --timeout $WAIT > "$OUT/risky" & RISKY=$!
auto deny
wait $RISKY
python3 -c 'import sys,json
t=open(sys.argv[1]).read().strip()
print("   Codex gets:", json.loads(t)["hookSpecificOutput"]["decision"]["behavior"] if t else "no answer, so Codex asks in its own window")' "$OUT/risky"

say "5/6  An agent stuck on the same failure, then a note from an agent."
for _ in 1 2 3; do codex_event demo-web PostToolUse /Users/you/code/web-app ',"tool_name":"Bash","tool_input":{"command":"npm run build"},"tool_response":{"exit_code":2,"stderr":"TS2345: Argument of type string is not assignable"}}'; done
sleep 5
tool notch_notify '{"message":"Staging deploy finished; smoke tests are green.","title":"Deploy","level":"success"}'
sleep 5

say "6/6  Usage bars and cost: open the notch again. In a terminal session these come from Claude Code's status line."
"$HOOK" debug-expand on >/dev/null; sleep 6; "$HOOK" debug-expand off >/dev/null
echo; echo "That's the tour. Settings, Setup and Today's Wrap-up are in the menu bar icon (binoculars)."
