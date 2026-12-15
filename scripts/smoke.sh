#!/bin/bash
# End-to-end smoke test against a fake power backend and a throwaway state dir.
set -u
cd "$(dirname "$0")/.."
fail() { echo "SMOKE FAIL: $*" >&2; exit 1; }

swift build -c release >/dev/null 2>&1 || fail "build"
BIN="$(swift build -c release --show-bin-path)/lidawake"
export LIDAWAKE_HOME="$(mktemp -d)"
trap 'rm -rf "$LIDAWAKE_HOME"' EXIT
export LIDAWAKE_POWER=fake
LOG="$LIDAWAKE_HOME/power.log"

out=$(echo '{"session_id":"s1","hook_event_name":"UserPromptSubmit"}' | "$BIN" hook); rc=$?
[ $rc -eq 0 ] || fail "(a) exit $rc"
[ -z "$out" ] || fail "(a) stdout not empty"
grep -qx 'disablesleep 1' "$LOG" || fail "(a) no disablesleep 1"

out=$(echo 'garbage' | "$BIN" hook); rc=$?
[ $rc -eq 0 ] || fail "(b) exit $rc"
[ -z "$out" ] || fail "(b) stdout not empty"

out=$(echo '{"session_id":"s1","hook_event_name":"SessionEnd"}' | "$BIN" hook); rc=$?
[ $rc -eq 0 ] || fail "(c) exit $rc"
[ -z "$out" ] || fail "(c) stdout not empty"
[ "$(grep -v sleepnow "$LOG" | tail -1)" = "disablesleep 0" ] || fail "(c) last power line: $(tail -1 "$LOG")"

out=$(echo '{"conversationId":"c1","hookEventName":"PreInvocation","invocationNum":0}' | "$BIN" hook --agent antigravity); rc=$?
[ $rc -eq 0 ] || fail "(agy-pre) exit $rc"
[ "$out" = "{}" ] || fail "(agy-pre) stdout: $out"
[ "$(grep -v sleepnow "$LOG" | tail -1)" = "disablesleep 1" ] || fail "(agy-pre) no disablesleep 1"

out=$(echo '{"conversationId":"c1","hookEventName":"PreToolUse","toolCall":{"id":"t1"}}' | "$BIN" hook --agent antigravity); rc=$?
[ $rc -eq 0 ] || fail "(agy-pretool) exit $rc"
[ -z "$out" ] || fail "(agy-pretool) stdout not empty: $out"

out=$(echo '{"conversationId":"c1","hookEventName":"Stop","fullyIdle":true}' | "$BIN" hook --agent antigravity); rc=$?
[ $rc -eq 0 ] || fail "(agy-stop) exit $rc"
[ "$out" = '{"decision":""}' ] || fail "(agy-stop) stdout: $out"

"$BIN" release --all
[ "$(grep -v sleepnow "$LOG" | tail -1)" = "disablesleep 0" ] || fail "(agy-release) last power line: $(tail -1 "$LOG")"

"$BIN" run -- /usr/bin/true; rc=$?
[ $rc -eq 0 ] || fail "(run) exit $rc"
[ "$(grep -v sleepnow "$LOG" | tail -1)" = "disablesleep 0" ] || fail "(run) last power line: $(tail -1 "$LOG")"

for sub in hook release; do
  out=$("$BIN" $sub <&- 2>&1); rc=$?
  [ $rc -eq 0 ] || fail "closed stdin: $sub exit $rc"
  [ -z "$out" ] || fail "closed stdin: $sub output: $out"
done

"$BIN" status --json | jq -e '.leases == {}' >/dev/null || fail "(d) leases not empty"

start=$(python3 -c 'import time;print(time.time())')
for _ in $(seq 20); do
  echo '{"session_id":"s2","hook_event_name":"PreToolUse","tool_use_id":"t"}' | "$BIN" hook
done
end=$(python3 -c 'import time;print(time.time())')
avg=$(python3 -c "print(($end-$start)/20)")
python3 -c "import sys;sys.exit(0 if $avg < 0.1 else 1)" || fail "(e) avg ${avg}s >= 0.1s"
echo "avg hook time: ${avg}s"

echo "SMOKE OK"
