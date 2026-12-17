#!/usr/bin/env bash
# lv-handoff-report.sh [--days N] [--fields]
#
# Why plans went to a person, counted for this project over the last N days
# (default 30), from the `handoff` events lv-registry-update.sh writes on every
# `testing -> accept` (a client's LVI-058).
#
# Before this the reasons were prose in test-progress.md, and counting them
# took grep heuristics over 383 notes that overlapped (~98 could-not-reach-
# state, 72 eyes/ambiguous, 40 no-verb, 25 external). A decision about which
# model tier tests a project needs those numbers, not an impression.
#
# Categories (lv-test writes `reason: <category>` in a row's Notes):
#   unreached-state  the run could not get the page into the criterion's state
#   needs-human      eyes, or needs: oauth|device|extension|profile
#   setup-failed     the environment failed: browser, app, account, timeout
#   disputed-fail    a headless reading disagrees with a prior recorded result
#
# It also counts the `evidence-missing` events lv-manual-gate.sh logs, once
# per ERROR row and build, for a row that cites no saved script, no ERROR line
# a script printed and no needs:/eyes: tag (a client's LVI-087).
#
# Output, default:
#   handoffs (30d): 12 plans — unreached-state 9, needs-human 14, setup-failed 1, disputed-fail 0
#   ERRORs without evidence (30d): 3
# --fields (eval-safe):
#   HANDOFF_PLANS=12 HANDOFF_UNREACHED_STATE=9 HANDOFF_NEEDS_HUMAN=14 ...
#   EVIDENCE_MISSING_COUNT=3
#
# Read-only. Exit 0 always.

set -uo pipefail

# shellcheck source=lv-orch-lib.sh
source "$(dirname "$0")/lv-orch-lib.sh"

days=30
fields=false
while [ $# -gt 0 ]; do
  case "$1" in
    --days) days="${2:?--days requires a number}"; shift 2 ;;
    --fields) fields=true; shift ;;
    -h|--help) sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; exit 2 ;;
  esac
done

log="$(wf_orch_dir 2>/dev/null)/events.log"
since=$(date -u -v-"${days}"d +%Y-%m-%dT%H:%M:%SZ 2>/dev/null \
  || date -u -d "$days days ago" +%Y-%m-%dT%H:%M:%SZ)

counts=$(awk -F'\t' -v since="$since" '
  $1 < since { next }
  $2 == "evidence-missing" { ev++ }
  $2 == "handoff" {
    plans++
    m = $4; sub(/ \|.*/, "", m)
    n = split(m, kv, " ")
    for (i = 1; i <= n; i++) { split(kv[i], p, "="); if (p[2] ~ /^[0-9]+$/) C[p[1]] += p[2] }
  }
  END {
    printf "%d %d %d %d %d %d\n", plans, C["unreached-state"], C["needs-human"], C["setup-failed"], C["disputed-fail"], ev
  }' "$log" 2>/dev/null || echo "0 0 0 0 0 0")
read -r plans unreached human setup disputed evidence <<< "${counts:-0 0 0 0 0 0}"

if $fields; then
  wf_emit HANDOFF_DAYS "$days"
  wf_emit HANDOFF_PLANS "${plans:-0}"
  wf_emit HANDOFF_UNREACHED_STATE "${unreached:-0}"
  wf_emit HANDOFF_NEEDS_HUMAN "${human:-0}"
  wf_emit HANDOFF_SETUP_FAILED "${setup:-0}"
  wf_emit HANDOFF_DISPUTED_FAIL "${disputed:-0}"
  wf_emit EVIDENCE_MISSING_COUNT "${evidence:-0}"
else
  printf 'handoffs (%sd): %s plans — unreached-state %s, needs-human %s, setup-failed %s, disputed-fail %s\n' \
    "$days" "${plans:-0}" "${unreached:-0}" "${human:-0}" "${setup:-0}" "${disputed:-0}"
  printf 'ERRORs without evidence (%sd): %s\n' "$days" "${evidence:-0}"
fi
exit 0
