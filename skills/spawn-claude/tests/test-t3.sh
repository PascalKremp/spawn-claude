#!/bin/bash
# T3 Code backend: backend selection (default, resume fallback, opt-out),
# dry-run surface, and a live spawn/list/read/tell/wait/key/close round trip
# against a stub `t3` CLI (no real T3 server is touched).
. "$(dirname "$0")/harness.sh"

S="$(cd "$(dirname "$0")/../scripts" && pwd)/spawn.sh"

BIN=$(mktemp -d -t spawnt3.XXXXXX)
WORK=$(mktemp -d -t spawnt3work.XXXXXX)
NOPROJ=$(mktemp -d -t spawnt3noproj.XXXXXX)
LOG="$BIN/calls.log"
export STUB_LOG="$LOG" STUB_NOPROJ="$(cd "$NOPROJ" && pwd -P)" STUB_STATUS=idle
TID="11111111-2222-3333-4444-555555555555"

cat > "$BIN/t3" <<'STUB'
#!/bin/bash
# Stub t3: logs every call (args, then stdin for "-") and answers like the real CLI.
echo "ARGS: $*" >> "$STUB_LOG"
last="${!#}"
if [ "$last" = "-" ]; then echo "STDIN: $(cat)" >> "$STUB_LOG"; fi
case "$1 $2" in
  "thread list")
    proj=""; while [ $# -gt 0 ]; do [ "$1" = --project ] && proj="$2"; shift; done
    if [ "$proj" = "$STUB_NOPROJ" ] && [ ! -e "$STUB_NOPROJ/.added" ]; then
      echo "No T3 Code project matches '$proj'. Pass a project id or a path inside a project." >&2; exit 1
    fi
    echo "[]" ;;
  "project add") touch "$3/.added" ;;
  "thread start") echo '{"threadId":"11111111-2222-3333-4444-555555555555","title":"x"}' ;;
  "thread show")
    id="$last"
    if [ "$id" = gone ]; then echo "Thread gone is no longer available." >&2; exit 1; fi
    case "$*" in
      *--json*) printf '{"thread":{"threadId":"%s","status":"%s","link":"https://app.t3.codes/threads/p/%s"},"messages":[]}\n' "$id" "$STUB_STATUS" "$id" ;;
      *) echo "TEXT-SHOW $*" ;;
    esac ;;
  "thread send") echo '{"ok":true}' ;;
  *) echo "stub: unexpected $*" >&2; exit 9 ;;
esac
STUB
chmod +x "$BIN/t3"

export SPAWN_T3_BIN="$BIN/t3"
unset SPAWN_T3_DISABLE
export SPAWN_REGISTRY="$BIN/reg.tsv"
export SPAWN_WAIT_INTERVAL=1

# --- backend selection -------------------------------------------------------
out=$("$S" --dry-run demo "a prompt" "$WORK" 2>&1)
assert_contains "$out" "backend: t3" "auto picks T3 when its server answers"
assert_contains "$out" "thread start --json --title 'demo'" "dry-run shows the thread start"
assert_contains "$out" "message: a prompt" "dry-run shows the message"

out=$(SPAWN_T3_DISABLE=1 "$S" --dry-run --terminal auto demo "p" "$WORK" 2>&1)
assert_not_contains "$out" "backend: t3" "SPAWN_T3_DISABLE=1 makes auto skip T3"

out=$("$S" --dry-run --resume abc demo "p" "$WORK" 2>&1)
assert_not_contains "$out" "backend: t3" "auto skips T3 for --resume (needs a terminal)"
out=$("$S" --dry-run --continue demo "p" "$WORK" 2>&1)
assert_not_contains "$out" "backend: t3" "auto skips T3 for --continue"

out=$("$S" --dry-run --terminal t3 --resume abc demo "p" "$WORK" 2>&1); rc=$?
assert_eq "1" "$rc" "--terminal t3 --resume is refused"
assert_contains "$out" "cannot do" "the refusal explains why"

out=$("$S" --dry-run --terminal t3 -m sonnet demo "p" "$WORK" 2>&1)
assert_contains "$out" "--provider claudeAgent --model claude-sonnet-5-5" "-m sonnet maps to the T3 provider + slug"
out=$("$S" --dry-run --terminal t3 -m claude-x-1 demo "p" "$WORK" 2>&1)
assert_contains "$out" "--model claude-x-1" "an unknown model is passed through as a slug"

out=$("$S" --dry-run --terminal t3 demo "" "$WORK" 2>&1)
assert_contains "$out" "wait for instructions" "no prompt → neutral first message"

out=$("$S" --dry-run --terminal bogus demo 2>&1); rc=$?
assert_eq "1" "$rc" "invalid --terminal exits 1"
assert_contains "$out" "t3" "the --terminal error lists t3"

# Dry-run must not touch the stub at all for the spawn itself.
: > "$LOG"
"$S" --dry-run --terminal t3 demo "p" "$WORK" >/dev/null 2>&1
assert_not_contains "$(cat "$LOG")" "thread start" "dry-run starts no thread"

# --- live spawn against the stub ----------------------------------------------
# The stub hands out ONE thread id, and a new row with an existing ref replaces
# the old one — so spawn the name the verbs use (demo) last.
: > "$LOG"
out=$(SPAWN_DRY_RUN=0 "$S" --terminal t3 newproj "" "$NOPROJ" 2>&1); rc=$?
assert_eq "0" "$rc" "spawn in a folder that is no project yet succeeds"
assert_contains "$(cat "$LOG")" "project add" "…after adding it as a T3 project"
assert_contains "$(cat "$LOG")" "wait for instructions" "no prompt → neutral first message is sent"

: > "$LOG"
LONG="$(printf 'line one with "quotes" and '"'"'single'"'"'\nline two -dash %.0s' $(seq 1 60))"
out=$(SPAWN_DRY_RUN=0 "$S" --terminal t3 demo "$LONG" "$WORK" 2>&1); rc=$?
assert_eq "0" "$rc" "live T3 spawn exits 0"
assert_contains "$out" "✓ spawned t3:$TID" "prints the t3 ref"
assert_contains "$out" "app.t3.codes/threads" "prints the app link"
assert_contains "$(cat "$LOG")" "thread start --json --title demo" "thread start is called with the title"
assert_contains "$(cat "$LOG")" 'with "quotes" and '"'"'single'"'"'' "a long prompt with quotes arrives intact over stdin"
assert_contains "$(cat "$SPAWN_REGISTRY")" "t3:$TID" "the registry records the t3 ref"

# --- lifecycle verbs -------------------------------------------------------------
out=$(SPAWN_DRY_RUN=0 "$S" read demo --lines 3 2>&1)
assert_contains "$out" "TEXT-SHOW thread show --messages 3 $TID" "read shows the latest messages"

: > "$LOG"
out=$(SPAWN_DRY_RUN=0 "$S" tell demo "also run the tests" 2>&1)
assert_contains "$(cat "$LOG")" "ARGS: thread send $TID -" "tell uses thread send"
assert_contains "$(cat "$LOG")" "STDIN: also run the tests" "tell sends the text over stdin"

out=$(SPAWN_DRY_RUN=1 "$S" tell demo "x" 2>&1)
assert_contains "$out" "t3 thread send $TID" "dry-run tell names the t3 call"

out=$(STUB_STATUS=idle SPAWN_DRY_RUN=0 "$S" wait demo --timeout 3 2>&1); rc=$?
assert_eq "0" "$rc" "wait returns 0 on idle"
assert_contains "$out" "is idle" "wait reports idle"

out=$(STUB_STATUS=completed SPAWN_DRY_RUN=0 "$S" wait demo --timeout 3 2>&1); rc=$?
assert_eq "0" "$rc" "wait returns 0 on completed (what a finished turn reports)"

# waiting = busy on background tasks / subagents (seen right after start too):
# it must NOT count as done — this was a real false ✓ in the first live test.
out=$(STUB_STATUS=waiting SPAWN_DRY_RUN=0 "$S" wait demo --timeout 2 2>&1); rc=$?
assert_eq "124" "$rc" "wait keeps polling while the thread is waiting on background work"
assert_contains "$out" "last status: waiting" "…and names the last status on timeout"

out=$(STUB_STATUS=needs-input SPAWN_DRY_RUN=0 "$S" wait demo --timeout 3 2>&1); rc=$?
assert_eq "0" "$rc" "wait returns when the thread needs input"
assert_contains "$out" "needs an answer" "…and says so"

out=$(STUB_STATUS=failed SPAWN_DRY_RUN=0 "$S" wait demo --timeout 3 2>&1); rc=$?
assert_eq "0" "$rc" "wait returns on a failed run"
assert_contains "$out" "stopped: failed" "…and reports it"

out=$(STUB_STATUS=running SPAWN_DRY_RUN=0 "$S" wait demo --timeout 2 2>&1); rc=$?
assert_eq "124" "$rc" "wait times out on a running thread"

out=$(SPAWN_DRY_RUN=0 "$S" wait t3:gone --timeout 2 2>&1); rc=$?
assert_eq "2" "$rc" "wait on a vanished thread exits 2"

out=$(SPAWN_DRY_RUN=0 "$S" key demo escape 2>&1); rc=$?
assert_eq "1" "$rc" "key is refused on T3"
out=$(SPAWN_DRY_RUN=0 "$S" close demo 2>&1); rc=$?
assert_eq "1" "$rc" "close is refused on T3"
assert_contains "$out" "app.t3.codes" "close points to the thread in the app"

# list: live row shown, vanished thread dropped from the registry
printf '%s\t%s\t%s\t%s\t%s\n' "2026-01-01T00:00:00" "old" "t3:gone" "t3:-" "/tmp" >> "$SPAWN_REGISTRY"
out=$(SPAWN_DRY_RUN=0 "$S" list 2>&1)
assert_contains "$out" "t3:$TID" "list shows the live thread"
assert_not_contains "$out" "t3:gone" "list hides a vanished thread"
assert_not_contains "$(cat "$SPAWN_REGISTRY")" "t3:gone" "…and drops it from the registry"

rm -rf "$BIN" "$WORK" "$NOPROJ"
report
