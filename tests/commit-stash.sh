#!/usr/bin/env bash
# commit-stash.sh — a commit asked for several paths, one of which a concurrent
# lv-stash.sh push has taken, does not report success without it (a client's
# LVI-004). The all-paths-swept case is LVI-051, in client-reports.sh.
#
# Usage: ./tests/commit-stash.sh   Exit 0 if all pass, 1 on any failure.

set -uo pipefail
export LV_PACKS=
unset LV_UNATTENDED LV_SESSION_PID LV_REQUIRE_BRANCH
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="${LV_TEST_SCRIPT_DIR:-$REPO_ROOT/scripts/v2.00}"
PASS=0; FAIL=0
TEST_DIR=$(mktemp -d)
trap 'rm -rf "$TEST_DIR"' EXIT
ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want [$2], got [$3]"; fi; }
assert_has() { if printf '%s' "$3" | grep -F -- "$2" >/dev/null; then ok "$1"; else bad "$1" "no [$2] in: $3"; fi; }

R="$TEST_DIR/main"; git init -q -b develop "$R"; cd "$R" || exit 1
git config user.email t@t; git config user.name t
printf 'project_slug: "cs"\n' > levain.yml; printf '.claude/\nfeature-branches/\n' > .gitignore
P=plans/PLN-009-bump; mkdir -p "$P"
printf '# Plan Registry\n\n| ID | Slug | State | Priority | Branch | Updated | WF | Tags | Deps |\n|-|-|-|-|-|-|-|-|-|\n| PLN-009 | bump | verify | — | feature/PLN-009-bump | 2026-12-01 | 16.0.0 | — | — |\n\n<!-- Counter: 9 -->\n' > plans/REGISTRY.md
printf '# Findings\n' > "$P/findings.md"; printf 'x\n' > other.txt
git add -A; git commit -qm init
git worktree add -q feature-branches/PLN-009-bump -b feature/PLN-009-bump

echo "1. the stash is popped while the transition waits"
printf 'round 2\n' >> "$P/findings.md"
"$S/lv-stash.sh" push merge >/dev/null 2>&1
( sleep 2; "$S/lv-stash.sh" pop merge >/dev/null 2>&1 ) & pop=$!
out=$(cd feature-branches/PLN-009-bump && LV_COMMIT_STASH_WAIT=20 "$S/lv-registry-update.sh" PLN-009 verify testing \
  --commit "verify(PLN-009): clean" --add "$P/findings.md" 2>&1); rc=$?
wait "$pop"
assert_eq "exit 0" "0" "$rc"
assert_has "the transition is committed" "| testing |" "$(git show HEAD:plans/REGISTRY.md)"
assert_has "…and so are the findings" "round 2" "$(git show "HEAD:$P/findings.md")"
assert_eq "nothing is left modified" "" "$(git status --porcelain)"
assert_eq "no empty marker commit" "3" "$(git rev-list --count HEAD)"

echo "2. the stash is never popped"
printf 'round 3\n' >> "$P/findings.md"
"$S/lv-stash.sh" push merge >/dev/null 2>&1
printf 'y\n' >> other.txt
out=$(LV_COMMIT_STASH_WAIT=0 "$S/lv-commit.sh" "partial" --add other.txt "$P/findings.md" 2>&1); rc=$?
assert_eq "exit 1, not a quiet success" "1" "$rc"
assert_has "it says the commit is incomplete" "INCOMPLETE" "$out"
assert_has "…and names the path" "$P/findings.md" "$out"
assert_has "what was here is committed" "y" "$(git show HEAD:other.txt)"

echo "3. a live stash that holds none of the requested paths"
printf 'z\n' >> other.txt
out=$(LV_COMMIT_STASH_WAIT=0 "$S/lv-commit.sh" "unrelated" --add other.txt plans/never-made.md 2>&1); rc=$?
assert_eq "changes nothing: exit 0" "0" "$rc"
"$S/lv-stash.sh" pop merge >/dev/null 2>&1
out=$("$S/lv-commit.sh" "rest" --add "$P/findings.md" 2>&1); rc=$?
assert_has "after the pop the path commits" "round 3" "$(git show "HEAD:$P/findings.md")"

echo ""
echo "commit-stash: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
