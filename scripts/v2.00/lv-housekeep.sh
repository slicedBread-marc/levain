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
#   --tmp      the tmp step alone (below)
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
#   tmp      --tmp: run litter in $TMPDIR and /tmp older than two days — lv-run-*,
#            lv-*, wf-* and dotnet-diagnostic-* entries the user owns. Never a
#            symlink, never one whose contents changed in the last two days, and
#            never lv-apps-* (the harness's record of apps it is running).
#            LV_TMP_SWEEP_DIRS replaces the two directories (LVI-077)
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

# sweep_tmp — the tmp step. Age is the newest thing inside an entry, not the
# entry's own mtime: a dir created three days ago and written to an hour ago
# is in use.
sweep_tmp() {
  local d e n=0 bytes=0 b dirs seen=""
  dirs="${LV_TMP_SWEEP_DIRS:-${TMPDIR:-/tmp} /tmp}"
  for d in $dirs; do
    d=$(cd "$d" 2>/dev/null && pwd -P) || continue
    case " $seen " in *" $d "*) continue ;; esac
    seen="$seen $d"
    while IFS= read -r e; do
      [ -n "$e" ] || continue
      [ -n "$(find "$e" -mmin -2880 -print -quit 2>/dev/null)" ] && continue
      b=$(du -sk "$e" 2>/dev/null | awk '{print $1 * 1024}')
      if rm -rf "$e" 2>/dev/null; then
        n=$((n + 1)); bytes=$((bytes + ${b:-0}))
      fi
    done < <(find "$d" -mindepth 1 -maxdepth 1 ! -type l -user "$(id -u)" \
               \( -name 'lv-*' -o -name 'wf-*' -o -name 'dotnet-diagnostic-*' \) \
               ! -name 'lv-apps-*' -mmin +2880 2>/dev/null)
  done
  printf 'removed %s entr%s, %s\n' "$n" "$([ "$n" -eq 1 ] && echo y || echo ies)" \
    "$(awk -v b="$bytes" 'BEGIN { split("B kB MB GB TB", u, " "); i = 1; while (b >= 1000 && i < 5) { b /= 1000; i++ } printf (i == 1 ? "%d%s" : "%.1f%s"), b, u[i] }')"
}

run_all() {
  echo "housekeeping $(wf_now)"
  step docker "$SELF_DIR/lv-docker-cleanup.sh" --images
  "$0" --tmp || echo "tmp: exit $?"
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
  --tmp)    sweep_tmp | sed 's/^/tmp: /' ;;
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
