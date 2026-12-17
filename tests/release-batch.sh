#!/usr/bin/env bash
# release-batch.sh — the daemon batches releases (a client's LVI-074).
#
# A client promoted about six times in 36 hours, one plan each, and every
# promotion paid for the release, deploy and post-merge suites. The daemon now
# dispatches a release when the oldest waiting item has waited
# release.batchWindowMinutes, or release.batchMax are waiting. These tests run
# a dispatcher fixture whose plans complete at set times (LV_NOW is the clock).
#
# Usage: ./tests/release-batch.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PASS=0
FAIL=0
TEST_DIR=$(mktemp -d)
trap 'rm -rf "$TEST_DIR"' EXIT
export XDG_CACHE_HOME="$TEST_DIR/xdg-cache" LV_HOUSEKEEP=0

ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want [$2], got [$3]"; fi; }
section() { echo ""; echo "── $1"; }

SD="$TEST_DIR/scripts"
cp -R "${LV_TEST_SCRIPT_DIR:-$REPO_ROOT/scripts/v2.00}" "$SD"
B="$SD/lv-release-batch.sh"

P="$TEST_DIR/proj"
mkdir -p "$P/plans" && cd "$P" || exit 1
git init -qb develop . && git config user.email t@t && git config user.name t
printf '.claude/\n' > .gitignore
cfg() { printf 'project_slug: "demo"\norchestrator:\n  enabled: true\n%s' "${1:-}" > levain.yml; git add levain.yml; git commit -qm cfg --allow-empty; }
reg() {   # reg <id:state>... — rewrite the registry
  { printf '# Plan Registry\n\n| ID | Slug | State | Priority | Branch | Updated | WF | Tags | Deps |\n|-|-|-|-|-|-|-|-|-|\n'
    for r in "$@"; do printf '| %s | s | %s | High | — | 2026-12-01 | 16 | | |\n' "${r%%:*}" "${r#*:}"; done
    printf '\n<!-- Counter: 20 -->\n'; } > plans/REGISTRY.md
  git add plans/REGISTRY.md; git commit -qm "registry(x): states"
}
ship() { echo "$1" >> src.txt; git add src.txt; git commit -qm "feat($1): work"; }   # a plan's work lands on develop
cfg
echo base > src.txt; reg; git add -A; git commit -qm seed
git branch release

T0=1800000000
at() { LV_NOW=$((T0 + $1 * 60)) "$B" --due; }      # at <minutes after T0>
due() { at "$1" >/dev/null 2>&1 && echo dispatch || echo hold; }

# ═══════════════════════════════════════════════════════════════════════
section "One plan completes: held for the window"

ship PLN-001; reg PLN-001:complete
assert_eq "at 0m: held" "hold" "$(due 0)"
assert_eq "it says when, and how many wait" "next release in 90m (1 waiting)" "$(at 30)"
assert_eq "at 119m: still held" "hold" "$(due 119)"
assert_eq "at 120m the oldest has waited the window: dispatch" "dispatch" "$(due 120)"

section "A batch fills up: batchMax dispatches before the window"
rm -rf .claude/orchestrator/release-batch
ship PLN-002; ship PLN-003; reg PLN-001:complete PLN-002:complete PLN-003:complete
assert_eq "three waiting at 0m: held" "hold" "$(due 0)"
ship PLN-004; reg PLN-001:complete PLN-002:complete PLN-003:complete PLN-004:complete
assert_eq "the fourth (release.batchMax: 4) dispatches at once" "dispatch" "$(due 1)"
assert_eq "and says why" "4 waiting (release.batchMax: 4)" "$(at 1)"

section "The window counts from the OLDEST waiting item"
git branch -f release develop
rm -rf .claude/orchestrator/release-batch
ship PLN-005; reg PLN-005:complete
due 0 >/dev/null                                     # PLN-005 first seen at 0m
ship PLN-006; reg PLN-005:complete PLN-006:complete
assert_eq "a second plan at 100m does not restart the clock" "hold" "$(due 100)"
assert_eq "at 120m the first has waited long enough" "dispatch" "$(due 120)"

section "Bypasses: a High or Critical bug fix, an unfinished release, batching off"
git branch -f release develop
rm -rf .claude/orchestrator/release-batch
mkdir -p bugs/triaged/BUG-007-crash
printf '# crash\n\n> **ID:** BUG-007\n> **Severity:** High\n' > bugs/triaged/BUG-007-crash/bug.md
git add bugs; git commit -qm "bug(BUG-007): triaged"
ship PLN-007; reg PLN-007:complete
assert_eq "a High bug's fix dispatches at once" "dispatch" "$(due 0)"
assert_eq "and says so" "PLN-007 fixes a High or Critical bug" "$(at 0)"
sed -i.bak 's/High/Low/' bugs/triaged/BUG-007-crash/bug.md && rm -f bugs/triaged/BUG-007-crash/bug.md.bak
git commit -qam "bug(BUG-007): low"
assert_eq "a Low one's waits like any other" "hold" "$(due 0)"
cfg $'release:\n  batchWindowMinutes: 0\n'
assert_eq "batchWindowMinutes: 0 turns batching off" "dispatch" "$(due 0)"

section "--status, for /lv-tray"
cfg $'release:\n  batchWindowMinutes: 60\n  batchMax: 3\n'
rm -rf .claude/orchestrator/release-batch
at 0 >/dev/null
assert_eq "next release in Nm (K waiting)" "next release in 45m (1 waiting)" "$(LV_NOW=$((T0 + 15 * 60)) "$B" --status)"

# ═══════════════════════════════════════════════════════════════════════
section "The daemon holds RELEASE while the batch gathers"
rm -rf .claude/orchestrator/release-batch
cfg
sweep_release() {
  local out
  out=$("$SD/lv-orchestrate.sh" --sweep --dry-run 2>/dev/null)
  case "$out" in *"would spawn: release RELEASE"*) echo dispatch ;; *) echo hold ;; esac
}
assert_eq "a fresh batch of one: not dispatched" "hold" "$(sweep_release)"
cfg $'release:\n  batchWindowMinutes: 0\n'
assert_eq "with batching off it is" "dispatch" "$(sweep_release)"

echo ""
echo "release-batch: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
