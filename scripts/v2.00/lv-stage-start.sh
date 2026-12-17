#!/usr/bin/env bash
# lv-stage-start.sh [--minutes N] [--port N] [--tree <path>]
#
# Brings the release branch up in a local staging container, waits for health,
# and RETURNS. The auto-stop runs detached.
#
# Output (eval-friendly): STAGE_PORT, STAGE_URL, STAGE_PROJECT, STAGE_TREE,
#                         STAGE_DEADLINE, STAGE_ALREADY
# Exit 0 up and healthy (or already up), 1 compose failed, 2 no health within
# the wait, 3 no compose file, 4 the compose file does not publish the port.
#
# ── Why this does not count down in the foreground ────────────────────────
#
# The script this replaces (hand-written in one client, absent from the other
# eight) ended in a 60-minute `for … sleep 1` countdown, and /lv-stage told the
# agent to run it and then "when 60 minutes elapse — container auto-stops".
# Read literally that is an instruction to sit in a blocking call for an hour.
# An agent doing so produces no output, and the harness kills whatever is still
# running when a worker stops — the WFI-012 shape, one hour wide. So the timer
# is detached here and the caller gets its deadline back as a value.
#
# ── Why the project name is not a constant ────────────────────────────────
#
# The original hardcoded `--project-name app-staging`. Nine clients share one
# Docker daemon; two of them staging at once with the same project name is the
# collision `project_slug` exists in levain.yml to prevent, and the
# second `up` adopts the first one's containers rather than failing.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lv-orch-lib.sh
source "$SCRIPT_DIR/lv-orch-lib.sh"

minutes=""
port=""
tree=""
while [ $# -gt 0 ]; do
  case "$1" in
    --minutes) minutes="${2:-}"; shift 2 ;;
    --port)    port="${2:-}";    shift 2 ;;
    --tree)    tree="${2:-}";    shift 2 ;;
    -*) echo "Unknown option: $1" >&2; exit 1 ;;
    *)  echo "Unexpected argument: $1" >&2; exit 1 ;;
  esac
done

[ -n "$minutes" ] || minutes=$(wf_cfg staging.minutes 60)
[ -n "$port" ]    || port=$(wf_cfg staging.port 8081)
compose_file=$(wf_cfg staging.composeFile "docker/docker-compose.yml")
health_path=$(wf_cfg staging.healthPath "/health")
slug=$(wf_cfg project_slug "$(basename "$(pwd)")")
project="${slug}-staging"

# ── Which tree gets staged ────────────────────────────────────────────────
#
# `release` lives in its own pinned worktree as of the release-worktree split
# (docs/release-worktrees.md), so the old `lv-branch-check.sh release` run from
# the shared develop checkout fails by construction — the shared tree is never
# on `release` any more. Stage the pinned worktree when it is there; fall back
# to the current tree, and say which was used either way.
if [ -z "$tree" ]; then
  if [ -d "release-branches/release" ]; then
    tree="release-branches/release"
  else
    tree="."
  fi
fi

cd "$tree"

if [ ! -f "$compose_file" ]; then
  echo "lv-stage-start: no compose file at $tree/$compose_file" >&2
  echo "      Set staging.composeFile in levain.yml if this project keeps it elsewhere." >&2
  exit 3
fi

staged_branch=$(git branch --show-current 2>/dev/null || echo "?")

STATE_DIR="$(wf_orch_dir)/staging"
mkdir -p "$STATE_DIR"
deadline_file="$STATE_DIR/$project.deadline"
pid_file="$STATE_DIR/$project.watchdog"

# ── Already running ───────────────────────────────────────────────────────
#
# An empty case the old skill had no row for. Re-running `up` on a live stack
# is not harmful, but silently restarting a tester's environment mid-session is,
# and so is resetting a deadline they are working against without saying so.
running=$(docker compose -f "$compose_file" -p "$project" ps -q 2>/dev/null | wc -l | tr -d ' ')
if [ "$running" != "0" ]; then
  existing_deadline=$(cat "$deadline_file" 2>/dev/null || echo "")
  wf_emit STAGE_PORT "$port"
  wf_emit STAGE_URL "http://localhost:$port"
  wf_emit STAGE_PROJECT "$project"
  wf_emit STAGE_TREE "$tree"
  wf_emit STAGE_DEADLINE "$existing_deadline"
  wf_emit STAGE_ALREADY "true"
  echo "lv-stage-start: $project is already up — left running, deadline unchanged (${existing_deadline:-unknown})." >&2
  echo "      Stop it first with lv-stage-stop.sh if you want a fresh build." >&2
  exit 0
fi

# ── The compose file has to publish the port we are about to probe ───────
#
# This script used to pass the port only as STAGE_PORT, and every client's
# compose file maps ${FEATURE_PORT:-<default>}:8080 — the contract
# lv-docker-up.sh and lv-plan-port.sh set. So the stack came up healthy on the
# compose default, the probe below hit the staging port, waited 30s, exited 2,
# and STAGE_URL named a port nothing answered (a client's LVI-014). Compose gets
# both names now, and the resolved config is checked before `up`: a file that
# reads neither is refused here, with the reason, instead of being diagnosed
# from a health timeout.
export STAGE_PORT="$port" FEATURE_PORT="$port"
resolved=$(docker compose -f "$compose_file" -p "$project" config 2>/dev/null || true)
if ! printf '%s\n' "$resolved" | grep -E "^[[:space:]]*published:[[:space:]]*\"?$port\"?[[:space:]]*$" >/dev/null; then
  echo "lv-stage-start: $compose_file does not publish port $port — nothing started." >&2
  echo "      Map the app's port from \${FEATURE_PORT} (or \${STAGE_PORT}), e.g. \"\${FEATURE_PORT:-8080}:8080\"," >&2
  echo "      or set staging.port in levain.yml to the port it does publish." >&2
  exit 4
fi

echo "lv-stage-start: staging $staged_branch from $tree on port $port as $project" >&2

# The build's temp files in a dir of its own, gone after it (LVI-077).
if ! wf_run_in_tmp stage docker compose -f "$compose_file" -p "$project" up --build -d >&2; then
  echo "lv-stage-start: compose failed — nothing is staged" >&2
  exit 1
fi

# ── Health ────────────────────────────────────────────────────────────────
# LV_STAGE_HEALTH_SECONDS shortens the wait for the tests; 30 is the contract.
health_seconds="${LV_STAGE_HEALTH_SECONDS:-30}"
healthy=false
for _ in $(seq 1 "$health_seconds"); do
  if curl -fsS "http://localhost:$port$health_path" >/dev/null 2>&1; then
    healthy=true
    break
  fi
  sleep 1
done

deadline=$(date -u -v+"${minutes}"M +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null \
           || date -u -d "+${minutes} minutes" +"%Y-%m-%dT%H:%M:%SZ")
printf '%s\n' "$deadline" > "$deadline_file"

# ── Detached auto-stop ────────────────────────────────────────────────────
#
# nohup + </dev/null so it outlives this shell and never inherits a terminal.
# It re-reads the deadline file before acting: a stop that already happened
# removes the file, and the watchdog then exits rather than tearing down a
# stack somebody has since started on purpose.
nohup bash -c "
  sleep $((minutes * 60))
  [ -f '$deadline_file' ] || exit 0
  cd '$(pwd)' || exit 0
  docker compose -f '$compose_file' -p '$project' down -v
  rm -f '$deadline_file' '$pid_file'
" >/dev/null 2>&1 </dev/null &
printf '%s\n' "$!" > "$pid_file"

wf_emit STAGE_PORT "$port"
wf_emit STAGE_URL "http://localhost:$port"
wf_emit STAGE_PROJECT "$project"
wf_emit STAGE_TREE "$tree"
wf_emit STAGE_DEADLINE "$deadline"
wf_emit STAGE_ALREADY "false"

if $healthy; then
  echo "lv-stage-start: healthy at http://localhost:$port — auto-stops at $deadline" >&2
  exit 0
fi

echo "lv-stage-start: container started but $health_path did not respond within ${health_seconds}s." >&2
echo "      It is still running and still auto-stops at $deadline. Check:" >&2
echo "        docker compose -f $compose_file -p $project logs --tail 50" >&2
echo "      Set staging.healthPath in levain.yml if this app's probe is elsewhere." >&2
exit 2
