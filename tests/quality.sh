#!/usr/bin/env bash
# quality.sh — the pipeline measuring itself.
#
#   1. lv-registry-update.sh writes exactly one `transition` event per committed
#      transition, and none when the commit fails (a client's LVI-074).
#
# Usage: ./tests/quality.sh   Exit 0 if all pass, 1 on any failure.

set -uo pipefail
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$REPO_ROOT/scripts/v2.00"
PASS=0; FAIL=0
TEST_DIR=$(mktemp -d)
cleanup() { [ -z "${KEEP:-}" ] && rm -rf "$TEST_DIR"; return 0; }
trap cleanup EXIT
ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want [$2], got [$3]"; fi; }
assert_has() { if printf '%s' "$3" | grep -qF -- "$2"; then ok "$1"; else bad "$1" "no [$2] in: $(printf '%s' "$3" | head -c 600)"; fi; }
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

echo
echo "quality: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
