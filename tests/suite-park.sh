#!/usr/bin/env bash
# suite-park.sh — a spawned worker parks on a suite instead of holding a
# model session open; the daemon resumes it on a verdict (a client's LVI-073).
#
#   1. lv-suite-wait.sh --park: unchanged without LV_WORKER_SESSION; with it,
#      a running suite writes a park record, prints SUITE_PARKED, exits 4; a
#      finished suite returns its verdict.
#   2. Nothing else is spawned for a parked item.
#   3. The sweep checks the handle without a model; on a verdict it resumes the
#      same session with the receipt; lv-tray shows the parked worker.
#   4. A failed resume starts a fresh worker with the handle and receipt.
#   5. A park older than 3 hours files an lv-issue and frees the item.
#
# Usage: ./tests/suite-park.sh   Exit 0 if all pass, 1 on any failure.

set -uo pipefail
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$REPO_ROOT/scripts/v2.00"
PASS=0; FAIL=0
TEST_DIR=$(mktemp -d)
export XDG_CACHE_HOME="$TEST_DIR/xdg-cache"   # machine worker slots and the usage hold (LVI-106)
cleanup() { [ -z "${KEEP:-}" ] && rm -rf "$TEST_DIR"; return 0; }
trap cleanup EXIT
ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want [$2], got [$3]"; fi; }
assert_has() { if printf '%s' "$3" | grep -F -- "$2" >/dev/null; then ok "$1"; else bad "$1" "no [$2] in: $(printf '%s' "$3" | head -c 600)"; fi; }
unset LV_UNATTENDED LV_ROLE LV_ARTIFACT LV_WORKER_SESSION LV_SECURITY_TICK
export LV_SUITE_WAIT_NO_CAFFEINATE=1 LV_HOUSEKEEP=0
export LV_CLAUDE_PROJECTS="$TEST_DIR/projects"

C="$TEST_DIR/client"; git init -q -b develop "$C"; cd "$C" || exit 1
git config user.email t@t; git config user.name t
printf 'project_slug: "sp"\norchestrator:\n  enabled: true\n' > levain.yml
mkdir -p plans/PLN-004-p bugs/open; printf '.claude/\n' > .gitignore
{
  printf '# Plan Registry\n\n| ID | Slug | State | Priority | Branch | Updated | WF | Tags | Deps |\n|-|-|-|-|-|-|-|-|-|\n'
  printf '| PLN-004 | p | testing | — | — | 2026-12-01 | 16.88.0 | — | — |\n'
  printf '\n<!-- Counter: 9 -->\n'
} > plans/REGISTRY.md
printf '# p\n' > plans/PLN-004-p/plan.md
git add -A; git commit -qm init
ORCH="$C/.claude/orchestrator"; mkdir -p "$ORCH/logs"
H="$TEST_DIR/suite.log"; : > "$H"

echo "1. lv-suite-wait.sh --park"
"$S/lv-suite-wait.sh" "$H" --park --timeout 1 >/dev/null 2>&1; rc=$?
assert_eq "attended (no LV_WORKER_SESSION): --park changes nothing, still exit 3" "3" "$rc"
out=$(LV_WORKER_SESSION=sess-1 LV_ROLE=test LV_ARTIFACT=PLN-004-p LV_WORKER_MODEL=haiku "$S/lv-suite-wait.sh" "$H" --park); rc=$?
assert_eq "a spawned worker on a running suite parks: exit 4" "4" "$rc"
assert_has "…printing SUITE_PARKED <handle>" "SUITE_PARKED $H" "$out"
pf="$ORCH/parked/004-test.park"
assert_has "…and the park record names the session" "PARK_SESSION=sess-1" "$(cat "$pf" 2>/dev/null)"
assert_has "…the role and the artifact" "PARK_ARTIFACT=PLN-004-p" "$(cat "$pf" 2>/dev/null)"

echo "2. nothing else is spawned for a parked item"
out=$("$S/lv-spawn.sh" test PLN-004-p 2>&1); rc=$?
assert_eq "lv-spawn.sh refuses: exit 2" "2" "$rc"
assert_has "…saying it is parked" "parked on a suite" "$out"

echo "3. the sweep resumes on a verdict"
STUB_BIN="$TEST_DIR/bin"; mkdir -p "$STUB_BIN"
cat > "$STUB_BIN/claude" <<STUB
#!/usr/bin/env bash
echo "ARGS: \$*" >> "$TEST_DIR/claude.log"
case " \$* " in *" --resume "*) [ -f "$TEST_DIR/resume-fails" ] && exit 1 ;; esac
exit 0
STUB
chmod +x "$STUB_BIN/claude"
export PATH="$STUB_BIN:$PATH"
: > "$TEST_DIR/claude.log"
"$S/lv-orchestrate.sh" --sweep >/dev/null 2>&1; sleep 1
assert_eq "a running suite: no model is started" "" "$(cat "$TEST_DIR/claude.log")"
assert_eq "…and the record stays" "true" "$([ -f "$pf" ] && echo true || echo false)"
tray=$("$S/lv-tray.sh" 2>/dev/null)
assert_has "lv-tray shows the parked worker" "parked on suite" "$tray"
printf 'SUITE_RESULT=pass (12 tests)\n' > "$H.status"
waitw() { for _ in $(seq 1 50); do [ -s "$TEST_DIR/claude.log" ] && ! ls "$ORCH"/logs/*-test.pid >/dev/null 2>&1 && break; sleep 0.2; done; }
"$S/lv-orchestrate.sh" --sweep >/dev/null 2>&1; waitw
log=$(cat "$TEST_DIR/claude.log")
assert_has "a verdict resumes the same session" "--resume sess-1" "$log"
assert_has "…with the receipt" "Suite $H finished: SUITE_RESULT=pass (12 tests)" "$log"
assert_eq "…and the park record is gone" "false" "$([ -f "$pf" ] && echo true || echo false)"
assert_has "…logged as a resume" "test resumes session sess-1" "$(cat "$ORCH/events.log")"

echo "4. a failed resume starts a fresh worker"
# The sweep above may also have dispatched an ordinary test worker once the
# park was lifted; a resume waits for it like any other spawn.
for _ in $(seq 1 50); do ls "$ORCH"/logs/*-test.pid >/dev/null 2>&1 || break; sleep 0.2; done
: > "$TEST_DIR/claude.log"; touch "$TEST_DIR/resume-fails"
: > "$TEST_DIR/other.log"
LV_WORKER_SESSION=sess-2 LV_ROLE=test LV_ARTIFACT=PLN-004-p "$S/lv-suite-wait.sh" "$TEST_DIR/other.log" --park >/dev/null 2>&1
printf 'SUITE_RESULT=fail (2 failed)\n' > "$TEST_DIR/other.log.status"
"$S/lv-orchestrate.sh" --sweep >/dev/null 2>&1
for _ in $(seq 1 50); do [ "$(grep -c '^ARGS' "$TEST_DIR/claude.log")" -ge 2 ] && break; sleep 0.2; done
log=$(cat "$TEST_DIR/claude.log")
assert_has "the resume is tried first" "--resume sess-2" "$log"
assert_has "…then a fresh worker under a new session" "--session-id" "$(sed -n 2p "$TEST_DIR/claude.log")"
assert_has "…whose prompt carries the handle and the receipt" "Suite $TEST_DIR/other.log finished: SUITE_RESULT=fail (2 failed)" "$(sed -n '/--session-id/,$p' "$TEST_DIR/claude.log")"
rm -f "$TEST_DIR/resume-fails"
for _ in $(seq 1 50); do ls "$ORCH"/logs/*-test.pid >/dev/null 2>&1 || break; sleep 0.2; done

echo "5. a park older than 3 hours is dropped"
: > "$TEST_DIR/stuck.log"
LV_WORKER_SESSION=sess-3 LV_ROLE=test LV_ARTIFACT=PLN-004-p "$S/lv-suite-wait.sh" "$TEST_DIR/stuck.log" --park >/dev/null 2>&1
old_park() { sed -i.bak "s/^PARK_AT=.*/PARK_AT=$(( $(date +%s) - 10801 ))/" "$pf"; rm -f "$pf.bak"; }
old_park; echo "SUITE_QUEUED=behind another" > "$TEST_DIR/stuck.log.queued"
"$S/lv-orchestrate.sh" --sweep >/dev/null 2>&1
assert_eq "one still waiting for its slot is kept (a client's LVI-010)" "true" "$([ -f "$pf" ] && echo true || echo false)"
assert_eq "…its clock starting again" "true" "$([ $(( $(date +%s) - $(sed -n 's/^PARK_AT=//p' "$pf") )) -lt 60 ] && echo true || echo false)"
rm -f "$TEST_DIR/stuck.log.queued"; old_park
: > "$TEST_DIR/claude.log"
"$S/lv-orchestrate.sh" --sweep >/dev/null 2>&1; sleep 1
assert_eq "the record is removed, freeing the item" "false" "$([ -f "$pf" ] && echo true || echo false)"
assert_has "…an lv-issue is filed" "still running after" "$(cat WORKFLOW-ISSUES.md 2>/dev/null)"
assert_has "…and the event says so" "park dropped after" "$(cat "$ORCH/events.log")"

echo "6. a verdict already in is returned, not parked"
out=$(LV_WORKER_SESSION=sess-4 LV_ROLE=test LV_ARTIFACT=PLN-004-p "$S/lv-suite-wait.sh" "$H" --park); rc=$?
assert_eq "exit 0 on a pass" "0" "$rc"
assert_has "…with the verdict" "SUITE_RESULT=pass" "$out"

echo "7. a worker's exit drops its own claim, not one it handed over (a client's LVI-074)"
rm -f "$pf"; for _ in $(seq 1 50); do ls "$ORCH"/logs/*-test.pid >/dev/null 2>&1 || break; sleep 0.2; done
sleep 60 & other=$!
cat > "$STUB_BIN/claude" <<STUB
#!/usr/bin/env bash
sleep 1   # lv-spawn.sh stamps the claim with this pid just after the launch
f=\$(ls "$ORCH"/claims/*/.wf-claim | head -1)
[ -f "$TEST_DIR/hand-over" ] && sed -i.bak "2s/.*/$other/" "\$f"
sed -n 2p "\$f" > "$TEST_DIR/held-during"
STUB
for mode in keep hand-over; do
  rm -f "$ORCH"/claims/*/.wf-claim* "$TEST_DIR/hand-over" "$TEST_DIR/held-during"; [ $mode = hand-over ] && : > "$TEST_DIR/hand-over"
  "$S/lv-spawn.sh" test PLN-004-p >/dev/null 2>&1
  for _ in $(seq 1 50); do [ -s "$TEST_DIR/held-during" ] && ! ls "$ORCH"/logs/*-test.pid >/dev/null 2>&1 && break; sleep 0.2; done; sleep 0.5
  [ $mode = keep ] && want="" || want="$other"
  assert_eq "$mode: the worker ran under a claim" true "$([ -s "$TEST_DIR/held-during" ] && echo true || echo false)"
  assert_eq "$mode: what is left once it exits" "$want" "$(cat "$ORCH"/claims/*/.wf-claim 2>/dev/null | sed -n 2p)"
done
kill "$other" 2>/dev/null; wait "$other" 2>/dev/null

echo ""
echo "suite-park: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
