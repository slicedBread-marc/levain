#!/usr/bin/env bash
# lv-security-daily.sh --tick | --now | --due | --status
#
# The daily security scan of what is in production (a client's LVI-079). An
# advisory published after a plan shipped is found by nothing: verify scans a
# plan's diff, release and deploy scan the tree once. This runs
# `lv-security-scan.sh --tree` on `main` once a day and files what is new.
#
#   --tick     the daemon's call, every sweep: runs when due, detached
#   --now      run now, in the foreground, due or not
#   --due      exit 0 (printing why) when a run is due, 1 when not
#   --status   DAILY_SCAN_LAST=<UTC or never> DAILY_SCAN_AGE_DAYS=<n|-> DAILY_SCAN_RESULT=…
#
# Due: the local hour is at or past `security.scanHour` (default 06) and no
# run started today (local date). One run a day; a failed one is not retried
# before tomorrow.
#
# The scan runs in a detached worktree of `main` under .claude/orchestrator/
# security/main (never the develop checkout). For each high or critical
# dependency finding — the scan already drops allowlisted advisories — with
# no bug in bugs/open or bugs/triaged naming the same advisory id, it files
#   security: <package> <advisory>
# via lv-bug-new.sh --severity High --source agent:security-scan
# --regresses pre-existing, and logs a `security-daily` event either way.
# Projects without the daemon see the last scan's age in /lv-tray.
# The same run reads the last 24 hours of production logs
# (lv-post-deploy-logs.sh --daily, a client's LVI-083).
#
# Exit 0 · 1 --due: not due · 2 usage.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lv-orch-lib.sh
source "$SELF_DIR/lv-orch-lib.sh"

mode="${1:-}"
case "$mode" in
  --tick|--now|--due|--status) ;;
  -h|--help) wf_usage; exit 0 ;;
  *) wf_usage >&2; exit 2 ;;
esac

ROOT="$(wf_develop_root)"
ORCH="$(wf_orch_dir)"
SD="$ORCH/security"; mkdir -p "$SD" "$ORCH/logs"
STATE="$SD/daily.state"     # <local date>\t<UTC started>\t<result>
today="${LV_DAILY_TODAY:-$(date +%Y-%m-%d)}"
hour="${LV_DAILY_HOUR:-$(date +%H)}"

due() {
  local want last
  want=$(wf_cfg security.scanHour 06); want=$((10#${want:-6})); hour=$((10#$hour))
  last=$(cut -f1 "$STATE" 2>/dev/null | head -1)
  [ "$last" = "$today" ] && return 1
  [ "$hour" -ge "$want" ] || return 1
  git -C "$ROOT" rev-parse --verify -q refs/heads/main >/dev/null || return 1
  echo "daily scan of main (scanHour $want)"
}

run() {
  local main wt out rc findings filed=0 known=0 result line sev pkg adv
  main=$(git -C "$ROOT" rev-parse refs/heads/main)
  printf '%s\t%s\trunning\n' "$today" "$(wf_now)" > "$STATE"
  wt="$SD/main"
  if [ -d "$wt" ] && git -C "$wt" rev-parse --git-dir >/dev/null 2>&1; then
    git -C "$wt" checkout -q --detach "$main" 2>/dev/null && git -C "$wt" reset -q --hard && git -C "$wt" clean -fdq
  else
    rm -rf "$wt"; git -C "$ROOT" worktree add -q --force --detach "$wt" "$main" 2>/dev/null
  fi || { printf '%s\t%s\terror (no worktree of main)\n' "$today" "$(wf_now)" > "$STATE"
          wf_event security-daily "—" "no worktree of main"; return 0; }
  out=$(cd "$wt" && "$SELF_DIR/lv-security-scan.sh" --tree --no-reuse 2>&1); rc=$?
  result=$(printf '%s\n' "$out" | sed -n 's/^SECSCAN_RESULT=//p' | tail -1)
  findings=$(printf '%s\n' "$out" | sed -n 's/^SECSCAN_FINDINGS=//p' | tail -1)
  if [ -n "$findings" ] && [ -f "$findings" ]; then
    while IFS=$'\t' read -r kind sev pkg adv _; do
      [ "$kind" = audit ] || continue
      case "$sev" in critical|high) ;; *) continue ;; esac
      [ -n "$adv" ] || continue
      if grep -rqsF -- "$adv" "$ROOT/bugs/open" "$ROOT/bugs/triaged" 2>/dev/null; then
        known=$((known + 1)); continue
      fi
      if line=$(cd "$ROOT" && LV_UNATTENDED=1 "$SELF_DIR/lv-bug-new.sh" "security: $pkg $adv" \
                 --severity High --source agent:security-scan --regresses pre-existing \
                 --description "The daily scan of main ($( printf '%s' "$main" | cut -c1-9)) reports $pkg affected by $adv ($sev). It is not on the allowlist and no open bug names it." \
                 --links "$adv" 2>>"$ORCH/logs/security-daily.log"); then
        filed=$((filed + 1))
        wf_event security-daily "$(printf '%s\n' "$line" | sed -n "s/^BUG_ID='\(.*\)'$/\1/p")" "filed: $pkg $adv ($sev)"
      fi
    done < "$findings"
  fi
  printf '%s\t%s\t%s\n' "$today" "$(wf_now)" "${result:-error (exit $rc)}" > "$STATE"
  wf_event security-daily "${main:0:9}" "main scanned: ${result:-error (exit $rc)}; $filed filed, $known already open"
  # The same tick reads a day of production logs (a client's LVI-083).
  "$SELF_DIR/lv-post-deploy-logs.sh" --daily 2>&1 | grep '^POSTDEPLOY_LOGS=' || true
  # And, once a month, outdated dependencies and runtimes on main (a client's LVI-086).
  if LV_DEPS_TODAY="$today" "$SELF_DIR/lv-deps-outdated.sh" --due >/dev/null 2>&1; then
    (cd "$ROOT" && LV_DEPS_TODAY="$today" "$SELF_DIR/lv-deps-outdated.sh" --tree "$wt" 2>>"$ORCH/logs/security-daily.log") | grep '^DEPS_OUTDATED=' || true
  fi
  echo "daily scan of main ${main:0:9}: ${result:-error (exit $rc)} — $filed bug(s) filed, $known already open"
}

case "$mode" in
  --due) due || exit 1 ;;
  --now) run ;;
  --tick)
    why=$(due) || exit 0
    lock="$SD/daily.lock"
    mkdir "$lock" 2>/dev/null || exit 0
    # Claimed for today before the fork, so a second sweep never starts a twin.
    printf '%s\t%s\tstarting\n' "$today" "$(wf_now)" > "$STATE"
    ( trap 'rmdir "$lock" 2>/dev/null' EXIT; run >> "$ORCH/logs/security-daily.log" 2>&1 ) </dev/null >/dev/null 2>&1 &
    echo "$(wf_now)  security scan started ($why)"
    ;;
  --status)
    if [ -f "$STATE" ]; then
      at=$(cut -f2 "$STATE"); res=$(cut -f3 "$STATE")
      then_s=$(date -u -j -f '%Y-%m-%dT%H:%M:%SZ' "$at" +%s 2>/dev/null || date -u -d "$at" +%s 2>/dev/null || echo "")
      age="-"; [ -n "$then_s" ] && age=$(( ( $(date +%s) - then_s ) / 86400 ))
      printf 'DAILY_SCAN_LAST=%s\nDAILY_SCAN_AGE_DAYS=%s\nDAILY_SCAN_RESULT=%s\n' "$at" "$age" "$res"
    else
      printf 'DAILY_SCAN_LAST=never\nDAILY_SCAN_AGE_DAYS=-\nDAILY_SCAN_RESULT=\n'
    fi
    ;;
esac
exit 0
