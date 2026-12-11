#!/usr/bin/env bash
# lv-docker-down.sh [plan-folder-name] [--native-only]
# Tears down the Docker container for a feature branch plan, and the native
# process lv-docker-up.sh started instead when the tree has no compose file,
# and the server the plan's implement-commit hook left running.
# If no plan folder given, derives from current branch name.
#   --native-only   stop the native process only (lv-docker-up.sh's restart)
#
# Exit 0 always (cleanup is best-effort).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

plan_folder="" native_only=false
for a in "$@"; do
  case "$a" in --native-only) native_only=true ;; *) plan_folder="$a" ;; esac
done
if [ -z "$plan_folder" ]; then
  branch=$(git branch --show-current 2>/dev/null || echo "")
  plan_folder=$(echo "$branch" | sed 's|feature/||')
fi

if [ -z "$plan_folder" ]; then
  echo "Warning: could not determine plan folder" >&2
  exit 0
fi

eval "$("$SCRIPT_DIR/lv-plan-port.sh" "$plan_folder")" 2>/dev/null || true

if [ -z "${COMPOSE_PROJECT_NAME:-}" ]; then
  echo "Warning: could not determine COMPOSE_PROJECT_NAME for $plan_folder" >&2
  exit 0
fi

# Kill the device tunnel first, if lv-docker-up.sh --tunnel started one. A
# quick tunnel outliving its container is a public URL pointing at nothing, or
# worse, at whatever binds that port next.
tunnel_pidfile="${TMPDIR:-/tmp}/wf-tunnel-$COMPOSE_PROJECT_NAME.pid"
if ! $native_only && [ -f "$tunnel_pidfile" ]; then
  tunnel_pid=$(tr -d '[:space:]' < "$tunnel_pidfile")
  if [ -n "$tunnel_pid" ] && kill -0 "$tunnel_pid" 2>/dev/null; then
    kill "$tunnel_pid" 2>/dev/null || true
    echo "Device tunnel for $COMPOSE_PROJECT_NAME stopped"
  fi
  rm -f "$tunnel_pidfile"
fi

# The native run: its process group, every descendant, and its port.
# shellcheck source=lv-orch-lib.sh
source "$SCRIPT_DIR/lv-orch-lib.sh"

# The post-commit hook (.claude/on-implement-commit.sh) starts the same app on
# the same port after every implement( commit, and it outlives the native run
# lv-docker-up.sh started. Teardown stopped only its own, then reported the port
# STILL held by a server of this very worktree (a client's LVI-068). Stopped
# whether or not it has the port yet: one still building would take it next.
# Only a live leader of the group the hook recorded; a recycled pid is not one.
stop_commit_env() {
  local wt pg
  wt=$(wf_worktree_for_branch "feature/$plan_folder")
  [ -n "$wt" ] && [ -x "$wt/.claude/on-implement-commit.sh" ] || return 0
  pg=$(wf_read1 "$wt/.claude/local-env-run.pid")
  [ -n "$pg" ] && [ "$(ps -o pgid= -p "$pg" 2>/dev/null | tr -d '[:space:]')" = "$pg" ] || return 0
  ( cd "$wt" && .claude/on-implement-commit.sh stop ) >/dev/null 2>&1 || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    kill -0 -- "-$pg" 2>/dev/null || break
    sleep 0.5
  done
  kill -KILL -- "-$pg" 2>/dev/null || true
  echo "Implement-commit environment for $plan_folder stopped"
}
$native_only || stop_commit_env || true

wf_stop_native "$COMPOSE_PROJECT_NAME" || true
$native_only && exit 0

# A tree with no compose file ran natively, and lv-docker-up.sh never touched
# docker for it — so neither does its teardown. The container sweep below used
# to run regardless, and with the daemon not answering, `docker ps` has no
# timeout of its own: teardown printed "App … stopped" and then hung past the
# caller's 600s Bash ceiling, three times in one afternoon in a client with no
# compose file at all (a client's LVI-076, LVI-077, LVI-078).
[ -f docker/docker-compose.yml ] || exit 0

# With a compose file, docker is the point — but teardown is still
# best-effort, so no docker call may outlive its bound. macOS ships no
# timeout(1); a watchdog kills the call instead. Its stdio goes to /dev/null,
# or the orphaned sleep would hold a `$(...)` capture open until it ran out.
bounded() {   # bounded <seconds> <command...>
  local secs="$1" pid wd rc=0; shift
  "$@" &
  pid=$!
  ( sleep "$secs"; kill -TERM "$pid" 2>/dev/null; sleep 2; kill -KILL "$pid" 2>/dev/null ) \
    </dev/null >/dev/null 2>&1 &
  wd=$!
  wait "$pid" 2>/dev/null || rc=$?
  kill "$wd" 2>/dev/null || true
  wait "$wd" 2>/dev/null || true
  return "$rc"
}
down_secs="${LV_DOCKER_DOWN_TIMEOUT:-120}"
query_secs="${LV_DOCKER_QUERY_TIMEOUT:-20}"

bounded "$down_secs" docker compose -f docker/docker-compose.yml \
  -p "$COMPOSE_PROJECT_NAME" \
  down -v 2>/dev/null || true

ids=$(bounded "$query_secs" docker ps -a --filter "name=$COMPOSE_PROJECT_NAME" --format "{{.ID}}" 2>/dev/null || true)
# shellcheck disable=SC2086 # one container id per word
[ -z "$ids" ] || bounded "$query_secs" docker rm -f $ids >/dev/null 2>&1 || true

echo "Container $COMPOSE_PROJECT_NAME stopped"
