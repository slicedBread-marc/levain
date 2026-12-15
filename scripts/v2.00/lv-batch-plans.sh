#!/usr/bin/env bash
# lv-batch-plans.sh [<base> <tip>]        default: origin/main main
#
# Which plans' CODE does promoting or pushing <tip> over <base> carry? Read from
# the commits, never from memory or from the newest subjects in the log.
#
# A client's LVI-064: a production-push question said "Release batch includes
# PLN-083" about a main that held PLN-083's draft spec and none of its code. The
# code in the push was PLN-080, 081 and 082, and the question named none of
# them. The worker had composed the line itself: the newest commits in the range
# were PLN-083's spec reviews. lv-gate-open.sh now writes the line from here.
#
# A plan's code is in the push when, in <base>..<tip>:
#   · a commit about it (first plan id in its subject) changes a file outside
#     the harness's own (LV_BOOKKEEPING_PATHS), or
#   · a merge naming it brings in such a commit. The merge alone proves nothing:
#     a feature branch merges into release and into develop separately, so the
#     second merge can arrive one push after the code it names.
# spec / consistency / registry / gate commits never count as code. They write
# about a plan before it is built, and may touch a doc beside it.
#
# Prints, in this order (ids space-separated, empty when there are none):
#   BATCH_PLANS=         plans whose code is in the range
#   BATCH_RECORDS_ONLY=  plans the range mentions without carrying their code
#   BATCH_UNNAMED=       number of code commits that belong to no plan
#   BATCH_SUMMARY=       the same, as one sentence for a human
#
#   Exit 0  answered (possibly with empty lists)
#   Exit 2  usage error, or the range could not be read — not "no plans"
#
# Reads only; never fetches. Run from the develop root (lv-exec.sh does).

set -euo pipefail

SELF_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lv-orch-lib.sh
source "$SELF_DIR/lv-orch-lib.sh"

case $# in
  0) base=origin/main; tip=main ;;
  2) base="$1"; tip="$2" ;;
  *) echo "Usage: $0 [<base> <tip>]" >&2; exit 2 ;;
esac
case "$base$tip" in -*) echo "Usage: $0 [<base> <tip>]" >&2; exit 2 ;; esac
cd "$(wf_develop_root)"
for ref in "$base" "$tip"; do
  git rev-parse --verify --quiet "$ref^{commit}" >/dev/null 2>&1 \
    || { echo "lv-batch-plans: cannot read '$ref'" >&2; exit 2; }
done

paths=(.)
for p in $LV_BOOKKEEPING_PATHS; do paths+=(":(exclude)$p"); done

# The first plan id in a subject is the plan the commit is about; a later one is
# a mention (lv-deferred-check.sh --range, a client's LVI-037).
plan_of() { printf '%s\n' "$1" | grep -oE "($LV_PLN_RE)-[0-9]+" | head -1 || true; }
uniq_ids() { tr ' ' '\n' | grep . | sort -u | tr '\n' ' ' | sed 's/ $//' || true; }

# --full-history: without it a path-limited log drops a side branch whose end
# state matches the other parent, and that branch's plan with it.
code=$(git log --full-history --no-merges --format='%H %s' "$tip" --not "$base" -- "${paths[@]}") || exit 2
merges=$(git log --merges --format='%H %s' "$tip" --not "$base") || exit 2
subjects=$(git log --format=%s "$tip" --not "$base") || exit 2

planning_re='^(spec|consistency|registry|gate)[(:]'
built=""; loose=""; unnamed=0
while read -r sha subj; do
  [ -n "$sha" ] || continue
  [[ "$subj" =~ $planning_re ]] && continue
  id=$(plan_of "$subj")
  if [ -n "$id" ]; then built="$built $id"; else loose="$loose $sha"; fi
done <<< "$code"

# A merge vouches for what its side branch brings in, including commits whose
# own subjects name no plan.
while read -r sha subj; do
  [ -n "$sha" ] || continue
  # "Merge origin/release into feature/PLN-N" brings OTHER plans' code to N.
  case "$subj" in *" into feature/"*) continue ;; esac
  id=$(plan_of "$subj")
  [ -n "$id" ] || continue
  brought=$(git log --full-history --no-merges --format=%H "$sha^2" --not "$sha^1" "$base" -- "${paths[@]}") || exit 2
  [ -n "$brought" ] || continue
  built="$built $id"
  left=""
  for c in $loose; do
    case "$brought" in *"$c"*) ;; *) left="$left $c" ;; esac
  done
  loose="$left"
done <<< "$merges"
for c in $loose; do unnamed=$((unnamed + 1)); done

built=$(printf '%s' "$built" | uniq_ids)
records=""
while IFS= read -r subj; do
  id=$(plan_of "$subj")
  [ -n "$id" ] || continue
  case " $built " in *" $id "*) ;; *) records="$records $id" ;; esac
done <<< "$subjects"
records=$(printf '%s' "$records" | uniq_ids)

summary="Plans whose code this carries: ${built:-none}"
[ "$unnamed" -eq 0 ] || summary="$summary; code commits naming no plan: $unnamed"
[ -z "$records" ] || summary="$summary; plan records only, none of their code: $records"

printf 'BATCH_PLANS=%s\n' "$built"
printf 'BATCH_RECORDS_ONLY=%s\n' "$records"
printf 'BATCH_UNNAMED=%s\n' "$unnamed"
printf 'BATCH_SUMMARY=%s\n' "$summary"
