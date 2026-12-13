# T3 Code backend — the default since 0.2.0.
#
# T3 Code (https://t3.codes) runs agent sessions as THREADS inside projects, in
# its desktop app and server. A spawn here is `t3 thread start`: no terminal,
# no tty, no typed command line. The thread shows up in the T3 app (and on
# app.t3.codes for remote control) under its project, titled with <name>.
#
# What that changes compared with the terminal backends:
#   - No `claude` invocation is built. T3 runs the agent itself, so --rc,
#     --dangerously-skip-permissions and the trust dialog do not apply: remote
#     access is T3's own, and the permission mode is the project's runtime mode
#     (shown as runtimeMode in `t3 thread list --json`).
#   - A thread always starts with a message. Without a prompt we send a short
#     "wait for instructions" line instead of inventing work.
#   - --resume/--continue/--fork resume a Claude CLI transcript, which only a
#     terminal can do. `auto` therefore skips T3 for them; `--terminal t3`
#     refuses them.
#   - --chrome is ignored with a note (T3 threads have their own browser tools).
#
# Refs are spelled `t3:<threadId>`, so the registry — and every verb — can tell a
# T3 row from a cmux `workspace:N` or a `tmux:<session>` row without a schema
# change.
#
# Lifecycle verbs map onto the CLI 1:1 where T3 offers it:
#   read  → t3 thread show --messages N        (the actual conversation, not a screen)
#   tell  → t3 thread send <id> -              (busy thread: queued as next turn)
#   wait  → poll thread.status until idle|completed (running/waiting = busy)
#   key / close → refused: the CLI has no interrupt or archive command.

# t3_bin — absolute path of the t3 CLI. SPAWN_T3_BIN overrides (test seam).
# Resolved explicitly because ~/.local/bin is often missing from non-login PATHs.
t3_bin() {
  if [ -n "${SPAWN_T3_BIN:-}" ]; then
    [ -x "$SPAWN_T3_BIN" ] && { printf '%s' "$SPAWN_T3_BIN"; return 0; }
    return 1
  fi
  for _c in "$(command -v t3 2>/dev/null)" "$HOME/.local/bin/t3" "$HOME/.t3/bin/t3"; do
    if [ -n "$_c" ] && [ -x "$_c" ]; then printf '%s' "$_c"; return 0; fi
  done
  return 1
}

t3_run() {
  _b=$(t3_bin) || { echo "Error: t3 CLI not found (looked on PATH, ~/.local/bin, ~/.t3/bin)." >&2; return 1; }
  "$_b" "$@"
}

# t3_available [cwd] — the CLI exists AND a T3 server answers. A project lookup
# is the cheapest call that needs the server; "No T3 Code project matches" is
# still an answer from a live server (the folder just isn't a project yet).
# SPAWN_T3_DISABLE=1 makes auto skip T3 (escape hatch, and used by the tests).
t3_available() {
  case "${SPAWN_T3_DISABLE:-0}" in 0|"") ;; *) return 1 ;; esac
  t3_bin >/dev/null 2>&1 || return 1
  _out=$(t3_run thread list --json --project "${1:-$PWD}" 2>&1) && return 0
  case "$_out" in *"No T3 Code project matches"*) return 0 ;; esac
  return 1
}

# t3_model_args <model> — "--provider P --model SLUG" for `thread start`, empty
# for no model. Short aliases map to the current Claude slugs; anything else is
# passed through as a slug. SPAWN_T3_PROVIDER overrides the provider instance
# (default claudeAgent, the Claude provider in T3).
t3_model_slug() {
  case "$1" in
    opus)   printf 'claude-opus-5-5' ;;
    sonnet) printf 'claude-sonnet-5-5' ;;
    haiku)  printf 'claude-haiku-5-5' ;;
    fable)  printf 'claude-fable-5-2' ;;
    *)      printf '%s' "$1" ;;
  esac
}

# t3_default_message <name> — the first message when no prompt was given.
t3_default_message() {
  printf 'Session "%s" was started via spawn-claude. Reply only "ready" and wait for instructions.' "$1"
}

# t3_ensure_project <cwd> — make <cwd> a T3 project if no project contains it.
# A folder INSIDE an existing project is left alone: the thread joins that one.
t3_ensure_project() {
  _out=$(t3_run thread list --json --project "$1" 2>&1) && return 0
  case "$_out" in
    *"No T3 Code project matches"*)
      t3_run project add "$1" >/dev/null || return 1
      echo "  (added $1 as a new T3 project)" >&2 ;;
    *) printf '%s\n' "$_out" >&2; return 1 ;;
  esac
}

# t3_spawn <name> <prompt> <cwd> <model> — starts the thread, prints the ref.
# The message goes over stdin ("-"), so length, quotes, newlines and a leading
# "-" are all safe — no 1024-byte tty limit, no escaping.
t3_spawn() {
  _name="$1"; _prompt="$2"; _cwd="$3"; _model="$4"
  t3_ensure_project "$_cwd" || { echo "Error: could not find or add a T3 project for $_cwd" >&2; return 1; }
  [ -n "$_prompt" ] || _prompt=$(t3_default_message "$_name")
  set -- thread start --json --title "$_name"
  if [ -n "$_model" ]; then
    set -- "$@" --provider "${SPAWN_T3_PROVIDER:-claudeAgent}" --model "$(t3_model_slug "$_model")"
  fi
  set -- "$@" "$_cwd" -
  _out=$(printf '%s' "$_prompt" | t3_run "$@" 2>&1) || { printf '%s\n' "$_out" >&2; return 1; }
  _id=$(printf '%s' "$_out" | t3_json_field threadId)
  [ -n "$_id" ] || _id=$(printf '%s' "$_out" | grep -Eo '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' | head -1)
  [ -n "$_id" ] || { echo "Error: t3 thread start printed no thread id:" >&2; printf '%s\n' "$_out" >&2; return 1; }
  printf 't3:%s' "$_id"
}

# t3_json_field <key> — first string value of "key" anywhere in JSON on stdin.
# Python because the JSON may be nested ({thread:{…}}) or a bare object; jq is
# not guaranteed on a fresh Mac.
t3_json_field() {
  _py=$(sc_python) || return 0
  "$_py" -c '
import json, sys
key = sys.argv[1]
try:
    data = json.load(sys.stdin)
except Exception:
    sys.exit(0)
def walk(o):
    if isinstance(o, dict):
        if isinstance(o.get(key), str):
            return o[key]
        for v in o.values():
            r = walk(v)
            if r: return r
    elif isinstance(o, list):
        for v in o:
            r = walk(v)
            if r: return r
    return None
r = walk(data)
if r: print(r)
' "$1"
}

# t3_thread_status <ref> — prints running|waiting|completed|idle|…; exit 1 thread gone,
# 2 the call itself failed (server down) — same tri-state as the other backends.
t3_thread_status() {
  _id="${1#t3:}"
  t3_bin >/dev/null 2>&1 || return 2
  if _out=$(t3_run thread show --json --messages 0 "$_id" 2>&1); then
    _st=$(printf '%s' "$_out" | t3_json_field status)
    printf '%s' "${_st:-unknown}"
    return 0
  fi
  case "$_out" in *"no longer available"*|*"not found"*|*"No thread"*) return 1 ;; esac
  return 2
}

# t3_ws_exists <ref> — 0 present, 1 gone, 2 unknown (call failed).
t3_ws_exists() {
  t3_thread_status "$1" >/dev/null
}

t3_read() {
  t3_run thread show --messages "${2:-5}" "${1#t3:}"
}

t3_tell() {
  printf '%s' "$2" | t3_run thread send "${1#t3:}" - >/dev/null || return 1
  echo "✓ sent to ${1} (a busy thread gets it as its next turn)"
}

# t3_thread_link <ref> — the app link (app.t3.codes/…) if the server reports one.
t3_thread_link() {
  t3_run thread show --json --messages 0 "${1#t3:}" 2>/dev/null | t3_json_field link
}
