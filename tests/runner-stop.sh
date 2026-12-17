#!/usr/bin/env bash
# runner-stop.sh — a client's LVI-042: /lv-verify's timeout recovery ran
# `pkill -f '<test runner>'`, which matched every worktree's run under
# concurrent dispatch and killed another plan's verify suite.
#
#   1. lv-runner-stop.sh stops the runner started in its worktree, and its
#      children.
#   2. It leaves the same runner in another worktree alone, and counts it.
#   3. It never stops its own caller, whose argv holds the pattern too.
#   4. --dry-run stops nothing.
#   5. lv-verify's SKILL.md no longer says pkill -f, and names the script.
#
# Usage: ./tests/runner-stop.sh
# Exit 0 if all pass, 1 on any failure.

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$REPO_ROOT/scripts/v2.00"
PASS=0; FAIL=0
TEST_DIR=$(mktemp -d)
PIDS=""
cleanup() {
  for p in $PIDS; do kill -KILL "$p" 2>/dev/null; done
  pkill -KILL -f "lvrs-runner-$$" 2>/dev/null
  rm -rf "$TEST_DIR"; return 0
}
trap cleanup EXIT

ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want [$2], got [$3]"; fi; }
assert_has() { if printf '%s' "$3" | grep -F -- "$2" >/dev/null; then ok "$1"; else bad "$1" "no [$2] in: $(printf '%s' "$3" | head -c 400)"; fi; }
alive() { kill -0 "$1" 2>/dev/null && [ "$(ps -o stat= -p "$1" 2>/dev/null | cut -c1)" != Z ]; }

PAT="lvrs-runner-$$"
mkdir -p "$TEST_DIR/wt-a/src" "$TEST_DIR/wt-b/src"
# A "runner" per worktree: the pattern in its argv, started from inside the
# worktree as a worker's shell would, with a child of its own (the testhost).
start_runner() {   # start_runner <dir> → pid
  ( cd "$1/src" && exec sh -c 'sleep 300 & wait' "$PAT" ) >/dev/null 2>&1 &
  echo $!
}
A=$(start_runner "$TEST_DIR/wt-a"); B=$(start_runner "$TEST_DIR/wt-b")
PIDS="$A $B"
sleep 0.5
A_CHILD=$(pgrep -P "$A" | head -1)

echo "4. --dry-run"
out=$("$S/lv-runner-stop.sh" "$PAT" --dir "$TEST_DIR/wt-a" --dry-run); rc=$?
assert_eq "exit 0" 0 "$rc"
assert_has "names the worktree's runner" "would-stop $A" "$out"
alive "$A" && ok "…and stops nothing" || bad "…and stops nothing"

echo "1-2. scoped to the worktree"
out=$("$S/lv-runner-stop.sh" "$PAT" --dir "$TEST_DIR/wt-a"); rc=$?
assert_eq "exit 0" 0 "$rc"
sleep 0.3
alive "$A" && bad "the worktree's runner is stopped" || ok "the worktree's runner is stopped"
if [ -n "$A_CHILD" ]; then alive "$A_CHILD" && bad "…and its child" || ok "…and its child"; else bad "…and its child" "no child found"; fi
alive "$B" && ok "another worktree's runner is left running" || bad "another worktree's runner is left running"
assert_has "…and counted as left alone" "LEFT_ALONE=1" "$out"
assert_has "…with no survivors" "SURVIVORS=0" "$out"

echo "3. never its caller"
out=$(cd "$TEST_DIR/wt-b" && bash -c '"$1" "$2" --dir "$3" >/dev/null; echo "caller-alive $2"' _ "$S/lv-runner-stop.sh" "$PAT" "$TEST_DIR/wt-b")
assert_has "a caller whose argv holds the pattern survives" "caller-alive $PAT" "$out"
sleep 0.3
alive "$B" && bad "…and still stops the runner" || ok "…and still stops the runner"

echo "usage"
"$S/lv-runner-stop.sh" >/dev/null 2>&1; assert_eq "no pattern: exit 2" 2 "$?"

echo "5. lv-verify uses it"
V="$REPO_ROOT/skills/lv-verify/SKILL.md"
if grep -q "pkill -f '" "$V"; then bad "lv-verify no longer says pkill -f" "$(grep -n "pkill -f '" "$V")"; else ok "lv-verify no longer says pkill -f"; fi
assert_eq "…and names lv-runner-stop.sh at each kill" 3 "$(grep -c 'lv-runner-stop.sh' "$V")"

echo ""
echo "Passed: $PASS  Failed: $FAIL"
[ "$FAIL" -eq 0 ]
