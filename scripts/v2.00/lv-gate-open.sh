#!/usr/bin/env bash
# lv-gate-open.sh <artifact-id> <gate-name> <question> [--context <path>] [--skill <name>]
#                 [--requestion] [--force] [--unclaim | --hold-claim]
#                 [--covers-push]
#
# --covers-push For `deploy-approval` / `deploy-deferred-criteria` on DEPLOY
#               only: the question also asks to push the promotion it approves,
#               and says so in its own text. lv-promote-approval.sh push then
#               accepts that answer for `main` while main's code is exactly the
#               approved release tip — one question per deploy instead of two
#               (a client's LVI-041: 8 gates answered for 3 batches).
#
# --recommend <answer>
#               The answer the worker would give, as it should be recorded. In a
#               pre-launch project (wf_self_answers: needs-input, spec-approval,
#               scope-reduction, prior-work) the gate is closed on it at once —
#               basis `pre-launch`, `--decision approve` for spec-approval — and
#               a human checks it against the end state (lv-end-state.sh). The
#               next worker reads it as the answer of record. Anywhere else it is
#               shown to the human with the question. a client's LVI-034.
# --hold-until <plan-id>
#               The recommendation is to hold this plan until <plan-id> lands.
#               A pre-launch self-answer records it in the plan's Deps through
#               lv-gate-close.sh --hold-until, so the dispatcher stops sending
#               the plan's role back to re-ask (a client's LVI-064). Use
#               <plan-id>@main when a human has to release or deploy it first.
# --floor <why> Ask a human even while pre-launch: the answer spends money,
#               touches a secret, destroys data, or reaches real people. The
#               reason goes into the question.
#
# --unclaim     Release this artifact's claim once the gate is up. THE DEFAULT
#               for a plan-scoped gate; see "Claim disposition" below.
# --hold-claim  Keep the claim. For a caller that is going to keep working the
#               artifact after the gate is open — /lv-attend answering in place,
#               an attended skill mid-procedure.
#
# --requestion  Replace the question on a gate that is ALREADY OPEN and still
#               unanswered, keeping its opened-at timestamp and queue position.
#               For a verdict that legitimately changed while the gate was
#               parked — a new review round, an amended source artifact. NOT for
#               rephrasing: see the comment at the already-open branch.
#
# Parks an artifact on a human decision. An unattended worker calls this INSTEAD
# of asking a question, then exits 0. The dispatcher skips any artifact with an
# open gate, so nothing spins; /lv-attend drains the queue later.
#
# Gate file: <develop-root>/.claude/orchestrator/gates/<ID>.gate
# One file per artifact — concurrent workers would race on appends to a shared
# file, and per-artifact files make "is this one parked?" a single test -f.
#
# Gate names in use. (R) marks the revision-scoped ones — see
# wf_gate_revision_scoped in lv-orch-lib.sh. Their answer holds until the plan's
# specification changes, and re-opening one is refused:
#   spec-approval   (R) spec is drafted AND reviewed, and needs sign-off before
#                   code is written (the review always runs first — see lv-spec)
#   spec-stuck      (R) the review blocked the plan for maxReviewRounds rounds
#   scope-reduction (R) a replan narrows a capability the plan's Goal promises
#   prior-work      (R) code for this plan is already on develop, outside the
#                   pipeline — accept it, or revert it and build per plan.md
#   goal-missing    (R) plan has no concrete goal line
#   migration       (R) plan has pending MIGRATION-NOTES actions
#   consistency-migration (R) lv-consistency found a cross-plan contradiction
#   branch-exists   (R) the feature branch is already there and is not this
#                   plan's to take
#   manual-test     a `#### Manual` acceptance criterion needs human eyes —
#                   asked once per test CYCLE, so never revision-scoped
#   merge-failed    PR could not be merged (conflicts, checks, protection)
#   stuck           plan exceeded its attempt budget
#   needs-input     anything else a worker cannot decide
#   release-approval  an unattended /lv-release found no standing grant for the
#                     develop -> release promotion (lv-autonomy.sh release)
#   deploy-approval   an unattended /lv-deploy found no standing grant for the
#                     release -> main promotion (lv-autonomy.sh deploy)
#   deploy-deferred-criteria  an unattended /lv-deploy step 4a found criteria
#                     the plans in this batch shipped without. Scoped to the
#                     release tip like deploy-approval, so the answer lapses
#                     when the batch changes (client-a WFI-260). Use this
#                     name — a worker that invents its own gets no scoping.
#   production-push   an unattended /lv-deploy finished the promotion but found
#                     no standing grant for `git push origin main` (step 14).
#                     Scoped to LOCAL main's tip — the commit the push would
#                     send (coordinator WFI-008). The plans it carries are
#                     written into the question here, from lv-batch-plans.sh;
#                     one naming any other plan is refused, exit 1 (LVI-064).
#   deploy-suite-red  /lv-deploy step 2b found that this exact release tip has
#                     already merged and failed the full suite
#                     (lv-deploy-suite-memo.sh). Not an approval question: no
#                     answer promotes it, the fix has to land on `release`, and
#                     doing so moves the tip and clears the memo. Parked so a
#                     human sees the failing test instead of three more suites.
#   deploy-health     lv-post-deploy.sh found production red after a push to
#                     main (CI run failed, health check or post_deploy_smoke
#                     failed). Opened on the batch's first plan with every
#                     plan's Rollback section as context. Never self-answered,
#                     and nothing rolls back on its own (a client's LVI-076).
#
# Re-opening an existing gate is a no-op (keeps the original timestamp), so a
# retried worker doesn't reset the queue position.
#
# A gate that has already been ANSWERED is refused outright — see below.
#
# Exit 0 when a gate is open, 1 on error, 3 when the gate was refused because
# an answer of record already covers this revision of the plan (or, for any
# other gate, this exact question in the same words, or for a promotion gate a
# --decision recorded against the same tip in any words), and 5 when a
# DIFFERENT gate is already open on the artifact — which this refuses rather
# than overwrites, because one file holds one artifact's gate (WFI-025), and 6
# when manual-test is asked for on a plan still in `testing` (LVI-031), and 7
# when a `production-push` question is one lv-autonomy.sh already answers, and
# 8 when an unattended worker asks a pre-launch question gate with neither
# --recommend nor --floor (a client's LVI-046).

set -euo pipefail

SELF_DIR="$(cd "$(dirname "$0")" && pwd)"

# ── Claim disposition ─────────────────────────────────────────────────────
#
# Parking an artifact and releasing its claim are one action. Asking twenty exit
# paths across six skills to remember the second half is how the library ended up
# with gate exits that say "park and exit" and nothing about the claim — a review
# of every skill against docs/prompt-contract.md found the omission in lv-spec
# (every gate exit), lv-test, lv-deploy, lv-attend and lv-consistency. lv-spec:913
# shows the shape: the lesson was learned once, written down as WFI-012, fixed on
# the one path it bit on, and never propagated to the five gate exits in the same
# file. So the script does it.
#
# ORDER IS docs/guard-ordering.md's contract at park time instead of exit time:
# the gate goes UP before the claim comes DOWN, so the artifact is never both
# unguarded and parked. Reverse it and there is a window with no gate and no
# claim while the worker walks away — the two seconds WFI-079 dispatched into.
#
# CALLED ON EVERY PATH THAT LEAVES A GATE UP, which includes the three that find
# one already open and exit 0. Those are the ones that matter most: a worker
# that parks onto somebody else's gate and walks away still holding its claim is
# precisely the stranding this exists to prevent, and it was the path the first
# implementation of this missed.
#
# RELEASE and DEPLOY hold across a gate on purpose: their skills resume in place
# after an answer, and the claim keeps a second promotion out while a human is
# deciding on the first.
# Whether a parked gate drops the caller's claim: --hold-claim / --unclaim,
# else hold for RELEASE/DEPLOY and release for everything else.
claim_released_on_park() {
  local disposition="$claim_disposition"
  if [ "$disposition" = "default" ]; then
    case "$id" in
      RELEASE|DEPLOY) disposition=hold ;;
      *)              disposition=release ;;
    esac
  fi
  [ "$disposition" = "release" ]
}
release_claim_if_parked() {
  claim_released_on_park || return 0
  # Idempotent, so a skill that also unclaims on its own exit path is not an
  # error — the second call is a no-op and that prose stays true.
  "$SELF_DIR/lv-unclaim.sh" "$id" >&2 || true
}
# shellcheck source=lv-orch-lib.sh
source "$SELF_DIR/lv-orch-lib.sh"

artifact="${1:-}"
gate_name="${2:-}"
question="${3:-}"
shift 3 2>/dev/null || true

context=""
skill=""
force=false
requestion=false
claim_disposition=default
covers_push=false
recommend=""
floor=""
hold_until=""
while [ $# -gt 0 ]; do
  case "$1" in
    --context)    context="${2:?--context requires a path}"; shift 2 ;;
    --skill)      skill="${2:?--skill requires a name}"; shift 2 ;;
    --force)      force=true; shift ;;
    --requestion) requestion=true; shift ;;
    --unclaim) claim_disposition=release; shift ;;
    --hold-claim) claim_disposition=hold; shift ;;
    --covers-push) covers_push=true; shift ;;
    --recommend) recommend="${2:?--recommend requires the answer}"; shift 2 ;;
    --floor) floor="${2:?--floor requires the reason a human must answer}"; shift 2 ;;
    --hold-until) hold_until="${2:?--hold-until requires the plan this one waits on}"; shift 2 ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

if [ -z "$artifact" ] || [ -z "$gate_name" ] || [ -z "$question" ]; then
  echo "Usage: $0 <artifact-id> <gate-name> <question> [--context path] [--skill name]" >&2
  exit 1
fi

# ── A URL with an empty port is not a question, it's a bash-substitution bug ──
#
# A caller composes `http://localhost:$FEATURE_PORT` in one Bash tool call and
# the gate-open call in a LATER one — the Bash tool's shell state does not
# persist between calls, so `$FEATURE_PORT` is unset there and expands to
# nothing before this script ever sees the argument. client-c's WFI-020:
# PLN-020's manual-test gate read "App is running on http://localhost:. Ready
# for manual verification." — the port silently dropped, and a human handed
# only this cannot reach the app without going and reading the plan. Nothing
# catches this class of bug at the point it is written, only at the point a
# human is confused by it, unless it is caught here.
#
# Written to catch host:PORT generally, not just localhost — a bash-side
# empty-var artifact leaves the same trailing colon whatever the host is.
for text in "$question" "$context"; do
  if printf '%s' "$text" | grep -E '://[A-Za-z0-9.-]+:([[:space:].,;)]|$)' >/dev/null; then
    echo "Error: gate question/context names a URL with an empty port — a variable substitution likely landed empty:" >&2
    echo "  $text" >&2
    echo "  The Bash tool does not carry shell variables between calls. Capture the port's actual" >&2
    echo "  VALUE (e.g. from lv-docker-up.sh's own output) and write it as a literal number here," >&2
    echo "  not as \$FEATURE_PORT in a call made after the one that set it." >&2
    exit 1
  fi
done

# ── A literal $NAME in the question is a variable that never expanded ─────
#
# The other half of the same bug. Where the port guard above catches a variable
# that expanded to NOTHING, this catches one that was never expanded at all: the
# caller put `$COMMIT_LIST` inside single quotes, or wrote the name in place of
# the value it meant to paste. A client's LVI-023: a deploy-deferred-criteria
# gate asked a human to approve "Commits: $COMMIT_LIST", with no commit in it.
# A human cannot answer for a batch the question does not show.
#
# Shell-variable spelling only — uppercase, so "$5" and "$x" in prose pass —
# and outside `code spans`, so a question quoting a command or an error message
# that names a variable on purpose still opens.
if printf '%s' "$question" | sed 's/`[^`]*`//g' | grep -E '\$\{?[A-Z_][A-Z0-9_]*\}?' >/dev/null; then
  echo "Error: gate question carries an unexpanded shell variable — a human would read the name, not its value:" >&2
  echo "  $question" >&2
  echo "  The Bash tool does not carry shell variables between calls, and single quotes never expand." >&2
  echo "  Paste the VALUE (the commit list, the port, the path) into the question as literal text." >&2
  exit 1
fi

# Accept PLN-004 or PLN-004-slug, or the fixed pipeline-stage literals
# RELEASE / DEPLOY (release and deploy are batches across plans, not one
# artifact, so they gate under a fixed name rather than a counter-allocated
# number — see wf_claim_dir in lv-orch-lib.sh for the same distinction).
case "$artifact" in
  RELEASE|DEPLOY) id="$artifact" ;;
  *) id=$(printf '%s' "$artifact" | grep -oE "^($LV_WORK_RE)-[0-9]+" || true) ;;
esac
if [ -z "$id" ]; then
  echo "Error: '$artifact' is not a $LV_PLN/$LV_BUG/$LV_BRF id, or RELEASE/DEPLOY" >&2
  exit 1
fi

# One artifact, one gate — resolved by NUMBER, so opening under BRF-161 finds
# the gate lv-spec opened under PLN-161 rather than writing a second file for
# the same piece of work (WFI-187). When none is open this is the exact name,
# which is where a new one belongs.
gate_file=$(wf_gate_file "$id" || true)

# ── manual-test stands beside an `accept` row, never a `testing` one ──────
#
# Since the accept split the row is what parks a plan for a human, and the gate
# only puts it in /lv-attend's queue: /lv-test moves testing -> accept, then
# opens this. A client's PLN-061 tester had that transition refused — its
# Chrome-Assisted rows named the pre-amendment criteria — and opened the gate
# anyway, so a plan sat in `testing` asking a human, /lv-attend sent the human
# to /lv-accept, and /lv-accept could not enter (LVI-030, LVI-031). A refused
# transition is the tester's unfinished work, and a gate cannot stand in for
# it. Unattended only: a human may still open one by hand on a legacy row.
if [ "${LV_UNATTENDED:-0}" = "1" ] && [ "$gate_name" = "manual-test" ] \
   && [[ "$id" =~ ^($LV_PLN_RE)-[0-9]+$ ]] \
   && [ "$(wf_registry_field "$id" state 2>/dev/null || true)" = "testing" ]; then
  echo "Error: refusing manual-test on $id — it is in 'testing'. The gate goes beside an" >&2
  echo "  'accept' row: run lv-registry-update.sh $id testing accept first, and if that" >&2
  echo "  refuses, do what its message names (lv-manual-gate.sh $id --explain) instead of" >&2
  echo "  asking a human (LVI-031). Nothing was opened." >&2
  exit 6
fi

# ── A design question names the decisions it moves with (LVI-033) ──────────
#
# A spec-approval or spec-stuck answer on one plan can quietly change what the
# plans downstream of it were specced against, and an upstream still in draft
# can change what this one is. A client's PLN-026 was resolved by removing an
# allow-list while PLN-028, specced on that allow-list, waited at its own
# spec-approval; nothing in either question said the other existed. So the
# question carries it, computed here so it cannot be forgotten by a skill.
# Deterministic, so a --requestion with nothing else changed still compares
# equal.
plan_context=""
if [[ "$id" =~ ^($LV_PLN_RE)-[0-9]+$ ]]; then
  case "$gate_name" in
    spec-approval|spec-stuck)
      flux=$(wf_plan_flux_note "$id")
      case "$question" in *"$flux"*) ;; *) question="$question$flux" ;; esac
      ;;
  esac
  plan_context=$(wf_plan_context "$id")
fi

# ── A push question's plans are read from the commits (a client's LVI-064) ──
#
# "Release batch includes PLN-083", asked about a main holding only PLN-083's
# draft spec; the three plans whose code was in the push went unnamed. The
# worker had typed it. So this script writes the line, and refuses a plan id
# the push carries no code for. Ahead of the already-open branch, so a
# --requestion carries it too. An unreadable range adds nothing: a gate that
# cannot be opened is worse than one without the line. --force skips the
# refusal only.
if [ "$id:$gate_name" = "DEPLOY:production-push" ] \
   && batch=$("$SELF_DIR/lv-batch-plans.sh" origin/main main 2>/dev/null); then
  batch_plans=$(printf '%s\n' "$batch" | sed -n 's/^BATCH_PLANS=//p')
  batch_summary=$(printf '%s\n' "$batch" | sed -n 's/^BATCH_SUMMARY=//p')
  if ! $force; then
    # Minus the line itself, which names records-only plans on purpose: a
    # caller repeating an open gate's question passes it back in.
    asked=${question//"$batch_summary"/}
    for p in $(printf '%s' "$asked" | grep -oE "($LV_PLN_RE)-[0-9]+" | sort -u || true); do
      case " $batch_plans " in
        *" $p "*) ;;
        *) echo "Error: the question names $p, and this push carries none of its code." >&2
           echo "       $batch_summary" >&2
           echo "       Leave plan ids out: this script adds that line itself. Nothing was opened." >&2
           exit 1 ;;
      esac
    done
  fi
  case "$question" in
    *"$batch_summary"*) ;;
    *) question="$question [$batch_summary]" ;;
  esac
fi

if [ -f "$gate_file" ]; then
  existing=$(wf_gate_field "$gate_file" GATE_NAME)
  if [ "$existing" = "$gate_name" ]; then
    # ── The parked question can go out of date while it is parked ─────────
    #
    # A gate is opened carrying a verdict, and the verdict can legitimately
    # change afterwards. client-a's PLN-202: a human amended the source bug
    # mid-run (70d24890), so the plan was corrected and re-reviewed from
    # "Approved with notes" to "Approved" — with the spec-approval gate already
    # open and unanswered, carrying the superseded round-2 wording. Re-running
    # this printed "already open — left as is" and exited 0. There was no
    # documented way to refresh it, and close-then-reopen is the re-derived-
    # question anti-pattern WFI-180/181/182 exist to forbid (WFI-200).
    #
    # `--requestion` is the narrow path between those. It rewrites the question
    # in place, KEEPS the original GATE_OPENED so the queue position does not
    # reset, and keeps the superseded wording in GATE_QUESTION_PREV so the
    # change is auditable rather than silent.
    #
    # THIS IS NOT A LICENCE TO RE-DERIVE. The anti-pattern is a later worker
    # composing a fresh question from a codebase that has moved — that is how
    # PLN-135's question came to describe a HashSet that had been a Dictionary
    # for two plans. Use this only when the FACT the question reports has
    # changed on the record: a new review round, an amended source artifact, a
    # commit that resolves the thing being asked about. Not because you have
    # re-read the code and would phrase it better.
    if $requestion; then
      prev_q=$(wf_gate_field "$gate_file" GATE_QUESTION)
      if [ "$prev_q" = "$question" ]; then
        echo "$id: gate '$gate_name' already open — question unchanged, left as is"
        release_claim_if_parked
        exit 0
      fi
      opened_at=$(wf_gate_field "$gate_file" GATE_OPENED)
      prev_prev=$(wf_gate_field "$gate_file" GATE_QUESTION_PREV)
      # The revision this question is asked ABOUT, refreshed rather than copied
      # forward. `--requestion` means the question now reports the plan as it
      # NOW stands — the guard above has already refused the case where the
      # wording did not change — and WFI-198's rule is that an approval is
      # scoped to the text the human saw. They will be shown the new question.
      #
      # Copying the old fingerprint forward also left the gate reading
      # `stale` in <qfit> for the rest of its life, even after the very repair
      # the flag exists to prompt (client-b WFI-018). Falls back to the
      # recorded value when there is no fingerprint to take — a bug, a brief,
      # RELEASE/DEPLOY — so a refresh can never ERASE the scoping.
      open_fp=$(wf_gate_field "$gate_file" GATE_PLAN_BODY_FP_AT_OPEN)
      requestion_fp=$(wf_plan_body_fingerprint "$id" || true)
      if [ -n "$requestion_fp" ]; then
        open_fp="$requestion_fp"
      fi
      {
        wf_emit GATE_ID       "$id"
        wf_emit GATE_ARTIFACT "$artifact"
        wf_emit GATE_NAME     "$gate_name"
        wf_emit GATE_QUESTION "$question"
        wf_emit GATE_CONTEXT  "$context"
        wf_emit GATE_SKILL    "$skill"
        wf_emit GATE_OPENED   "$opened_at"
        wf_emit GATE_REQUESTIONED "$(wf_now)"
        wf_emit GATE_QUESTION_PREV "${prev_prev:+$prev_prev
}$prev_q"
        # An `if`, not `[ … ] && …`: as the last command in this group a false
        # test makes the group exit 1 and `set -e` kills the script.
        if [ -n "$open_fp" ]; then
          wf_emit GATE_PLAN_BODY_FP_AT_OPEN "$open_fp"
        fi
        # Refreshed with the fingerprint, for the same reason: the question
        # now describes the plan, and what it was decided against, as they
        # stand (LVI-033).
        if [ -n "$plan_context" ]; then
          wf_emit GATE_PLAN_CONTEXT_AT_OPEN "$plan_context"
        fi
      } > "$gate_file"
      wf_event gate-requestion "$id" "$gate_name: $question"
      echo "$id: gate '$gate_name' question updated (opened $opened_at, still unanswered) — $question"
      release_claim_if_parked
      exit 0
    fi
    echo "$id: gate '$gate_name' already open — left as is"
    echo "  If the fact behind the question has changed on the record, refresh it with --requestion." >&2
    release_claim_if_parked
    exit 0
  fi

  # ── A DIFFERENT gate is open on this artifact ───────────────────────────
  #
  # Gates are stored one file per ARTIFACT, not one per gate name, so writing
  # here would not add a second gate — it would silently destroy the first.
  # This used to fall straight through and do exactly that, exit 0, no output.
  #
  # client-b WFI-025 is the whole sequence, and every step of it exited 0:
  # a `needs-input` gate was open and listed; lv-spec's replan step 6d opened
  # `spec-approval` on the same plan, overwriting it; and the attendant then
  # closed `needs-input` by name, which resolved the file that by then held the
  # spec-approval question. The ledger recorded a `needs-input` resolution
  # paired with a question it was never given, findings.md published it as "the
  # decision of record — act on it rather than re-deriving the question", and
  # the spec-approval gate a human owed an answer to simply did not exist:
  # lv-list-gates.sh reported GATES: 0 over a plan with two unanswered
  # questions. That is the fabricated record WFI-100 warns about, manufactured
  # by the harness rather than by a worker.
  #
  # So this refuses. One artifact parks on one question at a time — that is the
  # model the dispatcher reads (`gate_open <id>` is a boolean per artifact) and
  # it is not this script's to widen. Answer the open one, or if the new
  # question supersedes it, close it on its own terms first and say so.
  echo "Error: $id already has a DIFFERENT gate open — '$existing', not '$gate_name'." >&2
  echo "       Gates are one per artifact, so opening this one would destroy that" >&2
  echo "       question without recording it, and closing it later by name would file" >&2
  echo "       its resolution against the wrong question (client-b WFI-025)." >&2
  open_q=$(wf_gate_field "$gate_file" GATE_QUESTION 2>/dev/null || true)
  [ -n "$open_q" ] && echo "       Still unanswered: $open_q" >&2
  echo "       Answer it first:" >&2
  echo "         lv-gate-close.sh $id \"<resolution>\" --only $existing" >&2
  echo "       Or, if this new question supersedes it, close it saying so, then re-run this." >&2
  echo "       Nothing was changed." >&2
  exit 5
fi

# ── An answered question is not asked again ───────────────────────────────
#
# Every skill's gating rule is re-evaluated from scratch on every dispatch, and
# the conditions that justify a gate are usually durable facts: the plan carries
# a gateTag, a commit sits on develop touching this plan's files. So the rule
# reads the same the second time, and the worker opens the gate a human just
# closed. lv-gate-status.sh exists to answer this and the skills were told to
# consult it — but a rule the caller must remember is a rule that gets forgotten
# at exactly the moment it matters.
#
# client-a's PLN-135 (WFI-180, WFI-181, WFI-182): a `prior-work` gate
# answered and closed at 11:43:42Z, re-opened at 12:01:45Z with identical
# wording while lv-gate-status.sh still reported GATE_ANSWERED=true and
# GATE_STALE=false. Then a third time, one minute after a close returned 0.
# Then a fourth, thirty minutes after the decision was committed to findings.md,
# by which point the worker had RE-DERIVED the question rather than replaying
# it — offering an option the human had never authorized and describing a
# HashSet that had been a Dictionary since a merge two plans earlier.
#
# That is the cost that makes this a refusal rather than a warning: a re-asked
# question does not come back the same. It comes back re-derived from whatever
# the next worker happens to read, and a human answering it is answering
# something else.
#
# The refusal is scoped to gates whose answer is about the plan as it stands
# (wf_gate_revision_scoped) and lapses the moment the specification changes —
# GATE_STALE=true is a genuinely new question and opens normally. --force is
# for an operator who means it.
if ! $force && wf_gate_revision_scoped "$gate_name"; then
#
# `GATE_ANSWERED_BASIS=revision` is required, not just GATE_ANSWERED: the
# answer must have been checked against a fingerprint that was actually
# compared. `assumed` means one side had none — an old record, a missing file, a
# plan with no REGISTRY row to find it by — and refusing to ask a human on the
# strength of a file that is not there is how a real question goes unasked.
  eval "$("$SELF_DIR/lv-gate-status.sh" "$id" "$gate_name" 2>/dev/null || true)"

  # ── The answer covers the text the human SAW, not the text at close ──────
  #
  # The exit contract is commit the transition, close the gate, unclaim — close
  # last, always (docs/guard-ordering.md). The resolved record's fingerprint is
  # taken at close, so anything committed between the human answering and the
  # close is fingerprinted INTO the approval. The two rules interact badly:
  # client-a's PLN-192 is contract-tagged, so lv-spec step 6d requires a
  # re-gate after an amendment changes the document — and closing the gate after
  # committing Amendment A2 stamped the resolution against the post-amendment
  # revision, so this refusal fired and the re-gate could not happen. The
  # suppression was an artifact of the mandated ordering, not of what the human
  # approved: close the gate BEFORE committing the same amendment and it
  # re-gates normally (WFI-198). A contract-tagged plan could therefore reach
  # `ready` on an approval given before the amendment existed — WFI-178 exactly.
  #
  # lv-gate-open.sh records the plan's fingerprint when the question is ASKED,
  # and lv-gate-close.sh carries it into the resolved record. That is the
  # revision the human was shown, so it is the one staleness is judged against
  # here. Records written before this existed have no at-open fingerprint, and
  # fall back to the close-time comparison lv-gate-status.sh already did.
  if [ -n "${GATE_PLAN_BODY_FP_AT_OPEN:-}" ]; then
    now_fp=$(wf_plan_body_fingerprint_as "$GATE_PLAN_BODY_FP_AT_OPEN" "$id" || true)
    if [ -n "$now_fp" ] && [ "$now_fp" != "$GATE_PLAN_BODY_FP_AT_OPEN" ]; then
      echo "$id: '$gate_name' was answered, but the plan has changed since the question was ASKED." >&2
      echo "  The answer of record is about the earlier text; opening a fresh gate on the plan as it now stands." >&2
      GATE_STALE=true
    fi
  fi

  if [ "${GATE_ANSWERED:-false}" = "true" ] && [ "${GATE_STALE:-false}" != "true" ] \
     && [ "${GATE_ANSWERED_BASIS:-none}" = "revision" ]; then
    wf_event gate-refused "$id" "$gate_name: already answered ${GATE_RESOLVED_AT:-} — $question"
    echo "$id: gate '$gate_name' NOT opened — it was answered${GATE_RESOLVED_AT:+ at $GATE_RESOLVED_AT} and the plan has not changed since." >&2
    [ -n "${GATE_QUESTION:-}" ] && echo "  asked:      $GATE_QUESTION" >&2
    echo "  resolution: ${GATE_RESOLUTION:-—}" >&2
    echo "  Act on that answer and carry on. It is the decision of record; do not re-derive the question." >&2
    echo "  If the plan really has moved on, amend it — a changed specification re-opens this gate by itself." >&2
    exit 3
  fi
fi

# ── A cycle-scoped gate that keeps coming back ────────────────────────────
#
# The refusal above only covers revision-scoped gates. `needs-input` and
# `manual-test` are asked once per CYCLE by design, so they must be allowed to
# re-open — and that is exactly how a loop hides. client-a's PLN-204 opened
# the same needs-input question on three consecutive verify cycles (WFI-203,
# WFI-204, WFI-205). Dedup could not catch it: each cycle's wording differs in
# its specifics — a new worktree sha, the same 2300/2300 restated — so a literal
# match sees three different questions where a reader sees one.
#
# Semantic matching is not the answer; guessing that two questions "mean the
# same" is how a genuinely new question gets swallowed. What IS certain is that
# a gate of this name on this artifact has been answered before, and that the
# human draining the queue cannot see it. So the prior answer is carried onto
# the new gate. The question still gets asked — the reader just gets told they
# have answered one like it, and what they said, which is what turns "another
# question" into "this is the third time".
prior_q=""; prior_res=""; prior_at=""
if ! wf_gate_revision_scoped "$gate_name"; then
  prior_file=$(wf_gate_resolved_file "$id" "$gate_name" || true)
  if [ -n "$prior_file" ] && [ -f "$prior_file" ]; then
    prior_q=$(wf_gate_field "$prior_file" GATE_QUESTION)
    prior_res=$(wf_gate_field "$prior_file" GATE_RESOLUTION)
    prior_at=$(wf_gate_field "$prior_file" GATE_RESOLVED)
  fi
fi

# ── The same words, already answered ───────────────────────────────────────
#
# Carrying the prior answer is right for a question that might be new. One
# asked in the very same words is not new: a client's tester printed the
# decision of record and then opened a duplicate needs-input anyway, which an
# unattended close could not clear without --basis (a client's LVI-029). Exact
# text only (case and spacing aside) — anything looser is the semantic match
# the paragraph above refuses to guess at. --force asks again regardless.
same_words() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | tr -s '[:space:]' ' ' | sed 's/^ //; s/ $//'; }
if ! $force && [ -n "$prior_res" ] && [ -z "$(wf_gate_field "$prior_file" GATE_WITHDRAWN)" ] \
   && [ "$(same_words "$question")" = "$(same_words "$prior_q")" ]; then
  wf_event gate-refused "$id" "$gate_name: asked in the same words, answered ${prior_at:-} — $question"
  echo "$id: gate '$gate_name' NOT opened — this exact question was answered${prior_at:+ at $prior_at}." >&2
  echo "  resolution: $prior_res" >&2
  echo "  Act on that answer. It is the decision of record; if the situation really changed, ask what changed." >&2
  exit 3
fi

# The push-coverage sentence is this script's to write, from the flag. Two
# clients' deploy workers wrote their own ("…if the push is covered
# (--covers-push)", "(with --covers-push) to push main") with no flag passed:
# the human read an offer to push, the record held no coverage, and a second
# question followed (clients' LVI-048, LVI-270).
case "$question" in
  *covers-push*)
    echo "Error: the question names --covers-push. Pass the flag and let this script write what it" >&2
    echo "       means, or leave it out; a hand-written mention records no coverage." >&2
    exit 1 ;;
esac

# A push question the harness already answers is not one to put to a human.
# A client's deploy worker opened production-push without asking
# lv-autonomy.sh first; the daemon withdrew it 46s later as authorized, and
# the person learned of the push only after answering (a client's LVI-271).
# --check spends no ceiling.
if [ "$id:$gate_name" = "DEPLOY:production-push" ] && ! $force \
   && auth=$("$SELF_DIR/lv-autonomy.sh" production-push --check 2>&1); then
  echo "Error: production-push is already authorized — no human needs asking:" >&2
  printf '%s\n' "$auth" | sed 's/^/       /' >&2
  echo "       /lv-deploy step 14 asks lv-autonomy.sh before opening this gate; push instead." >&2
  exit 7
fi

if $covers_push; then
  case "$id:$gate_name" in
    DEPLOY:deploy-approval|DEPLOY:deploy-deferred-criteria) ;;
    *) echo "Error: --covers-push applies to DEPLOY's deploy-approval or deploy-deferred-criteria, not $id $gate_name" >&2
       exit 1 ;;
  esac
  # Said in the question itself: an approval can only authorize what the
  # person answering was shown it would authorize.
  question="$question — approving also pushes the promoted main to origin (production-push), provided main's code is exactly this release tip"
fi

# ── Contributor work: the operator answers spec-approval (the coordinator's LVI-084) ─
#
# A contributor's brief, plan draft or report is outside text, and outside text
# is never applied unread. Pre-launch, spec-approval is self-answered, so a
# contributor's accepted brief could have been specced and built by unattended
# workers before the operator read the plan. A contributor source is a floor,
# like money or a secret: the recommendation is kept for the human, the gate
# parks, and lv-gate-close.sh refuses every basis but a person's.
if [ "$gate_name" = spec-approval ] && [ -z "$floor" ] \
   && contrib_src=$(wf_contributor_source "$id"); then
  floor="contributor-sourced work ($contrib_src): the operator reads and answers its spec-approval (LVI-084)"
fi

# ── Pre-launch: an unattended question carries its answer (a client's LVI-046) ─
#
# Self-answering used to depend on the worker remembering --recommend. A tester
# that forgot parked its plan on a question the policy says it answers itself,
# and the plan sat until an operator happened by. Refused before anything is
# written, so the worker's next call is the same one with the flag added.
# Attended, the person is here to answer it, so it parks as before.
if wf_self_answers "$gate_name" && [ "${LV_UNATTENDED:-0}" = "1" ] \
   && [ -z "$recommend" ] && [ -z "$floor" ]; then
  echo "Error: $id is pre-launch — an unattended '$gate_name' is answered by the worker, not parked." >&2
  echo "       Re-run with --recommend \"<the answer you would act on>\", or --floor \"<why a human must>\"" >&2
  echo "       when it spends money, touches a secret, destroys data or reaches real people." >&2
  exit 8
fi

# A promotion question has to say which tip it is about — the approval is
# scoped to that tip, and a human cannot scope an answer to a commit they were
# not shown. coordinator WFI-037: a production-push gate asked "Push main  to
# origin?", its sha substituted to nothing, and the operator approved blind.
# The tip is stamped below either way; when the question does not already name
# it, it is appended so the reader sees the same commit the answer binds to.
promote_tip=""
if [ -n "$(wf_promote_tip_ref "$gate_name")" ]; then
  wf_promote_fetch "$gate_name"
  promote_tip=$(wf_promote_tip "$gate_name" || true)
  if [ -n "$promote_tip" ]; then
    case "$question" in
      *"${promote_tip:0:7}"*) ;;
      *) question="$question [$(wf_promote_tip_ref "$gate_name") at ${promote_tip:0:7}]" ;;
    esac
  fi
fi

# ── A promotion already decided for this very tip ─────────────────────────
#
# A promotion question's revision is its tip, not its wording. The same-words
# refusal above cannot see that: a client's deploy worker re-asked
# production-push for main e892e95 two minutes after a human rejected it, in
# different words, and the gate opened with only a NOTE (a client's LVI-062,
# LVI-063). A `--decision` recorded against the tip in front of us is the
# answer of record; a moved tip is a new question and opens normally. --force
# asks again regardless.
if ! $force && [ -n "$promote_tip" ]; then
  decided_file=$(wf_gate_resolved_file "$id" "$gate_name" || true)
  if [ -n "$decided_file" ] && [ -f "$decided_file" ] \
     && [ -z "$(wf_gate_field "$decided_file" GATE_WITHDRAWN)" ] \
     && [ -n "$(wf_gate_field "$decided_file" GATE_DECISION)" ] \
     && [ "$(wf_gate_field "$decided_file" GATE_PROMOTE_TIP)" = "$promote_tip" ]; then
    decided=$(wf_gate_field "$decided_file" GATE_DECISION)
    decided_at=$(wf_gate_field "$decided_file" GATE_RESOLVED)
    wf_event gate-refused "$id" "$gate_name: $decided of record for ${promote_tip:0:9}${decided_at:+ at $decided_at} — $question"
    echo "$id: gate '$gate_name' NOT opened — '$decided' is already recorded for $(wf_promote_tip_ref "$gate_name") at ${promote_tip:0:9}${decided_at:+ ($decided_at)}." >&2
    echo "  asked:      $(wf_gate_field "$decided_file" GATE_QUESTION)" >&2
    echo "  resolution: $(wf_gate_field "$decided_file" GATE_RESOLUTION)" >&2
    echo "  The answer is scoped to the tip, not the wording. Act on it; a new tip is a new question." >&2
    exit 3
  fi
fi

{
  wf_emit GATE_ID       "$id"
  wf_emit GATE_ARTIFACT "$artifact"
  wf_emit GATE_NAME     "$gate_name"
  wf_emit GATE_QUESTION "$question"
  wf_emit GATE_CONTEXT  "$context"
  wf_emit GATE_SKILL    "$skill"
  wf_emit GATE_OPENED   "$(wf_now)"
  # The revision the question is being asked ABOUT — see the refusal above.
  # Empty for a bug or brief with no plan folder yet, which is fine: those
  # gates fall back to the close-time comparison.
  wf_emit GATE_PLAN_BODY_FP_AT_OPEN "$(wf_plan_body_fingerprint "$id" || true)"
  # What the plan was decided AGAINST — the plans in its closure, the answers
  # given on them, and its directives (wf_plan_context, LVI-033). A change
  # there makes this question moot and its answer stale, the same as a change
  # to the plan's own text.
  if [ -n "$plan_context" ]; then
    wf_emit GATE_PLAN_CONTEXT_AT_OPEN "$plan_context"
  fi
  # ── What a promotion approval is an approval OF ────────────────────────
  #
  # RELEASE and DEPLOY have no plan.md, so the fingerprint above is empty and
  # nothing scopes their answer to anything. The commit set is their revision:
  # "promote these commits" is a question about a source branch at one tip.
  # Recording it here is what lets lv-promote-approval.sh tell an answer that
  # still covers the promotion in front of it from one given about an older
  # batch (client-b WFI-005).
  #
  # Fetched first. A tip this checkout has not heard about yet is not the batch
  # in front of anyone, and an approval recorded against it is discarded the
  # moment something else fetches — client-a WFI-264, where that gap was four
  # hours wide and cost the human the same answer twice. See wf_promote_fetch.
  if [ -n "$(wf_promote_tip_ref "$gate_name")" ]; then
    wf_emit GATE_PROMOTE_TIP "$promote_tip"
  fi
  if $covers_push; then
    wf_emit GATE_COVERS_PUSH true
  fi
  [ -z "$recommend" ] || wf_emit GATE_RECOMMENDED "$recommend"
  [ -z "$hold_until" ] || wf_emit GATE_RECOMMENDED_HOLD_UNTIL "$hold_until"
  [ -z "$floor" ] || wf_emit GATE_FLOOR "$floor"
  if [ -n "$prior_res" ]; then
    wf_emit GATE_PRIOR_QUESTION   "$prior_q"
    wf_emit GATE_PRIOR_RESOLUTION "$prior_res"
    wf_emit GATE_PRIOR_AT         "$prior_at"
  fi
} > "$gate_file"

if [ -n "$prior_res" ]; then
  echo "$id: NOTE — a '$gate_name' gate on this artifact was already answered${prior_at:+ at $prior_at}." >&2
  echo "  asked before: ${prior_q:-—}" >&2
  echo "  answered:     $prior_res" >&2
  echo "  If this is the same question in different words, the answer did not stick — say so when you answer, and fix what re-asks it." >&2
fi

wf_event gate-open "$id" "$gate_name: $question"
echo "$id: gate '$gate_name' opened — $question"

# ── Pre-launch: the recommendation is the answer (a client's LVI-034) ──────
#
# Opened first and closed second, so the question, the answer and who gave it
# land in the same ledger, findings.md entry and events.log as a human's, and
# lv-end-state.sh can list them for the review that replaces this gate.
#
# Bounded: a gate answered this way three times today on this artifact is
# asked of a human instead. A worker that keeps asking is in a loop the answer
# is not ending, and a person is the cheaper way out of it.
if wf_self_answers "$gate_name"; then
  if [ -n "$floor" ]; then
    echo "$id: pre-launch, but held for a human — $floor" >&2
  elif [ -z "$recommend" ]; then
    echo "$id: pre-launch — this gate would have been answered by --recommend, and none was given. Parked for a human." >&2
  else
    # Doubled, never lifted, while a surge is in force (lv-surge.sh, the
    # coordinator's LVI-080): this cap is a loop detector, and a loop must
    # still park.
    max_self=$(wf_surge_cap "$(wf_cfg projectProfile.selfAnswerMaxPerDay 3)")
    ledger="$(wf_orch_dir)/gates/resolved/$id.$gate_name.log"
    today_n=0
    [ -f "$ledger" ] && today_n=$(grep -F "$LV_SELF_ANSWER_MARK" "$ledger" | grep -c "^$(date -u +%Y-%m-%d)" || true)
    if [ "$today_n" -ge "$max_self" ]; then
      wf_event self-answer-capped "$id" "$gate_name: answered by recommendation $today_n times today (projectProfile.selfAnswerMaxPerDay=$max_self) — a human decides this one"
      echo "$id: pre-launch, but '$gate_name' was self-answered $today_n times today — parked for a human." >&2
    else
      decision_args=()
      [ "$gate_name" = spec-approval ] && decision_args=(--decision approve)
      # A plan whose security detection fires is self-approved only on a
      # review whose Security verdict is Approved; otherwise it is answered
      # `reject` and stays in draft for the fix loop. No human gate is added
      # (a client's LVI-077, pre-launch policy 15.17.0).
      if [ "$gate_name" = spec-approval ] && [[ "$id" =~ ^($LV_PLN_RE)-[0-9]+$ ]]; then
        sec_req=$("$SELF_DIR/lv-plan-lint.sh" "$id" 2>/dev/null | sed -n 's/^PLAN_LINT_SECURITY=//p')
        if [ "$sec_req" = required ]; then
          sec_slug=$(wf_registry_field "$id" slug)
          sec_verdict=$(wf_section_body "$(wf_develop_root)/plans/$id-$sec_slug/plan.md" "Review" 2>/dev/null \
            | grep -iE 'security verdict[*]*:' | tail -1 \
            | sed -E 's/\*//g; s/.*[Ss]ecurity verdict:[[:space:]]*//')
          # Asterisks go first, then the space after the colon: a bold label,
          # `**Security verdict:** Approved`, left ' Approved' behind and was
          # answered reject over an Approved review (a client's LVI-079).
          case "$sec_verdict" in
            Approved*) ;;
            *) decision_args=(--decision reject)
               recommend="security review not Approved (${sec_verdict:-no Security verdict in ## Review}) — back to draft for the fix loop"
               wf_event security-self-answer-refused "$id" "spec-approval: $recommend" ;;
          esac
        fi
      fi
      if LV_UNATTENDED=1 "$SELF_DIR/lv-gate-close.sh" "$id" "$LV_SELF_ANSWER_MARK: $recommend" \
           --only "$gate_name" --basis pre-launch ${decision_args[@]+"${decision_args[@]}"} \
           ${hold_until:+--hold-until "$hold_until"} >&2; then
        wf_event gate-self-answered "$id" "$gate_name: $recommend"
        echo "$id: '$gate_name' answered by its recommendation (pre-launch) — $recommend"
        # What the caller does next depends on whether it still holds the
        # claim. Released (every plan, bug and brief by default), it exits as
        # on a parked gate and the next dispatch reads this answer — which is
        # what every skill that passes --recommend says. Telling that worker
        # to "act on it" contradicted its skill and had it carry on without a
        # claim (a client's LVI-072).
        if claim_released_on_park; then
          echo "  Exit as on a parked gate: your claim is released, and the next dispatch reads this answer as the decision of record. lv-end-state.sh lists it for the human's end-state review."
        else
          echo "  Act on it — you still hold the claim. It is the decision of record; lv-end-state.sh lists it for the human's end-state review."
        fi
      else
        echo "$id: pre-launch self-answer was refused by lv-gate-close.sh — the gate stays open for a human." >&2
      fi
    fi
  fi
fi

release_claim_if_parked
