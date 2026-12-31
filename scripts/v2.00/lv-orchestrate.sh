#!/usr/bin/env bash
# lv-orchestrate.sh — the workflow dispatcher.
#
# Routing is pure bash: REGISTRY state maps to a role by table, and only the
# workers cost tokens. The orchestrator itself never calls a model.
#
# MODES
#   --sweep                one pass: dispatch everything eligible, exit
#   --daemon               sweep / sleep / repeat until stopped
#   --stop                 stop a running daemon (workers finish on their own)
#   --kill-all             stop the daemon AND terminate every live worker
#   --daemon-status        exit 0 if a daemon is live, 1 otherwise (read-only)
#   --security-audit       start the whole-project security audit now, in the
#                          background (lv-security-audit.sh, a client's LVI-080)
#   <ID> [--until STATE]   drive ONE artifact as far through the pipeline as
#                          it will go, in the foreground. This is the hook for
#                          an agent in another repo.
#
# OPTIONS
#   --dry-run     report what would be spawned; spawn nothing
#   --json        machine-readable result (drive-one mode)
#   --interval N  daemon sweep interval, overriding config
#   --force       ignore orchestrator.enabled: false
#
# DRIVE-ONE EXIT CODES — the contract for external callers:
#   0    reached the target state
#   20   blocked on a human decision; the gate is on stdout / in --json
#   30   no progress: the worker ran but the state did not change
#   40   the plan is abandoned: terminal, and not successfully. Distinct from 0
#        so an external driver can tell "shipped" from "dropped on purpose"
#   41   a healthy worker for this role is already running and outlasted the
#        wait. NOT a fault — re-drive once it exits. Distinct from 30 so a
#        caller does not read a concurrent run as a stalled plan.
#   1    error (bad artifact, worker failure, orchestrator disabled)
#
# DAEMON EXIT CODES:
#   0    stopped on request (--stop, SIGTERM, Ctrl-C)
#   3    native Windows (Git Bash): every mode needs WSL2 there and is refused
#        before it starts anything (README#windows). Drive-one, too.
#   4    stood down: launches kept dying before their workers started, so the
#        fault is in this process. Start a fresh daemon. No attempts were
#        charged to any artifact.
#   5    stood down: the script directory this daemon runs out of was removed
#        by a deploy and no published build replaced it. Normally a deploy is
#        survived by re-exec'ing onto the new build (WFI-257); this is the case
#        where there is nothing to re-exec onto. Reinstall, then start a daemon.
#
# The dispatcher skips an artifact when ANY of these hold:
#   · a gate is open on it            · its deps are not complete
#   · another session holds its claim · its role is at max_concurrent
#   · it is over its attempt budget   · the hourly spawn budget is spent
#   · release/deploy only: no standing grant covers the promotion

set -euo pipefail

SELF_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lv-orch-lib.sh
source "$SELF_DIR/lv-orch-lib.sh"

REGISTRY="plans/REGISTRY.md"

# ── Arguments ─────────────────────────────────────────────────────────────
# Kept verbatim: a daemon that re-execs onto a replacement build (see
# `orch_live_path` below) has to come back up with the flags it was started
# with, and by then the parsed variables have been consumed.
ORIG_ARGV=("$@")
mode=""
target=""
until_state=""
dry_run=false
as_json=false
interval_override=""
force=false

while [ $# -gt 0 ]; do
  case "$1" in
    --sweep)    mode="sweep"; shift ;;
    --daemon)   mode="daemon"; shift ;;
    --stop)     mode="stop"; shift ;;
    --kill-all) mode="kill-all"; shift ;;
    --daemon-status) mode="daemon-status"; shift ;;
    --security-audit) mode="security-audit"; shift ;;
    --until)    until_state="${2:?--until requires a state}"; shift 2 ;;
    --interval) interval_override="${2:?--interval requires seconds}"; shift 2 ;;
    --dry-run)  dry_run=true; shift ;;
    --json)     as_json=true; shift ;;
    --force)    force=true; shift ;;
    -h|--help)  sed -n '2,32p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*)         echo "Unknown option: $1" >&2; exit 1 ;;
    *)          target="$1"; mode="${mode:-drive}"; shift ;;
  esac
done

[ -n "$mode" ] || { sed -n '2,32p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }

# The dispatcher spawns and signals detached process trees, which MSYS cannot
# do to the native processes claude runs as: WSL2 only on native Windows, in
# every mode, refused before anything is read or started (LVI-105).
lv_wsl_only lv-orchestrate.sh

ROOT="$(wf_develop_root)"
ORCH="$(wf_orch_dir)"
mkdir -p "$ORCH/attempts"
cd "$ROOT"

# ── Config ────────────────────────────────────────────────────────────────
cfg_enabled=$(wf_cfg orchestrator.enabled false)
cfg_interval="${interval_override:-$(wf_cfg orchestrator.sweep_interval 60)}"
cfg_max_attempts=$(wf_cfg orchestrator.max_attempts_per_plan 3)
cfg_max_spawns=$(wf_cfg orchestrator.max_spawns_per_hour 20)
cfg_max_launch_fails=$(wf_cfg orchestrator.max_launch_failures 3)

cfg_consistency=$(wf_cfg orchestrator.consistency_pass true)

# --dry-run must leave NO trace. An events.log carrying `sweep — spawned 1`
# from a preview is indistinguishable, when read back, from a real dispatch —
# there is no matching spawn event, pidfile or process to contradict it.
if $dry_run; then
  wf_event() { :; }
fi

# Read with the rest of the config, once, rather than re-parsing
# levain.yml per role on every sweep of a daemon that never exits.
cfg_cap_spec=$(wf_cfg orchestrator.max_concurrent.spec 1)
cfg_cap_implement=$(wf_cfg orchestrator.max_concurrent.implement 2)
cfg_cap_verify=$(wf_cfg orchestrator.max_concurrent.verify 2)
cfg_cap_test=$(wf_cfg orchestrator.max_concurrent.test 1)
cfg_cap_consistency=$(wf_cfg orchestrator.max_concurrent.consistency 1)
# release/deploy are singletons by construction — one promotion pipeline, one
# worktree each (release-branches/release, release-branches/main) — so this is
# fixed rather than a levain.yml knob. A higher cap would be a
# footgun the per-role claim (RELEASE/DEPLOY) doesn't protect against: it
# stops two CONCURRENT release runs, not two the dispatcher was told to allow.
cfg_cap_release=1
cfg_cap_deploy=1
cfg_cap_security_audit=1
cfg_cap_escape_review=1

# testMode: relaxed moves the full suite out of the stages and into one
# scheduled run (lv-regress.sh, the coordinator's LVI-074).
cfg_test_mode=$(wf_test_mode)

# Indirect lookup, not a case arm per role: the five cfg_cap_* reads above are
# the only place role names are enumerated, so adding a role means adding one
# read instead of a read AND a matching case line that silently returns empty
# if it's missed.
#
# A surge (lv-surge.sh, the coordinator's LVI-080) doubles the five knob roles,
# read here on every call rather than once at start, so a daemon that never
# exits takes a surge up on its next sweep and drops it when it lapses.
# release/deploy are singletons by construction and are never surged.
max_concurrent() {
  local var="cfg_cap_${1//-/_}"
  case "$1" in
    release|deploy|security-audit|escape-review) printf '%s' "${!var:-}" ;;
    *)              wf_surge_cap "${!var:-}" ;;
  esac
}

require_enabled() {
  # --dry-run is a pure read — no worker, no gate, nothing written to
  # events.log (see the --dry-run contract above) — so it carries none of the
  # risk `enabled: false` guards against. Docs and the levain.yml
  # comment both tell a client to preview with `--sweep --dry-run` BEFORE
  # flipping the flag on; requiring --force to do that made the documented
  # preview path unsatisfiable without also granting the thing it exists to
  # let you evaluate first (client-b WFI-002).
  if $dry_run; then return 0; fi
  if [ "$cfg_enabled" != "true" ] && ! $force; then
    echo "lv-orchestrate: disabled (set orchestrator.enabled: true in levain.yml, or pass --force)" >&2
    return 1
  fi
  return 0
}

# ── State helpers ─────────────────────────────────────────────────────────

# RELEASE / DEPLOY are the two fixed pipeline-stage literals — release and
# deploy are batches across plans, not one artifact, so they carry a fixed
# name instead of a counter-allocated number (see wf_claim_dir).
bare_id() {
  case "$1" in
    RELEASE|DEPLOY|SECAUDIT) printf '%s' "$1" ;;
    *) printf '%s' "$1" | grep -oE "^($LV_WORK_RE)-[0-9]+" || true ;;
  esac
}

# Plan state from the registry, empty if the plan has no row.
plan_state() {
  local id="$1"
  [ -f "$REGISTRY" ] || return 0
  wf_registry_field "$id" state "$REGISTRY"
}

# Full plan name (PLN-NNN-slug) for an ID.
plan_name_of() {
  local id="$1" slug
  slug=$(wf_registry_field "$id" slug "$REGISTRY")
  [ -n "$slug" ] && printf '%s-%s' "$id" "$slug" || printf '%s' "$id"
}

gate_open()  { "$SELF_DIR/lv-list-gates.sh" "$1" >/dev/null 2>&1; }

# open_gate_name <id> → the name of the gate open on that artifact, or nothing.
open_gate_name() {
  local gf
  gf=$(wf_gate_file "$1" || true)
  [ -f "$gf" ] && wf_gate_field "$gf" GATE_NAME
  return 0
}

# held_by <id> → the D-n of a live `hold` directive on the plan this artifact
# is (or becomes), exit 0; exit 1 when it is not held (LVI-033).
held_by() {
  local id="$1" pid=""
  case "$id" in RELEASE|DEPLOY) return 1 ;; esac
  if [[ "$id" =~ ^($LV_PLN_RE)-[0-9]+$ ]]; then pid="$id"; else pid=$(wf_plan_id_for_num "${id##*-}"); fi
  wf_plan_held "$pid"
}
gate_line()  { "$SELF_DIR/lv-list-gates.sh" "$1" 2>/dev/null; }

# Live worker count for a role, across all artifacts.
#
# `read -r < "$pf"` rather than `$(cat "$pf")`: this runs for every pidfile of
# every role on every tick, and a fork per pidfile is the whole cost of the
# call — the file is one line holding one integer.
role_running() {
  local role="$1" n=0 pf pid
  for pf in "$ORCH/logs"/*-"$role".pid; do
    [ -f "$pf" ] || continue
    pid=$(wf_read1 "$pf")
    if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
      n=$((n + 1))
    else
      rm -f "$pf"          # reap dead workers as we go
    fi
  done
  printf '%s' "$n"
}

# Attempt budget — the loop breaker. A plan bouncing active⇄verify forever
# burns tokens silently; after N implement spawns it parks as `stuck` instead.
attempts_get() { wf_read1 "$ORCH/attempts/$1.$2" 0; }
attempts_bump() {
  local n; n=$(( $(attempts_get "$1" "$2") + 1 ))
  echo "$n" > "$ORCH/attempts/$1.$2"
}
attempts_reset() { rm -f "$ORCH/attempts/$1".* 2>/dev/null || true; }

# Launch failures — the OTHER loop breaker, and it counts the daemon rather
# than the plan. When a launch dies before its worker starts (lv-spawn.sh
# rc=3), nothing about the artifact is wrong and retrying a different one will
# not help: the fault travels with this process. client-a's daemon spent
# 70 minutes in that state, failing every dispatch across four artifacts while
# reporting healthy (WFI-232). Consecutive failures across ANY artifact are
# counted here, and the daemon stands down rather than draining its queue into
# skips. A single successful spawn clears it — a one-off is not a broken
# daemon.
launch_fails_get() { cat "$ORCH/launch-fails" 2>/dev/null || echo 0; }
launch_fails_bump() { echo $(( $(launch_fails_get) + 1 )) > "$ORCH/launch-fails"; }
launch_fails_reset() { rm -f "$ORCH/launch-fails" 2>/dev/null || true; }

# step_counts_of <id> → "3/11", or "0/0" when there is no plan or no
# progress.md — the same reading lv-progress-count.sh gives.
#
# Done in-process rather than by forking that script. It is a thin wrapper
# around wf_step_counts, which this file has already sourced, and the fork
# paid for a fresh bash, a re-source of the whole orchestrator lib and a
# re-resolution of the develop root — once per candidate, on every tick, for
# a two-integer reading.
#
# The `PLN-` match is the wrapper's own rule and is kept exactly: an id with
# no plan number in it (a bug or brief not yet converted) has no progress.md
# to count and reads as 0/0.
step_counts_of() {
  local id="$1" plan_id slug progress
  if [[ "$id" =~ ($LV_PLN_RE)-[0-9]+ ]]; then plan_id="${BASH_REMATCH[0]}"; else printf '0/0'; return 0; fi
  slug=$(wf_registry_field "$plan_id" slug "$ROOT/plans/REGISTRY.md")
  if [ -z "$slug" ]; then printf '0/0'; return 0; fi
  progress="$ROOT/plans/${plan_id}-${slug}/progress.md"
  if [ ! -f "$progress" ]; then printf '0/0'; return 0; fi
  wf_step_counts "$progress"
}

# Forward progress — what makes the attempt budget mean something.
#
# The budget counts worker LAUNCHES. Without this, a clean resume of an 11-step
# plan bumps the same counter as a genuine active⇄verify thrash, so long plans
# park as `stuck` with nothing wrong and the only workaround is raising the cap
# until the loop breaker no longer breaks loops.
#
# The signature is (registry state, ticked steps). Either moving means the last
# launch accomplished something, so the budget resets and `max_attempts_per_plan`
# reads as what it claims to be: N launches with NO forward progress.
progress_sig() {
  local id="$1" st cnt con="-"
  # RELEASE/DEPLOY have no registry row or step checklist to read — the
  # default path below would return the SAME signature on every dispatch, so
  # the attempt budget would never reset and three lifetime releases would
  # permanently trip `stuck`, no matter how many succeeded in between. The
  # branch each promotes IS the forward-progress signal: it only moves on an
  # actual successful promotion, so a gate or a failure (which move nothing)
  # still counts against the budget as intended, and a real success resets it.
  #
  # The ref read is the PUSHED one, not the local one. A /lv-release run whose
  # tests fail has ALREADY fast-forwarded local `release` onto develop by the
  # time it finds out (step 6 merges, step 7 tests); when the rollback then
  # refuses — refs diverged, worktree dirty — the local ref stays ahead and
  # moved for a run that promoted nothing. client-a's WFI-254: two runs each
  # reported "Critical: ... Do NOT deploy. The local release branch is now
  # ahead with untested commits", and each was logged here as forward progress,
  # resetting the budget and spawning the next release worker — three in total,
  # burning 3 of a 4/day standing grant on a failure the budget exists to stop.
  # `git push` is the only thing that moves origin/<branch>, and both skills
  # push only after their tests pass, so the remote-tracking ref means exactly
  # "this promotion actually happened". Fall back to the local ref only when
  # there is no remote-tracking ref at all (a local-only client), where it is
  # the only signal there is.
  progress_ref() {
    local b="$1" r
    for r in "origin/$b" "$b"; do
      if git rev-parse --verify --quiet "$r" >/dev/null 2>&1; then
        printf '%s@%s' "$r" "$(git rev-parse "$r")"; return 0
      fi
    done
    printf 'none'
  }
  case "$id" in
    RELEASE) printf 'release:%s' "$(progress_ref release)"; return 0 ;;
    DEPLOY)  printf 'deploy:%s'  "$(progress_ref main)";    return 0 ;;
  esac
  st=$(plan_state "$id")
  cnt=$(step_counts_of "$id")
  # A finished consistency pass moves nothing else — the plan stays `ready` —
  # so it has to appear here or a successful pass reads as a stalled worker.
  "$SELF_DIR/lv-list-consistency.sh" "$id" >/dev/null 2>&1 && con="c"
  # An outstanding pass is outstanding AGAINST something: the bodies of the
  # plan and its closure. A dependency still in draft is revised, each
  # revision re-opens the pass, and every pass comes back clean — so the
  # signature never moved and the third clean run parked a ready plan as
  # `stuck` (a client's LVI-001, LVI-002). A revised closure is new input, not
  # a repeat; a worker that leaves the same closure unchecked still is one.
  if [ "$con" = c ]; then
    con="c$("$SELF_DIR/lv-list-closure.sh" "$id" --include-self 2>/dev/null \
      | while IFS=$'\t' read -r cid cslug _; do
          [ -f "plans/${cid}-${cslug}/plan.md" ] && wf_plan_body_hash < "plans/${cid}-${cslug}/plan.md"
        done | shasum 2>/dev/null | cut -c1-12 || true)"
  fi
  printf '%s:%s:%s' "${st:-none}" "$cnt" "$con"
}

# Resets the attempt budget when the plan has moved since the last check.
progress_check() {
  local id="$1" sig prev file
  PROGRESS_MOVED=false
  file="$ORCH/progress/$id"
  sig=$(progress_sig "$id")
  prev=$(wf_read1 "$file")
  if $dry_run; then
    # Only say so. Writing it here reset the budget from a preview, and the
    # daemon's next sweep then saw no progress to log.
    if [ -n "$prev" ] && [ "$sig" != "$prev" ]; then PROGRESS_MOVED=true; fi
    return 0
  fi
  mkdir -p "$ORCH/progress"
  if [ -n "$prev" ] && [ "$sig" != "$prev" ]; then
    attempts_reset "$id"
    wf_event progress "$id" "forward progress $prev → $sig — attempt budget reset"
  fi
  printf '%s' "$sig" > "$file"
}

# Hourly spawn budget. Bucketed by hour rather than parsed from events.log so
# it stays portable (no date arithmetic).
spawn_budget_left() {
  local bucket count
  bucket="$ORCH/spawns-$(date +%Y%m%d%H)"
  count=$(wf_read1 "$bucket" 0)
  printf '%s' "$(( cfg_max_spawns - count ))"
}
spawn_budget_bump() {
  local bucket; bucket="$ORCH/spawns-$(date +%Y%m%d%H)"
  echo "$(( $(cat "$bucket" 2>/dev/null || echo 0) + 1 ))" > "$bucket"
  # Drop buckets older than today so the dir does not grow forever.
  find "$ORCH" -maxdepth 1 -name 'spawns-*' -mtime +1 -delete 2>/dev/null || true
}

# ── Dispatch ──────────────────────────────────────────────────────────────

# Why a skip is latched rather than logged.
#
# Every skip reason is a STANDING condition, not an event: a gate stays open,
# a role stays at cap, an exhausted budget stays exhausted. Logging one line
# per candidate per sweep therefore records the same fact once per interval
# forever — 1,583 identical `skip PLN-002 spec: gate open` lines in 26 hours in
# one measured run, 4,747 lines in the file. This is the same unbounded-growth
# defect the sweep-line latch fixed, one level down: silencing the summary while
# every line it summarised still fires just moves the noise.
#
# skip_note writes only when the reason for a (role, artifact) pair first
# appears or CHANGES, so a transition is always visible and a steady state is
# silent. skip_clear drops the latch the moment the pair dispatches, so a plan
# that is gated, freed and gated again is reported both times.
# skip_note <role> <artifact-id> <reason> [event-kind]
# Sets LV_SKIP_WAS_NEW so a caller can gate its own console output on the same
# latch. Returning a status would be the natural way to say it, but every call
# below is a bare statement and this script runs under `set -e` — a `return 1`
# meaning "not news" would kill the sweep.
LV_SKIP_WAS_NEW=false
skip_note() {
  local role="$1" id="$2" reason="$3" kind="${4:-skip}" file prev
  LV_SKIP_WAS_NEW=false
  # A preview must leave no trace — latch files included (see --dry-run above).
  $dry_run && return 0
  mkdir -p "$ORCH/skips"
  file="$ORCH/skips/${role}.${id}"
  prev=$(wf_read1 "$file")
  [ "$reason" = "$prev" ] && return 0
  printf '%s' "$reason" > "$file"
  LV_SKIP_WAS_NEW=true
  wf_event "$kind" "$id" "$role: $reason"
}

skip_clear() {
  $dry_run && return 0
  rm -f "$ORCH/skips/${1}.${2}" 2>/dev/null || true
}

# ── Preflight: is the shared checkout ours to use? ────────────────────────
#
# Every develop-side worker — spec, test, consistency, and the setup half of
# implement — runs in the MAIN worktree. The daemon does not own that worktree;
# a human working interactively parks it on whatever branch they like, and
# nothing about being dispatched makes a worker notice.
#
# client-a's WFI-123, one daemon and one interactive /lv-release session in
# the same repo: workers took the human's checked-out `fix/BUG-039-…` as their
# working branch, stacked four PLN-038 commits on a hand-made commit there, and
# then switched the shared working directory to develop mid-session. Per-worker
# guards cannot fix this — by the time a worker runs, the damage is a commit
# away — so the dispatcher declines instead. A branch is not a lock, but
# "develop is checked out" is a sound proxy for "no human is mid-something",
# and the cost of being wrong is a paused daemon rather than a rewritten ref.
#
# The test was "is this one of the pipeline's own branches?", which allowed
# release and main on the reasoning that a release or a deploy legitimately
# parks the root there. client-a's WFI-135 is that reasoning failing: the
# registry is a file, `plans/REGISTRY.md`, and on release it is whatever
# release last merged. PLN-051 read `active` there while develop had it
# `complete`, and within three minutes the daemon dispatched two lv-implement
# workers at a finished plan. Nothing raced — the state machine was swapped
# out from under the dispatcher by a documented step of another skill, and
# every plan whose state moved since the last release sync was exposed the
# same way for as long as the checkout stayed off develop.
#
# So the test is now "is the registry I am about to read develop's?", and only
# develop answers yes. release, main and feature/* each carry their own older
# copy; a branch this pipeline never created belongs to a human session
# (WFI-123). All four mean: dispatch nothing this sweep.
#
# It clears itself: the next sweep after the checkout returns to develop
# dispatches normally.
#
# `/lv-release` and `/lv-deploy` no longer park the shared checkout on
# `release`/`main` at all — each pins its branch to its own persistent
# worktree instead (`lv-worktree-pin.sh`, docs/release-worktrees.md), so a
# release or a deploy no longer costs a pause here. This function is
# unchanged and still guards the remaining case: a human (or a
# not-yet-migrated skill) parking the shared checkout somewhere other than
# develop by hand.
checkout_available() {
  local root branch
  root=$(wf_develop_root)
  branch=$(git -C "$root" branch --show-current 2>/dev/null || true)
  [ "$branch" = "develop" ] && return 0

  # Before develop exists there is no second copy of the registry to be stale
  # against — the branch in front of us IS the registry. A greenfield client
  # would otherwise sit paused forever waiting for a branch the pipeline has
  # not created yet.
  if ! git -C "$root" rev-parse --verify --quiet refs/heads/develop >/dev/null 2>&1; then
    case "$branch" in main|master|release) return 0 ;; esac
  fi

  local why
  case "$branch" in
    release|main|master|feature/*)
      why="main worktree is on '$branch' — plans/REGISTRY.md there is that branch's older copy, not develop's, so every state it reports may be stale (WFI-135)" ;;
    "")
      why="main worktree is on a detached HEAD — no branch owns plans/REGISTRY.md, so nothing it reports can be trusted" ;;
    *)
      why="main worktree is on '$branch' — not a pipeline branch, so another session owns it" ;;
  esac

  skip_note "orchestrator" "—" "$why; dispatching nothing" blocked
  echo "$(wf_now)  paused — $why"
  return 1
}

# ── Preflight: can a worker sign in? ──────────────────────────────────────
#
# A worker whose `claude` cannot authenticate dies a second in, and so does
# the next one, on any artifact. a client, 2026-12-05 lost seven artifacts to
# false `stuck` gates that way overnight (see lv-attempt-refund.sh, which
# refunds those attempts and writes $ORCH/auth-hold). While the hold is there
# the daemon dispatches nothing. Each sweep asks the CLI whether the login is
# valid again — `claude auth status` is local and only runs while held — and
# the first sweep after the operator signs in clears the hold and carries on.
#
# LV_AUTH_STATUS_CMD overrides the probe (tests).
auth_login_ok() {
  local out exp now_s exp_s
  out=$(${LV_AUTH_STATUS_CMD:-claude auth status} 2>/dev/null) || return 1
  printf '%s' "$out" | grep -E '"loggedIn"[[:space:]]*:[[:space:]]*true' >/dev/null || return 1
  exp=$(printf '%s' "$out" | sed -nE 's/.*"loginExpiresAt"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/p' | head -1)
  [ -n "$exp" ] || return 0
  exp_s=$(date -j -u -f '%Y-%m-%dT%H:%M:%S' "${exp%%.*}" +%s 2>/dev/null \
          || date -u -d "$exp" +%s 2>/dev/null) || return 0
  now_s=$(date -u +%s)
  [ "$exp_s" -gt "$now_s" ]
}

auth_available() {
  [ -f "$ORCH/auth-hold" ] || return 0
  if auth_login_ok; then
    $dry_run || {
      rm -f "$ORCH/auth-hold"
      wf_event auth-clear "—" "claude login valid again — dispatch resumed"
    }
    skip_clear "orchestrator" "auth"
    return 0
  fi
  local why; why=$(cut -f2 "$ORCH/auth-hold" 2>/dev/null | head -1)
  skip_note "orchestrator" "auth" "claude login refused workers (${why:-no reason recorded}) — run \`claude auth login\`; dispatching nothing" blocked
  echo "$(wf_now)  paused — claude login expired; run \`claude auth login\`"
  return 1
}

# ── Preflight: is the account out of usage? ───────────────────────────────
#
# lv-attempt-refund.sh writes $ORCH/limit-hold, "<epoch> TAB <what claude
# said>", when a worker ends on the usage limit (a client's LVI-048). Nothing is
# dispatched until that time; then the hold is dropped and the sweep tries
# again. Still out: the first worker to end sets it again, at no cost to any
# artifact. Deleting the file, once there is usage again, resumes at once.
# The hold is machine-wide too (the coordinator's LVI-106): the same line goes
# to ~/.cache/levain/limit-hold, which every daemon copies into its own. To
# resume early, delete that file as well as the project's.
limit_available() {
  # The machine's hold too (the coordinator's LVI-106): a worker of ANY project
  # on this machine hit the limit, and every daemon runs under the same login.
  # The later of the two decides. A real sweep copies the machine's into this
  # project's own file, so everything that reads $ORCH/limit-hold (the stall
  # check, lv-tray, lv-rack) sees it unchanged; a dry run only reads.
  local mh until_s why m_until m_why now
  now=$(date +%s); until_s=0; why=""
  if [ -f "$ORCH/limit-hold" ]; then
    IFS=$'\t' read -r until_s why < "$ORCH/limit-hold" || true
    case "$until_s" in ''|*[!0-9]*) until_s=0 ;; esac
  fi
  mh=$(wf_limit_hold_machine)
  if [ -f "$mh" ]; then
    m_until=0; m_why=""
    IFS=$'\t' read -r m_until m_why < "$mh" || true
    case "$m_until" in ''|*[!0-9]*) m_until=0 ;; esac
    if [ "$m_until" -le "$now" ]; then
      $dry_run || rm -f "$mh"
    elif [ "$m_until" -gt "$until_s" ]; then
      until_s=$m_until; why="${m_why:-usage limit reached on this machine}"
      $dry_run || printf '%s\t%s\n' "$until_s" "$why" > "$ORCH/limit-hold"
    fi
  fi
  if [ "$until_s" -le "$now" ]; then
    $dry_run || rm -f "$ORCH/limit-hold"
    skip_clear "orchestrator" "limit"
    return 0
  fi
  skip_note "orchestrator" "limit" "usage limit (${why:-no reason recorded}) — trying again at $(wf_show_time "$until_s"); dispatching nothing" blocked
  echo "$(wf_now)  paused — usage limit; trying again at $(wf_show_time "$until_s")"
  return 1
}

# dispatch <role> <artifact> — run every skip rule, then spawn.
# Returns 0 if a worker was spawned, 1 if skipped.
dispatch() {
  local role="$1" artifact="$2"
  local id; id=$(bare_id "$artifact")
  ${MACHINE_FULL:-false} && return 1

  # An escape review runs beside the bug's fix (a client's LVI-082): the bug's
  # gates and holds guard the fix, not the review.
  local side=false; [ "$role" = escape-review ] && side=true

  # A consistency pass may run while spec-approval is parked — it checks the
  # very fit between plans the human is being asked to approve, and answers
  # nothing (LVI-033; lv-spawn.sh's gate guard says the same).
  if ! $side && gate_open "$id"; then
    if ! { [ "$role" = consistency ] && [ "$(open_gate_name "$id")" = "spec-approval" ]; }; then
      skip_note "$role" "$id" "gate open"
      return 1
    fi
  fi

  # An overseer's hold (lv-direct.sh) stops every role on the plan.
  local held
  if ! $side && held=$(held_by "$id"); then
    skip_note "$role" "$id" "held by directive $held — lv-direct.sh release-hold resumes it" held
    return 1
  fi

  # Don't dispatch a promotion nothing can authorize.
  #
  # `release` and `deploy` are the only roles whose worker consults
  # lv-autonomy.sh before doing its job. Both run unattended by default since
  # coordinator WFI-006 — absent config and `mode: attended` included, so this
  # pre-flight passes on a project with no autonomy block at all (a client's
  # LVI-001 read the old comment as the reverse). When autonomy does refuse —
  # the action listed under `attended_for`, a spent daily ceiling, a malformed
  # grant — the
  # worker's whole run is: refuse, open an approval gate, unclaim, exit. The
  # dispatcher can know that in advance, and spawning anyway is not free:
  #
  #   · It burns a worker, an hourly spawn slot and an attempt, and reopens a
  #     gate a human has often just answered. client-d and client-c on
  #     2026-09-15 spawned 34 release/deploy workers between them; 26 of the 37
  #     autonomy questions those asked were refusals, and 17 parked gates.
  #   · A refused worker is structurally the one most likely to go off-script
  #     and promote anyway. WFI-004, WFI-005, WFI-007, WFI-032 and WFI-034 are
  #     five incidents, and every one of them is a worker that had just been
  #     refused. lv-guard-promote.sh contains that class mechanically; not
  #     launching the worker removes the occasion for it.
  #
  # `--check` and not the plain form: the ceiling counts `autonomy-use` lines,
  # so asking the recording way would spend the very budget the worker then
  # needs, and stamp the log with a decision no skill ever acted on. The worker
  # still asks for real when it runs — this is a pre-flight, not the decision.
  #
  # Exit 2 (a malformed grant) skips too, carrying the parse error as the
  # reason: every consumer treats 2 as stop, and a broken file is not a thing a
  # worker can fix. Only `deploy` is checked for the deploy role, never
  # `production-push` — step 14 not being granted is the designed default, not
  # a blocked state, and a deploy with no push grant is still a useful deploy.
  #
  # A standing grant is not the only thing that can authorize this. A human who
  # answered the approval gate at /lv-attend authorized exactly this batch, and
  # that answer has to be able to reach a worker — client-b WFI-005 is the
  # daemon refusing to act on it: approved at 19:25:49Z, a worker dispatched a
  # minute later on the strength of the gate being closed, and refused by this
  # very pre-flight's logic downstream, which re-opened the gate. So the
  # one-off approval is asked about first, and it dispatches on its own.
  # An approved `production-push` authorizes a deploy dispatch too: by then
  # the promotion is done and the push is the only work left, and the human
  # answered exactly that (coordinator WFI-008).
  case "$role" in
    release|deploy)
      local arc=0 awhy
      if ! "$SELF_DIR/lv-promote-approval.sh" "$role" --quiet 2>/dev/null \
         && ! { [ "$role" = deploy ] && "$SELF_DIR/lv-promote-approval.sh" push --quiet 2>/dev/null; }; then
        awhy=$("$SELF_DIR/lv-autonomy.sh" "$role" --check 2>&1 >/dev/null) || arc=$?
        if [ "$arc" -ne 0 ]; then
          awhy=$(printf '%s' "$awhy" | tr '\n' ' ' | sed 's/[[:space:]]\{2,\}/ /g; s/[[:space:]]*$//')
          [ -n "$awhy" ] || awhy="lv-autonomy.sh exited $arc without a reason"
          # The reason text is what skip_note latches on, so this stays silent
          # while the situation holds and speaks again the moment it changes —
          # a grant written, an approval answered, an expiry passed, a ceiling
          # rolling over at local midnight.
          skip_note "$role" "$id" "not authorized unattended — $awhy" autonomy
          return 1
        fi
      fi
      ;;
  esac

  # Did anything move since we last looked? If so the budget starts over.
  progress_check "$id"

  # The audit's budget is its window (lv-security-audit.sh): one run each, so
  # runs in successive windows are not attempts without progress.
  [ "$id" = SECAUDIT ] && ! $dry_run && attempts_reset "$id"
  local attempts; attempts=$(attempts_get "$id" "$role")
  if $PROGRESS_MOVED; then attempts=0; fi   # a preview; a sweep has reset it
  if [ "$attempts" -ge "$cfg_max_attempts" ]; then
    # RELEASE/DEPLOY: a run that correctly concluded "nothing to promote" is a
    # SUCCESSFUL no-op, and it moves the branch this budget measures by exactly
    # nothing — so N of them in a row look identical to N failures. client-c
    # WFI-035: three /lv-release runs each exited "Release is up to date with
    # develop — nothing to release", all three correct, and the third opened a
    # `stuck` gate asserting no forward progress. Nothing could have progressed;
    # there was no work. So before parking one, ask the eligibility check again:
    # if there is nothing to promote right now, the repetition is not stuckness
    # and the counter is poisoned rather than informative. Clear it and skip.
    case "$id" in
      RELEASE|DEPLOY)
        if ! "$SELF_DIR/lv-list-$role.sh" >/dev/null 2>&1; then
          $dry_run || attempts_reset "$id"
          skip_note "$role" "$id" "nothing to $role right now — $attempts no-op run(s), attempt budget cleared"
          return 1
        fi
        ;;
    esac
    # Opening the gate is a real mutation — a preview must not do it either.
    # No second `gate_open` test here: the check at the top of dispatch()
    # already returned for every artifact that has one, and asking again costs
    # another full lv-list-gates.sh run per parked plan per tick.
    local stuck_why="neither the registry state nor the progress.md step checklist moved"
    case "$id" in
      RELEASE) stuck_why="nothing was pushed to origin/release" ;;
      DEPLOY)  stuck_why="nothing was pushed to origin/main" ;;
    esac
    if ! $dry_run; then
      "$SELF_DIR/lv-gate-open.sh" "$artifact" stuck \
        "$role has run $attempts times with no forward progress — $stuck_why. Needs a human look." \
        --skill "lv-$role" >/dev/null 2>&1 || true
    fi
    skip_note "$role" "$id" "$attempts attempts without progress, parked" stuck
    return 1
  fi

  if [ "$(spawn_budget_left)" -le 0 ]; then
    skip_note "$role" "$id" "hourly spawn budget exhausted ($cfg_max_spawns)" budget
    return 1
  fi

  # Past every guard — whatever was holding this pair back no longer is, so the
  # next time one does, it is news again.
  skip_clear "$role" "$id"

  # A preview that skips half the guards is not a preview.
  #
  # This printed "would spawn" and returned, so the checks that live inside
  # lv-spawn.sh — already-running, and the last-moment re-read of the registry
  # row — were never consulted. `--sweep --dry-run` said "would spawn: spec
  # BRF-081" while every real sweep refused it, and the human comparing the two
  # concluded the dispatcher was fine and looked elsewhere (client-a's
  # WFI-160). lv-spawn.sh has had its own --dry-run since it was written;
  # delegating to it makes the preview run the same code the sweep does, and
  # anything it declines is reported as declined.
  if $dry_run; then
    local drc=0 dout
    # The reason, not a pointer to it.
    #
    # This threw lv-spawn's output away and told the operator to "re-run it
    # directly to see why" — asking them to spawn a worker to learn something
    # the dispatcher had just computed and discarded. The live sweep prints the
    # real line ("BRF-189 was already specced as PLN-189, now complete") from
    # the same call, so the preview had the answer in hand (WFI-216).
    dout=$("$SELF_DIR/lv-spawn.sh" "$role" "$artifact" --dry-run 2>&1) || drc=$?
    if [ "$drc" -ne 0 ]; then
      echo "  would SKIP: $role $artifact (rc=$drc)"
      printf '%s\n' "$dout" | sed 's/^/      /'
      return 1
    fi
    echo "  would spawn: $role $artifact"
    return 0
  fi

  # A refusal lv-spawn.sh makes is a STANDING condition like every other skip,
  # and it was the one reason that reached here unlatched. `skip_clear` above
  # runs BEFORE the spawn, so a permanent refusal — "BRF-189 was already
  # specced as PLN-189, now complete; spec does not act on that state" — was
  # re-derived, re-printed and re-logged on every 60s sweep, forever, for a
  # condition that can never change. Same unbounded-growth defect the latch
  # exists to prevent, one step further down the path (WFI-216).
  #
  # So the refusal text is what the latch keys on, and lv-spawn's own output is
  # relayed only when it is news. It is captured rather than inherited for
  # exactly that reason; a successful spawn still writes straight through.
  local rc=0 out
  out=$("$SELF_DIR/lv-spawn.sh" "$role" "$artifact" 2>&1) || rc=$?
  # Capturing is safe: lv-spawn.sh's background worker redirects its own stdout
  # and stderr to a log file before detaching, so nothing inherits this
  # substitution's pipe and holds it open.
  if [ "$rc" -eq 0 ]; then
    if [ -n "$out" ]; then printf '%s\n' "$out"; fi
    attempts_bump "$id" "$role"; spawn_budget_bump
    launch_fails_reset
    skip_clear "orchestrator" "machine"
    return 0
  fi

  local reason
  reason=$(printf '%s' "$out" | tr '\n' ' ' | sed 's/[[:space:]]\{2,\}/ /g; s/[[:space:]]*$//')
  [ -n "$reason" ] || reason="lv-spawn declined with no explanation"
  # rc=2 is "already running", which is not an error; rc=3 is a launch that
  # died before the worker started — also not the artifact's fault, and
  # deliberately NOT an attempt: charging one to a plan nothing ran on is how
  # a `stuck` gate comes to assert a worker made no progress when no worker
  # existed (WFI-231). Anything else is a real spawn error.
  if [ "$rc" -eq 2 ]; then
    skip_note "$role" "$id" "$reason"
  elif [ "$rc" -eq 4 ]; then
    # No machine worker slot (LVI-106): the machine's condition, not the
    # artifact's, so no attempt, latched on the orchestrator, not the item.
    MACHINE_FULL=true
    reason=${reason#lv-spawn: }; reason=${reason%% — not spawning*}
    skip_note "orchestrator" "machine" "$reason; dispatching nothing more this sweep" blocked
    return 1
  elif [ "$rc" -eq 3 ]; then
    launch_fails_bump
    skip_note "$role" "$id" "launch failed before the worker started (no attempt charged): $reason" error
  else
    skip_note "$role" "$id" "spawn failed rc=$rc: $reason" error
  fi
  if $LV_SKIP_WAS_NEW && [ -n "$out" ]; then printf '%s\n' "$out"; fi
  return 1
}

# ── Candidate lists, per role ─────────────────────────────────────────────
# Each emits bare artifact names, one per line, already filtered for the
# states that role can act on. The lv-list-*.sh scripts remain the single
# source of eligibility truth (docs/eligibility.md) — we only parse them.

candidates_verify() {
  # Field 5 carries "blocked:<deps>" for a plan held on a dependency (LVI-064).
  "$SELF_DIR/lv-list-verify.sh" 2>/dev/null | awk -F'\t' 'NF && $5 !~ /^blocked:/ { print $1 }' || true
}

candidates_test() {
  # Field 6 carries "blocked:<deps>" when deps are unmet — those are not ours.
  "$SELF_DIR/lv-list-testable.sh" 2>/dev/null \
    | awk -F'\t' 'NF && $6 !~ /^blocked:/ { print $1 }' || true
}

# Plans owing a consistency pass. Asked for twice per sweep — once as the
# consistency role's own candidate list, once by candidates_implement to
# subtract them — and lv-list-consistency.sh walks every plan folder to answer.
# Cached for the tick, and cleared at the top of each sweep: the only thing that
# can change the answer mid-sweep is a worker this sweep just spawned, and a
# worker takes minutes to reach a registry write while a sweep takes
# milliseconds. The next tick asks again.
_TICK_CONSISTENCY=""
_TICK_CONSISTENCY_SET=""
candidates_consistency() {
  [ "$cfg_consistency" = "true" ] || return 0
  if [ -z "$_TICK_CONSISTENCY_SET" ]; then
    _TICK_CONSISTENCY=$("$SELF_DIR/lv-list-consistency.sh" 2>/dev/null \
                        | awk -F'\t' 'NF { print $1 }' || true)
    _TICK_CONSISTENCY_SET=1
  fi
  [ -n "$_TICK_CONSISTENCY" ] && printf '%s\n' "$_TICK_CONSISTENCY"
  return 0
}

candidates_implement() {
  # Types: new | resume | fix are actionable; processing (claimed elsewhere)
  # and blocked (deps) are not.
  local pending rows out rc=0
  pending=$(candidates_consistency)

  # EXIT 1 FROM THE LIST IS "NONE FOUND", NOT A FAULT
  #
  # lv-list-implementable.sh ends on `exit $((1 - found))` and documents 1 as
  # "none found" — the ordinary state of a quiet repo. So it runs on its own
  # here and its status is read BEFORE the filter below: under `pipefail` that
  # 1 is otherwise the whole pipeline's status, and the filter's own check
  # would then announce a failure on every idle sweep. At the shipped 60s that
  # is ~1,440 lines a day of "implement candidate filter failed (rc=1)" with
  # nothing wrong, which is how a reader learns to skip past the line that
  # finally says rc=2. Anything above 1 is a real fault and is reported.
  rows=$("$SELF_DIR/lv-list-implementable.sh" 2>/dev/null) || rc=$?
  if [ "$rc" -gt 1 ]; then
    echo "lv-orchestrate: lv-list-implementable.sh failed (rc=$rc) — dispatching no implement this sweep" >&2
    return 0
  fi
  [ -n "$rows" ] || return 0

  # A plan still owing a consistency pass is not implementable yet — building
  # it first is what turns a cheap amendment into a migration. One awk pass
  # subtracts the list; the `grep -qx` this replaces forked once per
  # implementable plan.
  #
  # THE PENDING LIST GOES THROUGH ENVIRON, NEVER THROUGH `-v`
  #
  # `awk -v pending="$pending"` parses its value as an escaped string literal,
  # and BSD/macOS awk refuses a literal newline in one:
  #
  #     awk: newline in string PLN-012-prototypes\nP... at source line 1
  #
  # That is a startup failure — rc=2, no output, nothing read. So with TWO OR
  # MORE plans owing a consistency pass this filter emitted nothing and the
  # dispatcher silently stopped implementing anything at all, while the sweep
  # summary reported "0 worker(s) dispatched" and looked merely idle. One
  # pending plan hid the fault for months, because `$(…)` strips the sole
  # trailing newline and a single-element list therefore contains none.
  # ENVIRON has no such parsing step and carries newlines verbatim, on every
  # awk this harness supports (client-b WFI-020).
  rc=0
  out=$(printf '%s\n' "$rows" \
    | awk -F'\t' '$1 == "new" || $1 == "resume" || $1 == "fix" { print $2 }' \
    | LV_PENDING="$pending" awk '
        BEGIN { n = split(ENVIRON["LV_PENDING"], p, "\n"); for (i = 1; i <= n; i++) if (p[i] != "") skip[p[i]] = 1 }
        !($0 in skip)
      ') || rc=$?

  # A FILTER THAT FAILED IS NOT AN EMPTY CANDIDATE LIST
  #
  # The `|| true` this replaces made those two indistinguishable, which is the
  # only reason the awk fault above survived: a broken filter and a quiet queue
  # produce the same empty string, and the dispatcher believed the quiet queue.
  # The two awks above are the whole of what this now speaks for — a status
  # from them means the subtraction itself broke.
  if [ "$rc" -ne 0 ]; then
    echo "lv-orchestrate: implement candidate filter failed (rc=$rc) — dispatching no implement this sweep" >&2
    return 0
  fi
  [ -n "$out" ] && printf '%s\n' "$out"
  return 0
}

# A release waits for its batch (a client's LVI-074): one plan each, a client
# promoted ~6 times in 36 hours, and every promotion paid for the release,
# deploy and post-merge suites. lv-release-batch.sh decides when; an explicit
# /lv-release never comes through here.
candidates_release() {
  local out why peek=""
  out=$("$SELF_DIR/lv-list-release.sh" 2>/dev/null) || true
  [ -n "$out" ] || return 0
  $dry_run && peek="--peek"
  if why=$("$SELF_DIR/lv-release-batch.sh" --due $peek 2>/dev/null); then
    # Clear only our own note: the same latch carries dispatch()'s reasons
    # (autonomy, budget), which must still be said once, not every sweep.
    case "$(wf_read1 "$ORCH/skips/release.RELEASE" 2>/dev/null)" in
      "held for its batch"*) skip_clear release RELEASE ;;
    esac
    printf '%s\n' "$out"
  else
    # Without the minutes: the note is re-logged only when it changes.
    skip_note release RELEASE "held for its batch $(printf '%s' "$why" | grep -oE '\([0-9]+ waiting\)')" batch
  fi
  return 0
}

# A production push waits its turn (the coordinator's LVI-128): with
# push_gap_minutes set, lv-push-pace.sh holds the whole deploy until the gap
# since the last push has passed, so nothing parks a gate and what finishes
# meanwhile joins the same push. An explicit /lv-deploy
# never comes through here.
candidates_deploy() {
  local out why
  out=$("$SELF_DIR/lv-list-deploy.sh" 2>/dev/null) || true
  [ -n "$out" ] || return 0
  if why=$("$SELF_DIR/lv-push-pace.sh" --due 2>/dev/null); then
    case "$(wf_read1 "$ORCH/skips/deploy.DEPLOY" 2>/dev/null)" in
      "waiting its turn"*) skip_clear deploy DEPLOY ;;
    esac
    printf '%s\n' "$out"
  else
    skip_note deploy DEPLOY "waiting its turn: ${why:-lv-push-pace.sh gave no reason}" pace
  fi
  return 0
}

# The whole-project security audit (a client's LVI-080): a daemon role, one
# run per window (lv-security-audit.sh --due). A one-off --sweep starts one
# only when it was requested by hand, never on the calendar.
candidates_security_audit() {
  if [ "$mode" != daemon ] && [ "${LV_SECURITY_TICK:-}" != 1 ]; then
    [ -f "$ORCH/security/audit.requested" ] || return 0
  fi
  "$SELF_DIR/lv-security-audit.sh" --due >/dev/null 2>&1 && echo SECAUDIT
  return 0
}

# Escape review (a client's LVI-082): a bug filed with --regresses PLN-NNN and
# no escape.md yet. A daemon role, beside the bug's own fix — one at a time,
# never on a one-off --sweep.
candidates_escape_review() {
  [ "$mode" = daemon ] || [ "${LV_ESCAPE_TICK:-}" = 1 ] || return 0
  "$SELF_DIR/lv-escape.sh" --candidates 2>/dev/null || true
}

candidates_spec() {
  # Sectioned output: "# replanning" rows are plan names, "# bugs" and
  # "# briefs" rows lead with BUG-NNN / BRF-NNN.
  "$SELF_DIR/lv-list-specable.sh" 2>/dev/null | awk -F'\t' '
    /^# / { next }
    NF && $1 != "—" { print $1 }
  ' || true
}

# ── Sweep ─────────────────────────────────────────────────────────────────
# Order matters: drain the furthest-along work first so WIP does not pile up
# behind a queue of freshly specced plans.
# `release`/`deploy` sit ahead of everything else: they are logically PAST
# `complete` — a plan that finished testing days ago and is sitting on develop
# is further along than one just reaching verify. Only dispatched when
# lv-autonomy.sh --check says yes — which, since coordinator WFI-006, it does by
# default for both unless the project lists them under attended_for — so an
# attended project's approval gate is parked by a human running the skill,
# not by a worker spawned only to be refused. See
# docs/autonomy.md and skills/lv-release, lv-deploy's "Unattended mode".
# `consistency` sits ahead of `implement`: a cross-plan contradiction caught
# while both plans are still documents is an amendment; caught after one is
# built, it is a migration.
SWEEP_ROLES="release deploy verify test consistency implement spec security-audit escape-review"

# ── A parked approval whose premise moved is withdrawn (LVI-033) ──────────
#
# A plan waits at spec-approval for a human. Meanwhile a plan it depends on is
# re-decided — amended, a gate on it answered, a directive given — or the plan
# itself is given a directive. The question now asks a human to approve a
# document specced against something that no longer holds. A client's PLN-028
# sat at spec-approval on an allow-list its upstream PLN-026 had just been told
# to drop, and the only thing standing between it and `ready` was the operator
# remembering to reject it.
#
# lv-gate-status.sh reports that as GATE_PLAN_CONTEXT_STALE. This acts on it:
# the question is WITHDRAWN (lv-gate-close.sh --withdraw — not answered, never
# readable as an approval), so the plan returns to /lv-spec with the reason as
# its brief. Not while an upstream plan is itself still in draft: its decision
# is not settled, and withdrawing now would re-spec this plan once per upstream
# round. The question reads stale in the meantime, so a human draining the
# queue is told not to approve it. A directive on the plan itself is settled
# by definition and withdraws at once.
withdraw_moot_approvals() {
  local gf gid changed flux why
  for gf in "$ORCH/gates"/*.gate; do
    [ -f "$gf" ] || continue
    [ "$(wf_gate_field "$gf" GATE_NAME)" = "spec-approval" ] || continue
    gid=$(wf_gate_field "$gf" GATE_ID)
    [[ "$gid" =~ ^($LV_PLN_RE)-[0-9]+$ ]] || continue
    [ -n "$(wf_gate_field "$gf" GATE_PLAN_CONTEXT_AT_OPEN)" ] || continue
    changed=$(wf_gate_field "$gf" GATE_PLAN_CONTEXT_AT_OPEN)
    changed=$(wf_context_changed "$changed" "$(wf_plan_context "$gid" "$changed")")
    [ -n "$changed" ] || continue
    case " $changed " in
      *" directives "*) ;;
      *)
        flux=$("$SELF_DIR/lv-list-closure.sh" "$gid" 2>/dev/null | awk -F'\t' '$3 == "draft" { printf "%s%s", s, $1; s = " " }')
        if [ -n "$flux" ]; then
          skip_note spec "$gid" "spec-approval moot ($changed moved) — withdrawn once $flux leaves draft" moot
          continue
        fi
        ;;
    esac
    why="withdrawn — what this plan was specced against moved after the question was asked: $changed. Re-spec against it (lv-plan-context.sh $gid)."
    if $dry_run; then
      echo "  would WITHDRAW: spec-approval on $gid ($changed moved)"
      continue
    fi
    if "$SELF_DIR/lv-gate-close.sh" "$gid" "$why" --only spec-approval --withdraw >/dev/null 2>&1; then
      echo "$(wf_now)  withdrew spec-approval on $gid — $changed moved"
      skip_clear spec "$gid"
    fi
  done
  return 0
}

# ── A parked push question that policy now answers is withdrawn ───────────
#
# /lv-deploy step 14 parks `production-push` when lv-autonomy.sh refuses the
# push. The refusal can lift underneath the open gate — a grant written, the
# daily ceiling rolled over at local midnight, or LVI-036 making a pre-launch
# push unattended by default — and the gate does not notice: dispatch() skips
# DEPLOY while any gate is open, so the very run that would now push is never
# started. Three clients on 14.43.0 sat with such gates after LVI-036
# shipped, each one a question nobody needed to answer any more.
#
# The question is WITHDRAWN, never approved: nothing is recorded as a decision,
# lv-promote-approval.sh still reads no approval, and the next /lv-deploy asks
# lv-autonomy.sh for real at step 14 — so if the answer flips back before it
# runs, the gate simply parks again. `--check` here spends no ceiling. Not
# while a deploy worker is live: the gate it just opened is its own exit.
withdraw_moot_push_gates() {
  [ "$(open_gate_name DEPLOY)" = "production-push" ] || return 0
  [ "$(role_running deploy)" -eq 0 ] || return 0
  local why
  why=$("$SELF_DIR/lv-autonomy.sh" production-push --check 2>&1 >/dev/null) || return 0
  why=$(printf '%s' "$why" | tr '\n' ' ' | sed 's/[[:space:]]\{2,\}/ /g; s/[[:space:]]*$//')
  if $dry_run; then
    echo "  would WITHDRAW: production-push on DEPLOY (${why:-authorized})"
    return 0
  fi
  if "$SELF_DIR/lv-gate-close.sh" DEPLOY "withdrawn — the push no longer needs a human: ${why:-lv-autonomy.sh authorizes production-push}. The next /lv-deploy asks again at step 14." \
       --only production-push --withdraw >/dev/null 2>&1; then
    echo "$(wf_now)  withdrew production-push on DEPLOY — ${why:-authorized}"
    skip_clear deploy DEPLOY
  fi
  return 0
}

# ── A red-suite question whose tip has moved is withdrawn ─────────────────
#
# /lv-deploy step 2b parks `deploy-suite-red` when the deploy suite failed on
# this exact `release` tip (lv-deploy-suite-memo.sh). The gate's own question
# says the batch cannot pass "until something lands on release and moves the
# tip". The fix then lands through the pipeline like any other plan, and the
# tip moves. But dispatch() skips DEPLOY while any gate is open, so the deploy
# that would now pass is never started. A client's DEPLOY sat 46 minutes on
# such a gate after the fix (its PLN-065) had reached release, and an operator
# had closed the same gate by hand for the same reason three days before.
#
# The tip the question was about is the memo's. Without a memo (cleared, or a
# client older than it), a release tip committed after the gate opened is
# taken as moved. WITHDRAWN, never approved: the next /lv-deploy runs the
# suite on the new tip, and if that is red too it records the tip and parks
# again — so no loop, since the memo then names the tip in front of it. Not
# while a deploy worker is live: the gate it just opened is its own exit.
withdraw_moot_suite_red_gates() {
  [ "$(open_gate_name DEPLOY)" = "deploy-suite-red" ] || return 0
  [ "$(role_running deploy)" -eq 0 ] || return 0
  local gf opened tip tip_at tip_epoch open_epoch memo_tip why=""
  gf=$(wf_gate_file DEPLOY || true)
  tip=$(git rev-parse --verify -q refs/remotes/origin/release 2>/dev/null \
        || git rev-parse --verify -q refs/heads/release 2>/dev/null || true)
  [ -n "$tip" ] || return 0
  memo_tip=$("$SELF_DIR/lv-deploy-suite-memo.sh" --show 2>/dev/null | sed -n 's/^MEMO_TIP=//p')
  if [ -n "$memo_tip" ]; then
    [ "$memo_tip" != "$tip" ] && why="release moved ${memo_tip:0:9} → ${tip:0:9} since the suite went red"
  else
    opened=$(wf_gate_field "$gf" GATE_OPENED)
    # %ct, epoch seconds: git 2.45+ prints a UTC %cI with Z, which BSD date's
    # %z cannot read, so on macOS the comparison silently never fired.
    tip_at=$(git log -1 --format=%ct "$tip" 2>/dev/null || true)
    if [ -n "$opened" ] && [ -n "$tip_at" ]; then
      tip_epoch=$tip_at
      open_epoch=$(date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$opened" +%s 2>/dev/null || date -u -d "$opened" +%s 2>/dev/null || echo 0)
      [ "$tip_epoch" -gt 0 ] && [ "$open_epoch" -gt 0 ] && [ "$tip_epoch" -gt "$open_epoch" ] \
        && why="release tip ${tip:0:9} was committed after the suite went red"
    fi
  fi
  [ -n "$why" ] || return 0
  if $dry_run; then
    echo "  would WITHDRAW: deploy-suite-red on DEPLOY ($why)"
    return 0
  fi
  if "$SELF_DIR/lv-gate-close.sh" DEPLOY "withdrawn — $why; the next /lv-deploy runs the suite on the new tip" \
       --only deploy-suite-red --withdraw >/dev/null 2>&1; then
    echo "$(wf_now)  withdrew deploy-suite-red on DEPLOY — $why"
    skip_clear deploy DEPLOY
  fi
  return 0
}

# ── A deferred-criteria question a later rule now covers is withdrawn ─────
#
# /lv-deploy step 4a parks `deploy-deferred-criteria` when the batch carries
# open deferred criteria that nothing covers. The coverage can arrive under the
# open gate: a later release taught lv-lane.sh deferred-covered to answer
# (external)/(soak) rows for any plan in a pre-launch project (LVI-042), or the
# rows were closed in plans/deferred-criteria.md. dispatch() skips DEPLOY while
# a gate is open, so the run that would now pass step 4a is never started. Two
# clients' DEPLOY sat on such gates for two and seven days after the rule
# shipped, until an operator closed them by hand (a client's LVI-046).
#
# Re-runs step 4a's own two checks on the batch as it stands (release tip
# against origin/main): nothing open, or every open row covered. WITHDRAWN,
# never approved — lv-promote-approval.sh reads no answer from it, and the next
# /lv-deploy runs step 4a for real, so a row that stops being covered parks
# again. Not while a deploy worker is live: the gate it just opened is its exit.
withdraw_moot_deferred_gates() {
  [ "$(open_gate_name DEPLOY)" = "deploy-deferred-criteria" ] || return 0
  [ "$(role_running deploy)" -eq 0 ] || return 0
  local tip base why="" rc=0
  tip=$(git rev-parse --verify -q refs/remotes/origin/release 2>/dev/null \
        || git rev-parse --verify -q refs/heads/release 2>/dev/null || true)
  base=$(git rev-parse --verify -q refs/remotes/origin/main 2>/dev/null \
         || git rev-parse --verify -q refs/heads/main 2>/dev/null || true)
  [ -n "$tip" ] && [ -n "$base" ] || return 0
  "$SELF_DIR/lv-deferred-check.sh" --range "$tip" --not "$base" >/dev/null 2>&1 || rc=$?
  case "$rc" in
    0) why="the batch carries no open deferred criteria any more" ;;
    1) "$SELF_DIR/lv-lane.sh" deferred-covered --quiet -- "$tip" --not "$base" >/dev/null 2>&1 \
         && why="every open deferred criterion in the batch is now covered (lv-lane.sh deferred-covered)" ;;
  esac
  [ -n "$why" ] || return 0
  if $dry_run; then
    echo "  would WITHDRAW: deploy-deferred-criteria on DEPLOY ($why)"
    return 0
  fi
  if "$SELF_DIR/lv-gate-close.sh" DEPLOY "withdrawn — $why; the next /lv-deploy runs step 4a again" \
       --only deploy-deferred-criteria --withdraw >/dev/null 2>&1; then
    echo "$(wf_now)  withdrew deploy-deferred-criteria on DEPLOY — $why"
    skip_clear deploy DEPLOY
  fi
  return 0
}

# sweep() reports its count in SWEPT, not on stdout.
#
# It used to `printf '%s' "$spawned"` and be called as `n=$(sweep)`. Everything
# dispatch() and lv-spawn.sh printed landed inside that substitution too, so a
# sweep that actually dispatched something returned the spawn message with the
# count glued on the end, and the daemon's `[ "$n" -gt 0 ]` failed every time
# with "integer expression expected" — the one branch that reports progress was
# unreachable precisely when there was progress to report. An out-of-band
# result channel makes that class of bug impossible rather than fixing one case.
SWEPT=0
# Live workers across every role, as counted by the sweep that just ran — the
# daemon loop's stall test reads this rather than re-walking the pidfiles.
SWEEP_LIVE=0

# regress_tick — start the scheduled full regression when it is due. It needs
# neither the develop checkout nor a login, so it comes before both holds. A
# strict project forks nothing here unless somebody asked for a run.
regress_tick() {
  local why
  # A declared staging needs one too: its promotion waits on a green run of
  # the exact release tip (the coordinator's LVI-076).
  [ "$cfg_test_mode" = "relaxed" ] || [ -f "$ORCH/regression/requested" ] || wf_staging_declared || return 0
  if $dry_run; then
    why=$("$SELF_DIR/lv-regress.sh" --due) && echo "would start the regression ($why)"
    return 0
  fi
  "$SELF_DIR/lv-regress.sh" --tick || true
  # lv-list-deploy.sh withholds DEPLOY while a red run blocks it, on a stderr
  # nobody reads. Said once, so the wait is not a silent one.
  if why=$("$SELF_DIR/lv-regress.sh" --gate); then
    skip_clear deploy regression
  else
    skip_note deploy regression "deploys wait: $why"
  fi
}

# staging_review_tick — the security review of a staging batch, by a worker of
# its own (lv-staging-review.sh, the coordinator's LVI-107). DEPLOY is withheld
# until the batch's review is recorded, and the deploy worker may not write
# it, so the sweep starts the reviewer once the regression on the release tip
# is green. It calls a model, so it waits on the sign-in and usage holds like
# any dispatch; the reviewer takes a machine worker slot of its own.
staging_review_tick() {
  local why st
  wf_staging_declared || return 0
  if $dry_run; then
    why=$("$SELF_DIR/lv-staging-review.sh" --due) && echo "would start the staging review ($why)"
    return 0
  fi
  "$SELF_DIR/lv-staging-review.sh" --tick >/dev/null 2>&1 || true
  # A review that could not finish is not retried for the same batch: said
  # once, so the wait for a person is not a silent one.
  st=$("$SELF_DIR/lv-staging-review.sh" --status 2>/dev/null)
  if [ "$(printf '%s\n' "$st" | sed -n 's/^STAGING_REVIEW_RANGE=//p')" = "$("$SELF_DIR/lv-staging-promote.sh" --range 2>/dev/null)" ]; then
    case "$(printf '%s\n' "$st" | sed -n 's/^STAGING_REVIEW_STATE=//p')" in
      error|too-large)
        skip_note deploy staging-review "deploys wait: the staging batch's security review did not finish ($(printf '%s\n' "$st" | sed -n 's/^STAGING_REVIEW_STATE=//p')) — a person reviews it (lv-staging-review.sh --now, or lv-staging-promote.sh --record-review … --by <name>)"
        return 0 ;;
    esac
  fi
  skip_clear deploy staging-review
}

# intake_tick — the tester-feedback sweep (lv-intake.sh, the coordinator's
# LVI-077), in a project that opted in with intake.enabled: true. The daemon's
# job only, like the security scan. It forks: the triage calls a model, and the
# dispatcher never does. The run files through the project's own scripts.
intake_tick() {
  [ "$mode" = daemon ] || [ "${LV_INTAKE_TICK:-}" = 1 ] || return 0
  [ "$(wf_cfg intake.enabled false)" = true ] || return 0
  if $dry_run; then
    "$SELF_DIR/lv-intake.sh" --due && echo "would start the intake sweep"
    return 0
  fi
  "$SELF_DIR/lv-intake.sh" --tick >/dev/null 2>&1 || true
}

# security_tick — the daily scan of main (lv-security-daily.sh, a client's
# LVI-079). Like the regression, it needs neither the develop checkout nor a
# login, and it forks: the scan runs detached and files its own bugs.
#
# The daemon's job only: a one-off --sweep, or one item driven end to end,
# never starts a scan as a side effect.
security_tick() {
  local why
  [ "$mode" = daemon ] || [ "${LV_SECURITY_TICK:-}" = 1 ] || return 0
  if $dry_run; then
    why=$("$SELF_DIR/lv-security-daily.sh" --due) && echo "would start the security scan ($why)"
    return 0
  fi
  "$SELF_DIR/lv-security-daily.sh" --tick || true
}

# parked_tick — workers parked on a suite (lv-suite-wait.sh --park, a client's
# LVI-073). Each sweep checks every park record's handle with --timeout 0, which
# costs no model. On a verdict the same session is resumed (lv-spawn.sh
# --resume) with "Suite <handle> finished: <SUITE_RESULT line>"; lv-spawn.sh
# starts a fresh worker of the role if the resume fails. A record older than
# LV_PARK_MAX_SECS (3 hours) files an lv-issue and is dropped, freeing the item.
# Parked items count as live work, so the daemon does not report a stall.
PARKED_LIVE=0
parked_tick() {
  local pf handle sid role art at age out rc line maxs
  PARKED_LIVE=0
  maxs="${LV_PARK_MAX_SECS:-10800}"
  for pf in "$ORCH/parked/"*.park; do
    [ -f "$pf" ] || continue
    handle=$(sed -n 's/^PARK_HANDLE=//p' "$pf" | head -1)
    sid=$(sed -n 's/^PARK_SESSION=//p' "$pf" | head -1)
    role=$(sed -n 's/^PARK_ROLE=//p' "$pf" | head -1)
    art=$(sed -n 's/^PARK_ARTIFACT=//p' "$pf" | head -1)
    at=$(sed -n 's/^PARK_AT=//p' "$pf" | head -1)
    age=$(( $(date +%s) - ${at:-0} ))
    rc=0
    out=$(LV_SUITE_WAIT_NO_CAFFEINATE=1 "$SELF_DIR/lv-suite-wait.sh" "$handle" --timeout 0 2>&1) || rc=$?
    if [ "$rc" -eq 3 ]; then
      # The limit is for a suite that hangs. One still waiting for its slot has
      # not started, so its clock starts then: three suites behind each other
      # in a queue were dropped as hung, and all three went on to run (a
      # client's LVI-010, LVI-011, LVI-012).
      if [ -f "$handle.queued" ]; then
        $dry_run || { sed "s/^PARK_AT=.*/PARK_AT=$(date +%s)/" "$pf" > "$pf.tmp" && mv -f "$pf.tmp" "$pf"; }
        age=0
      fi
      if [ "$age" -ge "$maxs" ]; then
        if $dry_run; then echo "would drop the park of $art ($role): suite still running after ${age}s"; continue; fi
        "$SELF_DIR/lv-issue.sh" --source lv-orchestrate.sh \
          --expected "a suite a parked $role worker detached reaches a verdict within $((maxs / 3600)) hour(s)" \
          --actual "suite $handle still running after ${age}s; the park was dropped and $art freed" \
          --context "$art, role $role, session $sid" >/dev/null 2>&1 || true
        rm -f "$pf"
        wf_event parked "$art" "$role park dropped after ${age}s — suite never finished; item freed"
        continue
      fi
      PARKED_LIVE=$((PARKED_LIVE + 1))
      continue
    fi
    line=$(printf '%s\n' "$out" | grep '^SUITE_RESULT=' | tail -1 || true)
    [ "$rc" -eq 2 ] && line="SUITE_RESULT=missing (the handle names no suite run)"
    if $dry_run; then echo "would resume $role for $art: Suite $handle finished: $line"; continue; fi
    if [ -z "$sid" ] || [ -z "$role" ] || [ -z "$art" ]; then
      rm -f "$pf"; wf_event parked "${art:-—}" "unreadable park record dropped"; continue
    fi
    # Resumed, the worker is live; refused, the record stays for the next
    # sweep. Either way it is work in flight.
    "$SELF_DIR/lv-spawn.sh" "$role" "$art" --resume "$sid" \
      --resume-prompt "Suite $handle finished: $line" >/dev/null 2>&1 || true
    PARKED_LIVE=$((PARKED_LIVE + 1))
  done
}

sweep() {
  local spawned=0 role cap running artifact

  # This tick's caches start empty — see candidates_consistency.
  _TICK_CONSISTENCY=""
  _TICK_CONSISTENCY_SET=""
  SWEEP_LIVE=0

  regress_tick
  security_tick
  intake_tick

  # Nothing is dispatchable into a checkout somebody else is standing in.
  if ! checkout_available; then
    SWEPT=0
    SWEEP_LIVE=$(workers_live)
    return 0
  fi
  skip_clear "orchestrator" "—"

  # No worker can sign in, or the account is out of usage: dispatching would only charge attempts to
  # artifacts that have nothing wrong with them.
  if ! auth_available || ! limit_available; then
    SWEPT=0
    SWEEP_LIVE=$(workers_live)
    return 0
  fi

  staging_review_tick

  # A machine with no worker slot free (LVI-106) says so once per sweep, and
  # this sweep dispatches nothing more; the next one tries again.
  MACHINE_FULL=false

  parked_tick

  withdraw_moot_approvals
  withdraw_moot_push_gates
  withdraw_moot_suite_red_gates
  withdraw_moot_deferred_gates

  for role in $SWEEP_ROLES; do
    cap=$(max_concurrent "$role")
    running=$(role_running "$role")
    # Latched on the same principle as the per-artifact skips: "at cap" is a
    # standing condition. The reason carries the counts, so a change in how
    # full the role is still surfaces.
    if [ "$running" -ge "$cap" ]; then
      skip_note "$role" cap "at cap ($running/$cap)"
      SWEEP_LIVE=$((SWEEP_LIVE + running))
      continue
    fi
    skip_clear "$role" cap

    while IFS= read -r artifact; do
      [ -n "$artifact" ] || continue
      [ "$running" -ge "$cap" ] && break
      if dispatch "$role" "$artifact"; then
        running=$((running + 1))
        spawned=$((spawned + 1))
      fi
    done < <("candidates_${role//-/_}")
    # What the daemon loop's stall check needs, accumulated from the counts
    # this loop already took — workers_live() re-ran role_running for all
    # seven roles a line later, walking every pidfile a second time per tick.
    SWEEP_LIVE=$((SWEEP_LIVE + running))
  done
  # A parked worker is work in flight, not a stall (LVI-073).
  SWEEP_LIVE=$((SWEEP_LIVE + PARKED_LIVE))

  # Only a sweep that did something is worth an event. A daemon writes one
  # sweep per interval whether or not anything moved, so at the shipped 60s
  # this was ~1,440 identical `spawned 0` lines a day — 146 KB in one measured
  # run — whose entire content was "a human has not looked yet".
  if [ "$spawned" -gt 0 ]; then
    wf_event sweep "—" "spawned $spawned"
  fi
  SWEPT=$spawned
}

# A daemon that sweeps, spawns nothing and has no workers live is not idle —
# it is STALLED. Every candidate is behind a gate or an unmet dep, and nothing
# will change until a human acts. Say so once, name what is responsible, and
# stay quiet until the situation actually changes. Total stall is the one
# condition worth notifying on: unambiguous, never self-correcting, and every
# minute spent in it is wasted wall-clock.
stall_note() {
  local gates sig prev file rc=0 raw errfile footer
  file="$ORCH/stalled"
  # Held for sign-in: that is the whole reason, and listing gates would point
  # the operator at artifacts that are only waiting on the same login.
  if [ -f "$ORCH/auth-hold" ]; then
    sig="auth-hold"
    prev=$(wf_read1 "$file")
    [ "$sig" = "$prev" ] && return 0
    printf '%s' "$sig" > "$file"
    wf_event stalled "—" "nothing dispatched — claude login refused workers; run \`claude auth login\` and the next sweep resumes"
    echo "$(wf_now)  STALLED — claude login expired; run \`claude auth login\`"
    return 0
  fi
  # Out of usage resumes by itself, and the sweep has said when. Not a stall.
  [ -f "$ORCH/limit-hold" ] && return 0
  # "The pipeline is empty or complete" is an assertion about gates, so it may
  # only be made when the gate list was actually READ. A failing lv-list-gates
  # returns the same empty string as a clean pipeline, and in WFI-257 it failed
  # for the same reason everything else did — its build had been deleted — so
  # the daemon announced an empty pipeline over an open RELEASE gate and an
  # active plan. An unreadable gate list is now its own message.
  #
  # READABILITY IS PROVED BY THE FOOTER, NOT INFERRED FROM THE EXIT CODE
  #
  # That message keyed on a non-zero exit — but lv-list-gates.sh documents
  # "exit 0 if any gate is open, 1 if none", so a clean pipeline ALWAYS exits 1
  # and every idle daemon announced "the gate list is unreadable ... cause
  # unknown, do not read this as an empty pipeline" over a pipeline that was
  # simply empty. The `idle — nothing to dispatch` branch below could not be
  # reached at all, and WFI-257's real case went back to being indistinguishable
  # from the most ordinary state there is — which is what the message existed to
  # prevent.
  #
  # So ask for evidence instead of for a status. lv-list-gates.sh ends list mode
  # by printing `GATES: <n>` to STDERR, after the walk, on both paths. That
  # footer is proof the walk ran to completion; its absence is the thing worth
  # alarming about, and it stays true if the exit codes are ever renumbered.
  errfile=$(mktemp)
  raw=$("$SELF_DIR/lv-list-gates.sh" 2>"$errfile") || rc=$?
  footer=$(grep -c '^GATES: ' "$errfile" 2>/dev/null || true)
  rm -f "$errfile"
  if [ "${footer:-0}" = "0" ]; then
    sig="unreadable"
    prev=$(wf_read1 "$file")
    [ "$sig" = "$prev" ] && return 0
    printf '%s' "$sig" > "$file"
    wf_event stalled "—" "nothing dispatchable, and the gate list could not be read (lv-list-gates.sh exit $rc, no GATES: footer) — cause unknown, do not read this as an empty pipeline"
    echo "$(wf_now)  STALLED — nothing dispatchable and the gate list is unreadable (lv-list-gates.sh exit $rc, no GATES: footer)"
    return 0
  fi
  gates=$(printf '%s\n' "$raw" \
          | awk -F'\t' 'NF { printf "%s(%s, blocking %s) ", $1, $2, $6 }' || true)
  sig="${gates:-none}"
  prev=$(wf_read1 "$file")
  [ "$sig" = "$prev" ] && return 0
  printf '%s' "$sig" > "$file"
  if [ -n "$gates" ]; then
    wf_event stalled "—" "nothing dispatchable; every candidate is gated or dep-blocked behind: $gates"
    echo "$(wf_now)  STALLED — waiting on: $gates"
  else
    wf_event stalled "—" "nothing dispatchable and no gates open — the pipeline is empty or complete"
    echo "$(wf_now)  idle — nothing to dispatch"
  fi
}

# ── Is this process still the harness? ────────────────────────────────────
#
# A daemon resolves its own directory ONCE, at startup, and calls every other
# script as "$SELF_DIR/lv-*.sh" from then on. A deploy that retires the build
# it was launched from therefore does not stop it: bash holds the open file of
# the script itself, so the loop keeps sweeping and --daemon-status keeps
# answering "running", while every spawn dies rc=127 on a path that no longer
# exists. client-a WFI-257: 71 minutes silently stalled with an active,
# dispatchable plan and an open RELEASE gate, and `--sweep --dry-run` through
# the CURRENT dispatcher looked perfectly healthy, because that is a different
# process resolving a different tree.
#
# So the daemon re-checks, once per sweep, where the published build says
# lv-orchestrate.sh lives — the same two-step resolution lv-exec.sh does,
# inlined rather than shelled out because it runs every interval forever — and
# re-execs onto it when that is somewhere else. Re-exec keeps the PID, so the
# pidfile, the claims stamped with it and --stop all stay valid; the daemon
# startup path allows a pidfile naming its own PID for exactly this reason.
orch_live_path() {
  local build label p
  [ -f "$ROOT/scripts/current" ] || return 1
  build=$(tr -d '[:space:]' < "$ROOT/scripts/current")
  [ -n "$build" ] || return 1
  label=$(basename "$SELF_DIR")
  p="$ROOT/scripts/gen/$build/$label/lv-orchestrate.sh"
  [ -x "$p" ] || return 1
  printf '%s' "$p"
}

# Live workers across every role.
workers_live() {
  local role n=0
  for role in $SWEEP_ROLES; do n=$(( n + $(role_running "$role") )); done
  printf '%s' "$n"
}

# ── Modes ─────────────────────────────────────────────────────────────────

DAEMON_PID="$ORCH/daemon.pid"

case "$mode" in

  daemon-status)
    # Read-only, no lock, no `require_enabled` — a caller asking "is anyone
    # dispatching right now" needs an answer regardless of the config flag,
    # and must never mutate anything to get it. Same pidfile check lv-tray.sh
    # renders; kept here too rather than only in lv-tray's output because a
    # SKILL.md step needs an exit code, not a rendered table (client-c
    # WFI-033: lv-attend told a human to run a promotion by hand right after
    # closing the gate the daemon was itself waiting on, and the daemon won
    # the race every time).
    if [ -f "$DAEMON_PID" ]; then
      dpid=$(cat "$DAEMON_PID" 2>/dev/null || echo "")
      if [ -n "$dpid" ] && kill -0 "$dpid" 2>/dev/null; then
        echo "running (pid $dpid)"
        exit 0
      fi
    fi
    echo "not running"
    exit 1
    ;;

  security-audit)
    require_enabled || exit 1
    if $dry_run; then
      echo "would start the security audit (orchestrator.models.securityAudit)"
      exit 0
    fi
    "$SELF_DIR/lv-security-audit.sh" --request
    if "$SELF_DIR/lv-spawn.sh" security-audit SECAUDIT; then
      echo "security audit started — report at plans/security-audits/$(date +%Y-%m-%d).md when it finishes"
      exit 0
    fi
    echo "security audit requested — the next sweep starts it" >&2
    exit 0
    ;;

  sweep)
    require_enabled || exit 1
    sweep
    if $dry_run; then
      echo "sweep: $SWEPT worker(s) would be dispatched (dry run — nothing spawned, nothing logged)"
    else
      echo "sweep: $SWEPT worker(s) dispatched"
    fi
    exit 0
    ;;

  daemon)
    require_enabled || exit 1
    if [ -f "$DAEMON_PID" ]; then
      old=$(cat "$DAEMON_PID" 2>/dev/null || echo "")
      # A pidfile naming THIS pid is this process's own, left by the daemon
      # that just re-exec'd itself onto a new build — exec preserves the PID.
      # Without the exemption a re-exec is refused as a duplicate of itself,
      # and the daemon exits on the deploy it was trying to survive.
      if [ -n "$old" ] && [ "$old" != "$$" ] && kill -0 "$old" 2>/dev/null; then
        echo "lv-orchestrate: daemon already running (PID $old)" >&2
        exit 1
      fi
      rm -f "$DAEMON_PID"
    fi
    echo $$ > "$DAEMON_PID"

    # Clearing the trap first is what stops the handler running twice: on
    # SIGTERM it fires for TERM, and its own `exit 0` then fires it again
    # through EXIT — two "stopped" events, and two attempts to delete a pidfile
    # that by then may belong to a replacement daemon.
    #
    # The ownership test is the other half. An unconditional `rm -f` from an
    # outgoing daemon deletes its successor's pidfile, after which lv-tray
    # reports "daemon: off" while the successor is still sweeping and the next
    # --stop finds nothing to stop.
    daemon_exit_rc=0
    daemon_shutdown() {
      trap - INT TERM EXIT
      if [ "$(cat "$DAEMON_PID" 2>/dev/null || echo "")" = "$$" ]; then
        rm -f "$DAEMON_PID"
      fi
      wf_event daemon "—" "stopped"
      exit "$daemon_exit_rc"
    }
    trap daemon_shutdown INT TERM EXIT

    wf_event daemon "—" "started (interval ${cfg_interval}s)"
    echo "lv-orchestrate: daemon up, sweeping every ${cfg_interval}s. Ctrl-C or --stop to end."
    echo "lv-orchestrate: config is read once, at startup — restart to pick up levain.yml changes."
    while true; do
      # Before the sweep, not after: a sweep from a retired build spawns
      # nothing and charges skips to artifacts that have nothing wrong.
      live_orch=$(orch_live_path || true)
      if [ -n "$live_orch" ] && [ "$live_orch" != "$SELF_DIR/lv-orchestrate.sh" ]; then
        echo "$(wf_now)  harness replaced underneath — re-exec onto $live_orch"
        wf_event daemon "—" "re-exec onto $(basename "$(dirname "$(dirname "$live_orch")")") — harness replaced underneath"
        trap - INT TERM EXIT   # exec does not run traps; do not leave a half-armed one
        exec "$live_orch" "${ORIG_ARGV[@]}"
      elif [ ! -x "$SELF_DIR/lv-spawn.sh" ]; then
        # Our own tree is gone and nothing resolvable replaced it. Keeping the
        # loop alive here is what WFI-257 actually cost: a daemon that reports
        # itself up and cannot dispatch anything.
        echo "lv-orchestrate: $SELF_DIR is gone and no published build replaces it." >&2
        echo "lv-orchestrate: standing down — nothing this process calls can be dispatched. Re-run deploy-all.sh, then start a fresh daemon." >&2
        wf_event daemon "—" "stood down — its script directory was removed and nothing replaced it"
        daemon_exit_rc=5
        exit 5
      fi
      sweep
      # Once a day, the disk the pipeline leaves behind: plan images and build
      # cache, and the rest lv-housekeep.sh lists. Detached, so it never holds
      # up a sweep (a client's LVI-076).
      "$SELF_DIR/lv-housekeep.sh" --tick || true
      if [ "$SWEPT" -gt 0 ]; then
        echo "$(wf_now)  dispatched $SWEPT"
        rm -f "$ORCH/stalled"          # next stall is a fresh one, announce it
      elif [ "$SWEEP_LIVE" -eq 0 ]; then
        stall_note
      else
        rm -f "$ORCH/stalled"          # work is in flight; not stalled
      fi
      # A daemon that can no longer launch anything should say so and stop,
      # not keep sweeping. Every dispatch it makes in that state is a skip
      # against an artifact that has nothing wrong with it, and the operator
      # reading `lv-tray` sees a daemon that is up and a queue that never
      # moves (WFI-232). Standing down is recoverable — restarting the daemon
      # is what fixed it — and a non-zero exit lets a supervisor do that.
      lf=$(launch_fails_get)
      if [ "$lf" -ge "$cfg_max_launch_fails" ]; then
        echo "lv-orchestrate: $lf consecutive launches died before their worker started." >&2
        echo "lv-orchestrate: the fault is in this process, not in any artifact — no attempts were charged." >&2
        echo "lv-orchestrate: standing down. Start a fresh daemon; if it recurs immediately, read the newest log in $ORCH/logs." >&2
        wf_event daemon "—" "stood down after $lf consecutive launch failures"
        launch_fails_reset
        daemon_exit_rc=4
        exit 4
      fi
      # Backgrounded so the trap fires now rather than whenever the interval
      # happens to elapse. Bash defers a trap until a FOREGROUND child returns,
      # so a plain `sleep 60` kept the daemon alive for up to a full interval
      # after --stop reported it dead — long enough to overlap its replacement.
      sleep "$cfg_interval" &
      wait $! || true
    done
    ;;

  stop|kill-all)
    if [ -f "$DAEMON_PID" ]; then
      pid=$(cat "$DAEMON_PID" 2>/dev/null || echo "")
      if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
        kill "$pid" 2>/dev/null || true
        # Wait for it to actually go. Printing "stopped" the instant SIGTERM is
        # delivered is a lie the caller acts on — it starts a replacement, and
        # for a while two daemons sweep the same registry.
        waited=0
        while kill -0 "$pid" 2>/dev/null && [ "$waited" -lt 15 ]; do
          sleep 1
          waited=$((waited + 1))
        done
        if kill -0 "$pid" 2>/dev/null; then
          kill -9 "$pid" 2>/dev/null || true
          echo "daemon killed (PID $pid — no exit ${waited}s after SIGTERM)"
        else
          echo "daemon stopped (PID $pid)"
        fi
      else
        echo "daemon not running (clearing stale pidfile)"
      fi
      # The daemon's own trap removes the pidfile when it owns it. Only clear
      # what is left over, and only if it is still the pid we just stopped.
      if [ "$(cat "$DAEMON_PID" 2>/dev/null || echo "")" = "$pid" ]; then
        rm -f "$DAEMON_PID"
      fi
    else
      echo "daemon not running"
    fi
    if [ "$mode" = "kill-all" ]; then
      for pf in "$ORCH/logs"/*.pid; do
        [ -f "$pf" ] || continue
        wpid=$(wf_read1 "$pf")
        if [ -n "$wpid" ] && kill -0 "$wpid" 2>/dev/null; then
          # Its descendants too, read before the worker goes: the pid is the
          # spawn's shell, and the claude session under it outlived a kill of
          # the shell alone, still holding its plan (found by the public
          # workflow's native-claude test, the coordinator's LVI-090).
          wkids=$(wf_app_descendants "$wpid" | tr '\n' ' ')
          kill "$wpid" 2>/dev/null && echo "  killed worker PID $wpid ($(basename "$pf" .pid))"
          for wk in $wkids; do kill "$wk" 2>/dev/null || true; done
        fi
        rm -f "$pf"
      done
      wf_event daemon "—" "kill-all"
    fi
    exit 0
    ;;

  drive)
    require_enabled || exit 1

    # Same rule as a sweep, but fatal rather than latched: an external caller
    # driving one plan gets an answer, not a silent pause (WFI-123).
    if ! checkout_available >/dev/null; then
      echo "Error: the main worktree is not on develop — another session owns this" >&2
      echo "       checkout. Driving a plan into it would move refs out from under" >&2
      echo "       them (WFI-123). Retry once it is back on develop." >&2
      exit 1
    fi

    id=$(bare_id "$target")
    [ -n "$id" ] || { echo "Error: '$target' is not a $LV_PLN/$LV_BUG/$LV_BRF id" >&2; exit 1; }

    # A BUG/BRF inherits its number when specced (BUG-094 → PLN-094), so the
    # plan we end up driving is predictable from the source ID.
    num="${id#*-}"
    pln_id=$(wf_plan_id_for_num "$num")

    steps=()
    result=""
    gate_info=""
    iterations=0
    MAX_ITERATIONS=12
    # How long to wait for a peer worker on the same role before handing the
    # decision back to the caller. Long enough for a normal verify or test run,
    # short enough that a wedged worker does not hold a driver forever.
    ORCH_PEER_WAIT=$(wf_cfg orchestrator.peer_wait_seconds 900)

    while :; do
      iterations=$((iterations + 1))
      if [ "$iterations" -gt "$MAX_ITERATIONS" ]; then
        result="no-progress"; break
      fi

      state=$(plan_state "$pln_id")
      artifact=$(plan_name_of "$pln_id")

      # No plan row yet → this is still a bug or brief awaiting a spec.
      if [ -z "$state" ]; then
        role="spec"; artifact="$target"
      else
        case "$state" in
          draft)          role="spec" ;;
          ready)
            # Owe a cross-plan check? Do it before anything is built.
            if [ "$cfg_consistency" = "true" ] && "$SELF_DIR/lv-list-consistency.sh" "$pln_id" >/dev/null 2>&1; then
              role="consistency"
            else
              role="implement"
            fi
            ;;
          active)         role="implement" ;;
          verify)         role="verify" ;;
          testing)        role="test" ;;
          # accept:manual — a human's, by construction. No role is ever
          # dispatched at it: the registry row, not the manual-test gate beside
          # it, is what keeps a worker out of a container a person is testing
          # in (WFI-070 was the gate being closed early and a tester spawning
          # onto the human's worktree 92 seconds later).
          accept)
            gate_info=$(gate_line "$pln_id" || true)
            [ -n "$gate_info" ] || gate_info=$(printf '%s\taccept\t-\tawaiting human acceptance — run /lv-accept %s\t-' "$pln_id" "$pln_id")
            result="blocked-on-human"; break ;;
          complete)       result="done"; break ;;
          # Terminal like complete, but not successful. Dispatching a worker at
          # a plan someone deliberately dropped is the exact re-dispatch loop
          # `abandoned` exists to end (WFI-008). `rolled-back` has been a
          # documented state since v4 and was never routed here — it fell
          # through to "unknown state" and exit 1, the same hard failure
          # `abandoned` produced. Both are terminal; neither is a fault in
          # the plan.
          abandoned|rolled-back) result="abandoned"; break ;;
          *) echo "Error: unknown state '$state' for $pln_id" >&2; exit 1 ;;
        esac
      fi

      # Reached the caller's target?
      if [ -n "$until_state" ] && [ "$state" = "$until_state" ]; then
        result="done"; break
      fi

      # Parked before we even start.
      probe_id="$pln_id"; [ -z "$state" ] && probe_id="$id"
      if gate_open "$probe_id"; then
        gate_info=$(gate_line "$probe_id"); result="blocked-on-human"; break
      fi

      # Held until another plan is deployed (PLN-X@main in Deps, LVI-068). The
      # list scripts hold it for a sweep; this path reads the state alone. A
      # plan with a directive to apply still goes to spec, as it does there.
      if [ -n "$state" ] && [ "$role" != "consistency" ] \
         && main_wait=$(wf_main_holds "$(wf_registry_field "$pln_id" deps "$REGISTRY")" "$REGISTRY") \
         && ! { [ "$role" = "spec" ] && wf_directives_live "$pln_id" \
                | awk -F'\037' '($2 == "constraint" || $2 == "replan") && $3 == "open" { f = 1 } END { exit !f }'; }; then
        gate_info=$(printf '%s\tmain-wait\t-\tnot dispatched: waits on %s\t-' "$pln_id" "$main_wait")
        result="blocked-on-human"; break
      fi

      $as_json || echo "→ $role  ($artifact${state:+, state=$state})"

      if $dry_run; then
        steps+=("$role:dry-run")
        result="done"; break
      fi

      sig_before=$(progress_sig "$pln_id")

      rc=0
      "$SELF_DIR/lv-spawn.sh" "$role" "$artifact" --foreground || rc=$?
      attempts_bump "$pln_id" "$role"
      steps+=("$role:rc=$rc")

      if [ "$rc" -ne 0 ] && [ "$rc" -ne 2 ]; then
        result="error"; break
      fi

      # rc=2 is "a worker for this role is ALREADY running". Treating it like a
      # completed launch is what produced a bogus exit 30: the implementer
      # spawns its own verify agent on the way out, this loop reaches verify a
      # moment later, is turned away, sees no state change (because the real
      # verify is still running, healthily) and reports "worker ran, state did
      # not change — something is wrong with the plan or the skill". Nothing was
      # wrong, and a caller obeying the documented contract would misdiagnose
      # it; worse, a retry burns one of max_attempts_per_plan for a non-fault
      # (client-c WFI-002).
      #
      # The right response to "someone else is doing this" is to wait for them.
      if [ "$rc" -eq 2 ]; then
        # Two shapes of "someone else is doing this": a worker of this role
        # (pidfile, keyed on the artifact number), or any session holding the
        # plan's claim. Wait on whichever is live — with neither, a bare
        # `break` here spins the whole loop at full speed until MAX_ITERATIONS.
        wait_pidfile="$(wf_orch_dir)/logs/${pln_id#*-}-${role}.pid"
        wait_claimfile="$(wf_claim_dir "$artifact")/.wf-claim"
        waited=0
        while [ "$waited" -lt "$ORCH_PEER_WAIT" ]; do
          other_pid=$(cat "$wait_pidfile" 2>/dev/null || echo "")
          [ -n "$other_pid" ] || other_pid=$(sed -n '2p' "$wait_claimfile" 2>/dev/null || echo "")
          [ -n "$other_pid" ] && kill -0 "$other_pid" 2>/dev/null || break
          sleep 5
          waited=$((waited + 5))
        done
        if [ "$waited" -ge "$ORCH_PEER_WAIT" ]; then
          $as_json || echo "  ($role for $artifact still running after ${waited}s — leaving it to finish)"
          result="peer-running"; break
        fi
        $as_json || echo "  (waited ${waited}s for an already-running $role)"
        continue   # re-read the state that worker just wrote
      fi

      # Did the worker park instead of progressing?
      if gate_open "$pln_id" || gate_open "$id"; then
        probe_id="$pln_id"; gate_open "$pln_id" || probe_id="$id"
        gate_info=$(gate_line "$probe_id"); result="blocked-on-human"; break
      fi

      # A worker that ticked steps but did not change state is still advancing
      # a long plan — keep driving it. Only a launch that moved NOTHING (state
      # and step checklist both unchanged) counts as no-progress.
      if [ "$(progress_sig "$pln_id")" = "$sig_before" ]; then
        result="no-progress"; break
      fi
      attempts_reset "$pln_id"
    done

    final_state=$(plan_state "$pln_id")
    [ -n "$final_state" ] || final_state="none"

    if $as_json; then
      printf '{\n'
      printf '  "artifact": "%s",\n' "$target"
      printf '  "plan": "%s",\n' "$pln_id"
      printf '  "state": "%s",\n' "$final_state"
      printf '  "result": "%s",\n' "$result"
      if [ -n "$gate_info" ]; then
        printf '  "gate": { "name": "%s", "question": "%s", "context": "%s" },\n' \
          "$(printf '%s' "$gate_info" | cut -f2)" \
          "$(printf '%s' "$gate_info" | cut -f4 | sed 's/"/\\"/g')" \
          "$(printf '%s' "$gate_info" | cut -f5)"
      fi
      # What a caller may do NEXT without a person, and until when.
      #
      # An external driver reading exit 20 knows only "a human owns this". It
      # cannot tell "nobody has authorized anything here" from "the promotions
      # after complete are authorized until the 16th" — and those call for
      # opposite behaviour: one waits for a person, the other carries on into
      # /lv-release. Reporting the posture is what lets exit 20 stay a hard
      # stop while still telling the caller where the ceiling actually is.
      # `unattended` is what needs no grant at all since coordinator WFI-006: release
      # and deploy, minus whatever the project took back with attended_for — plus
      # production-push while the project is pre-launch and not yet live_from
      # (LVI-036, the same rule lv-autonomy.sh applies).
      auto_un=""
      auto_att=" $(wf_cfg_list orchestrator.autonomy.attended_for | tr '\n' ' ') "
      auto_cand="release deploy"
      auto_live=$(wf_cfg projectProfile.live_from "")
      case "$auto_live" in null|'~'|Null|NULL) auto_live="" ;; esac
      if [ "$(wf_cfg projectProfile.tier "")" = pre-launch ] \
         && { [ -z "$auto_live" ] || [ "$auto_live" \> "${LV_AUTONOMY_TODAY:-$(wf_today)}" ]; }; then
        auto_cand="$auto_cand production-push"
      fi
      for auto_a in $auto_cand; do
        case "$auto_att" in *" $auto_a "*) ;; *) auto_un="${auto_un:+$auto_un }$auto_a" ;; esac
      done
      printf '  "autonomy": { "mode": "%s", "unattended": "%s", "covers": "%s", "expires": "%s" },\n' \
        "$(wf_cfg orchestrator.autonomy.mode attended)" \
        "$auto_un" \
        "$(wf_cfg_list orchestrator.autonomy.standing_for | tr '\n' ' ' | sed 's/ $//')" \
        "$(wf_cfg orchestrator.autonomy.expires_on '')"
      printf '  "steps": ['
      first=true
      for s in "${steps[@]+"${steps[@]}"}"; do
        $first || printf ', '
        printf '"%s"' "$s"; first=false
      done
      printf ']\n}\n'
    else
      echo
      case "$result" in
        done)             echo "✓ $pln_id → $final_state" ;;
        blocked-on-human) echo "⏸ $pln_id → $final_state — GATE: $(printf '%s' "$gate_info" | cut -f2): $(printf '%s' "$gate_info" | cut -f4)" ;;
        no-progress)      echo "⏹ $pln_id → $final_state — no progress" ;;
        error)            echo "✗ $pln_id → $final_state — worker error" ;;
      esac
    fi

    [ "$result" = "done" ] && attempts_reset "$pln_id"

    case "$result" in
      done)             exit 0 ;;
      blocked-on-human) exit 20 ;;
      abandoned)        echo "$pln_id was abandoned — nothing to drive." >&2; exit 40 ;;
      peer-running)     echo "$pln_id: a $role worker is already running — re-drive when it exits." >&2; exit 41 ;;
      no-progress)      exit 30 ;;
      *)                exit 1 ;;
    esac
    ;;
esac
