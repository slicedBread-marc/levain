#!/usr/bin/env bash
# worktree-reap.sh — lv-worktree-reap.sh removes finished plans' worktrees
# (a client's LVI-075).
#
# Nothing removed worktrees, and one machine held ~50 GB of them for complete
# plans. A fixture repo with complete, active, dirty, kept, unmerged and
# fresh worktrees checks what is removed, what is kept and why, and that the
# first run in a project removes nothing.
#
# Usage: ./tests/worktree-reap.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PASS=0
FAIL=0
TEST_DIR=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$TEST_DIR"' EXIT
export LV_HOUSEKEEP=0

ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want [$2], got [$3]"; fi; }
has() { if grep -qE -- "$3" <<< "$2"; then ok "$1"; else bad "$1" "no /$3/ in: $2"; fi; }
hasnt() { if grep -qE -- "$3" <<< "$2"; then bad "$1" "unexpected /$3/ in: $2"; else ok "$1"; fi; }
section() { echo ""; echo "── $1"; }
there() { [ -d "$P/$1" ] && echo yes || echo no; }
branch() { git -C "$P" rev-parse --verify --quiet "refs/heads/$1" >/dev/null && echo yes || echo no; }

SD="$TEST_DIR/scripts"
cp -R "${LV_TEST_SCRIPT_DIR:-$REPO_ROOT/scripts/v2.00}" "$SD"
REAP="$SD/lv-worktree-reap.sh"

P="$TEST_DIR/proj"
mkdir -p "$P" && cd "$P" || exit 1
git init -q -b develop . && git config user.email t@t && git config user.name T
printf 'feature-branches/\nrelease-branches/\n.claude/\nbin/\n' > .gitignore
echo "project_slug: demo" > levain.yml
today=$(date -u +%Y-%m-%d)
mkdir -p plans
cat > plans/REGISTRY.md <<REG
| ID | Slug | State | Priority | Branch | Updated | WF |
|-|-|-|-|-|-|-|
| PLN-001 | done | complete | High | - | 2026-01-01 | 16 |
| PLN-002 | building | active | High | - | 2026-01-01 | 16 |
| PLN-003 | dirty | complete | High | - | 2026-01-01 | 16 |
| PLN-004 | pinned | complete | High | - | 2026-01-01 | 16 |
| PLN-005 | unmerged | abandoned | High | - | 2026-01-01 | 16 |
| PLN-006 | fresh | complete | High | - | $today | 16 |
| PLN-007 | stray | complete | High | - | 2026-01-01 | 16 |

<!-- Counter: 8 -->
REG
for p in 001-done 002-building 003-dirty 004-pinned 005-unmerged 006-fresh 007-stray; do
  mkdir -p "plans/PLN-$p"; echo "# PLN-$p" > "plans/PLN-$p/plan.md"
done
echo app > app.txt
git add -A && git commit -qm init
git branch release

for p in 001-done 002-building 003-dirty 004-pinned 005-unmerged 006-fresh 007-stray; do
  git worktree add -q -b "feature/PLN-$p" "feature-branches/PLN-$p" develop
done
git worktree add -q release-branches/release release
git worktree add -q --detach feature-branches/PLN-001-baseline develop
git worktree add -q -b feature/scratch feature-branches/scratch develop
mkdir -p feature-branches/PLN-001-done/bin && echo dll > feature-branches/PLN-001-done/bin/app.dll
echo changed >> feature-branches/PLN-003-dirty/app.txt
echo stray > feature-branches/PLN-007-stray/notes.txt
( cd feature-branches/PLN-005-unmerged && echo more >> app.txt && git commit -qam "never merged" )
mkdir -p .levain && printf '# worktrees to keep\nfeature-branches/PLN-004-pinned   # the operator is still reading its renders\n' > .levain/worktree-keep.txt

# ═══════════════════════════════════════════════════════════════════════
section "The first run in a project is a dry run"

out=$("$REAP" 2>&1)
has "it says so" "$out" "First worktree reap in this project: a dry run"
has "and prints what it would remove" "$out" "^would remove feature-branches/PLN-001-done \(PLN-001 complete"
assert_eq "nothing is removed" "yes:yes" "$(there feature-branches/PLN-001-done):$(branch feature/PLN-001-done)"

# ═══════════════════════════════════════════════════════════════════════
section "The daily sweep: finished, clean, a day old"

out=$("$REAP" 2>&1)
assert_eq "a complete plan's clean worktree is removed" "no" "$(there feature-branches/PLN-001-done)"
assert_eq "and its merged branch deleted with -d" "no" "$(branch feature/PLN-001-done)"
has "said with its size" "$out" "^removed  feature-branches/PLN-001-done \(PLN-001 complete, [0-9.]+[kMG]?B\)"
assert_eq "an active plan's is untouched" "yes" "$(there feature-branches/PLN-002-building)"
hasnt "and not even mentioned" "$out" "PLN-002"
assert_eq "tracked changes: kept" "yes" "$(there feature-branches/PLN-003-dirty)"
has "and why" "$out" "^kept     feature-branches/PLN-003-dirty — tracked changes not committed"
assert_eq "listed in worktree-keep.txt: kept" "yes" "$(there feature-branches/PLN-004-pinned)"
has "with the reason given there" "$out" "listed in .levain/worktree-keep.txt: the operator is still reading its renders"
assert_eq "untracked files that are not ignored: kept" "yes" "$(there feature-branches/PLN-007-stray)"
has "naming them" "$out" "untracked files that are not gitignored: notes.txt"
assert_eq "an abandoned plan's worktree goes" "no" "$(there feature-branches/PLN-005-unmerged)"
assert_eq "but its unmerged branch is kept" "yes" "$(branch feature/PLN-005-unmerged)"
has "and reported, never -D" "$out" "branch feature/PLN-005-unmerged kept — not fully merged"
assert_eq "a plan completed today waits out its 24 hours" "yes" "$(there feature-branches/PLN-006-fresh)"
has "and says so" "$out" "^waiting  feature-branches/PLN-006-fresh"
assert_eq "release-branches/ is never touched" "yes" "$(there release-branches/release)"
has "only reported" "$out" "^skipped  release-branches/release — release-branches/ is never reaped"
assert_eq "a detached baseline is never touched" "yes" "$(there feature-branches/PLN-001-baseline)"
has "only reported" "$out" "^skipped  feature-branches/PLN-001-baseline — detached"
assert_eq "a worktree with no plan ID is never touched" "yes" "$(there feature-branches/scratch)"
has "only reported" "$out" "^skipped  feature-branches/scratch — names no plan or bug"
has "one summary line" "$out" "^worktrees: removed 2 \([0-9.]+[kMG]?B\), kept 3$"

# ═══════════════════════════════════════════════════════════════════════
section "Named IDs (lv-test's ship path, lv-deploy): no grace, nothing else"

out=$("$REAP" PLN-006 2>&1)
assert_eq "the named plan's worktree goes at once" "no" "$(there feature-branches/PLN-006-fresh)"
hasnt "and no other is looked at" "$out" "PLN-003|PLN-004|PLN-007"

section "--dry-run and --count"
git worktree add -q -b feature/PLN-001-again feature-branches/PLN-001-again develop
out=$("$REAP" --dry-run 2>&1)
assert_eq "--dry-run removes nothing" "yes" "$(there feature-branches/PLN-001-again)"
has "and says what it would" "$out" "^would remove feature-branches/PLN-001-again"
assert_eq "--count: what a sweep would consider" "4" "$("$REAP" --count)"

echo ""
echo "worktree-reap: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
