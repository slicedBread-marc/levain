#!/usr/bin/env bash
# promote-scoping.sh — the four client-a WFI-264 faults, tested.
#
#   1. A promotion gate stamps the tip that EXISTS, not the one this checkout
#      last heard about (wf_promote_fetch on the open path).
#   2. An `approve` for a batch the ref has moved past is refused at CLOSE
#      time, loudly, with the gate left open — not recorded and silently
#      discarded by the next worker. `--batch-moved-ok` records it against the
#      current tip for a caller that re-derived the batch.
#   3. lv-release-sync.sh refreshes origin/main and names DEPLOY_BASE, so the
#      commit counts put to a human are not taken from a local main carrying an
#      unrecovered promote merge.
#   4. lv-deploy-suite-memo.sh remembers a red suite against the release tip it
#      was reached on, so the same batch is not re-merged and re-run.
#
# Usage: ./tests/promote-scoping.sh
# Exit 0 if all pass, 1 on any failure.

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPTS="$REPO_ROOT/scripts/v2.00"
TEST_DIR=""
PASS=0
FAIL=0

cleanup() { [ -n "$TEST_DIR" ] && [ -d "$TEST_DIR" ] && rm -rf "$TEST_DIR"; return 0; }
trap cleanup EXIT

ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
assert_eq() {
  local label="$1" want="$2" got="$3"
  if [ "$want" = "$got" ]; then ok "$label"; else bad "$label" "want [$want], got [$got]"; fi
}

TEST_DIR=$(mktemp -d)
# Suite slots are machine-wide (LVI-070); a test must never queue behind, or
# hold up, a real suite on this machine.
export XDG_CACHE_HOME="$TEST_DIR/xdg-cache"
UPSTREAM="$TEST_DIR/upstream.git"
CLIENT="$TEST_DIR/client"

# A client with a real origin, so the remote-tracking refs this whole file is
# about actually exist and can be made stale on purpose.
new_client() {
  # The wt-* dirs go too: a worktree left from the previous case still points
  # into a .git that has just been deleted, and push_to would reuse it.
  rm -rf "$UPSTREAM" "$CLIENT" "$TEST_DIR"/wt-*
  git init -q --bare "$UPSTREAM"
  git init -q -b develop "$CLIENT"
  cd "$CLIENT" || exit 1
  git config user.email t@t; git config user.name t
  printf 'project_slug: "promote-test"\n' > levain.yml
  mkdir -p plans .claude/orchestrator
  printf '# Plan Registry\n\n<!-- Counter: 1 -->\n' > plans/REGISTRY.md
  git add -A; git commit -qm init
  git branch main; git branch release
  git remote add origin "$UPSTREAM"
  git push -q origin develop main release
  git fetch -q origin
}

# One commit onto a branch, pushed — the way work actually reaches `release`:
# through the remote, leaving this checkout's remote-tracking ref stale until
# something fetches.
push_to() {
  local branch="$1" msg="$2"
  git -C "$CLIENT" worktree add -q "$TEST_DIR/wt-$branch" "$branch" 2>/dev/null || true
  git -C "$TEST_DIR/wt-$branch" config user.email t@t
  git -C "$TEST_DIR/wt-$branch" config user.name t
  echo "$msg" >> "$TEST_DIR/wt-$branch/log.txt"
  git -C "$TEST_DIR/wt-$branch" add -A
  git -C "$TEST_DIR/wt-$branch" commit -qm "$msg"
  git -C "$TEST_DIR/wt-$branch" push -q origin "$branch"
}

# Make this checkout forget the push, exactly as a checkout that never fetched.
stale_remote_ref() {
  local branch="$1" sha="$2"
  git -C "$CLIENT" update-ref "refs/remotes/origin/$branch" "$sha"
}

echo "promote-scoping.sh"
echo "=================="

# ── 1. The gate stamps the tip that exists ──────────────────────────────────
echo ""
echo "1. lv-gate-open.sh fetches before stamping GATE_PROMOTE_TIP"
new_client
before=$(git -C "$CLIENT" rev-parse origin/release)
push_to release "work that lands on release out of band"
after=$(git -C "$TEST_DIR/wt-release" rev-parse HEAD)
stale_remote_ref release "$before"

assert_eq "precondition: the checkout's origin/release is stale" \
  "$before" "$(git -C "$CLIENT" rev-parse origin/release)"

cd "$CLIENT" || exit 1
"$SCRIPTS/lv-gate-open.sh" DEPLOY deploy-deferred-criteria "ship these?" >/dev/null 2>&1
stamped=$(sed -n "s/^GATE_PROMOTE_TIP='\(.*\)'$/\1/p" "$CLIENT/.claude/orchestrator/gates/DEPLOY.gate")
assert_eq "the gate carries the pushed tip, not the stale one" "$after" "$stamped"
# coordinator WFI-037: "Push main  to origin?" — the question lost its sha and
# the human approved a tip they were never shown.
asked=$(sed -n "s/^GATE_QUESTION='\(.*\)'$/\1/p" "$CLIENT/.claude/orchestrator/gates/DEPLOY.gate")
assert_eq "a question that names no tip is told the one it binds to" \
  "ship these? [release at ${after:0:7}]" "$asked"

# A client's LVI-023: the question asked a human to approve "Commits: $COMMIT_LIST".
rm -f "$CLIENT/.claude/orchestrator/gates/DEPLOY.gate"
"$SCRIPTS/lv-gate-open.sh" DEPLOY deploy-deferred-criteria 'ship? Commits: $COMMIT_LIST' >/dev/null 2>&1; rc=$?
assert_eq "a question carrying an unexpanded \$VAR is refused" "1" "$rc"
assert_eq "…and no gate is written for it" "no" \
  "$([ -f "$CLIENT/.claude/orchestrator/gates/DEPLOY.gate" ] && echo yes || echo no)"
"$SCRIPTS/lv-gate-open.sh" DEPLOY deploy-deferred-criteria 'ship? the check said `BASE=$BASE` was unset' >/dev/null 2>&1; rc=$?
assert_eq "a variable inside a \`code span\` is quoted on purpose, and opens" "0" "$rc"

# ── 2. An approval for a moved batch is refused at close ────────────────────
echo ""
echo "2. lv-gate-close.sh refuses an approve for a batch that moved"
# The gate is open and correctly stamped. Now move release underneath it, the
# by-design case: real commits landed between the question and the answer.
push_to release "more work, after the question was asked"
moved=$(git -C "$TEST_DIR/wt-release" rev-parse HEAD)

out=$("$SCRIPTS/lv-gate-close.sh" DEPLOY "approved" --decision approve 2>&1); rc=$?
assert_eq "exit 5" "5" "$rc"
case "$out" in
  *"batch that has moved"*) ok "it says the batch moved" ;;
  *) bad "it says the batch moved" "$out" ;;
esac
if [ -f "$CLIENT/.claude/orchestrator/gates/DEPLOY.gate" ]; then
  ok "the gate is left open"
else
  bad "the gate is left open" "the gate file was removed by a refused close"
fi
if [ ! -f "$CLIENT/.claude/orchestrator/gates/resolved/DEPLOY.deploy-deferred-criteria" ]; then
  ok "nothing was recorded in the ledger"
else
  bad "nothing was recorded in the ledger" "a dead approval was written"
fi

echo ""
echo "2a. --batch-moved-ok records against the CURRENT tip"
"$SCRIPTS/lv-gate-close.sh" DEPLOY "approved, batch re-derived" \
  --decision approve --batch-moved-ok >/dev/null 2>&1
rec="$CLIENT/.claude/orchestrator/gates/resolved/DEPLOY.deploy-deferred-criteria"
recorded=$(sed -n "s/^GATE_PROMOTE_TIP='\(.*\)'$/\1/p" "$rec" 2>/dev/null)
assert_eq "the record carries the moved-to tip" "$moved" "$recorded"

# And the whole point: a worker reading it back is now authorized.
"$SCRIPTS/lv-promote-approval.sh" deferred --quiet; rc=$?
assert_eq "lv-promote-approval.sh deferred → authorized" "0" "$rc"

echo ""
echo "2b. the deploy's own plans/ and bugs/ bookkeeping does not lapse it (LVI-019)"
# A client's deploy completed on an approved batch, then the sync back-merge
# and a bug close reached release and the same DC question was asked again.
commit_on_release() {
  local path="$1" msg="$2"
  mkdir -p "$(dirname "$TEST_DIR/wt-release/$path")"
  echo "$msg" >> "$TEST_DIR/wt-release/$path"
  git -C "$TEST_DIR/wt-release" add -A
  git -C "$TEST_DIR/wt-release" commit -qm "$msg"
  git -C "$TEST_DIR/wt-release" push -q origin release
  git -C "$CLIENT" fetch -q origin release
}
commit_on_release plans/PLN-029-x/progress.md "sync: bring completed plans back to develop"
commit_on_release bugs/closed/BUG-032-x/bug.md "bug(BUG-032): closed"
"$SCRIPTS/lv-promote-approval.sh" deferred --quiet; rc=$?
assert_eq "plans/ and bugs/ commits on release → still authorized" "0" "$rc"
commit_on_release plans/deferred-criteria.md "defer DC-042"
"$SCRIPTS/lv-promote-approval.sh" deferred --quiet; rc=$?
assert_eq "a change to deferred-criteria.md is a new question → exit 2" "2" "$rc"

# ── 3. DEPLOY_BASE names origin/main ────────────────────────────────────────
echo ""
echo "3. lv-release-sync.sh refreshes origin/main and names the base"
new_client
# A local main ahead of origin/main — an unrecovered provisional promote merge,
# exactly the state that made a 353-commit batch read as 205 (WFI-264).
git -C "$CLIENT" worktree add -q "$TEST_DIR/wt-main" main
git -C "$TEST_DIR/wt-main" config user.email t@t
git -C "$TEST_DIR/wt-main" config user.name t
echo local >> "$TEST_DIR/wt-main/log.txt"
git -C "$TEST_DIR/wt-main" add -A
git -C "$TEST_DIR/wt-main" commit -qm "release: promote to main (never pushed)"

cd "$CLIENT" || exit 1
out=$("$SCRIPTS/lv-release-sync.sh" 2>&1)
case "$out" in
  *"DEPLOY_BASE=origin/main"*) ok "DEPLOY_BASE names origin/main" ;;
  *) bad "DEPLOY_BASE names origin/main" "$out" ;;
esac
origin_main=$(git -C "$CLIENT" rev-parse --short origin/main)
local_main=$(git -C "$TEST_DIR/wt-main" rev-parse --short HEAD)
case "$out" in
  *"($origin_main)"*) ok "it is the REMOTE sha, not the local one ($local_main)" ;;
  *) bad "it is the REMOTE sha" "wanted $origin_main, line was: $out" ;;
esac

# ── 4. A red suite is remembered against its tip ────────────────────────────
echo ""
echo "4. lv-deploy-suite-memo.sh"
new_client
cd "$CLIENT" || exit 1

"$SCRIPTS/lv-deploy-suite-memo.sh" --check >/dev/null 2>&1; rc=$?
assert_eq "no memo → exit 0" "0" "$rc"

"$SCRIPTS/lv-deploy-suite-memo.sh" --fail "CaptureTimingTests.SendNote — 1 of 3339" >/dev/null 2>&1
out=$("$SCRIPTS/lv-deploy-suite-memo.sh" --check 2>&1); rc=$?
assert_eq "same tip → exit 1" "1" "$rc"
case "$out" in
  *"CaptureTimingTests.SendNote"*) ok "the check quotes the recorded summary" ;;
  *) bad "the check quotes the recorded summary" "$out" ;;
esac

# A fix landing on release moves the tip, which is what makes the memo
# self-clearing — there is no stale-memo case to manage.
push_to release "the fix"
git -C "$CLIENT" fetch -q origin release
"$SCRIPTS/lv-deploy-suite-memo.sh" --check >/dev/null 2>&1; rc=$?
assert_eq "release moved → exit 0 (memo is keyed to the tip)" "0" "$rc"

"$SCRIPTS/lv-deploy-suite-memo.sh" --fail "" >/dev/null 2>&1; rc=$?
assert_eq "--fail with no summary is a usage error" "2" "$rc"

# ── 5. postMergeCheck dispatch ──────────────────────────────────────────────
echo ""
echo "5. lv-post-merge-check.sh reads postMergeCheck:"
new_client
cd "$CLIENT" || exit 1

printf 'project_slug: "promote-test"\nbuild_command: "true"\npostMergeCheck: build\n' > levain.yml
out=$("$SCRIPTS/lv-post-merge-check.sh" 2>&1); rc=$?
assert_eq "build mode → exit 0 on a passing build" "0" "$rc"
case "$out" in
  *"build only, no suite"*) ok "it says it ran build only" ;;
  *) bad "it says it ran build only" "$out" ;;
esac

printf 'project_slug: "promote-test"\nbuild_command: "true"\ntest_command: "false"\n' > levain.yml
"$SCRIPTS/lv-post-merge-check.sh" --label t >/dev/null 2>&1; rc=$?
assert_eq "default is full — a red suite fails the check" "1" "$rc"

printf 'project_slug: "promote-test"\nbuild_command: "true"\ntest_command: "true"\n' > levain.yml
"$SCRIPTS/lv-post-merge-check.sh" --label t >/dev/null 2>&1; rc=$?
assert_eq "default is full — a green suite passes" "0" "$rc"

printf 'project_slug: "promote-test"\nbuild_command: "true"\ntest_command: "true"\npostMergeCheck: sometimes\n' > levain.yml
"$SCRIPTS/lv-post-merge-check.sh" --label t >/dev/null 2>&1; rc=$?
assert_eq "an unrecognized value is refused, never defaulted past" "2" "$rc"

# ── 6. production-push: the push is asked for, and the answer acts ─────────
echo ""
echo "6. production-push gate (coordinator WFI-008)"
new_client
git -C "$CLIENT" worktree add -q "$TEST_DIR/wt-main" main
git -C "$TEST_DIR/wt-main" config user.email t@t
git -C "$TEST_DIR/wt-main" config user.name t
echo promoted >> "$TEST_DIR/wt-main/log.txt"
git -C "$TEST_DIR/wt-main" add -A
git -C "$TEST_DIR/wt-main" commit -qm "release: promote to main"
local_main=$(git -C "$CLIENT" rev-parse main)
cd "$CLIENT" || exit 1

assert_eq "unpushed main is a DEPLOY candidate" "DEPLOY" "$("$SCRIPTS/lv-list-deploy.sh" 2>/dev/null)"

"$SCRIPTS/lv-gate-open.sh" DEPLOY production-push "push main?" >/dev/null 2>&1
stamped=$(sed -n "s/^GATE_PROMOTE_TIP='\(.*\)'$/\1/p" "$CLIENT/.claude/orchestrator/gates/DEPLOY.gate")
assert_eq "the gate is stamped with LOCAL main — the commit the push sends" "$local_main" "$stamped"

"$SCRIPTS/lv-promote-approval.sh" push --quiet; rc=$?
assert_eq "open and unanswered → not authorized" "1" "$rc"

"$SCRIPTS/lv-gate-close.sh" DEPLOY "approved — push it" --decision approve >/dev/null 2>&1; rc=$?
assert_eq "the approval closes cleanly" "0" "$rc"
"$SCRIPTS/lv-promote-approval.sh" push --quiet; rc=$?
assert_eq "approved for this tip → authorized" "0" "$rc"

echo more >> "$TEST_DIR/wt-main/log.txt"
git -C "$TEST_DIR/wt-main" commit -qam "another promotion"
"$SCRIPTS/lv-promote-approval.sh" push --quiet; rc=$?
assert_eq "main moved since the answer → ask again (exit 2)" "2" "$rc"

"$SCRIPTS/lv-gate-open.sh" DEPLOY production-push "push main again?" >/dev/null 2>&1
"$SCRIPTS/lv-gate-close.sh" DEPLOY "declined — not tonight" --decision reject >/dev/null 2>&1
assert_eq "a rejected push for this tip is no longer a candidate" "" "$("$SCRIPTS/lv-list-deploy.sh" 2>/dev/null)"

# A client's LVI-062/063: the same tip, asked again in different words, opened
# a fresh gate with only a NOTE, and withdrawing that duplicate erased the reject.
out=$("$SCRIPTS/lv-gate-open.sh" DEPLOY production-push "push main? this time it deploys to production" 2>&1); rc=$?
assert_eq "a rejected tip re-asked in other words is refused (exit 3)" "3" "$rc"
assert_eq "…and no gate is written for it" "no" \
  "$([ -f "$CLIENT/.claude/orchestrator/gates/DEPLOY.gate" ] && echo yes || echo no)"
case "$out" in
  *"'reject' is already recorded"*) ok "the refusal names the decision of record" ;;
  *) bad "the refusal names the decision of record" "got: $out" ;;
esac
"$SCRIPTS/lv-gate-open.sh" DEPLOY production-push "push main? forced" --force >/dev/null 2>&1
LV_UNATTENDED=1 "$SCRIPTS/lv-gate-close.sh" DEPLOY "duplicate of the reject" --withdraw >/dev/null 2>&1
assert_eq "withdrawing a duplicate keeps the reject of record" "reject" \
  "$(sed -n "s/^GATE_DECISION='\(.*\)'$/\1/p" "$CLIENT/.claude/orchestrator/gates/resolved/DEPLOY.production-push")"
assert_eq "…so the tip is still not a candidate" "" "$("$SCRIPTS/lv-list-deploy.sh" 2>/dev/null)"

echo later >> "$TEST_DIR/wt-main/log.txt"
git -C "$TEST_DIR/wt-main" commit -qam "a newer promotion"
assert_eq "a new main tip is a new question" "DEPLOY" "$("$SCRIPTS/lv-list-deploy.sh" 2>/dev/null)"

# A client's LVI-019: a withdrawal's resolution described its own day ("1/4
# production-push today") and was quoted days later as if it were live.
"$SCRIPTS/lv-gate-open.sh" DEPLOY production-push "push the newer main?" >/dev/null 2>&1
LV_UNATTENDED=1 "$SCRIPTS/lv-gate-close.sh" DEPLOY "standing grant (1/4 production-push today)" --withdraw >/dev/null 2>&1; rc=$?
assert_eq "an unattended worker may withdraw the push gate" "0" "$rc"
out=$("$SCRIPTS/lv-promote-approval.sh" push 2>&1); rc=$?
assert_eq "a withdrawn push gate → not authorized" "1" "$rc"
case "$out" in
  *"withdrawn"*"never answered"*) ok "it says the last gate was withdrawn, not answered" ;;
  *) bad "it says the last gate was withdrawn, not answered" "got: $out" ;;
esac
case "$out" in
  *"1/4 production-push today"*) bad "a withdrawal's stale count is not quoted as live" "got: $out" ;;
  *) ok "a withdrawal's stale count is not quoted as live" ;;
esac
"$SCRIPTS/lv-gate-open.sh" DEPLOY production-push "push the newer main??" >/dev/null 2>&1
out=$(LV_UNATTENDED=1 "$SCRIPTS/lv-gate-close.sh" DEPLOY "wrong" 2>&1); rc=$?
assert_eq "an unattended close with no basis is still refused" "4" "$rc"
case "$out" in
  *"--requestion"*"--withdraw"*) ok "and the refusal names --requestion and --withdraw" ;;
  *) bad "and the refusal names --requestion and --withdraw" "got: $out" ;;
esac
LV_UNATTENDED=1 "$SCRIPTS/lv-gate-close.sh" DEPLOY "moot" --withdraw >/dev/null 2>&1

git -C "$TEST_DIR/wt-main" push -q origin main
git -C "$CLIENT" fetch -q origin
assert_eq "pushed → nothing left to deploy" "" "$("$SCRIPTS/lv-list-deploy.sh" 2>/dev/null)"

# ── 7. one question per deploy: --covers-push (a client's LVI-041) ────────
echo ""
echo "7. a promotion approval that covers the push (LVI-041)"
new_client
push_to release "feature A"
git -C "$CLIENT" fetch -q origin
rel_tip=$(git -C "$CLIENT" rev-parse origin/release)
cd "$CLIENT" || exit 1

"$SCRIPTS/lv-gate-open.sh" DEPLOY production-push "push?" --covers-push >/dev/null 2>&1; rc=$?
assert_eq "--covers-push is refused on any gate but the two promotion gates" "1" "$rc"

"$SCRIPTS/lv-gate-open.sh" DEPLOY deploy-deferred-criteria "DC-001 open — promote?" --covers-push >/dev/null 2>&1
case "$(cat "$CLIENT/.claude/orchestrator/gates/DEPLOY.gate")" in
  *"approving also pushes"*) ok "the question says the answer covers the push" ;;
  *) bad "the question says the answer covers the push" ;;
esac
"$SCRIPTS/lv-gate-close.sh" DEPLOY "ship it" --decision approve >/dev/null 2>&1

git -C "$CLIENT" worktree add -q "$TEST_DIR/wt-main" main
git -C "$TEST_DIR/wt-main" config user.email t@t
git -C "$TEST_DIR/wt-main" config user.name t
git -C "$TEST_DIR/wt-main" merge -q --no-ff "$rel_tip" -m "release: promote to main"
"$SCRIPTS/lv-promote-approval.sh" push --quiet; rc=$?
assert_eq "the promoted main, pushed on the promotion's approval" "0" "$rc"

echo "| PLN-001 | a | complete |" >> "$TEST_DIR/wt-main/plans/REGISTRY.md"
git -C "$TEST_DIR/wt-main" commit -qam "deploy: mark plans complete"
"$SCRIPTS/lv-promote-approval.sh" push --quiet; rc=$?
assert_eq "the deploy's own plans/ bookkeeping does not lapse it" "0" "$rc"

echo hotfix >> "$TEST_DIR/wt-main/app.txt"
git -C "$TEST_DIR/wt-main" add -A; git -C "$TEST_DIR/wt-main" commit -qm "code the human never saw"
"$SCRIPTS/lv-promote-approval.sh" push --quiet; rc=$?
assert_eq "code beyond the approved tip → not covered" "1" "$rc"
git -C "$TEST_DIR/wt-main" reset -q --hard HEAD~1

"$SCRIPTS/lv-gate-open.sh" DEPLOY production-push "push main?" >/dev/null 2>&1
"$SCRIPTS/lv-gate-close.sh" DEPLOY "not tonight" --decision reject >/dev/null 2>&1
"$SCRIPTS/lv-promote-approval.sh" push --quiet; rc=$?
assert_eq "a rejected push for this very tip still wins" "1" "$rc"

new_client
push_to release "feature B"
git -C "$CLIENT" fetch -q origin
cd "$CLIENT" || exit 1
"$SCRIPTS/lv-gate-open.sh" DEPLOY deploy-deferred-criteria "DC-002 open — promote?" >/dev/null 2>&1
"$SCRIPTS/lv-gate-close.sh" DEPLOY "ship it" --decision approve >/dev/null 2>&1
git -C "$CLIENT" worktree add -q "$TEST_DIR/wt-main" main
git -C "$TEST_DIR/wt-main" merge -q --no-ff origin/release -m "release: promote to main"
"$SCRIPTS/lv-promote-approval.sh" push --quiet; rc=$?
assert_eq "without --covers-push the push is still its own question" "1" "$rc"

# ── 8. a lead of harness bookkeeping only ships nothing (a client's LVI-061) ──
echo ""
echo "8. harness bookkeeping alone is not a deploy (LVI-061)"
new_client
cd "$CLIENT" || exit 1
git -C "$CLIENT" worktree add -q "$TEST_DIR/wt-main" main
git -C "$TEST_DIR/wt-main" config user.email t@t
git -C "$TEST_DIR/wt-main" config user.name t
mkdir -p "$TEST_DIR/wt-main/.claude" "$TEST_DIR/wt-main/bugs"
echo 16.38.2 > "$TEST_DIR/wt-main/.claude/workflow-version"
echo "## LVI-054 resolved" > "$TEST_DIR/wt-main/WORKFLOW-ISSUES.md"
echo "# workflow" > "$TEST_DIR/wt-main/WORKFLOW.md"
echo "| PLN-001 | a | complete |" >> "$TEST_DIR/wt-main/plans/REGISTRY.md"
git -C "$TEST_DIR/wt-main" add -A; git -C "$TEST_DIR/wt-main" commit -qm "harness sync, issue resolved, registry"
"$SCRIPTS/lv-ships-code.sh" origin/main main >/dev/null 2>&1; rc=$?
assert_eq "lv-ships-code.sh: main ahead by bookkeeping only → exit 1" "1" "$rc"
assert_eq "…and unpushed bookkeeping is not a DEPLOY candidate" "" "$("$SCRIPTS/lv-list-deploy.sh" 2>/dev/null)"

git -C "$CLIENT" worktree add -q "$TEST_DIR/wt-release" release
git -C "$TEST_DIR/wt-release" config user.email t@t
git -C "$TEST_DIR/wt-release" config user.name t
mkdir -p "$TEST_DIR/wt-release/bugs/open"
echo "# BUG-002" > "$TEST_DIR/wt-release/bugs/open/BUG-002.md"
git -C "$TEST_DIR/wt-release" add -A; git -C "$TEST_DIR/wt-release" commit -qm "bug: BUG-002 filed"
git -C "$TEST_DIR/wt-release" push -q origin release
git -C "$CLIENT" fetch -q origin
assert_eq "a release lead of bookkeeping only is not a DEPLOY candidate" "" "$("$SCRIPTS/lv-list-deploy.sh" 2>/dev/null)"

push_to release "real work"
git -C "$CLIENT" fetch -q origin
assert_eq "code on release is a candidate, and the bookkeeping rides along" "DEPLOY" "$("$SCRIPTS/lv-list-deploy.sh" 2>/dev/null)"

echo code >> "$TEST_DIR/wt-main/app.txt"
git -C "$TEST_DIR/wt-main" add -A; git -C "$TEST_DIR/wt-main" commit -qm "a promotion that ships code"
"$SCRIPTS/lv-ships-code.sh" origin/main main >/dev/null 2>&1; rc=$?
assert_eq "lv-ships-code.sh: main ahead with code → exit 0" "0" "$rc"
"$SCRIPTS/lv-ships-code.sh" origin/main >/dev/null 2>&1; rc=$?
assert_eq "lv-ships-code.sh: one argument is a usage error" "2" "$rc"

# The project's own non-shipping paths (a client's LVI-067).
echo ""
echo "8b. non_shipping_paths hold a batch too (LVI-067)"
new_client
cd "$CLIENT" || exit 1
for b in main release; do
  git -C "$CLIENT" worktree add -q "$TEST_DIR/wt-$b" "$b"
  git -C "$TEST_DIR/wt-$b" config user.email t@t; git -C "$TEST_DIR/wt-$b" config user.name t
done
# put <branch> <file>: commit one change to <file> on <branch>
put() {
  local w="$TEST_DIR/wt-$1"
  mkdir -p "$(dirname "$w/$2")"; echo x >> "$w/$2"
  git -C "$w" add -A; git -C "$w" commit -qm "change $2"
}
ships() { "$SCRIPTS/lv-ships-code.sh" origin/main main >/dev/null 2>&1; echo $?; }
put main docs/clients.md; put main tests/unit/ATests.cs; put main plans/x.md
assert_eq "docs and tests ship while the project lists nothing" "0" "$(ships)"
printf 'non_shipping_paths:\n  - "docs/"   # prose\n  - tests/\n' >> levain.yml
assert_eq "listed under non_shipping_paths, they do not" "1" "$(ships)"
case "$("$SCRIPTS/lv-ships-code.sh" origin/main main)" in
  *"non_shipping_paths (docs/ tests/)"*) ok "…and the line names the paths that held it" ;;
  *) bad "…and the line names the paths that held it" ;;
esac
assert_eq "unpushed main holding only those is not a DEPLOY candidate" "" "$("$SCRIPTS/lv-list-deploy.sh" 2>/dev/null)"
put release docs/more.md
git -C "$TEST_DIR/wt-release" push -q origin release; git fetch -q origin
assert_eq "nor is release" "" "$("$SCRIPTS/lv-list-deploy.sh" 2>/dev/null)"
put main src/docs/page.txt
assert_eq "a docs/ folder inside src/ is not the listed one" "0" "$(ships)"
assert_eq "one shipping change releases the whole held lead" "DEPLOY" "$("$SCRIPTS/lv-list-deploy.sh" 2>/dev/null)"
git -C "$TEST_DIR/wt-main" push -q origin main; git fetch -q origin
put main docs/again.md
assert_eq "compared with origin/main, so the next docs-only lead is held again" "1" "$(ships)"
printf '  - "../outside"\n' >> levain.yml
assert_eq "a pathspec git rejects answers 'ships', the side that asks" "0" "$(ships)"

# ── 9. the push question names the plans it carries (a client's LVI-064) ──
echo ""
echo "9. production-push names the plans whose code is in the push (LVI-064)"
new_client
cd "$CLIENT" || exit 1
W="$TEST_DIR/wt-main"
git -C "$CLIENT" worktree add -q "$W" main
git -C "$W" config user.email t@t; git -C "$W" config user.name t
# commit_in <file> <subject>
commit_in() { mkdir -p "$(dirname "$W/$1")"; echo "$2" >> "$W/$1"; git -C "$W" add -A; git -C "$W" commit -qm "$2"; }
field() { printf '%s\n' "$out" | sed -n "s/^$1=//p"; }
gate_q() { sed -n "s/^GATE_QUESTION='\(.*\)'$/\1/p" "$CLIENT/.claude/orchestrator/gates/DEPLOY.gate" 2>/dev/null; }

# PLN-080: a commit that names it. PLN-081: only its merge does.
commit_in src/a.txt "implement(PLN-080-role): step 1 — mentions PLN-070"
git -C "$W" checkout -q -b feature/PLN-081-pin
commit_in src/b.txt "pin the package"
git -C "$W" checkout -q main
git -C "$W" merge -q --no-ff feature/PLN-081-pin -m "Merge branch 'feature/PLN-081-pin' into develop"
# PLN-083: specced, never built. One of its commits edits a doc beside the plan.
commit_in plans/PLN-083-x/plan.md "spec(PLN-083-x): plan drafted"
commit_in docs/clients.md "consistency(PLN-083-x): closure checked — amended PLN-083"
commit_in src/c.txt "hand fix"

out=$("$SCRIPTS/lv-batch-plans.sh" origin/main main 2>&1); rc=$?
assert_eq "lv-batch-plans.sh answers" "0" "$rc"
assert_eq "plans with code: by commit subject and by merge" "PLN-080 PLN-081" "$(field BATCH_PLANS)"
assert_eq "a plan with only its spec is records only" "PLN-083" "$(field BATCH_RECORDS_ONLY)"
assert_eq "code that belongs to no plan is counted" "1" "$(field BATCH_UNNAMED)"
"$SCRIPTS/lv-batch-plans.sh" origin/nope main >/dev/null 2>&1; rc=$?
assert_eq "an unreadable range is exit 2, not 'no plans'" "2" "$rc"

out=$("$SCRIPTS/lv-gate-open.sh" DEPLOY production-push "Push main? Release batch includes PLN-083" 2>&1); rc=$?
assert_eq "a question naming a plan with no code in the push is refused" "1" "$rc"
assert_eq "…and opens nothing" "" "$(gate_q)"
"$SCRIPTS/lv-gate-open.sh" DEPLOY production-push "Push main?" >/dev/null 2>&1; rc=$?
assert_eq "a question naming none opens" "0" "$rc"
case "$(gate_q)" in
  *"code this carries: PLN-080 PLN-081;"*"none of their code: PLN-083"*) ok "…and carries the plans read from the commits" ;;
  *) bad "…and carries the plans read from the commits" "got: $(gate_q)" ;;
esac
before=$(gate_q)
"$SCRIPTS/lv-gate-open.sh" DEPLOY production-push "$before" --requestion >/dev/null 2>&1; rc=$?
assert_eq "its own wording passed back is accepted" "0" "$rc"
"$SCRIPTS/lv-gate-open.sh" DEPLOY production-push "Push main now?" --requestion >/dev/null 2>&1
case "$(gate_q)" in
  "Push main now?"*"PLN-080 PLN-081"*) ok "a --requestion carries the plans too" ;;
  *) bad "a --requestion carries the plans too" "got: $(gate_q)" ;;
esac

# The branch's second merge arrives a push later than its code.
git -C "$W" push -q origin main; git -C "$CLIENT" fetch -q origin
git -C "$W" checkout -q -b side "main~4"
git -C "$W" merge -q --no-ff feature/PLN-081-pin -m "Merge branch 'feature/PLN-081-pin' again" 2>/dev/null
git -C "$W" commit -q --allow-empty -m "registry(PLN-081): complete"
git -C "$W" checkout -q main
git -C "$W" merge -q --no-ff side -m "sync" 
out=$("$SCRIPTS/lv-batch-plans.sh" origin/main main 2>&1)
assert_eq "a plan already shipped is not named again by a later merge" "|PLN-081" "$(field BATCH_PLANS)|$(field BATCH_RECORDS_ONLY)"

echo ""
echo "=================="
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
