#!/usr/bin/env bash
# lv-accept-why.sh <PLN-ID> <N>...
#
# Why each criterion /lv-accept is about to walk reached a person, on the
# evidence as it stands NOW — after step 6's replays and reruns (a client's
# LVI-064). One line per criterion N (lv-manual-lint.sh --live numbering):
#
#   #N  reason: <category>  ·  last run: <verdict line> on <build>  ·  account: <id>
#   #N  reason: <category>  ·  no headless attempt on record  ·  account: per the sign-in recipe
#
# "Why you: $GATE_REASON" used to be computed before step 6 reran anything,
# so the walkthrough showed the first pass's stale prose, and the operator
# reported walkthroughs with invalid data and missing context. This prints
# no Notes prose at all: the category comes from lv-manual-gate.sh's
# HANDOFF_LIST (a client's LVI-058), the run from the saved
# headless/c<N>.json (LVI-061), and nothing is invented where nothing ran.
#
# Category, in order: the gate's HANDOFF_LIST for a Chrome-Assisted N; a
# #### Manual criterion is needs-human; a saved FAIL is disputed-fail (the
# human confirms or overrules it); anything else unreached-state.
#
# Read-only. Exit 0; 64 usage.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lv-orch-lib.sh
source "$SELF_DIR/lv-orch-lib.sh"

case "${1:-}" in -h|--help) sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;; esac
plan_id=$(printf '%s' "${1:-}" | grep -oE "($LV_PLN_RE)-[0-9]+" || true)
[ -n "$plan_id" ] && [ $# -ge 2 ] || { echo "Usage: $0 <PLN-ID> <N>..." >&2; exit 64; }
shift

ROOT="$(wf_develop_root)"
slug=$(wf_registry_field "$plan_id" slug "$ROOT/plans/REGISTRY.md")
[ -n "$slug" ] || { echo "lv-accept-why: $plan_id is not in the registry" >&2; exit 64; }
H="$ROOT/plans/$plan_id-$slug/headless"

HANDOFF_LIST=""
eval "$("$SELF_DIR/lv-manual-gate.sh" "$plan_id" 2>/dev/null)" 2>/dev/null || true
live=$("$SELF_DIR/lv-manual-lint.sh" "$plan_id" --live 2>/dev/null)

field() { sed -n "s/^  \"$2\": \"\(.*\)\",\{0,1\}\$/\1/p" "$1" 2>/dev/null | head -1; }

for n in "$@"; do
  case "$n" in ''|*[!0-9]*) continue ;; esac
  section=$(printf '%s\n' "$live" | awk -F'\t' -v n="$n" '$1 == n { print $2; exit }')
  ci=$(printf '%s\n' "$live" | awk -F'\t' -v n="$n" '$1 == n { print $3; exit }')
  f="$H/c$n.json"
  verdict=$(field "$f" verdict)
  cat=""
  [ "$section" = "Chrome-Assisted" ] && cat=$(printf '%s' "$HANDOFF_LIST" | tr ';' '\n' \
    | sed -n "s/^[[:space:]]*Chrome-Assisted $ci=//p" | head -1)
  [ -z "$cat" ] && [ "$section" = "Manual" ] && cat="needs-human"
  [ -z "$cat" ] && [ "$verdict" = "FAIL" ] && cat="disputed-fail"
  [ -z "$cat" ] && cat="unreached-state"
  if [ -f "$f" ]; then
    run="last run: $(field "$f" output) on $(field "$f" build | cut -c1-7)"
    acct=$(field "$f" account)
  else
    run="no headless attempt on record"
    acct=""
  fi
  printf '#%s  reason: %s  ·  %s  ·  account: %s\n' "$n" "$cat" "$run" "${acct:-per the sign-in recipe}"
done
exit 0
