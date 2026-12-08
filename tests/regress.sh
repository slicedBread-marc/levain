#!/usr/bin/env bash
# regress.sh — lv-regress.sh, the one full suite on the release tip that
# testMode: relaxed moves the stages' coverage into (the coordinator's LVI-074,
# phase 3): when it is due, that it runs alone and in its own worktree, and
# that the daemon's sweep starts it.
#
# Usage: ./tests/regress.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PASS=0
FAIL=0
TEST_DIR=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$TEST_DIR"' EXIT

ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want [$2], got [$3]"; fi; }
has() { if printf '%s\n' "$2" | grep -qE -- "$3"; then ok "$1"; else bad "$1" "no /$3/ in: $2"; fi; }
section() { echo ""; echo "── $1"; }

SD="$TEST_DIR/scripts"
cp -R "${LV_TEST_SCRIPT_DIR:-$REPO_ROOT/scripts/v2.00}" "$SD"
REG="$SD/lv-regress.sh"
export LV_TZ=UTC LV_SUITE_WAIT_NO_CAFFEINATE=1
unset LV_REGRESS_NOW

RUNS="$TEST_DIR/runs"; : > "$RUNS"
FAILFLAG="$TEST_DIR/fail"; HANG="$TEST_DIR/hang"; QUIET="$TEST_DIR/quiet"

git init -q --bare "$TEST_DIR/origin.git"
R="$TEST_DIR/repo"
git init -q -b develop "$R"; cd "$R" || exit 1
git config user.email t@t.com; git config user.name T
git remote add origin "$TEST_DIR/origin.git"
printf '.claude/\nrelease-branches/\n' > .gitignore
mkdir -p .claude plans
printf '| ID | Slug | State | Priority | Branch | Updated | WF | Tags | Deps |\n|-|-|-|-|-|-|-|-|-|\n\n<!-- Counter: 1 -->\n' > plans/REGISTRY.md

cat > "$TEST_DIR/suite.sh" <<SUITE
pwd -P >> "$RUNS"
while [ -f "$HANG" ]; do sleep 0.2; done
[ -f "$QUIET" ] && { echo "1 test files matched the specified pattern"; exit 0; }
[ -f "$FAILFLAG" ] && { echo "Failed: 1"; exit 1; }
echo "Passed: 5"
SUITE
cfg() {   # cfg <tier> <testMode> [regression yaml]
  cat > "$R/levain.yml" <<YML
build_command: "true"
test_command: "bash $TEST_DIR/suite.sh"
test_exclude_e2e: ""
suiteToolchain:
  - "echo fixed"
orchestrator:
  enabled: true
projectProfile:
  tier: $1
  testMode: $2
${3:-}
YML
}
cfg pre-launch relaxed
git add -A; git commit -qm base

ship() {   # a commit that reaches origin/release
  echo "$1" > app.txt; git add -A; git commit -qm "$1"
  git push -q origin develop:release; git fetch -q origin
}
runs() { wc -l < "$RUNS" | tr -d ' '; }
ST="$R/.claude/orchestrator/regression"
field() { "$REG" --status | sed -n "s/^REGRESS_$1=//p"; }
settle() {   # wait for a started run to finish
  local n=0
  sleep 0.3
  while [ "$n" -lt 150 ] && { [ -d "$ST/lock" ] || [ "$(field LAST_RESULT)" = running ]; }; do sleep 0.2; n=$((n + 1)); done
}
hang() { touch "$HANG"; }
wait_runs() { local n=0; while [ "$(runs)" -lt "$1" ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n + 1)); done; }
at() { date -j -u -f '%Y-%m-%d %H:%M:%S' "$1:00" +%s 2>/dev/null || date -u -d "$1:00" +%s; }
due_at() { LV_REGRESS_NOW=$(at "$1") "$REG" --due || echo no; }
tick_at() { LV_REGRESS_NOW=$(at "$1") "$REG" --tick; settle; }

# ═══════════════════════════════════════════════════════════════════════
section "No release branch: nothing to run"
"$REG" >/dev/null 2>&1; assert_eq "on demand says so" 2 "$?"
assert_eq "and nothing is due" no "$("$REG" --due || echo no)"

section "The schedule"
ship one
"$REG" --status >/dev/null; assert_eq "an untested tip has no verdict" 2 "$?"
assert_eq "--due starts nothing" "nightly:0" "$(due_at '2026-12-08 09:00'):$(runs)"
tick_at '2026-12-08 09:00' >/dev/null
assert_eq "a due tick runs the suite once, in its own worktree" "$R/release-branches/regress" "$(cat "$RUNS")"
"$REG" --status >/dev/null; assert_eq "the tip is green" 0 "$?"
assert_eq "the worktree is detached at the release tip" ":$(git rev-parse origin/release)" \
  "$(git -C release-branches/regress branch --show-current):$(git -C release-branches/regress rev-parse HEAD)"
tick_at '2026-12-09 02:01' >/dev/null
assert_eq "a slot with nothing new to test runs nothing" 1 "$(runs)"
ship two
assert_eq "a commit after that slot waits for the next one" no "$(due_at '2026-12-09 08:59')"
has "unless the last green run is older than maxAge" "$(due_at '2026-12-09 09:30')" '^overdue: last green run 1d ago'
assert_eq "the next slot is due at its hour" "no:nightly" \
  "$(cfg pre-launch relaxed 'regression:
  maxAge: 3d'; due_at '2026-12-10 01:59'):$(due_at '2026-12-10 02:00')"
cfg pre-launch relaxed 'regression:
  at: "23:30"
  maxAge: 90m'
has "maxAge takes minutes" "$(due_at '2026-12-08 10:31')" '^overdue'
assert_eq "at moves the slot" "nightly" "$(due_at '2026-12-09 23:30')"
cfg pre-launch relaxed

section "Red is remembered; no verdict is retried at the next slot"
touch "$FAILFLAG"
tick_at '2026-12-10 02:00' >/dev/null
"$REG" --status >/dev/null; assert_eq "the tip is red" "1:red" "$?:$(field LAST_RESULT)"
assert_eq "a red tip is not run again by the daemon" no "$(due_at '2026-12-14 12:00')"
rm -f "$FAILFLAG"; ship three
has "a fix landing on release is, at once when green is old" "$(due_at '2026-12-10 12:00')" '^overdue'
touch "$QUIET"
tick_at '2026-12-10 12:00' >/dev/null
"$REG" --status >/dev/null; assert_eq "an inconclusive run is no verdict" "2:inconclusive" "$?:$(field LAST_RESULT)"
assert_eq "not retried on the next tick, but at the next slot" "no:nightly" \
  "$(due_at '2026-12-10 12:01'):$(due_at '2026-12-11 02:00')"
rm -f "$QUIET"

section "One suite at a time"
before=$(runs); hang
h=$("$SD/lv-suite-run.sh" --label other --no-reuse --detach 2>/dev/null | sed -n 's/^SUITE_HANDLE=//p')
wait_runs $((before + 1))
tick_at '2026-12-11 02:00' >/dev/null
assert_eq "a tick while another suite runs starts nothing" $((before + 1)) "$(runs)"
assert_eq "and the slot is not spent" nightly "$(due_at '2026-12-11 02:01')"
out=$("$REG" --no-reuse 2>&1); rc=$?
assert_eq "on demand is queued" "3:requested" "$rc:$("$REG" --due)"
has "and names the suite in the way" "$out" 'Another suite is running \(other\)'
rm -f "$HANG"; "$SD/lv-suite-wait.sh" "$h" --timeout 30 >/dev/null 2>&1
"$REG" --tick >/dev/null; settle
assert_eq "the next tick takes the request, --no-reuse and all" "$((before + 2)):green:no" \
  "$(runs):$(field LAST_RESULT):$([ -f "$ST/requested" ] && echo yes || echo no)"

printf 'SUITE_LABEL=ghost\nSUITE_PID=%s\n' "$$" > .claude/orchestrator/logs/suite-ghost-1.log.meta
out=$("$REG" 2>&1); rc=$?; settle
assert_eq "a killed suite's leftover receipt is not a running one" 0 "$rc"
assert_eq "a tree already measured reuses its receipt" $((before + 2)) "$(runs)"

hang; "$REG" --no-reuse >/dev/null; wait_runs $((before + 3))
out=$("$REG" --no-reuse 2>&1); rc=$?
assert_eq "a second regression is not started beside the first" "0:$((before + 3))" "$rc:$(runs)"
has "and says so" "$out" "already running"
kill -9 "$(cat "$ST/lock/pid")"; rm -f "$HANG"; sleep 1
assert_eq "a killed run reads as died, and does not hold the lock" "died:no" "$(field LAST_RESULT):$(field RUNNING)"
"$REG" >/dev/null; n=0; while [ "$(field LAST_RESULT)" != green ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n+1)); done
assert_eq "and the next one runs" green "$(field LAST_RESULT)"
settle

section "The worktree is this script's own or it is left alone"
ship four
git -C release-branches/regress checkout -q -b by-hand; echo mine > release-branches/regress/mine.txt
"$REG" >/dev/null 2>&1; settle
assert_eq "one somebody put on a branch is not touched" "error:mine" \
  "$(field LAST_RESULT):$(cat release-branches/regress/mine.txt)"
git worktree remove --force release-branches/regress; git branch -qD by-hand
mkdir -p release-branches/regress; echo dirty >> app.txt
"$REG" >/dev/null 2>&1; settle
assert_eq "a plain directory there never resets the develop checkout" "error:dirty" "$(field LAST_RESULT):$(tail -1 app.txt)"
git checkout -q -- app.txt; rmdir release-branches/regress

section "The daemon's sweep starts it"
rm -rf "$ST"; before=$(runs)
out=$("$SD/lv-orchestrate.sh" --sweep --dry-run 2>&1)
has "a dry run says so" "$out" "would start the regression \(nightly\)"
assert_eq "and leaves no trace" "$before:no" "$(runs):$([ -e "$ST/slot" ] && echo yes || echo no)"
out=$("$SD/lv-orchestrate.sh" --sweep 2>&1); settle
has "a sweep starts it" "$out" "regression started \(nightly\)"
assert_eq "and it goes green" green "$(field LAST_RESULT)"
has "on the record" "$(cat .claude/orchestrator/events.log)" "regression.*green"
for off in "pre-launch strict" "governed relaxed"; do
  # shellcheck disable=SC2086
  cfg $off
  rm -rf "$ST"; before=$(runs)
  out=$("$SD/lv-orchestrate.sh" --sweep 2>&1); sleep 0.3
  assert_eq "$off: no schedule" "$before:0" "$(runs):$(printf '%s' "$out" | grep -c regression)"
done
"$REG" --no-reuse >/dev/null; settle
assert_eq "on demand works under strict" "$((before + 1)):green" "$(runs):$(field LAST_RESULT)"

echo ""
echo "regress: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
