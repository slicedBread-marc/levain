#!/usr/bin/env bash
# lv-surge.sh [--for <N>h|<N>m] [--by <who>] [--reason <text>]
# lv-surge.sh --off
# lv-surge.sh --show
# lv-surge.sh --filed <batch-key>
#
# A time-boxed surge for THIS project (the coordinator's LVI-080): while it is
# in force every role's orchestrator.max_concurrent and
# projectProfile.selfAnswerMaxPerDay are doubled (spec 1→2, implement 2→4,
# self-answers 3→6), so a burst of filings drains in hours instead of one spec
# at a time. It lapses by itself. The daemon reads it on every sweep, so
# starting one needs no restart and its end needs nobody.
#
# NOT relaxed, ever: circuit breakers (stuck, spec-stuck), floor gates, the
# permission baseline, promotion gates, the release/deploy singletons and the
# hourly spawn budget. The self-answer cap is a loop detector, so it is raised,
# not removed — a real loop still parks, at six instead of three.
#
#   (no mode)      start a surge for 24h, or extend the one in force. Never
#                  shortens one: the later end wins.
#   --for <D>      how long: 36h, 90m, or bare hours. Hard maximum 72h — more
#                  is refused (exit 2), not clamped, so the caller hears it.
#   --off          end it now.
#   --show         SURGE=on|off, SURGE_UNTIL=<epoch>, SURGE_BY, SURGE_REASON
#                  (eval-safe), plus a sentence on stderr. Exit 0 on, 1 off.
#   --filed <key>  record one filing that arrived as part of batch <key> (an
#                  intake group's slug, else its --source). The fifth from the
#                  same batch within an hour starts a 12h surge, unless a
#                  longer one is already in force, or the machine's 5-minute
#                  load is past twice its cores. Called by lv-bug-new.sh,
#                  which is the one path every filing takes (lv-dep-notify,
#                  /lv-bug, a sweep). Prints nothing on stdout.
#
# Portfolio-wide (`--all`) and by project name: lv-rack.sh --surge <name|all>,
# which runs this script in each project, and the board's `u` key.
#
# State lives in .claude/orchestrator/surge (see wf_surge_until in
# lv-orch-lib.sh). Every start and end is an events.log line.
#
# Exit: 0 done (--show: on), 1 --show: off, 2 usage.

set -euo pipefail

# shellcheck source=lv-orch-lib.sh
source "$(dirname "$0")/lv-orch-lib.sh"

mode=start
dur=""
by=""
reason=""
key=""

while [ $# -gt 0 ]; do
  case "$1" in
    --for)    dur="${2:?--for needs a duration, e.g. 24h}"; shift 2 ;;
    --by)     by="${2:?--by needs a name}"; shift 2 ;;
    --reason) reason="${2:?--reason needs text}"; shift 2 ;;
    --off)    mode=off; shift ;;
    --show)   mode=show; shift ;;
    --filed)  mode=filed; key="${2:?--filed needs a batch key}"; shift 2 ;;
    -h|--help) sed -n '2,40p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "lv-surge: unknown argument '$1'" >&2; exit 2 ;;
  esac
done

now="${LV_SURGE_NOW:-$(date +%s)}"
file=$(wf_surge_file)
one_line() { printf '%s' "$1" | tr '\t\n' '  '; }

# machine_overloaded — is the 5-minute load past twice the cores? Doubling the
# workers then only slows the ones already running (the coordinator's LVI-111:
# six filings started a surge on a 12-core Mac at load 44). Unknown is no.
# LV_SURGE_LOAD5 stands in for the reading in tests.
machine_overloaded() {
  local load cores
  load="${LV_SURGE_LOAD5:-$(LC_ALL=C uptime 2>/dev/null | sed -E 's/.*load averages?: *//' | tr -d ',' | awk '{print $2}')}"
  cores=$(getconf _NPROCESSORS_ONLN 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 0)
  awk -v l="${load:-0}" -v c="$cores" 'BEGIN { exit !(c > 0 && l + 0 > 2 * c) }'
}

# write_surge <until> <by> <reason> — temp-and-rename: the daemon reads this
# file every sweep and must never see half of it.
write_surge() {
  local tmp
  tmp=$(mktemp "$file.XXXXXX")
  printf '%s\t%s\t%s\t%s\n' "$1" "$now" "$(one_line "$2")" "$(one_line "$3")" > "$tmp"
  mv -f "$tmp" "$file"
}

# start_surge <seconds> <by> <reason> — the later end wins.
start_surge() {
  local secs="$1" who="$2" why="$3" want cur
  want=$((now + secs))
  if cur=$(wf_surge_until) && [ "$cur" -ge "$want" ]; then
    echo "lv-surge: a surge is already in force until $(wf_show_time "$cur") — left as it is (a surge is never shortened by starting another)" >&2
    return 0
  fi
  write_surge "$want" "$who" "$why"
  wf_event surge-start "-" "until $(wf_show_time "$want") by $who${why:+ — $why}"
  echo "lv-surge: surge on until $(wf_show_time "$want") — max_concurrent and selfAnswerMaxPerDay doubled; breakers, floors and promotion gates unchanged" >&2
}

case "$mode" in
  start)
    secs=$((LV_SURGE_DEFAULT_HOURS * 3600))
    if [ -n "$dur" ]; then
      case "$dur" in
        *h) n="${dur%h}"; mult=3600 ;;
        *m) n="${dur%m}"; mult=60 ;;
        *)  n="$dur"; mult=3600 ;;
      esac
      if ! [[ "$n" =~ ^[0-9]+$ ]] || [ "$n" -eq 0 ]; then
        echo "lv-surge: --for '$dur' is not a duration — use e.g. 24h or 90m" >&2; exit 2
      fi
      secs=$((n * mult))
      if [ "$secs" -gt $((LV_SURGE_MAX_HOURS * 3600)) ]; then
        echo "lv-surge: --for '$dur' is past the ${LV_SURGE_MAX_HOURS}h maximum — a surge must lapse by itself; start a new one when this one ends" >&2
        exit 2
      fi
    fi
    start_surge "$secs" "${by:-$(git config user.name 2>/dev/null || whoami)}" "$reason"
    ;;

  off)
    if [ -f "$file" ]; then
      rm -f "$file"
      wf_event surge-end "-" "ended by ${by:-$(git config user.name 2>/dev/null || whoami)}"
      echo "lv-surge: surge ended — limits back to levain.yml" >&2
    else
      echo "lv-surge: no surge in force" >&2
    fi
    ;;

  show)
    if u=$(wf_surge_until); then
      IFS=$'\t' read -r _ _ s_by s_reason < "$file" || true
      printf "SURGE=on\nSURGE_UNTIL='%s'\nSURGE_BY='%s'\nSURGE_REASON='%s'\n" \
        "$u" "$(printf '%s' "${s_by:-}" | sed "s/'/'\\\\''/g")" "$(printf '%s' "${s_reason:-}" | sed "s/'/'\\\\''/g")"
      echo "surge until $(wf_show_time "$u") (×$LV_SURGE_FACTOR max_concurrent and selfAnswerMaxPerDay)" >&2
      exit 0
    fi
    printf "SURGE=off\nSURGE_UNTIL=''\nSURGE_BY=''\nSURGE_REASON=''\n"
    exit 1
    ;;

  filed)
    # Best-effort by contract: a filing never fails because its surge
    # bookkeeping did.
    ledger="$(wf_orch_dir)/surge-filings"
    key=$(one_line "$key")
    tmp=$(mktemp "$ledger.XXXXXX") || exit 0
    {
      [ -f "$ledger" ] && awk -F'\t' -v cut=$((now - 3600)) '$1 ~ /^[0-9]+$/ && $1 > cut' "$ledger"
      printf '%s\t%s\n' "$now" "$key"
    } > "$tmp" 2>/dev/null || true
    mv -f "$tmp" "$ledger" 2>/dev/null || { rm -f "$tmp"; exit 0; }
    n=$(awk -F'\t' -v k="$key" '$2 == k' "$ledger" | wc -l | tr -d ' ')
    cur=$(wf_surge_until) || cur=0
    if [ "$n" -ge "$LV_SURGE_AUTO_FILINGS" ] && [ "$cur" -lt $((now + LV_SURGE_AUTO_HOURS * 3600)) ]; then
      if machine_overloaded; then
        wf_event surge-skip "-" "$n filings from batch '$key', but the machine is overloaded" || true
        echo "lv-surge: no automatic surge — the machine's load is past twice its cores; lv-surge.sh starts one by hand" >&2
      else
        start_surge $((LV_SURGE_AUTO_HOURS * 3600)) "auto" \
          "$n filings from batch '$key' within an hour" || true
      fi
    fi
    exit 0
    ;;
esac
exit 0
