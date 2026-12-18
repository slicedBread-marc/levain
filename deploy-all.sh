#!/bin/bash
#
# deploy-all.sh [--stop-daemons] [--force] [--publish-only]
#
# Installs this library into every client the project-registry hook lists
# (deployments.txt in this directory, unless a pack supplies the registry).
#
# DEPLOYING UNDER A RUNNING DAEMON IS SAFE AS OF v9.0.0
#
# It was not before. install.sh rewrote scripts/v*/ and .claude/skills/lv-*/ in
# place; an orchestrator daemon sweeps out of those same directories every 60s
# and re-reads lv-orchestrate.sh and lv-orch-lib.sh as it goes, so a sweep
# landing inside the write window read a half-replaced script folder. Nothing
# errored at deploy time; what it produced was confusing dispatch behaviour an
# hour later, attributed to anything but the deploy. The 8.3.0 → 8.6.0 deploy
# ran with client-b' daemon live and survived, which was luck (coordinator WFI-003).
#
# So this used to refuse. It no longer needs to: a deploy now builds into
# scripts/gen/<build id>/ — a directory nothing resolves until it is complete —
# and publishes it by rewriting one line in scripts/current. Every other
# generated file is written through a temp-and-rename. A sweep sees either the
# whole old harness or the whole new one. docs/atomic-deploy.md.
#
#   (default)         deploy, daemons and all
#   --stop-daemons    stop them, deploy, then restart exactly the ones that
#                     were stopped. Nothing needs this for the script folder
#                     any more; it remains for a change a daemon caches beyond
#                     it, and for anyone who wants a cold start.
#   --publish-only    run only the library-publish hook: no client is touched,
#                     no sync commit is written (a client's LVI-080).
#   --force           deploy to every client even when the change since the
#                     last deploy is publish-only (below).
#
# PUBLISH-ONLY CHANGES (a client's LVI-080)
#
# A fix that touches only tests/, .github/, docs/, CHANGELOG.md or VERSION
# changes nothing a client runs, but a deploy still wrote a harness sync
# commit into every client. With no flag, when every path changed since the
# last full deploy (its commit is in .last-deployed, gitignored) is one of
# those, this says so and publishes only. VERSION still bumps, because the
# public tag needs it. Clients keep the previous version string, which is
# accurate. No record, or a record git cannot resolve, means a full deploy.
# LV_DEPLOY_RECORD names the record file; a run with LV_DEPLOYMENTS (the
# test seam) neither reads nor writes the default one.
#
# The live-daemon scan below is kept as REPORTING. Knowing which clients were
# dispatching during a deploy is worth a line of output even when it is safe —
# and it stays truthful for a client whose harness is broken, half-deployed or
# too old to answer, because it reads the pidfile rather than asking.
#
set -euo pipefail

# Pre-14.0.0 environment names: each WF_* still seeds its LV_* counterpart
# unless that is set already, so shell profiles and daemons started before the
# rename keep working.
for _wf in $(compgen -e | grep '^WF_' || true); do
  _lv="LV_${_wf#WF_}"; [ -n "${!_lv+x}" ] || export "$_lv=${!_wf}"
done; unset _wf _lv

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB_ROOT="$SCRIPT_DIR"
# The client list (LVI-013): the project-registry hook — deployments.txt in
# this library by default, the owner's pack when one implements it.
# LV_DEPLOYMENTS names a file to read instead, and wins over any pack: it is
# the test suite's seam, so a test never walks the real clients.
registry() {
  if [ -n "${LV_DEPLOYMENTS:-}" ]; then
    [ -f "$LV_DEPLOYMENTS" ] || return 0
    sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "$LV_DEPLOYMENTS" | grep -v '^#' | grep -v '^$' || true
  else
    CLAUDE_PROJECT_DIR="$LIB_ROOT" LV_LIBRARY="$LIB_ROOT" "$LIB_ROOT/scripts/v2.00/lv-hook.sh" project-registry </dev/null
  fi
}
VERSION_FILE="$SCRIPT_DIR/VERSION"

# Colors
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m'

stop_daemons=false
force=false
publish_only=false
while [ $# -gt 0 ]; do
    case "$1" in
        --stop-daemons) stop_daemons=true; shift ;;
        --force)        force=true; shift ;;
        --publish-only) publish_only=true; shift ;;
        -h|--help)      sed -n '2,/^set -euo pipefail/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "deploy-all.sh: unknown option '$1' — see --help" >&2; exit 1 ;;
    esac
done

current=$(cat "$VERSION_FILE" 2>/dev/null | tr -d '[:space:]' || echo "unknown")

echo "Levain deploy-all"
echo "=========================="
echo ""
echo "Deploying workflow v$current"
echo ""

# ── Publish (the coordinator's LVI-087) ──────────────────────────────────────
#
# Every green deploy publishes, so the public copy always equals what clients
# run, and only what was deployed is ever published: a deploy that reached no
# client, or failed in any, publishes nothing. Before this only a blind sweep
# and the rack's `U` called the hook, so a library session that ran this script
# itself left the public copy behind until the next sweep. The publisher is the
# library-publish hook (docs/extension-hooks.md): exit 3, "no publisher", stays
# silent; any other failure is reported and never fails the deploy, which has
# already landed. Tags and Releases are made on the public side
# (.github/workflows/release.yml). A caller that publishes for itself after
# this script returns (lv-library-sweep.sh, the rack's `U`) sets
# LV_DEPLOY_NO_PUBLISH=1, so one deploy is published once.
publish_library() {
    [ "${LV_DEPLOY_NO_PUBLISH:-}" != 1 ] || return 0
    local prc=0 pout
    pout=$(CLAUDE_PROJECT_DIR="$SCRIPT_DIR" LV_LIBRARY="$SCRIPT_DIR" \
        "$SCRIPT_DIR/scripts/v2.00/lv-hook.sh" library-publish "$SCRIPT_DIR" 2>&1 < /dev/null) || prc=$?
    case "$prc" in
        0) printf '%s\n' "$pout" | sed -e '/^$/d' -e 's/^/  /'
           echo -e "${GREEN}Published v$current${NC}" ;;
        3) ;;
        *) printf '%s\n' "$pout" | sed -e '/^$/d' -e 's/^/  /'
           echo -e "${YELLOW}Publish failed (exit $prc) — the deploy stands; publish again with the library-publish hook${NC}" ;;
    esac
}

# ── Publish-only (a client's LVI-080) ────────────────────────────────────────
if [ -n "${LV_DEPLOY_RECORD:-}" ]; then
    DEPLOY_RECORD="$LV_DEPLOY_RECORD"
elif [ -z "${LV_DEPLOYMENTS:-}" ]; then
    DEPLOY_RECORD="$SCRIPT_DIR/.last-deployed"
else
    DEPLOY_RECORD=""
fi

publish_only_change() {
    # publish_only_change — exit 0 when every path changed since the recorded
    # deploy (committed, uncommitted or untracked) is publish-only.
    local last changed
    [ -n "$DEPLOY_RECORD" ] && [ -f "$DEPLOY_RECORD" ] || return 1
    last=$(tr -d '[:space:]' < "$DEPLOY_RECORD")
    git -C "$SCRIPT_DIR" rev-parse --verify --quiet "$last^{commit}" >/dev/null 2>&1 || return 1
    changed=$( { git -C "$SCRIPT_DIR" diff --name-only "$last" --; \
                 git -C "$SCRIPT_DIR" ls-files --others --exclude-standard -- scripts skills templates claude-md githooks install install.sh; } 2>/dev/null | grep . ) || return 1
    ! printf '%s\n' "$changed" | grep -vE '^(tests/|\.github/|docs/|CHANGELOG\.md$|VERSION$)' >/dev/null
}

if ! $publish_only && ! $force && publish_only_change; then
    echo -e "${YELLOW}Only tests/, .github/, docs/, CHANGELOG.md or VERSION changed since the last deploy${NC}"
    echo -e "${YELLOW}($(cut -c1-7 "$DEPLOY_RECORD")) — publishing only. --force deploys to every client.${NC}"
    echo ""
    publish_only=true
fi

if $publish_only; then
    LOCAL_ERRORS=0
    publish_library
    exit 0
fi

# ── Live daemons ─────────────────────────────────────────────────────────────

# Read the client list once; every pass below walks the same array.
CLIENTS=()
CLIENT_LIST=$(registry) || { echo -e "${RED}The project-registry hook failed — deploying nowhere.${NC}" >&2; exit 1; }
while IFS= read -r project_path; do
    [ -n "$project_path" ] && CLIENTS+=("$project_path")
done <<< "$CLIENT_LIST"

daemon_live() {
    # daemon_live <project_path> — echo the pid and return 0 if one is running.
    local p="$1" pidfile pid
    pidfile="$p/.claude/orchestrator/daemon.pid"
    [ -f "$pidfile" ] || return 1
    pid=$(tr -d '[:space:]' < "$pidfile" 2>/dev/null || echo "")
    [ -n "$pid" ] || return 1
    kill -0 "$pid" 2>/dev/null || return 1
    printf '%s' "$pid"
}

LIVE=()
for p in "${CLIENTS[@]+"${CLIENTS[@]}"}"; do
    [ -d "$p" ] || continue
    if pid=$(daemon_live "$p"); then
        LIVE+=("$p")
        echo -e "${YELLOW}daemon live${NC} in $p (PID $pid)"
    fi
done

# A retried deploy must not lose the record: --stop-daemons run twice would
# otherwise find nothing running the second time, rewrite the record empty, and
# turn the restore into a no-op that leaves every daemon off (coordinator WFI-003).
SUSPEND_STATE="${LV_SUSPEND_STATE:-$SCRIPT_DIR/.deploy-suspended-daemons}"

if [ "${#LIVE[@]}" -gt 0 ]; then
    if $stop_daemons; then
        for p in "${LIVE[@]}"; do
            echo "  stopping daemon in $p"
            (cd "$p" && scripts/lv-exec.sh lv-orchestrate.sh --stop) || \
                echo -e "  ${RED}could not stop the daemon in $p${NC}"
            grep -qxF "$p" "$SUSPEND_STATE" 2>/dev/null || echo "$p" >> "$SUSPEND_STATE"
        done
        echo ""
    else
        # Reported, not refused. Each of these keeps sweeping the build it
        # already resolved, and takes the new one on its next dispatch.
        echo "  ${#LIVE[@]} daemon(s) left running — they pick up the new build on their next sweep."
        echo ""
    fi
fi

# ── Local deployments ────────────────────────────────────────────────────────

if [ "${#CLIENTS[@]}" -eq 0 ]; then
    echo -e "${YELLOW}The project registry is empty (no deployments.txt, and no pack supplies one).${NC}"
    echo "Create it with one project path per line:"
    echo "  echo \"/path/to/your/project\" >> deployments.txt"
    echo ""
else
    LOCAL_COUNT=0
    LOCAL_ERRORS=0

    for project_path in "${CLIENTS[@]}"; do
        echo "→ $project_path"

        if [ ! -d "$project_path" ]; then
            echo -e "  ${RED}Directory not found — skipping${NC}"
            ((LOCAL_ERRORS++)) || true
            continue
        fi

        if bash "$SCRIPT_DIR/install.sh" "$project_path"; then
            echo -e "  ${GREEN}Updated to v$current${NC}"
            ((LOCAL_COUNT++)) || true
        else
            echo -e "  ${RED}Failed${NC}"
            ((LOCAL_ERRORS++)) || true
        fi

        echo ""
    done

    echo -e "${GREEN}Local: $LOCAL_COUNT updated${NC}"
    [ "$LOCAL_ERRORS" -gt 0 ] && echo -e "${RED}       $LOCAL_ERRORS failed${NC}"
    echo ""
fi

# ── Restore the daemons this deploy stopped ──────────────────────────────────
#
# Exactly the ones recorded, and only after every client has been written —
# restarting one early would put a fresh daemon back onto a harness the loop
# has not finished replacing.
RESTART_FRAGILE=false
if [ -s "$SUSPEND_STATE" ]; then
    echo "Restarting the daemon(s) this deploy stopped:"
    while IFS= read -r p; do
        [ -n "$p" ] && [ -d "$p" ] || continue
        if daemon_live "$p" >/dev/null; then
            echo "  $p — already running again, left alone"
            continue
        fi
        log="$p/.claude/orchestrator/daemon.log"
        # A new SESSION where one can be had, not just nohup. nohup only blocks
        # SIGHUP; the restarted daemon stays in this script's process group, so
        # whatever tears that group down later takes the daemon with it. Running
        # this deploy from an agent's shell is exactly that case — the daemon
        # restored here was killed nine minutes on, when the tool call that ran
        # the deploy was reaped, long after the check below had passed.
        #
        # THE REDIRECTION AND THE `exec` BELONG TO THE SUBSHELL, NOT THE DAEMON.
        # `( cd … && nohup daemon >>log 2>&1 & )` looks equivalent and is not:
        # the forked subshell does not exit after starting the background job,
        # it lingers for the daemon's whole life holding the fds it inherited —
        # this script's stdout and stderr. Unredirected that is invisible; run
        # `deploy-all.sh | tail`, or from any wrapper that reads our output to
        # EOF, and the reader blocks until the daemon exits. The command
        # returned, and the terminal still hung (measured: a 15s stub daemon
        # held a `| cat` for exactly 15s). Backgrounding the whole subshell
        # with all three descriptors pointed away, and `exec`ing so no shell is
        # left behind at all, is what actually detaches it.
        if command -v setsid >/dev/null 2>&1; then
            ( cd "$p" && exec setsid nohup scripts/lv-exec.sh lv-orchestrate.sh --daemon ) >> "$log" 2>&1 < /dev/null &
        else
            ( cd "$p" && exec nohup scripts/lv-exec.sh lv-orchestrate.sh --daemon ) >> "$log" 2>&1 < /dev/null &
            RESTART_FRAGILE=true
        fi
        # Verify rather than trust: `nohup … &` returns 0 whether or not the
        # daemon survives its own startup checks (a disabled orchestrator, a
        # pidfile it refuses to take over). Reporting "restarted" over a daemon
        # that exited two seconds later is how a portfolio ends up quietly not
        # dispatching.
        sleep 2
        if daemon_live "$p" >/dev/null; then
            echo -e "  ${GREEN}$p — restarted${NC} (log: .claude/orchestrator/daemon.log)"
        else
            echo -e "  ${RED}$p — restart FAILED, it is NOT running; see .claude/orchestrator/daemon.log${NC}"
        fi
    done < "$SUSPEND_STATE"
    rm -f "$SUSPEND_STATE"
    if $RESTART_FRAGILE; then
        echo -e "  ${YELLOW}No setsid on this system: each restarted daemon is still in this${NC}"
        echo -e "  ${YELLOW}script's process group. If you ran this deploy from an agent or a${NC}"
        echo -e "  ${YELLOW}wrapper that reaps its process tree, the daemon dies with it —${NC}"
        echo -e "  ${YELLOW}re-check with 'lv-orchestrate.sh --daemon-status' a few minutes on,${NC}"
        echo -e "  ${YELLOW}and start it from your own terminal if it is gone.${NC}"
    fi
    echo ""
fi

# ── Publish ──────────────────────────────────────────────────────────────────
if [ "${#CLIENTS[@]}" -gt 0 ] && [ "${LOCAL_ERRORS:-0}" -eq 0 ]; then
    publish_library
    if [ -n "$DEPLOY_RECORD" ]; then
        git -C "$SCRIPT_DIR" rev-parse HEAD > "$DEPLOY_RECORD.tmp" 2>/dev/null \
            && mv "$DEPLOY_RECORD.tmp" "$DEPLOY_RECORD" || rm -f "$DEPLOY_RECORD.tmp"
    fi
fi
