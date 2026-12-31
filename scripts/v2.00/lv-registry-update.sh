#!/usr/bin/env bash
# lv-registry-update.sh <plan-id> <from-state> <to-state> [branch] [--commit "msg" [--add file ...]]
# Updates a plan's state in REGISTRY.md and sets the date to today.
# If branch is provided, updates the Branch column too.
# If branch is "-", clears the Branch column to "—".
#
# --note "text"    Record WHY this transition happened, atomically with it.
#
#                  The note goes to the plan's progress.md, under `## Notes`,
#                  dated and stamped with the transition — not to REGISTRY.md,
#                  which has no Notes column (ID, Slug, State, Priority,
#                  Branch, Updated, WF, Tags, Deps and nothing else). A note
#                  with nowhere to go gets stuffed into whichever cell is
#                  nearest, and the audit keeps finding prose in the Branch
#                  column as a result: `BUG-234-235 shipped alongside`, or the
#                  literal word `complete` (WFI-242).
#
#                  It is written under the same lock and lands in the same
#                  commit as the transition, which is the point: a note that
#                  explains the state a plan is LEAVING cannot survive into the
#                  next state contradicting it. PLN-259 reached `ready` still
#                  carrying "scope needs re-check before build" — an
#                  instruction to stop, on a row that says go — and the only
#                  way to correct it was a hand edit of REGISTRY.md, which the
#                  workflow forbids (WFI-235).
#
# --commit "msg"   Atomically: update → git add → git commit, all under the lock.
# --add file ...   Extra files to stage (in addition to REGISTRY.md). Only with --commit.
# --no-commit      Leave the transition staged but uncommitted (rarely correct).
#
# WITHOUT --commit the transition is STILL committed, under an auto-generated
# message. It used to be left dirty for the caller's own later commit, and a
# dirty REGISTRY.md on the develop root does not survive concurrency: another
# worker's `git stash push --include-untracked` takes it, another's pathspec
# commit carries it under the wrong message. client-a lost a whole
# ready→active transition that way (WFI-065) — 20 minutes into an
# implementation the registry read `ready` with no branch, as if Phase 1 had
# never run, which is exactly the state a second dispatch reads as free work.
# WFI-061 is the same file from the other side: one worker's uncommitted Tags
# edit shipped inside another worker's commit. A row written and committed in
# one locked step can be taken by neither.
#
# The `registry` lock is held for the whole run, not just for --commit — any
# read-modify-write of REGISTRY.md races once more than one worker is live.
#
# Examples:
#   lv-registry-update.sh PLN-004 ready active feature/PLN-004-slug
#   lv-registry-update.sh PLN-004 active verify
#   lv-registry-update.sh PLN-004 testing complete -
#   lv-registry-update.sh PLN-004 verify testing --commit "verify(PLN-004): clean"
#   lv-registry-update.sh PLN-004 draft ready --note "scope settled against publish-guard"
#   lv-registry-update.sh PLN-004 verify active --commit "verify(PLN-004): findings" --add plans/PLN-004-slug/findings.md
#
# GUARDS. Six transitions verify the claim they make rather than take the
# caller's word for it. Each has its own override, and each override is a
# sentence a human has to type:
#
#   draft -> ready      LV_ALLOW_UNREVIEWED=1   no review of record (WFI-164)
#   draft -> ready      LV_ALLOW_UNGATED=1      spec-approval open, unanswered
#                                               (client-b WFI-012)
#   draft -> ready      LV_ALLOW_BLOCKED=1      its source brief or bug is
#                                               Blocked (LVI-038)
#   testing -> complete LV_ALLOW_UNTESTED=1     an eyes:blocking criterion with
#                                               no tick, no record, no gate
#                                               (client-d WFI-009)
#   * -> complete       LV_ALLOW_UNMERGED=1     branch merged nowhere (WFI-165)
#   testing -> accept   LV_ALLOW_ACCEPT=1       nothing left that needs a human,
#                                               or the tester's record is
#                                               unfinished (LVI-040)
#   active -> verify    LV_ALLOW_IGNORED=1      a file the plan wrote is
#                                               git-ignored, never committed
#                                               (lv-ignored-sources.sh)
#   any                 LV_ALLOW_CLAIMED=1      another live session holds the
#                                               plan's claim (LVI-019)
#
# And one shape rule with no override: `accept` is entered from `testing` only,
# and left only for testing, active, draft or abandoned.
#
# Exit 0 on success, 1 on error.

set -euo pipefail

# shellcheck source=lv-orch-lib.sh
source "$(dirname "$0")/lv-orch-lib.sh"
# shellcheck source=lv-lock.sh
source "$(dirname "$0")/lv-lock.sh"
# shellcheck source=lv-states.sh
source "$(dirname "$0")/lv-states.sh"

# Resolved BEFORE the cd: `$0` may be relative, and `dirname "$0"` after moving
# to the develop root then names a directory that does not exist.
SELF_DIR=$(cd "$(dirname "$0")" && pwd)

cd "$(wf_develop_root)"   # plans/* is develop-root work — see lv-orch-lib.sh

REGISTRY="plans/REGISTRY.md"

# --- Parse arguments ---
raw_id="${1:-}"
from_state="${2:-}"
to_state="${3:-}"
shift 3 2>/dev/null || true

branch=""
commit_msg=""
note=""
no_commit=false
add_files=()

# Fourth positional arg is branch if it doesn't start with --
if [ "${1:-}" != "" ] && [[ "${1:-}" != --* ]]; then
  branch="$1"
  shift
fi

while [ $# -gt 0 ]; do
  case "$1" in
    --commit)
      commit_msg="${2:?--commit requires a message}"
      shift 2
      ;;
    --note)
      note="${2:?--note requires text}"
      shift 2
      ;;
    --no-commit)
      no_commit=true
      shift
      ;;
    --add)
      shift
      while [ $# -gt 0 ] && [[ "$1" != --* ]]; do
        add_files+=("$1")
        shift
      done
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

# Normalize: accept both "PLN-NNN" and "PLN-NNN-slug" formats
plan_id=$(echo "$raw_id" | grep -oE "^($LV_PLN_RE)-[0-9]+" || echo "$raw_id")

if [ -z "$plan_id" ] || [ -z "$from_state" ] || [ -z "$to_state" ]; then
  echo "Usage: $0 <plan-id> <from-state> <to-state> [branch] [--note \"text\"] [--commit \"msg\" [--add file ...]]" >&2
  exit 1
fi

[ -f "$REGISTRY" ] || { echo "Error: $REGISTRY not found" >&2; exit 1; }

# --- Validate the destination state ---
#
# This script writes whatever string it is handed into the State column, and
# for a long time it validated none of it. app dropped six plans and wrote them
# as `abandoned` — a state that did not exist. It was accepted silently, and
# the consequences landed elsewhere: the orchestrator hard-fails on an unknown
# state, and four dependency checks read "not complete" as "not satisfied yet",
# so an abandoned plan named in a Deps column would have blocked its dependents
# forever with no way to clear it (WFI-008).
#
# The state set is small, closed, and documented. Any typo in a caller — or any
# state someone invents under deadline — becomes a live value in the pipeline's
# single source of truth, so it is rejected here rather than discovered later.
#
# `from_state` is deliberately NOT validated: it has to match the row anyway,
# and a client whose registry already holds a nonstandard value must still be
# able to transition out of it.
if ! wf_state_is_valid "$to_state"; then
  echo "Error: '$to_state' is not a workflow state." >&2
  echo "       Valid: $LV_STATES" >&2
  echo "       To drop a plan, use lv-abandon.sh — it records the reason." >&2
  exit 1
fi

# `abandoned` is terminal. Revival is deliberate and goes back to planning: the
# branch may be months stale, so resuming mid-pipeline is not safe.
if [ "$from_state" = "abandoned" ] && [ "$to_state" != "draft" ]; then
  echo "Error: $plan_id is abandoned. Revive it to 'draft' first, then replan." >&2
  exit 1
fi

# ── Not under another live session's claim ────────────────────────────────
#
# A transition is a write to a plan, and a plan someone else holds is theirs
# until they release it (a client's LVI-019: a second session moved a plan
# accept -> testing beneath an attended /lv-accept mid-walk). See
# wf_claim_refuse_other; LV_ALLOW_CLAIMED=1 overrides.
wf_claim_refuse_other "$plan_id" "move it $from_state -> $to_state" || exit 1

# ── A finished plan does not walk backwards ───────────────────────────────
#
# `complete`, `rolled-back` and `abandoned` are terminal: the work shipped, was
# reverted, or was dropped. No worker acts on them and no lv-list-* offers them
# — but nothing stopped a worker that had reached one anyway from writing a
# live state over it.
#
# client-a's PLN-111 (WFI-172): complete, its PR merged, its worktree
# removed. An unattended tester ran against it regardless; the runner could not
# write its TOOL file into a deleted working directory, the single writer failure
# was reported as "29 errors", and the tester wrote a finding and moved the plan
# complete -> active. Re-running the suite on develop gave 871 total, 0 failed.
# A shipped plan spent the next hours advertising itself as unfinished work.
#
# Terminal -> terminal is still allowed: /lv-rollback moves a completed plan to
# `rolled-back`, which is a record of what happened to it, not a resumption.
# `abandoned` has its own rule directly above — explicit revival to `draft`, and
# nowhere else (docs/abandoned-plans.md) — so it is not re-judged here.
# LV_ALLOW_REOPEN=1 covers a deliberate revival, and being an environment
# variable it cannot be reached by a worker following its own skill's steps.
if [ "$from_state" != "abandoned" ] \
   && wf_state_is_terminal "$from_state" && ! wf_state_is_terminal "$to_state" \
   && [ "${LV_ALLOW_REOPEN:-}" != "1" ]; then
  echo "Error: $plan_id is '$from_state', which is terminal — refusing to move it to '$to_state'." >&2
  echo "       That plan is finished. If a worker was dispatched at it, the dispatch is the" >&2
  echo "       fault, not the state (WFI-172): check the claim's --state guard rather than" >&2
  echo "       reopening the row. A failure found in shipped work is a new bug, filed with" >&2
  echo "       /lv-bug — not a regression of the plan that shipped it." >&2
  echo "       Nothing was changed. LV_ALLOW_REOPEN=1 overrides a deliberate revival." >&2
  exit 1
fi

today=$(date +%Y-%m-%d)

# --- Everything below mutates the registry: take the lock first ---
wf_lock_acquire registry

# Verify the plan exists in the expected state.
#
# Name the state it IS in. "not found in state 'active'" reads as "no such
# plan" and sent one caller looking for a missing row; the row was there, one
# state below, because a replan had written `ready` where the caller's exit
# contract expected `active`.
if ! grep -q "^| $plan_id |.*| $from_state |" "$REGISTRY"; then
  actual=$(wf_registry_field "$plan_id" state "$REGISTRY")
  if [ -n "$actual" ]; then
    echo "Error: $plan_id is in state '$actual', not '$from_state'" >&2
  else
    echo "Error: $plan_id has no row in $REGISTRY" >&2
  fi
  exit 1
fi

# --- Guard: a plan may only be advertised as `ready` if the review says so ---
#
# `ready` is a promise to a builder: a human or an unattended reviewer read this
# plan and approved it. Every draft→ready caller is lv-spec's review gate, so
# the promise is only ever as good as the review LANDING — and it does not
# always land.
#
# client-a's WFI-164: lv-spec wrote both review rounds into plan.md, stamped
# them, and called this script with `--add plans/PLN-107-…/`. It reported
# "committed 1 path(s)" and committed only REGISTRY.md, because by then the
# review was not in the working tree at all — a concurrent lv-test run's
# `lv-stash.sh push` had swept the whole shared develop checkout seconds
# earlier, plan.md included. The row said `ready`; the committed plan.md said
# "> Filled by the planner's review gate". A plan advertised as reviewed whose
# text records no review is the exact state WFI-122 and WFI-140 exist to
# prevent, reached that time through the transition commit rather than around
# it.
#
# So the row is not written on trust. lv-review-status.sh already answers this
# mechanically, and it knows the difference between a verdict and the
# template's own menu of verdicts. It reads the WORKING TREE, which is what a
# `--commit` here will carry (`git commit -- <paths>` records working-tree
# content), so this refuses precisely when the commit would publish a lie.
#
# A missing plan folder lands here too, and refusing is right: WFI-053 left a
# registry reading `ready` for a plan git had never seen, and a builder moved
# it to `active` against a folder that did not exist.
#
# LV_ALLOW_UNREVIEWED=1 is the escape hatch — a migration, a client importing
# plans that predate the review gate, or the test suite's registry-only
# fixtures. It is never the answer to a plan the reviewer has not seen.
if [ "$from_state" = "draft" ] && [ "$to_state" = "ready" ] && [ "${LV_ALLOW_UNREVIEWED:-}" != "1" ]; then
  REVIEW_LOCATION=none
  REVIEW_STALE=false
  eval "$("$SELF_DIR/lv-review-status.sh" "$plan_id" 2>/dev/null || true)"
  if [ "${REVIEW_LOCATION:-none}" = "none" ]; then
    echo "Error: $plan_id has no review of record — refusing to mark it 'ready'." >&2
    echo "       'ready' tells a builder this plan was reviewed and approved. Its" >&2
    echo "       plan.md carries no verdict, only the template placeholder (WFI-164)." >&2
    echo "       If you just wrote one, it is not on disk where this can see it:" >&2
    echo "       re-write the '## Review' section, re-run lv-review-stamp.sh, and" >&2
    echo "       verify with: lv-review-status.sh $plan_id" >&2
    echo "       Nothing was changed. LV_ALLOW_UNREVIEWED=1 overrides (migrations only)." >&2
    exit 1
  fi
  if [ "${REVIEW_STALE:-false}" = "true" ]; then
    echo "lv-registry-update: warning — $plan_id's review is STALE (the plan changed after the verdict)." >&2
    echo "                    Marking it ready anyway; re-review before a builder acts on it." >&2
  fi
fi

# --- Guard: the gate that gates this transition is still open ------------
#
# An open `spec-approval` gate asks one question and only one: may a builder
# start on this plan. `draft -> ready` IS that answer. So a transition written
# while the gate is open and unanswered does not bypass a check somewhere else
# in the pipeline — it answers the human's question on their behalf, in a
# commit, and leaves the gate standing as the only thing still holding the
# dispatch back.
#
# client-b WFI-012: PLN-011 went draft -> ready at 512143e on the strength of
# an unattended architecture review reaching "Approved" at round 3 — its
# spec-approval gate had been open and unanswered since 14:30Z. The subject
# said as much: "spec approved round 3, transition was never applied". A daemon
# was live (pid 84870) and the open gate was the single remaining reason
# /lv-implement was not dispatched on a plan no human had approved.
# lv-list-gates.sh reported fit=mismatch, correctly — but the state it named as
# a mismatch was one the transition should not have been able to produce.
#
# The reviewer's verdict and the gate answer different questions, and the
# transition here is the place that conflates them: the review asks "is this
# plan sound", the gate asks "do you, the human, accept what it commits us to".
# lv-replan-target.sh already refuses this for a REPLAN, but only by
# re-deriving the need from gating tags. This asks nothing and derives nothing:
# a gate is open, or it is not. Self-clearing, so the fix is always the same —
# answer it, with the question it actually asked:
#
#   wf-gate-list.sh / lv-attend        the queue it is sitting in
#   lv-gate-close.sh <id> spec-approval "<resolution>" --decision approve
#
# LV_ALLOW_UNGATED=1 for the reconcile case, which is real: lv-attend's own
# rules cover a row whose gate has been settled in substance elsewhere and
# needs closing rather than asking. That is a human's call, and typing the
# override is how it is recorded as one.
if [ "$from_state" = "draft" ] && [ "$to_state" = "ready" ] && [ "${LV_ALLOW_UNGATED:-}" != "1" ]; then
  GATE_OPEN=false
  GATE_ANSWERED=false
  eval "$("$SELF_DIR/lv-gate-status.sh" "$plan_id" spec-approval 2>/dev/null || true)"
  if [ "${GATE_OPEN:-false}" = "true" ] && [ "${GATE_ANSWERED:-false}" != "true" ]; then
    echo "Error: $plan_id has an OPEN, unanswered spec-approval gate — refusing 'draft' -> 'ready'." >&2
    echo "       That transition is the gate's own question. Writing it here answers for the" >&2
    echo "       human and leaves their gate standing as the last thing holding dispatch back" >&2
    echo "       (client-b WFI-012). A passing review is not an approval; they ask different" >&2
    echo "       questions." >&2
    # lv-gate-status.sh reads GATE_QUESTION off the RESOLVED record, and this
    # gate has none by definition. The open file is where the question still
    # lives, and replaying it verbatim is the whole point (WFI-180/181/182).
    open_q=$(wf_gate_field "$(wf_gate_file "$plan_id" || true)" GATE_QUESTION 2>/dev/null || true)
    [ -n "$open_q" ] && echo "       Asked: $open_q" >&2
    echo "       Answer it, then run this again:" >&2
    echo "         lv-gate-close.sh $plan_id spec-approval \"<resolution>\" --decision approve" >&2
    echo "       Nothing was changed. LV_ALLOW_UNGATED=1 overrides (reconcile only)." >&2
    exit 1
  fi
fi

# --- Guard: contributor work goes ready only on the operator's answer ------
#
# The coordinator's LVI-084: work whose source is a contributor holds
# spec-approval for the operator, even pre-launch, and never takes the express
# lane. lv-gate-open.sh parks the gate and lv-gate-close.sh refuses an
# unattended close; this is the transition those two protect, so it checks the
# outcome rather than the route. The latest spec-approval answer must be a
# person's (`human (attended)` or human:<ref>), an approve, not withdrawn, and
# given for this revision of the plan. An express-lane answer, a verdict, a
# config rule or a pre-launch self-answer is none of those.
#
# LV_ALLOW_UNGATED=1 does not reach past this one unattended: it is for an
# operator reconciling at a terminal.
if [ "$from_state" = "draft" ] && [ "$to_state" = "ready" ] \
   && contrib_src=$(wf_contributor_source "$plan_id"); then
  if [ "${LV_ALLOW_UNGATED:-}" = "1" ] && [ "${LV_UNATTENDED:-}" != "1" ]; then
    :
  else
    GATE_ANSWERED=false; GATE_STALE=false; GATE_WITHDRAWN=false; GATE_DECISION=""
    eval "$("$SELF_DIR/lv-gate-status.sh" "$plan_id" spec-approval 2>/dev/null || true)"
    _rf=$(wf_gate_resolved_file "$plan_id" spec-approval 2>/dev/null || true)
    _rbasis=""; [ -n "$_rf" ] && [ -f "$_rf" ] && _rbasis=$(wf_gate_field "$_rf" GATE_RESOLVED_BASIS)
    _why=""
    if [ "${GATE_ANSWERED:-false}" != "true" ] || [ "${GATE_WITHDRAWN:-false}" = "true" ]; then
      _why="its spec-approval has not been answered for this revision"
    elif [ "${GATE_STALE:-false}" = "true" ]; then
      _why="its spec-approval answer is stale — plan.md changed after it"
    elif [ "${GATE_DECISION:-}" != "approve" ]; then
      _why="its spec-approval answer is not an approve (${GATE_DECISION:-none recorded})"
    elif ! wf_human_basis "$_rbasis"; then
      _why="its spec-approval was answered by '${_rbasis:-unknown}', not by the operator"
    fi
    if [ -n "$_why" ]; then
      echo "Error: $plan_id is contributor-sourced ($contrib_src) — refusing 'draft' -> 'ready': $_why." >&2
      echo "       A contributor's work goes ready only on the operator's own approval (LVI-084)." >&2
      echo "       Open spec-approval and park:  lv-gate-open.sh $plan_id spec-approval \"<question>\" --recommend \"<answer>\"" >&2
      echo "       The operator answers it at /lv-attend. Nothing was changed." >&2
      exit 1
    fi
  fi
fi

# --- Guard: a plan does not go ready over a block on its own source ---------
#
# A brief or bug blocked while a spec worker was already in flight on it was
# planned anyway: a client's BRF-014 was blocked on BUG-072 "to avoid two
# specs", and the running worker committed `BRF-014 planned` and took PLN-014
# to ready minutes later. Nothing re-read the block after dispatch (LVI-038).
# The source keeps the plan's number, so it is found by that number.
#
# LV_ALLOW_BLOCKED=1 once a human has decided this plan is the one to keep.
if [ "$from_state" = "draft" ] && [ "$to_state" = "ready" ] && [ "${LV_ALLOW_BLOCKED:-}" != "1" ]; then
  src_num="${plan_id##*-}"
  for src in plans/briefs/*-"$src_num"-*.md bugs/open/*-"$src_num"-*/bug.md bugs/triaged/*-"$src_num"-*/bug.md; do
    [ -f "$src" ] || continue
    printf '%s' "${src#*/}" | grep -E "(^|/)($LV_BRF_RE|$LV_BUG_RE)-$src_num-" >/dev/null || continue
    if why=$(wf_brief_blocked "$src"); then
      echo "Error: $plan_id's source $src is Blocked — refusing 'draft' -> 'ready'." >&2
      echo "       Blocked: $why" >&2
      echo "       It was blocked after this spec began. Leave the plan in draft and unclaim;" >&2
      echo "       the block says where this work is to be specced instead (LVI-038)." >&2
      echo "       Nothing was changed. LV_ALLOW_BLOCKED=1 overrides, once a human has chosen this plan." >&2
      exit 1
    fi
  done
fi

# --- Guard: a plan another plan's answer has disposed of stays put ---------
#
# lv-gate-close.sh --disposes opens a `disposed` gate on a plan when another
# plan's decision of record abandons or supersedes it. A worker already running
# on that plan never re-reads the dispatcher's gate check, so the hold has to
# be here, at the transition it would write next. a client's LVI-014: PLN-026's
# spec worker took it draft -> ready a minute after PLN-025's answer said
# 'abandon PLN-026', and an implementer was three steps in a minute later.
# Only `abandoned` — carrying the decision out — goes through.
#
# LV_ALLOW_DISPOSED=1 for a human who has decided to keep the plan and is
# reconciling by hand; closing the gate (--only disposed) is the normal way.
if [ "$to_state" != "abandoned" ] && [ "${LV_ALLOW_DISPOSED:-}" != "1" ]; then
  if _dgf=$(wf_gate_file "$plan_id") && [ "$(wf_gate_field "$_dgf" GATE_NAME)" = "disposed" ]; then
    _dby=$(wf_gate_field "$_dgf" GATE_DISPOSED_BY)
    echo "Error: $plan_id has been disposed of by ${_dby:-another plan}'s answer of record — refusing '$from_state' -> '$to_state'." >&2
    echo "       Asked: $(wf_gate_field "$_dgf" GATE_QUESTION --unescape)" >&2
    echo "       Stop here and unclaim. lv-abandon.sh carries the decision out; a human keeps" >&2
    echo "       the plan with: lv-gate-close.sh $plan_id \"<why>\" --only disposed  (LVI-014)" >&2
    echo "       Nothing was changed." >&2
    exit 1
  fi
fi

# --- Guard: a plan does not finish over a question still open on it --------
#
# A gate is a question to a human, and dispatch holds while it stands. A plan
# that reaches `complete` with one open strands it: nothing will ever be
# dispatched at a finished plan to hear the answer, the daemon reports the plan
# as blocking the pipeline, and lv-list-gates.sh shows fit=mismatch until a
# human reconciles it.
#
# a client's LVI-008: PLN-006's unattended tester opened `needs-input` at
# 20:28:41Z asking whether the local identity provider was up, did not stop,
# deferred the criteria it had asked about, and committed testing -> complete
# at 20:31:39Z. Its own exit then tried to close `manual-test`, which the
# WFI-010 rule rightly refused. The gate stood for a day on a complete plan.
#
# The tester cannot close someone else's gate on its way out (WFI-010: that
# records its exit message as the answer to a different question). So the
# transition refuses and names the question; whoever completes the plan
# answers it deliberately. `manual-test` is exempt ATTENDED ONLY: /lv-test
# closes it AFTER this commit, by design (docs/guard-ordering.md), with the
# human in the session as the answer. Unattended there is no such answer —
# lv-gate-close.sh refuses an unattended close with no --basis, and a tester
# has none — so an open manual-test at this point is a question the worker
# asked and did not wait for, and completing strands it exactly as above.
# a client's LVI-009: PLN-003's unattended tester opened manual-test on an
# eyes:blocking criterion at 21:05:21Z, ruled it PASS itself from an older
# build 55 seconds later, committed complete, and its gate close was refused
# (no --basis). The gate stood open on a finished plan.
#
# LV_ALLOW_UNGATED=1 overrides, for the reconcile case as above.
if [ "$to_state" = "complete" ] && [ "${LV_ALLOW_UNGATED:-}" != "1" ]; then
  if og_file=$(wf_gate_file "$plan_id"); then
    og_name=$(wf_gate_field "$og_file" GATE_NAME 2>/dev/null || true)
    if [ "$og_name" != "manual-test" ] || [ "${LV_UNATTENDED:-0}" = "1" ]; then
      og_q=$(wf_gate_field "$og_file" GATE_QUESTION --unescape 2>/dev/null || true)
      echo "Error: $plan_id has an OPEN '${og_name:-unknown}' gate — refusing '$from_state' -> 'complete'." >&2
      echo "       A question is still waiting on a human, and nothing is dispatched at a" >&2
      echo "       finished plan to hear the answer (a client's LVI-008, LVI-009)." >&2
      [ -n "$og_q" ] && echo "       Asked: $og_q" >&2
      echo "       Unattended: you asked it — stop here, unclaim, exit 0; the gate holds dispatch." >&2
      echo "       Attended: put the question to the human, record their answer, then run this again:" >&2
      echo "         lv-gate-close.sh $plan_id \"<their answer>\" --only ${og_name:-<gate>}" >&2
      echo "       Nothing was changed. LV_ALLOW_UNGATED=1 overrides (reconcile only)." >&2
      exit 1
    fi
  fi
fi

# --- Guard: `accept` is entered from `testing` and left for three places ---
#
# `accept` is the human half of acceptance (accept:manual), and it has exactly
# one way in and three ways out. In: from `testing`, when the automated half is
# finished and what is left needs a person. Out: back to `testing` on a pass, so
# /lv-test takes its one ship exit (complete is reached from `testing` only —
# the guard further down); to `active` or `draft` on findings; to `abandoned`.
# Anything else is a plan skipping a half of acceptance it has not done.
if [ "$to_state" = "accept" ] && [ "$from_state" != "testing" ]; then
  echo "Error: refusing $plan_id '$from_state' -> 'accept' — accept is entered from 'testing' only." >&2
  echo "       accept:manual is what the automated half (/lv-test) leaves for a human; a plan" >&2
  echo "       that has not been through it has nothing settled for a human to build on." >&2
  echo "       Nothing was changed." >&2
  exit 1
fi
if [ "$from_state" = "accept" ]; then
  case "$to_state" in
    testing|active|draft|abandoned) ;;
    *)
      echo "Error: refusing $plan_id 'accept' -> '$to_state'." >&2
      echo "       From accept a plan goes back to 'testing' on a pass (/lv-test ships it)," >&2
      echo "       to 'active' or 'draft' on findings, or to 'abandoned'. Nothing was changed." >&2
      exit 1
      ;;
  esac
fi

# --- Guard: accept:manual is for work no machine can do --------------------
#
# The risk in a human-owned state is that it fills with the automated half's
# unfinished work. A client's LVI-040 is the shape: an unattended tester ran
# none of six Chrome-Assisted criteria, reported a test-progress.md that never
# existed, and asked a human about all of them. Under the split that tester
# would have parked the plan where no worker is ever dispatched again, and the
# work it skipped would have become a person's afternoon.
#
# So `testing -> accept` is not taken on the caller's word. lv-manual-gate.sh is
# asked here, the same way the tester asked it, and the transition is refused
# unless:
#
#   GATE='true'                a human is needed at all
#   PROGRESS_INCOMPLETE=false  every Chrome-Assisted criterion has a run or a
#                              recorded reason — no unfinished tester work
#   PROGRESS_TREE_STALE=false  test-progress.md's TREE stamp is this build, so
#                              the suite result under it is too (LVI-029)
#   LANE != express            a human declared this plan ships unseen; its open
#                              eyes criteria go to the post-ship checklist via
#                              `lv-lane.sh answer PLN manual-test`, not to a person.
#                              Not when a Chrome-Assisted criterion is untested:
#                              the lane answers eyes criteria only, so that one
#                              had no route anywhere (clients' LVI-009/018/040)
#
# A refusal leaves the plan in `testing`, where the next sweep re-dispatches the
# tester — which is right, because what is missing is the tester's.
#
# LV_ALLOW_ACCEPT=1 overrides, for a human who wants a plan in front of them
# regardless. It is never a worker's to type.
if [ "$from_state" = "testing" ] && [ "$to_state" = "accept" ] && [ "${LV_ALLOW_ACCEPT:-}" != "1" ]; then
  GATE=""
  GATE_REASON=""
  PROGRESS_INCOMPLETE=false
  PROGRESS_MISSING=""
  PROGRESS_TREE=""
  PROGRESS_TREE_STALE=false
  LANE=none
  acc_out=$("$SELF_DIR/lv-manual-gate.sh" "$plan_id" 2>/dev/null) || acc_out=""
  [ -n "$acc_out" ] && eval "$acc_out"
  acc_why=""
  if [ -z "$GATE" ]; then
    acc_why="lv-manual-gate.sh gave no verdict for $plan_id, so nothing says a human is needed"
  elif [ "${LANE:-none}" = "express" ] && [ "${CHROME_UNTESTED:-0}" -eq 0 ]; then
    acc_why="$plan_id is in the express lane — its open eyes criteria go to the post-ship checklist (lv-lane.sh answer $plan_id manual-test), not to a human"
  elif [ "${PROGRESS_INCOMPLETE:-false}" = "true" ]; then
    acc_why="the automated half is unfinished — no run or recorded reason for: ${PROGRESS_MISSING:-see lv-manual-gate.sh --explain}"
  elif [ "${PROGRESS_TREE_STALE:-false}" = "true" ]; then
    acc_why="the automated half was recorded on another build — test-progress.md's TREE is ${PROGRESS_TREE}, so its suite result is not this build's (LVI-029)"
  elif [ "$GATE" != "true" ]; then
    acc_why="no human is needed (${GATE_REASON:-GATE=false}) — take the ship exit from testing"
  fi
  if [ -n "$acc_why" ]; then
    echo "Error: refusing $plan_id 'testing' -> 'accept' — $acc_why." >&2
    echo "       accept:manual holds only what no machine can settle (a client's LVI-040)." >&2
    echo "       The plan stays in 'testing'. Check with: lv-manual-gate.sh $plan_id --explain" >&2
    echo "       Nothing was changed. LV_ALLOW_ACCEPT=1 overrides (a human's call only)." >&2
    exit 1
  fi
fi

# --- Guard: source files git will never see -------------------------------
#
# `active -> verify` is the builder saying "the work is committed". A client's
# PLN-063 wrote its new code under a folder the stock .NET `[Dd]ebug/` rule
# ignores. Verify, test and the post-merge suite all passed in the worktree,
# where the files were on disk. The release would not build, and removing the
# worktree deleted the only copy (the client's BUG-065). The builder is the
# last session that can still add a `.gitignore` negation and commit the files,
# so the check sits on its exit.
#
# lv-ignored-sources.sh exit 3 (no worktree) and 2 (unresolvable) do not block:
# with nothing on disk there is nothing to lose.
#
# LV_ALLOW_IGNORED=1 overrides, for a path the plan names and means git to
# ignore (a generated file the build writes).
if [ "$from_state" = "active" ] && [ "$to_state" = "verify" ] && [ "${LV_ALLOW_IGNORED:-}" != "1" ]; then
  ign_rc=0
  ign_out=$("$SELF_DIR/lv-ignored-sources.sh" "$plan_id" 2>/dev/null) || ign_rc=$?
  if [ "$ign_rc" -eq 1 ]; then
    echo "Error: refusing $plan_id 'active' -> 'verify' — files this plan wrote are git-ignored and were never committed:" >&2
    printf '%s\n' "$ign_out" | sed 's/^/         /' >&2
    echo "       Verify and test would pass on the worktree's copy; a clean checkout would not build," >&2
    echo "       and removing the worktree deletes them (a client's BUG-065)." >&2
    echo "       Add a scoped negation to .gitignore (e.g. !src/**/Debug/), commit the files, and retry." >&2
    echo "       Nothing was changed. LV_ALLOW_IGNORED=1 overrides for a path meant to stay ignored." >&2
    exit 1
  fi
fi

# --- Guard: a human test that nobody performed ---------------------------
#
# `testing -> complete` is the transition that asserts the human criteria were
# satisfied. client-d's WFI-009: PLN-004, PLN-005 and PLN-006 all reached
# `complete` unattended within minutes of their spec-approval gates closing. No
# manual-test gate was ever opened for any of them — GATE_OPEN=false,
# GATE_ANSWERED=false, basis none, for all three. All 9 human test criteria
# were still unchecked, including PLN-006s (eyes:blocking) "the parked report
# makes it obvious what diverged". Two of the completing commits say so in
# their subjects: "human test passed — complete", changing only REGISTRY.md and
# ticking no criterion. A human was at an attended terminal throughout and
# performed no acceptance testing.
#
# Nothing reached production — origin/main had not moved in four days — but the
# plans were `complete` on develop and origin/release, and each plan own verify
# record had explicitly left those criteria open "for /lv-test".
#
# So the assertion is checked where it is made. An unresolved eyes:blocking
# criterion is the one kind nothing may dismiss: somebody judged it as needing
# eyes AND as blocking release without them (WFI-129). Three things can settle
# it, and one of them must have happened:
#
#   the checkbox    ticked in plan.md — passed, deferred, or filed as cosmetic
#   the record      a PASS in test-progress.md, by any run on any build. The
#                   question here is weaker than the gate question: not "is
#                   this build judged" but "did anyone ever execute this",
#                   which is what these three plans could not answer.
#   the gate        an answered manual-test gate. A human was asked and replied.
#
# Deliberately NOT lv-manual-gate.sh, though that script answers a neighbouring
# question well: it gates when it cannot read the plan diff, and by the time a
# plan completes its worktree is usually gone — so every honest completion
# would refuse. This reads plan.md and test-progress.md, both of which are on
# develop and outlive the branch.
#
# LV_ALLOW_UNTESTED=1 for a plan whose criteria were satisfied somewhere this
# cannot see. Like every other override here it is for the exception, and it
# leaves a record: the caller had to type it.
if [ "$from_state" = "testing" ] && [ "$to_state" = "complete" ] \
   && [ "${LV_ALLOW_UNTESTED:-}" != "1" ]; then
  mt_slug=$(wf_registry_field "$plan_id" slug "$REGISTRY")
  mt_dir="plans/${plan_id}-${mt_slug}"
  if [ -f "$mt_dir/plan.md" ]; then
    mt_resolved=$(mktemp "${TMPDIR:-/tmp}/wf-complete-guard.XXXXXX")
    wf_test_progress_passes "$mt_dir/test-progress.md" > "$mt_resolved"
    MANUAL_OPEN_BLOCKING=0
    eval "$("$SELF_DIR/lv-manual-lint.sh" "$plan_id" --counts --resolved "$mt_resolved" 2>/dev/null || true)"
    rm -f "$mt_resolved"
    if [ "${MANUAL_OPEN_BLOCKING:-0}" -gt 0 ]; then
      GATE_ANSWERED=false
      eval "$("$SELF_DIR/lv-gate-status.sh" "$plan_id" manual-test 2>/dev/null || true)"
      if [ "${GATE_ANSWERED:-false}" != "true" ]; then
        echo "Error: refusing $plan_id 'testing' -> 'complete' — ${MANUAL_OPEN_BLOCKING} eyes:blocking" >&2
        echo "       criterion(s) are unchecked in plan.md, no PASS for them in test-progress.md," >&2
        echo "       and no answered manual-test gate. Nothing says a human ever saw them." >&2
        echo "       An eyes:blocking criterion blocks release without eyes by definition; a" >&2
        echo "       commit saying 'human test passed' does not make one true (client-d WFI-009)." >&2
        echo "       Run /lv-test, or record the result where it can be read:" >&2
        # --open, not the bare lint. The default mode grades WORDING and is
        # silent about open criteria, so the diagnostic this refusal named
        # exited 0 while the refusal stood — client-b WFI-033 lost a
        # diagnosis to that, on a test-progress.md row holding a paraphrase
        # of the criterion rather than plan.md wording. --open shares this
        # guard parser, this normalizer and this --resolved set, and reports
        # a near-miss as a near-miss.
        echo "         lv-manual-lint.sh $plan_id --open      # which criteria are open, and why" >&2
        echo "         lv-defer-criterion.sh $plan_id …      # if it cannot be tested yet" >&2
        # WFI-025: a human who rules the plan complete OVER a FAIL has no
        # checkbox or PASS to write — their answer is the only record, and it
        # lives on the gate. Closing it first is safe while the claim is held
        # (see /lv-test "Order of exit"); the race it would otherwise open
        # needs the plan unclaimed.
        echo "       If a human ruled it complete over a FAIL, record their answer first —" >&2
        echo "       claim still held — then run this again:" >&2
        echo "         lv-gate-close.sh $plan_id \"<their ruling>\" --only manual-test" >&2
        echo "       Nothing was changed. LV_ALLOW_UNTESTED=1 overrides." >&2
        exit 1
      fi
    fi
  fi
fi

# --- Guard: a FAIL recorded outside the criteria table ----------------------
#
# /lv-test records results that are not criteria: the layout audit of every
# route the plan touches (`LAYOUT_RESULT <route>=pass|fail|error`, the
# coordinator's LVI-044), and the app's own startup as the project starts it
# (`STARTUP_RESULT=pass|warn|fail`: a log line saying it serves no data, or a
# workaround the tester needed to make it work — LVI-042). A FAIL there is a FAIL on the build, and the
# criteria-table rules above never see it, so a plan could complete over it.
# The test-progress.md lines are the record; this reads them.
#
# LV_ALLOW_FAILED=1 for a human who rules the plan complete over one.
if [ "$from_state" = "testing" ] && [ "$to_state" = "complete" ] \
   && [ "${LV_ALLOW_FAILED:-}" != "1" ]; then
  rf_slug=$(wf_registry_field "$plan_id" slug "$REGISTRY")
  rf_file="plans/${plan_id}-${rf_slug}/test-progress.md"
  rf_lines=""
  [ -f "$rf_file" ] && rf_lines=$(grep -E '^(LAYOUT_RESULT [^ ]*|STARTUP_RESULT)=fail' "$rf_file" || true)
  if [ -n "$rf_lines" ]; then
    echo "Error: refusing $plan_id 'testing' -> 'complete' — test-progress.md records a FAIL outside the criteria table:" >&2
    printf '%s\n' "$rf_lines" | cut -c1-200 | sed 's/^/         /' >&2
    echo "       A failed layout audit or startup is a FAIL on this build: take /lv-test's findings exit." >&2
    echo "       Nothing was changed. LV_ALLOW_FAILED=1 overrides (a human's ruling)." >&2
    exit 1
  fi
fi

# --- Guard: `complete` means the work is actually on an integration branch ---
#
# client-a's WFI-165: PLN-103 reached `complete` and its bug was closed with
# feature/PLN-103-… merged nowhere. develop, release and main all lacked the
# fix outright; a full release/deploy cycle ran green on 1490 tests and shipped
# to production without the change the plan and the closed bug both claimed.
# It surfaced only because a human spot-checked main against the outbound
# message.
#
# Two routes reach it. lv-test's PR step compared `release..$BRANCH` against a
# ref that did not resolve, read the empty output as "already merged", and
# skipped the PR (fixed there too). lv-deploy step 8 then says "for each plan
# that was on the release branch, verify state is complete. If not: …" and a
# plan that was never on it takes the same line.
#
# The registry is where both routes meet, so the check lives here: a plan whose
# branch still exists and is an ancestor of nothing does not become `complete`.
# A branch that is GONE is accepted — `git branch -d` refuses to delete an
# unmerged branch, so its absence is evidence, and lv-deploy legitimately runs
# long after lv-test removed it.
#
# LV_ALLOW_UNMERGED=1 for the genuine exceptions: work that landed under
# another branch name, or a plan completed by hand. To drop a plan whose work
# will never land, use lv-abandon.sh — that is what `abandoned` is for.
#
# The branch check above only fires when the row HAS a branch. It skipped one
# entirely for client-d's WFI-003: an unattended deploy worker ran this on a
# PLN-001 whose branch column read `—` because it was a never-implemented
# `draft` — plan.md had reached the release branch on its own through a
# planning-only commit (WFI-001), and step 9's "for each plan that was on the
# release branch, verify state is complete" caught it. There is no branch to
# check for merge-ancestry on a plan nothing ever built, so the fix is
# upstream of that check: every documented caller reaches `complete` from
# `testing`, and no other transition legitimately does, so require it here
# too — an empty branch column can no longer read as "already merged
# elsewhere" for a plan that was never on a branch at all.
if [ "$to_state" = "complete" ] && [ "$from_state" != "testing" ] && [ "${LV_ALLOW_UNMERGED:-}" != "1" ]; then
  echo "Error: refusing $plan_id '$from_state' -> 'complete' — complete is only ever reached" >&2
  echo "       from 'testing' (WFI-003). A draft/ready/active plan has no shipped work to" >&2
  echo "       close over." >&2
  [ "$from_state" = "accept" ] && echo "       From 'accept', hand the plan back to 'testing' — /lv-test takes the ship exit." >&2
  echo "       Nothing was changed. LV_ALLOW_UNMERGED=1 overrides for a plan completed by hand." >&2
  exit 1
fi

if [ "$to_state" = "complete" ] && [ "${LV_ALLOW_UNMERGED:-}" != "1" ]; then
  row_branch=$(wf_registry_field "$plan_id" branch "$REGISTRY")
  case "$row_branch" in ""|"—"|"-"|"–") row_branch="" ;; esac
  if [ -n "$row_branch" ] && git rev-parse --verify --quiet "$row_branch" >/dev/null 2>&1; then
    merged=false
    checked=""
    for _t in release origin/release main origin/main develop origin/develop; do
      git rev-parse --verify --quiet "$_t" >/dev/null 2>&1 || continue
      checked="$checked $_t"
      if git merge-base --is-ancestor "$row_branch" "$_t" 2>/dev/null; then merged=true; break; fi
    done
    if [ -n "$checked" ] && [ "$merged" = false ]; then
      echo "Error: $plan_id's branch '$row_branch' is merged into none of:$checked" >&2
      echo "       Refusing to mark it 'complete' — that would close the plan, close its" >&2
      echo "       bug, and ship a release claiming work no branch carries (WFI-165)." >&2
      echo "       Merge it first (lv-test's PR to release, or the develop merge), then" >&2
      echo "       re-run this transition. Nothing was changed." >&2
      echo "       LV_ALLOW_UNMERGED=1 overrides; lv-abandon.sh is for work that never lands." >&2
      exit 1
    fi
  fi
fi

# Rewrite the row by column index rather than by regex surgery.
#   | ID | Slug | State | Priority | Branch | Updated | WF | Tags | Deps |
#     $2    $3     $4       $5        $6       $7      $8    $9    $10
# awk into a tempfile — `sed -i ''` is macOS-only and breaks anywhere else.
awk -F'|' -v OFS='|' \
    -v id="$plan_id" -v to="$to_state" -v br="$branch" -v today="$today" '
  function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
  trim($2) == id {
    $4 = " " to " "
    if (br == "-")      $6 = " — "
    else if (br != "")  $6 = " " br " "
    $7 = " " today " "
  }
  { print }
' "$REGISTRY" > "$REGISTRY.tmp" && mv "$REGISTRY.tmp" "$REGISTRY"

# Verify the update worked
if grep -q "^| $plan_id |.*| $to_state |" "$REGISTRY"; then
  echo "$plan_id: $from_state → $to_state"
else
  echo "Error: update failed for $plan_id" >&2
  exit 1
fi

# Slug doesn't change in a transition, and both the auto-claim below and the
# --note handling further down need it — read the just-rewritten row once
# and reuse it, rather than two separate greps of the same line.
slug=$(wf_registry_field "$plan_id" slug "$REGISTRY")

# ── The auto-claim goes to the CANONICAL path ─────────────────────────────
#
# It used to be written at plans/<artifact>/.wf-claim — the pre-v5.6 location
# claims were moved out of in the first place, because a claim keyed on the
# plan FOLDER cannot cover a brief or a bug, which have none (WFI-004).
# Everything else moved; these two writers did not, and nothing noticed,
# because wf_claim_held still reads the old path as a compatibility fallback.
# So the harness kept manufacturing the very "pre-v5.6 claim left over from an
# upgrade" that the fallback exists to tolerate.
#
# client-d WFI-021 is that claim, seen from the other end. A live claim sat at
# plans/PLN-020-tile-claude-handoff/.wf-claim while claims/20/ was empty: every
# daemon sweep deferred the implement spawn and lv-claim.sh --list answered "No
# live claims", so PLN-020 went undispatched for ten minutes with the daemon
# logging "stalled — nothing dispatchable". The report ends "Not investigated:
# what wrote a legacy-path claim at 14:33 today, given lv-claim.sh migrates
# legacy claims to the canonical dir." This did.
#
# Auto-claim when entering active state.
if [ "$to_state" = "active" ]; then
  if [ -d "plans/${plan_id}-${slug}" ] \
     && claim_dir=$(wf_claim_dir "${plan_id}-${slug}"); then
    wf_claim_write "$claim_dir" "" "${plan_id}-${slug}"
  fi
fi

# --- The note, written under the same lock as the row it explains ---
#
# Before the staging below, so the note and the transition are one commit. A
# note committed afterwards is a second commit that a concurrent worker can
# interleave with, which is the whole class of problem this script's lock
# exists to close.
if [ -n "$note" ]; then
  note_dir="plans/${plan_id}-${slug}"
  if [ -n "$slug" ] && [ -d "$note_dir" ]; then
    note_file="$note_dir/progress.md"
    [ -f "$note_file" ] || printf '# Progress — %s\n' "$plan_id" > "$note_file"
    grep -q '^## Notes' "$note_file" 2>/dev/null || printf '\n## Notes\n' >> "$note_file"
    printf -- '- **%s — %s → %s:** %s\n' "$today" "$from_state" "$to_state" \
      "$(printf '%s' "$note" | tr '\n' ' ')" >> "$note_file"
    add_files+=("$note_file")
    git add "$note_file" 2>/dev/null || true
  else
    echo "lv-registry-update: --note given but $plan_id has no plan directory — the note was not recorded" >&2
    echo "  The note: $note" >&2
  fi
fi

# --- test-progress.md does not outlive the plan ---
#
# It is working state for a plan under test; at `complete` there is nothing
# left to test. lv-test's exit removed it, but a plan completed any other way
# (the express lane answering manual-test, an operator by hand) left it
# tracked, to surface later as a stray deletion on develop (a client's
# LVI-043). Its rows are the evidence the plan was tested at all (WFI-229), so
# they move into progress.md, in this commit, rather than being dropped.
if [ "$to_state" = "complete" ] && [ -n "$slug" ] \
   && [ -f "plans/${plan_id}-${slug}/test-progress.md" ]; then
  tp="plans/${plan_id}-${slug}/test-progress.md"
  pf="plans/${plan_id}-${slug}/progress.md"
  [ -f "$pf" ] || printf '# Progress — %s\n' "$plan_id" > "$pf"
  { printf '\n## Test record — %s (test-progress.md at completion)\n\n' "$today"
    sed 's/^#/###/' "$tp"; } >> "$pf"
  rm -f "$tp"
  git add -A -- "$tp" "$pf" 2>/dev/null || true
  folded_tp="$tp"
  add_files+=("$pf" "$tp")
fi

# --- Stage the transition, always ---
#
# REGISTRY.md is staged here, not by the caller, and whether or not --commit
# was passed. It is tracked as of v3.2.0; before that it was gitignored, so
# every skill's post-transition `git add <plan files> && git commit` names only
# plan files and none of them names the registry.
#
# This used to add: "`git commit -m` commits the whole index, so any later
# commit in the same flow carries the transition." That was true, and it was
# the wrong thing to rely on. On develop the index is SHARED — spec,
# consistency and test workers run concurrently in one working directory — so
# "any later commit" means any worker's commit. client-a's PLN-020 had its
# draft→ready transition carried off inside a commit about filing an unrelated
# workflow issue, leaving `git log --grep PLN-020` empty for a plan that had
# been reviewed and approved (WFI-049).
#
# So the transition is staged for the CALLER to name in its own pathspec, and
# no longer travels on whatever commit happens next. Skills commit through
# lv-commit.sh and list `plans/REGISTRY.md` among their paths.
git add "$REGISTRY" 2>/dev/null || true

# --- --add names, resolved where the caller meant them ---
#
# `--add findings.md test-progress.md` names the plan's own files, but this
# runs from the develop root, where no such path exists, and lv-commit.sh
# skips a pathspec that matches nothing as an optional file. The transition
# committed REGISTRY.md alone and left the findings behind (clients' LVI-013,
# LVI-052). A bare name that is not at the root but is in the plan's folder
# means that file; one that is nowhere is said out loud.
#
# Said out loud only when it is true (a client's LVI-048, LVI-050):
#   - one argument holding several paths (`--add "$FILES"`) is split into
#     them when it is not itself a path. It was reported as matching nothing,
#     whole, and neither file was committed.
#   - a path this script removed itself (test-progress.md, folded into
#     progress.md at `complete`, above) or a tracked file being deleted is a
#     change the commit carries. It was reported as matching nothing and then
#     committed.
folded_tp="${folded_tp:-}"
if [ "${#add_files[@]}" -gt 0 ]; then
  split_files=()
  for f in "${add_files[@]}"; do
    if [ ! -e "$f" ] && [[ "$f" =~ [[:space:]] ]]; then
      read -r -a words <<< "$f"
      split_files+=("${words[@]+"${words[@]}"}")
    else
      split_files+=("$f")
    fi
  done
  add_files=("${split_files[@]+"${split_files[@]}"}")
  for i in "${!add_files[@]}"; do
    f="${add_files[$i]}"
    # The verify record a caller just wrote can be gone again: another process
    # reset the shared checkout between the write and this commit, and the plan
    # moved on without it, reported as committed (a client's LVI-060).
    if [ -f "$f" ] && [ "${f##*/}" = findings.md ] && [ -z "$(git status --porcelain -- "$f" 2>/dev/null)" ]; then
      echo "lv-registry-update: $f has no change to commit. If you just wrote to it, something reset the checkout: read it, write it again if it is missing, and commit it with lv-commit.sh" >&2
    fi
    [ -e "$f" ] && continue
    if [ -n "${folded_tp:-}" ]; then
      case "$f" in "$folded_tp"|test-progress.md) continue ;; esac
    fi
    git cat-file -e "HEAD:$f" 2>/dev/null && continue
    case "$f" in
      */*) ;;
      *) if [ -n "$slug" ] && [ -e "plans/${plan_id}-${slug}/$f" ]; then
           add_files[$i]="plans/${plan_id}-${slug}/$f"; continue
         fi ;;
    esac
    git ls-files --error-unmatch -- "$f" >/dev/null 2>&1 \
      || echo "lv-registry-update: --add $f matches nothing here (develop root) — not committed" >&2
  done
fi

# --- Atomic commit (still under the lock) ---
#
# Pathspec-scoped via lv-commit.sh: this commit carries the transition and the
# findings that justify it, and nothing a concurrent worker left staged.
transition_committed=false
if [ -n "$commit_msg" ]; then
  "$SELF_DIR/lv-commit.sh" "$commit_msg" --allow-empty \
    --add "$REGISTRY" "${add_files[@]+"${add_files[@]}"}"
  transition_committed=true
elif ! $no_commit; then
  # No message from the caller: commit the row on its own anyway. A failure
  # here is worth saying out loud but is not the caller's fault — the write it
  # asked for landed, and it is staged for whatever commits next.
  if "$SELF_DIR/lv-commit.sh" "registry($plan_id): $from_state → $to_state" \
        --add "$REGISTRY" "${add_files[@]+"${add_files[@]}"}"; then
    transition_committed=true
  else
    echo "lv-registry-update: the transition is staged but could not be committed — commit plans/REGISTRY.md before another worker does" >&2
  fi
fi

# --- One transition event, after the commit (a client's LVI-074) ---
#
# `transition <ID> <from>→<to> <who>` in events.log, so time in state and fix
# cycles can be measured (lv-quality.sh, LVI-075); state history used to live
# only in commit subjects. Written once the commit has succeeded — a failed
# commit (which exits above under set -e, or is reported) writes none.
# --no-commit leaves the commit to the caller and writes none either.
if $transition_committed; then
  if [ "${LV_UNATTENDED:-}" = "1" ]; then t_who="worker:${LV_ROLE:-unknown}"
  else t_who="human:$(git config user.name 2>/dev/null | tr ' ' '_' || true)"; fi
  "$SELF_DIR/lv-event.sh" transition "$plan_id" "${from_state}→${to_state} ${t_who:-human}" >/dev/null 2>&1 || true
fi

# --- Why it went to a person (a client's LVI-058) ---
#
# One `handoff` event per typed reason, from the gate verdict the guard above
# read, so lv-handoff-report.sh can count them per project over time without
# grepping prose. Only on the real transition; an override still records.
if [ "$from_state" = "testing" ] && [ "$to_state" = "accept" ]; then
  if [ -z "${HANDOFF_REASONS:-}" ]; then
    HANDOFF_REASONS=""; HANDOFF_LIST=""
    ho_out=$("$SELF_DIR/lv-manual-gate.sh" "$plan_id" 2>/dev/null) || ho_out=""
    [ -n "$ho_out" ] && eval "$ho_out"
  fi
  wf_event handoff "$plan_id" "${HANDOFF_REASONS:-unknown}${HANDOFF_LIST:+ | $HANDOFF_LIST}" 2>/dev/null || true
fi

# --- A finished plan gives its port back ---
#
# dev-port leases a port per plan, and a lease taken from the develop root has
# a path that never goes away, so it never went stale either. A client's
# blocks filled with ten complete plans' ports and the next plan could not
# start (a client's LVI-049). observe: a failure here is reported, never ours.
if wf_state_is_terminal "$to_state" && [ -x "$SELF_DIR/lv-hook.sh" ]; then
  "$SELF_DIR/lv-hook.sh" dev-port-release "{{project_slug}}" "${plan_id}${slug:+-$slug}" </dev/null || true
fi
