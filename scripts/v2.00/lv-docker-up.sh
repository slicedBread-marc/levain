#!/usr/bin/env bash
# lv-docker-up.sh [plan-folder-name] [--tunnel] [--env KEY=VALUE]...
# Starts a Docker container for a feature branch plan.
# If no plan folder given, derives from current branch name.
#
# A project with no docker/docker-compose.yml runs natively instead: its
# local_deploy_command (else local_start_command) from levain.yml, in the
# background, with FEATURE_PORT and PORT exported — the command must listen on
# that port. Stopped by lv-docker-down.sh. See "No Docker" below.
# Sets up port, project name, builds, waits for health, and provisions the
# test account the acceptance criteria will need.
#
#   --tunnel   also publish the container at a public HTTPS URL, for criteria
#              that need a real device. See "Device testing" below.
#   --env KEY=VALUE   (repeatable) restart the app, on the same port, with this
#              in its environment: for a criterion that names the setting
#              ("restarted with Canvas__Enabled=false"). Compose sets it on
#              every service. Run again without --env to get the project's own
#              start back. Never a way to make a broken start work (LVI-042).
#
# Output: FEATURE_PORT, COMPOSE_PROJECT_NAME, TEST_ACCOUNT, PUBLIC_URL,
#         APP_LOG (native only), STARTUP_LOG, STARTUP_WARNINGS (eval-friendly).
#         STARTUP_LOG holds the warning/error lines the app logged while
#         starting; see "Startup sanity" below (LVI-042).
# Exit 0 on healthy, 1 on timeout or a failed start, 3 no compose file and no
# local start command to use instead, or native Windows (Git Bash), where it
# needs WSL2 (LVI-105) and starts nothing.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# shellcheck source=lv-orch-lib.sh
source "$SCRIPT_DIR/lv-orch-lib.sh"
lv_wsl_only lv-docker-up.sh

plan_folder=""
want_tunnel=false
app_env=()
while [ $# -gt 0 ]; do
  case "$1" in
    --tunnel) want_tunnel=true; shift ;;
    --env)
      [[ "${2:-}" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]] || { echo "lv-docker-up: --env needs KEY=VALUE, got '${2:-}'" >&2; exit 1; }
      case "${2%%=*}" in
        PORT|FEATURE_PORT) echo "lv-docker-up: --env cannot change ${2%%=*}: the port is the plan's" >&2; exit 1 ;;
      esac
      app_env+=("$2"); shift 2 ;;
    -*) echo "Unknown option: $1" >&2; exit 1 ;;
    *)  plan_folder="$1"; shift ;;
  esac
done

if [ -z "$plan_folder" ]; then
  branch=$(git branch --show-current)
  plan_folder=$(echo "$branch" | sed 's|feature/||')
fi

# The plan's own code, wherever this was called from. At the develop root it
# served develop on the plan's port, and the plan was judged on that (a
# client's LVI-071).
plan_tree="$(wf_develop_root)/feature-branches/$plan_folder"
if [ -e "$plan_tree/.git" ] && [ "$(git rev-parse --show-toplevel 2>/dev/null)" != "$(cd "$plan_tree" && pwd -P)" ]; then
  echo "lv-docker-up: starting $plan_folder from its worktree, $plan_tree" >&2
  cd "$plan_tree"
fi

eval "$("$SCRIPT_DIR/lv-plan-port.sh" "$plan_folder")"

echo "FEATURE_PORT=$FEATURE_PORT"
echo "COMPOSE_PROJECT_NAME=$COMPOSE_PROJECT_NAME"
# For the scripts run after the eval: lv-headless-replay.sh reads it from the
# environment (a client's LVI-025).
echo "export FEATURE_PORT COMPOSE_PROJECT_NAME"

# `eval "$(lv-docker-up.sh)" && …` takes eval's status, which is the status of
# the last line it evaluated: an `X=value` that always succeeds. So a failed
# start read as up, and the chain went on to test nothing (a client's
# LVI-037/039/041). On any failure the last line on stdout is `(exit N)`,
# which makes the eval itself fail with this script's code.
trap 'rc=$?; [ "$rc" -eq 0 ] || echo "(exit $rc)"; exit "$rc"' EXIT

# port_holder — who is listening on FEATURE_PORT, or nothing. The port is
# 8100 + the plan's number in every project, so another project's plan of the
# same number (or a server it left running) can hold it. Compose then fails
# with "Ports are not available", and a native start answers /health from
# the wrong app. Name the holder rather than leave the tester to guess.
port_holder() {
  command -v lsof >/dev/null 2>&1 || return 0
  local pid cmd cwd
  for pid in $(lsof -nP -iTCP:"$FEATURE_PORT" -sTCP:LISTEN -t 2>/dev/null | sort -u | head -3); do
    cmd=$(lv_ps_command "$pid" | cut -c1-100)
    cwd=$(lsof -a -p "$pid" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p' | head -1)
    printf 'PID %s: %s%s\n' "$pid" "$cmd" "${cwd:+ (in $cwd)}"
  done
}
# own_env_release — free the port if this worktree's own implement-commit
# environment holds it. The post-commit hook (.claude/on-implement-commit.sh)
# starts the app on the plan's leased port after every implement( commit and
# leaves it up for an hour, orphaned once the implementer exits; the tester
# arrives minutes later and found the port busy — six plans in one day, each
# parked on a needs-input gate (a client's LVI-052/053/059). That server is
# this tree's, started from this tree's command, so it is replaced, as a
# restart replaces our own native run. Only when a holder's process group is
# the one the hook recorded: anything else is still refused and named.
own_env_release() {
  local root run_pid pgid pid
  root=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
  [ -x "$root/.claude/on-implement-commit.sh" ] || return 0
  [ -f "$root/.claude/local-env-run.pid" ] || return 0
  run_pid=$(tr -d '[:space:]' < "$root/.claude/local-env-run.pid")
  [ -n "$run_pid" ] || return 0
  command -v lsof >/dev/null 2>&1 || return 0
  for pid in $(lsof -nP -iTCP:"$FEATURE_PORT" -sTCP:LISTEN -t 2>/dev/null | sort -u); do
    pgid=$(lv_ps_pgid "$pid" | tr -d '[:space:]')
    if [ "$pgid" = "$run_pid" ]; then
      echo "lv-docker-up: port $FEATURE_PORT is held by this worktree's implement-commit environment (pgid $run_pid) — stopping it to start the plan's app" >&2
      ( cd "$root" && .claude/on-implement-commit.sh stop ) >&2 2>&1 || true
      for _ in 1 2 3 4 5 6 7 8 9 10; do
        [ -z "$(lsof -nP -iTCP:"$FEATURE_PORT" -sTCP:LISTEN -t 2>/dev/null)" ] && break
        sleep 0.5
      done
      return 0
    fi
  done
}
# own_env_settle — stop this worktree's implement-commit run if it is still
# going, whatever it holds. own_env_release only acts on a listener, but the
# hook's run is detached and can still be mid-`docker compose up --build`,
# holding no port yet: lv-docker-up then ran a second `up` on the same compose
# project beside it, and the two collided ("container name … is already in
# use", "Network …_default Error" — a client's LVI-055). The same holds for a
# native server still compiling. The run is this tree's own, started from this
# tree's command, so it is ended here rather than raced; our own `up --build`
# does the same work, and a cancelled build keeps its cache. Its idle watcher
# goes too, so it never runs the stop command over the app started below.
own_env_settle() {
  local root run_pid w
  root=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
  [ -f "$root/.claude/local-env-run.pid" ] || return 0
  run_pid=$(tr -d '[:space:]' < "$root/.claude/local-env-run.pid")
  case "$run_pid" in ''|*[!0-9]*) return 0 ;; esac
  kill -0 -- "-$run_pid" 2>/dev/null || return 0
  echo "lv-docker-up: this worktree's implement-commit environment is still running (pgid $run_pid) — stopping it so it does not race this start" >&2
  kill -TERM -- "-$run_pid" 2>/dev/null || true
  for _ in $(seq 1 20); do
    kill -0 -- "-$run_pid" 2>/dev/null || break
    sleep 0.5
  done
  kill -0 -- "-$run_pid" 2>/dev/null && { kill -KILL -- "-$run_pid" 2>/dev/null || true; }
  rm -f "$root/.claude/local-env-run.pid"
  if [ -f "$root/.claude/local-env.pid" ]; then
    w=$(tr -d '[:space:]' < "$root/.claude/local-env.pid")
    [ -n "$w" ] && { kill "$w" 2>/dev/null || true; }
    rm -f "$root/.claude/local-env.pid" "$root/.claude/local-env.timestamp"
  fi
  return 0
}
port_refuse() {
  echo "lv-docker-up: port $FEATURE_PORT is already in use, so this plan's app cannot start on it:" >&2
  printf '%s\n' "$1" | sed 's/^/      /' >&2
  echo "      The port is 8100 + the plan number in every project, so another project's plan" >&2
  echo "      of the same number collides. Stop that process if it is a leftover; it is not" >&2
  echo "      this plan's to kill if it belongs to another project's live work." >&2
  exit 1
}

# ASP.NET Core (and similar) host filtering rejects any request whose Host
# header isn't in AllowedHosts — the tunnel origin and a LAN IP alike, since
# neither is 'localhost' nor a production hostname. A tunnel is pointless if
# the app 400s every request that reaches it through it, so --tunnel asks
# for a permissive value here. A project's docker-compose.yml opts in with
# e.g. `environment: - AllowedHosts=${FEATURE_ALLOWED_HOSTS:-}` (WFI-007).
if $want_tunnel; then
  FEATURE_ALLOWED_HOSTS="*"
else
  FEATURE_ALLOWED_HOSTS=""
fi

# ── No Docker ─────────────────────────────────────────────────────────────
#
# This used to assume docker/docker-compose.yml unconditionally. A client with
# no Docker at all — levain.yml's local_start_command a plain `dotnet run` —
# had its unattended tester fail the compose step, skip every browser
# criterion, and open a manual-test gate whose remedy was "set up Docker"
# (a client's LVI-002). The command the project already declared for local
# runs is the one to use. It is eval'd in the worktree, in its own process
# group (so `dotnet run`'s child app dies with it), logging to APP_LOG.
own_env_settle
native_pidfile="$(wf_app_run_dir)/lv-app-$COMPOSE_PROJECT_NAME.pid"
if [ ! -f docker/docker-compose.yml ]; then
  # The start command is the tree's own: a feature branch that changes it runs
  # its change. Pipeline settings stay develop's; how this tree's app starts is
  # part of the tree (a client's LVI-025: a branch's sync-prefixed command was
  # replaced by develop's, so the plan's design never ran).
  tree_root=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
  lv_has_config "$tree_root" || tree_root=$(wf_develop_root)
  start_cmd=$(LV_CFG_ROOT="$tree_root" wf_cfg local_deploy_command "")
  [ -n "$start_cmd" ] || start_cmd=$(LV_CFG_ROOT="$tree_root" wf_cfg local_start_command "")
  case "$start_cmd" in
    "")
      echo "lv-docker-up: no docker/docker-compose.yml and no local_start_command in levain.yml — nothing to start." >&2
      echo "      Set local_start_command to what runs the app on \$FEATURE_PORT, e.g." >&2
      echo "      \"dotnet run --project src/App --urls http://localhost:\$FEATURE_PORT\"" >&2
      exit 3 ;;
    *docker\ compose*|*docker-compose*)
      echo "lv-docker-up: levain.yml's start command runs compose, but this tree has no docker/docker-compose.yml." >&2
      echo "      Either the branch predates the compose file, or the command is wrong for this project." >&2
      exit 3 ;;
  esac
  # An assignment inside the command beats the environment, so the override
  # would be ignored and the criterion judged on the ordinary app.
  for kv in ${app_env[@]+"${app_env[@]}"}; do
    if [[ "$start_cmd" =~ (^|[^A-Za-z0-9_])"${kv%%=*}=" ]]; then
      echo "lv-docker-up: the start command sets ${kv%%=*} itself, so --env $kv would have no effect: $start_cmd" >&2
      exit 1
    fi
  done
  # A restart (after an edit) replaces the previous run, never stacks on it.
  "$SCRIPT_DIR/lv-docker-down.sh" "$plan_folder" --native-only >/dev/null 2>&1 || true
  own_env_release
  holder=$(port_holder)
  [ -z "$holder" ] || port_refuse "$holder"
  app_log="${TMPDIR:-/tmp}/lv-app-$COMPOSE_PROJECT_NAME.log"
  : > "$app_log"
  echo "lv-docker-up: no compose file — starting natively: $start_cmd" >&2
  FEATURE_PORT=$FEATURE_PORT PORT=$FEATURE_PORT FEATURE_ALLOWED_HOSTS=$FEATURE_ALLOWED_HOSTS \
    env ${app_env[@]+"${app_env[@]}"} nohup perl -e 'setpgrp(0, 0); exec "bash", "-c", $ARGV[0]' "$start_cmd" >>"$app_log" 2>&1 </dev/null &
  echo $! > "$native_pidfile"
  echo "$FEATURE_PORT" > "${native_pidfile%.pid}.port"
  wf_emit APP_LOG "$app_log"

  # A native start may compile first, so it gets longer than a container.
  wait_s=$(wf_cfg localStartWait 120)
  healthy=false
  for _ in $(seq 1 "$wait_s"); do
    if curl -s "http://localhost:$FEATURE_PORT/health" >/dev/null 2>&1; then healthy=true; break; fi
    kill -0 "$(cat "$native_pidfile")" 2>/dev/null || break
    sleep 1
  done
  if ! $healthy; then
    echo "lv-docker-up: the app did not answer http://localhost:$FEATURE_PORT/health — last lines of $app_log:" >&2
    tail -20 "$app_log" | sed 's/^/      /' >&2
    echo "      The command must listen on \$FEATURE_PORT (exported, and as PORT) and serve /health." >&2
    "$SCRIPT_DIR/lv-docker-down.sh" "$plan_folder" --native-only >/dev/null 2>&1 || true
    exit 1
  fi
  echo "✓ App is ready at http://localhost:$FEATURE_PORT" >&2
fi

# Start the container (stderr so eval callers only get KEY=VALUE on stdout)
#
# ── Self-healing on 'no space left on device' ──────────────────────────────
#
# Docker Desktop's VM disk is a fixed cap shared by every concurrent build the
# orchestrator dispatches across active plans, independent of host disk space
# — so a build here can fail transiently under pipeline concurrency and clear
# up again by the time anyone looks. Without this, that ENOSPC went straight
# to a needs-input gate parked for a human, twice on the same project within a
# day, each time fixed by hand with nothing more than `docker system prune -f`
# (client-e's WFI-019). So: on that specific failure, prune once and retry,
# bounded, before surfacing anything.
#
# `dockerRetry.maxAttempts` in levain.yml overrides the default (2);
# the default keeps a client that has never set it self-healing from day one.
max_attempts=$(wf_cfg dockerRetry.maxAttempts 2)
attempt=1
# Our own containers from an earlier run hold the port legitimately: compose
# replaces them. Anything else holding it makes `up` fail on the bind.
if [ -f docker/docker-compose.yml ] \
   && [ -z "$(docker ps -q --filter "label=com.docker.compose.project=$COMPOSE_PROJECT_NAME" 2>/dev/null)" ]; then
  own_env_release
  holder=$(port_holder)
  [ -z "$holder" ] || port_refuse "$holder"
fi
compose_files=(-f docker/docker-compose.yml)
if [ -f docker/docker-compose.yml ] && [ "${#app_env[@]}" -gt 0 ]; then
  # Compose passes a caller's environment to interpolation only, so the
  # override is a second file that sets it on every service.
  env_file="${TMPDIR:-/tmp}/lv-app-$COMPOSE_PROJECT_NAME.env-override.yml"
  services=$(docker compose -f docker/docker-compose.yml -p "$COMPOSE_PROJECT_NAME" config --services 2>/dev/null) || services=""
  [ -n "$services" ] || { echo "lv-docker-up: could not list the compose services to set --env on" >&2; exit 1; }
  {
    echo "services:"
    for svc in $services; do
      printf '  %s:\n    environment:\n' "$svc"
      for kv in "${app_env[@]}"; do
        # A YAML double-quoted string; $$ is a literal $ to compose.
        v=${kv#*=}; v=${v//\\/\\\\}; v=${v//\"/\\\"}; v=${v//\$/\$\$}
        printf '      %s: "%s"\n' "${kv%%=*}" "$v"
      done
    done
  } > "$env_file"
  compose_files+=(-f "$env_file")
fi
while [ -f docker/docker-compose.yml ]; do
  if compose_out=$(FEATURE_PORT=$FEATURE_PORT FEATURE_ALLOWED_HOSTS=$FEATURE_ALLOWED_HOSTS docker compose \
       "${compose_files[@]}" \
       -p "$COMPOSE_PROJECT_NAME" \
       up --build -d 2>&1); then
    printf '%s\n' "$compose_out" >&2
    break
  fi
  printf '%s\n' "$compose_out" >&2
  case "$compose_out" in
    *"no space left on device"*)
      if [ "$attempt" -ge "$max_attempts" ]; then
        echo "lv-docker-up: 'no space left on device' persisted after $attempt attempt(s) — pruning did not recover enough room" >&2
        exit 1
      fi
      echo "lv-docker-up: 'no space left on device' — pruning and retrying ($attempt/$max_attempts)" >&2
      docker system prune -f >&2 || true
      docker builder prune -f >&2 || true
      attempt=$((attempt + 1))
      ;;
    *) exit 1 ;;
  esac
done

# Wait for health (the native path waited already)
[ -f docker/docker-compose.yml ] && "$SCRIPT_DIR/lv-wait-healthy.sh" >&2

if [ "${#app_env[@]}" -gt 0 ]; then
  echo "lv-docker-up: started with ${app_env[*]} — not the project's own start. Run again without --env before any other criterion." >&2
fi

# ── Startup sanity ────────────────────────────────────────────────────────
#
# Healthy is not working. A client's app, started with its own
# local_start_command, answered /health and logged
#     warn: …ItemBank[0]
#           Bank: …/Content/bank missing, serving no items
# so every visitor saw "No questions are ready today". The tester restarted it
# with an env override, passed the plan on that, and filed the defect as a
# harness issue nobody read as a product bug (the coordinator's LVI-042). So
# the app is asked for / once — services built on first use log then too — and
# its log so far is scanned for warning and error lines. They go to
# STARTUP_LOG (one per line; a .NET level line is joined to the message
# under it), STARTUP_WARNINGS counts them, and /lv-test records them in
# test-progress.md as STARTUP_RESULT, where they feed the verdict.
startup_src="${app_log:-}"
curl -s -o /dev/null --max-time 10 "http://localhost:$FEATURE_PORT/" 2>/dev/null || true
sleep 1
if [ -f docker/docker-compose.yml ]; then
  startup_src="${TMPDIR:-/tmp}/lv-app-$COMPOSE_PROJECT_NAME.compose.log"
  docker compose -f docker/docker-compose.yml -p "$COMPOSE_PROJECT_NAME" logs --no-color \
    > "$startup_src" 2>/dev/null || true
fi
startup_log="${TMPDIR:-/tmp}/lv-app-$COMPOSE_PROJECT_NAME.startup"
: > "$startup_log"
if [ -n "$startup_src" ] && [ -f "$startup_src" ]; then
  awk '
    function flush() { if (held != "") { print held; held = "" } }
    {
      line = $0; l = tolower(line)
      if (held != "" && line ~ /^[ \t]+[^ \t]/) { sub(/^[ \t]+/, "", line); print held " " line; held = ""; next }
      flush()
      # An informational entry and its indented lines, whatever words they
      # hold: a query that selects a column named Error is not an error
      # (LVI-073, from a client).
      if (quiet && line ~ /^[ \t]+[^ \t]/) next
      quiet = (l ~ /^[^a-z]*(info|dbug|trce|debug|trace)(rmation)?: /)
      if (quiet) next
      if (l ~ /(^|[^a-z])(warn|fail|crit|error): /) { held = $0; next }
      # A count of zero names a level without reporting one: dotnet build
      # ends "    0 Warning(s)" / "    0 Error(s)", and those two lines were
      # STARTUP_WARNINGS=2 on a clean start (LVI-004, from a client).
      gsub(/(^|[^0-9.])0 (warnings?|errors?|failures?|failed)(\(s\))?/, " ", l)
      if (l ~ /(^|[^a-z])(warn|warning|error|errors|fail|failed|failure|fatal|crit|critical|exception|missing|panic|traceback|unhandled)([^a-z]|$)/) print $0
    }
    END { flush() }
  ' "$startup_src" | head -50 > "$startup_log" || true
fi
startup_n=$(grep -c . "$startup_log" 2>/dev/null || true)
wf_emit STARTUP_LOG "$startup_log"
wf_emit STARTUP_WARNINGS "${startup_n:-0}"
if [ "${startup_n:-0}" -gt 0 ]; then
  echo "lv-docker-up: the app logged ${startup_n} warning/error line(s) while starting — record them as STARTUP_RESULT (lv-test step 3):" >&2
  sed 's/^/      /' "$startup_log" >&2
else
  echo "lv-docker-up: startup log clean (no warning or error lines)" >&2
fi

# ── Test account ──────────────────────────────────────────────────────────
#
# A fresh container is empty by design, and an app worth testing usually
# refuses to invent a default login for one — correctly, since a seeded default
# password on any reachable host is a standing compromise. The consequence
# landed on the tester: client-a's WFI-072 handed a human a URL for a
# container with no account and no way to make one from the UI, and every
# criterion behind the login was unreachable. Nothing in the skill, the plan or
# this script's output mentioned it. The suspicion the reporter raised is the
# expensive part — earlier runs almost certainly recorded criteria as passed or
# skipped that nobody could have executed.
#
# So provisioning is part of bringing the app up, not a thing the tester is
# expected to reverse-engineer from Program.cs. Both keys are optional: a
# project with no login sets neither and nothing changes.
#
#   test_account_command: eval'd here with FEATURE_PORT and
#                         COMPOSE_PROJECT_NAME exported. Must be idempotent —
#                         it runs on every container start.
#   test_account_note:    what the tester needs in order to sign in, e.g.
#                         "sign in with dev@example.com / <password>". Read
#                         with wf_cfg_text, so a `|` block scalar works — a
#                         sign-in recipe is prose and is routinely several
#                         paragraphs. client-b wrote fifteen lines there and
#                         wf_cfg answered empty, so a tester opened a
#                         needs-input gate asking what the file already said,
#                         for the third time (WFI-021). The COMMAND stays
#                         single-line: WFI-016 is what happens when a block
#                         opener is run as a command.
account_cmd=$(wf_cfg test_account_command "")
account_note=$(wf_cfg_text test_account_note "")

if [ -n "$account_cmd" ]; then
  export FEATURE_PORT COMPOSE_PROJECT_NAME
  if eval "$account_cmd" >&2; then
    :
  else
    echo "lv-docker-up: test_account_command failed — the app is up but may have no account to sign in as" >&2
  fi
fi

wf_emit TEST_ACCOUNT "$account_note"

if [ -n "$account_note" ]; then
  # Printed on its own lines: the note may be a multi-line recipe, and the
  # author's line breaks are its formatting.
  printf 'lv-docker-up: test account —\n%s\n' "$account_note" >&2
elif [ -n "$account_cmd" ]; then
  echo "lv-docker-up: test account provisioned (set test_account_note in levain.yml to print the credentials here)" >&2
fi

# ── Device testing ────────────────────────────────────────────────────────
#
# The container publishes plain HTTP on a local port, which is right for
# everything a browser on this machine can test and wrong for everything a
# phone can.
#
# The reason is not reachability — a LAN IP is reachable. It is that a session
# cookie set with `Secure` is stored on `http://localhost`, which browsers
# treat as a trustworthy origin, and silently DROPPED on `http://<lan-ip>`,
# which they do not. So the phone POSTs the login, gets HTTP 200, discards the
# cookie, reloads unauthenticated, and shows no error anywhere. client-a's
# PLN-006 criterion 9 (one-handed phone usability) was untestable for exactly
# this reason and was only completed by hand-rolling a cloudflared tunnel
# outside the harness (WFI-113). Every `#### Manual` criterion that needs a
# real device sits behind this.
#
# --tunnel puts an HTTPS origin in front of the same container, so `Secure`
# cookies are stored and the criterion is reachable. It is opt-in: it publishes
# a development build to a public URL, which is a deliberate act.
#
#   tunnel_command: from levain.yml. Runs with FEATURE_PORT exported
#                   and must print a URL on stdout or stderr. Defaults to a
#                   cloudflared quick tunnel, which needs no account.
if $want_tunnel; then
  # The permissive AllowedHosts value set above only reaches the app if the
  # project's own compose file passes it through (WFI-007's opt-in line).
  # Without it, --tunnel used to report a device URL that 400ed on every
  # request with no warning anywhere — the tester had to root-cause ASP.NET
  # host filtering by hand (client-f's WFI-010). This is a static check, not
  # proof the app enforces host filtering at all (it may not, e.g. non-.NET
  # stacks), so it warns rather than blocking the tunnel.
  if [ -f docker/docker-compose.yml ] && ! grep -q 'FEATURE_ALLOWED_HOSTS' docker/docker-compose.yml; then
    echo "lv-docker-up: docker/docker-compose.yml has no FEATURE_ALLOWED_HOSTS passthrough — if the app enforces host" >&2
    echo "      filtering (e.g. ASP.NET's AllowedHosts), the tunnel origin will 400 on every request. Add e.g." >&2
    echo "      'environment: - AllowedHosts=\${FEATURE_ALLOWED_HOSTS:-}' to docker/docker-compose.yml to opt in (WFI-007)." >&2
  fi

  tunnel_cmd=$(wf_cfg tunnel_command "cloudflared tunnel --url http://localhost:\$FEATURE_PORT")
  tunnel_bin=$(printf '%s' "$tunnel_cmd" | awk '{print $1}')

  if ! command -v "$tunnel_bin" >/dev/null 2>&1; then
    echo "lv-docker-up: --tunnel needs '$tunnel_bin', which is not installed." >&2
    echo "      Install it (macOS: brew install cloudflared), or set tunnel_command in levain.yml." >&2
    echo "      Without it, device criteria cannot be tested: a Secure cookie is dropped on http://<lan-ip>," >&2
    echo "      so the phone signs in, gets a 200, and reloads logged out with no error shown (WFI-113)." >&2
    wf_emit PUBLIC_URL ""
  else
    tunnel_log="${TMPDIR:-/tmp}/wf-tunnel-$COMPOSE_PROJECT_NAME.log"
    tunnel_pidfile="${TMPDIR:-/tmp}/wf-tunnel-$COMPOSE_PROJECT_NAME.pid"
    : > "$tunnel_log"
    export FEATURE_PORT
    nohup bash -c "$tunnel_cmd" >>"$tunnel_log" 2>&1 </dev/null &
    echo $! > "$tunnel_pidfile"

    # Quick tunnels print their hostname a second or two after start.
    #
    # The exclusion below must anchor on the whole host, not do a plain
    # substring match: cloudflared also prints a Terms-of-Service link to
    # cloudflare.com itself before the tunnel URL, and a naive
    # `grep -v 'cloudflare.com'` matches that AND the real tunnel host,
    # because "trycloudflare.com" contains "cloudflare.com" as a substring.
    # That silently discarded every quick-tunnel URL and made this loop
    # report "no URL within 30s" even though the URL was in the log the
    # whole time (WFI-005, WFI-006).
    public_url=""
    for _ in $(seq 1 30); do
      public_url=$(grep -oE 'https://[a-zA-Z0-9.-]+\.[a-z]+' "$tunnel_log" 2>/dev/null \
                     | grep -vE '^https://([a-zA-Z0-9-]+\.)*(cloudflare|argotunnel)\.com$' \
                     | head -1 || true)
      [ -n "$public_url" ] && break
      sleep 1
    done

    if [ -n "$public_url" ]; then
      echo "lv-docker-up: device URL — $public_url (HTTPS, so Secure cookies work; tunnel log: $tunnel_log)" >&2
    else
      echo "lv-docker-up: tunnel started but printed no URL within 30s — see $tunnel_log" >&2
    fi
    wf_emit PUBLIC_URL "$public_url"
  fi
else
  wf_emit PUBLIC_URL ""
fi
