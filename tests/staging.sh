#!/usr/bin/env bash
# staging.sh — the scripts that bring containers up and take them down:
# lv-stage-start.sh, lv-stage-stop.sh, lv-docker-down.sh, lv-docker-cleanup.sh
# and lv-wait-healthy.sh. None of them had a test before 14.2.x.
#
# A STUB `docker` goes first on PATH. It records every call and keeps a
# "running" marker per compose project, so start/stop/cleanup are exercised
# without a Docker daemon. Health checks are real: a python http.server on a
# free port answers /health, because curl's behaviour is the thing under test.
#
# Usage: ./tests/staging.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PASS=0
FAIL=0
TEST_DIR=$(mktemp -d)
SERVER_PID=""
cleanup() {
  [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null
  # Any watchdog a test left behind: it would sleep, then call the stub.
  for f in "$TEST_DIR"/*/.claude/orchestrator/staging/*.watchdog; do
    [ -f "$f" ] && kill "$(cat "$f")" 2>/dev/null
  done
  rm -rf "$TEST_DIR"
}
trap cleanup EXIT

ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want [$2], got [$3]"; fi; }
has() { if printf '%s\n' "$2" | grep -E -- "$3" >/dev/null; then ok "$1"; else bad "$1" "no /$3/ in: $2"; fi; }

# Scripts as a client gets them: {{project_slug}} rendered, as install.sh does.
# LV_TEST_SCRIPT_DIR points at another copy, to prove a test fails on old code
# (orchestrator.sh's convention).
SD="$TEST_DIR/scripts"
cp -R "${LV_TEST_SCRIPT_DIR:-$REPO_ROOT/scripts/v2.00}" "$SD"
for f in "$SD"/*.sh; do
  sed -i.bak 's/{{project_slug}}/demo/g' "$f" && rm -f "$f.bak"
done

# ── The docker stub ─────────────────────────────────────────────────────────
mkdir -p "$TEST_DIR/bin" "$TEST_DIR/docker-state"
export DOCKER_LOG="$TEST_DIR/docker.log" DOCKER_STATE="$TEST_DIR/docker-state"
cat > "$TEST_DIR/bin/docker" <<'STUB'
#!/usr/bin/env bash
echo "STAGE_PORT=${STAGE_PORT:-} FEATURE_PORT=${FEATURE_PORT:-} docker $*" >> "$DOCKER_LOG"
[ -n "${DOCKER_HANG:-}" ] && exec sleep 317   # a daemon that never answers
[ "${1:-}" = compose ] || exit 0          # `docker ps -a ...`: nothing extra
shift
project="" file=""
while [ $# -gt 0 ]; do
  case "$1" in
    -f) file="$2"; shift 2 ;;
    -p) project="$2"; shift 2 ;;
    *) break ;;
  esac
done
cmd="${1:-}"
case "$cmd" in
  config) [ "${2:-}" = --services ] && { printf 'web\ndb\n'; exit 0; }
            # the one line of `config` lv-stage-start.sh reads: what is published
    if   grep -q 'STAGE_PORT'   "$file"; then echo "        published: \"${STAGE_PORT:-}\""
    elif grep -q 'FEATURE_PORT' "$file"; then echo "        published: \"${FEATURE_PORT:-}\""
    else sed -n 's/.*"\([0-9][0-9]*\):[0-9][0-9]*".*/        published: "\1"/p' "$file"
    fi ;;
  ls)
    printf '['; sep=""
    for f in "$DOCKER_STATE"/*.up; do
      [ -f "$f" ] || continue
      printf '%s{"Name":"%s","Status":"running(1)"}' "$sep" "$(basename "$f" .up)"; sep=","
    done
    printf ']\n' ;;
  ps)   [ -f "$DOCKER_STATE/$project.up" ] && echo "c0ffee$project" ; exit 0 ;;
  up)   # LVI-055: is the implement-commit hook's run still alive beside us?
        [ -n "${HOOK_PG:-}" ] && kill -0 -- "-$HOOK_PG" 2>/dev/null && echo "HOOK_RUN_ALIVE_AT_UP" >> "$DOCKER_LOG"
        [ -n "${DOCKER_FAIL_UP:-}" ] && { echo "build failed" >&2; exit 1; }
        touch "$DOCKER_STATE/$project.up" ;;
  down) [ -n "${DOCKER_FAIL_DOWN:-}" ] && { echo "daemon unreachable" >&2; exit 1; }
        rm -f "$DOCKER_STATE/$project.up" ;;
esac
exit 0
STUB
chmod +x "$TEST_DIR/bin/docker"
export PATH="$TEST_DIR/bin:$PATH"

free_port() { python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()'; }

serve_health() {   # serve_health <port>: answers GET /health with 200
  mkdir -p "$TEST_DIR/www" && echo ok > "$TEST_DIR/www/health"
  ( cd "$TEST_DIR/www" && exec python3 -m http.server "$1" --bind 127.0.0.1 >/dev/null 2>&1 ) &
  SERVER_PID=$!; disown "$SERVER_PID" 2>/dev/null
  for _ in $(seq 1 50); do curl -fsS "http://127.0.0.1:$1/health" >/dev/null 2>&1 && return 0; sleep 0.1; done
  echo "could not start the health server" >&2; return 1
}

# A compose file the way every client writes one: the port from FEATURE_PORT.
compose_file() { printf 'services:\n  app:\n    ports:\n      - "${FEATURE_PORT:-8080}:8080"\n'; }

new_project() {   # new_project <dir> [slug]: a git repo with a compose file
  mkdir -p "$1/docker" && cd "$1" || exit 1
  git init -q -b develop . && git config user.email t@t && git config user.name T
  printf 'project_slug: "%s"\n' "${2:-demo}" > levain.yml
  compose_file > docker/docker-compose.yml
  git add -A && git commit -qm init   # so `develop` exists to switch back to
}

# Runs a stage script; leaves its exit in RC and its stdout (the eval-able
# assignments) applied to this shell, the way the skill evals it.
stage() {
  local out
  out=$("$SD/$1" "${@:2}" 2>"$TEST_DIR/stage.err"); RC=$?
  eval "$out"
}

echo "staging.sh"
echo "================"

# ═════════════════════════════════════════════════════════════════════════════
echo
echo "1. lv-stage-start.sh"
P="$TEST_DIR/proj" && new_project "$P"
STATE="$P/.claude/orchestrator/staging"

rm -f docker/docker-compose.yml
stage lv-stage-start.sh
assert_eq "no compose file exits 3"                  "3" "$RC"
has "and names the config key"                        "$(cat "$TEST_DIR/stage.err")" "staging.composeFile"
compose_file > docker/docker-compose.yml

# A client's LVI-014: the port used to reach compose only as STAGE_PORT, which no
# client's compose file reads, so the stack came up on the compose default
# while the probe waited on the staging port.
printf 'services:\n  app:\n    ports:\n      - "8082:8080"\n' > docker/docker-compose.yml
: > "$DOCKER_LOG"
stage lv-stage-start.sh --port "$(free_port)"
assert_eq "a compose file that ignores the port exits 4" "4" "$RC"
has "and names both variables it may read"           "$(cat "$TEST_DIR/stage.err")" 'FEATURE_PORT.*STAGE_PORT'
assert_eq "and nothing is started"                   "false" \
  "$(grep -q ' up ' "$DOCKER_LOG" && echo true || echo false)"
printf 'services:\n  app:\n    ports:\n      - "${STAGE_PORT:-8081}:8080"\n' > docker/docker-compose.yml
DOCKER_FAIL_UP=1 stage lv-stage-start.sh --port "$(free_port)"
assert_eq "a compose file on STAGE_PORT still passes the check" "1" "$RC"
compose_file > docker/docker-compose.yml

: > "$DOCKER_LOG"
DOCKER_FAIL_UP=1 stage lv-stage-start.sh --port "$(free_port)"
assert_eq "a failed compose up exits 1"              "1" "$RC"
assert_eq "and leaves no deadline behind"            "false" \
  "$([ -f "$STATE/demo-staging.deadline" ] && echo true || echo false)"

PORT=$(free_port); serve_health "$PORT"
: > "$DOCKER_LOG"
STAGE_URL="" STAGE_ALREADY=""
LV_STAGE_HEALTH_SECONDS=5 stage lv-stage-start.sh --port "$PORT" --minutes 5
assert_eq "healthy start exits 0"                    "0" "$RC"
assert_eq "STAGE_URL is the port asked for"          "http://localhost:$PORT" "$STAGE_URL"
assert_eq "the compose project is <slug>-staging"    "demo-staging" "$STAGE_PROJECT"
assert_eq "STAGE_ALREADY=false on a fresh start"     "false" "$STAGE_ALREADY"
assert_eq "no release worktree: stages the current tree" "." "$STAGE_TREE"
has "compose up ran with --build -d under that project" "$(cat "$DOCKER_LOG")" "compose -f docker/docker-compose.yml -p demo-staging up --build -d"
has "and STAGE_PORT reached compose"                 "$(cat "$DOCKER_LOG")" "^STAGE_PORT=$PORT .*docker compose .* up"
has "and so did FEATURE_PORT, the name compose files read" "$(cat "$DOCKER_LOG")" "FEATURE_PORT=$PORT docker compose .* up"
assert_eq "the deadline is written"                  "$STAGE_DEADLINE" "$(cat "$STATE/demo-staging.deadline" 2>/dev/null)"
has "and is an ISO UTC time"                         "$STAGE_DEADLINE" '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$'
WATCHDOG=$(cat "$STATE/demo-staging.watchdog" 2>/dev/null)
assert_eq "a detached watchdog is running"           "true" \
  "$([ -n "$WATCHDOG" ] && kill -0 "$WATCHDOG" 2>/dev/null && echo true || echo false)"

first_deadline="$STAGE_DEADLINE"
: > "$DOCKER_LOG"
stage lv-stage-start.sh --port "$PORT" --minutes 90
assert_eq "already up: exits 0"                      "0" "$RC"
assert_eq "already up: STAGE_ALREADY=true"           "true" "$STAGE_ALREADY"
assert_eq "already up: the deadline is unchanged"    "$first_deadline" "$STAGE_DEADLINE"
assert_eq "already up: nothing is rebuilt"           "false" \
  "$(grep -q ' up ' "$DOCKER_LOG" && echo true || echo false)"

# ═════════════════════════════════════════════════════════════════════════════
echo
echo "2. lv-stage-stop.sh"
: > "$DOCKER_LOG"
stage lv-stage-stop.sh
assert_eq "stopping a live stack exits 0"            "0" "$RC"
assert_eq "STAGE_WAS_RUNNING=true"                   "true" "$STAGE_WAS_RUNNING"
has "it ran down -v on the staging project"          "$(cat "$DOCKER_LOG")" "-p demo-staging down -v"
assert_eq "the deadline is gone"                     "false" \
  "$([ -f "$STATE/demo-staging.deadline" ] && echo true || echo false)"
sleep 0.2
assert_eq "the watchdog is killed"                   "false" \
  "$(kill -0 "$WATCHDOG" 2>/dev/null && echo true || echo false)"

stage lv-stage-stop.sh
assert_eq "stopping nothing still exits 0"           "0" "$RC"
assert_eq "and says nothing was running"             "false" "$STAGE_WAS_RUNNING"

touch "$DOCKER_STATE/demo-staging.up"
DOCKER_FAIL_DOWN=1 stage lv-stage-stop.sh
assert_eq "a failed compose down exits 1"            "1" "$RC"
has "and does not claim a stop"                      "$(cat "$TEST_DIR/stage.err")" "may still be up"
rm -f "$DOCKER_STATE/demo-staging.up"

# ═════════════════════════════════════════════════════════════════════════════
echo
echo "3. Health, the watchdog, and where it stages"
DEAD=$(free_port)
LV_STAGE_HEALTH_SECONDS=1 stage lv-stage-start.sh --port "$DEAD" --minutes 5
assert_eq "no health answer exits 2"                 "2" "$RC"
assert_eq "but the stack is reported, not hidden"    "demo-staging" "$STAGE_PROJECT"
has "and the deadline still stands"                  "$STAGE_DEADLINE" 'Z$'
stage lv-stage-stop.sh

: > "$DOCKER_LOG"
LV_STAGE_HEALTH_SECONDS=2 stage lv-stage-start.sh --port "$PORT" --minutes 0
for _ in $(seq 1 30); do grep -q ' down -v' "$DOCKER_LOG" && break; sleep 0.1; done
has "the watchdog tears the stack down at the deadline" "$(cat "$DOCKER_LOG")" "-p demo-staging down -v"
sleep 0.2
assert_eq "and clears its own deadline"              "false" \
  "$([ -f "$STATE/demo-staging.deadline" ] && echo true || echo false)"

mkdir -p release-branches/release/docker && compose_file > release-branches/release/docker/docker-compose.yml
LV_STAGE_HEALTH_SECONDS=2 stage lv-stage-start.sh --port "$PORT" --minutes 5
assert_eq "the pinned release worktree is staged when present" "release-branches/release" "$STAGE_TREE"
stage lv-stage-stop.sh
assert_eq "and stop finds the same stack there"      "true" "$STAGE_WAS_RUNNING"
rm -rf release-branches

Q="$TEST_DIR/other" && new_project "$Q" other
LV_STAGE_HEALTH_SECONDS=2 stage lv-stage-start.sh --port "$PORT" --minutes 5
assert_eq "another project gets its own compose name" "other-staging" "$STAGE_PROJECT"
stage lv-stage-stop.sh
cd "$P" || exit 1

# ═════════════════════════════════════════════════════════════════════════════
echo
echo "4. lv-docker-cleanup.sh — only finished plans' containers"
cat > plans.tmp <<'REG'
| ID | Slug | State |
|-|-|-|
| PLN-004 | four | testing |
| PLN-008 | eight | complete |
| PLN-009 | nine | complete |
| PLN-010 | ten | testing |
| PLN-011 | eleven | draft |

<!-- Counter: 12 -->
REG
mkdir -p plans && mv plans.tmp plans/REGISTRY.md
rm -f "$DOCKER_STATE"/*.up
for p in demo-pln004 demo-pln008 demo-pln009 demo-pln010 demo-pln011 other-pln008; do
  touch "$DOCKER_STATE/$p.up"
done
: > "$DOCKER_LOG"
out=$("$SD/lv-docker-cleanup.sh" 2>&1); rc=$?
assert_eq "exits 0"                                  "0" "$rc"
up_now=$(cd "$DOCKER_STATE" && ls *.up | sed 's/\.up$//' | tr '\n' ' ')
assert_eq "keeps testing plans (004, 010) and other projects' containers" \
  "demo-pln004 demo-pln010 other-pln008 " "$up_now"
has "removes a finished plan whose number reads as octal (008)" "$out" "Cleaned up demo-pln008"
has "and 009"                                        "$out" "Cleaned up demo-pln009"
has "and a plan back in draft"                       "$out" "Cleaned up demo-pln011"
has "it counts what it removed"                      "$out" "Removed 3 orphaned"

rm -f "$DOCKER_STATE"/*.up
out=$("$SD/lv-docker-cleanup.sh" 2>&1); rc=$?
assert_eq "nothing running: exits 0 quietly"         "0|" "$rc|$out"

# ═════════════════════════════════════════════════════════════════════════════
echo
echo "5. lv-docker-down.sh"
touch "$DOCKER_STATE/demo-pln004.up"
sleep 60 & TUNNEL=$!; disown "$TUNNEL" 2>/dev/null
echo "$TUNNEL" > "${TMPDIR:-/tmp}/wf-tunnel-demo-pln004.pid"
out=$("$SD/lv-docker-down.sh" PLN-004-four 2>&1); rc=$?
assert_eq "exits 0"                                  "0" "$rc"
assert_eq "tears down that plan's stack"             "false" \
  "$([ -f "$DOCKER_STATE/demo-pln004.up" ] && echo true || echo false)"
sleep 0.2
assert_eq "kills the device tunnel it started"       "false" \
  "$(kill -0 "$TUNNEL" 2>/dev/null && echo true || echo false)"
assert_eq "and removes the tunnel's pid file"        "false" \
  "$([ -f "${TMPDIR:-/tmp}/wf-tunnel-demo-pln004.pid" ] && echo true || echo false)"

git checkout -q -b feature/PLN-011-eleven
touch "$DOCKER_STATE/demo-pln011.up"
out=$("$SD/lv-docker-down.sh" 2>&1)
assert_eq "with no argument, the plan comes from the branch" "false" \
  "$([ -f "$DOCKER_STATE/demo-pln011.up" ] && echo true || echo false)"
git checkout -q develop
out=$("$SD/lv-docker-down.sh" 2>&1); rc=$?
assert_eq "not on a feature branch: best effort, still exits 0" "0" "$rc"

# A client's LVI-076/077/078: with the docker daemon not answering, teardown of
# a tree with no compose file hung in `docker ps` past the caller's 600s Bash
# ceiling. down_within <secs> <args...> runs it under the test's own watchdog,
# so a regression fails here instead of hanging the suite.
down_within() {
  local secs="$1" pid t=0; shift
  "$SD/lv-docker-down.sh" "$@" >"$TEST_DIR/down.out" 2>&1 &
  pid=$!
  while kill -0 "$pid" 2>/dev/null && [ "$t" -lt "$((secs * 10))" ]; do sleep 0.1; t=$((t + 1)); done
  if kill -0 "$pid" 2>/dev/null; then
    pkill -P "$pid" 2>/dev/null; kill "$pid" 2>/dev/null; pkill -f "sleep 317" 2>/dev/null
    echo hung
  else
    echo returned
  fi
}
mv docker/docker-compose.yml "$TEST_DIR/compose.keep"
: > "$DOCKER_LOG"
assert_eq "no compose file and a hung daemon: teardown still returns" "returned" \
  "$(DOCKER_HANG=1 down_within 15 PLN-012-native)"
assert_eq "…without asking docker anything"           "0" "$(wc -l < "$DOCKER_LOG" | tr -d ' ')"
mv "$TEST_DIR/compose.keep" docker/docker-compose.yml
assert_eq "with a compose file, every docker call is bounded" "returned" \
  "$(DOCKER_HANG=1 LV_DOCKER_DOWN_TIMEOUT=1 LV_DOCKER_QUERY_TIMEOUT=1 down_within 20 PLN-012-native)"
has "…and it still reports the container stopped"     "$(cat "$TEST_DIR/down.out")" "Container demo-pln012 stopped"

# ═════════════════════════════════════════════════════════════════════════════
echo
echo "6. lv-wait-healthy.sh"
# The feature port is 8100 + the plan number. Pick a plan whose port is free.
n=""; for c in 3 7 13 17 23 29 31 37 41 43; do
  python3 -c "import socket,sys; s=socket.socket(); s.bind(('127.0.0.1',8100+$c))" 2>/dev/null && { n=$c; break; }
done
if [ -z "$n" ]; then
  echo "  - skipped: no free feature port in 8103-8143"
else
  kill "$SERVER_PID" 2>/dev/null; SERVER_PID=""; sleep 0.2
  serve_health $((8100 + n))
  git checkout -q -b "feature/PLN-$(printf '%03d' "$n")-probe"
  out=$("$SD/lv-wait-healthy.sh" 2>&1); rc=$?
  assert_eq "answers at the plan's own port"         "0" "$rc"
  has "and says where"                               "$out" "localhost:$((8100 + n))"
  git checkout -q develop
fi

# ═════════════════════════════════════════════════════════════════════════════
echo
echo "7. lv-docker-up.sh with no compose file (LVI-002)"
# A client with no Docker declared `local_start_command: dotnet run ...`; the
# tester ran compose anyway, failed, and offered "set up Docker" as the remedy.
n=""; for c in 47 53 59 61 67 71 73 79 83 89; do
  python3 -c "import socket,sys; s=socket.socket(); s.bind(('127.0.0.1',8100+$c))" 2>/dev/null && { n=$c; break; }
done
if [ -z "$n" ]; then
  echo "  - skipped: no free feature port in 8147-8189"
else
  N="$TEST_DIR/native" && mkdir -p "$N/www" && cd "$N" || exit 1
  git init -q -b develop . && git config user.email t@t && git config user.name T
  echo ok > www/health
  printf 'project_slug: "demo"\nlocal_start_command: "cd www && exec python3 -m http.server $FEATURE_PORT --bind 127.0.0.1"\n' > levain.yml
  git add -A && git commit -qm init && git checkout -q -b "feature/PLN-$(printf '%03d' "$n")-native"
  : > "$DOCKER_LOG"
  stage lv-docker-up.sh
  assert_eq "starts the declared command and exits 0"  "0" "$RC"
  assert_eq "on the plan's own port"                    "$((8100 + n))" "${FEATURE_PORT:-}"
  assert_eq "answers /health"                           "0" \
    "$(curl -fsS "http://127.0.0.1:$((8100 + n))/health" >/dev/null 2>&1; echo $?)"
  has "emits APP_LOG"                                   "${APP_LOG:-}" "lv-app-demo-pln0"
  assert_eq "never calls compose"                       "false" \
    "$(grep -q 'compose' "$DOCKER_LOG" && echo true || echo false)"
  assert_eq "a clean start: STARTUP_WARNINGS=0"          "0" "${STARTUP_WARNINGS:-}"
  has "…and says so"                                    "$(cat "$TEST_DIR/stage.err")" "startup log clean"
  "$SD/lv-docker-down.sh" >/dev/null 2>&1; sleep 0.3
  assert_eq "lv-docker-down.sh stops it"                "false" \
    "$(curl -fsS "http://127.0.0.1:$((8100 + n))/health" >/dev/null 2>&1 && echo true || echo false)"

  # A client's LVI-053: "restarted with Canvas__Enabled=false" had no supported
  # way to run, so the criterion went to the operator.
  printf 'project_slug: "demo"\nlocal_start_command: "cd www && echo set=[$Canvas__Enabled] && OWN=1 exec python3 -m http.server $FEATURE_PORT --bind 127.0.0.1"\n' > levain.yml
  stage lv-docker-up.sh
  stage lv-docker-up.sh --env "Canvas__Enabled=false x"
  assert_eq "--env restarts the app on the same port"   "0:$((8100 + n))" "$RC:${FEATURE_PORT:-}"
  has "…with the setting in its environment"            "$(cat "${APP_LOG:-/nonexistent}")" "set=\\[false x\\]"
  has "…and says it is not the project's own start"     "$(cat "$TEST_DIR/stage.err")" "not the project's own start"
  stage lv-docker-up.sh
  has "a plain run brings the project's own start back" "$(cat "${APP_LOG:-/nonexistent}")" "set=\\[\\]"
  stage lv-docker-up.sh --env OWN=2
  assert_eq "a key the command sets itself is refused"  "1" "$RC"
  has "…saying it would have no effect"                 "$(cat "$TEST_DIR/stage.err")" "would have no effect"
  stage lv-docker-up.sh --env PORT=1
  assert_eq "the port cannot be overridden"             "1" "$RC"
  stage lv-docker-up.sh --env nonsense
  assert_eq "--env without KEY=VALUE is refused"        "1" "$RC"
  "$SD/lv-docker-down.sh" >/dev/null 2>&1; sleep 0.2

  # A client's LVI-027: the served child outlived a group kill, and down said
  # "App … stopped" and "Container … stopped" over a port still answering. The
  # coordinator's LVI-039: a later session's $TMPDIR never found the pidfile.
  printf 'project_slug: "demo"\nlocal_start_command: "cd www && perl -e '"'"'setpgrp(0,0); exec @ARGV'"'"' python3 -m http.server $FEATURE_PORT --bind 127.0.0.1 & wait"\n' > levain.yml
  stage lv-docker-up.sh
  assert_eq "a run whose server leaves the group starts" "0" "$RC"
  down_out=$(TMPDIR="$TEST_DIR/other-session" "$SD/lv-docker-down.sh" 2>&1); sleep 0.3
  assert_eq "down from another session's TMPDIR stops its server too" "false" \
    "$(curl -fsS "http://127.0.0.1:$((8100 + n))/health" >/dev/null 2>&1 && echo true || echo false)"
  has "…and says the port is free"                    "$down_out" "port $((8100 + n)) free"
  assert_eq "…with no container claimed"              "false" \
    "$(printf '%s' "$down_out" | grep 'Container' >/dev/null && echo true || echo false)"

  # A client's LVI-025: a feature worktree whose branch changes the start
  # command runs its own, not develop's.
  printf 'project_slug: "demo"\nlocal_start_command: "cd www && exec python3 -m http.server $FEATURE_PORT --bind 127.0.0.1"\n' > levain.yml
  git add levain.yml && { git diff --cached --quiet || git commit -qm "native cmd"; }
  git worktree add -q -b "feature/PLN-$(printf '%03d' "$n")-wt" "$N/feature-branches/wt" HEAD
  cd "$N/feature-branches/wt" || exit 1
  printf 'project_slug: "demo"\nlocal_start_command: "cd www && echo tree-own-cmd && exec python3 -m http.server $FEATURE_PORT --bind 127.0.0.1"\n' > levain.yml
  git commit -qam "branch cmd"
  stage lv-docker-up.sh
  assert_eq "a worktree's app starts"                   "0" "$RC"
  has "…with the branch's own start command"           "$(cat "$TEST_DIR/stage.err")" "tree-own-cmd"
  "$SD/lv-docker-down.sh" >/dev/null 2>&1
  cd "$N" || exit 1
  # Called at the main checkout with the plan named, it started develop there
  # and the plan was judged on that (a client's LVI-071).
  pf="PLN-$(printf '%03d' "$n")-wt"
  git worktree move "$N/feature-branches/wt" "$N/feature-branches/$pf"
  stage lv-docker-up.sh "$pf"
  has "from the main checkout, the named plan's worktree is started" "$RC $(cat "${APP_LOG:-/nonexistent}")" "^0 .*tree-own-cmd"
  has "…saying so"                                      "$(cat "$TEST_DIR/stage.err")" "from its worktree"
  (cd "$N/feature-branches/$pf" && "$SD/lv-docker-down.sh" >/dev/null 2>&1)
  git worktree remove --force "$N/feature-branches/$pf" >/dev/null 2>&1

  # The coordinator's LVI-042: an app that answered /health while logging that
  # it served no data. The tester worked around it and passed the plan.
  cat > levain.yml <<'Y'
project_slug: "demo"
local_start_command: "printf 'info: App[0]\n      Now listening\ninfo: Db[20101]\n      Executed DbCommand\n      SELECT b.Error, b.Missing\nwarn: App.Bank[0]\n      Bank: /x/Content/bank missing, serving no items\n'; cd www && exec python3 -m http.server $FEATURE_PORT --bind 127.0.0.1"
Y
  stage lv-docker-up.sh
  assert_eq "a start that logs a warning still starts"   "0" "$RC"
  assert_eq "…STARTUP_WARNINGS counts it"                "1" "${STARTUP_WARNINGS:-}"
  assert_eq "…STARTUP_LOG holds it, level and message on one line" \
    "warn: App.Bank[0] Bank: /x/Content/bank missing, serving no items" "$(cat "${STARTUP_LOG:-/nonexistent}" 2>/dev/null)"
  has "…and prints it for the tester"                   "$(cat "$TEST_DIR/stage.err")" "serving no items"
  "$SD/lv-docker-down.sh" >/dev/null 2>&1; sleep 0.2

  # A client's LVI-004: dotnet's zero-count build summary was counted as a
  # warning and an error. A nonzero count still is one.
  cat > levain.yml <<'Y'
project_slug: "demo"
local_start_command: "printf 'Build succeeded.\n    0 Warning(s)\n    0 Error(s)\nBuild FAILED with 0 errors, 3 warnings\n'; cd www && exec python3 -m http.server $FEATURE_PORT --bind 127.0.0.1"
Y
  stage lv-docker-up.sh
  assert_eq "zero-count summaries are not warnings; a nonzero one is" "1" "${STARTUP_WARNINGS:-}"
  assert_eq "…and STARTUP_LOG holds only that one" \
    "Build FAILED with 0 errors, 3 warnings" "$(cat "${STARTUP_LOG:-/nonexistent}" 2>/dev/null)"
  "$SD/lv-docker-down.sh" >/dev/null 2>&1; sleep 0.2

  printf 'project_slug: "demo"\nlocal_start_command: "echo boom-from-app; exit 1"\n' > levain.yml
  stage lv-docker-up.sh
  assert_eq "a command that dies exits 1"               "1" "$RC"
  has "and shows its log"                               "$(cat "$TEST_DIR/stage.err")" "boom-from-app"

  # A client's LVI-037/039/041: `eval "$(lv-docker-up.sh)" && …` went on past a
  # failed start, because eval's status was the last KEY=value's.
  ev=$(eval "$("$SD/lv-docker-up.sh" 2>/dev/null)"; echo $?)
  assert_eq "the eval form fails with it"                "1" "$ev"

  # …and the port was held by another project's leftover server.
  printf 'project_slug: "demo"\nlocal_start_command: "cd www && exec python3 -m http.server $FEATURE_PORT --bind 127.0.0.1"\n' > levain.yml
  ( cd www && exec python3 -m http.server $((8100 + n)) --bind 127.0.0.1 ) >/dev/null 2>&1 &
  squatter=$!
  for _ in $(seq 1 50); do curl -fsS "http://127.0.0.1:$((8100 + n))/health" >/dev/null 2>&1 && break; sleep 0.1; done
  stage lv-docker-up.sh
  assert_eq "a port someone else holds exits 1"         "1" "$RC"
  has "and names the holder"                            "$(cat "$TEST_DIR/stage.err")" "PID $squatter"
  kill "$squatter" 2>/dev/null; wait "$squatter" 2>/dev/null; sleep 0.2

  # A client's LVI-052/053/059: the implement-commit hook left this worktree's
  # own dev server on the plan's port, and the tester refused it as a stranger.
  mkdir -p .claude
  sed -e 's|{{local_start_command}}||' \
      -e 's|{{local_deploy_command}}|cd www \&\& exec python3 -m http.server $PORT --bind 127.0.0.1|' \
      -e 's|{{local_stop_command}}||' -e 's|{{project_slug}}|demo|' \
      "$REPO_ROOT/templates/on-implement-commit.sh" > .claude/on-implement-commit.sh
  chmod +x .claude/on-implement-commit.sh
  FEATURE_PORT=$((8100 + n)) PORT=$((8100 + n)) .claude/on-implement-commit.sh deploy >/dev/null 2>&1
  for _ in $(seq 1 50); do curl -fsS "http://127.0.0.1:$((8100 + n))/health" >/dev/null 2>&1 && break; sleep 0.1; done
  hook_pg=$(tr -d '[:space:]' < .claude/local-env-run.pid 2>/dev/null)
  stage lv-docker-up.sh
  assert_eq "the worktree's own implement-commit server is replaced, not refused" "0" "$RC"
  has "…and the tester is told why"                     "$(cat "$TEST_DIR/stage.err")" "implement-commit environment"
  assert_eq "…the hook's run is gone"                    "false" \
    "$([ -n "$hook_pg" ] && kill -0 "$hook_pg" 2>/dev/null && echo true || echo false)"
  "$SD/lv-docker-down.sh" >/dev/null 2>&1; sleep 0.2

  # A client's LVI-068: a commit after lv-docker-up.sh started the hook's server
  # again, and teardown called the port STILL held by it.
  stage lv-docker-up.sh
  kill "$(cat "/tmp/lv-apps-$(id -u)/lv-app-$COMPOSE_PROJECT_NAME.pid")"; sleep 0.5
  FEATURE_PORT=$((8100 + n)) PORT=$((8100 + n)) .claude/on-implement-commit.sh deploy >/dev/null 2>&1
  for _ in $(seq 1 50); do curl -fsS "http://127.0.0.1:$((8100 + n))/health" >/dev/null 2>&1 && break; sleep 0.1; done
  assert_eq "the hook's server has the port"             "0" \
    "$(curl -fsS "http://127.0.0.1:$((8100 + n))/health" >/dev/null 2>&1; echo $?)"
  down_out=$("$SD/lv-docker-down.sh" 2>&1)
  has "down stops the implement-commit server too"       "$down_out" "Implement-commit environment for .* stopped"
  assert_eq "…and the port is free, not STILL held"      "false:false" \
    "$(curl -fsS "http://127.0.0.1:$((8100 + n))/health" >/dev/null 2>&1 && echo true || echo false):$(printf '%s' "$down_out" | grep 'STILL held' >/dev/null && echo true || echo false)"
  ( .claude/on-implement-commit.sh stop ) >/dev/null 2>&1
  rm -rf .claude

  # A client's LVI-055: the hook's detached `docker compose up --build -d` was
  # still building when lv-docker-up ran its own `up` on the same compose
  # project, and the two collided on the container name. The hook's run holds
  # no port yet, so own_env_release never saw it.
  mkdir -p .claude docker && compose_file > docker/docker-compose.yml
  sed -e 's|{{local_start_command}}||' -e 's|{{local_deploy_command}}|sleep 60|' \
      -e 's|{{local_stop_command}}||' -e 's|{{project_slug}}|demo|' \
      "$REPO_ROOT/templates/on-implement-commit.sh" > .claude/on-implement-commit.sh
  chmod +x .claude/on-implement-commit.sh
  FEATURE_PORT=$((8100 + n)) PORT=$((8100 + n)) .claude/on-implement-commit.sh deploy >/dev/null 2>&1
  hook_pg=$(tr -d '[:space:]' < .claude/local-env-run.pid 2>/dev/null)
  assert_eq "the hook's build-in-progress run is alive" "true" \
    "$(kill -0 -- "-$hook_pg" 2>/dev/null && echo true || echo false)"
  : > "$DOCKER_LOG"
  HOOK_PG=$hook_pg DOCKER_FAIL_UP=1 stage lv-docker-up.sh
  has "compose up ran"                                  "$(cat "$DOCKER_LOG")" "compose .* up --build -d"
  assert_eq "…only after the hook's run had stopped"    "false" \
    "$(grep -q HOOK_RUN_ALIVE_AT_UP "$DOCKER_LOG" && echo true || echo false)"
  has "…and the tester is told why"                     "$(cat "$TEST_DIR/stage.err")" "implement-commit environment is still running"
  assert_eq "…its idle watcher is gone too"             "false" "$([ -f .claude/local-env.pid ] && echo true || echo false)"
  kill -- "-$hook_pg" 2>/dev/null
  rm -rf .claude
  # LVI-053 with compose: the setting goes on every service, by a second file.
  : > "$DOCKER_LOG"
  DOCKER_FAIL_UP=1 stage lv-docker-up.sh --env 'A__B=q"\$x'
  has "--env with compose adds an override file to up"  "$(cat "$DOCKER_LOG")" "compose -f docker/docker-compose.yml -f [^ ]*env-override.yml .* up --build -d"
  assert_eq "…setting it, quoted, on each service"      "2" \
    "$(grep -cxF '      A__B: "q\"\\$$x"' "${TMPDIR:-/tmp}/lv-app-demo-pln$(printf '%03d' "$n").env-override.yml")"
  rm -rf docker

  printf 'project_slug: "demo"\nlocal_start_command: "docker compose -f docker/docker-compose.yml up -d"\n' > levain.yml
  stage lv-docker-up.sh
  assert_eq "a compose command with no compose file exits 3" "3" "$RC"

  printf 'project_slug: "demo"\n' > levain.yml
  stage lv-docker-up.sh
  assert_eq "no compose file and no command exits 3"     "3" "$RC"
  has "and names the key"                               "$(cat "$TEST_DIR/stage.err")" "local_start_command"
  git checkout -q develop
fi

echo
echo "================"
echo "Passed: $PASS   Failed: $FAIL"
[ "$FAIL" -eq 0 ]
