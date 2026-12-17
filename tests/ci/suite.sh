#!/usr/bin/env bash
# suite.sh — the library suite as CI runs it: every tests/*.sh, one line each.
#
#   tests/ci/suite.sh [--bash <path>] [--skip <file.sh>]... [--only <file.sh>]...
#
# --bash runs each test under that interpreter (the public workflow's third
# leg uses /bin/bash, the 3.2 stock macOS users have). --skip leaves a file to
# a separate, named step; --only runs just the files given. A failing file's
# ✗ / FAIL lines, or its last lines when it names none, are printed under it.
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
failed=0; n=0
for t in "$ROOT"/tests/*.sh; do
  name=$(basename "$t")
  case "$skip" in *" $name "*) continue ;; esac
  [ -z "$only" ] || case "$only" in *" $name "*) ;; *) continue ;; esac
  n=$((n + 1)); start=$(date +%s)
  out=$("$BASH_BIN" "$t" 2>&1); rc=$?
  secs=$(( $(date +%s) - start ))
  if [ "$rc" -eq 0 ]; then
    printf 'ok    %s (%ss)\n' "$name" "$secs"
  else
    printf 'FAIL  %s (exit %s, %ss)\n' "$name" "$rc" "$secs"
    lines=$(printf '%s\n' "$out" | grep -E '✗|FAIL' | head -20)
    [ -n "$lines" ] || lines=$(printf '%s\n' "$out" | tail -20)
    printf '%s\n' "$lines" | sed 's/^/      /'
    failed=$((failed + 1))
  fi
done
echo
echo "$n file(s), $failed failed"
[ "$failed" -eq 0 ]
