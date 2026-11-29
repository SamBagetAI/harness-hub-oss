#!/usr/bin/env bash
# Stop hook: the agent cannot call itself done while typecheck or tests fail.
#
# - Runs only when code files changed (vs HEAD, plus untracked files).
# - Brake: blocks at most MAX_BLOCKS times per session, then lets the agent stop
#   with a warning, so a pre-existing failure can never trap a session.
# - Escape hatch: STOP_CHECK=off in the environment skips it.
#
# Exit 2 = block the stop and send stderr back to the model. Exit 0 = allow.

set -uo pipefail

MAX_BLOCKS=3
[ "${STOP_CHECK:-on}" = "off" ] && exit 0

input="$(cat)"
session_id="$(printf '%s' "$input" | python3 -I -c 'import sys,json
try: print(json.load(sys.stdin).get("session_id") or "unknown")
except Exception: print("unknown")')"

root="$(git rev-parse --show-toplevel 2>/dev/null)" || exit 0
cd "$root" || exit 0

state_dir="${TMPDIR:-/tmp}/claude-stop-check"
mkdir -p "$state_dir"
counter="$state_dir/$session_id"
blocks="$(cat "$counter" 2>/dev/null || echo 0)"

changed="$( { git diff --name-only HEAD; git ls-files --others --exclude-standard; } 2>/dev/null \
  | grep -E '\.(ts|tsx|mts|cts|js|mjs|jsx)$' \
  | grep -vE '(^\.next/|/node_modules/|^graphify-out/)' )"

if [ -z "$changed" ]; then
  rm -f "$counter"
  exit 0
fi

log="$(mktemp)"
failed=0

# Run one check; keep its output only if it fails, so passing output never
# hides the error the agent needs to see.
run_check() {
  local name="$1"; shift
  local out; out="$(mktemp)"
  if ! "$@" >"$out" 2>&1; then
    { echo "=== FAILED: $name"; tail -n 40 "$out"; } >>"$log"
    failed=1
  fi
  rm -f "$out"
}

run_check "pnpm typecheck" pnpm -s typecheck
run_check "pnpm test" pnpm -s test

if [ "$failed" -eq 0 ]; then
  rm -f "$counter" "$log"
  exit 0
fi

blocks=$((blocks + 1))
echo "$blocks" >"$counter"

if [ "$blocks" -gt "$MAX_BLOCKS" ]; then
  echo "Stop check still failing after $MAX_BLOCKS attempts; letting you stop. Tell the user the checks below are failing." >&2
  tail -n 40 "$log" >&2
  rm -f "$counter" "$log"
  exit 0
fi

{
  echo "You are not done: typecheck or tests are failing (block $blocks of $MAX_BLOCKS)."
  echo "Fix them, or if the failure is unrelated to your change, say so to the user."
  echo "--- last lines of output ---"
  tail -n 60 "$log"
} >&2
rm -f "$log"
exit 2
