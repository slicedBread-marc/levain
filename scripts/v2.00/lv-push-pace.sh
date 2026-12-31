#!/usr/bin/env bash
# lv-push-pace.sh --due | --status | --field
#
# When the daemon may start the next production push: at once, or once the
# minimum gap since the last one has passed. Only WHEN; whether a push is
# allowed at all stays lv-autonomy.sh's, and how it is done /lv-deploy's.
#
#   --due      exit 0: a deploy may start now, and why on stdout; exit 1: it
#              waits, and what for on stdout
#   --status   the waiting line for /lv-tray, or nothing when no deploy waits
#   --field    the same for the rack, in one word: the time it may go (14:29),
#              `held` after a failed deploy, or `-`
#
# Records nothing, in any mode, so a dry-run sweep asks the same question.
#
# WHY THIS EXISTS (the coordinator's LVI-128)
#
# A daily ceiling lets four pushes go in a morning and then parks the fifth on
# a person until midnight. The project's owner wanted the opposite: no fixed
# number, only room between two pushes, and nobody asked. The whole deploy is
# held, not just its last step, so what finishes during the wait is on
# `release` when the turn comes and goes out in the same push.
#
# levain.yml:
#   orchestrator:
#     autonomy:
#       push_gap_minutes: 120     # unset or 0: no pacing, everything below is off
#       max_pushes_per_day: 8     # optional; lv-autonomy.sh reads this one
#
# In order:
#   - no gap set: go
#   - an armed deploy guard, or a pushed main whose deploy never ran: go. Both
#     are an earlier push to finish, not a new one
#   - an open `deploy-health` gate, on any plan: wait for a person. Production
#     is not healthy after the last push, and another would bury the cause
#   - a person approved this deploy or this push at its gate: go
#   - otherwise wait until the gap has passed
# An explicit /lv-deploy never asks this script, so it is how an operator
# pushes ahead of the gap.
#
# The last push is read from origin/main's reflog, which records every push
# from this clone, a person's included, and survives a daemon restart. A clone
# with no push in its reflog falls back to the last authorized push in
# events.log. LV_NOW (epoch seconds) stands in for the clock in tests.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lv-orch-lib.sh
source "$SELF_DIR/lv-orch-lib.sh"

mode="${1:-}"
case "$mode" in
  --due|--status|--field) ;;
  -h|--help) wf_usage; exit 0 ;;
  *) echo "Usage: lv-push-pace.sh --due | --status | --field" >&2; exit 2 ;;
esac

ROOT="$(wf_develop_root)"
cd "$ROOT" || exit 2
now="${LV_NOW:-$(date +%s)}"

# go <why> / hold <why> <field>: the answer, in the asked-for shape.
go() {
  case "$mode" in --due) echo "$1" ;; --field) echo "-" ;; esac
  exit 0
}
hold() {
  [ "$mode" = "--due" ] && { echo "$1"; exit 1; }
  # A wait is only worth showing when something waits for it, and an open
  # DEPLOY gate means it waits for a person, not for the clock.
  if wf_gate_file DEPLOY >/dev/null 2>&1 || ! "$SELF_DIR/lv-list-deploy.sh" >/dev/null 2>&1; then
    go ""
  fi
  if [ "$mode" = "--field" ]; then echo "$2"; else echo "$1"; fi
  exit 0
}

gap=$(wf_cfg orchestrator.autonomy.push_gap_minutes 0)
# lv-autonomy.sh --show reports a value it cannot read and refuses the push.
case "$gap" in ''|*[!0-9]*) gap=0 ;; esac
gap=$((10#$gap))
[ "$gap" -gt 0 ] || go "no pacing (orchestrator.autonomy.push_gap_minutes is not set)"

ahead() { [ -n "$(git rev-list "$1..$2" -1 2>/dev/null)" ]; }

"$SELF_DIR/lv-deploy-guard.sh" --status >/dev/null 2>&1 && go "an interrupted promotion to recover"
if ! ahead main release && "$SELF_DIR/lv-production-deploy.sh" --pending >/dev/null 2>&1; then
  go "main is pushed and its deploy never ran"
fi

sick=$("$SELF_DIR/lv-list-gates.sh" 2>/dev/null | awk -F'\t' '$2 == "deploy-health" { print $1; exit }')
[ -z "$sick" ] || hold "no push until a person answers deploy-health on $sick: production was not healthy after the last one" held

"$SELF_DIR/lv-promote-approval.sh" deploy --quiet >/dev/null 2>&1 && go "a person approved this deploy"
# Only while there is something to push: the approval of a tip already on
# origin still reads as one, and must not wave the next batch through.
ahead origin/main main && "$SELF_DIR/lv-promote-approval.sh" push --quiet >/dev/null 2>&1 \
  && go "a person approved this push"

last=$(git reflog show --date=unix --format='%gd%x09%gs' refs/remotes/origin/main 2>/dev/null \
  | awk -F'\t' '$2 == "update by push" { gsub(/^.*@\{|\}$/, "", $1); print $1; exit }')
if [ -z "$last" ]; then
  stamp=$(awk -F'\t' '$2 == "autonomy-use" && index($4, "production-push authorized") == 1 { s = $1 } END { print s }' \
    "$(wf_orch_dir)/events.log" 2>/dev/null || true)
  [ -z "$stamp" ] || last=$(date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$stamp" +%s 2>/dev/null || date -u -d "$stamp" +%s 2>/dev/null)
fi
case "$last" in ''|*[!0-9]*) go "no earlier push on record" ;; esac

next=$((last + gap * 60))
[ "$now" -ge "$next" ] && go "the last push was $(((now - last) / 60))m ago (push_gap_minutes: $gap)"

# Hours and minutes, with the date only when that is not today.
clock() {
  local t today
  t=$(wf_show_time "$1"); today=$(wf_show_time "$now")
  if [ "${t%% *}" = "${today%% *}" ]; then printf '%s' "${t:11:5}"; else printf '%s' "${t:0:16}"; fi
}
at=$(wf_show_time "$next")
hold "next push at $(clock "$next") or later (${gap}m apart, last at $(clock "$last"))" "${at:11:5}"
