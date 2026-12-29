#!/usr/bin/env bash
# suite.sh — the library suite as CI runs it: every tests/*.sh, one line each.
#
#   tests/ci/suite.sh [--bash <path>] [--skip <file.sh>]... [--only <file.sh>]...
#
# --bash runs each test under that interpreter (the public workflow's third
# leg uses /bin/bash, the 3.2 stock macOS users have). --skip leaves a file to
# a separate, named step; --only runs just the files given. A failing file's
# ✗ / FAIL lines, or its last lines when it names none, are printed under it.
# Each file's output goes to a file, not a $(…) capture: a capture waits for
# every process holding the pipe, so a background child a test left behind
# hung the whole job until its timeout. A file still running after
# LV_CI_TEST_TIMEOUT seconds (default 1200) is killed and reported as TIMEOUT.
# Exit 0 when every file passed, 1 otherwise.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
BASH_BIN=bash; skip=" "; only=""
while [ $# -gt 0 ]; do
  case "$1" in
    --bash) BASH_BIN="$2"; shift 2 ;;
    --skip) skip="$skip$2 "; shift 2 ;;
    --only) only="$only $2 "; shift 2 ;;
    *) echo "suite.sh: unknown option '$1'" >&2; exit 2 ;;
  esac
done
"$BASH_BIN" -c 'echo "bash $BASH_VERSION"'
export LV_MACHINE_MAX_LOAD=0   # the operator's own load limit must not hold a stub back (LVI-112)
failed=0; n=0
limit="${LV_CI_TEST_TIMEOUT:-1200}"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
for t in "$ROOT"/tests/*.sh; do
  name=$(basename "$t")
  case "$skip" in *" $name "*) continue ;; esac
  [ -z "$only" ] || case "$only" in *" $name "*) ;; *) continue ;; esac
  n=$((n + 1)); start=$(date +%s)
  log="$tmp/$name.log"
  "$BASH_BIN" "$t" > "$log" 2>&1 < /dev/null &
  pid=$!
  ( sleep "$limit" && kill -0 "$pid" 2>/dev/null && { touch "$log.timeout"; pkill -TERM -P "$pid" 2>/dev/null; kill -TERM "$pid" 2>/dev/null; } ) >/dev/null 2>&1 &
  dog=$!
  wait "$pid"; rc=$?
  kill "$dog" 2>/dev/null; wait "$dog" 2>/dev/null
  out=$(cat "$log")
  secs=$(( $(date +%s) - start ))
  if [ -e "$log.timeout" ]; then
    printf 'TIMEOUT %s (killed after %ss)\n' "$name" "$secs"
    printf '%s\n' "$out" | tail -20 | sed 's/^/      /'
    failed=$((failed + 1))
  elif [ "$rc" -eq 0 ]; then
    printf 'ok    %s (%ss)\n' "$name" "$secs"
  else
    printf 'FAIL  %s (exit %s, %ss)\n' "$name" "$rc" "$secs"
    # Each ✗ / FAIL line with the indented detail lines a test prints under it.
    lines=$(printf '%s\n' "$out" | awk '
      /✗|FAIL/ { print; d = 1; next }
      d && /^    / && !/✓/ { print; next }
      { d = 0 }' | head -30)
    [ -n "$lines" ] || lines=$(printf '%s\n' "$out" | tail -20)
    printf '%s\n' "$lines" | sed 's/^/      /'
    failed=$((failed + 1))
  fi
done
echo
echo "$n file(s), $failed failed"
[ "$failed" -eq 0 ]
