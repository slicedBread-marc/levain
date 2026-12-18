#!/usr/bin/env bash
# lv-end-state.sh [--count | --ready] [--since <YYYY-MM-DD>]
#
# What a human owes a pre-launch project at its end state (a client's LVI-034).
#
# A pre-launch project does not stop for questions a worker can answer: the
# worker's recommendation closes the gate (lv-gate-open.sh --recommend), and its
# eyes criteria ship onto the plan's post-ship checklist (lv-manual-gate.sh
# PRELAUNCH, lv-lane.sh answer). Both are deferred, not dropped. This lists them
# in one place, for the review that replaces the gates:
#
#   1. DECISIONS   every gate answered by its recommendation — when, which
#                  plan, which gate, what was decided. From the resolved-gate
#                  ledger, so a decision a later close overwrote is still here.
#   2. CHECKLIST   every unticked post-ship checklist item, by plan. Tick it in
#                  plan.md when it holds; file a bug when it does not.
#   3. DEFERRED    how many plans/deferred-criteria.md rows are still open
#                  (external, soak, unbuilt) — lv-deferred-check.sh has them.
#   4. REGRESSION  with projectProfile.testMode: relaxed written down, a green
#                  full regression on the release tip is owed before live_from
#                  is set: no plan ran the whole suite (the coordinator's
#                  LVI-074, phase 5). The key is read, not wf_test_mode: going
#                  live turns the mode strict, and what shipped under relaxed
#                  is still untested then. A strict project owes nothing here.
#
# Read-only. Exit 0 always, unless the project cannot be found, except --ready.
#
#   --count          one line: DECISIONS=<n> CHECKLIST=<n> DEFERRED=<n>
#                    REGRESSION=<1 owed, 0 not>
#   --ready          may live_from be set, as far as the regression goes? Exit 0
#                    yes; 1 no, saying why. Sections 1 to 3 are a human's to
#                    judge, so they never fail it
#   --since <date>   decisions on or after this UTC date only

set -euo pipefail

# shellcheck source=lv-orch-lib.sh
source "$(dirname "$0")/lv-orch-lib.sh"

count_only=false
ready=false
since=""
while [ $# -gt 0 ]; do
  case "$1" in
    --count) count_only=true; shift ;;
    --ready) ready=true; shift ;;
    --since) since="${2:?--since requires YYYY-MM-DD}"; shift 2 ;;
    *) echo "Usage: $0 [--count | --ready] [--since YYYY-MM-DD]" >&2; exit 2 ;;
  esac
done

root=$(wf_develop_root)

# owed=1 while a green regression is missing; reg says what is known.
owed=0
reg="not asked for — testMode is strict"
if [ "$(wf_cfg projectProfile.testMode strict)" = "relaxed" ]; then
  rc=0
  st=$("$(dirname "$0")/lv-regress.sh" --status) || rc=$?
  tip=$(printf '%s\n' "$st" | sed -n 's/^REGRESS_TIP=//p')
  case "$rc" in
    0) reg="green on release ${tip:0:9}" ;;
    1) owed=1; reg="RED on release ${tip:0:9} — fix it and get a green run before live_from is set" ;;
    *) owed=1
       if [ "${tip:-none}" = none ]; then reg="OWED — there is no release branch to run it on"
       else reg="OWED — no verdict on release ${tip:0:9}; run scripts/lv-exec.sh lv-regress.sh before live_from is set"; fi ;;
  esac
fi
if $ready; then
  echo "Full regression: $reg"
  exit "$owed"
fi
resolved="$(wf_orch_dir)/gates/resolved"

# <when> TAB <id> TAB <gate> TAB <answer>
decisions=""
if [ -d "$resolved" ]; then
  decisions=$(for f in "$resolved"/*.log; do
    [ -f "$f" ] || continue
    id=$(basename "$f"); id="${id%%.*}"
    grep -F "$LV_SELF_ANSWER_MARK" "$f" | awk -F'\t' -v id="$id" -v since="$since" -v mark="$LV_SELF_ANSWER_MARK: " '
      substr($1, 1, 10) >= since {
        a = $4; i = index(a, mark); if (i) a = substr(a, i + length(mark))
        print $1 "\t" id "\t" $2 "\t" a
      }' || true
  done | sort)
fi

# <plan-dir> TAB <item>
checklist=$(for p in "$root"/plans/*/plan.md; do
  [ -f "$p" ] || continue
  awk -v d="$(basename "$(dirname "$p")")" '
    /^## Post-ship checklist([ \t]|$)/ { f = 1; next }
    /^## / { f = 0 }
    f && /^- \[ \]/ { sub(/^- \[ \] */, ""); print d "\t" $0 }' "$p"
done)

deferred=0
if [ -f "$root/plans/deferred-criteria.md" ]; then
  deferred=$(grep -c '| open |' "$root/plans/deferred-criteria.md" || true)
fi

n_dec=$(printf '%s' "$decisions" | grep -c . || true)
n_chk=$(printf '%s' "$checklist" | grep -c . || true)

if $count_only; then
  echo "DECISIONS=$n_dec CHECKLIST=$n_chk DEFERRED=$deferred REGRESSION=$owed"
  exit 0
fi

if wf_prelaunch; then
  echo "End-state review — $(wf_cfg project_slug "$(basename "$root")"), pre-launch"
elif wf_staging_declared; then
  echo "End-state review — $(wf_cfg project_slug "$(basename "$root")"), live with staging declared: what is listed was decided or deferred under the staging posture; a promotion to main waits on unticked items in its batch (lv-staging-promote.sh)"
else
  echo "End-state review — $(wf_cfg project_slug "$(basename "$root")"), NOT pre-launch: nothing new is deferred here; what is listed predates going live"
fi
echo ""

echo "1. Decisions taken on a worker's recommendation ($n_dec)${since:+ since $since}"
if [ "$n_dec" -eq 0 ]; then
  echo "   none"
else
  printf '%s\n' "$decisions" | awk -F'\t' '{ printf "   %s  %-8s %-15s %s\n", substr($1, 1, 16), $2, $3, $4 }'
fi
echo "   Disagree with one? Reopen it with a directive or a bug; the decision stays in the ledger."
echo ""

echo "2. Shipped without eyes — post-ship checklist ($n_chk)"
if [ "$n_chk" -eq 0 ]; then
  echo "   none"
else
  printf '%s\n' "$checklist" | awk -F'\t' '
    $1 != last { print "   " $1; last = $1 }
    { print "     - " $2 }'
fi
echo "   Holds: tick it in that plan.md. Does not: /lv-bug, naming the plan."
echo ""

echo "3. Deferred criteria still open: $deferred (scripts/lv-exec.sh lv-deferred-check.sh)"
echo ""

echo "4. Full regression: $reg"
