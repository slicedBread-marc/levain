#!/usr/bin/env bash
# push-pace.sh — production pushes are paced (the coordinator's LVI-128).
#
# A daily ceiling parked the fifth push of a morning on a person until
# midnight. With orchestrator.autonomy.push_gap_minutes the daemon holds the
# next deploy until the gap since the last push has passed, without a gate.
# These tests push to a bare origin and move LV_NOW, the clock.
#
# Usage: ./tests/push-pace.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PASS=0
FAIL=0
TEST_DIR=$(mktemp -d)
trap 'rm -rf "$TEST_DIR"' EXIT
export XDG_CACHE_HOME="$TEST_DIR/xdg-cache" LV_HOUSEKEEP=0 LV_TZ=UTC

ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want [$2], got [$3]"; fi; }
assert_has() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1" "want [$2] in [$3]" ;; esac; }
section() { echo ""; echo "── $1"; }

SD="$TEST_DIR/scripts"
cp -R "${LV_TEST_SCRIPT_DIR:-$REPO_ROOT/scripts/v2.00}" "$SD"
B="$SD/lv-push-pace.sh"

P="$TEST_DIR/proj"
git init -q --bare "$TEST_DIR/origin.git"
mkdir -p "$P/plans" && cd "$P" || exit 1
git init -qb develop . && git config user.email t@t && git config user.name t
git remote add origin "$TEST_DIR/origin.git"
printf '.claude/\n' > .gitignore
cfg() {   # cfg [<extra autonomy lines>]
  { printf 'project_slug: "demo"\nprojectProfile:\n  tier: pre-launch\norchestrator:\n  enabled: true\n'
    [ $# -eq 0 ] || printf '  autonomy:\n%s\n' "$1"; } > levain.yml
}
GAP='    push_gap_minutes: 120'
printf '# Plan Registry\n\n| ID | Slug | State | Priority | Branch | Updated | WF | Tags | Deps |\n|-|-|-|-|-|-|-|-|-|\n| PLN-001 | s | complete | High | — | 2026-12-01 | 16 | | |\n\n<!-- Counter: 2 -->\n' > plans/REGISTRY.md
echo base > src.txt; cfg; git add -A; git commit -qm seed
git branch release; git branch main
printf 'levain.yml\n' >> .git/info/exclude; git rm -q --cached levain.yml; git commit -qm "cfg out"

T0=1800000000                                        # 2027-01-15 08:00 UTC
# push_at <epoch> — push main to origin, with the reflog stamped at <epoch>.
push_at() { GIT_COMMITTER_DATE="$1 +0000" git push -q origin main; }
ship() {   # ship <word> — one commit of code reaches release, tested and pushed
  local wt="$TEST_DIR/rel"
  git worktree add -q "$wt" release
  ( cd "$wt" && echo "$1" >> src.txt && git commit -qam "feat(PLN-001): $1" )
  git worktree remove "$wt"; git push -q origin release
}
promote() { git branch -qf main release; }
at() { LV_NOW=$((T0 + $1 * 60)) "$B" "${2:---due}"; }  # at <minutes after T0> [mode]
due() { at "$1" >/dev/null 2>&1 && echo go || echo wait; }

# ═══════════════════════════════════════════════════════════════════════
section "No gap set: nothing changes"
push_at "$T0"; ship one
assert_eq "a push a minute ago holds nothing" "go" "$(due 1)"
assert_eq "--status is silent" "" "$(at 1 --status)"
assert_eq "--field is -" "-" "$(at 1 --field)"
cfg '    push_gap_minutes: 0'
assert_eq "0 is the same as unset" "go" "$(due 1)"

section "The gap runs from the last push"
cfg "$GAP"
assert_eq "at 1m: waits" "wait" "$(due 1)"
assert_eq "it says when it may go" "next push at 10:00 or later (120m apart, last at 08:00)" "$(at 1)"
assert_eq "the same line at 90m, so it is logged once" "$(at 1)" "$(at 90)"
assert_eq "--status says it too" "$(at 1)" "$(at 1 --status)"
assert_eq "--field is the time" "10:00" "$(at 1 --field)"
assert_eq "at 119m: still waits" "wait" "$(due 119)"
assert_eq "at 120m: goes" "go" "$(due 120)"
assert_eq "and the board line is gone" "-" "$(at 120 --field)"
assert_has "a turn past midnight carries its date" "next push at 2027-01-16 00:30" \
  "$(GIT_COMMITTER_DATE="$((T0 + 870 * 60)) +0000" git update-ref -m "update by push" refs/remotes/origin/main release; at 871)"
git update-ref -d refs/remotes/origin/main; push_at "$T0"

section "A fetch is not a push, and an empty reflog falls back to the event log"
git update-ref -d refs/remotes/origin/main; git fetch -q origin
assert_eq "only fetched: no push on record, goes" "go" "$(due 1)"
mkdir -p .claude/orchestrator
printf '2027-01-15T07:30:00Z\tautonomy-use\tDEPLOY\tproduction-push authorized by default\n' > .claude/orchestrator/events.log
assert_eq "the last authorized push counts instead" "next push at 09:30 or later (120m apart, last at 07:30)" "$(at 1)"
rm -f .claude/orchestrator/events.log
git update-ref -d refs/remotes/origin/main; push_at "$T0"

section "A promoted main that is not pushed yet waits like the rest"
promote
assert_eq "waits" "wait" "$(due 1)"
assert_eq "and shows its time, though no plan is counted" "10:00" "$(at 1 --field)"

section "A person's approval goes ahead of the gap"
gate() { "$SD/lv-gate-open.sh" "$@" >/dev/null 2>&1; }
cfg "$GAP"$'\n    attended_for:\n      - production-push'   # else the push needs no gate
gate DEPLOY production-push "Push main?"
assert_eq "an open question: the board does not blame the clock" "-" "$(at 1 --field)"
"$SD/lv-gate-close.sh" DEPLOY "yes" --decision approve >/dev/null 2>&1
assert_eq "approved: goes at 1m" "go" "$(due 1)"
assert_eq "and says why" "a person approved this push" "$(at 1)"
push_at "$((T0 + 60))"; ship two
assert_eq "that approval does not wave the next batch through" "wait" "$(due 2)"

section "A failed production deploy stops the line until a person answers"
gate PLN-001 deploy-health "Production is not healthy"
assert_eq "waits, long after the gap" "wait" "$(due 900)"
assert_has "it names the gate" "deploy-health on PLN-001" "$(at 900)"
assert_eq "--field says held" "held" "$(at 900 --field)"
cfg
assert_eq "with no gap set it holds nothing, as before" "go" "$(due 900)"
cfg "$GAP"
"$SD/lv-gate-close.sh" PLN-001 "looked: fixed forward" >/dev/null 2>&1
assert_eq "answered: goes" "go" "$(due 900)"

section "The daemon holds DEPLOY, starts nothing and parks nothing"
sweep() { "$SD/lv-orchestrate.sh" --sweep --dry-run 2>/dev/null; }
now=$(date +%s)
git update-ref -d refs/remotes/origin/main; push_at "$now"; git branch -qf main origin/main
case "$(sweep)" in *"would spawn: deploy DEPLOY"*) bad "a push just now: DEPLOY is not dispatched" ;; *) ok "a push just now: DEPLOY is not dispatched" ;; esac
assert_eq "and has no gate" "" "$("$SD/lv-list-gates.sh" DEPLOY 2>/dev/null)"
git update-ref -d refs/remotes/origin/main; push_at "$((now - 7260))"
assert_has "121 minutes after it, it is" "would spawn: deploy DEPLOY" "$(sweep)"

section "The boards"
git update-ref -d refs/remotes/origin/main; push_at "$now"
t=$(LV_TZ=UTC "$B" --field)
assert_has "lv-tray --fields carries push_wait" "push_wait=$t" "$("$SD/lv-tray.sh" --fields 2>/dev/null)"
assert_has "lv-tray prints the line" "next push at" "$(NO_COLOR=1 "$SD/lv-tray.sh" 2>/dev/null)"
fn=$(sed -n '/^push_wait_of()/,/^}/p' "$SD/lv-rack.sh")
rackw() { ( eval "$fn"; f_tray=("$1"); push_wait_of 0 ); }
assert_eq "the rack reads the time" "14:29" "$(rackw $'daemon=on\tintake=0\tpush_wait=14:29')"
assert_eq "and nothing from -" "" "$(rackw $'push_wait=-\tx=1')"
assert_eq "or from an older client" "" "$(rackw $'daemon=on\tintake=0')"

section "max_pushes_per_day is production-push's own ceiling"
mkdir -p .claude/orchestrator
auth() { "$SD/lv-autonomy.sh" "$1" --check >/dev/null 2>&1; echo $?; }
stamp=$(date -u +%Y-%m-%dT%H:%M:%SZ)
for a in production-push production-push deploy deploy; do
  printf '%s\tautonomy-use\t—\t%s authorized by default\n' "$stamp" "$a"
done > .claude/orchestrator/events.log
cfg "$GAP"$'\n    max_pushes_per_day: 2'
assert_eq "two pushes of two: refused" "1" "$(auth production-push)"
assert_eq "deploy keeps its own" "0" "$(auth deploy)"
cfg "$GAP"$'\n    max_unattended_per_day: 2\n    max_pushes_per_day: 3'
assert_eq "three pushes allowed, over the shared two" "0" "$(auth production-push)"
assert_eq "where deploy stops" "1" "$(auth deploy)"
assert_has "--show prints the gap" "120m between production pushes" "$("$SD/lv-autonomy.sh" --show)"
cfg '    push_gap_minutes: 2h'
assert_eq "a gap it cannot read authorizes nothing" "2" "$(auth production-push)"

echo ""
echo "push-pace: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
