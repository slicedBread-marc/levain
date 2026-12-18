#!/usr/bin/env bash
# lv-regress.sh [--no-reuse] | --status | --due | --tick | --gate
#
# One full regression suite on the release tip: build_command, then
# test_command, whole and unfiltered, through lv-suite-run.sh.
#
#   (no flag)    on demand: start it now, in the background. If another suite
#                is running, leave a request the daemon starts once none is.
#                Works under testMode: strict too.
#   --no-reuse   on demand, and never accept an earlier passing receipt
#   --status     what is known about the release tip, as KEY=value lines
#   --due        would the daemon start one now, and why. Changes nothing.
#   --tick       the daemon's call, once per sweep: start one if it is due and
#                no other suite is running
#   --gate       may a deploy go ahead? Exit 1, saying why, while a red run
#                blocks it
#
# With `regression.headlessReplay: true` each run then replays the saved
# headless checks of every complete plan on the same tip, report only (a
# client's LVI-066): --status adds REGRESS_HEADLESS_FAIL ("headless regression
# PLN-NNN #N; …") and REGRESS_HEADLESS_STALE, and --gate ignores both.
#
# With `security.baseline: [SEC-…]` the same app also answers the listed
# security-catalogue checks (lv-security-catalogue.sh --baseline, a client's
# LVI-078), report only too: --status adds REGRESS_SECURITY_FAIL ("security
# baseline SEC-… ; …") and REGRESS_SECURITY_STALE (not configured, no answer).
#
# WHY THIS EXISTS (the coordinator's LVI-074, phase 3)
#
# Under testMode: relaxed no plan runs the full suite: a pilot client ran it
# three or four times per plan at 17-20 minutes each, overlapping. This is
# where that coverage goes instead, once a day rather than once per stage.
#
# WHEN IT IS DUE (relaxed only; levain.yml `regression:`)
#
#   requested    somebody ran this script while another suite was running
#   nightly      `at` (default 02:00, in display.timezone) has passed and
#                release has moved since the last green run. A slot missed
#                because the daemon was off, the host was asleep or a suite was
#                running is taken late; a slot with nothing to test is spent
#   overdue      release has moved and the last green run is older than
#                `maxAge` (default 24h), or there has never been one
#
# A tip that already went red is never re-run by the daemon: the answer is
# known until something lands on release. A run that ended with no verdict
# (inconclusive, killed, could not start) is tried again at the next nightly
# slot. Run this script by hand to ask again sooner.
#
# WHAT A RED RUN DOES (relaxed only; `regression.onRed`)
#
#   block-deploy (default)  no deploy until a run is green. A new commit on
#                release does not lift it, only a green run does:
#                lv-list-deploy.sh stops offering DEPLOY and /lv-deploy stops
#                at its step 2c
#   file-only    deploys carry on
#
# Both file a High bug naming the failing tests and the commits since the last
# green run. A test already named by a bug still being worked is not filed
# twice. A red tip run again by hand always runs for real: an older pass of the
# same tree must not talk it green.
#
# A red with a declared prerequisite down (lv-preflight.sh) is no verdict, and
# the suite is not started while one is.
#
# WHERE IT RUNS
#
# release-branches/regress, a worktree only this script uses, detached at
# origin/release. Not release-branches/release: /lv-release merges in there,
# and a twenty-minute suite must not have its tree moved underneath it. The
# receipt is keyed on the tree, so a later run of the same suite on the same
# tree reuses it, and this run reuses theirs.
#
# "No other suite" means no live lv-suite-run.sh in THIS project. One that
# starts after the regression did is not held back.
#
# State: .claude/orchestrator/regression/ — green, last, slot, requested, lock,
# and since the last green run: red (what blocks), filed (bug TAB test).
#
# Exit: on demand 0 started or already running, 3 queued, 2 cannot run.
#   --status 0 the release tip is green, 1 red, 2 no verdict for it.
#   --due 0 due, 1 not. --tick always 0. --gate 0 deploy, 1 blocked.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lv-orch-lib.sh
source "$SELF_DIR/lv-orch-lib.sh"

mode="start"
reuse="--reuse"
while [ $# -gt 0 ]; do
  case "$1" in
    --no-reuse) reuse="--no-reuse"; shift ;;
    --reuse)    shift ;;   # the default; what `start` hands the child
    --status)   mode="status"; shift ;;
    --due)      mode="due"; shift ;;
    --tick)     mode="tick"; shift ;;
    --gate)     mode="gate"; shift ;;
    --run-child) mode="child"; why="${2:?--run-child requires a reason}"; shift 2 ;;   # internal
    -h|--help)  sed -n '2,/^set -uo/p' "$0" | sed -n 's/^# \{0,1\}//p'; exit 0 ;;
    *) echo "lv-regress.sh: unknown option '$1'" >&2; exit 2 ;;
  esac
done

ROOT="$(wf_develop_root)"
ORCH="$(wf_orch_dir)"
ST="$ORCH/regression"
LOCK="$ST/lock"
WT="$ROOT/release-branches/regress"
mkdir -p "$ST"

now() { printf '%s' "${LV_REGRESS_NOW:-$(date +%s)}"; }   # the seam is for tests

# deploy-approval is the gate scoped to the release tip, so its tip is ours:
# origin/release, or the local branch in a project with no remote.
tip_now() { wf_promote_tip deploy-approval; }

# green: <tip> TAB <epoch> TAB <log>      last: <tip> TAB <result> TAB <epoch> TAB <log>
# No field is ever empty, so a tab-separated read cannot shift.
load_state() {
  G_TIP="" G_AT=0 G_LOG="" L_TIP="" L_RESULT="" L_AT=0 L_LOG=""
  [ -f "$ST/green" ] && IFS=$'\t' read -r G_TIP G_AT G_LOG < "$ST/green"
  [ -f "$ST/last" ] && IFS=$'\t' read -r L_TIP L_RESULT L_AT L_LOG < "$ST/last"
  return 0
}
put() { local f="$ST/$1"; shift; (IFS=$'\t'; printf '%s\n' "$*") > "$f.tmp.$$" && mv -f "$f.tmp.$$" "$f"; }

# alive <pid> <script> — that pid is running that script, not a recycled pid.
alive() {
  [ -n "$1" ] && kill -0 "$1" 2>/dev/null || return 1
  case "$(ps -ww -o command= -p "$1" 2>/dev/null)" in *"$2"*) return 0 ;; esac
  return 1
}
regress_running() { alive "$(wf_read1 "$LOCK/pid")" lv-regress.sh; }

# other_suite → the label of a live suite run in this project, exit 1 if none.
# A run with a .meta and no .status has not finished; its SUITE_PID says
# whether it is still going or was killed.
other_suite() {
  local meta log pid
  for meta in "$ORCH/logs"/suite-*.log.meta; do
    [ -f "$meta" ] || continue
    log="${meta%.meta}"
    [ -f "$log.status" ] && continue
    pid=$(sed -n 's/^SUITE_PID=//p' "$meta" | head -1)
    alive "$pid" lv-suite-run.sh || continue
    sed -n 's/^SUITE_LABEL=//p' "$meta" | head -1
    return 0
  done
  return 1
}

max_age_secs() {
  local v n; v=$(wf_cfg regression.maxAge 24h); n="${v%[mhd]}"
  case "$n" in ''|*[!0-9]*) v=24h; n=24 ;; esac
  case "$v" in
    *m) echo $((10#$n * 60)) ;;
    *d) echo $((10#$n * 86400)) ;;
    *)  echo $((10#$n * 3600)) ;;
  esac
}

# blocked → why no deploy may go ahead, exit 1 when one may.
blocked() {
  local tip log bug
  [ -f "$ST/red" ] && [ "$(wf_test_mode)" = "relaxed" ] || return 1
  [ "$(wf_cfg regression.onRed block-deploy)" != "file-only" ] || return 1
  IFS=$'\t' read -r tip _ log bug < "$ST/red"
  echo "the full regression went red on release ${tip:0:9} (${bug:-no bug filed}; log $log) and has not been green since"
}

# failing_tests <log> → one name per line: xUnit, VSTest, MTP, pytest.
failing_tests() {
  sed -nE \
    -e 's/^(\[xUnit[^]]*\])?[[:space:]]*([^[:space:]].*) \[FAIL\].*$/\2/p' \
    -e 's/^[[:space:]]+Failed ([A-Za-z_].*) \[[^]]*\][[:space:]]*$/\1/p' \
    -e 's/^failed ([A-Za-z_].*) \([0-9][^)]*\)[[:space:]]*$/\1/p' \
    -e 's/^FAILED ([^[:space:]]+).*$/\1/p' "$1" 2>/dev/null | sort -u
}

# bugs_in_work → the bugs filed since the last green run that still have a fix
# coming: open, or triaged to a plan that has not finished.
bugs_in_work() {
  local b loc plan
  [ -f "$ST/filed" ] || return 0
  cut -f1 "$ST/filed" | sort -u | while IFS= read -r b; do
    loc=$(wf_bug_md "$b")
    case "${loc%%$'\t'*}" in
      open) echo "$b" ;;
      triaged)
        plan=$(wf_bug_field "${loc#*$'\t'}" Plan | grep -oE "^($LV_PLN_RE)-[0-9]+")
        case "$(wf_state_of "${plan:-$b}")" in complete|abandoned) ;; *) echo "$b" ;; esac ;;
    esac
  done
}

# file_bug <tip> <log> <result> <bugs in work when the run started> → the bug
# that covers this red, filing one for every failing test none of those names.
file_bug() {
  local tip="$1" log="$2" result="$3" work="$4" names new="" t b n first range BUG_ID="" out
  names=$(failing_tests "$log")
  [ -n "$names" ] || names="$result"     # a build failure names no test
  while IFS= read -r t; do
    for b in $work; do
      grep -qxF -- "$b"$'\t'"$t" "$ST/filed" && { BUG_ID="$b"; continue 2; }
    done
    new+="$t"$'\n'
  done <<< "$names"
  [ -n "$new" ] || { echo "$BUG_ID"; return 0; }

  n=$(printf '%s' "$new" | grep -c .)
  first="${new%%$'\n'*}"; [ "$n" -gt 1 ] && first="$first and $((n - 1)) more"
  if [ -n "$G_TIP" ] && git -C "$ROOT" cat-file -e "$G_TIP" 2>/dev/null; then
    range="${G_TIP:0:9}..${tip:0:9} ($(git -C "$ROOT" rev-list --count "$G_TIP..$tip") commits since the last green run):
$(git -C "$ROOT" log --format='- %h %s' -n 40 "$G_TIP..$tip")"
  else
    range="No green run is on record, so the range is everything up to ${tip:0:9}."
  fi
  out=$(LV_UNATTENDED=1 "$SELF_DIR/lv-bug-new.sh" "Regression red on release ${tip:0:9}: $first" \
    --slug "regression-red-${tip:0:9}" --severity High --source agent:lv-regress \
    --description "The full regression suite failed on release ${tip:0:9}: $result. No plan ran these tests whole (testMode: relaxed), so the likely cause is one of the commits below, or two of them together." \
    --steps "Run the failing tests on origin/release. Full output: $log" \
    --expected "The full suite passes on the release tip." \
    --actual "$n failing:
$(printf '%s' "$new" | head -50 | sed 's/^/- /')" \
    --notes "$range

Under regression.onRed: block-deploy, deploys wait for a green run. If this does not reproduce, run lv-regress.sh: it runs the red tip again, and green lifts the block.") || return 1
  BUG_ID=$(printf '%s\n' "$out" | sed -n "s/^BUG_ID='\(.*\)'\$/\1/p")
  [ -n "$BUG_ID" ] || return 1
  printf '%s' "$new" | while IFS= read -r t; do printf '%s\t%s\n' "$BUG_ID" "$t"; done >> "$ST/filed"
  echo "$BUG_ID"
}

# slot_now → the epoch of the most recent `at`, today's or yesterday's.
slot_now() {
  local at z
  at=$(wf_cfg regression.at 02:00)
  [[ "$at" =~ ^([01]?[0-9]|2[0-3]):[0-5][0-9]$ ]] || at="02:00"
  z=$(wf_tz)
  ( [ -z "$z" ] || export TZ="$z"
    n=$(now)
    at_on() {   # at_on <YYYY-MM-DD>
      date -j -f '%Y-%m-%d %H:%M:%S' "$1 $at:00" +%s 2>/dev/null || date -d "$1 $at:00" +%s
    }
    today=$(date -r "$n" +%Y-%m-%d 2>/dev/null || date -d "@$n" +%Y-%m-%d)
    s=$(at_on "$today")
    if [ "$s" -gt "$n" ]; then
      prev=$(date -j -v-1d -f '%Y-%m-%d' "$today" +%Y-%m-%d 2>/dev/null || date -d "$today -1 day" +%Y-%m-%d)
      s=$(at_on "$prev")
    fi
    printf '%s' "$s" )
}

# due_reason → why one is due, exit 1 when it is not. Reads only.
due_reason() {
  local tip
  [ -f "$ST/requested" ] && { echo "requested"; return 0; }
  # A declared staging needs it too, whatever the test mode: its promotion to
  # main waits on a green run of the exact release tip (the coordinator's
  # LVI-076, lv-staging-promote.sh).
  { [ "$(wf_test_mode)" = "relaxed" ] || wf_staging_declared; } || return 1
  tip=$(tip_now) || return 1
  load_state
  [ "$tip" != "$G_TIP" ] || return 1
  [ "$tip:red" != "$L_TIP:$L_RESULT" ] || return 1
  if [ "$(wf_read1 "$ST/slot" 0)" -lt "$(slot_now)" ]; then
    echo "nightly"; return 0
  fi
  # Tried at this tip and no verdict: the next slot's, not the next tick's.
  [ "$tip" != "$L_TIP" ] || return 1
  if [ -z "$G_TIP" ]; then echo "overdue: no green run yet"; return 0; fi
  [ $(( $(now) - G_AT )) -gt "$(max_age_secs)" ] || return 1
  echo "overdue: last green run $(wf_human_age $(( $(now) - G_AT ))) ago"
}

# start <reason> — hand the run to a process that outlives this one.
start() {
  local launcher=(nohup)
  command -v setsid >/dev/null 2>&1 && launcher=(setsid nohup)
  "${launcher[@]}" "$SELF_DIR/lv-regress.sh" --run-child "$1" "$reuse" \
    > "$ORCH/logs/regress.log" 2>&1 < /dev/null &
}

# give_up <what> — the run could not start. Recorded, so it is not retried on
# every sweep.
give_up() {
  put last "${tip:-none}" error "$(now)" "$ORCH/logs/regress.log"
  wf_event regression "${tip:0:9}" "could not run: $1"
  echo "lv-regress: $1" >&2
  exit 2
}

# The worktree, detached at $1. `reset` and `clean` below destroy whatever is
# in it, so it must be exactly the one this script made: a plain directory at
# that path would resolve to the develop checkout around it.
prepare_tree() {
  if [ -e "$WT" ]; then
    [ "$(git -C "$WT" rev-parse --show-toplevel 2>/dev/null)" = "$(cd "$WT" && pwd -P)" ] \
      || { echo "$WT exists and is not a worktree" >&2; return 1; }
    [ -z "$(git -C "$WT" branch --show-current)" ] \
      || { echo "$WT is on a branch, not detached; somebody is using it" >&2; return 1; }
    git -C "$WT" reset -q --hard && git -C "$WT" clean -fdq && git -C "$WT" checkout -q --detach "$1" || return 1
  else
    mkdir -p "$(dirname "$WT")"
    git -C "$ROOT" worktree add -q --force --detach "$WT" "$1" || return 1
  fi
  "$SELF_DIR/lv-worktree-harness.sh" "$WT" || true
}

# headless_replay — the saved headless checks of every complete plan whose
# verdict was PASS, replayed on the release tip (a client's LVI-066). Opt-in,
# `regression.headlessReplay: true`, for a project whose suite has no browser
# tests (test_only_e2e: "") and whose one-off headless checks would otherwise
# protect nothing once their plan shipped. Report only: a replay FAIL is
# listed in --status and /lv-tray as `headless regression PLN-NNN #N` and never
# blocks --gate; an ERROR is reported as stale (the check no longer runs),
# not as a regression. Retire a check by deleting its c<N>.json. The app comes
# up the way lv-test brings it up, as the pseudo-plan REG-0-regress.
headless_replay() {
  local replay=false baseline=false
  [ "$(wf_cfg regression.headlessReplay false)" = "true" ] && replay=true
  [ -n "$(wf_cfg_list security.baseline)$(wf_cfg security.baseline "" | tr -d '[] ')" ] && baseline=true
  $replay || $baseline || return 0
  local up port id slug f n line v tmp="$ST/headless.tmp.$$" stmp="$ST/security.tmp.$$"
  printf 'TIP\t%s\n' "$tip" > "$tmp"
  printf 'TIP\t%s\n' "$tip" > "$stmp"
  if ! up=$(cd "$WT" && "$SELF_DIR/lv-docker-up.sh" REG-0-regress 2>>"$ORCH/logs/regress.log"); then
    printf 'NOAPP\t\t\tthe app did not come up on the release tip\n' >> "$tmp"
    printf 'NOAPP\t\tthe app did not come up on the release tip\n' >> "$stmp"
    if $replay; then mv -f "$tmp" "$ST/headless"; else rm -f "$tmp"; fi
    if $baseline; then mv -f "$stmp" "$ST/security"; else rm -f "$stmp"; fi
    wf_event regression "${tip:0:9}" "headless replay: the app did not come up"
    return 0
  fi
  port=$(printf '%s\n' "$up" | sed -n 's/^\(export \)\{0,1\}FEATURE_PORT=//p' | tail -1 | tr -d "'\"")
  if $baseline; then
    (cd "$WT" && FEATURE_PORT="$port" "$SELF_DIR/lv-security-catalogue.sh" --baseline --base "http://localhost:$port" 2>/dev/null) \
      | awk '$1 == "BASELINE" { v = $3; id = $2; $1 = $2 = $3 = ""; sub(/^ +/, ""); print v "\t" id "\t" $0 }' >> "$stmp"
    mv -f "$stmp" "$ST/security"
    wf_event regression "${tip:0:9}" "security baseline: $(grep -c '^PASS' "$ST/security") pass, $(grep -c '^FAIL' "$ST/security") fail, $(grep -c '^STALE' "$ST/security") stale"
  else
    rm -f "$stmp"
  fi
  if ! $replay; then
    rm -f "$tmp"
    (cd "$WT" && "$SELF_DIR/lv-docker-down.sh" REG-0-regress) >/dev/null 2>&1 || true
    return 0
  fi
  while IFS=$'\t' read -r id slug; do
    for f in "$ROOT/plans/$id-$slug/headless"/c*.json; do
      [ -f "$f" ] || continue
      grep -q '^  "verdict": "PASS"' "$f" || continue
      n=$(basename "$f" .json); n="${n#c}"
      line=$(cd "$WT" && FEATURE_PORT="$port" "$SELF_DIR/lv-headless-replay.sh" "$id" "$n" --no-save 2>/dev/null \
        | sed -n 's/^REPLAY c[0-9]* //p' | tail -1)
      case "$line" in PASS*|OK*) v=PASS ;; FAIL*) v=FAIL ;; *) v=STALE ;; esac
      printf '%s\t%s\t%s\t%s\n' "$v" "$id" "$n" "$line" >> "$tmp"
    done
  done < <(awk -F'|' 'function t(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
                      t($4) == "complete" { print t($2) "\t" t($3) }' "$ROOT/plans/REGISTRY.md" 2>/dev/null)
  (cd "$WT" && "$SELF_DIR/lv-docker-down.sh" REG-0-regress) >/dev/null 2>&1 || true
  mv -f "$tmp" "$ST/headless"
  wf_event regression "${tip:0:9}" "headless replay: $(grep -c '^PASS' "$ST/headless") pass, $(grep -c '^FAIL' "$ST/headless") fail, $(grep -c '^STALE' "$ST/headless") stale"
}

# headless_report — the last replay's FAILs and stale checks, for --status.
headless_report() {
  if [ -f "$ST/security" ]; then
    printf 'REGRESS_SECURITY_FAIL=%s\n' "$(awk -F'\t' '$1 == "FAIL" { printf "%ssecurity baseline %s: %s", sep, $2, $3; sep = "; " }' "$ST/security")"
    printf 'REGRESS_SECURITY_STALE=%s\n' "$(awk -F'\t' '$1 == "STALE" || $1 == "NOAPP" { printf "%s%s %s", sep, $2, $3; sep = "; " }' "$ST/security")"
  fi
  [ -f "$ST/headless" ] || return 0
  printf 'REGRESS_HEADLESS_TIP=%s\n' "$(awk -F'\t' '$1 == "TIP" { print $2 }' "$ST/headless")"
  printf 'REGRESS_HEADLESS_FAIL=%s\n' "$(awk -F'\t' '$1 == "FAIL" { printf "%sheadless regression %s #%s", sep, $2, $3; sep = "; " }' "$ST/headless")"
  printf 'REGRESS_HEADLESS_STALE=%s\n' "$(awk -F'\t' '$1 == "STALE" { printf "%s%s #%s", sep, $2, $3; sep = "; " } $1 == "NOAPP" { printf "%sno app: %s", sep, $4; sep = "; " }' "$ST/headless")"
}

case "$mode" in
  due)
    due_reason
    exit $? ;;

  gate)
    why=$(blocked) || exit 0
    echo "$why"
    exit 1 ;;

  tick)
    regress_running && exit 0
    if ! reason=$(due_reason); then
      # A slot that came round with nothing to test is spent, or the first
      # commit to reach release at noon would be taken for last night's. Under
      # strict there is no schedule to spend.
      slot=$(slot_now)
      [ "$(wf_test_mode)" = "relaxed" ] && [ "$(wf_read1 "$ST/slot" 0)" != "$slot" ] && put slot "$slot"
      exit 0
    fi
    other_suite >/dev/null && exit 0
    [ "$(wf_read1 "$ST/requested")" = "--no-reuse" ] && reuse="--no-reuse"
    start "$reason"
    echo "$(wf_now)  regression started ($reason)"
    exit 0 ;;

  status)
    load_state
    tip=$(tip_now) || tip=""
    running=no; regress_running && running=yes
    # A run that was killed never replaced its own "running".
    [ "$L_RESULT" = "running" ] && [ "$running" = no ] && L_RESULT="died"
    due=$(due_reason) || due="no"
    printf 'REGRESS_MODE=%s\nREGRESS_TIP=%s\nREGRESS_RUNNING=%s\nREGRESS_DUE=%s\n' \
      "$(wf_test_mode)" "${tip:-none}" "$running" "$due"
    printf 'REGRESS_GREEN_TIP=%s\nREGRESS_GREEN_AT=%s\n' \
      "${G_TIP:-none}" "$([ -n "$G_TIP" ] && wf_show_time "$G_AT" || echo never)"
    printf 'REGRESS_LAST_TIP=%s\nREGRESS_LAST_RESULT=%s\nREGRESS_LAST_LOG=%s\n' \
      "${L_TIP:-none}" "${L_RESULT:-none}" "${L_LOG:-none}"
    why=$(blocked) || why="no"
    printf 'REGRESS_BLOCKS_DEPLOY=%s\n' "$why"
    headless_report
    [ -n "$tip" ] || exit 2
    # Last first: an on-demand re-run that went red outranks an older green.
    [ "$tip:red" = "$L_TIP:$L_RESULT" ] && exit 1
    [ "$tip" = "$G_TIP" ] && exit 0
    exit 2 ;;

  start)
    [ -n "$(wf_cfg test_command)" ] || { echo "lv-regress: no test_command in levain.yml — there is no suite to run." >&2; exit 2; }
    tip=$(tip_now) || { echo "lv-regress: this project has no release branch." >&2; exit 2; }
    if regress_running; then
      echo "A regression is already running. lv-regress.sh --status shows the result when it ends."
      exit 0
    fi
    if busy=$(other_suite); then
      put requested "$reuse"
      echo "Another suite is running ($busy). Queued: the daemon starts the regression once none is."
      "$SELF_DIR/lv-orchestrate.sh" --daemon-status >/dev/null 2>&1 \
        || echo "The daemon is not running, so start it, or run this again later."
      exit 3
    fi
    start "on demand"
    echo "Regression started on release ${tip:0:9}. Result: lv-regress.sh --status"
    exit 0 ;;
esac

# ── The run itself (--run-child) ──────────────────────────────────────────

if ! mkdir "$LOCK" 2>/dev/null; then
  regress_running && exit 0
  # No pid yet means another start is between its mkdir and its write.
  [ -f "$LOCK/pid" ] || [ $(( $(date +%s) - $(wf_file_mtime "$LOCK") )) -gt 60 ] || exit 0
  rm -rf "$LOCK"
  mkdir "$LOCK" 2>/dev/null || exit 0
fi
echo $$ > "$LOCK/pid"
trap 'rm -rf "$LOCK"' EXIT

# One may have started since the caller looked. Nothing is spent yet, so a
# scheduled run is simply due again at the next sweep, and an on-demand one
# becomes a request.
if other_suite; then
  [ "$why" = "on demand" ] && put requested "$reuse"
  exit 0
fi

rm -f "$ST/requested"
put slot "$(slot_now)"
command -v caffeinate >/dev/null 2>&1 && [ -z "${LV_SUITE_WAIT_NO_CAFFEINATE:-}" ] \
  && { caffeinate -i -w $$ >/dev/null 2>&1 & }

wf_promote_fetch deploy-approval
tip=$(tip_now) || give_up "no release branch"
down=$("$SELF_DIR/lv-preflight.sh" --quiet 2>/dev/null) || give_up "prerequisite not up: $(printf '%s' "$down" | tr '\n' ';')"
prepare_tree "$tip" || give_up "could not prepare release-branches/regress (see logs/regress.log)"
put last "$tip" running "$(now)" "$ORCH/logs/regress.log"
wf_event regression "${tip:0:9}" "started ($why)"

load_state
[ -f "$ST/red" ] && [ "$(cut -f1 "$ST/red")" = "$tip" ] && reuse="--no-reuse"
# Read before the suite: a fix that lands while it runs is not in this tree,
# and its bug must not look finished and be filed again.
work=$(bugs_in_work)

out=$(cd "$WT" && "$SELF_DIR/lv-suite-run.sh" --label regress --build "$reuse"); rc=$?
printf '%s\n' "$out"
log=$(printf '%s\n' "$out" | sed -n 's/^SUITE_LOG=//p' | tail -1)
result=$(printf '%s\n' "$out" | sed -n 's/^SUITE_RESULT=//p' | tail -1)

case "$rc:$result" in
  0:pass*) verdict=green; put green "$tip" "$(now)" "$log"; rm -f "$ST/red" "$ST/filed" ;;
  1:fail*)
    verdict=red
    grep -qx 'SUITE_INCONCLUSIVE=1' "$log.status" 2>/dev/null && verdict=inconclusive
    "$SELF_DIR/lv-preflight.sh" --quiet >/dev/null 2>&1 || verdict=inconclusive ;;
  *) verdict=error ;;
esac
put last "$tip" "$verdict" "$(now)" "${log:-$ORCH/logs/regress.log}"
headless_replay
wf_event regression "${tip:0:9}" "$verdict — ${result:-no result}; log ${log:-none}"
if [ "$verdict" = red ] && [ "$(wf_test_mode)" = "relaxed" ]; then
  # The block first: filing can fail, and the deploy must still wait.
  put red "$tip" "$(now)" "$log" ""
  if bug=$(file_bug "$tip" "$log" "$result" "$work"); then
    put red "$tip" "$(now)" "$log" "$bug"
    wf_event regression "${tip:0:9}" "red is $bug"
  else
    wf_event regression "${tip:0:9}" "red, and no bug could be filed; see logs/regress.log"
  fi
fi
[ "$verdict" = green ]
