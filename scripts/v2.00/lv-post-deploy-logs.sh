#!/usr/bin/env bash
# lv-post-deploy-logs.sh --baseline | --watch [--plans "<PLN…>"] [--detach] | --daily | --status
#
# New production errors after a deploy are noticed by the pipeline, not by a
# user (a client's LVI-083). LVI-076's health check proves the site answers,
# not that it stops throwing; nothing read production logs.
#
# `post_deploy_logs_command` in levain.yml prints recent production log lines
# to stdout (`fly logs --no-tail`, a journalctl over ssh…) and reads
# LV_SINCE=<minutes>. Empty → `post-deploy logs: not configured`, exit 0.
# Lines go through lv-error-signatures.sh; raw log text is never stored or
# filed — only a signature's hash, kind, type, frame, count and first-seen.
#
#   --baseline   before the push: LV_SINCE=60, the signatures production is
#                already throwing (state/error-baseline)
#   --watch      after LVI-076's health check passes: every 60 s for 10 minutes
#                (LV_PDL_POLL, LV_PDL_MINUTES), each signature absent from the
#                baseline and from state/error-signatures files ONE bug:
#                  error: <type> at <frame>   |   error: HTTP <status> <route>
#                agent:post-deploy, High for a 5xx or ≥5 occurrences else
#                Medium, --regresses PLN-NNN when --plans names exactly one plan,
#                else unknown with the release's plans listed. ≥20 occurrences
#                of new signatures in the window opens a deploy-health gate on
#                the first plan, as LVI-076 does. No rollback. --detach runs the
#                watch in a process of its own and returns at once
#   --daily      the daemon's daily tick: LV_SINCE=1440, new signatures filed the
#                same way, deduped by signature against open bugs
#   --status     the last run of each kind
#
# State (untracked): .claude/orchestrator/state/error-signatures
#   <sha1>\t<kind>\t<type>\t<frame>\t<count>\t<first-seen UTC>
#
# Output: POSTDEPLOY_LOGS=not configured | baseline <n> | watching | <n> new, <m> filed
# Exit 0 always, except 2 on bad usage.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lv-orch-lib.sh
source "$SELF_DIR/lv-orch-lib.sh"

mode="${1:-}"; shift 2>/dev/null || true
plans=""; detach=false
while [ $# -gt 0 ]; do
  case "$1" in
    --plans)  plans="${2:-}"; shift 2 ;;
    --detach) detach=true; shift ;;
    *) wf_bad_option "$1" ;;
  esac
done
case "$mode" in --baseline|--watch|--daily|--status) ;; -h|--help) wf_usage; exit 0 ;; *) wf_usage >&2; exit 2 ;; esac

root="$(wf_develop_root)"
cd "$root" || exit 0
SD="$(wf_orch_dir)/state"; mkdir -p "$SD" "$(wf_orch_dir)/logs"
BASE="$SD/error-baseline"; STATE="$SD/error-signatures"; LAST="$SD/error-logs.last"
touch "$STATE"
cmd=$(wf_cfg post_deploy_logs_command "")

if [ "$mode" = --status ]; then
  cat "$LAST" 2>/dev/null || echo "POSTDEPLOY_LOGS=never run"
  exit 0
fi
if [ -z "$cmd" ]; then
  echo "post-deploy logs: not configured"
  echo "POSTDEPLOY_LOGS=not configured"
  exit 0
fi

sigs() {   # sigs <minutes> → signature lines
  LV_SINCE="$1" bash -c "$cmd" 2>/dev/null </dev/null | "$SELF_DIR/lv-error-signatures.sh"
}
known() {  # known <sha1> → in the baseline or state
  grep -q "^$1	" "$BASE" 2>/dev/null || grep -q "^$1	" "$STATE" 2>/dev/null
}
logs_url=$(wf_cfg production_logs_url "")

# file_new <signature lines> <origin> → files a bug per new signature; prints "<new> <filed> <occurrences>"
file_new() {
  local lines="$1" origin="$2" new=0 filed=0 occ=0 h kind typ frame cnt title sev reg np desc
  np=$(printf '%s\n' $plans | grep -c . || true)
  while IFS=$'\t' read -r h kind typ frame cnt; do
    [ -n "$h" ] || continue
    known "$h" && continue
    new=$((new + 1)); occ=$((occ + cnt))
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$h" "$kind" "$typ" "$frame" "$cnt" "$(wf_now)" >> "$STATE"
    # Deduped by signature against open bugs.
    grep -rqsF -- "$h" bugs/open bugs/triaged 2>/dev/null && continue
    case "$kind" in
      http) title="error: HTTP $typ $frame" ;;
      *)    title="error: $typ at $frame" ;;
    esac
    title=$(printf '%s' "$title" | cut -c1-120)
    sev=Medium
    { [ "$kind" = http ] || [ "$cnt" -ge 5 ]; } && sev=High
    if [ "$np" -eq 1 ]; then reg="$plans"; else reg=unknown; fi
    desc="A production error signature not seen before ($origin). Signature $h · kind $kind · type $typ · frame $frame · $cnt occurrence(s) · first seen $(wf_now)."
    [ -n "$plans" ] && [ "$np" -ne 1 ] && desc="$desc The release carried: $plans."
    [ -n "$logs_url" ] && desc="$desc Production logs: $logs_url"
    if LV_UNATTENDED=1 "$SELF_DIR/lv-bug-new.sh" "$title" --severity "$sev" --source agent:post-deploy \
         --regresses "$reg" --description "$desc" ${logs_url:+--links "$logs_url"} >/dev/null 2>&1; then
      filed=$((filed + 1))
      wf_event error-signature "${reg}" "filed: $kind $typ $frame ($cnt)"
    fi
  done <<< "$lines"
  printf '%s %s %s' "$new" "$filed" "$occ"
}

case "$mode" in
  --baseline)
    s=$(sigs 60)
    printf '%s\n' "$s" | grep . > "$BASE" || : > "$BASE"
    n=$(grep -c . "$BASE" || true)
    echo "POSTDEPLOY_LOGS=baseline $n" | tee "$LAST"
    ;;

  --daily)
    read -r new filed _ <<< "$(file_new "$(sigs 1440)" "daily scan of the last 24 hours")"
    echo "POSTDEPLOY_LOGS=daily: $new new, $filed filed" | tee "$LAST"
    wf_event error-signature "—" "daily: $new new signature(s), $filed bug(s) filed"
    ;;

  --watch)
    if $detach; then
      nohup "$0" --watch ${plans:+--plans "$plans"} > "$(wf_orch_dir)/logs/post-deploy-logs.log" 2>&1 < /dev/null &
      echo "POSTDEPLOY_LOGS=watching (${LV_PDL_MINUTES:-10} min, detached, pid $!)"
      exit 0
    fi
    [ -f "$BASE" ] || : > "$BASE"
    poll="${LV_PDL_POLL:-60}"; minutes="${LV_PDL_MINUTES:-10}"
    start=$(date +%s); end=$((start + minutes * 60)); tnew=0; tfiled=0; tocc=0; gated=false
    while :; do
      since=$(( ( $(date +%s) - start ) / 60 + 1 ))
      read -r new filed occ <<< "$(file_new "$(sigs "$since")" "within ${minutes} minutes of a deploy")"
      tnew=$((tnew + new)); tfiled=$((tfiled + filed)); tocc=$((tocc + occ))
      if [ "$tocc" -ge 20 ] && ! $gated && [ -n "$plans" ]; then
        gated=true
        first=$(printf '%s\n' $plans | head -1)
        "$SELF_DIR/lv-gate-open.sh" "$first" deploy-health \
          "Production logs show $tocc occurrence(s) of $tnew new error signature(s) within ${minutes} minutes of the deploy (batch: $plans). Roll back, fix forward, or accept? Bugs were filed per signature." \
          >/dev/null 2>&1 || true
        wf_event deploy-health "$first" "post-deploy logs: $tocc occurrence(s) of $tnew new signature(s)"
      fi
      [ "$(date +%s)" -ge "$end" ] && break
      sleep "$poll"
    done
    echo "POSTDEPLOY_LOGS=$tnew new, $tfiled filed, $tocc occurrence(s)$($gated && echo '; deploy-health gate opened')" | tee "$LAST"
    ;;
esac
exit 0
