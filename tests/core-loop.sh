#!/usr/bin/env bash
# core-loop.sh — the core pipeline scripts in an installed project, through
# scripts/lv-exec.sh, as native Windows Git Bash supports them (the
# coordinator's LVI-105, point 5b). Public CI runs it under Git Bash; it is
# also part of the local suite.
#
#   1. lv-exec.sh dispatches into the installed build.
#   2. Counters: --peek answers without taking; a take moves the counter.
#   3. Registry: lv-registry-add.sh adds a committed draft row,
#      lv-registry-update.sh moves it, lv-plan-info.sh reads it back.
#   4. Claims: a live other session's claim refuses --if-free; once its owner
#      is gone the claim is free; lv-unclaim.sh releases ours.
#   5. Bugs: lv-bug-new.sh files one, lv-list-bugs.sh lists it,
#      lv-bug-close.sh closes it.
#   6. lv-issue.sh files a harness issue and resolves it.
#   7. install.sh's atomic replace while a bash process holds installed
#      scripts open: the re-install succeeds, flips scripts/current, the
#      holder still reads the whole file it opened, and the dispatcher it
#      replaced works.
#
# Usage: ./tests/core-loop.sh     Exit 0 if all pass, 1 on any failure.
set -uo pipefail
LIB_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PASS=0; FAIL=0
T=$(cd "$(mktemp -d)" && pwd -P)
cleanup() {
  local p; for p in "${SLEEPER:-}" "${HOLDER:-}"; do [ "${p:-0}" -gt 0 ] 2>/dev/null && kill "$p" 2>/dev/null; done
  rm -rf "$T"; return 0
}
trap cleanup EXIT
ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1" "no [$3] in: $2" ;; esac; }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "expected [$3], got [$2]"; fi; }
export LV_PACKS='' GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export XDG_CACHE_HOME="$T/xdg" LV_HOUSEKEEP=0 LV_FILING_PUSH=0
unset LV_SESSION_PID CLAUDE_PID LV_CLAIM_PID LV_UNATTENDED

P="$T/p"; mkdir -p "$P"
( cd "$P" && git init -q -b develop && printf '# p\n' > README.md && git add README.md && git commit -qm init )
printf 'project_slug: "core"\n' > "$P/levain.yml"
install_into() { LV_INSTALL_NO_COMMIT=1 bash "$LIB_ROOT/install.sh" "$P" >"$T/install.$1.log" 2>&1; }
install_into 1 || { echo "install failed"; tail -20 "$T/install.1.log"; exit 1; }
( cd "$P" && git add -A && git commit -qm "install levain" )
cd "$P" || exit 1
X() { scripts/lv-exec.sh "$@"; }
state_of() { awk -F'|' -v id="$1" '{ gsub(/ /, "", $2) } $2 == id { gsub(/ /, "", $4); print $4 }' plans/REGISTRY.md; }

echo "── 1. lv-exec.sh ──"
out=$(X lv-plan-info.sh --help 2>&1); rc=$?
assert_eq "dispatches an installed script" "$rc" "0"
build=$(tr -d '[:space:]' < scripts/current)
has "out of the published build" "$(ls scripts/gen/)" "$build"

echo "── 2. counters ──"
peek=$(X lv-counter-next.sh PLN --peek 2>&1)
case "$peek" in PLN-[0-9][0-9][0-9]) ok "--peek answers an ID ($peek)" ;; *) bad "--peek answers an ID" "$peek" ;; esac
assert_eq "--peek takes nothing" "$(X lv-counter-next.sh PLN --peek 2>&1)" "$peek"
# A take commits the counter, and the commit's secret scan says so on stdout.
id=$(X lv-counter-next.sh PLN 2>/dev/null | grep -E '^PLN-[0-9]+$')
assert_eq "a take gets the peeked ID" "$id" "$peek"
n=${id#PLN-}; next=$(printf 'PLN-%03d' $((10#$n + 1)))
assert_eq "and moves the counter" "$(X lv-counter-next.sh PLN --peek 2>&1)" "$next"
( git add plans/REGISTRY.md && git commit -qm "take $id" ) >/dev/null 2>&1

echo "── 3. registry and plan-info ──"
mkdir -p "plans/$id-core"
printf '# %s-core\n\n## Goal\nThe core loop runs.\n\n## Review\n> **2026-12-17 — Plan Review**\n> **Result:** Approved\n' "$id" > "plans/$id-core/plan.md"
git add "plans/$id-core" && git commit -qm "plan $id" >/dev/null
out=$(X lv-registry-add.sh "$id" core 2>&1); rc=$?
assert_eq "lv-registry-add.sh exits 0" "$rc" "0"
assert_eq "the row is a draft" "$(state_of "$id")" "draft"
assert_eq "and committed" "$(git status --porcelain plans/REGISTRY.md)" ""
out=$(X lv-review-stamp.sh "$id" 2>&1) || bad "lv-review-stamp.sh stamps the review" "$(printf '%s' "$out" | tail -5)"
out=$(X lv-registry-update.sh "$id" draft ready 2>&1); rc=$?
assert_eq "lv-registry-update.sh draft→ready exits 0" "$rc" "0"
[ "$rc" = 0 ] || printf "%s\n" "$out" | tail -3
assert_eq "the row is ready" "$(state_of "$id")" "ready"
info=$(X lv-plan-info.sh "$id" 2>&1); rc=$?
assert_eq "lv-plan-info.sh exits 0" "$rc" "0"
PLAN_STATE=""; PLAN_SLUG=""; PLAN_GOAL=""
eval "$info" 2>/dev/null
assert_eq "it reads the state" "$PLAN_STATE" "ready"
assert_eq "the slug" "$PLAN_SLUG" "core"
assert_eq "and the goal, with no CR" "$PLAN_GOAL" "The core loop runs."

echo "── 4. claims ──"
sleep 120 & SLEEPER=$!
out=$(X lv-claim.sh "$id" --pid "$SLEEPER" 2>&1); rc=$?
assert_eq "a claim for another live session" "$rc" "0"
rc=0; out=$(X lv-claim.sh "$id" --if-free 2>&1) || rc=$?
[ "$rc" -ne 0 ] && ok "--if-free refuses it while that session lives (rc=$rc)" || bad "--if-free refuses a live claim" "$out"
kill "$SLEEPER" 2>/dev/null; wait "$SLEEPER" 2>/dev/null; SLEEPER=0
rc=0; out=$(X lv-claim.sh "$id" --if-free 2>&1) || rc=$?
assert_eq "once its owner is gone the claim is free" "$rc" "0"
rc=0; X lv-unclaim.sh "$id" >/dev/null 2>&1 || rc=$?
assert_eq "lv-unclaim.sh releases it" "$rc" "0"
assert_eq "and no claim is left" "$(ls .claude/orchestrator/claims/"$((10#$n))"/.wf-claim 2>/dev/null)" ""

echo "── 5. bugs ──"
out=$(X lv-bug-new.sh "A core bug" --severity Low --source "test:core-loop" 2>&1); rc=$?
assert_eq "lv-bug-new.sh exits 0" "$rc" "0"
bug=$(printf '%s\n' "$out" | grep -oE 'BUG-[0-9]{3}' | head -1)
[ -n "$bug" ] && ok "it names the bug ($bug)" || bad "it names the bug" "$out"
has "the bug is open" "$(ls bugs/open/)" "$bug"
has "lv-list-bugs.sh lists it" "$(X lv-list-bugs.sh 2>&1)" "$bug"
out=$(X lv-bug-close.sh "$bug" --wont-fix --note "core loop" 2>&1); rc=$?
assert_eq "lv-bug-close.sh exits 0" "$rc" "0"
has "the bug is closed" "$(ls bugs/closed/)" "$bug"
assert_eq "and no longer open" "$(compgen -G "bugs/open/$bug*" | wc -l | tr -d ' ')" "0"

echo "── 6. lv-issue ──"
out=$(X lv-issue.sh --source core-loop --expected "e" --actual "a" --context "c" 2>&1); rc=$?
assert_eq "lv-issue.sh exits 0" "$rc" "0"
lvi=$(grep -oE '^## LVI-[0-9]+' WORKFLOW-ISSUES.md 2>/dev/null | tail -1 | sed 's/^## //')
[ -n "$lvi" ] && ok "it filed $lvi" || bad "it filed an issue" "$out"
out=$(X lv-issue.sh --resolve "$lvi" "done" 2>&1); rc=$?
assert_eq "--resolve exits 0" "$rc" "0"
has "and the entry says so" "$(awk -v h="## $lvi" '$0 ~ "^" h {f=1} f' WORKFLOW-ISSUES.md)" "resolved"

echo "── 7. the atomic replace, under a bash holding installed scripts open ──"
old=$(tr -d '[:space:]' < scripts/current)
held="scripts/gen/$old/v2.00/lv-plan-info.sh"
cp scripts/lv-exec.sh "$T/exec.before"; cp "$held" "$T/held.before"
# The holder opens both, waits for the re-install, then reads them through.
bash -c 'exec 3<"$1" 4<"$2"; while [ ! -e "$3" ]; do sleep 0.2; done; cat <&3 > "$4"; cat <&4 > "$5"' \
  _ scripts/lv-exec.sh "$held" "$T/go" "$T/exec.read" "$T/held.read" &
HOLDER=$!
sleep 1
sleep 1   # a new build ID: it carries the second
rc=0; install_into 2 || rc=$?
assert_eq "the re-install succeeds while they are open" "$rc" "0"
[ "$rc" = 0 ] || tail -15 "$T/install.2.log"
new=$(tr -d '[:space:]' < scripts/current)
[ -n "$new" ] && [ "$new" != "$old" ] && ok "scripts/current flipped ($old → $new)" || bad "scripts/current flipped" "$old → $new"
assert_eq "the previous build is kept" "$([ -d "scripts/gen/$old" ] && echo kept)" "kept"
# A third: the held build is now neither current nor previous. Where pgrep can
# see the holder it is kept; where it cannot (Git Bash), removing it must not
# fail the install or the holder.
sleep 1
rc=0; install_into 3 || rc=$?
assert_eq "a third install, retiring the held build, succeeds" "$rc" "0"
[ "$rc" = 0 ] || tail -15 "$T/install.3.log"
new=$(tr -d '[:space:]' < scripts/current)
touch "$T/go"; wait "$HOLDER"; HOLDER=0
cmp -s "$T/exec.before" "$T/exec.read" && ok "the holder read the whole dispatcher it opened" \
  || bad "the holder read the whole dispatcher it opened" "$(wc -c < "$T/exec.read") of $(wc -c < "$T/exec.before") bytes"
cmp -s "$T/held.before" "$T/held.read" && ok "and the whole script in the old build" \
  || bad "and the whole script in the old build" "$(wc -c < "$T/held.read") of $(wc -c < "$T/held.before") bytes"
out=$(X lv-plan-info.sh "$id" 2>&1); rc=$?
assert_eq "the replaced dispatcher resolves the new build" "$rc" "0"
has "and answers" "$out" "PLAN_STATE='ready'"
assert_eq "nothing installed carries a CR" "$(grep -rlI "$(printf '\r')" scripts .claude/skills 2>/dev/null | head -3)" ""

echo
echo "Passed: $PASS   Failed: $FAIL"
[ "$FAIL" -eq 0 ]
