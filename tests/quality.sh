#!/usr/bin/env bash
# quality.sh — the pipeline measuring itself.
#
#   1. lv-registry-update.sh writes exactly one `transition` event per committed
#      transition, and none when the commit fails (a client's LVI-074).
#   2. lv-bug-new.sh --regresses writes **Regresses:** (LVI-075).
#   3. lv-quality.sh over a fixture events.log and bugs tree: escape rate,
#      security escape rate, fix cycles, time in state, verify clean-pass rate,
#      --summary, and --roll --if-due (LVI-075).
#
# Usage: ./tests/quality.sh   Exit 0 if all pass, 1 on any failure.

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
unset LV_UNATTENDED LV_ROLE

C="$TEST_DIR/client"; git init -q -b develop "$C"; cd "$C" || exit 1
git config user.email t@t; git config user.name "Op Erator"
printf 'project_slug: "q"\n' > levain.yml
mkdir -p plans/PLN-001-a plans/PLN-002-b bugs/open .claude/orchestrator
printf '.claude/orchestrator/\n' > .gitignore
{
  printf '# Plan Registry\n\n| ID | Slug | State | Priority | Branch | Updated | WF | Tags | Deps |\n|-|-|-|-|-|-|-|-|-|\n'
  printf '| PLN-001 | a | ready | — | — | 2026-12-01 | 16.0.0 | — | — |\n'
  printf '| PLN-002 | b | ready | — | — | 2026-12-01 | 16.0.0 | — | — |\n'
  printf '\n<!-- Counter: 10 -->\n'
} > plans/REGISTRY.md
printf '# a\n' > plans/PLN-001-a/plan.md; printf '# b\n' > plans/PLN-002-b/plan.md
git add -A; git commit -qm init
EV=.claude/orchestrator/events.log
tcount() { grep -c "	transition	$1	" "$EV" 2>/dev/null | tr -d ' ' || true; }

echo "1. transition events (LVI-074)"
"$S/lv-registry-update.sh" PLN-001 ready active --commit "implement(PLN-001-a): start" >/dev/null 2>&1
assert_eq "a committed transition writes exactly one line" "1" "$(tcount PLN-001)"
assert_has "…as <from>→<to> <who>" "transition	PLN-001	ready→active human:Op_Erator" "$(cat "$EV")"
LV_UNATTENDED=1 LV_ROLE=implement "$S/lv-registry-update.sh" PLN-001 active verify --commit "implement(PLN-001-a): to verify" >/dev/null 2>&1
assert_has "a worker's transition names its role" "transition	PLN-001	active→verify worker:implement" "$(cat "$EV")"
printf '#!/bin/sh\nexit 1\n' > .git/hooks/pre-commit; chmod +x .git/hooks/pre-commit
"$S/lv-registry-update.sh" PLN-002 ready active --commit "implement(PLN-002-b): start" >/dev/null 2>&1; rc=$?
assert_eq "…the failed commit is reported" "1" "$([ "$rc" -ne 0 ] && echo 1 || echo 0)"
assert_eq "a failed commit writes no transition" "0" "$(tcount PLN-002)"
rm -f .git/hooks/pre-commit; git checkout -q -- plans/REGISTRY.md 2>/dev/null; git reset -q

echo "2. --regresses (LVI-075)"
eval "$("$S/lv-bug-new.sh" "security: reset link trusts Host" --severity High --regresses PLN-001 --source agent:lv-verify 2>/dev/null)"
assert_has "bug.md records the plan it escaped from" "> **Regresses:** PLN-001" "$(cat "$BUG_DIR/bug.md")"
out=$("$S/lv-bug-new.sh" "x" --regresses sometime 2>&1); rc=$?
assert_eq "anything but PLN-NNN, pre-existing or unknown is refused" "1" "$rc"
eval "$("$S/lv-bug-new.sh" "old defect" --regresses pre-existing 2>/dev/null)"
assert_has "pre-existing is accepted" "> **Regresses:** pre-existing" "$(cat "$BUG_DIR/bug.md")"
eval "$("$S/lv-bug-new.sh" "plain" 2>/dev/null)"
if grep -q "Regresses" "$BUG_DIR/bug.md"; then bad "no flag, no field"; else ok "no flag, no field"; fi

echo "3. lv-quality.sh over a fixture events.log and bugs tree (LVI-075)"
Q="$TEST_DIR/q"; git init -q -b develop "$Q"; cd "$Q" || exit 1
git config user.email t@t; git config user.name t
printf 'project_slug: "q2"\n' > levain.yml; printf '.claude/\n' > .gitignore
mkdir -p .claude/orchestrator bugs/open/BUG-020-a bugs/closed/BUG-021-b bugs/open/BUG-022-c plans
printf '# Plan Registry\n\n<!-- Counter: 30 -->\n' > plans/REGISTRY.md
git add -A; git commit -qm init
T=$'\t'
cat > .claude/orchestrator/events.log <<EV
2026-11-01T00:00:00Z${T}transition${T}PLN-010${T}ready→active human:x
2026-11-01T10:00:00Z${T}transition${T}PLN-010${T}active→verify worker:implement
2026-11-01T12:00:00Z${T}transition${T}PLN-010${T}verify→active worker:verify
2026-11-01T14:00:00Z${T}transition${T}PLN-010${T}active→verify worker:implement
2026-11-01T16:00:00Z${T}transition${T}PLN-010${T}verify→testing worker:verify
2026-11-02T00:00:00Z${T}transition${T}PLN-010${T}testing→complete worker:test
2026-11-03T00:00:00Z${T}transition${T}PLN-011${T}ready→active human:x
2026-11-03T04:00:00Z${T}transition${T}PLN-011${T}active→verify worker:implement
2026-11-03T08:00:00Z${T}transition${T}PLN-011${T}verify→testing worker:verify
2026-11-04T00:00:00Z${T}transition${T}PLN-011${T}testing→complete worker:test
2026-11-04T00:00:01Z${T}spawn${T}PLN-012${T}noise
EV
bug() { printf '# %s\n\n> **Filed:** %s\n> **Regresses:** %s\n' "$2" "$3" "$4" > "$1/bug.md"; }
bug bugs/open/BUG-020-a "security: no attempt limit" 2026-11-10 PLN-010
bug bugs/closed/BUG-021-b "layout broke" 2026-11-12 PLN-011
bug bugs/open/BUG-022-c "older thing" 2026-11-12 unknown
out=$(LV_QUALITY_NOW=2026-11-20T00:00:00Z "$S/lv-quality.sh" --days 30)
assert_has "plans completed" "| Plans completed | 2 |" "$out"
assert_has "escape rate: two bugs regress a plan, over two plans" "| 100% (2/2) |" "$out"
assert_has "security escape rate" "| 50% (1/2) |" "$out"
assert_has "fix cycles: one active after a verify, over two plans" "| 0.5 (1 over 2 plan(s)) |" "$out"
assert_has "verify clean-pass rate" "| 67% (2/3) |" "$out"
assert_has "median time in verify: 2, 2 and 4 hours" "| verify | 2.0 h | 3 |" "$out"
assert_has "median time in active" "| active | 4.0 h | 3 |" "$out"
assert_has "the summary line" "quality (30d): escapes 100% · security 50% · fix cycles 0.5 · verify clean 67%" \
  "$(LV_QUALITY_NOW=2026-11-20T00:00:00Z "$S/lv-quality.sh" --summary)"
out=$(LV_QUALITY_NOW=2026-11-20T00:00:00Z "$S/lv-quality.sh" --days 1)
assert_has "a window that misses them counts nothing" "| Plans completed | 0 |" "$out"
assert_has "lv-tray shows one summary line" "quality (30d): escapes" "$("$S/lv-tray.sh" --plain 2>&1)"
assert_eq "the daily housekeeping rolls metrics" "1" "$(grep -c 'lv-quality.sh" --roll --if-due' "$S/lv-housekeep.sh" | tr -d ' ')"
LV_QUALITY_NOW=2026-12-01T06:00:00Z "$S/lv-quality.sh" --roll --if-due >/dev/null 2>&1
assert_eq "--roll --if-due on the 1st writes last month" "true" "$([ -f plans/metrics/2026-11.md ] && echo true || echo false)"
assert_eq "…and commits it" "metrics: pipeline quality for 2026-11" "$(git log -1 --format=%s)"
LV_QUALITY_NOW=2026-12-02T06:00:00Z "$S/lv-quality.sh" --roll --if-due >/dev/null 2>&1
assert_eq "…once" "1" "$(git log --oneline -- plans/metrics | wc -l | tr -d ' ')"
LV_QUALITY_NOW=2027-01-01T06:00:00Z "$S/lv-quality.sh" --roll --if-due >/dev/null 2>&1
assert_eq "a month with no transition events is not rolled (no backfill)" "false" "$([ -f plans/metrics/2026-12.md ] && echo true || echo false)"

echo
echo "quality: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
