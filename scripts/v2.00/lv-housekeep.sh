#!/usr/bin/env bash
# lv-housekeep.sh [--tick | --run | --due | --status]
#
# The daily tick: once a day, give back the disk the pipeline leaves behind.
#
#   --tick     the daemon's call, after every sweep: when a day has passed
#              since the last run (or there has never been one), start --run
#              in a process of its own and return at once. Never blocks a sweep
#   --run      every step now, in order; one line each. A step that fails is
#              said and the rest still run
#   --due      exit 0 when a --tick would start a run now, 1 otherwise
#   --status   when it last ran, and what it said
#
# WHY THIS EXISTS (a client's efficiency batch, LVI-076 onward)
#
# Nothing removed what plans, suites and test runs leave behind, and an
# operator's system disk filled: 22.5 GB of plan images and 20.2 GB of build
# cache in Docker. Each step below is one cleanup that is also run at the
# moment its owner finishes (a deploy, a ship); this is the sweep that catches
# what those missed.
#
# Steps:
#   docker   lv-docker-cleanup.sh --images  (LVI-076)
#
# LV_HOUSEKEEP=0 turns the tick off (tests set it, so a stubbed pipeline never
# prunes the real machine). State: .claude/orchestrator/housekeeping/ — last
# (epoch of the last start) and last.log (what the last run printed).

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lv-orch-lib.sh
source "$SELF_DIR/lv-orch-lib.sh"

mode="${1:---run}"
ST="$(wf_orch_dir)/housekeeping"
mkdir -p "$ST"
DAY=$((24 * 3600))

due() {
  local last
  last=$(cat "$ST/last" 2>/dev/null || echo 0)
  case "$last" in ''|*[!0-9]*) last=0 ;; esac
  [ $(( $(date +%s) - last )) -ge "${LV_HOUSEKEEP_EVERY:-$DAY}" ]
}

# step <name> <command…> — run one cleanup, prefixing what it prints.
step() {
  local name="$1" out rc
  shift
  out=$("$@" 2>&1); rc=$?
  [ -n "$out" ] && printf '%s\n' "$out" | sed "s/^/$name: /"
  [ "$rc" -eq 0 ] || echo "$name: exit $rc"
  return 0
}

run_all() {
  echo "housekeeping $(wf_now)"
  step docker "$SELF_DIR/lv-docker-cleanup.sh" --images
}

case "$mode" in
  --tick)
    [ "${LV_HOUSEKEEP:-1}" = "0" ] && exit 0
    due || exit 0
    date +%s > "$ST/last"
    nohup "$0" --run > "$ST/last.log" 2>&1 < /dev/null &
    wf_event housekeeping "—" "daily housekeeping started (pid $!)"
    exit 0 ;;
  --run)    run_all ;;
  --due)    due; exit $? ;;
  --status)
    if [ -f "$ST/last" ]; then
      echo "LAST=$(date -u -r "$(cat "$ST/last")" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d "@$(cat "$ST/last")" +%Y-%m-%dT%H:%M:%SZ)"
      [ -f "$ST/last.log" ] && sed 's/^/  /' "$ST/last.log"
    else
      echo "LAST=never"
    fi ;;
  -h|--help) sed -n '2,/^$/p' "$0" ;;
  *) echo "lv-housekeep.sh: unknown option '$mode'" >&2; exit 2 ;;
esac
exit 0
