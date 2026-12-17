#!/usr/bin/env bash
# lv-security-audit.sh --due | --started | --request | --status
#
# When the `security-audit` daemon role runs (a client's LVI-080): a whole-
# project security review by an unattended worker on
# orchestrator.models.securityAudit (default opus), following
# .claude/skills/lv-security-audit/SKILL.md. It writes bugs and one report,
# never source.
#
# A run is due, one per window, when any of:
#   requested   `lv-orchestrate.sh --security-audit` (or --request here) asked
#               for one, and none has started since
#   pre-launch  today is within the 14 days before projectProfile.live_from,
#               and no audit started inside that window
#   periodic    no audit has started in security.auditEveryDays (default 30)
#               days. A project never audited starts its clock the first time
#               this is asked (audit.first-seen), so an upgrade does not start
#               an audit in every project at once; ask by hand to audit sooner
#
#   --due       exit 0 printing the reason, 1 when not due
#   --started   record that a run started now (lv-spawn.sh, at launch): the
#               window is spent even if the worker fails
#   --request   ask for a run by hand
#   --status    SECAUDIT_LAST=<YYYY-MM-DD|never> SECAUDIT_REQUESTED=true|false
#
# State: .claude/orchestrator/security/audit.last (the local date of the last
# start), audit.requested. LV_AUDIT_TODAY is the test seam for today.
#
# Exit 0 · 1 not due · 2 usage.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lv-orch-lib.sh
source "$SELF_DIR/lv-orch-lib.sh"

SD="$(wf_orch_dir)/security"; mkdir -p "$SD"
LAST="$SD/audit.last"; REQ="$SD/audit.requested"; FIRST="$SD/audit.first-seen"
today="${LV_AUDIT_TODAY:-$(date +%Y-%m-%d)}"

days() {   # days <YYYY-MM-DD> → days since the epoch, or empty
  local s
  s=$(date -j -f '%Y-%m-%d %H:%M:%S' "$1 12:00:00" +%s 2>/dev/null || date -d "$1 12:00" +%s 2>/dev/null) || return 0
  printf '%s' $(( s / 86400 ))
}

due() {
  local last every t l live lv
  last=$(wf_read1 "$LAST" 2>/dev/null || true)
  t=$(days "$today"); [ -n "$t" ] || return 1
  l=""; [ -n "$last" ] && l=$(days "$last")
  if [ -f "$REQ" ]; then echo "requested by hand"; return 0; fi
  live=$(wf_cfg projectProfile.live_from "")
  if [ -n "$live" ] && lv=$(days "$live") && [ -n "$lv" ] && [ "$t" -lt "$lv" ] && [ "$t" -ge $((lv - 14)) ]; then
    if [ -z "$l" ] || [ "$l" -lt $((lv - 14)) ]; then echo "pre-launch: live_from $live is $((lv - t)) day(s) away"; return 0; fi
  fi
  every=$(wf_cfg security.auditEveryDays 30)
  case "$every" in ''|*[!0-9]*|0) every=30 ;; esac
  if [ -z "$l" ]; then
    [ -s "$FIRST" ] || printf '%s\n' "$today" > "$FIRST"
    l=$(days "$(head -1 "$FIRST")")
    [ -n "$l" ] && [ $((t - l)) -ge "$every" ] && { echo "periodic: never audited, first seen $(head -1 "$FIRST"), every $every days"; return 0; }
    return 1
  fi
  if [ $((t - l)) -ge "$every" ]; then echo "periodic: last audit $last, every $every days"; return 0; fi
  return 1
}

case "${1:-}" in
  --due) due || exit 1 ;;
  --started) printf '%s\n' "$today" > "$LAST"; rm -f "$REQ" ;;
  --request) printf '%s\n' "$(wf_now)" > "$REQ" ;;
  --status)
    printf 'SECAUDIT_LAST=%s\nSECAUDIT_REQUESTED=%s\n' "$( [ -s "$LAST" ] && head -1 "$LAST" || echo never)" "$([ -f "$REQ" ] && echo true || echo false)" ;;
  -h|--help) wf_usage; exit 0 ;;
  *) wf_usage >&2; exit 2 ;;
esac
exit 0
