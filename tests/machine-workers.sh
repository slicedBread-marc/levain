#!/usr/bin/env bash
# machine-workers.sh — machine-wide worker slots (the coordinator's LVI-106).
#
#   1. The pool's size: LV_MACHINE_WORKERS, then the operator's
#      orchestrator.machineWorkers, then max(4, cores / 2).
#   2. wf_worker_slot_take: a slot per worker, none past the count, a dead
#      holder reaped, the worker's pid set on the slot.
#   3. Deploy, then release, then the rest: a waiting mark from another
#      project's refused deploy keeps lower-priority spawns off a freed slot,
#      not its own project's, and not once it is five minutes old.
#   4. lv-spawn.sh holds a slot for the worker's life, exits 4 when none is
#      free, and a person's foreground run goes ahead with a warning.
#
# The usage-limit hold's machine-wide half is in tests/orchestrator.sh.
#
# Usage: ./tests/machine-workers.sh     Exit 0 if all pass, 1 on any failure.

set -uo pipefail
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$REPO_ROOT/scripts/v2.00"
PASS=0; FAIL=0
TEST_DIR=$(cd "$(mktemp -d)" && pwd -P)
export XDG_CACHE_HOME="$TEST_DIR/xdg-cache"
export LV_OPERATOR_CONFIG="$TEST_DIR/operator.yml"
SLEEPERS=()
cleanup() {
  for p in "${SLEEPERS[@]+"${SLEEPERS[@]}"}"; do kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; done
  rm -rf "$TEST_DIR" 2>/dev/null || { sleep 1; rm -rf "$TEST_DIR"; }
}
trap cleanup EXIT
ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want [$2], got [$3]"; fi; }
assert_has() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1" "no [$2] in: $(printf '%s' "$3" | head -c 400)" ;; esac; }
unset LV_UNATTENDED LV_ROLE LV_ARTIFACT LV_MACHINE_WORKERS LV_MACHINE_MAX_LOAD LV_MACHINE_LOAD

C="$TEST_DIR/client"; git init -q -b develop "$C"; cd "$C" || exit 1
git config user.email t@t; git config user.name t
printf 'project_slug: "mw"\norchestrator:\n  enabled: true\n' > levain.yml
mkdir -p plans/PLN-002-b plans/PLN-003-c bugs/open; printf '.claude/\n' > .gitignore
{
  printf '# Plan Registry\n\n| ID | Slug | State | Priority | Branch | Updated | WF | Tags | Deps |\n|-|-|-|-|-|-|-|-|-|\n'
  printf '| PLN-002 | b | ready | — | — | 2026-12-01 | 16.110.0 | — | — |\n'
  printf '| PLN-003 | c | ready | — | — | 2026-12-01 | 16.110.0 | — | — |\n'
  printf '\n<!-- Counter: 9 -->\n'
} > plans/REGISTRY.md
printf '# b\n' > plans/PLN-002-b/plan.md; printf '# c\n' > plans/PLN-003-c/plan.md
git add -A; git commit -qm init
# shellcheck source=../scripts/v2.00/lv-orch-lib.sh
source "$S/lv-orch-lib.sh"
D=$(wf_slot_dir workers)
held() { ls -d "$D"/slot-* 2>/dev/null | wc -l | xargs; }
sleeper() { sleep 300 & SLEEPERS+=("$!"); LAST_SLEEPER=$!; }

echo "1. How many"
cores=$(getconf _NPROCESSORS_ONLN 2>/dev/null || sysctl -n hw.ncpu)
want=$(( cores / 2 )); [ "$want" -ge 4 ] || want=4
assert_eq "default: max(4, cores / 2)" "$want" "$(wf_slot_count workers)"
printf 'orchestrator:\n  machineWorkers: 8\n' > "$LV_OPERATOR_CONFIG"
assert_eq "the operator's orchestrator.machineWorkers" "8" "$(wf_slot_count workers)"
assert_eq "LV_MACHINE_WORKERS wins" "2" "$(LV_MACHINE_WORKERS=2 wf_slot_count workers)"
assert_eq "the pool lives in the user's cache, not a project" "$XDG_CACHE_HOME/levain/worker-slots" "$D"

echo "2. Taking slots"
export LV_MACHINE_WORKERS=2
a=$(wf_worker_slot_take alpha implement PLN-001); rc=$?
assert_eq "a free slot is taken" "0:$D/slot-0" "$rc:$a"
assert_has "it names the project and the work" "stage=implement PLN-001" "$(cat "$a/info")"
sleeper; wf_worker_slot_pid "$a" "$LAST_SLEEPER"
assert_eq "the worker's pid holds it" "pid=$LAST_SLEEPER" "$(grep '^pid=' "$a/info")"
b=$(wf_worker_slot_take beta verify PLN-007); sleeper; wf_worker_slot_pid "$b" "$LAST_SLEEPER"
out=$(wf_worker_slot_take gamma implement PLN-004); rc=$?
assert_eq "none past the count" "1:all 2 machine worker slots are held" "$rc:$out"
kill "$LAST_SLEEPER" 2>/dev/null; wait "$LAST_SLEEPER" 2>/dev/null
c=$(wf_worker_slot_take gamma implement PLN-004); rc=$?
assert_eq "a dead holder's slot is reaped and taken" "0:$D/slot-1" "$rc:$c"
assert_has "the status lists the holders" "holder	alpha	implement PLN-001" "$(wf_slot_status workers)"
rm -rf "$D"/slot-*

echo "2b. The load gate (LVI-112)"
rm -f "$LV_OPERATOR_CONFIG"
assert_eq "no limit set: never held" "1:" "$(o=$(LV_MACHINE_LOAD=99 wf_load_held); echo "$?:$o")"
printf 'orchestrator:\n  maxLoad: 18\n' > "$LV_OPERATOR_CONFIG"
assert_eq "under the limit: not held" "1" "$(LV_MACHINE_LOAD=17.90 wf_load_held >/dev/null; echo $?)"
assert_eq "the real load parses as a number" "yes" "$([[ "$(wf_machine_load)" =~ ^[0-9]+[.,][0-9]+$ ]] && echo yes)"
x=$(LV_MACHINE_LOAD=40.5 wf_worker_slot_take alpha implement PLN-001); rc=$?
assert_eq "past it, the first worker still starts" "0:$D/slot-0" "$rc:$x"
sleeper; wf_worker_slot_pid "$x" "$LAST_SLEEPER"
out=$(LV_MACHINE_LOAD=40.5 wf_worker_slot_take beta deploy DEPLOY); rc=$?
assert_eq "a second does not, and says why" "1:the machine load is 40.5, past the limit of 18" "$rc:$out"
assert_eq "a held deploy keeps its place" "true" "$([ -f "$D/waiting/0-beta" ] && echo true || echo false)"
rm -f "$D"/waiting/*
assert_eq "once the load drops it starts" "0" "$(LV_MACHINE_LOAD=5 wf_worker_slot_take beta verify PLN-007 >/dev/null; echo $?)"
rm -rf "$D"/slot-*; rm -f "$LV_OPERATOR_CONFIG"

echo "3. Deploy, then release, then the rest"
export LV_MACHINE_WORKERS=1
x=$(wf_worker_slot_take alpha implement PLN-001); sleeper; wf_worker_slot_pid "$x" "$LAST_SLEEPER"
out=$(wf_worker_slot_take beta deploy DEPLOY); rc=$?
assert_eq "a deploy finds the machine full" "1" "$rc"
assert_eq "and leaves a waiting mark" "true" "$([ -f "$D/waiting/0-beta" ] && echo true || echo false)"
rm -rf "$x"
out=$(wf_worker_slot_take gamma implement PLN-004); rc=$?
assert_eq "another project's implement leaves the freed slot to it" "1" "$rc"
assert_has "and says who goes first" "a deploy for beta is waiting" "$out"
out=$(wf_worker_slot_take beta verify PLN-009); rc=$?
assert_eq "the waiting project's own spawns are not held back by its mark" "0" "$rc"
rm -rf "$D"/slot-*
wf_worker_slot_take beta deploy DEPLOY >/dev/null; rc=$?
assert_eq "the deploy takes the slot" "0" "$rc"
assert_eq "and clears its mark" "false" "$([ -f "$D/waiting/0-beta" ] && echo true || echo false)"
rm -rf "$D"/slot-*
: > "$D/waiting/1-beta"; touch -t "$(date -v-10M +%Y%m%d%H%M 2>/dev/null || date -d '-10 minutes' +%Y%m%d%H%M)" "$D/waiting/1-beta"
out=$(wf_worker_slot_take gamma implement PLN-004); rc=$?
assert_eq "a mark older than five minutes is dropped" "0:false" "$rc:$([ -f "$D/waiting/1-beta" ] && echo true || echo false)"
rm -rf "$D"/slot-* "$D"/waiting/*

echo "4. lv-spawn.sh"
STUB_BIN="$TEST_DIR/bin"; mkdir -p "$STUB_BIN"
# The stub worker runs until the test drops its stop file.
printf '#!/usr/bin/env bash\n[ -n "${STUB_HOLD:-}" ] && while [ ! -f "%s/stop" ]; do sleep 0.1; done\nexit 0\n' "$TEST_DIR" > "$STUB_BIN/claude"
chmod +x "$STUB_BIN/claude"
export PATH="$STUB_BIN:$PATH" LV_MACHINE_WORKERS=1
out=$(STUB_HOLD=1 "$S/lv-spawn.sh" implement PLN-002-b 2>&1); rc=$?
assert_eq "a background worker spawns" "0" "$rc"
wpid=$(cat .claude/orchestrator/logs/002-implement.pid 2>/dev/null)
assert_eq "and holds the slot by its own pid" "pid=$wpid" "$(grep '^pid=' "$D"/slot-0/info 2>/dev/null)"
out=$("$S/lv-spawn.sh" implement PLN-003-c 2>&1); rc=$?
assert_eq "the next spawn finds none: exit 4" "4" "$rc"
assert_has "and says the next sweep tries again" "all 1 machine worker slots are held — not spawning implement for PLN-003; the next sweep tries again" "$out"
assert_eq "nothing was claimed for it" "false" "$([ -f .claude/orchestrator/logs/003-implement.pid ] && echo true || echo false)"
out=$("$S/lv-spawn.sh" implement PLN-003-c --foreground 2>&1); rc=$?
assert_eq "a person's foreground run goes ahead" "0" "$rc"
assert_has "with a warning" "WARNING — all 1 machine worker slots are held" "$out"
touch "$TEST_DIR/stop"
for _ in $(seq 1 100); do [ -d "$D/slot-0" ] || break; sleep 0.1; done
assert_eq "a worker that ends gives its slot back itself" "0" "$(held)"
out=$("$S/lv-spawn.sh" implement PLN-003-c 2>&1); rc=$?
assert_eq "and the next spawn takes it" "0" "$rc"
for _ in $(seq 1 100); do [ -d "$D/slot-0" ] || break; sleep 0.1; done

echo
echo "Passed: $PASS   Failed: $FAIL"
[ "$FAIL" -eq 0 ]
