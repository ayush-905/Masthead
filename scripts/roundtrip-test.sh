#!/bin/bash
# End-to-end test of hook -> app -> hook with made-up requests and events (no agent involved).
#
# It starts a separate test copy of Masthead (MASTHEAD_TEST_MODE=1: no panels, menu icon, shortcut or sounds)
# on its own socket and with its own activity log, and stops it at the end. Your running Masthead, and the real
# Claude Code sessions that report to it, are never touched: the debug-* commands here can only reach the test
# copy's made-up requests, and the real app refuses them anyway.
#
# The test copy is the build with test hooks, build/test/Masthead.app: run scripts/bundle.sh test first. The app
# you run (scripts/bundle.sh) has no test mode at all.
set -uo pipefail
cd "$(dirname "$0")/.."

APP="build/test/Masthead.app"
HOOK="$APP/Contents/MacOS/notch-hook"
[ -x "$HOOK" ] || { echo "Run scripts/bundle.sh test first" >&2; exit 1; }
OUT="$(mktemp -d)"
# Every notch-hook call below talks to the test copy's socket only.
export MASTHEAD_SOCKET="$OUT/t.sock"
# Run from inside a Claude desktop session, every hook would carry that session's id; the desktop checks set their own.
unset CLAUDE_CODE_HOST_SESSION_ID
TEST_PID=""
FAILED=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; FAILED=1; }
expect() { # name, actual, expected
  [ "$2" = "$3" ] && pass "$1" || fail "$1: got '$2', expected '$3'"
}

# The test copy's private clipboard is freed before it is stopped, so no test strings linger until logout.
trap '"$HOOK" debug-clipboard release >/dev/null 2>&1; [ -n "$TEST_PID" ] && kill "$TEST_PID" 2>/dev/null; rm -rf "$OUT"' EXIT

bash_payload() { # $1 = command text
  printf '{"session_id":"rt-%s","cwd":"/tmp/masthead-roundtrip","permission_mode":"default","hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"%s","description":"Made-up request from the round-trip test"}}' "$RANDOM" "$1"
}
event() { # session, event name, extra JSON fields
  # No app identity: alerts are skipped for a session whose app is in front, and this shell's app may be.
  printf '{"session_id":"%s","hook_event_name":"%s","cwd":"/tmp/rt-project"%s}' "$1" "$2" "${3:-}" \
    | env -u __CFBundleIdentifier -u TERM_PROGRAM "$HOOK" claude-event
}
status() { "$HOOK" status 2>/dev/null; }
pending() { status | sed -n 's/^pending=//p'; }
wait_pending() { for _ in $(seq 1 50); do [ "$(pending)" = "$1" ] && return 0; sleep 0.1; done; return 1; }
session_line() { status | grep "^session $1 " ; }

ALLOW='{"hookSpecificOutput":{"decision":{"behavior":"allow"},"hookEventName":"PermissionRequest"}}'
DENY='{"hookSpecificOutput":{"decision":{"behavior":"deny","message":"The user denied this from the Masthead notch."},"hookEventName":"PermissionRequest"}}'

# 1. App not running (nothing listens on the test socket yet): every hook is silent, exits 0 and returns at once.
START=$(date +%s)
RESULT=$(bash_payload "echo app-off" | "$HOOK" claude-permission); CODE=$?
[ -z "$RESULT" ] && [ $CODE -eq 0 ] && [ $(( $(date +%s) - START )) -le 1 ] && pass "app off: permission falls back silently" || fail "app off: got '$RESULT' exit $CODE"
RESULT=$(event s0 Stop); CODE=$?
[ -z "$RESULT" ] && [ $CODE -eq 0 ] && pass "app off: event hook is silent" || fail "app off event: '$RESULT' exit $CODE"

# A made-up GitHub answer for the pull request page: the test copy reads it instead of calling GitHub.
gh_answer() { # a (first look) or b (checks failed, approved, a new review request)
  python3 - "$OUT/gh.json" "$1" <<'PY'
import json, sys
def pr(n, checks, review, comments=0):
    commit = {"statusCheckRollup": {"state": checks}} if checks else {}
    node = {"number": n, "title": "PR %d" % n, "url": "https://github.com/acme/app/pull/%d" % n, "isDraft": False,
            "updatedAt": "2026-12-05T09:00:00Z", "repository": {"nameWithOwner": "acme/app"},
            "comments": {"totalCount": comments}, "reviewThreads": {"totalCount": 0}, "commits": {"nodes": [{"commit": commit}]}}
    if review: node["reviewDecision"] = review
    return node
first = sys.argv[2] == "a"
mine = [pr(1, "PENDING", "REVIEW_REQUIRED"), pr(2, "SUCCESS", None)] if first else [pr(1, "FAILURE", "REVIEW_REQUIRED"), pr(2, "SUCCESS", "APPROVED")]
review = [pr(7, None, None)] + ([] if first else [pr(8, None, None)])
errors = [{"type": "FORBIDDEN", "path": ["o1"], "extensions": {"ip_allow_list_failure": True}, "message": "IP allow list"}]
json.dump({"data": {"mine": {"nodes": mine}, "review": {"nodes": review}, "o0": {"login": "acme"}, "o1": None}, "errors": errors}, open(sys.argv[1], "w"))
PY
}
gh_answer a

# The test copy: own socket, throwaway activity log, its own screenshot folder, nothing on screen.
mkdir -p "$OUT/shots"
open -n "$APP" --env "MASTHEAD_SOCKET=$MASTHEAD_SOCKET" --env "MASTHEAD_ACTIVITY_PATH=$OUT/activity.sqlite" \
  --env "MASTHEAD_CLAUDE_SESSIONS=$OUT/desktop" --env "MASTHEAD_SCREENSHOTS=$OUT/shots" \
  --env "MASTHEAD_TASKS_FILE=$OUT/tasks.json" --env "MASTHEAD_NOTES_FILE=$OUT/notes.txt" \
  --env "MASTHEAD_PASTEBOARD=dev.masthead.test.rt-$$" \
  --env "MASTHEAD_GH_FIXTURE=$OUT/gh.json" --env "MASTHEAD_GH_ORGS=acme,blocked-org" --env MASTHEAD_TEST_MODE=1 --stdout "$OUT/app.log" --stderr "$OUT/app.log"
for _ in $(seq 1 50); do status >/dev/null && break; sleep 0.1; done
TEST_PID=$(status | sed -n 's/^pid=//p')
[ "$(status | sed -n 's/^testMode=//p')" = "true" ] || { echo "FAIL test copy did not start"; exit 1; }

# 2. Allow, deny, timeout, killed, queue (as in the spike).
bash_payload "echo allow-me" | "$HOOK" claude-permission > "$OUT/allow" & PID=$!
wait_pending 1 && pass "allow: card is waiting" || fail "allow: card never appeared"
"$HOOK" debug-answer allow >/dev/null; wait $PID
expect "allow: hook printed allow" "$(cat "$OUT/allow")" "$ALLOW"

bash_payload "rm -rf build" | "$HOOK" claude-permission > "$OUT/deny" & PID=$!
wait_pending 1
CARD=$(status | grep '^card ')
[[ "$CARD" == *"risk=high reason=Deletes files recursively"* ]] && pass "risk: rm -rf is labelled risky" || fail "risk: card was '$CARD'"
"$HOOK" debug-answer deny >/dev/null; wait $PID
expect "deny: hook printed deny with message" "$(cat "$OUT/deny")" "$DENY"

bash_payload "echo nobody-answers" | "$HOOK" claude-permission --timeout 2 > "$OUT/timeout" & PID=$!
wait_pending 1; wait $PID; CODE=$?
[ -z "$(cat "$OUT/timeout")" ] && [ $CODE -eq 0 ] && pass "timeout: no output, exit 0" || fail "timeout: '$(cat "$OUT/timeout")' exit $CODE"
wait_pending 0 && pass "timeout: card removed" || fail "timeout: card stayed"

bash_payload "echo killed" | "$HOOK" claude-permission > /dev/null & PID=$!
wait_pending 1; kill -9 $PID; wait $PID 2>/dev/null
wait_pending 0 && pass "killed: card removed" || fail "killed: card stayed"

bash_payload "echo first" | "$HOOK" claude-permission > "$OUT/first" & P1=$!
wait_pending 1
bash_payload "echo second" | "$HOOK" claude-permission > "$OUT/second" & P2=$!
wait_pending 2 && pass "queue: two waiting" || fail "queue: saw $(pending)"
"$HOOK" debug-answer deny >/dev/null; wait $P1
"$HOOK" debug-answer allow >/dev/null; wait $P2
[ "$(cat "$OUT/first")" = "$DENY" ] && [ "$(cat "$OUT/second")" = "$ALLOW" ] && pass "queue: oldest first" || fail "queue: wrong order"

# 3. Always allow sends Claude Code's own suggestion back as the rule to save.
printf '%s' '{"session_id":"rt-always","cwd":"/tmp/masthead-roundtrip","tool_name":"Bash","tool_input":{"command":"git push origin main"},"permission_suggestions":[{"type":"addRules","rules":[{"toolName":"Bash","ruleContent":"git push:*"}],"behavior":"allow","destination":"localSettings"}]}' \
  | "$HOOK" claude-permission > "$OUT/always" & PID=$!
wait_pending 1
[[ "$(status | grep '^card ')" == *"always=allow Bash(git push:*) in this project (just you)"* ]] && pass "always: card shows the rule" || fail "always: card '$(status | grep '^card ')'"
"$HOOK" debug-answer always >/dev/null; wait $PID
expect "always: hook printed allow with the rule" "$(cat "$OUT/always")" \
  '{"hookSpecificOutput":{"decision":{"behavior":"allow","updatedPermissions":[{"behavior":"allow","destination":"localSettings","rules":[{"ruleContent":"git push:*","toolName":"Bash"}],"type":"addRules"}]},"hookEventName":"PermissionRequest"}}'

bash_payload "ls" | "$HOOK" claude-permission > /dev/null & PID=$!
wait_pending 1
"$HOOK" debug-answer always >/dev/null 2>&1 && fail "always: should refuse without a suggestion" || pass "always: refused when Claude Code offers no rule"
"$HOOK" debug-answer deny >/dev/null; wait $PID

# 3b. Always never saves a mode switch, folder access or a blanket rule; with only those on offer it is hidden.
printf '%s' '{"session_id":"rt-mode","cwd":"/tmp/masthead-roundtrip","tool_name":"Bash","tool_input":{"command":"touch x"},"permission_suggestions":[{"type":"addDirectories","directories":["/tmp/masthead-roundtrip"],"destination":"session"},{"type":"setMode","mode":"acceptEdits","destination":"session"}]}' \
  | "$HOOK" claude-permission > /dev/null & PID=$!
wait_pending 1
[[ "$(status | grep '^card ')" == *"always=-"* ]] && pass "always: hidden when only a mode switch is offered" || fail "always: card '$(status | grep '^card ')'"
"$HOOK" debug-answer always >/dev/null 2>&1 && fail "always: should refuse a mode switch" || pass "always: refuses to send a mode switch"
"$HOOK" debug-answer deny >/dev/null; wait $PID

printf '%s' '{"session_id":"rt-blanket","cwd":"/tmp/masthead-roundtrip","tool_name":"Bash","tool_input":{"command":"make"},"permission_suggestions":[{"type":"addRules","rules":[{"toolName":"Bash"}],"behavior":"allow","destination":"userSettings"}]}' \
  | "$HOOK" claude-permission > /dev/null & PID=$!
wait_pending 1
[[ "$(status | grep '^card ')" == *"always=-"* ]] && pass "always: hidden for a rule that allows every Bash command" || fail "always: card '$(status | grep '^card ')'"
"$HOOK" debug-answer deny >/dev/null; wait $PID

printf '%s' '{"session_id":"rt-mixed","cwd":"/tmp/masthead-roundtrip","tool_name":"Bash","tool_input":{"command":"git push"},"permission_suggestions":[{"type":"addRules","rules":[{"toolName":"Bash","ruleContent":"git push:*"}],"behavior":"allow","destination":"localSettings"},{"type":"setMode","mode":"acceptEdits","destination":"session"}]}' \
  | "$HOOK" claude-permission > "$OUT/mixed" & PID=$!
wait_pending 1
"$HOOK" debug-answer always >/dev/null; wait $PID
expect "always: sends the rule but drops the mode switch" "$(cat "$OUT/mixed")" \
  '{"hookSpecificOutput":{"decision":{"behavior":"allow","updatedPermissions":[{"behavior":"allow","destination":"localSettings","rules":[{"ruleContent":"git push:*","toolName":"Bash"}],"type":"addRules"}]},"hookEventName":"PermissionRequest"}}'

# 4. A Write over an existing file shows a diff against it.
printf 'one\ntwo\nthree\n' > "$OUT/existing.txt"
printf '{"session_id":"rt-write","cwd":"%s","tool_name":"Write","tool_input":{"file_path":"%s/existing.txt","content":"one\\n2\\nthree\\n"}}' "$OUT" "$OUT" \
  | "$HOOK" claude-permission > /dev/null & PID=$!
wait_pending 1
[[ "$(status | grep '^card ')" == *"diff=4"* ]] && pass "diff: Write shows 4 diff lines" || fail "diff: card '$(status | grep '^card ')'"
"$HOOK" debug-answer deny >/dev/null; wait $PID

# 5. Session events move a session through its states, in order.
event rt-s1 SessionStart ',"source":"startup"'
[[ "$(session_line rt-s1)" == *"rt-project Ready"* ]] && pass "events: SessionStart adds the session" || fail "events: '$(session_line rt-s1)'"
event rt-s1 UserPromptSubmit ',"prompt":"fix the flaky test"'
[[ "$(session_line rt-s1)" == *"Working agent=claude last=› fix the flaky test"* ]] && pass "events: prompt marks it working" || fail "events: '$(session_line rt-s1)'"
event rt-s1 Stop ',"last_assistant_message":"Fixed it; all 42 tests pass.\nDetails follow."'
[[ "$(session_line rt-s1)" == *"Finished agent=claude last=Fixed it; all 42 tests pass."* ]] && pass "events: Stop marks it finished" || fail "events: '$(session_line rt-s1)'"
[[ "$(status | grep '^toast ')" == *"finished Finished · rt-project"* ]] && pass "events: finished alert shown" || fail "events: toast '$(status | grep '^toast ')'"
event rt-s1 Notification ',"notification_type":"idle_prompt","message":"Claude is waiting for your input"'
[[ "$(session_line rt-s1)" == *"Waiting for you"* ]] && pass "events: idle prompt marks it waiting" || fail "events: '$(session_line rt-s1)'"
event rt-s1 StopFailure ',"error":"rate_limit"'
[[ "$(session_line rt-s1)" == *"Failed agent=claude last=rate_limit"* ]] && pass "events: StopFailure marks it failed" || fail "events: '$(session_line rt-s1)'"
event rt-s1 SessionEnd ',"reason":"prompt_input_exit"'
[ -z "$(session_line rt-s1)" ] && pass "events: SessionEnd removes it" || fail "events: still there '$(session_line rt-s1)'"
RESULT=$(event rt-s2 UserPromptSubmit ',"prompt":"hello"')
[ -z "$RESULT" ] && pass "events: hook prints nothing (Claude Code would add it to the chat)" || fail "events: printed '$RESULT'"
event rt-s2 SessionEnd

# 6. Status line: usage reaches the app; ours prints a short line, or the wrapped command's output.
RESET=$(( $(date +%s) + 7200 ))
LINE=$(printf '{"session_id":"rt-s3","rate_limits":{"five_hour":{"used_percentage":42,"resets_at":%s},"seven_day":{"used_percentage":12.4,"resets_at":%s}}}' $RESET $RESET | "$HOOK" statusline)
[[ "$LINE" == "5h 42% · resets "*" · 7d 12%" ]] && pass "status line: prints usage" || fail "status line: '$LINE'"
sleep 0.2
[[ "$(status | grep '^usage ')" == "usage 5h=42.0 7d=12.4" ]] && pass "status line: usage reached the app" || fail "status line: '$(status | grep '^usage ')'"
WRAPPED=$(printf 'cat >/dev/null; echo wrapped-ok' | base64)
LINE=$(echo '{"session_id":"rt-s3"}' | "$HOOK" statusline --then-b64 "$WRAPPED")
expect "status line: runs the wrapped status line" "$LINE" "wrapped-ok"
UNIQUE=$(( $(date +%s) + 3600 + RANDOM ))
printf '{"session_id":"rt-s3","rate_limits":{"five_hour":{"used_percentage":93,"resets_at":%s}}}' $UNIQUE | "$HOOK" statusline >/dev/null
sleep 0.2
[[ "$(status | grep '^toast ')" == "toast limit 5-hour usage at 93%" ]] && pass "status line: 90% warning" || fail "status line: toast '$(status | grep '^toast ')'"

# 9. MCP tools through the real MCP server process (notch-hook mcp), as an agent would call them.
INIT='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"roundtrip","version":"1"}}}'
mcp_call() { # tool name, arguments JSON; prints the tool's reply text
  printf '%s\n%s\n' "$INIT" "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"$1\",\"arguments\":$2}}" \
    | "$HOOK" mcp | python3 -c 'import sys,json
for l in sys.stdin:
    m=json.loads(l)
    if m.get("id")==2: print(m["result"]["content"][0]["text"])'
}
expect "mcp: progress acknowledged" "$(mcp_call notch_progress '{"message":"Running the test suite","percent":40}')" "Shown in the notch."
[[ "$(status | grep '^session mcp-')" == *"progress=40%:Running the test suite"* ]] && pass "mcp: progress shows on a session" || fail "mcp: '$(status | grep '^session mcp-')'"
expect "mcp: notify acknowledged" "$(mcp_call notch_notify '{"message":"Build finished","level":"success"}')" "Shown in the notch."
[[ "$(status | grep '^toast ')" == *"success"* ]] && pass "mcp: note shown as a success alert" || fail "mcp: toast '$(status | grep '^toast ')'"
[[ "$(mcp_call notch_ask '{"question":"Pick","options":["only"]}')" == "notch_ask needs 2 to 6 options"* ]] && pass "mcp: bad arguments explained" || fail "mcp: bad arguments"

( printf '%s\n%s\n' "$INIT" '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"notch_ask","arguments":{"question":"Which database for the cache?","options":["Postgres","SQLite","Redis"]}}}'; sleep 6 ) \
  | "$HOOK" mcp > "$OUT/ask" & ASK=$!
for _ in $(seq 1 50); do [ "$(status | sed -n 's/^questions=//p')" = "1" ] && break; sleep 0.1; done
[[ "$(status | grep '^question ')" == *"Which database for the cache? options=Postgres|SQLite|Redis"* ]] && pass "mcp: question waits in the notch" || fail "mcp: question '$(status | grep '^question ')'"
"$HOOK" debug-answer 2 >/dev/null
wait $ASK
[[ "$(cat "$OUT/ask")" == *'"text":"The user picked: SQLite"'* ]] && pass "mcp: the pick goes back to the agent" || fail "mcp: ask reply '$(cat "$OUT/ask")'"
[ "$(status | sed -n 's/^questions=//p')" = "0" ] && pass "mcp: question closed" || fail "mcp: question stayed"

( printf '%s\n%s\n' "$INIT" '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"notch_ask","arguments":{"question":"Abandoned?","options":["Yes","No"]}}}'; sleep 30 ) \
  | "$HOOK" mcp > /dev/null & ASK=$!
for _ in $(seq 1 50); do [ "$(status | sed -n 's/^questions=//p')" = "1" ] && break; sleep 0.1; done
pkill -P $ASK 2>/dev/null; kill $ASK 2>/dev/null; pkill -f "notch-hook mcp" -P $$ 2>/dev/null
for _ in $(seq 1 50); do [ "$(status | sed -n 's/^questions=//p')" = "0" ] && break; sleep 0.1; done
[ "$(status | sed -n 's/^questions=//p')" = "0" ] && pass "mcp: question removed when the agent goes away" || fail "mcp: question stayed after the agent left"

# 10. Codex: same answer format, its own Always list, and failures seen through PostToolUse.
codex_payload() { # session, command
  printf '{"session_id":"%s","turn_id":"t1","cwd":"/tmp/codex-proj","hook_event_name":"PermissionRequest","model":"gpt-5-codex","tool_name":"Bash","tool_input":{"command":"%s","description":null}}' "$1" "$2"
}
codex_payload cx1 "npm test -- --watch=false" | "$HOOK" codex-permission > "$OUT/cx-always" & PID=$!
wait_pending 1
[[ "$(status | grep '^card ')" == "card codex Bash"*"always=allow Bash(npm test …) for Codex (kept by Masthead)"* ]] && pass "codex: card offers a Masthead-kept rule" || fail "codex: card '$(status | grep '^card ')'"
"$HOOK" debug-answer always >/dev/null; wait $PID
expect "codex: always answers a plain allow (Codex can't save rules)" "$(cat "$OUT/cx-always")" "$ALLOW"
[[ "$(status | grep '^codexRules=')" == "codexRules=Bash(npm test …)" ]] && pass "codex: rule kept" || fail "codex: rules '$(status | grep '^codexRules=')'"
RESULT=$(codex_payload cx1 "npm test -- --ci" | "$HOOK" codex-permission)
expect "codex: matching request allowed by the rule, no card" "$RESULT" "$ALLOW"
codex_payload cx1 "npm test && rm -rf dist" | "$HOOK" codex-permission > "$OUT/cx-chain" & PID=$!
wait_pending 1 && pass "codex: a chained command still asks" || fail "codex: chained command was auto-allowed"
"$HOOK" debug-answer deny >/dev/null; wait $PID

cevent() { # session, event, extra
  printf '{"session_id":"%s","hook_event_name":"%s","cwd":"/tmp/codex-proj","turn_id":"t1"%s}' "$1" "$2" "${3:-}" \
    | env -u __CFBundleIdentifier -u TERM_PROGRAM "$HOOK" codex-event
}
cevent cx2 SessionStart ',"source":"startup"'
cevent cx2 UserPromptSubmit ',"prompt":"make the build pass"'
[[ "$(session_line cx2)" == *"Working agent=codex"* ]] && pass "codex: session shows as Codex" || fail "codex: '$(session_line cx2)'"
[[ "$(status | grep '^awake=')" == *"activeWork=true"* ]] && pass "keep awake: working session counts as active work" || fail "keep awake: '$(status | grep '^awake=')'"
for _ in 1 2 3; do cevent cx2 PostToolUse ',"tool_name":"Bash","tool_input":{"command":"npm run build"},"tool_response":{"exit_code":2,"stderr":"Type error in app.ts"}'; done
[[ "$(status | grep '^toast ')" == *"stuck Stuck? · codex-proj"* ]] && pass "codex: stuck alert after three identical failures" || fail "codex: toast '$(status | grep '^toast ')'"
[[ "$(session_line cx2)" == *"fails=3"* ]] && pass "codex: failures counted" || fail "codex: '$(session_line cx2)'"

for _ in 1 2 3; do event rt-st PostToolUseFailure ',"tool_name":"Bash","tool_input":{"command":"pytest"},"error":"2 failed"'; done
[[ "$(status | grep '^toast ')" == *"stuck Stuck? · rt-project"* ]] && pass "claude: stuck alert after three identical failures" || fail "claude: toast '$(status | grep '^toast ')'"

# 11. Plans: approve or send back with notes. Touch ID is flagged for risky requests.
printf '%s' '{"session_id":"rt-plan","cwd":"/tmp/masthead-roundtrip","tool_name":"ExitPlanMode","tool_input":{"plan":"## Plan\n1. Add a cache table\n2. Read through it"}}' \
  | "$HOOK" claude-permission > "$OUT/plan" & PID=$!
wait_pending 1
[[ "$(status | grep '^card ')" == *"plan=true"* ]] && pass "plan: shown as a plan card" || fail "plan: card '$(status | grep '^card ')'"
"$HOOK" debug-answer deny-notes "Use Postgres, not SQLite" >/dev/null; wait $PID
[[ "$(cat "$OUT/plan")" == *'"message":"The user sent the plan back from the Masthead notch with these notes: Use Postgres, not SQLite"'* ]] && pass "plan: notes go back to Claude" || fail "plan: '$(cat "$OUT/plan")'"
bash_payload "rm -rf /tmp/masthead-roundtrip/cache" | "$HOOK" claude-permission > /dev/null & PID=$!
wait_pending 1
[[ "$(status | grep '^card ')" == *"touchid=true"* ]] && pass "touch id: required for a risky request" || fail "touch id: card '$(status | grep '^card ')'"
"$HOOK" debug-answer deny >/dev/null; wait $PID

# 11b. A request the folded card shows only part of: the first Allow unfolds it, and only a later one answers.
bash_payload 'echo ok\n\n\n\n\n\n\necho the-tail-the-card-cuts' | "$HOOK" claude-permission > "$OUT/long" & PID=$!
wait_pending 1
[[ "$(status | grep '^card ')" == *"cut=true unfolded=false"* ]] && pass "hidden text: the card knows it leaves lines out" || fail "hidden text: card '$(status | grep '^card ')'"
expect "hidden text: the first Allow only unfolds the card" "$("$HOOK" debug-tasks press-allow)" "unfolded"
expect "hidden text: nothing was answered" "$(pending)" "1"
expect "hidden text: Allow right after unfolding does nothing" "$("$HOOK" debug-tasks press-allow)" "too soon"
sleep 1
expect "hidden text: Allow answers once all of it was on show" "$("$HOOK" debug-tasks press-allow)" "allowed"
wait $PID
expect "hidden text: the hook got the allow" "$(cat "$OUT/long")" "$ALLOW"
bash_payload "echo short" | "$HOOK" claude-permission > /dev/null & PID=$!
wait_pending 1
[[ "$(status | grep '^card ')" == *"cut=false"* ]] && pass "hidden text: a short command is shown whole" || fail "hidden text: card '$(status | grep '^card ')'"
"$HOOK" debug-answer deny >/dev/null; wait $PID

# 11c. Two requests: the second comes on show when the first is answered, and Allow waits a moment after that, so a
# second press meant for the first can't answer a request nobody has read.
bash_payload "echo first" | "$HOOK" claude-permission > "$OUT/q1" & P1=$!
wait_pending 1
bash_payload "echo second" | "$HOOK" claude-permission > "$OUT/q2" & P2=$!
wait_pending 2; sleep 1
expect "on show: Allow answers the request on show" "$("$HOOK" debug-tasks press-allow)" "allowed"
expect "on show: a second press does not answer the next one" "$("$HOOK" debug-tasks press-allow)" "too soon"
expect "on show: the next one still waits" "$(pending)" "1"
sleep 1
expect "on show: it is answered a moment later" "$("$HOOK" debug-tasks press-allow)" "allowed"
wait $P1 $P2
expect "on show: both hooks got their allow" "$(cat "$OUT/q1")$(cat "$OUT/q2")" "$ALLOW$ALLOW"

# 11d. Numbers far too large, and a tool call sent straight to the socket, never stop the app.
printf '{"session_id":"rt-big","cwd":"/tmp/rt-project","rate_limits":{"five_hour":{"used_percentage":1e300,"resets_at":1e300}}}' | "$HOOK" statusline >/dev/null
event rt-big PostToolUse ',"tool_name":"Bash","tool_input":{"command":"x"},"tool_response":{"exit_code":1e300}'
sleep 0.3
[ -n "$(pending)" ] && pass "numbers: the app is still running after huge numbers" || fail "numbers: the app stopped"

# 12. The day's ledger: cost, pull request and finished work, for the wrap-up.
event rt-led SessionStart
printf '{"session_id":"rt-led","cwd":"/tmp/rt-project","cost":{"total_cost_usd":1.25},"pr":{"number":42,"url":"https://github.com/acme/rt/pull/42"}}' | "$HOOK" statusline >/dev/null
event rt-led Stop ',"last_assistant_message":"Shipped the cache; all tests pass."'
sleep 0.3
TODAY=$(date +%Y-%m-%d)
expect "ledger: cost recorded" "$(sqlite3 "$OUT/activity.sqlite" "SELECT project||' '||last_cost FROM cost_by_day WHERE session='rt-led' AND day='$TODAY'")" "rt-project 1.25"
expect "ledger: pull request recorded" "$(sqlite3 "$OUT/activity.sqlite" "SELECT number||' '||url FROM pull_requests WHERE session='rt-led'")" "42 https://github.com/acme/rt/pull/42"
expect "ledger: finished work recorded" "$(sqlite3 "$OUT/activity.sqlite" "SELECT message FROM finished WHERE session='rt-led'")" "Shipped the cache; all tests pass."

# 7. Claude desktop app sessions: the title comes from the app's own file, one desktop session keeps one row when the
# app restarts Claude Code under a new id, and an id inherited by a nested agent the app doesn't list is not trusted.
mkdir -p "$OUT/desktop/account/org"
printf '{"sessionId":"local_rt1","cliSessionId":"rt-desk-2","priorCliSessionIds":["rt-desk-1"],"title":"Fix the login page"}' \
  > "$OUT/desktop/account/org/local_rt1.json"
devent() { # session, event, desktop session id
  printf '{"session_id":"%s","hook_event_name":"%s","cwd":"/tmp/rt-desktop"}' "$1" "$2" \
    | CLAUDE_CODE_HOST_SESSION_ID="$3" env -u __CFBundleIdentifier -u TERM_PROGRAM "$HOOK" claude-event
}
devent rt-desk-1 SessionStart local_rt1
expect "desktop: row named after the app's title" "$(session_line rt-desk-1 | grep -o 'title=.*')" "title=Fix the login page"
devent rt-desk-2 UserPromptSubmit local_rt1
expect "desktop: a new Claude Code id keeps one row" "$(status | grep -c 'desktop=local_rt1')" "1"
expect "desktop: the row takes the new id" "$(session_line rt-desk-2 | grep -o 'desktop=[^ ]*')" "desktop=local_rt1"
devent rt-nested SessionStart local_rt1
expect "desktop: an inherited id the app doesn't list is ignored" "$(session_line rt-nested | grep -o 'desktop=[^ ]*')" "desktop=-"

# 13. Screenshot clips: new screenshots and recordings in the watched folder reach the notch (told by macOS's own
# mark, not the name), a renamed one keeps its clip, a deleted one leaves, and a dropped file waits there too.
MARK=62706C697374303009080000000000000101000000000000000100000000000000000000000000000009
capture() { printf 'x' > "$1"; xattr -wx "com.apple.metadata:$2" "$MARK" "$1"; }
wait_for() { for _ in $(seq 1 50); do status | grep -q "$1" && return 0; sleep 0.1; done; return 1; }
clip_count() { status | grep -c '^clip '; }
expect "clips: the test copy watches its own folder" "$(status | sed -n 's/^clips=[0-9]* watching=\([^ ]*\) .*/\1/p')" "$OUT/shots"
capture "$OUT/shots/Screenshot rt.png" kMDItemIsScreenCapture
wait_for '^clip screenshot Screenshot rt.png$' && pass "clips: a new screenshot reaches the notch" || fail "clips: screenshot never arrived"
expect "clips: it pops up, ready to drag" "$(status | grep '^toast ')" "toast clip Screenshot"
printf 'x' > "$OUT/shots/Screenshot look-alike.png"
capture "$OUT/shots/Screen Recording rt.mov" kMDItemIsScreenRecording
wait_for '^clip recording Screen Recording rt.mov$' && pass "clips: a screen recording too" || fail "clips: recording never arrived"
expect "clips: a file named like a screenshot but not one is left out" "$(clip_count)" "2"
mv "$OUT/shots/Screenshot rt.png" "$OUT/shots/login bug.png"
wait_for '^clip screenshot login bug.png$' && pass "clips: a renamed screenshot keeps its clip" || fail "clips: rename lost the clip"
expect "clips: and is not announced twice" "$(clip_count)" "2"
printf 'notes' > "$OUT/notes.txt"
"$HOOK" debug-drop "$OUT/notes.txt" >/dev/null
expect "clips: a dropped file waits in the notch, first" "$(status | grep '^clip ' | head -1)" "clip file notes.txt"
rm "$OUT/shots/Screen Recording rt.mov"
for _ in $(seq 1 50); do [ "$(clip_count)" = "2" ] && break; sleep 0.1; done
expect "clips: a deleted recording leaves the notch" "$(status | grep '^clip ' | tr '\n' '|')" "clip file notes.txt|clip screenshot login bug.png|"

# 14. Claude's own questions get a question card and are answered from the notch (Allow with the answers filled in).
# A request answered in the Claude app or the terminal (its result shows up in the transcript) leaves the notch by
# itself, and so does one whose session stopped; the hook then prints nothing.
ask_payload() {
  printf '{"session_id":"rt-q1","cwd":"/tmp/rt-q","hook_event_name":"PermissionRequest","tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Which?","header":"Pick","multiSelect":true,"options":[{"label":"A","description":"first"},{"label":"B"},{"label":"C"}]},{"question":"When?","header":"Time","multiSelect":false,"options":[{"label":"Now"},{"label":"Later"}]}]}}'
}
ask_payload | "$HOOK" claude-permission > "$OUT/q1" & PID=$!
wait_pending 1
CARD=$(status | grep '^card ')
[[ "$CARD" == *"AskUserQuestion title=Answer_a_question questions=2"* ]] && pass "questions: Claude's question gets a question card" || fail "questions: card was '$CARD'"
"$HOOK" debug-answer questions "3,1|=Friday" >/dev/null; wait $PID
ANSWERS=$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1]))["hookSpecificOutput"]["decision"]; print(d["behavior"], json.dumps(d["updatedInput"]["answers"], sort_keys=True), len(d["updatedInput"]["questions"]))' "$OUT/q1" 2>&1)
expect "questions: the answers go back with Allow, as Claude's own prompt sends them" "$ANSWERS" 'allow {"When?": "Friday", "Which?": "A,C"} 2'

TRANSCRIPT="$OUT/transcript.jsonl"
INPUT='{"command":"echo answered-in-app","description":"Made-up request from the round-trip test"}'
printf '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"toolu_rt9","name":"Bash","input":%s}]}}\n' "$INPUT" > "$TRANSCRIPT"
printf '{"session_id":"rt-tr","transcript_path":"%s","cwd":"/tmp/rt-tr","hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":%s}' "$TRANSCRIPT" "$INPUT" \
  | "$HOOK" claude-permission > "$OUT/elsewhere" & PID=$!
wait_pending 1
sleep 1.2
expect "elsewhere: the card waits while nothing happens" "$(pending)" "1"
printf '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"toolu_rt9","content":"answered-in-app"}]}}\n' >> "$TRANSCRIPT"
wait_pending 0 && pass "elsewhere: answered in the app, the card leaves the notch by itself" || fail "elsewhere: the card stayed"
wait $PID; CODE=$?
[ -z "$(cat "$OUT/elsewhere")" ] && [ $CODE -eq 0 ] && pass "elsewhere: the hook prints nothing" || fail "elsewhere: '$(cat "$OUT/elsewhere")' exit $CODE"

printf '{"session_id":"rt-stop","cwd":"/tmp/rt-project","hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"echo stop"}}' \
  | "$HOOK" claude-permission > "$OUT/stopped" & PID=$!
wait_pending 1
event rt-stop Stop
wait_pending 0 && pass "elsewhere: a session that moved on takes its card along" || fail "elsewhere: card stayed after Stop"
wait $PID
expect "elsewhere: that hook prints nothing either" "$(cat "$OUT/stopped")" ""

# 15. Tasks and quick notes (a test copy keeps tasks in a file, never in Reminders): plain-word dates, done, a
# reminder with its buttons, notch_task from an agent through the real MCP process, notes saved, ⌘↩ on a note line.
tasks_line() { status | grep '^task ' | tr '\n' '|'; }
expect "tasks: a test copy keeps them in its own file" "$(status | sed -n 's/^tasks=[0-9]* access=\([a-zA-Z]*\) .*/\1/p')" "allowed"
"$HOOK" debug-tasks add review PR tomorrow 5pm >/dev/null
"$HOOK" debug-tasks add buy milk >/dev/null
expect "tasks: plain-word dates read; today, then undated, then later" "$(tasks_line)" "task buy milk | - | -|task review PR | Tomorrow 17:00 | -|"
"$HOOK" debug-tasks done buy milk >/dev/null
expect "tasks: done leaves the list" "$(tasks_line)" "task review PR | Tomorrow 17:00 | -|"
[ "$(python3 -c 'import json,sys; print(sum(1 for t in json.load(open(sys.argv[1])) if t["done"]))' "$OUT/tasks.json")" = "1" ] && pass "tasks: kept, ticked, in the store" || fail "tasks: store '$(cat "$OUT/tasks.json")'"
"$HOOK" debug-tasks remind review PR >/dev/null
expect "tasks: a reminder pops up" "$(status | grep '^toast ')" "toast reminder review PR"
[[ "$(mcp_call notch_task '{"title":"Check the deploy","due":"tomorrow 10am","notes":"after the release"}')" == "Added to the user's tasks: Check the deploy, due Tomorrow 10:00." ]] \
  && pass "tasks: an agent adds a follow-up with notch_task" || fail "tasks: notch_task '$(mcp_call notch_task '{"title":"x"}')'"
[[ "$(tasks_line)" == *"task Check the deploy | Tomorrow 10:00 | after the release|"* ]] && pass "tasks: with its notes" || fail "tasks: '$(tasks_line)'"
"$HOOK" debug-tasks notes 'first line\nfix flaky test tomorrow 9am\nlast' >/dev/null
sleep 1
expect "notes: saved as you type" "$(cat "$OUT/notes.txt" | tr '\n' '|')" "first line|fix flaky test tomorrow 9am|last"
expect "notes: ⌘↩ makes the line a task" "$("$HOOK" debug-tasks note-to-task 12)" "added fix flaky test"
sleep 1
expect "notes: and the line leaves the notes" "$(cat "$OUT/notes.txt" | tr '\n' '|')" "first line|last"

# 16. Focus timer: alerts that can wait are held while it runs and summed up at the end; permission requests still
# come through; pause, resume and +5 minutes.
focus_state() { status | sed -n 's/^focus=\([a-z]*\).*/\1/p'; }
expect "focus: off at first" "$(focus_state)" "off"
"$HOOK" debug-focus start 25 >/dev/null
[[ "$(status | grep '^focus=')" == "focus=running left=2"*" planned=25 "* ]] && pass "focus: a 25-minute session runs" || fail "focus: '$(status | grep '^focus=')'"
event rt-focus Stop ',"last_assistant_message":"Built it while you focused."'
[[ "$(status | grep '^toast ')" != *"Finished"* ]] && pass "focus: a finished alert doesn't show" || fail "focus: toast '$(status | grep '^toast ')'"
expect "focus: it waits instead" "$(status | sed -n 's/^focus=.* held=\([^ ]*\) .*/\1/p')" "finished"
bash_payload "echo during-focus" | "$HOOK" claude-permission > "$OUT/focus-allow" & PID=$!
wait_pending 1 && pass "focus: a permission request still comes through" || fail "focus: request held"
"$HOOK" debug-answer allow >/dev/null; wait $PID
"$HOOK" debug-focus pause >/dev/null
LEFT=$(status | sed -n 's/^focus=paused left=\([0-9:]*\).*/\1/p'); sleep 1.2
expect "focus: a pause stops the clock" "$(status | sed -n 's/^focus=paused left=\([0-9:]*\).*/\1/p')" "$LEFT"
"$HOOK" debug-focus resume >/dev/null; "$HOOK" debug-focus add >/dev/null
[[ "$(status | grep '^focus=')" == "focus=running "*" planned=30 "* ]] && pass "focus: resumed, with 5 more minutes" || fail "focus: '$(status | grep '^focus=')'"
"$HOOK" debug-focus finish >/dev/null
expect "focus: over" "$(focus_state)" "off"
expect "focus: the summary says what waited" "$(status | grep '^toast ')" "toast focusDone Focus done · 1 min"

# 17. Clipboard history, on the test copy's private clipboard (never the real one): what is kept, what is never
# kept, picking one again, the keys, pause, macOS's answer, expiry, clear and off.
C() { "$HOOK" debug-clipboard "$@" >/dev/null; }
copies() { status | grep '^copy ' | tr '\n' '|'; }
kept() { status | sed -n 's/^clipboard=\([0-9]*\) .*/\1/p'; }
skipped() { status | sed -n 's/^clipboard=.* skipped=\(.*\)$/\1/p'; }
on_board() { "$HOOK" debug-clipboard board; }
expect "clipboard: a test copy uses its own private clipboard" "$(status | grep '^clipboard=')" "clipboard=0 watching=on access=allowed board=dev.masthead.test.rt-$$ skipped=-"
C put hello
wait_for '^copy 1 text hello$' && pass "clipboard: a new copy is noticed by itself" || fail "clipboard: copy never noticed: '$(copies)'"
C copy world
expect "clipboard: the newest copy is first" "$(copies)" "copy 1 text world|copy 2 text hello|"
C copy hello
expect "clipboard: the same text again moves to the front, once" "$(copies)" "copy 1 text hello|copy 2 text world|"
C copy 'https://www.example.com/docs/page?id=42'
expect "clipboard: a link is shown without its query string" "$(status | grep '^copy 1 ')" "copy 1 link example.com/docs/page"
C copy-url 'https://example.org/x'
expect "clipboard: a link with no plain text beside it is kept too" "$(status | grep '^copy 1 ')" "copy 1 link example.org/x"
touch "$OUT/a.txt" "$OUT/b.txt"
C copy-file "$OUT/a.txt"
[[ "$(status | grep '^copy 1 ')" == "copy 1 files a.txt | "* ]] && pass "clipboard: a copied file is a files row" || fail "clipboard: '$(status | grep '^copy 1 ')'"
C copy-file "$OUT/a.txt" "$OUT/b.txt"
[[ "$(status | grep '^copy 1 ')" == "copy 1 files a.txt + 1 more | "* ]] && pass "clipboard: two files say so" || fail "clipboard: '$(status | grep '^copy 1 ')'"
printf 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==' | base64 -d > "$OUT/dot.png"
C copy-picture "$OUT/dot.png"
wait_for '^copy 1 picture Picture · 1 × 1 ' && pass "clipboard: a picture is a picture row with its size" || fail "clipboard: '$(status | grep '^copy 1 ')'"

BEFORE=$(kept)
C copy-marked org.nspasteboard.ConcealedType hunter2hunter2
expect "clipboard: a copy a password manager marked is not kept" "$(kept) $(skipped)" "$BEFORE concealed"
C copy-marked org.nspasteboard.TransientType temporary
expect "clipboard: a temporary copy is not kept" "$(kept)" "$BEFORE"
C copy-from com.apple.Passwords plainword
expect "clipboard: a copy made in a password app is not kept" "$(kept) $(skipped)" "$BEFORE passwordApp"
C copy-marked com.apple.is-remote-clipboard fromphone
expect "clipboard: a copy from another device is not kept" "$(kept) $(skipped)" "$BEFORE remote"
TOKEN="ghp""_A1b2C3d4E5f6G7h8I9j0K1l2M3n4O5p6Q7r8"
C copy "$TOKEN"
expect "clipboard: text that looks like a token is not kept" "$(kept) $(skipped)" "$BEFORE looksSecret"
expect "clipboard: and it appears nowhere in status or the log" "$(status | grep -c "$TOKEN") $(grep -c "$TOKEN" "$OUT/app.log")" "0 0"
C own "written by masthead"
expect "clipboard: the app's own write is not recorded" "$(kept) $(skipped)" "$BEFORE looksSecret"
expect "clipboard: and it still carries its text" "$(on_board | sed 's/.*text=//')" "written by masthead"
# A click on a clip in the Clips strip goes through the same stamped write.
SHOT=$(status | grep '^clip ' | grep -n ' screenshot ' | head -1 | cut -d: -f1)
C copy-clip "$SHOT"
BOARD=$(on_board)
[[ "$BOARD" == *"public.png"* && "$BOARD" == *"dev.masthead.own"* ]] && pass "clipboard: a clicked clip still lands as a picture, marked as the app's own" || fail "clipboard: clip board '$BOARD'"
expect "clipboard: and is not recorded as a copy" "$(kept)" "$BEFORE"

C clear
for N in $(seq 1 22); do C copy "item $N"; done
expect "clipboard: 22 copies keep the last 20" "$(kept) $(status | grep '^copy 20 ')" "20 copy 20 text item 3"
C remove 2
expect "clipboard: remove takes one out" "$(kept) $(status | grep '^copy 2 ')" "19 copy 2 text item 20"
"$HOOK" debug-clipboard again 3 >/dev/null
BOARD=$(on_board)
[[ "$BOARD" == *"dev.masthead.own"* && "$BOARD" == *"text=item 19" ]] && pass "clipboard: picking one puts it back, marked as Masthead's own" || fail "clipboard: board '$BOARD'"
expect "clipboard: it moves to the top, nothing added, and says Copied" "$(kept) $(status | grep '^copy 1 ') / $(status | grep '^toast ')" "19 copy 1 text item 19 / toast copied Copied"
sleep 1.2
expect "clipboard: and is not recorded as a new copy afterwards" "$(kept)" "19"
# Had the pick been recorded, removing the row would let the next look bring it back.
C remove 1; sleep 1.2
expect "clipboard: removing the picked row leaves it gone" "$(kept) $(status | grep -c '^copy .* item 19$')" "18 0"
C copy-rich "styled text"; "$HOOK" debug-clipboard again 1 >/dev/null
[[ "$(on_board)" == *"public.rtf"* && "$(on_board)" == *"dev.masthead.own"* ]] && pass "clipboard: styled text comes back with its styles" || fail "clipboard: board '$(on_board)'"
C copy-file "$OUT/a.txt" "$OUT/b.txt"; "$HOOK" debug-clipboard again 1 >/dev/null
[[ "$(on_board)" == *" files=2 "* && "$(on_board)" == *"dev.masthead.own"* ]] && pass "clipboard: two files come back as two files" || fail "clipboard: board '$(on_board)'"
C copy-picture "$OUT/dot.png"; wait_for '^copy 1 picture '; "$HOOK" debug-clipboard again 1 >/dev/null
[[ "$(on_board)" == *"public.png"*" biggest=$(wc -c < "$OUT/dot.png" | tr -d ' ') "* && "$(on_board)" == *"dev.masthead.own"* ]] && pass "clipboard: a picture comes back whole" || fail "clipboard: board '$(on_board)'"

C clear; C copy one; C copy two; C copy three
"$HOOK" debug-clipboard press down >/dev/null; "$HOOK" debug-clipboard press return >/dev/null
expect "clipboard keys: down then Return copies the second row" "$(copies) $(on_board | sed 's/.*text=//')" "copy 1 text two|copy 2 text three|copy 3 text one| two"
"$HOOK" debug-clipboard press 2 >/dev/null
expect "clipboard keys: a number copies that row" "$(copies)" "copy 1 text three|copy 2 text two|copy 3 text one|"
"$HOOK" debug-clipboard press remove >/dev/null
expect "clipboard keys: ⌘⌫ removes the highlighted row" "$(copies)" "copy 1 text three|copy 2 text one|"

C pause on
expect "clipboard: paused" "$(status | sed -n 's/^clipboard=.* watching=\([a-z]*\) .*/\1/p')" "paused"
C put "copied while paused"; sleep 1; C pause off; sleep 1
[[ "$(copies)" != *"while paused"* ]] && pass "clipboard: a copy made while paused is never picked up" || fail "clipboard: '$(copies)'"
C copy "after resume"
expect "clipboard: the next copy after resuming is kept" "$(status | grep '^copy 1 ')" "copy 1 text after resume"
C access ask; C copy "macOS would ask"
expect "clipboard: while macOS would ask, nothing is read" "$(status | grep -c 'macOS would ask') $(skipped)" "0 noAccess"
C access allowed; sleep 1
[[ "$(copies)" != *"would ask"* ]] && pass "clipboard: and it is not read later either" || fail "clipboard: '$(copies)'"
C copy "allowed again"
expect "clipboard: the next copy is kept once macOS allows it" "$(status | grep '^copy 1 ')" "copy 1 text allowed again"
C clock 28801
expect "clipboard: entries leave after 8 hours" "$(kept)" "0"
C copy "stays on the clipboard"; C clear
expect "clipboard: Clear forgets the history and leaves the clipboard alone" "$(kept) $(on_board | sed 's/.*text=//')" "0 stays on the clipboard"
C copy "kept until off"
C enabled off
C put "copied while off"; sleep 1
expect "clipboard: off keeps nothing" "$(status | grep '^clipboard=' | cut -d' ' -f1,2)" "clipboard=0 watching=off"
C enabled on; sleep 1
expect "clipboard: on again starts fresh, without taking what is already there" "$(status | grep '^clipboard=' | cut -d' ' -f1,2)" "clipboard=0 watching=on"
expect "clipboard: one place in the app names the real clipboard" "$(grep -rn 'NSPasteboard\.general' Sources | grep -vc '^[^:]*:[0-9]*: *///\{0,1\}')" "1"

# 18. Session peek: the last reply and the plan, read from the session's transcript (as the Claude app writes it,
# with its update_plan steps), and picked up again when the transcript grows.
PEEK="$OUT/peek.jsonl"
peek_line() { # JSON blocks of one assistant message
  printf '{"type":"assistant","timestamp":"2026-12-05T09:00:00.000Z","message":{"role":"assistant","content":%s}}\n' "$1" >> "$PEEK"
}
PLAN='"name":"mcp__ccd_turn__update_plan"'
printf '{"type":"user","message":{"role":"user","content":"go"}}\n' > "$PEEK"
peek_line '[{"type":"tool_use","id":"t1",'"$PLAN"',"input":{"items":[{"content":"Read","status":"in_progress"},{"content":"Build","status":"pending"},{"content":"Test","status":"pending"}]}}]'
peek_line '[{"type":"tool_use","id":"t2",'"$PLAN"',"input":{"advance":true}}]'
peek_line '[{"type":"text","text":"Built the parser."}]'
event rt-peek UserPromptSubmit ",\"transcript_path\":\"$PEEK\",\"prompt\":\"go\""
for _ in $(seq 1 50); do session_line rt-peek | grep -q 'plan=' && break; sleep 0.1; done
[[ "$(session_line rt-peek)" == *"plan=1/3 current=Build replied=true"* ]] && pass "peek: the plan and last reply are read from the transcript" || fail "peek: '$(session_line rt-peek)'"
peek_line '[{"type":"tool_use","id":"t3",'"$PLAN"',"input":{"advance":true}}]'
for _ in $(seq 1 80); do session_line rt-peek | grep -q 'plan=2/3' && break; sleep 0.1; done
[[ "$(session_line rt-peek)" == *"plan=2/3 current=Test "* ]] && pass "peek: a step done later is picked up by itself" || fail "peek: '$(session_line rt-peek)'"

# 19. Pull requests, from a made-up GitHub answer (a test copy never calls GitHub): yours and reviews waiting, an
# organisation that blocks this network named, and an alert when checks fail.
for _ in $(seq 1 50); do status | grep -q '^prs=ready' && break; sleep 0.1; done
expect "prs: yours, reviews waiting, and the blocked organisation" "$(status | grep '^prs=')" "prs=ready mine=2 review=1 blocked=blocked-org attention=1"
expect "prs: checks and review read" "$(status | grep '^pr ' | tr '\n' '|')" "pr app#1 checks=running review=waiting comments=0|pr app#2 checks=passing review=none comments=0|"
gh_answer b
"$HOOK" debug-tasks prs >/dev/null
for _ in $(seq 1 50); do status | grep -q 'checks=failing' && break; sleep 0.1; done
expect "prs: failing checks raise the alert, ahead of the other updates" "$(status | grep '^toast ')" "toast pullRequest Checks failed · app#1"
expect "prs: and count on the tab" "$(status | sed -n 's/^prs=.* attention=//p')" "3"

# 20. Recent alerts: alerts stay in a list after their few seconds, newest first, new until the open notch showed them.
expect "alerts: the newest alert is kept" "$(status | grep '^alert ' | head -1)" "alert Checks failed · app#1"
UNSEEN=$(status | sed -n 's/^alerts=.* unseen=\([0-9]*\) .*/\1/p')
[ "${UNSEEN:-0}" -ge 1 ] && pass "alerts: new ones are counted ($UNSEEN)" || fail "alerts: '$(status | grep '^alerts=')'"
"$HOOK" debug-expand on >/dev/null; sleep 0.6; "$HOOK" debug-expand off >/dev/null; sleep 0.6

# 21. A newer release is said once and stays in the menu; the same or an older version is nothing. The test copy
# is handed the version as if GitHub had named it: it never asks GitHub itself.
expect "update: the running version is not newer" "$("$HOOK" debug-tasks update 0.1.0)" "not newer"
expect "update: an older release is not newer" "$("$HOOK" debug-tasks update 0.0.9)" "not newer"
expect "update: a newer release is found" "$("$HOOK" debug-tasks update 9.9.9)" "newer 9.9.9"
expect "update: and said in the notch" "$(status | grep '^toast ')" "toast update Masthead 9.9.9 is out"
"$HOOK" debug-tasks update 9.9.9 >/dev/null
expect "update: a release is said once" "$(status | grep -c '^alert Masthead 9.9.9 is out')" "1"
"$HOOK" debug-tasks update by-hand 9.9.9 >/dev/null
expect "update: asking from the menu says it again" "$(status | grep -c '^alert Masthead 9.9.9 is out')" "2"

# 8. Nothing waiting.
"$HOOK" debug-answer allow >/dev/null 2>&1 && fail "empty: debug-answer should fail" || pass "empty: debug-answer refuses"

# 9. Every decision is in the activity log.
LOGGED=$(sqlite3 "$OUT/activity.sqlite" "SELECT outcome || '=' || COUNT(*) FROM activity GROUP BY outcome ORDER BY outcome" | tr '\n' ' ')
expect "activity: every decision logged" "$LOGGED" "allow=8 always allow=3 answered elsewhere=2 deny=10 left to terminal=2 "

exit $FAILED
