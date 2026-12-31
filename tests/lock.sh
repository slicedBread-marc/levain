#!/usr/bin/env bash
# lock.sh — lv-lock.sh holds one owner at a time (the coordinator's LVI-121).
#
# Waiters that had read a dead owner each removed the lock, the second one
# deleting the lock somebody had just taken: 28 double holds in 320 turns on a
# Mac, and two workers launched for one plan on Linux.
#
# Usage: ./tests/lock.sh
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
L="${LV_TEST_SCRIPT_DIR:-$REPO_ROOT/scripts/v2.00}/lv-lock.sh"
PASS=0; FAIL=0
T=$(cd "$(mktemp -d)" && pwd -P); trap 'rm -rf "${T:?}"' EXIT
eq() { if [ "$2" = "$3" ]; then echo "  ✓ $1"; PASS=$((PASS + 1)); else echo "  ✗ $1"; echo "      want [$2], got [$3]"; FAIL=$((FAIL + 1)); fi; }
cd "$T" && git init -q . || exit 1
K="$T/.git/wf-locks"

# Each turn takes the lock, checks nobody else is inside, and exits at once, so
# the next waiter meets a dead owner.
turn() {
  bash -c 'source "$1"; export LV_LOCK_TIMEOUT=600; sleep() { command sleep 0.01; }
    wf_lock_acquire t 2>> err || { echo timeout >> ev; exit 1; }
    ( set -C; : > inside ) 2>/dev/null || echo overlap >> ev
    echo turn >> ev; command sleep 0.00$((RANDOM % 5)); rm -f inside' turn "$L"
}
: > ev
for _ in $(seq 1 40); do for _ in 1 2 3 4 5 6 7 8; do turn & done; wait; rm -f inside; done
eq "8 at once, 40 times: every turn is taken" 320 "$(grep -c turn ev)"
eq "…and no two hold the lock together" 0 "$(grep -c overlap ev)"

# Ubuntu 26.04's mkdir can tell two callers they both made the folder. This one
# always does.
yes_twice() { ( . "$(dirname "$L")/lv-portable.sh"; mkdir() { command mkdir "$@" 2>/dev/null || [ -d "$1" ]; }; "$@" ) && echo yes || echo no; }
eq "a mkdir that says yes twice: the first caller has it" yes "$(yes_twice lv_mkdir_new d)"
eq "…the second does not" no "$(yes_twice lv_mkdir_new d)"
yes_twice lv_rmdir_new d >/dev/null
eq "…and once it is given back, the next one does" yes "$(yes_twice lv_mkdir_new d)"
eq "no script takes a lock with plain mkdir" "" "$(grep -nE '(if|until|while|;|!|\|\||&&) *mkdir "\$[^"]*" 2>/dev/null' "$(dirname "$L")"/*.sh | grep -v 'lv_mkdir_new()')"

stale() { rm -rf "$K"; mkdir -p "$K/t"; echo "$1" > "$K/t/pid"; echo "$2" > "$K/t/ts"; }
get() { LV_LOCK_TIMEOUT="${1:-3}" "$L" run t -- echo got 2>&1; }
( exit 0 ) & dead=$!; wait "$dead"
stale "$dead" "$(date +%s)"
eq "a dead owner's lock is reclaimed" "lv-lock(t): reclaiming — owner PID $dead is dead got" "$(get | tr '\n' ' ' | sed 's/ $//')"
stale $$ 1
eq "one past its TTL too" 1 "$(get | grep -c '^got')"
stale $$ "$(date +%s)"
eq "a live owner's is not" 0 "$(get 1 | grep -c '^got')"
stale "$dead" "$(date +%s)"; mkdir "$K/t.reclaim"
eq "while another process reclaims, this one waits" 0 "$(get 1 | grep -c '^got')"
touch -t 202001010000 "$K/t.reclaim"
eq "a reclaimer that died is not waited for" 1 "$(get 5 | grep -c '^got')"

echo ""; echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
