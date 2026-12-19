#!/usr/bin/env bash
# lv-staging-promote.sh --check [--quiet]
# lv-staging-promote.sh --record-review approve|reject --report <file> [--by <who>]
# lv-staging-promote.sh --range
#
# May release be promoted to main, on a live project that declares staging?
# (the coordinator's LVI-076)
#
# Under a declared staging (wf_staging_declared) the work up to release ran
# the pre-launch posture: questions self-answered, eyes criteria deferred,
# perhaps testMode: relaxed. Staging and production run the same code, so the
# loosening is only safe if the promotion is checked as a whole. --check
# passes only when ALL of these hold for the batch about to be promoted —
# origin/main..<release tip>, the tip deploy-approval is scoped to:
#
#   1. REGRESSION  a green full regression (lv-regress.sh) on exactly that
#                  tip. A smoke test is not one; a red last run outranks an
#                  older green.
#   2. REVIEW      an approved security review of the WHOLE main..release diff,
#                  recorded here with --record-review for exactly that base and
#                  tip. A per-plan review is not one: it never saw two plans
#                  together. A later reject for the same range wins.
#   3. CHECKLIST   no unticked `## Post-ship checklist` item on a plan in the
#                  batch: an eyes criterion deferred under the staging posture
#                  is checked on staging before production gets the code. A
#                  plan is in the batch when its registry row or its folder
#                  changed in the range, its registered branch is in it, or a
#                  subject names it.
#
# A project with no staging declared is not gated here: --check prints
# STAGING=not-declared and exits 0, and every other gate stands as it was.
#
# lv-guard-promote.sh runs --check --quiet on the merge of release into main
# and on the push of main, so a skill that skips its own step is still refused.
#
#   --check          STAGING_BASE= STAGING_TIP= STAGING_REGRESSION=green|red|none
#                    STAGING_REVIEW=approved|rejected|missing
#                    STAGING_CHECKLIST=<n open> STAGING_RESULT=pass|refused
#                    and one `refused: …` line per failed condition on stderr
#   --quiet          only the refusal lines
#   --record-review  record a security review of the current range. --report
#                    names the review's written report (kept by path), whose
#                    first APPROVE/REJECT line must match the verdict.
#                    Refused (exit 6) to an unattended caller other than
#                    lv-staging-review.sh, the separate reviewer (LVI-107)
#   --range          print `<base> <tip>` (base `none` when origin/main does
#                    not exist yet)
#
# State: $(wf_orch_dir)/staging/review — one line per record,
# <base> TAB <tip> TAB <verdict> TAB <by> TAB <epoch> TAB <report>.
#
# Exit 0 pass (or not declared) · 1 refused · 2 usage or no release branch ·
# 6 --record-review refused to an unattended worker.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lv-orch-lib.sh
source "$SELF_DIR/lv-orch-lib.sh"

usage() { sed -n '2,4p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }

mode="" quiet=false verdict="" report="" by="${USER:-unknown}"
while [ $# -gt 0 ]; do
  case "$1" in
    --check)         mode=check; shift ;;
    --quiet)         quiet=true; shift ;;
    --range)         mode=range; shift ;;
    --record-review) mode=record; verdict="${2:-}"; shift 2 || usage ;;
    --report)        report="${2:-}"; shift 2 || usage ;;
    --by)            by="${2:-}"; shift 2 || usage ;;
    -h|--help)       sed -n '2,/^set -uo/p' "$0" | sed -n 's/^# \{0,1\}//p'; exit 0 ;;
    *) usage ;;
  esac
done
[ -n "$mode" ] || usage

ROOT="$(wf_develop_root)"
SD="$(wf_orch_dir)/staging"
REVIEWS="$SD/review"

tip=$(wf_promote_tip deploy-approval) || tip=""
base=$(git -C "$ROOT" rev-parse -q --verify refs/remotes/origin/main 2>/dev/null || true)
[ -n "$base" ] || base=none

if [ "$mode" = range ]; then
  [ -n "$tip" ] || { echo "lv-staging-promote: this project has no release branch" >&2; exit 2; }
  printf '%s %s\n' "$base" "$tip"; exit 0
fi

if [ "$mode" = record ]; then
  case "$verdict" in approve|reject) ;; *) echo "lv-staging-promote: --record-review takes approve or reject" >&2; exit 2 ;; esac
  # A separate worker reviews the batch (the coordinator's LVI-107): the
  # unattended deploy worker that wants to ship never records its own review.
  # lv-staging-review.sh runs the reviewer and records for it; a person
  # records attended.
  if [ "${LV_UNATTENDED:-}" = 1 ] && [ "${LV_STAGING_REVIEWER:-}" != 1 ]; then
    echo "lv-staging-promote: refused — an unattended worker never records the batch's security review; lv-staging-review.sh does, as a separate reviewer" >&2
    exit 6
  fi
  [ -n "$tip" ] || { echo "lv-staging-promote: this project has no release branch" >&2; exit 2; }
  [ -n "$report" ] && [ -f "$report" ] || { echo "lv-staging-promote: --report must name the review's written report (a file that exists)" >&2; exit 2; }
  [[ "$by" =~ ^[^[:space:]]+$ ]] || { echo "lv-staging-promote: --by must be one word" >&2; exit 2; }
  # The report's own verdict line decides what may be recorded: an approve
  # over a report that says REJECT (or says neither) is refused.
  said=$(grep -m1 -oE '^[[:space:]>*#-]*(APPROVE|REJECT)' "$report" | grep -oE 'APPROVE|REJECT' || true)
  want=$(printf '%s' "$verdict" | tr '[:lower:]' '[:upper:]')
  [ "$said" = "$want" ] || { echo "lv-staging-promote: the report's verdict line reads '${said:-none}', not $want — record what the review said" >&2; exit 2; }
  mkdir -p "$SD"
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$base" "$tip" "$verdict" "$by" "$(date +%s)" "$report" >> "$REVIEWS"
  wf_event staging-review release "security review of main..release ${base:0:9}..${tip:0:9}: $verdict by $by ($report)"
  echo "lv-staging-promote: recorded a $verdict of ${base:0:9}..${tip:0:9} by $by"
  exit 0
fi

# ── --check ───────────────────────────────────────────────────────────────
if ! wf_staging_declared; then
  $quiet || echo "STAGING=not-declared"
  exit 0
fi
[ -n "$tip" ] || { echo "refused: there is no release branch to promote" >&2; exit 2; }

refusals=()

# 1. The full regression, on exactly this tip.
rc=0; st=$("$SELF_DIR/lv-regress.sh" --status 2>/dev/null) || rc=$?
reg_tip=$(printf '%s\n' "$st" | sed -n 's/^REGRESS_TIP=//p')
if [ "$rc" -eq 0 ] && [ "$reg_tip" = "$tip" ]; then
  regression=green
elif [ "$rc" -eq 1 ]; then
  regression=red; refusals+=("the full regression is red on release ${tip:0:9} — fix it on a feature branch and get a green run")
else
  regression=none; refusals+=("no green full regression on release ${tip:0:9} — run scripts/lv-exec.sh lv-regress.sh and wait for its verdict")
fi

# 2. The security review of the whole range: the last record for it wins.
review=missing
if [ -f "$REVIEWS" ]; then
  last=$(awk -F'\t' -v b="$base" -v t="$tip" '$1 == b && $2 == t { v = $3 } END { print v }' "$REVIEWS")
  case "$last" in approve) review=approved ;; reject) review=rejected ;; esac
fi
case "$review" in
  missing)  refusals+=("no security review of the whole main..release diff (${base:0:9}..${tip:0:9}) — review it and record it with lv-staging-promote.sh --record-review") ;;
  rejected) refusals+=("the security review of ${base:0:9}..${tip:0:9} rejected it — fix the findings on a feature branch; a new tip needs a new review") ;;
esac

# 3. Unticked post-ship items on the batch's plans. A plan is in the batch
# when any of these places it there (the coordinator's LVI-107): its row in
# plans/REGISTRY.md changed in the range, its registered branch (or
# feature/<plan>) is in the range, its plans/<plan>/ folder changed in the
# range, or a commit subject names it. Subjects alone missed a
# plan whose commits did not name it, and its unticked items did not block.
if [ "$base" = none ]; then range=("$tip"); else range=("$base..$tip"); fi
subject_ids=" $(git -C "$ROOT" log --format=%s "${range[@]}" 2>/dev/null | grep -oE "($LV_PLN_RE)-[0-9]+" | sort -u | tr '\n' ' ' || true)"
if [ "$base" = none ]; then
  changed_dirs=" $(git -C "$ROOT" ls-tree -d --name-only "$tip" plans/ 2>/dev/null | awk -F/ '{ print $2 }' | tr '\n' ' ') "
else
  changed_dirs=" $(git -C "$ROOT" diff --name-only "$base...$tip" -- plans/ 2>/dev/null | awk -F/ 'NF > 2 { print $2 }' | sort -u | tr '\n' ' ') "
fi
# Rows of plans/REGISTRY.md the range moved (a plan going testing → complete
# on its way here); its feature branch is often gone by promotion time.
if [ "$base" = none ]; then reg_moved=""; else
  reg_moved=" $(git -C "$ROOT" diff "$base...$tip" -- plans/REGISTRY.md 2>/dev/null | grep '^+|' | grep -oE "($LV_PLN_RE)-[0-9]+" | sort -u | tr '\n' ' ') "
fi
reg_branches=$(cd "$ROOT" && wf_registry_rows plans/REGISTRY.md 2>/dev/null | awk -F"$(printf '\037')" '{ print $1 "\t" $5 }' || true)
in_batch() {   # in_batch <plan-dir name>
  local name="$1" id br
  id=$(printf '%s' "$name" | grep -oE "^($LV_PLN_RE)-[0-9]+" || true)
  [ -n "$id" ] || return 1
  case "$subject_ids " in *" $id "*) return 0 ;; esac
  case "$changed_dirs" in *" $name "*) return 0 ;; esac
  case "$reg_moved" in *" $id "*) return 0 ;; esac
  br=$(printf '%s\n' "$reg_branches" | awk -F'\t' -v i="$id" '$1 == i { print $2; exit }')
  case "$br" in ""|"—"|"-") br="feature/$name" ;; esac
  git -C "$ROOT" rev-parse -q --verify "$br^{commit}" >/dev/null 2>&1 || return 1
  git -C "$ROOT" merge-base --is-ancestor "$br" "$tip" 2>/dev/null || return 1
  [ "$base" = none ] && return 0
  ! git -C "$ROOT" merge-base --is-ancestor "$br" "$base" 2>/dev/null
}
open_items=""
all_open=$("$SELF_DIR/lv-checklist.sh" list --open 2>/dev/null || true)
for name in $(printf '%s\n' "$all_open" | cut -f1 | grep . | sort -u); do
  in_batch "$name" || continue
  open_items+="$(printf '%s\n' "$all_open" | awk -F'\t' -v n="$name" '$1 == n')"$'\n'
done
n_open=$(printf '%s' "$open_items" | grep -c . || true)
if [ "$n_open" -gt 0 ]; then
  refusals+=("$n_open unticked post-ship checklist item(s) in the batch — check them on staging and tick them (lv-checklist.sh tick):")
fi

result=pass; [ "${#refusals[@]}" -eq 0 ] || result=refused
if ! $quiet; then
  printf 'STAGING_BASE=%s\nSTAGING_TIP=%s\nSTAGING_REGRESSION=%s\nSTAGING_REVIEW=%s\nSTAGING_CHECKLIST=%s\nSTAGING_RESULT=%s\n' \
    "$base" "$tip" "$regression" "$review" "$n_open" "$result"
fi
for r in ${refusals[@]+"${refusals[@]}"}; do echo "refused: $r" >&2; done
[ "$n_open" -gt 0 ] && printf '%s' "$open_items" | awk -F'\t' 'NF { print "    " $1 ": " $3 }' >&2
[ "$result" = pass ]
