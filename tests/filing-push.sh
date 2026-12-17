#!/usr/bin/env bash
# filing-push.sh — the coordinator's LVI-085: a filing pushes develop.
#
#   1. lv-bug-new.sh pushes develop to its upstream after its commit, and says
#      so on stderr; the remote then holds the bug.
#   2. --no-commit pushes nothing.
#   3. filings.push: false in levain.yml leaves the filing local, and says why.
#   4. A develop with no upstream is left alone, quietly, exit 0.
#   5. A remote that refuses (diverged) is reported, never forced; the filing
#      stays committed and the eval contract on stdout is intact.
#   6. lv-dep-notify no longer claims the filing went unpushed.
#   7. lv-dep-bug.sh's closing line says what happened to the host's push, and
#      an --amends back-link is pushed too (a client's LVI-052).
#
# Usage: ./tests/filing-push.sh
# Exit 0 if all pass, 1 on any failure.

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$REPO_ROOT/scripts/v2.00"
TEST_DIR=""
PASS=0
FAIL=0

cleanup() { [ -z "${KEEP:-}" ] && [ -n "$TEST_DIR" ] && [ -d "$TEST_DIR" ] && rm -rf "$TEST_DIR"; return 0; }
trap cleanup EXIT

ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want [$2], got [$3]"; fi; }
assert_has() { if printf '%s' "$3" | grep -F -- "$2" >/dev/null; then ok "$1"; else bad "$1" "no [$2] in: $(printf '%s' "$3" | head -c 400)"; fi; }
assert_not() { if printf '%s' "$3" | grep -F -- "$2" >/dev/null; then bad "$1" "unexpected [$2]"; else ok "$1"; fi; }

TEST_DIR=$(mktemp -d)
CLIENT="$TEST_DIR/client"
REMOTE="$TEST_DIR/remote.git"

new_client() {   # new_client [extra levain.yml lines]
  rm -rf "$CLIENT" "$REMOTE"
  git init -q --bare -b develop "$REMOTE"
  git init -q -b develop "$CLIENT"
  cd "$CLIENT" || exit 1
  git config user.email t@t; git config user.name "Op Erator"
  { printf 'project_slug: "push-test"\n'; printf '%s' "${1:-}"; } > levain.yml
  mkdir -p plans bugs/open .claude/orchestrator
  printf '.claude/orchestrator/\n' > .gitignore
  printf '# Plan Registry\n\n| ID | Slug | State | Priority | Branch | Updated | WF | Tags | Deps |\n|-|-|-|-|-|-|-|-|-|\n\n<!-- Counter: 10 -->\n' \
    > plans/REGISTRY.md
  git add -A; git commit -qm init
  git remote add origin "$REMOTE"
  git push -q -u origin develop 2>/dev/null
}

remote_has() { git --git-dir="$REMOTE" ls-tree -r --name-only develop -- "$1" 2>/dev/null | head -1; }

echo "filing-push.sh"
echo "=============="

echo "1. A filing pushes develop"
new_client
err=$(mktemp)
out=$("$S/lv-bug-new.sh" "login crashes" --source human 2>"$err")
eval "$out"
assert_has "the eval contract is intact" "BUG_ID=" "$out"
assert_has "stderr says it pushed" "pushed develop → origin/develop ($BUG_ID)" "$(cat "$err")"
assert_eq "the remote holds the bug" "$BUG_DIR/bug.md" "$(remote_has "$BUG_DIR/bug.md")"
assert_eq "the remote's develop is the local tip" "$(git rev-parse develop)" \
  "$(git --git-dir="$REMOTE" rev-parse develop)"

echo "2. --no-commit pushes nothing"
before=$(git --git-dir="$REMOTE" rev-parse develop)
"$S/lv-bug-new.sh" "staged only" --no-commit >/dev/null 2>"$err"
assert_not "nothing said about a push" "pushed develop" "$(cat "$err")"
assert_eq "the remote did not move" "$before" "$(git --git-dir="$REMOTE" rev-parse develop)"
git reset -q --hard

echo "3. filings.push: false leaves it local"
new_client $'filings:\n  push: false\n'
out=$("$S/lv-bug-new.sh" "kept local" 2>"$err"); eval "$out"
assert_has "it says why" "not pushed — filings.push is off" "$(cat "$err")"
assert_eq "the remote does not hold it" "" "$(remote_has "$BUG_DIR")"

echo "4. No upstream: left alone"
new_client
git branch -q --unset-upstream develop
out=$("$S/lv-bug-new.sh" "no upstream" 2>"$err"); rc=$?; eval "$out"
assert_eq "the filing still succeeds" "0" "$rc"
assert_has "it says why" "not pushed — develop has no upstream" "$(cat "$err")"
assert_eq "the remote does not hold it" "" "$(remote_has "$BUG_DIR")"

echo "5. A refusing remote is reported, never forced"
new_client
other="$TEST_DIR/other"; rm -rf "$other"
git clone -q "$REMOTE" "$other"
( cd "$other" && git config user.email o@o && git config user.name O \
  && echo x > elsewhere.txt && git add elsewhere.txt && git commit -qm elsewhere && git push -q origin develop )
remote_tip=$(git --git-dir="$REMOTE" rev-parse develop)
out=$("$S/lv-bug-new.sh" "diverged" 2>"$err"); rc=$?; eval "$out"
assert_eq "the filing still succeeds" "0" "$rc"
assert_has "the refusal is reported" "not pushed — origin refused develop" "$(cat "$err")"
assert_eq "the remote was not overwritten" "$remote_tip" "$(git --git-dir="$REMOTE" rev-parse develop)"
assert_eq "the filing is committed locally" "" "$(git status --porcelain -- "$BUG_DIR")"

echo "6. lv-dep-notify no longer says the filing went unpushed"
assert_not "the 'not pushed — that project's own push' claim is gone" \
  "not pushed — that project's own push" "$(cat "$S/lv-dep-notify.sh")"

echo "7. lv-dep-bug's closing line matches the push"
CALLER="$TEST_DIR/caller"
host_exec() {   # the host's own dispatcher, as deployed
  mkdir -p "$CLIENT/scripts"
  printf '#!/usr/bin/env bash\ns="$1"; shift; exec "%s/$s" "$@"\n' "$S" > "$CLIENT/scripts/lv-exec.sh"
  chmod +x "$CLIENT/scripts/lv-exec.sh"
  git add -A; git commit -qm exec; git push -q origin develop 2>/dev/null
}
git init -q -b develop "$CALLER"
printf 'project_slug: "caller"\ndependencies:\n  - "host:%s"\n' "$CLIENT" > "$CALLER/levain.yml"
( cd "$CALLER" && git config user.email c@c && git config user.name C && git add -A && git commit -qm init )
dep_bug() { ( cd "$CALLER" && "$S/lv-dep-bug.sh" --host host "$@" ) 2>"$err"; }

new_client; host_exec
out=$(dep_bug "host crashes"); eval "$out"
assert_eq "the remote holds the filing" "$DEP_BUG_DIR/bug.md" "$(remote_has "$DEP_BUG_DIR/bug.md")"
assert_has "it says pushed" "Pushed — host's remote develop has it" "$(cat "$err")"
assert_not "and does not say it was not" "Not pushed" "$(cat "$err")"
first="$DEP_BUG_ID"
out=$(dep_bug "correction" --amends "$first"); eval "$out"
assert_eq "an --amends back-link is pushed too" "$(git -C "$CLIENT" rev-parse develop)" \
  "$(git --git-dir="$REMOTE" rev-parse develop)"

new_client $'filings:\n  push: false\n'; host_exec
out=$(dep_bug "kept local")
assert_has "a host that does not push is reported as not pushed" "Not pushed — host's develop" "$(cat "$err")"
assert_not "and not as pushed" "Pushed — host" "$(cat "$err")"

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
