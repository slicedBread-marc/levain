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
#   --logs     the logs step alone (below)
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
#   worktrees lv-worktree-reap.sh: finished plans' feature worktrees, 24 hours
#            after their state changed (LVI-075)
#   logs     --logs: .claude/orchestrator/logs and spawns-* older than
#            orchestrator.logRetentionDays (default 14), keeping whatever their
#            age: the newest suite receipt per stage, receipts an open plan's
#            findings or progress cite, logs of items not complete or
#            abandoned, and every pidfile. Nothing else under the orchestrator
#            dir (state, gates, claims) is touched (LVI-078)
#   metrics  lv-quality.sh --roll --if-due: last month's plans/metrics/YYYY-MM.md,
#            written and committed once, on the first run of a new month
#            (a client's LVI-075)
#   outcomes lv-outcome-check.sh: shipped plans' ## Success Signal checks that
#            have come due, recorded as ## Outcome in findings.md; eyes signals
#            onto the post-ship checklist (a client's LVI-081)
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

# prune_logs — the logs step. A client held 2,278 logs, ~1,600 suite logs back
# three months and 119 spawns-* files; ~0.5 GB across projects, and nothing
# was ever removed (a client's LVI-078).
prune_logs() {
  local days orch logs mins f b base label stage id num n=0 bytes=0 \
        done_nums=" " keep_bases=" " newest=" " cited=" " row st p
  orch=$(wf_orch_dir); logs="$orch/logs"
  days=$(wf_cfg orchestrator.logRetentionDays 14)
  case "$days" in ''|*[!0-9]*) days=14 ;; esac
  mins=$((days * 1440))

  # Numbers whose item is finished: a plan complete or abandoned (its brief and
  # bug share the number), or a bug closed with no plan.
  while IFS=$'\x1f' read -r id _ st _; do
    case "$st" in complete|abandoned) done_nums="$done_nums$(printf '%s' "$id" | grep -oE '[0-9]+$' | sed 's/^0*//') " ;; esac
  done < <(wf_registry_rows 2>/dev/null)
  for f in "$(wf_develop_root)"/bugs/closed/*/; do
    [ -d "$f" ] || continue
    num=$(basename "$f" | grep -oE "^($LV_BUG_RE)-[0-9]+" | grep -oE '[0-9]+$' | sed 's/^0*//')
    [ -n "$num" ] && done_nums="$done_nums$num "
  done

  # Receipts an open plan's record cites by name.
  while IFS=$'\x1f' read -r id _ st _; do
    case "$st" in complete|abandoned) continue ;; esac
    for p in "$(wf_develop_root)"/plans/"$id"-*/; do
      [ -d "$p" ] || continue
      for b in $(cat "$p"findings.md "$p"progress.md "$p"test-progress.md 2>/dev/null \
                 | grep -oE 'suite-[A-Za-z0-9._-]+\.log' | sort -u); do
        cited="$cited$b "
      done
    done
  done < <(wf_registry_rows 2>/dev/null)

  # The newest suite receipt of each stage. Stage is the label less the item
  # it ran for: implement-PLN-061 → implement, post-merge-PLN-089-x → post-merge.
  # Newest by the time in the name, which is when the run started; an mtime
  # moves whenever something touches the file.
  for f in $(ls "$logs"/suite-*.log 2>/dev/null \
             | sed -E 's/^(.*-([0-9]{8}-[0-9]{6})(-[0-9]+)?\.log)$/\2 \1/' | sort -r | cut -d' ' -f2-); do
    base=$(basename "$f")
    label=$(printf '%s' "$base" | sed -E 's/^suite-//; s/-[0-9]{8}-[0-9]{6}(-[0-9]+)?\.log$//')
    stage=$(printf '%s' "$label" | sed -E "s/-($LV_WORK_RE)-[0-9].*$//")
    case "$newest" in *" $stage="*) continue ;; esac
    newest="$newest$stage=$base "
    keep_bases="$keep_bases$base "
  done

  # is_live <file name> — does it belong to an item still in flight?
  is_live() {
    local nm="$1" k
    k=$(printf '%s' "$nm" | grep -oE "($LV_WORK_RE)-[0-9]+" | head -1 | grep -oE '[0-9]+$' | sed 's/^0*//')
    [ -n "$k" ] || return 1
    case "$done_nums" in *" $k "*) return 1 ;; esac
    return 0
  }

  while IFS= read -r f; do
    [ -n "$f" ] || continue
    b=$(basename "$f")
    case "$b" in *.pid) continue ;; esac
    # A receipt's siblings (.meta, .status, .status.read, .queued, .results)
    # go or stay with their log.
    base=$(printf '%s' "$b" | sed -E 's/(\.log)\..*$/\1/; s/\.results$/.log/')
    case "$keep_bases$cited" in *" $base "*|"$base "*) continue ;; esac
    is_live "$b" && continue
    bytes=$((bytes + $(du -sk "$f" 2>/dev/null | awk '{print $1 * 1024}')))
    rm -rf "$f" && n=$((n + 1))
  done < <(find "$logs" -mindepth 1 -maxdepth 1 -mmin +"$mins" 2>/dev/null)

  for f in "$orch"/spawns-*; do
    [ -e "$f" ] || continue
    [ -n "$(find "$f" -maxdepth 0 -mmin +"$mins" 2>/dev/null)" ] || continue
    bytes=$((bytes + $(du -sk "$f" 2>/dev/null | awk '{print $1 * 1024}')))
    rm -rf "$f" && n=$((n + 1))
  done

  printf 'logs: removed %s file%s, %s (older than %s days)\n' "$n" "$([ "$n" -eq 1 ] || echo s)" \
    "$(awk -v b="$bytes" 'BEGIN { split("B kB MB GB TB", u, " "); i = 1; while (b >= 1000 && i < 5) { b /= 1000; i++ } printf (i == 1 ? "%d%s" : "%.1f%s"), b, u[i] }')" "$days"
}

run_all() {
  echo "housekeeping $(wf_now)"
  step docker "$SELF_DIR/lv-docker-cleanup.sh" --images
  "$0" --tmp || echo "tmp: exit $?"
  step worktrees "$SELF_DIR/lv-worktree-reap.sh"
  "$0" --logs || echo "logs: exit $?"
  step metrics "$SELF_DIR/lv-quality.sh" --roll --if-due
  step outcomes "$SELF_DIR/lv-outcome-check.sh"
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
  --logs)   prune_logs ;;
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
