#!/usr/bin/env bash
# lv-rack.sh — the workflow board for every harness-enabled project, as one grid.
# The overseer rung (LVI-014): run it from a coordinator, through its
# scripts/lv-exec.sh, or /lv-rack.
#
#   lv-rack.sh [--watch [seconds]] [--plain] [--all] [--include-dormant]
#   lv-rack.sh --stop-all        stop every live daemon, remembering which
#   lv-rack.sh --resume          start again exactly the ones --stop-all stopped
#   lv-rack.sh --list-daemons    print live daemons; exit 3 if there are any
#   lv-rack.sh --dormant         list every project, on or dormant
#   lv-rack.sh --sleep <name>    make a project dormant: no column, no scan
#   lv-rack.sh --wake <name>     put a dormant project back on the board
#   lv-rack.sh --surge <name|all> [--for 24h|--off]   double a project's caps for a while (`u` live, LVI-080)
#   lv-rack.sh --order           which project's tests go first, the queue, what is held (`o` live, LVI-117)
#   lv-rack.sh --followups       what runs by itself when something finishes (`f` live, LVI-120)
#   lv-rack.sh --machine         what the machine is doing, and what test runs cost (`p` live, LVI-119)
#   lv-rack.sh --services        every project's services: state, checkout, how long up
#   lv-rack.sh --hosts           the hosts the owner runs things on, from the hosts hook (`h` live)
#   lv-rack.sh --deps            who depends on whom, and edges only one side declares (`g` live)
#   lv-rack.sh --decide          the issues a blind sweep left for the operator (LVI-051)
#   lv-rack.sh --collect         the collector: keep the snapshot every board reads (LVI-048)
#
# --watch repaints only the rows that changed, not the whole screen — no
# flicker.
#
# Projects are sorted by recent activity — the latest of a git commit or an
# orchestrator event — before rendering, most active first, so a project
# that's gone quiet sinks on its own instead of needing manual pruning from
# the registry. Only as many as fit the terminal's width (MAX_COLS) are
# drawn by default; --all shows
# every deployed client. Either way the interactive project picker
# (menu_loop — reached via 'm' in --watch, or automatically after a plain
# run) always lists every project regardless of the cap, so a quiet one is
# still one keypress away.
#
# Walks the project registry (the project-registry hook; see below) and runs
# each client's own
# `lv-tray.sh --fields`: one machine-readable line of counts, no colour, no
# prose. Those lines become columns in a fixed-height table — metric rows,
# one column per project — so the whole portfolio fits on one screen
# regardless of terminal height, unlike stacking each project's own block
# vertically (which is what this replaced: five ~13-line blocks scroll a
# normal terminal well before the fifth one renders).
#
# A `stuck`/`spec-stuck` gate — a plan that hit its attempt budget with no
# forward progress — is a stall, not an ordinary decision waiting on a
# human. It is called out in red on the GATES row and in the project's own
# header, since it is the one state on this board that does not resolve by
# waiting.
#
# The ATTN row names up to 2 of the gated plans per project (most-blocking
# and oldest first), with a "(+N)" tail for the rest — enough to act on
# without opening a terminal there first.
#
# The INTAKE row is bugs in bugs/open/ — filed and not yet specced, so on no
# plan-state row — with the live intake group naming them (`6 prep-surface`,
# `+N` for more groups). Enter lists them, grouped, lead first, `*` on the one
# a spec worker or session holds (`lv-tray-drill.sh row intake`, LVI-050). The
# RUNNING row names the IDs its workers hold after the count.
#
# The RELEASE row is plans complete on `develop` that have never been
# carried through /lv-release — no REGISTRY state shows this, since a plan
# reads `complete` the moment its PR merges to develop, whether /lv-release
# ran yesterday or has never run at all. The DEPLOY row is plans staged on
# `release` but not yet promoted to `main` — validated by /lv-release's E2E
# and just waiting on /lv-deploy. Both yellow when non-zero, same as an
# unanswered gate; a dash means the project has no release/main branch
# split at all, not "nothing pending".
#
# The IDEAS row is briefs still sitting at `## Idea` / `## Exploring` in a
# project's plans/briefs/INDEX.md — thinking that was started and never
# carried to a decision. `Decided` is not counted: that brainstorm finished,
# and it is already visible as specable work and then as `draft`. A `+N` tail
# means N brief files have no row in that index at all (run
# `lv-brainstorm-reindex.sh` in that project); a brief deliberately set aside
# with `lv-brief-park.sh` is in neither number.
#
# A client with no harness installed (no scripts/lv-exec.sh) or too old to
# know --fields is shown as a dashed column rather than skipped silently.
#
# Interactive when run without --watch in a real terminal: after the board,
# a numbered menu picks a project, then a submenu acts on it — toggle its
# orchestrator daemon, run one sweep, kill everything live, tail its recent
# events, list what's gated, open the drill-down below, or stop/resume every
# daemon in the portfolio (the same pair as --stop-all/--resume, and as the
# picker's own 's'/'R', offered here because this is where a daemon gets
# turned on and off). --watch and any
# non-interactive invocation (piped, cron, `lv-rack --plain` redirected
# to a file) skip the menu — it only ever shows when both stdin and stdout
# are a TTY.
#
# ── Drilling into a cell ────────────────────────────────────────────────
#
# Under --watch the arrow keys move a cell cursor (left/right across
# projects, up/down through the metric rows) and Enter opens the cell:
# `project-a / running` lists the three live workers, one of those opens
# its plan, its files and its logs, and a log opens in a pager that can
# FOLLOW a worker still writing it. Esc bubbles back up one level at a time,
# m returns to the board in one key from any depth. Enter on a daemon cell opens
# that daemon's menu (start/stop, sweep, kill, its logs), and on a services cell
# the services screen for that project alone. `a` is the old project action menu, still one
# keypress away, and `d` starts or stops the highlighted project's daemon
# outright — Enter used to open that menu before the drill-down took the key,
# so the toggle keeps a key of its own rather than living two levels down.
# `s` and `R` stop and resume every daemon in the portfolio.
#
# Those four action keys — d, a, s, R — mean the same thing at EVERY level:
# inside a drill list, inside the project action menu, and inside the pager
# reading a live worker's log, all through board_action_key. A level used to
# be the one place you could not act on what it was about (the daemon row's
# own drill listed the daemon's logs with no way to stop it), and noticing
# from three levels down that a daemon should be off meant Esc, Esc, Esc, d.
# A drill level re-fetches itself after an action, since the numbers behind
# it are exactly what just changed.
#
# Every level but the first is one call to that project's own
# `scripts/lv-exec.sh lv-tray-drill.sh`, whose list lines carry the argv of
# the next call. So the coordinator holds no model of what a plan or a gate or a log is:
# a new kind of thing to open is added in the library and appears here with
# no change to this file, exactly like --fields and the grid.
#
# ── Answering from the board ────────────────────────────────────────────
#
# `t` (attend) at any drill level starts an interactive Claude session in
# that project on `/lv-attend <ID>`, where <ID> is the plan, bug or brief the
# highlighted line points at (else the one the level is about). The board
# steps aside while the session runs and comes back where it was when it
# exits. No id in sight means `/lv-attend` on the whole queue. On the release
# or deploy row (or its drill), `t` starts `/lv-release` or `/lv-deploy`
# instead — those skills answer their own RELEASE/DEPLOY gate, so a plan id
# from the list would attend the wrong thing; the project menu offers both
# too. This is the
# first step toward answering the pipeline from a UI; scoping the session to that one plan is the library's side (WFI-007).
# WF_ATTEND_CMD replaces `claude` so the tests never start a real session.
#
# ── Snapshots, and how old what you are looking at is ──────────────────
#
# Every level of this — the grid and each drill level — is a SNAPSHOT with a
# time on it, cached as JSON under the coordinator's .claude/orchestrator/board-cache/,
# and the cache is always painted FIRST. Walking back out of a drill used to
# re-collect the whole portfolio before it would redraw (a few seconds of
# shelling into every client), which made Esc feel like a wall; now popping a
# level, leaving the browser, and reopening a level you have already seen all
# repaint instantly from the snapshot, and the fetch that refreshes it runs
# behind the frame you are already reading.
#
# Since a shown frame can therefore be old, its AGE is drawn rather than
# assumed: each project column is tinted by how long ago THAT project's
# numbers were collected — white ≤30s, grey ≤45s, dark grey beyond. The tint
# is keyed on the snapshot's own timestamp, never on when the screen was last
# painted, so a repaint of stale data stays grey instead of lying about being
# fresh. With the poll at 60s the third shade is exactly the window between a
# refresh falling due and its results landing.
#
# Alert colours win over the tint: a stuck gate stays red and a waiting one
# stays yellow at any age. The tint says "how sure are we", not "what is it".
#
# Polling continues while you are inside the drill-down and inside a file
# view (board_tick), so what you come back to is current without a blocking
# reload. Without jq the cache is simply skipped — the board still works,
# it just re-collects on a cold start like it used to.
#
# ── Two processes: the collector and its boards (LVI-048) ───────────────
#
# The grid is collected by ONE process per coordinator, `lv-rack.sh
# --collect`, and every board — --watch, --plain, the picker, however many are
# open — only reads grid.json and paints it. A board starts the collector when
# no fresh heartbeat exists, and the collector exits after LV_RACK_IDLE_SECS
# (300) with no reader. Action results reach it as request files
# (requests/refresh-<project>), so a daemon toggled on one board shows on all
# of them. --plain is instant when a collector is already running. Drill
# levels are still fetched by the board on demand. See "The collector" below
# and docs/rack-collector.md.
#
# Reading the board is read-only; the menu is not — starting or killing a
# daemon, sweeping, or killing workers all change what that project's harness
# is doing unattended, all routed through that project's own
# scripts/lv-exec.sh so the versioned dispatch stays intact.
#
# Exit 0 for the board and the menu. --list-daemons exits 3 when at least one
# daemon is live, and --stop-all exits 3 when one would not stop, so a deploy
# script can branch on it.
#
# ── Suspend and resume, portfolio-wide ──────────────────────────────────
#
# Deploying a new harness version rewrites every client's scripts/v*/ while
# that client's daemon may be mid-sweep, re-reading lv-orchestrate.sh and its
# libraries out of the directory being rewritten. The 8.6.0 deploy on
# 2026-09-16 ran with one client's daemon live and came through clean — that is
# luck, not a guarantee, and the failure it risks (a sweep reading a
# half-written script folder) surfaces as confusing behaviour an hour later
# rather than as an error at the time.
#
# --stop-all records which projects had a live daemon and then stops each.
# --resume starts exactly those again and clears the record. The record is the
# whole point: stopping everything is easy, putting it back the way it was is
# what nobody does by hand, so daemons quietly stay off for days after a
# deploy and the pipeline looks idle when it is merely switched off.
#
# The record is the coordinator's own state, not any one client's — "which
# daemons were running across the portfolio" is a coordinator fact — so it lives in its
# gitignored .claude/orchestrator/. Client logs still go to the client, the
# same as toggle_daemon already does.
#
# ── Dormant projects (LVI-027) ──────────────────────────────────────────
#
# A parked or retiring project still cost a full lv-tray.sh --fields on every
# refresh and still took a column, because every registered project was
# scanned. `z` under --watch (or `z` in the picker) opens a list of every
# project with an on/off toggle; --sleep/--wake/--dormant do the same from a
# script. A dormant project is neither scanned nor drawn.
#
# A project with a live daemon is always on, whatever its toggle, and cannot
# be put to sleep while it runs: hiding a pipeline that is dispatching work is
# how a stuck gate goes unseen for a week. --include-dormant is the snapshot
# that shows everything; --all keeps meaning "every column that is scanned",
# so `--plain --all` (what /lv-rack summarises) leaves parked projects out.
# The daemon checks — --list-daemons,
# --stop-all, --resume — never honour the hide: they read the pidfiles of
# every registered project, since a stray daemon in a hidden project is the
# one a deploy most needs to find.
#
# The dormant set is the coordinator's own state, beside the suspend record:
# one project path per line in .claude/orchestrator/dormant.
#
# ── Updating the portfolio from the board (LVI-026) ─────────────────────
#
# The `harness` row is each client's .claude/workflow-version against the
# library's VERSION (the library found through the coordinator's
# .claude/workflow-source), yellow when they differ. `U` runs the library's
# deploy-all.sh from the board and refreshes afterwards. It refuses, and says
# why, when LIBRARY-LOCK.md is held (another session is mid-edit, and deploy
# would publish its half-edit to every client), when the library's tracked
# tree is dirty (a deploy ships what is on disk, not what is committed), and
# when the library's own suite is red. A green suite is the approval: no
# prompt follows it. The suite is the one CONTRIBUTING.md names, every
# tests/*.sh; LV_RACK_SUITE replaces it (tests, or a faster local gate).

set -uo pipefail
# The argv the board started with, for `X` (restart on a newer deploy): exec
# runs it again through the coordinator's lv-exec.sh, which picks the newest
# version folder.
ORIG_ARGS=("$@")

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# The ID prefixes (LV_PLN, LV_WORK_RE). The board spans projects, so it reads
# the coordinator's map; the library defaults are always accepted anyway.
# shellcheck source=lv-ids.sh
. "$HERE/lv-ids.sh"
# shellcheck source=lv-portable.sh
. "$HERE/lv-portable.sh"

# rack_clock — the header's time, labelled with its zone (LVI-037). The rack
# spans projects, so no one levain.yml names the zone: LV_TZ, else the
# machine's own. An empty TZ means UTC to date(1), so it is never set empty.
rack_clock() {
  if [ -n "${LV_TZ:-}" ]; then TZ="$LV_TZ" date '+%Y-%m-%d %H:%M:%S %Z'
  else date '+%Y-%m-%d %H:%M:%S %Z'; fi
}
# The coordinator this board belongs to: its state (the suspend record, the
# snapshot cache) lives in that project's gitignored .claude/orchestrator/.
# Run through its scripts/lv-exec.sh from inside the project, which is how
# lv-exec.sh finds it. LV_COORD_DIR tells THIS script which project is the
# coordinator. It does not tell lv-exec.sh anything: the board runs every
# client's lv-exec.sh with LV_COORD_DIR still set, so the dispatcher must
# ignore it (LVI-022). A shim elsewhere on PATH therefore cds into the
# coordinator before it execs lv-exec.sh, and sets LV_COORD_DIR as well.
COORD_DIR="${LV_COORD_DIR:-${CLAUDE_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}}"
# LV_DEPLOYMENTS / LV_SUSPEND_STATE are a test seam, unset in normal use (the
# WF_ names from before 14.0.0 are still read).
# Without them the only way to exercise stop/resume is to stop real daemons on
# real clients, which is exactly the thing you want proven before you trust it.
DEPLOYMENTS="${LV_DEPLOYMENTS:-${WF_DEPLOYMENTS:-}}"
SUSPEND_STATE="${LV_SUSPEND_STATE:-${WF_SUSPEND_STATE:-$COORD_DIR/.claude/orchestrator/daemons-suspended}}"
DORMANT_STATE="${LV_DORMANT_STATE:-$COORD_DIR/.claude/orchestrator/dormant}"
# The library this coordinator deploys from: the harness row's reference
# version, and the deploy-all.sh behind `U`. LV_LIBRARY_DIR is the test seam.
LIB_DIR="${LV_LIBRARY_DIR:-}"
[ -z "$LIB_DIR" ] && [ -f "$COORD_DIR/.claude/workflow-source" ] && LIB_DIR=$(head -1 "$COORD_DIR/.claude/workflow-source")
# The blind sweep's state — pid, result, logs, held fixes (lv-library-sweep.sh,
# LVI-031). LV_SWEEP_STATE is the test seam.
SWEEP_STATE="${LV_SWEEP_STATE:-$COORD_DIR/.claude/orchestrator/library-sweep}"
# `U`'s own record: one log per deploy (suite, deploy-all.sh, publish), so a
# red line that scrolled off the board can be read afterwards (LVI-062).
# LV_DEPLOY_LOGS is the test seam.
DEPLOY_LOGS="${LV_DEPLOY_LOGS:-$COORD_DIR/.claude/orchestrator/deploy-logs}"
# The board's own settings (`,`): key=value lines, gitignored coordinator
# state. LV_RACK_SETTINGS is the test seam.
RACK_SETTINGS="${LV_RACK_SETTINGS:-$COORD_DIR/.claude/orchestrator/rack-settings}"
# The coordinator's harness version when this board started. A deploy (a
# sweep's, or `U`) moves .claude/workflow-version on; the board is still the
# old code until it restarts, and the library line says so.
BOARD_V=""
[ -f "$COORD_DIR/.claude/workflow-version" ] && IFS= read -r BOARD_V < "$COORD_DIR/.claude/workflow-version"
# Auto-heal's cool-down, in seconds, between two sweeps it starts itself.
AUTO_HEAL_GAP="${LV_AUTO_HEAL_GAP:-600}"

# The snapshot cache — see "Snapshots" below. The coordinator's own state, like
# the suspend record: "what the portfolio last looked like" is a coordinator
# fact, not any one client's. LV_BOARD_CACHE (or WF_BOARD_CACHE) is the test seam.
CACHE_DIR="${LV_BOARD_CACHE:-${WF_BOARD_CACHE:-$COORD_DIR/.claude/orchestrator/board-cache}}"
GRID_SNAPSHOT="$CACHE_DIR/grid.json"

# The project list comes from the project-registry hook (LVI-013): the owner's
# pack when one answers it, else the library's deployments.txt (named by the
# coordinator's .claude/workflow-source), else the coordinator's own
# `coordinates:` list. Written once per run into the cache, so every reader
# below keeps reading a plain file. A failing hook leaves no file, and the
# board says it found no registry rather than drawing a wrong one.
# The collector re-reads it before every full collect (registry_refresh), since
# it outlives any one board.
REGISTRY_FROM_HOOK=false
registry_refresh() {
  $REGISTRY_FROM_HOOK || return 0
  local lib="" tmp="$DEPLOYMENTS.tmp.$$"
  [ -f "$COORD_DIR/.claude/workflow-source" ] && lib=$(head -1 "$COORD_DIR/.claude/workflow-source")
  mkdir -p "$CACHE_DIR" 2>/dev/null
  CLAUDE_PROJECT_DIR="$COORD_DIR" LV_LIBRARY="$lib" "$HERE/lv-hook.sh" project-registry \
    </dev/null > "$tmp" 2>/dev/null \
    && mv -f "$tmp" "$DEPLOYMENTS" || rm -f "$DEPLOYMENTS" "$tmp"
}
if [ -z "$DEPLOYMENTS" ]; then
  DEPLOYMENTS="$CACHE_DIR/registry.txt"
  REGISTRY_FROM_HOOK=true
  registry_refresh
fi
HAVE_JQ=false; command -v jq >/dev/null 2>&1 && HAVE_JQ=true

# ── The collector and its readers (LVI-048) ─────────────────────────────
# One process per coordinator collects; every board reads. The files, all in
# CACHE_DIR:
#   grid.json         the snapshot (see "Snapshots"), written atomically
#   collector.hb      "<pid> <started> <beat> <idle|collecting> <seq>", rewritten
#                     every tick; seq counts the snapshots this collector saved
#   collector.lock/   mkdir-held; pid inside names the one collector
#   readers/<pid>     one per open board ("plain-<pid>" for --plain), carrying
#                     "interval=<s> dormant=<0|1>"
#   requests/refresh-<project>[@<token>], requests/refresh-all[@<token>]
#   served/<token>    written once the snapshot answering that request is saved
# The LV_RACK_* knobs are for tests and the impatient; the defaults are the board's.
COLLECTOR_HB="$CACHE_DIR/collector.hb"
COLLECTOR_LOCK="$CACHE_DIR/collector.lock"
COLLECTOR_LOG="$CACHE_DIR/collector.log"
REQ_DIR="$CACHE_DIR/requests"
SERVED_DIR="$CACHE_DIR/served"
READERS_DIR="$CACHE_DIR/readers"
COLLECT_SECS="${LV_RACK_COLLECT_SECS:-60}"      # a full collect, when no reader asks for faster
COLLECTOR_IDLE="${LV_RACK_IDLE_SECS:-300}"      # exit after this long with no reader
COLLECTOR_STALE="${LV_RACK_STALE_SECS:-15}"     # a heartbeat older than this is a dead collector
COLLECTOR_TICK="${LV_RACK_TICK:-1}"
# One pidfile per open board (the coordinator's LVI-103). Coordinator state,
# beside the cache rather than in it: LV_RACK_BOARDS is the test seam.
BOARDS_DIR="${LV_RACK_BOARDS:-$COORD_DIR/.claude/orchestrator/rack/boards}"
COLLECTOR_VER="$CACHE_DIR/collector.version"
# No jq, no JSON, so no collector: the board then collects in-process as it did
# before LVI-048. LV_RACK_COLLECTOR=off forces that.
USE_COLLECTOR=false
$HAVE_JQ && [ "${LV_RACK_COLLECTOR:-on}" != off ] && USE_COLLECTOR=true

# A coordinator runs no pipeline and has no lv-tray.sh, so it is never a
# column. A registry lists it all the same when it names every install (the
# one deploy-all reads does), this board's own coordinator included.
is_coordinator() {
  local cfg; lv_config_into cfg "$1"
  grep -qsE '^role:[[:space:]]*"?coordinator"?[[:space:]]*$' "$cfg"
}

# A client's harness, on either side of the 14.0.0 rename. hx_resolve <dir>
# <lv-script> sets HX_EXEC and HX_NAME: lv-exec.sh by the lv- name, or a 13.x
# client's wf-exec.sh by the name the script had there. It fails when the
# client has no harness. hx <lv-script> [args] runs it from the client's dir.
# During the cutover the rack drives both kinds at once, so nothing below
# names a wf- script directly.
hx_resolve() {
  if [ -x "$1/scripts/lv-exec.sh" ]; then HX_EXEC=scripts/lv-exec.sh; HX_NAME="$2"
  elif [ -x "$1/scripts/wf-exec.sh" ]; then
    HX_EXEC=scripts/wf-exec.sh
    case "$2" in
      lv-tray.sh)       HX_NAME=wf-board.sh ;;
      lv-tray-drill.sh) HX_NAME=wf-board-drill.sh ;;
      *)                HX_NAME="wf-${2#lv-}" ;;
    esac
  else return 1; fi
}
hx() { local s="$1"; shift; hx_resolve . "$s" || return 127; "$HX_EXEC" "$HX_NAME" "$@"; }
has_harness() { hx_resolve "$1" lv-exec.sh; }

mode=""
mode_arg=""
# lv-surge.sh's own flags, passed through by --surge (--for, --off).
surge_args=()
watch_mode=false
watch_secs=60
plain=false
show_all=false
include_dormant=false
# How many project columns fit across the terminal — recomputed by
# compute_shown from the current width, so a wide terminal shows more of the
# portfolio and a resize is picked up on the next refresh.
MAX_COLS=4

usage() { sed -n '2,21p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit "${1:-1}"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --watch) watch_mode=true
             if [ "${2:-}" ] && [ "${2#-}" = "${2}" ]; then watch_secs="$2"; shift; fi
             shift ;;
    --plain) plain=true; shift ;;
    --all) show_all=true; shift ;;
    --include-dormant) include_dormant=true; shift ;;
    --stop-all) mode="stop-all"; shift ;;
    --resume) mode="resume"; shift ;;
    --list-daemons) mode="list-daemons"; shift ;;
    --dormant) mode="dormant"; shift ;;
    --services) mode="services"; shift ;;
    --hosts) mode="hosts"; shift ;;
    --deps) mode="deps"; shift ;;
    --order) mode="order"; shift ;;
    --followups) mode="followups"; shift ;;
    --machine) mode="machine"; shift ;;
    --decide) mode="decide"; shift ;;
    --collect) mode="collect"; shift ;;
    --sleep|--wake)
      [ -n "${2:-}" ] || { echo "lv-rack: $1 needs a project name" >&2; usage 1; }
      mode="${1#--}"; mode_arg="$2"; shift 2 ;;
    --surge)
      [ -n "${2:-}" ] || { echo "lv-rack: --surge needs a project name, or all" >&2; usage 1; }
      mode="surge"; mode_arg="$2"; shift 2 ;;
    --for)
      [ -n "${2:-}" ] || { echo "lv-rack: --for needs a duration, e.g. 24h" >&2; usage 1; }
      surge_args+=(--for "$2"); shift 2 ;;
    --off) surge_args+=(--off); shift ;;
    -h|--help) usage 0 ;;
    *) echo "lv-rack: unknown argument '$1'" >&2; usage 1 ;;
  esac
done

if $plain || [ ! -t 1 ]; then
  B=""; DIM=""; R=""; GRN=""; YEL=""; RED=""; CYN=""; REV=""
  AGE0=""; AGE1=""; AGE2=""
else
  B=$'\033[1m'; DIM=$'\033[2m'; R=$'\033[0m'
  GRN=$'\033[32m'; YEL=$'\033[33m'; RED=$'\033[31m'; CYN=$'\033[36m'; REV=$'\033[7m'
  # The three ages of a number: just-collected, going stale, and old enough
  # that a refresh is already due or in flight. Bright white → white → bright
  # black, which every 256-colour terminal renders as a genuine descent into
  # the background rather than three shades you have to squint at.
  AGE0=$'\033[97m'; AGE1=$'\033[37m'; AGE2=$'\033[90m'
fi

# "cooking" is drawn in a rainbow that scrolls right through the word, one step
# per board tick (operator 2026-11-13). xterm-256 red → orange → yellow → green
# → cyan → blue → violet → magenta. Empty under --plain or a pipe, so the word
# is then printed plain like every other cell.
if [ -n "$R" ]; then RAINBOW=(196 208 226 46 51 33 93 201); else RAINBOW=(); fi
rainbow_phase=0

# Age bucket boundaries, in seconds since THAT column was collected. The
# third bucket is deliberately open-ended: at the default 60s poll it is the
# window between a refresh falling due and its results landing, so a column
# sitting in dark grey is the visible answer to "is this thing still running".
AGE_FRESH=30
AGE_MID=45

# sel_idx: the project column highlighted in hybrid --watch (arrow-key
# selection). Empty everywhere else, including plain --watch and the
# non-interactive board — render_text's header loop only compares against
# it, never requires it, so an empty string is a safe "no highlight" value
# under `set -u`. interactive_watch mirrors the same TTY check the plain
# menu already gated on, just readable from inside the --watch loop too.
sel_idx=""
interactive_watch=false
BOARD_TTY=""
BOARD_NOTES=""

# sel_name — the project sel_idx currently points at, remembered by NAME so a
# refresh that re-sorts the columns can put the cursor back on the same
# project rather than on whatever slid into that slot. Kept in step by
# set_sel_idx, which is how the cursor is moved everywhere below.
sel_name=""

# sel_row: which metric ROW the cell cursor is on, as an index into
# ROW_LABELS. Together with sel_idx it names one CELL — "project-a /
# running" — which is what Enter drills into. Empty in every non-interactive
# mode, exactly like sel_idx, so the same render path serves a piped board.
#
# ROW_LABELS is the grid's rows in the order render_text prints them, and it
# is also the metric vocabulary lv-tray-drill.sh routes on (`row <metric>`).
# One list, so a row added to the grid and a row you can open are the same
# thing by construction — the alternative is a board with a cell nothing
# happens on and no way to tell which.
#
# Two rows open a screen of this script's own instead of a drill: Enter on
# `daemon` opens daemon_menu (start/stop, sweep, kill, its logs) and Enter on
# `services` opens services_screen for that one project. Both used to be
# reachable only by a letter (`d`, `v`), and `services` was drawn on the grid
# but skipped by the cursor.
ROW_LABELS=(daemon services running gates attn intake ideas draft ready active verify testing
            accept complete abandoned release deploy registry)
sel_row=""
# One stop past the grid's rows: the library line under it (heal, restart).
# Not in ROW_LABELS, because it is not a metric and nothing drills into it;
# sel_row equal to LIB_ROW means the cursor is on that line.
LIB_ROW=${#ROW_LABELS[@]}
NAV_ROWS=$(( LIB_ROW + 1 ))

# key_eof: set by read_key when stdin is closed rather than merely quiet. Every
# keyboard loop here treats "no key" as "try again", which is correct for a
# timeout and an infinite spin for EOF.
key_eof=false
# eof_streak: consecutive timed reads that came back as exit 1 without
# spending their timeout — see read_key, where a closed stdin is told apart
# from a bash 3.2 `-t` expiry by exactly this run.
eof_streak=0

# win_start/win_end/shown_n: the sliding window of columns the grid
# actually draws — [win_start, win_end) into the activity-sorted arrays,
# shown_n = win_end - win_start. Set by compute_shown, read by render_text
# and by the hybrid --watch key handler so both agree on which columns are
# on-screen. win_start persists across frames (unlike shown_n/win_end,
# which compute_shown derives fresh each time) so arrow keys can slide it
# one column at a time rather than jumping whole pages.
win_start=0
win_end=0
shown_n=0

# Background refresh state (hybrid --watch only, and only without a
# collector — no jq, or LV_RACK_COLLECTOR=off; with one, `refreshing` follows
# the collector's heartbeat instead). A full collect_all()
# shells out to every client's lv-tray.sh --fields — real subprocess
# work that can take a few seconds — so it now runs in a backgrounded
# subshell that serializes its findings to refresh_file, while the main
# loop keeps polling read_key on a short timeout. That's what makes arrow
# navigation instant even mid-refresh: moving sel_idx and repainting only
# ever touches the arrays already in memory, never waits on the fetch.
# refreshing/spin_i drive the header glyph so there's still a visible
# "working" signal, without the ticking clock that used to rewrite the
# header (and read as a bounce) on every single redraw.
refresh_pid=""
refresh_file=""
refreshing=false
# Set by skill_session when a Claude session hands the terminal back, along
# with to_main below, so every level it can be started from unwinds; then
# resume_board turns it into a fresh collect: the session moved plans, so the
# level it was opened from is stale — usually emptied.
back_to_board=false
# Set by `m` on any screen below the board, and by skill_session. Every level
# returns at once on it instead of one level up, which is Esc's job; the board
# (or, without --watch, the picker) is where it stops and is cleared. q quits,
# and only on the main screen: it used to mean "back to the board" one level
# down and "quit" on the board itself.
to_main=false
spin_i=0
SPIN_FRAMES=("⏳" "⌛")
# A sweep in flight on the library line: three hearts filling like a charging
# light, one step per tick.
HEART_FRAMES=("♡♡♡" "♥♡♡" "♥♥♡" "♥♥♥")
heart_i=0
IDLE_GLYPH="·"
POLL_SECS=1
next_refresh_at=0

# ── Gather ──────────────────────────────────────────────────────────────
# Bash 3.2 (macOS default) has no associative arrays, so each metric gets
# its own indexed array, all kept in step by project position.
names=(); paths=(); statuses=()
f_daemon=(); f_running=()
f_gates=(); f_gates_stuck=(); f_gates_blocked=()
f_draft=(); f_ready=(); f_active=(); f_verify=(); f_testing=(); f_complete=(); f_abandoned=()
f_registry=(); f_attn=(); f_release=(); f_deploy=(); f_ideas=(); f_ideas_drift=(); f_accept=(); f_claims=()
# f_running_ids: the IDs the running row counts (PLN-121, BUG-122). f_intake /
# f_intake_group: open bugs and the live intake group naming them (LVI-050).
f_running_ids=(); f_intake=(); f_intake_group=()
# f_svc: the services manifest and health probe ("<declared>\t<slug>\t<ids up by
# health>"), taken by the collector so a frame never curls. f_tray: the raw
# `lv-tray.sh --fields` line, every key, so a key the grid does not draw yet
# reaches the snapshot without a collector change (docs/proposals/rack-rows.md).
# f_dormant: 1 when the project is dormant and was scanned only because a reader
# asked for --include-dormant; the UI drops it otherwise.
f_svc=(); f_tray=(); f_dormant=()
# f_ts: when THIS project's numbers were collected, per project rather than
# per frame. A collect walks every client in turn and a menu action re-fetches
# exactly one, so "the frame's age" is several different ages — and the column
# that was just refreshed is precisely the one you want to see go white again.
f_ts=()

# reset_fields — every project-keyed array emptied, in one place.
reset_fields() {
  names=(); paths=(); statuses=()
  f_daemon=(); f_running=()
  f_gates=(); f_gates_stuck=(); f_gates_blocked=()
  f_draft=(); f_ready=(); f_active=(); f_verify=(); f_testing=(); f_complete=(); f_abandoned=()
  f_registry=(); f_attn=(); f_release=(); f_deploy=(); f_ideas=(); f_ideas_drift=(); f_accept=(); f_ts=(); f_claims=()
  f_running_ids=(); f_intake=(); f_intake_group=()
  f_svc=(); f_tray=(); f_dormant=()
}

# fetch_one <project_path> — one project's status line, as a single
# 0x1f-separated record (status first, then the same fields lv-tray.sh
# --fields reports, "-"/0 for anything not "ok") — 0x1f rather than a tab
# because `attn` is legitimately empty when nothing is gated, and a tab is
# IFS whitespace: `read -ra` collapses a run of it and silently drops the
# empty field, one short of what apply_record expects (same convention
# wf_registry_rows uses, per lv-orch-lib.sh, for the same reason). Factored
# out of collect() so the interactive menu can re-fetch just the one
# project it acted on (toggle_daemon → refresh_one) without re-querying
# all five.
fetch_one() {
  local project_path="$1" status line
  if [ ! -d "$project_path" ]; then
    status="missing"
  elif ! has_harness "$project_path"; then
    status="noharness"
  elif line=$(cd "$project_path" && hx lv-tray.sh --fields 2>/dev/null) && [ -n "$line" ]; then
    status="ok"
  else
    status="failed"
  fi

  # Fields 25-27 ride after everything an older reader knows: the services
  # manifest and probe, the raw --fields line, and the dormant flag.
  local svc="" dormant=0
  [ "$status" != missing ] && svc=$(sv_manifest "$project_path")
  is_dormant "$project_path" && ! daemon_alive "$project_path" && dormant=1
  if [ "$status" != "ok" ]; then
    printf '%s\x1f-\x1f-\x1f-\x1f0\x1f0\x1f-\x1f-\x1f-\x1f-\x1f-\x1f-\x1f-\x1f-\x1f-\x1f-\x1f-\x1f-\x1f-\x1f0\x1f%s\x1f\x1f\x1f\x1f\x1f%s\x1f\x1f%s\n' "$status" "$(date +%s)" "$svc" "$dormant"
    return 0
  fi

  local tok key val
  local daemon="-" running=0 gates=0 gates_stuck=0 gates_blocked=0
  local draft=0 ready=0 active=0 verify=0 testing=0 accept=0 complete=0 abandoned=0 registry="-" attn="" release="-" deploy="-"
  local ideas=0 ideas_drift=0 claims="" running_ids="" intake=0 intake_group="" intake_groups=0
  IFS=$'\t' read -ra _toks <<< "$line"
  for tok in "${_toks[@]}"; do
    key="${tok%%=*}"; val="${tok#*=}"
    case "$key" in
      daemon)       daemon="$val" ;;
      running)      running="$val" ;;
      gates)        gates="$val" ;;
      gates_stuck)  gates_stuck="$val" ;;
      gates_blocked) gates_blocked="$val" ;;
      draft)        draft="$val" ;;
      ready)        ready="$val" ;;
      active)       active="$val" ;;
      verify)       verify="$val" ;;
      testing)      testing="$val" ;;
      # accept:manual. An older client emits no key; the 0 default stands.
      accept)       accept="$val" ;;
      complete)     complete="$val" ;;
      abandoned)    abandoned="$val" ;;
      registry)     registry="$val" ;;
      attn)         attn="$val" ;;
      release_pending) release="$val" ;;
      deploy_pending) deploy="$val" ;;
      # Briefs still at Idea/Exploring — thinking that was started and never
      # carried to a decision — plus the count of brief files missing from
      # INDEX.md. A client on an older harness emits neither key; the 0
      # defaults above stand in, so a mixed-version portfolio shows a row of
      # zeros rather than a broken grid.
      brainstorms)       ideas="$val" ;;
      brainstorms_drift) ideas_drift="$val" ;;
      # Live claims held by an attended session (lv-tray.sh). An older client
      # emits no key; empty stands in and the board shows no work in hand.
      claims)       claims="$val" ;;
      # The IDs behind `running`, and filed bugs not yet specced (LVI-050).
      # An older client emits none of these; the defaults stand.
      running_ids)  running_ids="$val" ;;
      intake)       intake="$val" ;;
      intake_group) intake_group="$val" ;;
      intake_groups) intake_groups="$val" ;;
    esac
  done
  # The collection time is the LAST field, so a record written by an older
  # copy of this script (or read out of a stale snapshot) is simply one field
  # short and defaults, rather than shifting every field along by one. Claims
  # ride AFTER it for the same reason: a record without them is one field
  # short, and the timestamp stays where every older reader looks for it.
  # One group names the cell; `+N` says how many more are live.
  [ -n "$intake_group" ] && [ "${intake_groups:-0}" -gt 1 ] 2>/dev/null \
    && intake_group="$intake_group+$((intake_groups - 1))"
  printf '%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\n' \
    "$status" "$daemon" "$running" "$gates" "$gates_stuck" "$gates_blocked" \
    "$draft" "$ready" "$active" "$verify" "$testing" "$complete" "$abandoned" \
    "$registry" "$attn" "$release" "$deploy" "$ideas" "$ideas_drift" "$accept" "$(date +%s)" "$claims" \
    "$running_ids" "$intake" "$intake_group" "$svc" "$line" "$dormant"
}

# push_wait_of <index> — when that project's paced push may go (14:29), `held`
# after a failed deploy, or nothing. From the tray line; an older client sends
# no such key.
push_wait_of() {
  local t="${f_tray[$1]:-}"
  case "$t" in *push_wait=*) ;; *) return 0 ;; esac
  t="${t##*push_wait=}"; t="${t%%$'\t'*}"
  [ "$t" = "-" ] || printf '%s' "$t"
}

# apply_record <record> <append|index> — write a fetch_one record into the
# f_* arrays, either appended (initial collect) or at one index (refresh
# after a menu action). Keeps the two call sites from drifting apart.
apply_record() {
  local rec="$1" where="$2"
  local -a f; IFS=$'\x1f' read -ra f <<< "$rec"
  if [ "$where" = "append" ]; then
    statuses+=("${f[0]}")
    f_daemon+=("${f[1]}"); f_running+=("${f[2]}")
    f_gates+=("${f[3]}"); f_gates_stuck+=("${f[4]}"); f_gates_blocked+=("${f[5]}")
    f_draft+=("${f[6]}"); f_ready+=("${f[7]}"); f_active+=("${f[8]}"); f_verify+=("${f[9]}")
    f_testing+=("${f[10]}"); f_complete+=("${f[11]}"); f_abandoned+=("${f[12]}")
    f_registry+=("${f[13]}"); f_attn+=("${f[14]}"); f_release+=("${f[15]}"); f_deploy+=("${f[16]}")
    # `:-0`: a record written by an older copy of this script, or read back
    # mid-upgrade, is two fields short — default rather than leave a hole the
    # render reads as an empty cell.
    f_ideas+=("${f[17]:-0}"); f_ideas_drift+=("${f[18]:-0}")
    f_accept+=("${f[19]:-0}")
    f_ts+=("${f[20]:-0}")
    f_claims+=("${f[21]:-}")
    f_running_ids+=("${f[22]:-}"); f_intake+=("${f[23]:-}"); f_intake_group+=("${f[24]:-}")
    f_svc+=("${f[25]:-}"); f_tray+=("${f[26]:-}"); f_dormant+=("${f[27]:-0}")
  else
    local idx="$where"
    statuses[$idx]="${f[0]}"
    f_daemon[$idx]="${f[1]}"; f_running[$idx]="${f[2]}"
    f_gates[$idx]="${f[3]}"; f_gates_stuck[$idx]="${f[4]}"; f_gates_blocked[$idx]="${f[5]}"
    f_draft[$idx]="${f[6]}"; f_ready[$idx]="${f[7]}"; f_active[$idx]="${f[8]}"; f_verify[$idx]="${f[9]}"
    f_testing[$idx]="${f[10]}"; f_complete[$idx]="${f[11]}"; f_abandoned[$idx]="${f[12]}"
    f_registry[$idx]="${f[13]}"; f_attn[$idx]="${f[14]}"; f_release[$idx]="${f[15]}"; f_deploy[$idx]="${f[16]}"
    f_ideas[$idx]="${f[17]:-0}"; f_ideas_drift[$idx]="${f[18]:-0}"
    f_accept[$idx]="${f[19]:-0}"
    f_ts[$idx]="${f[20]:-0}"
    f_claims[$idx]="${f[21]:-}"
    f_running_ids[$idx]="${f[22]:-}"; f_intake[$idx]="${f[23]:-}"; f_intake_group[$idx]="${f[24]:-}"
    f_svc[$idx]="${f[25]:-}"; f_tray[$idx]="${f[26]:-}"; f_dormant[$idx]="${f[27]:-0}"
  fi
}

# gate_in_hand <attn-token> <claims> — 0 when a session is working the gate
# right now. A plan's gate is in hand when its number is claimed. RELEASE and
# DEPLOY are one promotion: a deploy gate ("the release tip failed the deploy
# suite") is answered by a new /lv-release as much as by /lv-deploy, so a claim
# on either puts a gate on either in hand.
gate_in_hand() {
  local tok="${1%\~}" claims=",${2:-},"
  tok="${tok%!}"; tok="${tok%%>*}"
  [ "$claims" = ",," ] && return 1
  case "$tok" in
    RELEASE|DEPLOY) [[ "$claims" == *,RELEASE,* || "$claims" == *,DEPLOY,* ]] ;;
    ''|*[!0-9]*) return 1 ;;
    *) [[ "$claims" == *",$((10#$tok)),"* ]] ;;
  esac
}

# project_record <index> — the arrays turned back into one fetch_one record.
# The inverse of apply_record, and the only thing that has to change in step
# with it; the snapshot writer below serialises through this rather than
# naming all twenty fields a second time.
project_record() {
  local i="$1"
  printf '%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s' \
    "${statuses[$i]}" "${f_daemon[$i]}" "${f_running[$i]}" \
    "${f_gates[$i]}" "${f_gates_stuck[$i]}" "${f_gates_blocked[$i]}" \
    "${f_draft[$i]}" "${f_ready[$i]}" "${f_active[$i]}" "${f_verify[$i]}" \
    "${f_testing[$i]}" "${f_complete[$i]}" "${f_abandoned[$i]}" \
    "${f_registry[$i]}" "${f_attn[$i]}" "${f_release[$i]}" "${f_deploy[$i]}" \
    "${f_ideas[$i]}" "${f_ideas_drift[$i]}" "${f_accept[$i]:-0}" "${f_ts[$i]:-0}" "${f_claims[$i]:-}" \
    "${f_running_ids[$i]:-}" "${f_intake[$i]:-}" "${f_intake_group[$i]:-}" \
    "${f_svc[$i]:-}" "${f_tray[$i]:-}" "${f_dormant[$i]:-0}"
}

# refresh_one <index> — re-fetch and overwrite just that project's fields.
# With a collector it is a request: the collector fetches, saves, and says so,
# and every open board gets the new numbers, not just this one. Fetched here
# only when no collector answers.
refresh_one() {
  if collector_refresh "${names[$1]}" && snapshot_apply_in_place; then return 0; fi
  apply_record "$(fetch_one "${paths[$1]}")" "$1"
}

# activity_ts <project_path> — unix epoch of the most recent signal seen
# for this project: its latest git commit, or its orchestrator's last
# event (by that file's mtime — cheaper than parsing the ISO timestamp
# inside it, and the mtime already tracks the most recent line appended).
# 0 when neither exists, so a client with no git history and no
# orchestrator activity yet sorts last rather than erroring.
activity_ts() {
  local path="$1" ts=0 t
  if [ -d "$path/.git" ]; then
    t=$(cd "$path" && git log -1 --format=%ct 2>/dev/null)
    [[ "$t" =~ ^[0-9]+$ ]] && [ "$t" -gt "$ts" ] && ts="$t"
  fi
  local ev="$path/.claude/orchestrator/events.log"
  if [ -f "$ev" ]; then
    t=$(stat -c %Y "$ev" 2>/dev/null || stat -f %m "$ev" 2>/dev/null)
    [[ "$t" =~ ^[0-9]+$ ]] && [ "$t" -gt "$ts" ] && ts="$t"
  fi
  printf '%s' "$ts"
}

# sort_projects_by_activity — reorder every project-keyed array by
# activity_ts descending (ties broken by original registry order,
# so repeated --watch refreshes don't jitter). Bash 3.2 has no sort
# builtin for parallel arrays, so route "activity<TAB>index" lines through
# the real `sort` and rebuild each array from the order that comes back.
sort_projects_by_activity() {
  local n="${#names[@]}"
  [ "$n" -le 1 ] && return
  local i order idx
  local -a acts=()
  for i in "${!names[@]}"; do acts+=("$(activity_ts "${paths[$i]}")"); done
  order=$(for i in "${!names[@]}"; do printf '%s\t%s\n' "${acts[$i]}" "$i"; done \
    | sort -t $'\t' -k1,1nr -k2,2n | cut -f2)
  local -a o_names=() o_paths=() o_statuses=()
  local -a o_daemon=() o_running=()
  local -a o_gates=() o_gates_stuck=() o_gates_blocked=()
  local -a o_draft=() o_ready=() o_active=() o_verify=() o_testing=() o_complete=() o_abandoned=()
  local -a o_registry=() o_attn=() o_release=() o_deploy=() o_ideas=() o_ideas_drift=() o_accept=() o_ts=() o_claims=()
  local -a o_running_ids=() o_intake=() o_intake_group=() o_svc=() o_tray=() o_dormant=()
  while IFS= read -r idx; do
    o_names+=("${names[$idx]}"); o_paths+=("${paths[$idx]}"); o_statuses+=("${statuses[$idx]}")
    o_daemon+=("${f_daemon[$idx]}"); o_running+=("${f_running[$idx]}")
    o_gates+=("${f_gates[$idx]}"); o_gates_stuck+=("${f_gates_stuck[$idx]}"); o_gates_blocked+=("${f_gates_blocked[$idx]}")
    o_draft+=("${f_draft[$idx]}"); o_ready+=("${f_ready[$idx]}"); o_active+=("${f_active[$idx]}"); o_verify+=("${f_verify[$idx]}")
    o_testing+=("${f_testing[$idx]}"); o_complete+=("${f_complete[$idx]}"); o_abandoned+=("${f_abandoned[$idx]}")
    o_registry+=("${f_registry[$idx]}"); o_attn+=("${f_attn[$idx]}"); o_release+=("${f_release[$idx]}"); o_deploy+=("${f_deploy[$idx]}")
    o_ideas+=("${f_ideas[$idx]}"); o_ideas_drift+=("${f_ideas_drift[$idx]}")
    o_accept+=("${f_accept[$idx]:-0}")
    o_ts+=("${f_ts[$idx]:-0}")
    o_claims+=("${f_claims[$idx]:-}")
    o_running_ids+=("${f_running_ids[$idx]:-}"); o_intake+=("${f_intake[$idx]:-}"); o_intake_group+=("${f_intake_group[$idx]:-}")
    o_svc+=("${f_svc[$idx]:-}"); o_tray+=("${f_tray[$idx]:-}"); o_dormant+=("${f_dormant[$idx]:-0}")
  done <<< "$order"
  names=("${o_names[@]}"); paths=("${o_paths[@]}"); statuses=("${o_statuses[@]}")
  f_daemon=("${o_daemon[@]}"); f_running=("${o_running[@]}")
  f_gates=("${o_gates[@]}"); f_gates_stuck=("${o_gates_stuck[@]}"); f_gates_blocked=("${o_gates_blocked[@]}")
  f_draft=("${o_draft[@]}"); f_ready=("${o_ready[@]}"); f_active=("${o_active[@]}"); f_verify=("${o_verify[@]}")
  f_testing=("${o_testing[@]}"); f_complete=("${o_complete[@]}"); f_abandoned=("${o_abandoned[@]}")
  f_registry=("${o_registry[@]}"); f_attn=("${o_attn[@]}"); f_release=("${o_release[@]}"); f_deploy=("${o_deploy[@]}")
  f_ideas=("${o_ideas[@]}"); f_ideas_drift=("${o_ideas_drift[@]}")
  f_accept=("${o_accept[@]}")
  f_ts=("${o_ts[@]}")
  f_claims=("${o_claims[@]}")
  f_running_ids=("${o_running_ids[@]}"); f_intake=("${o_intake[@]}"); f_intake_group=("${o_intake_group[@]}")
  f_svc=("${o_svc[@]}"); f_tray=("${o_tray[@]}"); f_dormant=("${o_dormant[@]}")
}

# fit_cols — MAX_COLS from the terminal width: the 11-column row label, then
# as many cells as fit at the width render_text will give them (the longest
# project name, at least 10, plus a space). The attn cell can widen a column
# past that, which is why one cell of slack is left over.
fit_cols() {
  local w cw=10 n
  w=$(term_cols)
  for n in ${names[@]+"${names[@]}"}; do [ "${#n}" -gt "$cw" ] && cw="${#n}"; done
  cw=$((cw + 1))
  MAX_COLS=$(( (w - 11 - cw) / cw ))
  [ "$MAX_COLS" -lt 1 ] && MAX_COLS=1
}

# compute_shown — recomputes win_end/shown_n from win_start: everyone
# under --all (window pinned at the start), else a MAX_COLS-wide window
# starting at win_start. Clamps win_start itself in case the roster
# shrank (or --all was just turned off) and the old offset no longer
# fits. Computed once per collect rather than inline twice, since
# render_text and the hybrid --watch key handler both need to agree on
# where the window sits.
compute_shown() {
  local total_n="${#names[@]}"
  fit_cols
  if $show_all; then
    win_start=0
    shown_n="$total_n"
  else
    local max_start=$(( total_n - MAX_COLS ))
    [ "$max_start" -lt 0 ] && max_start=0
    [ "$win_start" -gt "$max_start" ] && win_start="$max_start"
    [ "$win_start" -lt 0 ] && win_start=0
    shown_n=$(( total_n - win_start ))
    [ "$shown_n" -gt "$MAX_COLS" ] && shown_n="$MAX_COLS"
  fi
  win_end=$(( win_start + shown_n ))

  # A refresh can shrink the roster out from under an in-progress
  # highlight/window (a client dropped from the registry mid-session);
  # re-clamp sel_idx into whatever window survived rather than leaving it
  # pointing past the end.
  if [ -n "$sel_idx" ]; then
    local last=$(( total_n - 1 )); [ "$last" -lt 0 ] && last=0
    [ "$sel_idx" -gt "$last" ] && sel_idx="$last"
    [ "$sel_idx" -lt "$win_start" ] && sel_idx="$win_start"
    [ "$sel_idx" -gt "$((win_end - 1))" ] && sel_idx=$((win_end - 1))
  fi
}

# fetch_many — the paths on stdin, fetched in parallel subshells, printed as
# "name<0x1e>path<0x1e>fetch_one-record" lines in the order they came in. One
# slow client used to hold up every column behind it; now a collect takes as
# long as the slowest one. LV_RACK_JOBS caps how many run at once (default 8):
# each is a `lv-tray.sh --fields`, a handful of git and jq forks.
fetch_many() {
  local jobs="${LV_RACK_JOBS:-8}" dir p i=0 n=0 j
  case "$jobs" in ''|*[!0-9]*|0) jobs=8 ;; esac
  dir=$(mktemp -d "${TMPDIR:-/tmp}/lv-rack-fetch.XXXXXX") || return 1
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    ( printf '%s\x1e%s\x1e%s\n' "$(basename "$p")" "$p" "$(fetch_one "$p")" > "$dir/$i" ) </dev/null &
    i=$((i + 1)); n=$((n + 1))
    # Bash 3.2 has no `wait -n`, so the cap is a batch: wait for the lot.
    if [ "$n" -ge "$jobs" ]; then wait; n=0; fi
  done
  wait
  for ((j = 0; j < i; j++)); do [ -f "$dir/$j" ] && cat "$dir/$j"; done
  rm -rf "$dir"
}

# absorb_lines <file> — fetch_many's lines appended to the arrays.
absorb_lines() {
  local name path rec
  while IFS=$'\x1e' read -r name path rec; do
    [ -n "$name" ] || continue
    names+=("$name"); paths+=("$path")
    apply_record "$rec" "append"
  done < "$1"
}

collect() {
  local tmp; tmp=$(mktemp "${TMPDIR:-/tmp}/lv-rack-collect.XXXXXX") || return 1
  scan_projects | fetch_many > "$tmp"
  absorb_lines "$tmp"; rm -f "$tmp"
  sort_projects_by_activity
}

# ── Snapshots ───────────────────────────────────────────────────────────
#
# The grid and every drill level are cached as JSON so a frame can be painted
# before anything is fetched. jq does both the reading and the writing: every
# field here is free text off a client (a project name, a gate's prose, a
# brief's blurb) and hand-rolled JSON escaping is the kind of thing that works
# until the day a quote or a backslash lands in it. No jq, no cache — and
# every call site treats a failed load as a cold start, which is exactly what
# this was before the cache existed.

# snapshot_save — the arrays as they stand, atomically. Called after a
# collect, never on the interactive path, so a failure costs a cold start on
# the next run and nothing else.
snapshot_save() {
  $HAVE_JQ || return 0
  mkdir -p "$CACHE_DIR" 2>/dev/null || return 0
  local tmp i
  tmp=$(mktemp "$CACHE_DIR/.grid.XXXXXX" 2>/dev/null) || return 0
  # An empty portfolio is saved too: a reader waiting on the collector's first
  # snapshot must get one, and the registry message is the UI's to draw.
  if for i in ${names[@]+"${!names[@]}"}; do
       printf '%s\x1f%s\x1f%s\n' "${names[$i]}" "${paths[$i]}" "$(project_record "$i")"
     done | jq -R -s --argjson now "$(date +%s)" --argjson incd "$include_dormant" \
              --argjson cpid "${COLLECTOR_PID:-0}" --argjson cstart "${COLLECTOR_STARTED:-0}" '
       {schema: 1, saved_at: $now, include_dormant: $incd,
        collector: {pid: $cpid, started: $cstart},
        projects: (split("\n") | map(select(length > 0)) | map(split("\u001f")) | map({
          name: .[0], path: .[1], status: .[2], daemon: .[3], running: .[4],
          gates: .[5], gates_stuck: .[6], gates_blocked: .[7],
          draft: .[8], ready: .[9], active: .[10], verify: .[11], testing: .[12],
          complete: .[13], abandoned: .[14], registry: .[15], attn: .[16],
          release: .[17], deploy: .[18], ideas: .[19], ideas_drift: .[20],
          accept: .[21],
          fetched_at: ((.[22] | tonumber?) // 0),
          claims: (.[23] // ""),
          running_ids: (.[24] // ""), intake: (.[25] // ""), intake_group: (.[26] // ""),
          services: (.[27] // ""),
          tray: ((.[28] // "") | split("\t") | map(select(index("=")))
                 | map({key: .[0:index("=")], value: .[index("=") + 1:]}) | from_entries),
          dormant: ((.[29] // "0") == "1")
        }))}' > "$tmp" 2>/dev/null; then
    mv -f "$tmp" "$GRID_SNAPSHOT" 2>/dev/null || rm -f "$tmp"
  else
    rm -f "$tmp"
  fi
  return 0
}

# snapshot_load — fill the arrays from the last saved grid. Returns 1 for
# anything that isn't a usable snapshot (no jq, no file, a truncated write, a
# schema this copy doesn't know) so the caller falls back to collecting.
#
# The per-project fetched_at comes back with it, which is the point: a
# snapshot from four minutes ago paints instantly AND paints dark grey, so the
# first frame of a cold start is never mistaken for live numbers.
# snapshot_rows — the saved grid as one "name<0x1f>path<0x1f>record" line per
# project, the record in fetch_one's field order.
snapshot_rows() {
  $HAVE_JQ || return 1
  [ -s "$GRID_SNAPSHOT" ] || return 1
  lv_strip_cr jq -r 'select(.schema == 1) | .projects[]? |
      [.name, .path, .status, .daemon, .running, .gates, .gates_stuck, .gates_blocked,
       .draft, .ready, .active, .verify, .testing, .complete, .abandoned,
       .registry, .attn, .release, .deploy, .ideas, .ideas_drift,
       (.accept // "0"),
       (.fetched_at | tostring),
       (.claims // ""),
       (.running_ids // ""), (.intake // ""), (.intake_group // ""),
       (.services // ""),
       ((.tray // {}) | to_entries | map("\(.key)=\(.value)") | join("\t")),
       (if .dormant then "1" else "0" end)]
      | map(. // "") | join("\u001f")' "$GRID_SNAPSHOT" 2>/dev/null
}

snapshot_load() {
  local rows
  rows=$(snapshot_rows) || return 1
  [ -n "$rows" ] || return 1

  reset_fields
  SVC_KEY=(); SVC_VAL=()
  local line rec
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    local -a f; IFS=$'\x1f' read -ra f <<< "$line"
    [ "${#f[@]}" -ge 3 ] || continue
    # Scanned for another reader's --include-dormant; not this board's column.
    if ! $include_dormant && [ "${f[29]:-0}" = 1 ]; then continue; fi
    names+=("${f[0]}"); paths+=("${f[1]}")
    rec=$(printf '%s' "$line" | cut -d$'\x1f' -f3-)
    apply_record "$rec" "append"
  done <<< "$rows"
  [ "${#names[@]}" -gt 0 ]
}

# node_cache_file <project_path> <argv> — where one drill level's last answer
# lives. Keyed on both, since the same argv means different things in
# different projects. The hash is for a safe filename, not for secrecy.
node_cache_file() {
  local key
  key=$(printf '%s\x1f%s' "$1" "$2" | shasum 2>/dev/null | cut -c1-16)
  [ -n "$key" ] || key="unkeyed"
  printf '%s/node-%s.json' "$CACHE_DIR" "$key"
}

# node_cache_save <project_path> <argv> <rc> <output> — one drill level. The
# exit status is cached alongside the lines because it carries meaning the
# lines cannot: rc 1 is "nothing here right now", which looks identical to an
# empty answer from a fetch that failed outright.
node_cache_save() {
  $HAVE_JQ || return 0
  mkdir -p "$CACHE_DIR" 2>/dev/null || return 0
  local file tmp
  file=$(node_cache_file "$1" "$2")
  tmp=$(mktemp "$CACHE_DIR/.node.XXXXXX" 2>/dev/null) || return 0
  if printf '%s' "$4" | jq -R -s \
       --argjson now "$(date +%s)" --argjson rc "$3" \
       --arg project "$1" --arg argv "$2" '
       {schema: 1, project: $project, argv: $argv, fetched_at: $now, rc: $rc,
        lines: (split("\n") | map(select(length > 0)))}' > "$tmp" 2>/dev/null; then
    mv -f "$tmp" "$file" 2>/dev/null || rm -f "$tmp"
  else
    rm -f "$tmp"
  fi
  return 0
}

# node_cache_load <project_path> <argv> — prints "<fetched_at>\x1f<rc>" as its
# first line and the cached display lines after it; returns 1 when there is no
# usable cache. One stream rather than three lookups, because each one is a
# jq fork and this sits between a keypress and a repaint.
node_cache_load() {
  $HAVE_JQ || return 1
  local file; file=$(node_cache_file "$1" "$2")
  [ -s "$file" ] || return 1
  lv_strip_cr jq -r 'select(.schema == 1) |
         ((.fetched_at | tostring) + "\u001f" + (.rc | tostring)),
         (.lines[]?)' "$file" 2>/dev/null
}

# ── The collector (LVI-048) ─────────────────────────────────────────────
#
# The rack is two processes joined by grid.json. `lv-rack.sh --collect` is the
# only thing that shells into clients for the grid: it collects every project
# in parallel subshells, saves the snapshot, beats a heartbeat, and takes
# requests as files. Every board, however many are open, reads the snapshot
# and paints it. A board starts the collector when no fresh heartbeat exists;
# the collector exits once no reader has been seen for COLLECTOR_IDLE seconds.
# There is no launchd service and no collector per project: one coordinator,
# one cache, one collector.
#
# Drill levels are still fetched by the board on demand (node_job_start): they
# are one project's one list, asked for by one person, and caching them per
# board was already enough.

# file_mtime <file> — epoch seconds, BSD stat or GNU stat.
file_mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null; }

# hb_read — the heartbeat into HB_PID HB_STARTED HB_BEAT HB_STATE HB_SEQ.
# Builtins only: a board calls it every tick.
hb_read() {
  HB_PID=""; HB_STARTED=0; HB_BEAT=0; HB_STATE=""; HB_SEQ=0
  [ -f "$COLLECTOR_HB" ] || return 1
  read -r HB_PID HB_STARTED HB_BEAT HB_STATE HB_SEQ < "$COLLECTOR_HB" 2>/dev/null || [ -n "$HB_PID" ] || return 1
  case "$HB_PID$HB_BEAT" in ''|*[!0-9]*) HB_PID=""; return 1 ;; esac
  case "$HB_SEQ" in ''|*[!0-9]*) HB_SEQ=0 ;; esac
  return 0
}

# collector_live — a collector is running and has beaten within COLLECTOR_STALE.
# A heartbeat whose pid is gone is dead at once, however recent its beat.
collector_live() {
  hb_read || return 1
  kill -0 "$HB_PID" 2>/dev/null || return 1
  [ $(( $(date +%s) - HB_BEAT )) -le "$COLLECTOR_STALE" ]
}

# is_collector_proc <pid> — that pid is an lv-rack collector, so it is safe to
# signal. A pid recorded by a dead collector may since belong to anything.
is_collector_proc() {
  ps -p "$1" -o command= 2>/dev/null | grep 'lv-rack\.sh.*--collect' >/dev/null
}

collector_log() { printf '%s %s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$$" "$*" >> "$COLLECTOR_LOG" 2>/dev/null; }

# collector_owns — the lock still names this process. A replacement takes the
# lock by rewriting its pid; the one it replaced sees that on its next tick and
# leaves, so two collectors converge on one within a tick.
collector_owns() {
  local p=""
  [ -f "$COLLECTOR_LOCK/pid" ] && read -r p < "$COLLECTOR_LOCK/pid"
  [ "$p" = "$$" ]
}

# collector_claim — 0 when this process is now the collector. The lock is a
# directory, so the first claim is atomic. A held lock is honoured while its
# holder is alive and either beating or just started; anything else is stale:
# a dead holder is replaced, and a live one that has gone silent is stopped
# first when it is a collector (a hung one), left alone when its pid now
# belongs to something else.
collector_claim() {
  mkdir -p "$CACHE_DIR" "$REQ_DIR" "$SERVED_DIR" "$READERS_DIR" 2>/dev/null || return 1
  if lv_mkdir_new "$COLLECTOR_LOCK"; then
    printf '%s\n' "$$" > "$COLLECTOR_LOCK/pid"
    return 0
  fi
  local old="" age
  [ -f "$COLLECTOR_LOCK/pid" ] && read -r old < "$COLLECTOR_LOCK/pid"
  if [ -n "$old" ] && [ "$old" != "$$" ] && kill -0 "$old" 2>/dev/null; then
    if collector_live && [ "$HB_PID" = "$old" ]; then return 1; fi
    age=$(( $(date +%s) - $(file_mtime "$COLLECTOR_LOCK" || echo 0) ))
    [ "$age" -le "$COLLECTOR_STALE" ] && return 1
    if is_collector_proc "$old"; then
      collector_log "stopping hung collector $old"
      kill "$old" 2>/dev/null
    fi
  fi
  collector_log "replacing stale collector ${old:-?}"
  printf '%s\n' "$$" > "$COLLECTOR_LOCK/pid"
  touch "$COLLECTOR_LOCK" 2>/dev/null
  collector_owns
}

# collector_beat <state> — the heartbeat, atomically.
collector_beat() {
  printf '%s %s %s %s %s\n' "$$" "$COLLECTOR_STARTED" "$(date +%s)" "$1" "$c_seq" \
    > "$COLLECTOR_HB.$$" 2>/dev/null && mv -f "$COLLECTOR_HB.$$" "$COLLECTOR_HB" 2>/dev/null
}

# collector_readers <now> — who is reading. A reader whose pid is alive is
# live; one that has exited (every --plain, a board that crashed) counts from
# its file's mtime until COLLECTOR_IDLE has passed, then its file goes. Sets
# c_last_read, the fastest interval any reader asked for, and want_dormant.
collector_readers() {
  local now="$1" f id pid mt line iv
  c_interval="$COLLECT_SECS"; want_dormant=false
  for f in "$READERS_DIR"/*; do
    [ -e "$f" ] || continue
    id="${f##*/}"; pid="${id#plain-}"
    if [ "$pid" = "$id" ] && kill -0 "$pid" 2>/dev/null; then
      c_last_read="$now"
    else
      mt=$(file_mtime "$f"); case "$mt" in ''|*[!0-9]*) mt=0 ;; esac
      if [ $(( now - mt )) -ge "$COLLECTOR_IDLE" ]; then rm -f "$f"; continue; fi
      [ "$mt" -gt "$c_last_read" ] && c_last_read="$mt"
    fi
    line=""; read -r line < "$f" 2>/dev/null
    iv="${line#*interval=}"; iv="${iv%% *}"
    case "$iv" in ''|*[!0-9]*) ;; *) [ "$iv" -lt 2 ] && iv=2; [ "$iv" -lt "$c_interval" ] && c_interval="$iv" ;; esac
    case "$line" in *dormant=1*) want_dormant=true ;; esac
  done
}

# collector_take_requests — move the queued requests into the next job:
# c_req_all, c_req_paths (newline-separated) and c_req_tokens. A request for a
# name the registry does not know still has its token served, so nobody waits
# on it until a timeout.
collector_take_requests() {
  local f b tok p wanted=" "
  c_req_all=false; c_req_paths=""; c_req_tokens=""
  for f in "$REQ_DIR"/refresh-*; do
    [ -e "$f" ] || continue
    b="${f##*/refresh-}"; tok=""
    case "$b" in *@*) tok="${b#*@}"; b="${b%%@*}" ;; esac
    rm -f "$f"
    [ -n "$tok" ] && c_req_tokens="$c_req_tokens $tok"
    if [ "$b" = all ]; then c_req_all=true; else wanted="$wanted$b "; fi
  done
  [ "$wanted" = " " ] && return 0
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    case "$wanted" in *" $(basename "$p") "*) c_req_paths="$c_req_paths$p"$'\n' ;; esac
  done <<< "$(each_project)"
}

# collector_job_start <all|some> [paths] — one collect, in the background, so
# the loop keeps beating and taking requests while clients answer.
collector_job_start() {
  c_job_kind="$1"
  c_job_file=$(mktemp "$CACHE_DIR/.job.XXXXXX") || return 1
  include_dormant="$want_dormant"
  if [ "$1" = all ]; then
    ( registry_refresh; scan_projects | fetch_many; refresh_library_count; refresh_tasks ) > "$c_job_file" 2>/dev/null </dev/null &
  else
    ( printf '%s' "$2" | fetch_many ) > "$c_job_file" 2>/dev/null </dev/null &
  fi
  c_job_pid=$!
}

# collector_job_finish — fold the job into the arrays, save, and answer the
# tokens it carried. A full collect replaces the portfolio; a partial one
# overwrites only the projects it fetched, by path.
collector_job_finish() {
  wait "$c_job_pid" 2>/dev/null
  if [ "$c_job_kind" = all ]; then
    reset_fields
    absorb_lines "$c_job_file"
    c_last_full=$(date +%s)
  else
    local name path rec k hit
    while IFS=$'\x1e' read -r name path rec; do
      [ -n "$name" ] || continue
      hit=""
      for k in ${paths[@]+"${!paths[@]}"}; do [ "${paths[$k]}" = "$path" ] && { hit="$k"; break; }; done
      if [ -n "$hit" ]; then apply_record "$rec" "$hit"
      else names+=("$name"); paths+=("$path"); apply_record "$rec" append; fi
    done < "$c_job_file"
  fi
  rm -f "$c_job_file"
  sort_projects_by_activity
  snapshot_save
  c_seq=$((c_seq + 1))
  collector_serve "$c_job_tokens"
  [ "$c_job_kind" = all ] && { collector_redeploy; followup_ensure; dispatch_ensure; }
  c_job_pid=""; c_job_file=""; c_job_kind=""; c_job_tokens=""
}

# collector_redeploy — after each full collect, `lv-services.sh redeploy --auto` in the
# background for each project whose levain.yml declares a `redeploy:` service, its lines to
# the collector log (the coordinator's LVI-057). A service that runs from main is then
# restarted once a release moves main past its build. The restart has to run in the
# operator's terminal (its launcher reads keys there), which is where a board's collector
# runs; one started under an agent says nothing and does nothing. lv-services.sh holds a
# per-project lock, so an overlapping run is a no-op. LV_RACK_REDEPLOY=off turns it off.
collector_redeploy() {
  [ "${LV_RACK_REDEPLOY:-on}" != off ] || return 0
  [ -z "${CLAUDECODE:-}" ] || return 0
  local p
  for p in ${paths[@]+"${paths[@]}"}; do
    [ -f "$p/levain.yml" ] && grep -qE '^[[:space:]]+redeploy:[[:space:]]*auto' "$p/levain.yml" 2>/dev/null || continue
    has_harness "$p" || continue
    ( cd "$p" && hx lv-services.sh redeploy --auto </dev/null 2>&1 \
        | while IFS= read -r line; do collector_log "redeploy $(basename "$p"): $line"; done ) &
  done
  return 0
}

collector_serve() {
  local tok
  for tok in $1; do : > "$SERVED_DIR/$tok" 2>/dev/null; done
}

collector_stop() {
  if [ -n "${c_job_pid:-}" ]; then kill "$c_job_pid" 2>/dev/null; wait "$c_job_pid" 2>/dev/null; fi
  [ -n "${c_job_file:-}" ] && rm -f "$c_job_file"
  rm -f "$COLLECTOR_HB.$$"
  if collector_owns; then
    hb_read && [ "$HB_PID" = "$$" ] && rm -f "$COLLECTOR_HB"
    rm -rf "$COLLECTOR_LOCK"
  fi
}

# collector_main — `lv-rack.sh --collect`. Exits 0 when another collector
# already holds the cache, when it is replaced, when the cache directory goes,
# and when it has been idle for COLLECTOR_IDLE.
collector_main() {
  $HAVE_JQ || { echo "lv-rack --collect: needs jq — the snapshot is JSON" >&2; return 2; }
  COLLECTOR_PID=$$; COLLECTOR_STARTED=$(date +%s)
  c_seq=0; c_job_pid=""; c_job_file=""; c_job_kind=""; c_job_tokens=""
  c_last_full=0; c_last_read="$COLLECTOR_STARTED"; c_interval="$COLLECT_SECS"; want_dormant=false
  collector_claim || { collector_log "not started: a live collector holds $CACHE_DIR"; return 0; }
  # Which library code this collector runs, so a board on newer code can
  # replace it (the coordinator's LVI-103).
  printf '%s %s\n' "$$" "$(rack_code_version)" > "$COLLECTOR_VER" 2>/dev/null
  trap 'collector_stop' EXIT
  trap 'exit 0' INT TERM HUP
  collector_log "start (idle ${COLLECTOR_IDLE}s, interval ${COLLECT_SECS}s)"
  collector_beat idle
  local now
  while :; do
    now=$(date +%s)
    [ -d "$CACHE_DIR" ] || exit 0
    collector_owns || { collector_log "replaced; exiting"; exit 0; }
    collector_readers "$now"
    collector_resources "$now"
    if [ $(( now - c_last_read )) -ge "$COLLECTOR_IDLE" ]; then
      collector_log "idle ${COLLECTOR_IDLE}s with no reader; exiting"
      exit 0
    fi
    if [ -n "$c_job_pid" ] && ! kill -0 "$c_job_pid" 2>/dev/null; then
      collector_job_finish
      find "$SERVED_DIR" -type f -mmin +5 -exec rm -f {} + 2>/dev/null
    fi
    if [ -z "$c_job_pid" ]; then
      collector_take_requests
      if $c_req_all || [ $(( now - c_last_full )) -ge "$c_interval" ]; then
        c_job_tokens="$c_req_tokens"; collector_job_start all
      elif [ -n "$c_req_paths" ]; then
        c_job_tokens="$c_req_tokens"; collector_job_start some "$c_req_paths"
      else
        collector_serve "$c_req_tokens"
      fi
    fi
    if [ -n "$c_job_pid" ]; then collector_beat collecting; else collector_beat idle; fi
    sleep "$COLLECTOR_TICK"
  done
}

# ── Boards: one per terminal (the coordinator's LVI-103) ─────────────────
#
# On 2026-12-17 six --watch boards were still running from terminals closed
# days earlier, on three old library versions, each polling every project,
# while the operator saw one rack. A board now ends with its terminal: it
# traps HUP and TERM, and each tick it exits when stdin or stdout stops being
# a terminal or its tty device is gone. Each board started on a terminal
# keeps a pidfile, BOARDS_DIR/<pid>, holding "tty=<dev> version=<v>
# started=<stamp>", removed on exit. A board that starts reads the others:
# a dead pid's file is removed, a live board whose terminal is gone is sent
# TERM and reported, and a live board on another terminal is left alone and
# reported. A board on newer library code than the running collector
# replaces the collector, which otherwise stays the single nohup'd process
# it always was.

# rack_code_version — the library version of the code this process runs: the
# install's scripts/gen/<version>-<stamp>/ directory names it. Run from the
# library itself, the coordinator's stamp stands in. LV_RACK_CODE_V is the
# test seam.
rack_code_version() {
  [ -n "${LV_RACK_CODE_V:-}" ] && { printf '%s' "$LV_RACK_CODE_V"; return 0; }
  local d; d=$(basename "$(dirname "$HERE")")
  case "$d" in
    [0-9]*.[0-9]*.[0-9]*-*) printf '%s' "${d%-*}" ;;
    *) printf '%s' "$BOARD_V" ;;
  esac
}

# version_newer <a> <b> — 0 when dotted version a is newer than b.
version_newer() {
  awk -v a="$1" -v b="$2" 'BEGIN {
    na = split(a, x, "."); nb = split(b, y, "."); n = (na > nb) ? na : nb
    for (i = 1; i <= n; i++) { if (x[i] + 0 > y[i] + 0) exit 0; if (x[i] + 0 < y[i] + 0) exit 1 }
    exit 1 }'
}

# is_board_proc <pid> — that pid is an lv-rack --watch board, so it is safe to
# signal: a pidfile left by a dead board may name a pid reused since.
is_board_proc() {
  ps -p "$1" -o command= 2>/dev/null | grep 'lv-rack\.sh.*--watch' >/dev/null
}

# board_tty_alive <pid> <tty> — the terminal the board recorded still exists
# and is still that process's controlling terminal. A closed window leaves no
# device, or a process with none ("??"), or a reused device another process
# now owns. LV_RACK_TTY_PROBE (a command given <pid> <tty>) is the test seam.
board_tty_alive() {
  if [ -n "${LV_RACK_TTY_PROBE:-}" ]; then "$LV_RACK_TTY_PROBE" "$1" "$2"; return; fi
  [ -n "$2" ] && [ -e "$2" ] || return 1
  local t; t=$(ps -p "$1" -o tty= 2>/dev/null | tr -d ' ')
  case "$t" in ''|'?'|'??') return 1 ;; esac
  [ "$t" = "${2#/dev/}" ]
}

# board_terminal_gone — this board's own terminal has gone: called each tick.
board_terminal_gone() {
  [ -t 0 ] && [ -t 1 ] || return 0
  ! board_tty_alive "$$" "$BOARD_TTY"
}

# board_reap — read every other board's pidfile, as a board starts. Prints one
# line per board it stopped or found, for the footer.
board_reap() {
  local f pid tty ver started line
  [ -d "$BOARDS_DIR" ] || return 0
  for f in "$BOARDS_DIR"/*; do
    [ -f "$f" ] || continue
    pid=$(basename "$f")
    case "$pid" in ''|*[!0-9]*) continue ;; esac
    [ "$pid" = "$$" ] && continue
    tty=""; ver=""; started=""
    while IFS= read -r line; do
      case "$line" in
        tty=*) tty="${line#tty=}" ;; version=*) ver="${line#version=}" ;; started=*) started="${line#started=}" ;;
      esac
    done < "$f"
    if ! kill -0 "$pid" 2>/dev/null || ! is_board_proc "$pid"; then
      rm -f "$f"; continue
    fi
    if board_tty_alive "$pid" "$tty"; then
      printf 'another rack is open on %s\n' "${tty:-an unknown terminal}"
    else
      kill -TERM "$pid" 2>/dev/null
      rm -f "$f"
      printf 'stopped an orphaned board (%s, %s, %s)\n' "$pid" "${ver:-?}" "${started:-?}"
    fi
  done
}

# board_register — reap, then record this board. Only a board on a terminal
# is recorded: a piped or cron'd --watch is not a rack window.
board_register() {
  BOARD_NOTES=$(board_reap)
  mkdir -p "$BOARDS_DIR" 2>/dev/null || return 0
  printf 'tty=%s\nversion=%s\nstarted=%s\n' "$BOARD_TTY" "$(rack_code_version)" \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$BOARDS_DIR/$$" 2>/dev/null
}

board_unregister() { rm -f "$BOARDS_DIR/$$" 2>/dev/null; return 0; }

# boards_other_count — the live boards other than this one, for the footer.
boards_other_count() {
  local f pid n=0
  for f in "$BOARDS_DIR"/*; do
    [ -f "$f" ] || continue
    pid=${f##*/}
    [ "$pid" = "$$" ] && continue
    kill -0 "$pid" 2>/dev/null && n=$((n + 1))
  done
  printf '%s' "$n"
}

# collector_upgrade — a board on newer library code than the running
# collector stops it and starts its own (TERM, then start). 0 when it did.
collector_upgrade() {
  $USE_COLLECTOR || return 1
  collector_live || return 1
  local cpid="" cver="" mine i
  [ -f "$COLLECTOR_VER" ] && read -r cpid cver < "$COLLECTOR_VER"
  mine=$(rack_code_version)
  [ -n "$mine" ] || return 1
  # A collector that recorded no version predates the record: older by definition.
  if [ "$cpid" = "$HB_PID" ] && [ -n "$cver" ]; then version_newer "$mine" "$cver" || return 1; fi
  is_collector_proc "$HB_PID" || return 1
  collector_log "board $$ on $mine replaces collector $HB_PID on ${cver:-unknown}"
  kill -TERM "$HB_PID" 2>/dev/null
  for i in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$HB_PID" 2>/dev/null || break; sleep 0.3; done
  collector_spawn
  return 0
}

# ── Reading the collector, from a board ─────────────────────────────────

# reader_touch [plain] — say this board is reading, and how: its poll interval
# and whether it shows dormant projects. A board rewrites it every few ticks; a
# --plain leaves one behind that keeps the collector warm for COLLECTOR_IDLE.
reader_touch() {
  $USE_COLLECTOR || return 0
  mkdir -p "$READERS_DIR" 2>/dev/null || return 0
  local id="$$" iv="$watch_secs" dm=0
  if [ "${1:-}" = plain ]; then id="plain-$$"; iv="$COLLECT_SECS"; fi
  $include_dormant && dm=1
  printf 'interval=%s dormant=%s\n' "$iv" "$dm" > "$READERS_DIR/$id" 2>/dev/null
}
reader_drop() { $USE_COLLECTOR && rm -f "$READERS_DIR/$$" 2>/dev/null; return 0; }

# collector_spawn — start a collector, detached: its own session's worth of
# nohup, stdin from /dev/null and output to the log, so closing this board (or
# a Ctrl-C in it) leaves it running for the next one. It runs this board's own
# copy of the script, against this board's coordinator and cache.
last_spawn_at=0
collector_spawn() {
  mkdir -p "$CACHE_DIR" 2>/dev/null || return 1
  last_spawn_at=$(date +%s)
  ( LV_RACK_LIB="" WF_BOARD_ALL_LIB="" LV_COORD_DIR="$COORD_DIR" LV_BOARD_CACHE="$CACHE_DIR" \
      nohup bash "$HERE/lv-rack.sh" --collect </dev/null >>"$COLLECTOR_LOG" 2>&1 & ) 2>/dev/null
}

# ensure_collector — 0 when a live collector is already there. Otherwise
# starts one (at most every few seconds, so a collector that dies on start is
# not respawned every tick) and returns 1: the caller waits for its heartbeat.
ensure_collector() {
  $USE_COLLECTOR || return 1
  collector_live && return 0
  [ $(( $(date +%s) - last_spawn_at )) -lt 3 ] && return 1
  collector_spawn
  return 1
}

# collector_request <project-name|all> [token] — queue a refresh.
collector_request() {
  mkdir -p "$REQ_DIR" 2>/dev/null || return 1
  : > "$REQ_DIR/refresh-$1${2:+@$2}"
}

# collector_refresh <project-name|all> — queue a refresh and wait until the
# snapshot answering it is saved (LV_RACK_REQ_WAIT seconds, default 30). 1 on
# a timeout or with no live collector, so the caller can fetch for itself.
collector_refresh() {
  $USE_COLLECTOR && collector_live || return 1
  local tok="$$-$RANDOM$RANDOM" deadline
  deadline=$(( $(date +%s) + ${LV_RACK_REQ_WAIT:-30} ))
  collector_request "$1" "$tok" || return 1
  while [ ! -e "$SERVED_DIR/$tok" ]; do
    [ "$(date +%s)" -ge "$deadline" ] && { rm -f "$REQ_DIR/refresh-$1@$tok"; return 1; }
    sleep 0.2
  done
  rm -f "$SERVED_DIR/$tok"
}

# snapshot_apply_in_place — every project already on the board takes its
# record from the snapshot, at the index it already has. Nothing is re-sorted,
# added or dropped, so a menu holding an index keeps pointing at its project.
snapshot_apply_in_place() {
  local rows line i rec
  rows=$(snapshot_rows) || return 1
  SVC_KEY=(); SVC_VAL=()
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    for i in ${paths[@]+"${!paths[@]}"}; do
      if [ "${paths[$i]}" = "$(printf '%s' "$line" | cut -d$'\x1f' -f2)" ]; then
        rec=$(printf '%s' "$line" | cut -d$'\x1f' -f3-)
        apply_record "$rec" "$i"
        break
      fi
    done
  done <<< "$rows"
}

# snapshot_from_collector — fill the arrays from the collector's snapshot for a
# one-shot board (--plain, a piped run): at once when a live collector has
# saved one, else after starting one and waiting for its first
# (LV_RACK_WAIT_SECS, default 90). 1 means collect in-process instead.
snapshot_from_collector() {
  $USE_COLLECTOR || return 1
  [ -f "$DEPLOYMENTS" ] || return 1
  reader_touch plain
  local deadline=$(( $(date +%s) + ${LV_RACK_WAIT_SECS:-90} ))
  until collector_live && [ "$HB_SEQ" -gt 0 ]; do
    ensure_collector
    [ "$(date +%s)" -ge "$deadline" ] && return 1
    sleep 0.2
  done
  # --include-dormant needs a snapshot that scanned them. The reader file just
  # asked for that; one refresh makes it so.
  if $include_dormant && [ "$(lv_strip_cr jq -r '.include_dormant // false' "$GRID_SNAPSHOT" 2>/dev/null)" != true ]; then
    collector_refresh all || return 1
  fi
  snapshot_load || reset_fields
  return 0
}

# ui_sig — which snapshot the board last painted: the collector and its count.
ui_sig=""
ui_ticks=0
# ui_tick — a board's turn of reading, in place of a refresh of its own:
# notice a newer snapshot and load it, keep the reader file fresh, follow the
# collector's state for the spinner, and start a collector when none is live.
# Returns 0 when the arrays changed.
ui_tick() {
  local changed=1
  ui_ticks=$((ui_ticks + 1))
  [ $((ui_ticks % 5)) -eq 1 ] && reader_touch
  if collector_live; then
    refreshing=false; [ "$HB_STATE" = collecting ] && refreshing=true
    if [ "$HB_SEQ" -gt 0 ] && [ "$HB_STARTED.$HB_SEQ" != "$ui_sig" ]; then
      ui_sig="$HB_STARTED.$HB_SEQ"
      if snapshot_load; then ui_after_load; changed=0; fi
    fi
  else
    refreshing=true
    ensure_collector
  fi
  return $changed
}

# ui_wait_first — block, with a line saying so, until the collector has saved
# its first snapshot. A cold start: no grid.json yet. 1 on a timeout.
ui_wait_first() {
  local deadline=$(( $(date +%s) + ${LV_RACK_WAIT_SECS:-90} ))
  printf '\033[1;1H\033[K%sPORTFOLIO BOARD%s  %scollecting the first snapshot…%s' "$B" "$R" "$DIM" "$R"
  until collector_live && [ "$HB_SEQ" -gt 0 ]; do
    ensure_collector
    [ "$(date +%s)" -ge "$deadline" ] && return 1
    sleep 0.2
  done
  ui_sig="$HB_STARTED.$HB_SEQ"
  snapshot_load || reset_fields
}

# ui_after_load — after the arrays were replaced from a snapshot: put the
# cursor back on the PROJECT it was on, not the slot. The sort is by activity,
# so a newer snapshot can reorder the columns under a stationary cursor and
# silently point it at a different project than the one you were about to open.
ui_after_load() {
  if [ -n "$sel_idx" ] && [ -n "$sel_name" ]; then
    local s
    for s in ${names[@]+"${!names[@]}"}; do
      if [ "${names[$s]}" = "$sel_name" ]; then sel_idx="$s"; break; fi
    done
    # Keep the re-found column on screen: it may have moved out of the
    # window entirely, in which case the window follows it.
    if ! $show_all; then
      [ "$sel_idx" -lt "$win_start" ] && win_start="$sel_idx"
      [ "$sel_idx" -ge "$((win_start + MAX_COLS))" ] && win_start=$(( sel_idx - MAX_COLS + 1 ))
      [ "$win_start" -lt 0 ] && win_start=0
    fi
  fi
  compute_shown
}

# ── Age ─────────────────────────────────────────────────────────────────

# age_bucket <collected-at> [now] — 0 fresh, 1 going stale, 2 old. A
# timestamp of 0, or one that didn't parse (a record from before this
# existed, a snapshot field that failed to read), is bucket 2: unknown age is
# old age, never fresh — the one direction in which being wrong is harmless.
age_bucket() {
  local ts="${1:-0}" now="${2:-}" age
  case "$ts" in ''|*[!0-9]*) printf '2'; return 0 ;; esac
  [ "$ts" -gt 0 ] || { printf '2'; return 0; }
  [ -n "$now" ] || now=$(date +%s)
  age=$(( now - ts ))
  if   [ "$age" -le "$AGE_FRESH" ]; then printf '0'
  elif [ "$age" -le "$AGE_MID" ];   then printf '1'
  else                                   printf '2'
  fi
}

# age_color <collected-at> [now] — the tint for that bucket.
age_color() {
  case "$(age_bucket "$1" "${2:-}")" in
    0) printf '%s' "$AGE0" ;;
    1) printf '%s' "$AGE1" ;;
    *) printf '%s' "$AGE2" ;;
  esac
}

# age_signature — one token summarising every visible column's bucket, so the
# poll loop can repaint when a column CHANGES shade rather than once a second
# forever. Without it the grid redraws sixty times a minute to show the same
# numbers in the same colour.
age_signature() {
  local now i sig=""
  now=$(date +%s)
  for ((i = win_start; i < win_end; i++)); do
    sig="$sig$(age_bucket "${f_ts[$i]:-0}" "$now")"
  done
  printf '%s' "$sig"
}

# newest_visible_ts — the most recent collection time among the columns
# actually on screen. That, not the oldest, is what the header reports: it is
# the answer to "how current is the best thing here", and a single
# unreachable project stuck at ts 0 must not make the whole board read as
# ancient.
newest_visible_ts() {
  local i newest=0
  for ((i = win_start; i < win_end; i++)); do
    case "${f_ts[$i]:-0}" in ''|*[!0-9]*) continue ;; esac
    [ "${f_ts[$i]}" -gt "$newest" ] && newest="${f_ts[$i]}"
  done
  printf '%s' "$newest"
}

# head_age_phrase — the header's age, in words rather than a ticking count.
# Deliberately coarse: it changes at the same boundaries the tint does (and
# then once a minute), so the header is not a second-by-second clock
# rewriting itself under the eye — which is the bounce this board already
# avoided once by taking the timestamp out of --watch.
head_age_phrase() {
  local ts age
  ts=$(newest_visible_ts)
  [ "$ts" -gt 0 ] || { printf 'no data yet'; return; }
  age=$(( $(date +%s) - ts )); [ "$age" -lt 0 ] && age=0
  if   [ "$age" -le "$AGE_FRESH" ]; then printf 'fresh'
  elif [ "$age" -le "$AGE_MID" ];   then printf 'aging'
  elif [ "$age" -lt 120 ];          then printf 'stale'
  else                                   printf '%sm old' "$(( age / 60 ))"
  fi
}

# age_phrase <collected-at> — "12s ago" / "3m ago", for a heading. The grid
# tints; a drill level has one timestamp for the whole pane and says it.
age_phrase() {
  local ts="${1:-0}" now age
  case "$ts" in ''|*[!0-9]*) printf 'age unknown'; return ;; esac
  [ "$ts" -gt 0 ] || { printf 'age unknown'; return; }
  now=$(date +%s); age=$(( now - ts ))
  [ "$age" -lt 0 ] && age=0
  if   [ "$age" -lt 60 ];   then printf '%ss ago' "$age"
  elif [ "$age" -lt 3600 ]; then printf '%sm ago' "$(( age / 60 ))"
  else                           printf '%sh ago' "$(( age / 3600 ))"
  fi
}

# cell <width> <value> [colour] — right-align value in width, colour applied
# outside the padding so escape bytes never throw off alignment.
cell() {
  local w="$1" v="$2" c="${3:-}"
  printf ' %s%*s%s' "$c" "$w" "$v" "$R"
}

# rainbow_cell <width> <value> [attrs] — cell(), with each character in the next
# RAINBOW colour, shifted by rainbow_phase so the colours travel rightwards
# through the word as the phase steps. Pads by hand: escapes inside the value
# would throw printf's %*s width off.
rainbow_cell() {
  local w="$1" v="$2" a="${3:-}" n="${#RAINBOW[@]}" k pad
  [ "$n" -gt 0 ] || { cell "$w" "$v" "$a"; return; }
  pad=$(( w - ${#v} )); [ "$pad" -lt 0 ] && pad=0
  printf ' %*s' "$pad" ''
  for ((k = 0; k < ${#v}; k++)); do
    printf '%s\033[38;5;%sm%s' "$a" "${RAINBOW[$(( ((k - rainbow_phase) % n + n) % n ))]}" "${v:$k:1}"
  done
  printf '%s' "$R"
}

# any_cooking — true when a project in the visible window is cooking (daemon
# running with a worker up), which is when the rainbow needs another frame.
any_cooking() {
  [ "${#RAINBOW[@]}" -gt 0 ] || return 1
  local i
  for ((i = win_start; i < win_end; i++)); do
    [ "${f_daemon[$i]:-}" = running ] && [ "${f_running[$i]:-0}" -gt 0 ] 2>/dev/null && return 0
  done
  return 1
}

# set_sel_idx <index> — move the column cursor, keeping the remembered name
# in step. Every cursor move goes through here so there is exactly one place
# the two can fall out of sync.
set_sel_idx() {
  sel_idx="$1"
  if [ -n "$sel_idx" ] && [ "$sel_idx" -lt "${#names[@]}" ] 2>/dev/null; then
    sel_name="${names[$sel_idx]}"
  else
    sel_name=""
  fi
}

# sel_cell <row-label> <column-index> — true when that cell is the one the
# cursor is on. Both halves have to be set: the non-interactive board leaves
# them empty and must render with nothing highlighted.
sel_cell() {
  [ -n "$sel_row" ] && [ -n "$sel_idx" ] || return 1
  [ "${ROW_LABELS[$sel_row]:-}" = "$1" ] && [ "$sel_idx" = "$2" ]
}

# row_label <label> — the row's name in the left gutter, bold on the row the
# cursor is on. The cell reverse-video alone is easy to lose track of on a
# wide grid; the lit row name says which metric you are about to open even
# when the highlighted column is off at the far right.
row_label() {
  # The two acceptance rows read as one stage with two flavours, the same as
  # /lv-tray's `accept:auto` / `accept:manual` — abbreviated, because the
  # label column is nine wide. ROW_LABELS keeps the stored state names: they
  # are the drill vocabulary (`row testing`, `row accept`).
  local shown="$1"
  case "$1" in testing) shown="acc:auto" ;; accept) shown="acc:man" ;; esac
  if [ -n "$sel_row" ] && [ "${ROW_LABELS[$sel_row]:-}" = "$1" ]; then
    printf '  %s%-9s%s' "$B" "$shown" "$R"
  else
    printf '  %-9s' "$shown"
  fi
}

collect_all() {
  reset_fields
  collect
  SVC_KEY=(); SVC_VAL=()
  snapshot_save
  refresh_library_count
}

# start_refresh_async — kick off one collect() worth of work in a
# backgrounded subshell, writing "name<0x1e>path<0x1e>fetch_one-record"
# lines to refresh_file rather than touching the parent's arrays (a
# background job can't write back into this shell's variables). A no-op
# if one is already in flight, so the poll loop can call it freely.
start_refresh_async() {
  $refreshing && return
  refresh_file=$(mktemp "${TMPDIR:-/tmp}/lv-rack.XXXXXX")
  (
    scan_projects | fetch_many
    refresh_library_count
  ) >"$refresh_file" 2>/dev/null &
  refresh_pid=$!
  refreshing=true
}

# refresh_ready — true once the background job from start_refresh_async
# has exited. kill -0 on our own background PID is a plain liveness check,
# not a signal delivery.
refresh_ready() {
  [ -n "$refresh_pid" ] || return 1
  ! kill -0 "$refresh_pid" 2>/dev/null
}

# finish_refresh — reap the background job, load refresh_file into the
# real arrays (same shape collect() builds by hand), sort and cap exactly
# as a synchronous collect_all would, then clear the in-flight state.
finish_refresh() {
  wait "$refresh_pid" 2>/dev/null
  reset_fields
  if [ -f "$refresh_file" ]; then
    absorb_lines "$refresh_file"
    rm -f "$refresh_file"
  fi
  sort_projects_by_activity
  # The cursor follows the PROJECT, not the slot (ui_after_load).
  ui_after_load
  refresh_pid=""; refresh_file=""; refreshing=false
  SVC_KEY=(); SVC_VAL=()
  snapshot_save
}

# board_tick — one turn of the grid's own polling, callable from anywhere
# that is sitting on a keyboard: the board's poll loop, the drill browser,
# the file viewer. That is what makes "poll consistently" true rather than
# "poll while the board happens to be the thing on screen" — spend two
# minutes reading a worker's log and the board behind it is current when you
# come back, with no blocking reload on the way out.
#
# Returns 0 when it absorbed a completed refresh (the arrays just changed, so
# a caller showing the grid should repaint), 1 otherwise.
board_tick() {
  $interactive_watch || return 1
  if $USE_COLLECTOR; then ui_tick; return; fi
  if $refreshing; then
    refresh_ready || return 1
    finish_refresh
    next_refresh_at=$(( $(date +%s) + watch_secs ))
    return 0
  fi
  [ "$(date +%s)" -ge "$next_refresh_at" ] && start_refresh_async
  return 1
}

# render_text — print the board from whatever the arrays currently hold
# (populated by collect_all or by finish_refresh). Split out of the old
# render() so the array-populating step can run outside any command
# substitution: `x=$(fn)` forks a subshell, and array writes made inside
# it never reach the parent shell. Hybrid --watch needs the real
# names/paths arrays back in the TOP-LEVEL shell (to act on a keypress
# against the right project) while still capturing the printed text for
# render_frame's line diff — so callers populate the arrays directly,
# then capture render_text alone.
render_text() {
  local total_n="${#names[@]}"
  local head="${B}PORTFOLIO BOARD${R}"
  if $watch_mode; then
    # No ticking clock here: with --watch this line repaints every poll
    # tick, and a second-by-second timestamp read as a bounce rather than
    # a heartbeat. The column range plus a glyph that only animates while
    # refreshing is actually happening carries the same "is this live"
    # signal without the flicker. It's a range rather than "page N/M"
    # because the window slides one column at a time (arrow keys), so it
    # generally won't sit on a page boundary.
    local glyph="$IDLE_GLYPH"
    $refreshing && glyph="${SPIN_FRAMES[$spin_i]}"
    if $show_all || [ "$total_n" -le "$MAX_COLS" ]; then
      head+="  ${DIM}${glyph}${R}"
    else
      head+="  ${DIM}cols $((win_start + 1))-${win_end} of ${total_n}  ${glyph}${R}"
    fi
    head+="  ${DIM}$(head_age_phrase)${R}"
  else
    head+="  ${DIM}$(rack_clock)${R}"
    # The numbers are the collector's snapshot (LVI-048), so say how old.
    [ "$total_n" -gt 0 ] && head+="  ${DIM}collected $(age_phrase "$(newest_visible_ts)")${R}"
    if [ "$total_n" -gt "$shown_n" ]; then
      head+="  ${DIM}showing $shown_n of $total_n by activity — --all for full${R}"
    fi
  fi
  printf '%s\n' "$head"

  if [ ! -f "$DEPLOYMENTS" ]; then
    printf '  %sno project registry — the project-registry hook failed (lv-hook.sh --which project-registry)%s\n' "$DIM" "$R"
    return
  fi
  if [ "${#names[@]}" -eq 0 ]; then
    printf '  %sthe project registry is empty%s\n' "$DIM" "$R"
    return
  fi

  local i n cw=10
  for ((i = win_start; i < win_end; i++)); do
    n="${names[$i]}"
    [ "${#n}" -gt "$cw" ] && cw="${#n}"
  done

  # The age tint, once per COLUMN rather than once per cell: `date` is a fork,
  # and this grid is fifteen rows deep. One `now` for the whole frame is also
  # the more truthful reading — every cell in a column was collected by the
  # same fetch_one, so they cannot honestly be different ages.
  local now_ts; now_ts=$(date +%s)
  local -a col_age=()
  for ((i = win_start; i < win_end; i++)); do
    col_age[$i]=$(age_color "${f_ts[$i]:-0}" "$now_ts")
  done

  # Precompute the "needs attention" cell text so its width counts toward
  # the shared column width too — otherwise a project with several gated
  # plans would overrun into the next column instead of wrapping the count
  # into a "(+N)" tail. Indexed by absolute position (not appended) since
  # the window no longer always starts at 0 — the ATTN row below reads
  # these back by that same absolute i.
  local -a f_attn_disp=() f_attn_color=()
  for ((i = win_start; i < win_end; i++)); do
    if [ "${statuses[$i]}" != "ok" ] || [ -z "${f_attn[$i]}" ] || [ "${f_attn[$i]}" = "-" ]; then
      f_attn_disp[$i]="-"; f_attn_color[$i]="$DIM"
      continue
    fi
    local raw="${f_attn[$i]}"
    local -a ids; IFS=',' read -ra ids <<< "$raw"
    local total="${#ids[@]}" shown="" k tok in_hand=0
    local shown_count=$total; [ "$shown_count" -gt 2 ] && shown_count=2
    for ((k = 0; k < shown_count; k++)); do
      tok="${ids[$k]%\~}"; tok="${tok%!}"
      # A single plan gets room to spell out "PLN-" in full; with two shown,
      # bare numbers keep the cell from crowding out its neighbours. RELEASE
      # and DEPLOY are the orchestrator's fixed stage-gate literals (see
      # lv-orchestrate.sh bare_id()), not plan numbers — render them bare
      # either way (WFI-002, client-g).
      case "$tok" in
        RELEASE|DEPLOY) ;;
        # A promotion with plans frozen behind it (LVI-068): name them. A
        # client's plan sat in draft behind a release the board drew as a
        # plain count.
        RELEASE\>*|DEPLOY\>*)
          local held="${tok#*>}" word=release
          [ "${tok%%>*}" = "DEPLOY" ] && word=deploy
          tok="$word (blocks $LV_PLN-${held%%+*}"
          [ "$held" = "${held%%+*}" ] || { held="${held//[!+]/}"; tok="$tok +${#held}"; }
          tok="$tok)" ;;
        *) [ "$shown_count" -eq 1 ] && tok="$LV_PLN-$tok" ;;
      esac
      # `*` is in hand: a session holds this gate's claim right now, so it
      # is being answered, not waiting. See gate_in_hand.
      if gate_in_hand "${ids[$k]}" "${f_claims[$i]:-}"; then
        tok="$tok*"; in_hand=$((in_hand + 1))
      fi
      [ -n "$shown" ] && shown="$shown, $tok" || shown="$tok"
    done
    [ "$total" -gt 2 ] && shown="$shown (+$((total - 2)))"
    # `~` is a collision: a plan at spec-approval whose upstream or
    # directives moved after it was asked (LVI-033). It is marked in the cell,
    # not just coloured, because red already means stuck.
    [[ "$raw" == *\~* ]] && shown="$shown ~"
    f_attn_disp[$i]="$shown"
    if [[ "$raw" == *!* || "$raw" == *\~* ]]; then f_attn_color[$i]="$RED"
    elif [ "$in_hand" -eq "$total" ]; then f_attn_color[$i]="$CYN"
    else f_attn_color[$i]="$YEL"; fi
    [ "${#shown}" -gt "$cw" ] && cw="${#shown}"
  done

  # RUNNING and INTAKE cell text, precomputed for the same reason as attn's:
  # both carry names now, and a name must widen the column, not overrun it.
  # Running: the count, then the IDs held (LVI-050) — one spelled out
  # (`1 PLN-121`), two as bare numbers (`2 121 122`), more as `+N` — then
  # what attended sessions claim (`+RELEASE`). Intake: open bugs, then the
  # live intake group naming them (`6 prep-surface`).
  local -a f_run_disp=() f_intake_disp=()
  for ((i = win_start; i < win_end; i++)); do
    local rd="${f_running[$i]}" rids="${f_running_ids[$i]:-}" rc="${f_claims[$i]:-}"
    if [ "${statuses[$i]}" = "ok" ]; then
      if [ -n "$rids" ]; then
        local -a rl; IFS=',' read -ra rl <<< "$rids"
        if [ "${#rl[@]}" -eq 1 ]; then
          rd="$rd ${rl[0]}"
        else
          local rk
          for ((rk = 0; rk < ${#rl[@]} && rk < 2; rk++)); do
            local rn_="${rl[$rk]}"; rn_="${rn_##*-}"
            case "$rn_" in ''|*[!0-9]*) rn_="${rl[$rk]}" ;; esac
            rd="$rd $rn_"
          done
          [ "${#rl[@]}" -gt 2 ] && rd="$rd +$((${#rl[@]} - 2))"
        fi
      fi
      if [ -n "$rc" ]; then
        local -a cl; IFS=',' read -ra cl <<< "$rc"
        rd="$rd +${cl[0]}"
        [ "${#cl[@]}" -gt 1 ] && rd="$rd +$((${#cl[@]} - 1))"
      fi
    fi
    f_run_disp[$i]="$rd"
    [ "${#rd}" -gt "$cw" ] && cw="${#rd}"

    local iv="${f_intake[$i]:-}" ig="${f_intake_group[$i]:-}"
    if [ "${statuses[$i]}" != "ok" ] || [ -z "$iv" ]; then
      f_intake_disp[$i]="-"
    else
      f_intake_disp[$i]="$iv${ig:+ $ig}"
    fi
    [ "${#f_intake_disp[$i]}" -gt "$cw" ] && cw="${#f_intake_disp[$i]}"
  done
  # RANK, QUEUED and HELD (LVI-117), from lv-order.sh's last answer. Each row
  # is drawn only when some column has something in it.
  local -a f_rank_disp=() f_queued_disp=() f_held_disp=()
  local any_rank=false any_queued=false any_held=false ov
  for ((i = win_start; i < win_end; i++)); do
    IFS='|' read -r f_rank_disp[$i] f_queued_disp[$i] f_held_disp[$i] <<< "$(order_cells "${names[$i]}")"
    [ "${f_rank_disp[$i]}" = - ] || any_rank=true
    [ "${f_queued_disp[$i]}" = - ] || any_queued=true
    [ "${f_held_disp[$i]}" = - ] || any_held=true
    for ov in "${f_rank_disp[$i]}" "${f_queued_disp[$i]}" "${f_held_disp[$i]}"; do
      [ "${#ov}" -gt "$cw" ] && cw="${#ov}"
    done
  done
  cw=$((cw + 1))

  # ── Header row ────────────────────────────────────────────────────────
  printf '%-11s' ""
  for ((i = win_start; i < win_end; i++)); do
    # The project's own name carries its column's age, so the tint is
    # readable even on a row whose cells are all alert-coloured.
    local hc="${B}${col_age[$i]}"
    [ "${statuses[$i]}" = "ok" ] && [ "${f_gates_stuck[$i]}" -gt 0 ] 2>/dev/null && hc="${B}${RED}"
    [ -n "$sel_idx" ] && [ "$sel_idx" = "$i" ] && hc="${hc}${REV}"
    cell "$cw" "${names[$i]}" "$hc"
  done
  printf '\n'

  # row <label> <array-name> [row-colour-fn-name]
  row() {
    local label="$1" arrname="$2"
    row_label "$label"
    local i val ref
    for ((i = win_start; i < win_end; i++)); do
      # By absolute index, never through a copy: "${arr[@]}" drops indices,
      # so a row filled only at the window's positions (f_daemon_disp) came
      # back renumbered from 0 — another project's value, or an unbound-
      # variable abort once the window had scrolled right (LVI-029).
      ref="${arrname}[$i]"; val="${!ref:-}"
      # An unreachable project stays dim at any age — there is no number
      # there to be fresh or stale about. Everything else is tinted by when
      # its column was collected.
      local c="$DIM"
      [ "${statuses[$i]}" = "ok" ] && c="${col_age[$i]}"
      sel_cell "$label" "$i" && c="${c}${REV}"
      if [ "$label" = daemon ] && [ "${val% x2}" = cooking ] && [ "${statuses[$i]}" = "ok" ]; then
        local ra="$B"; sel_cell "$label" "$i" && ra="${ra}${REV}"
        rainbow_cell "$cw" "$val" "$ra"
      else
        cell "$cw" "$val" "$c"
      fi
    done
    printf '\n'
  }

  # Not in ROW_LABELS: nothing drills into them; `o` opens all three at once.
  $any_rank && row "rank" f_rank_disp
  $any_queued && row "queued" f_queued_disp
  $any_held && row "held" f_held_disp

  # The daemon's state reads as what it is doing, not as "running" — that
  # word sat right beside the `running` row label and read as a count of it.
  # f_daemon keeps the raw value (off/running/stale) the toggle logic tests.
  local -a f_daemon_disp=()
  for ((i = win_start; i < win_end; i++)); do
    case "${f_daemon[$i]}" in
      # Held for sign-in (lv-orchestrate.sh auth_available): up, dispatching
      # nothing, and the fix is `claude auth login`, not any gate.
      running) if [ -f "${paths[$i]}/.claude/orchestrator/auth-hold" ]; then
                 f_daemon_disp[$i]="LOGIN"
               # Out of usage (limit_available): resumes by itself.
               elif [ -f "${paths[$i]}/.claude/orchestrator/limit-hold" ]; then
                 f_daemon_disp[$i]="LIMIT"
               elif [ "${f_running[$i]:-0}" -gt 0 ] 2>/dev/null; then
                 f_daemon_disp[$i]="cooking"; else f_daemon_disp[$i]="idle"; fi ;;
      *)       f_daemon_disp[$i]="${f_daemon[$i]}" ;;
    esac
    # A surge in force doubles that daemon's caps (LVI-080): the cell says so
    # ("cooking x2", ASCII so the cell's width arithmetic holds), and the
    # action menu says until when.
    surge_until_of "$i" >/dev/null && f_daemon_disp[$i]="${f_daemon_disp[$i]} x2"
  done
  row "daemon" f_daemon_disp

  # SERVICES: running/available — how many of what the project declares under `services:`
  # have a live beacon (`v` lists them). Green while anything runs, so a bridge left up is seen from the grid.
  row_label "services"
  for ((i = win_start; i < win_end; i++)); do
    local ssel=""; sel_cell "services" "$i" && ssel="$REV"
    local sdecl sup; read -r sdecl sup <<< "$(sv_counts "${paths[$i]}")"
    if [ "${sdecl:-0}" -eq 0 ] && [ "${sup:-0}" -eq 0 ]; then cell "$cw" "-" "${DIM}${ssel}"
    elif [ "${sup:-0}" -gt 0 ]; then cell "$cw" "$sup/$sdecl" "${B}${GRN}${ssel}"
    else cell "$cw" "0/$sdecl" "${col_age[$i]}${ssel}"; fi
  done
  printf '\n'

  # RUNNING: the daemon's workers, then — in cyan — what attended sessions
  # hold claims on (`0 +RELEASE`). Without the second half a human mid-
  # /lv-release left the column reading idle beside a gate that their own
  # session was answering.
  row_label "running"
  for ((i = win_start; i < win_end; i++)); do
    local rsel=""; sel_cell "running" "$i" && rsel="$REV"
    local rc="${f_claims[$i]:-}"
    if [ "${statuses[$i]}" != "ok" ]; then
      cell "$cw" "${f_run_disp[$i]}" "${DIM}${rsel}"
    elif [ -n "$rc" ]; then
      cell "$cw" "${f_run_disp[$i]}" "${CYN}${rsel}"
    else
      cell "$cw" "${f_run_disp[$i]}" "${col_age[$i]}${rsel}"
    fi
  done
  printf '\n'

  # GATES gets its own logic: stuck count in red, otherwise dim/plain.
  row_label "gates"
  for ((i = win_start; i < win_end; i++)); do
    local gsel=""; sel_cell "gates" "$i" && gsel="$REV"
    if [ "${statuses[$i]}" != "ok" ]; then
      cell "$cw" "-" "${DIM}${gsel}"; continue
    fi
    local g="${f_gates[$i]}" gs="${f_gates_stuck[$i]}"
    if [ "$gs" -gt 0 ] 2>/dev/null; then
      cell "$cw" "${g}(${gs}!)" "${RED}${gsel}"
    elif [ "$g" -gt 0 ] 2>/dev/null; then
      cell "$cw" "$g" "${YEL}${gsel}"
    else
      cell "$cw" "$g" "${col_age[$i]}${gsel}"
    fi
  done
  printf '\n'

  # ATTN: up to 2 gated plan IDs per project, oldest/most-blocking first
  # (same order lv-list-gates.sh already sorted them in), "(+N)" for the
  # rest. Red if any of them is stuck, yellow otherwise — a plain decision
  # waiting on a human, not a stall.
  row_label "attn"
  for ((i = win_start; i < win_end; i++)); do
    local asel=""; sel_cell "attn" "$i" && asel="$REV"
    cell "$cw" "${f_attn_disp[$i]}" "${f_attn_color[$i]}${asel}"
  done
  printf '\n'

  # INTAKE: bugs filed and not yet specced, named by the live intake group
  # holding them (LVI-050). Every row below is a plan state, and a bug has no
  # registry row until /lv-spec takes it, so a batch filed as one group was
  # on no row at all. Enter lists them for the project (`row intake`). Dim at
  # zero: an empty queue is the quiet case.
  row_label "intake"
  for ((i = win_start; i < win_end; i++)); do
    local ksel=""; sel_cell "intake" "$i" && ksel="$REV"
    local kv="${f_intake_disp[$i]}"
    if [ "$kv" = "-" ] || [ "$kv" = "0" ]; then
      cell "$cw" "$kv" "${DIM}${ksel}"
    else
      cell "$cw" "$kv" "${col_age[$i]}${ksel}"
    fi
  done
  printf '\n\n'

  # IDEAS: briefs still at `## Idea` / `## Exploring` — thinking started and
  # never carried to a decision. It sits above `draft` because that is where
  # it sits in the pipeline: a brief has no REGISTRY row until it becomes a
  # plan, so nothing else on this grid can show it, and an idea captured
  # months ago is the one thing here that never announces itself. A `+N` tail
  # counts brief files with no INDEX.md row at all (lv-brainstorm-reindex.sh
  # is the repair); parked briefs are in neither number.
  row_label "ideas"
  for ((i = win_start; i < win_end; i++)); do
    local iv="${f_ideas[$i]}" idr="${f_ideas_drift[$i]}"
    local isel=""; sel_cell "ideas" "$i" && isel="$REV"
    if [ "${statuses[$i]}" != "ok" ]; then
      cell "$cw" "-" "${DIM}${isel}"
    elif [ "${idr:-0}" -gt 0 ] 2>/dev/null; then
      cell "$cw" "${iv}+${idr}" "${YEL}${isel}"
    elif [ "${iv:-0}" -gt 0 ] 2>/dev/null; then
      cell "$cw" "$iv" "${col_age[$i]}${isel}"
    else
      cell "$cw" "${iv:-0}" "${DIM}${isel}"
    fi
  done
  printf '\n'

  row "draft" f_draft
  row "ready" f_ready
  row "active" f_active
  row "verify" f_verify
  row "testing" f_testing
  row "accept" f_accept
  row "complete" f_complete
  row "abandoned" f_abandoned

  # RELEASE: plans complete on `develop` but never carried through
  # /lv-release — the gap no REGISTRY state can show, since `complete`
  # looks identical whether release ran yesterday or never. Yellow when
  # non-zero, same treatment as DEPLOY below.
  row_label "release"
  for ((i = win_start; i < win_end; i++)); do
    local rv="${f_release[$i]}"
    local rsel=""; sel_cell "release" "$i" && rsel="$REV"
    if [ "${statuses[$i]}" != "ok" ] || [ "$rv" = "-" ]; then
      cell "$cw" "-" "${DIM}${rsel}"
    elif [ "$rv" -gt 0 ] 2>/dev/null; then
      cell "$cw" "$rv" "${YEL}${rsel}"
    else
      cell "$cw" "$rv" "${DIM}${rsel}"
    fi
  done
  printf '\n'

  # DEPLOY: plans on `release` but not yet on `main` — staged for
  # /lv-deploy. Yellow when non-zero (it's waiting on a human action, same
  # as a gate), dim at zero, "-" for a project with no release/main split.
  row_label "deploy"
  for ((i = win_start; i < win_end; i++)); do
    local dv="${f_deploy[$i]}"
    local dsel=""; sel_cell "deploy" "$i" && dsel="$REV"
    # A paced push waiting its turn (LVI-128) says when it may go, dim: it
    # needs nobody. `held` does, so it stays yellow.
    local pw; pw=$(push_wait_of "$i")
    if [ "${statuses[$i]}" = "ok" ] && [ "$dv" != "-" ] && [ -n "$pw" ]; then
      local ptxt="$pw" pcol="$YEL"
      [ "$pw" = held ] || { ptxt="@$pw"; pcol="$DIM"; }
      [ "$dv" = 0 ] || ptxt="$dv $ptxt"
      cell "$cw" "$ptxt" "${pcol}${dsel}"
      continue
    fi
    if [ "${statuses[$i]}" != "ok" ] || [ "$dv" = "-" ]; then
      cell "$cw" "-" "${DIM}${dsel}"
    elif [ "$dv" -gt 0 ] 2>/dev/null; then
      cell "$cw" "$dv" "${YEL}${dsel}"
    else
      cell "$cw" "$dv" "${DIM}${dsel}"
    fi
  done
  printf '\n\n'

  # REGISTRY: dirty count in yellow (a disagreement, not a stall — red is
  # reserved for stuck gates).
  row_label "registry"
  for ((i = win_start; i < win_end; i++)); do
    local qsel=""; sel_cell "registry" "$i" && qsel="$REV"
    if [ "${statuses[$i]}" != "ok" ]; then
      cell "$cw" "-" "${DIM}${qsel}"; continue
    fi
    local rg="${f_registry[$i]}"
    if [ "$rg" = "clean" ]; then
      cell "$cw" "clean" "${DIM}${qsel}"
    else
      cell "$cw" "$rg" "${YEL}${qsel}"
    fi
  done
  printf '\n'

  # HARNESS: the client's installed version against the library's (LVI-026).
  # Read off the stamp here rather than fetched, so it is current on every
  # frame without waiting on a refresh. Yellow when it differs — `U` deploys. Not in
  # ROW_LABELS: there is nothing behind it for lv-tray-drill.sh to open.
  local lib_v="" hv=""
  [ -n "$LIB_DIR" ] && read_stamp lib_v "$LIB_DIR/VERSION"
  row_label "harness"
  for ((i = win_start; i < win_end; i++)); do
    read_stamp hv "${paths[$i]}/.claude/workflow-version"
    if [ -z "$hv" ]; then cell "$cw" "-" "$DIM"
    elif [ -n "$lib_v" ] && [ "$hv" != "$lib_v" ]; then cell "$cw" "$hv" "$YEL"
    else cell "$cw" "$hv" "$DIM"; fi
  done
  printf '\n'
  if [ -n "$lib_v" ]; then
    local lsel=""
    [ -n "$sel_row" ] && [ "$sel_row" = "$LIB_ROW" ] && lsel="$REV"
    info_line "${DIM}library $lib_v$(library_sweep_line "$lsel")"
  fi
  info_line "$(machine_line)"
  info_line "$(followup_line)"

  # ── Legend for anything not "ok" ─────────────────────────────────────
  local any_bad=false
  for ((i = win_start; i < win_end; i++)); do
    [ "${statuses[$i]}" = "ok" ] || any_bad=true
  done
  if $any_bad; then
    printf '\n'
    for ((i = win_start; i < win_end; i++)); do
      case "${statuses[$i]}" in
        missing)   printf '  %s%-12s missing directory%s\n' "$DIM" "${names[$i]}" "$R" ;;
        noharness) printf '  %s%-12s harness not installed%s\n' "$DIM" "${names[$i]}" "$R" ;;
        failed)    printf '  %s%-12s board failed — run lv-tray.sh --fields there to see why%s\n' "$DIM" "${names[$i]}" "$R" ;;
      esac
    done
  fi
}

# vis_len <var> <text> — how many columns the text takes, colour codes left out.
vis_len() {
  local s="$2" __n=0 pre
  while :; do
    pre="${s%%$'\033['*}"; __n=$((__n + ${#pre}))
    [ "$pre" = "$s" ] && break
    s="${s#*$'\033['}"; s="${s#*m}"
  done
  printf -v "$1" '%s' "$__n"
}

# wrap_text <width> <indent> <separator> <text> — one screen row per line, broken
# only after a separator, the colour in force carried onto the next row. The board
# places every row by its number, so a line the terminal wraps by itself pushes
# the rest of the frame down and draws it twice.
wrap_text() {
  local w="$1" pad sep="$3" rest="$4" row="" part n=0 len code="" more=true out="" seplen="${#3}"
  printf -v pad '%*s' "$2" ''
  while $more; do
    part="${rest%%"$sep"*}"
    if [ "$part" = "$rest" ]; then more=false; else rest="${rest#*"$sep"}"; fi
    vis_len len "$part"
    if [ "$n" -gt 0 ] && [ $(( $2 + n + seplen + len )) -gt "$w" ]; then
      out="$out$pad$row$R"$'\n'; row="$code$part"; n=$len
    elif [ "$n" -gt 0 ]; then row="$row$sep$part"; n=$((n + seplen + len))
    else row="$part"; n=$len; fi
    case "$part" in *$'\033['*) code="${part##*$'\033['}"; code=$'\033['"${code%%m*}m" ;; esac
  done
  printf '%s%s%s%s\n' "$out" "$pad" "$row" "$R"
}

# info_line <text> — a line under the grid, starting where the cells do.
info_line() { [ -z "$1" ] || wrap_text "$(term_cols)" 11 ' · ' "$1"; }

# read_stamp <var> <file> — the file's first line into <var>, empty when it
# is missing. Sets a variable rather than printing: render_text reads one
# client stamp per column per frame, and $(...) would fork for each.
read_stamp() {
  local __v=""
  [ -f "$2" ] && IFS= read -r __v < "$2"
  printf -v "$1" '%s' "$__v"
}
# sweep_result <var> — the last sweep's result, or nothing once it is history:
# a held result stops counting when a deploy reached this coordinator after it
# (its .claude/workflow-version is newer), because the held fixes then went out
# some other way — deploy-all.sh by hand, or `U` — and holding auto-heal off for
# them, or reporting "left N" for issues since resolved, misleads (the
# coordinator's LVI-053). Builtins and one test, no fork: the line paints every frame.
sweep_result() {
  local __r=""
  read_stamp __r "$SWEEP_STATE/result"
  case "$__r" in *"held for review"*)
    [ "$COORD_DIR/.claude/workflow-version" -nt "$SWEEP_STATE/result" ] && __r="" ;;
  esac
  printf -v "$1" '%s' "$__r"
}
# library_version — the library's VERSION, or nothing when the coordinator
# names no library.
library_version() {
  local v=""
  [ -n "$LIB_DIR" ] && read_stamp v "$LIB_DIR/VERSION"
  printf '%s' "$v"
}

# ── The blind sweep (LVI-031) ───────────────────────────────────────────
#
# The library line carries the number of open client issues (sweep-issues.sh
# --count, summed), refreshed with the board rather than every frame, and the
# state of a blind sweep: `sweeping…` while one runs, its one result line
# after. `W` starts one through lv-library-sweep.sh, detached, so the board
# keeps running. The script holds the lock, runs the session under the
# permission baseline, and decides the deploy itself; a fix to a guard file is
# committed and "held for review" until the operator presses `U`.

# refresh_library_count — the summed count into $SWEEP_STATE/lvis, or the file
# removed when there is no answer. Runs inside the background refresh, so it
# writes files: a subshell cannot set the board's variables. The count leaves
# out the issues a sweep left and nobody has answered (LVI-051); those go to
# $SWEEP_STATE/left.tsv, and how many need the operator to $SWEEP_STATE/decide.
refresh_library_count() {
  [ -n "$LIB_DIR" ] && [ -x "$HERE/lv-library-sweep.sh" ] || return 0
  mkdir -p "$SWEEP_STATE" 2>/dev/null || return 0
  local n left
  if n=$("$HERE/lv-library-sweep.sh" count "$LIB_DIR" 2>/dev/null) && [ -n "$n" ]; then
    printf '%s\n' "$n" > "$SWEEP_STATE/lvis"
  else
    rm -f "$SWEEP_STATE/lvis"
  fi
  if left=$("$HERE/lv-library-sweep.sh" left "$LIB_DIR" 2>/dev/null); then
    printf '%s\n' "$left" | grep . > "$SWEEP_STATE/left.tsv"
    awk -F'\t' '$3 == "needs-operator" { n++ } END { print n + 0 }' "$SWEEP_STATE/left.tsv" > "$SWEEP_STATE/decide"
    stuck_top "$SWEEP_STATE/left.tsv" > "$SWEEP_STATE/stuck"
  else
    rm -f "$SWEEP_STATE/left.tsv" "$SWEEP_STATE/decide" "$SWEEP_STATE/stuck"
  fi
}

# ── Decide states ───────────────────────────────────────────────────────
#
# What a sweep leaves is not all a decision. decide (N) counted every
# needs-operator note, and on 2026-12-17 two of its four were holds whose own
# note said "no reply needed": the count asked for decisions nobody could
# make. So `decide` counts needs-operator alone, and everything else that waits
# is a STUCK state, ranked by how soon the operator can move it:
#
#   needs-attended  attend   decided, but too big for a blind sweep: build it
#                            in an attended library session (LVI-094)
#   not-library     close    the fault is the client's own: confirm, resolve
#   unsure          unsure   the sweep could not tell: add evidence or retry
#   held            held     waits on a trigger the operator named; released
#                            only by an answer under its note
#   blocked         blocked  waits on other issues; lifts by itself when they
#                            resolve (sweep-issues.sh reads the ids)
#
# The order is the hierarchy: with nothing to decide, the library line names
# the highest state that has any, as `attend (N)`, `held (N)` and so on, and
# Enter opens the same screen, which counts every state.
DECIDE_STATES="needs-attended not-library unsure held blocked"

# state_label <class> — the word the board and the screen use for it.
state_label() {
  case "$1" in
    needs-operator) echo decide ;;  needs-attended) echo attend ;;
    not-library) echo close ;;      *) echo "$1" ;;
  esac
}

# state_meaning <class> — one line: what it waits on, and what moves it.
state_meaning() {
  case "$1" in
    needs-attended) echo "decided, too big for a blind sweep: build it in an attended library session" ;;
    not-library)    echo "the fault is in the client, not the library: confirm, then resolve it" ;;
    unsure)         echo "the sweep could not tell: add evidence under its note, or let a sweep retry" ;;
    held)           echo "on hold until a trigger you named: answer it (sweep-issues.sh --answer) to release it" ;;
    blocked)        echo "waits on other issues: clears by itself when they are resolved" ;;
  esac
}

# stuck_top <left.tsv> — "<label> <n>" for the highest stuck state that has
# any issue, or nothing.
stuck_top() {
  local c n
  for c in $DECIDE_STATES; do
    n=$(awk -F'\t' -v c="$c" '$3 == c { n++ } END { print n + 0 }' "$1" 2>/dev/null)
    [ "${n:-0}" -gt 0 ] && { printf '%s %s\n' "$(state_label "$c")" "$n"; return 0; }
  done
  return 0
}

# refresh_tasks — a contributor's results come home (LVI-081). When the
# coordinator holds Tasks, pull what the task-results hook has (a pass ticks
# its checklist item in the project; a fail waits on triage) and close every
# Task whose items have all reached their target. At most once per
# LV_TASKS_EVERY seconds (300). Runs inside the background refresh, so its
# output goes to a log, never to the board; a hook with no source costs one
# exit 3.
refresh_tasks() {
  [ -d "$COORD_DIR/tasks" ] && [ -x "$HERE/lv-task.sh" ] || return 0
  mkdir -p "$SWEEP_STATE" 2>/dev/null || return 0
  local stamp="$SWEEP_STATE/tasks.stamp" now last=0
  now=$(date +%s)
  [ -f "$stamp" ] && last=$(cat "$stamp" 2>/dev/null || echo 0)
  [ $((now - ${last:-0})) -ge "${LV_TASKS_EVERY:-300}" ] || return 0
  printf '%s\n' "$now" > "$stamp"
  ( cd "$COORD_DIR" && { "$HERE/lv-task.sh" pull; "$HERE/lv-task.sh" close-check; } ) \
    >> "$SWEEP_STATE/tasks.log" 2>&1 </dev/null || true
}

# decide_list — what the sweeps left, from $SWEEP_STATE/left.tsv: each
# needs-operator issue with its id, client and question first, then the rest
# by class, and how an answer gets it swept again. Plain text, so `--decide`
# and the screen behind decide (N) print the same thing.
decide_list() {
  local f="$SWEEP_STATE/left.tsv" client id cls date reason n c k summary=""
  n=$(awk -F'\t' '$3 == "needs-operator"' "$f" 2>/dev/null | grep -c .)
  for c in needs-operator $DECIDE_STATES; do
    k=$(awk -F'\t' -v c="$c" '$3 == c' "$f" 2>/dev/null | grep -c .)
    [ "${k:-0}" -gt 0 ] && summary="${summary:+$summary · }$(state_label "$c") $k"
  done
  printf '%sDECIDE%s  %s%s issue(s) need a decision%s\n' "$B" "$R" "$DIM" "${n:-0}" "$R"
  [ -n "$summary" ] && printf '  %s%s%s\n' "$DIM" "$summary" "$R"
  printf '\n'
  if [ "${n:-0}" -eq 0 ]; then
    printf '  nothing waits on a decision\n'
  else
    while IFS=$'\t' read -r client id cls date reason; do
      [ "$cls" = needs-operator ] || continue
      printf '  %s%s%s  %s  %sleft %s%s\n      %s\n' "$B" "$id" "$R" "$client" "$DIM" "${date%%T*}" "$R" "$reason"
      printf '      %s%s%s\n' "$DIM" "$(decide_cmd answer "$id" "$client")" "$R"
    done < "$f"
  fi
  for c in $DECIDE_STATES; do
    k=$(awk -F'\t' -v c="$c" '$3 == c' "$f" 2>/dev/null | grep -c .)
    [ "${k:-0}" -gt 0 ] || continue
    printf '\n%s%s (%s)%s  %s%s%s\n' "$B" "$(state_label "$c")" "$k" "$R" "$DIM" "$(state_meaning "$c")" "$R"
    while IFS=$'\t' read -r client id cls date reason; do
      [ "$cls" = "$c" ] || continue
      printf '  %s  %s  %s\n' "$id" "$client" "$reason"
      # A not-library entry is closed, not answered (the coordinator's LVI-104).
      [ "$c" = not-library ] && printf '      %s%s%s\n' "$DIM" "$(decide_cmd resolve "$id" "$client")" "$R"
    done < "$f"
  done
  if [ "${n:-0}" -gt 0 ]; then
    printf '\n%sAnswer with the command under each issue, never by editing the file;\n' "$DIM"
    printf 'the next sweep takes the issue again.%s\n' "$R"
  fi
}

# decide_cmd answer|resolve <id> <client> — the exact command that answers a
# waiting issue or resolves a not-library one (the coordinator's LVI-104). The
# file is never edited by hand: sweep-issues.sh writes the line and commits it.
decide_cmd() {
  local sweep="${LIB_DIR:+$LIB_DIR/}sweep-issues.sh"
  case "$1" in
    answer)  printf '%s --answer %s --client %s "<your answer>"' "$sweep" "$2" "$3" ;;
    resolve) printf '%s --resolve %s --client %s "not-library: <why it is the client'"'"'s own>"' "$sweep" "$2" "$3" ;;
  esac
}

# decide_issues_file <client> — that client's WORKFLOW-ISSUES.md, from the
# board's own project list (a client is named by its directory's basename, as
# sweep-issues.sh names it). Nothing when the board does not list it.
decide_issues_file() {
  local p
  for p in ${paths[@]+"${paths[@]}"} "$COORD_DIR"; do
    [ "$(basename "$p")" = "$1" ] && { printf '%s/WORKFLOW-ISSUES.md\n' "$p"; return 0; }
  done
  return 1
}

# decide_prompt — the first message of the session `a` opens on the decide
# screen (LVI-065): every needs-operator issue a sweep left, with the file it
# lives in, and how an agreed answer is written. One issue at a time, so
# several decisions go through one session.
decide_prompt() {
  local f="$SWEEP_STATE/left.tsv" client id cls date reason file
  printf 'Walk me through the issues a blind library sweep left for me to decide, one at a time.\n\n'
  while IFS=$'\t' read -r client id cls date reason; do
    case "$cls" in needs-operator|not-library) ;; *) continue ;; esac
    file=$(decide_issues_file "$client") \
      || file="(not on the board: find $client in the library's project registry${LIB_DIR:+, which $LIB_DIR/sweep-issues.sh walks})"
    if [ "$cls" = not-library ]; then
      printf -- '- %s, client %s, in %s\n  The sweep judged it the client'"'"'s own fault, not the library'"'"'s (left %s): %s\n  To close it: %s\n' \
        "$id" "$client" "$file" "${date%%T*}" "$reason" "$(decide_cmd resolve "$id" "$client")"
    else
      printf -- '- %s, client %s, in %s\n  The sweep'"'"'s question (left %s): %s\n  To answer it: %s\n' \
        "$id" "$client" "$file" "${date%%T*}" "$reason" "$(decide_cmd answer "$id" "$client")"
    fi
  done < "$f"
  cat <<'HOW'

For each one: read the whole entry in that file (the issue, every earlier
**Sweep:** note and **Answer:** line under it), tell me in a few lines what is
being asked and what each choice would mean, and talk it through with me. Write
nothing until I agree. Never edit WORKFLOW-ISSUES.md yourself: record an agreed
answer only by running the --answer command shown for that issue, with the
decision in my words as its last argument. It writes the **Answer:** line under
the entry's last **Sweep:** note and commits it, which is what makes the issue
sweepable again. For an issue the sweep judged not-library, ask me whether I
agree the fault is the client's own; if I do, run the --resolve command shown,
with my reason. If I skip one, run nothing for it. After the last one, tell me
I can exit to return to the rack.
HOW
}

# decide_session — `a` on the decide screen: a Claude session in the
# coordinator, opened on decide_prompt, and the board back when it exits.
decide_session() {
  local k
  local cmd="${LV_ATTEND_CMD:-${WF_ATTEND_CMD:-claude}}"
  printf '\033[?25h\033[2J\033[H'
  printf '%sdecide%s %s %s— exit to return to the board%s\n\n' "$B" "$R" "$(basename "$COORD_DIR")" "$DIM" "$R"
  if ! command -v "$cmd" >/dev/null 2>&1; then
    printf '  %s%s not found on PATH%s\n' "$DIM" "$cmd" "$R"
  else
    ( cd "$COORD_DIR" && "$cmd" "$(decide_prompt)" --append-system-prompt "$(rack_session_note)" ) || true
  fi
  printf '\n  (press any key to return to the board) '; read_key k
  back_to_board=true
}

# decide_screen — Enter on decide (N): the listing; a talks the decisions
# through in a Claude session (LVI-065); W heals from here too.
decide_screen() {
  local key
  printf '\033[2J\033[H'
  decide_list
  local d=""; read_stamp d "$SWEEP_STATE/decide"
  if [ -n "$d" ] && [ "$d" -gt 0 ] 2>/dev/null; then
    printf '\n  %sa%s answer them in a Claude session · %sW%s heal · any other key back ' "$B" "$R" "$B" "$R"
  else
    printf '\n  %sW%s heal · any other key back ' "$B" "$R"
  fi
  read_key key
  [ "$key" = a ] && { [ -n "$d" ] && [ "$d" -gt 0 ] 2>/dev/null || key=""; }
  case "$key" in
    a) decide_session ;;
    W) printf '\033[2J\033[H'; sweep_library; printf '\n  (press any key to continue) '; read_key key ;;
  esac
}

# sweep_running — a blind sweep's PID is live.
sweep_running() {
  local pid=""
  read_stamp pid "$SWEEP_STATE/pid"
  [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null
}

# restart_needed — the coordinator's harness moved on since this board started.
restart_needed() {
  local v=""
  [ -n "$BOARD_V" ] || return 1
  read_stamp v "$COORD_DIR/.claude/workflow-version"
  [ -n "$v" ] && [ "$v" != "$BOARD_V" ]
}

# library_sweep_line [<selected-attr>] — the rest of the library line, from
# files only: render_text calls it every frame. The actionable token — what
# Enter on this line does — carries <selected-attr> when the cursor is here:
#   ♥♥♡                 a sweep running (HEART_FRAMES, one step a tick)
#   restart required    a deploy landed after the board started; Enter or X
#   decide (N)          N issues a sweep left for the operator; Enter lists them
#   held (N), attend (N), close (N), unsure (N), blocked (N)
#                       nothing to decide, but N issues wait in the highest
#                       stuck state (see DECIDE STATES); Enter opens the same list
#   heal (N)            N open client issues a sweep may take; Enter or W sweeps
# Heal is still shown beside decide, and W still sweeps. Then the last sweep's
# result, and "auto-heal" while that setting is on.
library_sweep_line() {
  local sa="${1:-}" n="" d="" res="" tok="" heal="" st=""
  read_stamp n "$SWEEP_STATE/lvis"
  read_stamp d "$SWEEP_STATE/decide"
  read_stamp st "$SWEEP_STATE/stuck"
  [ -n "$n" ] && [ "$n" -gt 0 ] 2>/dev/null && heal="${YEL}heal ($n)"
  if sweep_running; then
    tok="${RED}${HEART_FRAMES[$heart_i]}"
  elif restart_needed; then
    tok="${YEL}restart required"
  elif [ -n "$d" ] && [ "$d" -gt 0 ] 2>/dev/null; then
    tok="${YEL}decide ($d)"
  elif [ -n "$st" ]; then
    tok="${DIM}${st% *} (${st##* })"
  elif [ -n "$heal" ]; then
    tok="$heal"; heal=""
  elif [ -n "$sa" ]; then
    tok="healthy"
  fi
  [ -n "$tok" ] && printf ' · %s%s%s%s' "${R}${sa}" "$tok" "$R" "$DIM"
  case "$tok" in "$heal") ;; *"("*) [ -n "$heal" ] && printf ' · %s%s%s' "$heal" "$R" "$DIM" ;; esac
  if ! sweep_running; then
    sweep_result res
    [ -n "$res" ] && printf ' · last sweep: %s' "$res"
  fi
  [ "$(setting_get auto_heal)" = on ] && printf ' · auto-heal'
  return 0
}

# ── Settings (`,`) ──────────────────────────────────────────────────────

# setting_get <key> — its value in RACK_SETTINGS, or nothing. Builtins only:
# the library line asks every frame.
setting_get() {
  local k v
  [ -f "$RACK_SETTINGS" ] || return 0
  while IFS='=' read -r k v; do
    [ "$k" = "$1" ] && { printf '%s' "$v"; return 0; }
  done < "$RACK_SETTINGS"
  return 0
}

# setting_set <key> <value> — rewrite the file with that one line changed.
setting_set() {
  local tmp k v
  mkdir -p "$(dirname "$RACK_SETTINGS")" || return 1
  tmp=$(mktemp "$RACK_SETTINGS.XXXXXX") || return 1
  if [ -f "$RACK_SETTINGS" ]; then
    while IFS='=' read -r k v; do
      [ -n "$k" ] && [ "$k" != "$1" ] && printf '%s=%s\n' "$k" "$v"
    done < "$RACK_SETTINGS" > "$tmp"
  fi
  printf '%s=%s\n' "$1" "$2" >> "$tmp"
  mv -f "$tmp" "$RACK_SETTINGS"
}

settings_screen() {
  local key st
  while true; do
    st=$(setting_get auto_heal); [ "$st" = on ] || st=off
    printf '\033[2J\033[H%sRACK SETTINGS%s  %s1 toggle · esc back%s\n\n' "$B" "$R" "$DIM" "$R"
    printf '  1  auto-heal   %s%s%s\n' "$([ "$st" = on ] && printf '%s' "$GRN" || printf '%s' "$DIM")" "$st" "$R"
    printf '     %sstart a blind sweep whenever client issues are open. At most one every %s min;\n' "$DIM" "$(( AUTO_HEAL_GAP / 60 ))"
    printf '     never while a sweep is held for review; after one that fixed nothing, not again\n'
    printf '     until the count changes. Restarting the board stays your key (X).%s\n' "$R"
    read_key key
    $key_eof && return 0
    case "$key" in
      1) if [ "$st" = on ]; then setting_set auto_heal off; else setting_set auto_heal on; fi ;;
      $'\x1b'|q|Q|,) return 0 ;;
      m|M) to_main=true; return 0 ;;
    esac
  done
}

# maybe_auto_heal — with auto-heal on, start a sweep when one is due (see
# settings_screen for the rules). $SWEEP_STATE/auto-last is "<epoch> <count>"
# for the last sweep it started. Quiet: the library line shows the hearts.
maybe_auto_heal() {
  [ "$(setting_get auto_heal)" = on ] || return 0
  [ -n "$LIB_DIR" ] && [ -x "$HERE/lv-library-sweep.sh" ] || return 0
  sweep_running && return 0
  local n="" res="" last="" now t c
  read_stamp n "$SWEEP_STATE/lvis"
  [ -n "$n" ] && [ "$n" -gt 0 ] 2>/dev/null || return 0
  sweep_result res
  case "$res" in *"held for review"*) return 0 ;; esac
  now=$(date +%s)
  read_stamp last "$SWEEP_STATE/auto-last"
  if [ -n "$last" ]; then
    t=${last%% *}; c=${last#* }
    [ $(( now - t )) -lt "$AUTO_HEAL_GAP" ] && return 0
    case "$res" in "fixed 0 "*|refused*|failed*) [ "$c" = "$n" ] && return 0 ;; esac
  fi
  printf '%s %s\n' "$now" "$n" > "$SWEEP_STATE/auto-last"
  "$HERE/lv-library-sweep.sh" start "$LIB_DIR" "$SWEEP_STATE" >/dev/null 2>&1 || true
}

# restart_board — `X`: the board again, on the newest deployed version.
restart_board() {
  [ -n "$refresh_pid" ] && kill "$refresh_pid" 2>/dev/null
  # The collector is this version's code too: stop it, and the restarted board
  # starts the newer one. Any other open board just sees a collector come back.
  if $USE_COLLECTOR && hb_read && is_collector_proc "$HB_PID"; then kill "$HB_PID" 2>/dev/null; fi
  printf '\033[?25h\033[2J\033[H'
  if [ -x "$COORD_DIR/scripts/lv-exec.sh" ]; then
    exec "$COORD_DIR/scripts/lv-exec.sh" lv-rack.sh ${ORIG_ARGS[@]+"${ORIG_ARGS[@]}"}
  fi
  exec "$HERE/lv-rack.sh" ${ORIG_ARGS[@]+"${ORIG_ARGS[@]}"}
}

# library_enter — Enter on the library line: restart when a deploy is
# waiting on one, else list what waits on a decision, else heal when there is
# anything to heal.
library_enter() {
  if sweep_running; then
    local log=""; read_stamp log "$SWEEP_STATE/latest"
    [ -n "$log" ] && [ -f "$log" ] && view_file "blind sweep" "$log" true
    return 0
  fi
  restart_needed && restart_board
  local d=""; read_stamp d "$SWEEP_STATE/decide"
  if [ -n "$d" ] && [ "$d" -gt 0 ] 2>/dev/null; then decide_screen; return 0; fi
  local st=""; read_stamp st "$SWEEP_STATE/stuck"
  if [ -n "$st" ]; then decide_screen; return 0; fi
  printf '\033[2J\033[H'
  sweep_library
  printf '\n  (press any key to continue) '; read_key key
}

# sweep_library — `W`: start a blind sweep. Exit 0 started, 3 refused (the
# script names why: no issues, lock held, a sweep already running, a dirty
# tree, no baseline guard).
sweep_library() {
  if [ -z "$LIB_DIR" ] || [ ! -x "$HERE/lv-library-sweep.sh" ]; then
    printf '  %sno library to sweep — .claude/workflow-source names none, or lv-library-sweep.sh is missing%s\n' "$YEL" "$R"
    return 3
  fi
  printf '%sBLIND SWEEP%s  %s%s — top 3 open client issues, oldest first%s\n\n' "$B" "$R" "$DIM" "$LIB_DIR" "$R"
  local out rc
  out=$("$HERE/lv-library-sweep.sh" start "$LIB_DIR" "$SWEEP_STATE" 2>&1); rc=$?
  if [ "$rc" -eq 0 ]; then printf '  %s%s%s\n' "$GRN" "$out" "$R"
  else printf '  %s%s%s\n' "$RED" "$out" "$R"; fi
  return "$rc"
}

# deploy_library — `U`: deploy_library_run, with everything it prints also
# written to $DEPLOY_LOGS/<UTC stamp>.log (latest.log points at the newest),
# so the outcome survives the board returning to its watch screen (LVI-062).
# Keeps the newest 20 logs.
deploy_library() {
  local stamp log rc
  stamp=$(date -u +%Y%m%dT%H%M%SZ)
  mkdir -p "$DEPLOY_LOGS" 2>/dev/null
  log="$DEPLOY_LOGS/$stamp.log"
  if ! : > "$log" 2>/dev/null; then deploy_library_run; return; fi
  SUITE_LOG_DIR="$DEPLOY_LOGS/$stamp.suite" deploy_library_run 2>&1 | tee -a "$log"
  rc=${PIPESTATUS[0]}
  printf '\nexit %s at %s\n' "$rc" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$log"
  # Colour codes are for the screen; the file is for reading.
  sed $'s/\033\\[[0-9;?]*[A-Za-z]//g' "$log" > "$log.tmp" 2>/dev/null && mv "$log.tmp" "$log"
  ln -sf "$stamp.log" "$DEPLOY_LOGS/latest.log" 2>/dev/null
  printf '\n  %slog: %s%s\n' "$DIM" "$log" "$R"
  # Keep the newest 20 runs.
  ls -1t "$DEPLOY_LOGS"/*.log 2>/dev/null | grep -v '/latest\.log$' | tail -n +21 | while IFS= read -r old; do
    rm -rf "$old" "${old%.log}.suite"
  done
  return "$rc"
}

# deploy_library_run — run the library's deploy-all.sh, after the checks that
# make an unattended deploy safe to start from a board. Exit 0 deployed, 3
# refused (the reason is printed), otherwise deploy-all.sh's own exit.
deploy_library_run() {
  local rc
  if [ -z "$LIB_DIR" ] || [ ! -x "$LIB_DIR/deploy-all.sh" ]; then
    printf '  %sno library to deploy from — .claude/workflow-source names none with a deploy-all.sh%s\n' "$YEL" "$R"
    return 3
  fi
  printf '%sUPDATE THE PORTFOLIO%s  %s%s → version %s%s\n\n' "$B" "$R" "$DIM" "$LIB_DIR" "$(library_version)" "$R"
  # The lock first: a session holding it is mid-edit, and this would publish
  # that half-edit into every client. Any holder refuses, stale included —
  # a stale lock names work that may be half-applied, which is the operator's
  # call (lock.sh --steal), not the board's.
  if [ -x "$LIB_DIR/lock.sh" ]; then
    (cd "$LIB_DIR" && ./lock.sh status >/dev/null 2>&1); rc=$?
    if [ "$rc" -ne 0 ]; then
      printf '  %srefused — LIBRARY-LOCK.md is held:%s\n' "$RED" "$R"
      (cd "$LIB_DIR" && ./lock.sh status 2>&1) | sed 's/^/    /'
      return 3
    fi
  fi
  # A deploy ships what is on disk, not what is committed.
  if [ -n "$(git -C "$LIB_DIR" status --porcelain --untracked-files=no 2>/dev/null)" ]; then
    printf '  %srefused — the library has uncommitted changes:%s\n' "$RED" "$R"
    git -C "$LIB_DIR" status --short --untracked-files=no 2>/dev/null | sed 's/^/    /'
    return 3
  fi
  printf '  running the library suite...\n'
  if ! run_library_suite; then
    printf '  %srefused — the suite is red; nothing was deployed%s\n' "$RED" "$R"
    return 3
  fi
  printf '  suite green — deploying\n\n'
  # It publishes below itself (publish_library), so deploy-all.sh does not.
  (cd "$LIB_DIR" && LV_DEPLOY_NO_PUBLISH=1 ./deploy-all.sh) 2>&1 | sed 's/^/  /'
  rc=${PIPESTATUS[0]}
  if [ "$rc" -eq 0 ]; then
    printf '\n  %sdeployed %s%s\n' "$GRN" "$(library_version)" "$R"
    # A blind sweep held for review left its fixes pending: this deploy is
    # the review, so they are resolved now (LVI-031).
    if [ -s "$SWEEP_STATE/pending" ] && [ -x "$HERE/lv-library-sweep.sh" ]; then
      "$HERE/lv-library-sweep.sh" resolve-pending "$LIB_DIR" "$SWEEP_STATE" 2>&1 | sed 's/^/  /'
    fi
    publish_library
  else printf '\n  %sdeploy-all.sh exited %s%s\n' "$RED" "$rc" "$R"; fi
  return "$rc"
}

# publish_library — the library-publish hook after `U` deploys, as a sweep
# does. No publisher (exit 3) says so and is not a failure.
publish_library() {
  local rc
  printf '\n  publishing...\n'
  if [ -n "${LV_SWEEP_PUBLISH:-}" ]; then
    (cd "$LIB_DIR" && bash -c "$LV_SWEEP_PUBLISH") 2>&1 < /dev/null | sed 's/^/  /'
  else
    "$HERE/lv-hook.sh" library-publish "$LIB_DIR" 2>&1 < /dev/null | sed 's/^/  /'
  fi
  rc=${PIPESTATUS[0]}
  case "$rc" in
    0) printf '  %spublished%s\n' "$GRN" "$R" ;;
    3) printf '  %sno publisher — nothing published%s\n' "$DIM" "$R" ;;
    *) printf '  %spublish failed (exit %s) — the deploy stands%s\n' "$RED" "$rc" "$R" ;;
  esac
}

# run_library_suite — every tests/*.sh in the library, one progress line each
# ("[3/28] client-reports.sh ✓ 233s"), so a long healthy run does not look hung
# (LVI-062). A failure prints its failing lines (✗ / FAIL), or its last lines
# when it names none. SUITE_LOG_DIR, when set, keeps each test's full output as
# <name>.log there. LV_RACK_SUITE, when set, is run instead (a command line,
# from the library).
run_library_suite() {
  if [ -n "${LV_RACK_SUITE:-}" ]; then
    (cd "$LIB_DIR" && bash -c "$LV_RACK_SUITE") >/dev/null 2>&1
    return
  fi
  local t name out start secs red=0 i=0 n=0 tmp
  for t in "$LIB_DIR"/tests/*.sh; do [ -f "$t" ] && n=$((n+1)); done
  [ -n "${SUITE_LOG_DIR:-}" ] && mkdir -p "$SUITE_LOG_DIR" 2>/dev/null
  tmp=$(mktemp "${TMPDIR:-/tmp}/lv-rack-suite.XXXXXX") || tmp=/dev/null
  for t in "$LIB_DIR"/tests/*.sh; do
    [ -f "$t" ] || continue
    i=$((i+1)); name=${t#$LIB_DIR/tests/}; start=$(date +%s)
    if [ -n "${SUITE_LOG_DIR:-}" ] && [ -d "$SUITE_LOG_DIR" ]; then out="$SUITE_LOG_DIR/${name%.sh}.log"; else out=$tmp; fi
    # Without the caller's session identity, as lv-library-sweep.sh's suite
    # runs it (LVI-066): a board opened from a Claude session carries one.
    if (cd "$LIB_DIR" && env -u LV_UNATTENDED -u LV_SESSION_PID -u WF_UNATTENDED -u WF_SESSION_PID bash "$t") > "$out" 2>&1 < /dev/null; then
      secs=$(( $(date +%s) - start ))
      printf '    [%d/%d] %s %s✓%s %ss\n' "$i" "$n" "$name" "$GRN" "$R" "$secs"
    else
      secs=$(( $(date +%s) - start ))
      printf '    [%d/%d] %s %s✗ FAILED%s %ss\n' "$i" "$n" "$name" "$RED" "$R" "$secs"; red=1
      if grep -qE '✗|FAIL|not ok' "$out" 2>/dev/null; then
        grep -E '✗|FAIL|not ok' "$out" | head -20 | sed 's/^/        /'
      else
        tail -15 "$out" 2>/dev/null | sed 's/^/        /'
      fi
    fi
  done
  [ "$tmp" != /dev/null ] && rm -f "$tmp"
  return "$red"
}

# render — collect + print, for the two call sites that need both and
# neither one wrapped in a subshell (the initial non-watch board, and
# menu_loop's own redraws).
render() {
  snapshot_from_collector || collect_all
  compute_shown
  order_refresh now
  render_text
}

# render_frame — repaint only the rows that changed since the last frame,
# from whatever is currently in the arrays. Deliberately does NOT collect
# — the caller decides when a fetch is needed (a timer tick) versus when
# the existing data just needs to be redrawn (an arrow key, a spinner
# tick), which is what keeps navigation instant even while a background
# refresh is running. A full `\033[2J` clear-then-redraw blanks the whole
# terminal for one tick before the new content lands, which is what reads
# as flicker — most rows in a portfolio grid are unchanged between
# refreshes, so redrawing all of them every tick is mostly wasted motion
# anyway. Instead: render into a string, diff it line-by-line (one grid
# row per line) against the previous frame, and only move the cursor and
# repaint lines whose text actually differs. A frame shorter than the last
# (a project dropped from the "not ok" legend, say) still needs its
# leftover tail blanked.
prev_lines=()
frame_size=""
render_frame() {
  order_refresh
  local size cols rows body_n keep blanks
  cols=$(term_cols); rows=$(term_rows); size="$cols $rows"
  # A resized window has reflowed what was on it: start from a clean one.
  if $interactive_watch && [ "$size" != "$frame_size" ]; then
    [ -z "$frame_size" ] || { printf '\033[2J'; prev_lines=(); compute_shown; }
    frame_size="$size"
  fi
  local content; content=$(render_text)
  local -a new_lines=()
  local line
  while IFS= read -r line; do new_lines+=("$line"); done <<< "$content"
  new_lines+=("")
  body_n="${#new_lines[@]}"
  if $interactive_watch; then
    # The legend is the three shades themselves, drawn in the shades they
    # name: "fresh → aging → stale" spelled out in white, grey and dark grey
    # explains the tint in less space than a sentence about it would.
    local keys; keys=$(printf '%s%ss poll — %sfresh%s %s→ aging%s %s→ stale%s%s — arrows move the cell, enter opens it, d %s %s, a acts on it, 1-%d project, m all %d, s/R all daemons, z on/dormant, v services, h hosts, g deps, u surge, o order, f follow-ups, p machine, c/C claude here/coordinator, W heal, X restart, , settings, q quit' \
      "$DIM" "$watch_secs" \
      "$AGE0" "$R" "$AGE1" "$R" "$AGE2" "$R" "$DIM" \
      "$([ "${f_daemon[$sel_idx]}" = "running" ] && echo "stops" || echo "starts")" \
      "${names[$sel_idx]}" "$shown_n" "${#names[@]}")
    while IFS= read -r line; do new_lines+=("$line"); done <<< "$(wrap_text "$cols" 0 ', ' "$keys")"
    local others; others=$(boards_other_count)
    if [ "${others:-0}" -gt 0 ] || [ -n "${BOARD_NOTES:-}" ]; then
      new_lines+=("$(printf '%s%s%s%s' "$DIM" \
        "$([ "${others:-0}" -gt 0 ] && printf '%s other board(s) open' "$others")" \
        "$([ -n "${BOARD_NOTES:-}" ] && printf '%s%s' "$([ "${others:-0}" -gt 0 ] && echo ' · ')" "$(printf '%s' "$BOARD_NOTES" | paste -sd'|' - | sed 's/|/ · /g')")" "$R")")
    fi
  else
    new_lines+=("$(printf '%srefreshing every %ss — Ctrl-C to stop%s' "$DIM" "$watch_secs" "$R")")
  fi

  # Taller than the window: the blank rows go first, then the end of the key list.
  # Writing past the last row would scroll the frame, or pile it up on that row.
  if $interactive_watch && [ "${#new_lines[@]}" -gt "$rows" ]; then
    local -a fit=()
    blanks=$(( ${#new_lines[@]} - rows ))
    for ((keep = 0; keep < ${#new_lines[@]}; keep++)); do
      if [ "$blanks" -gt 0 ] && [ "$keep" -lt "$body_n" ] && [ -z "${new_lines[$keep]}" ]; then blanks=$((blanks - 1)); continue; fi
      fit+=("${new_lines[$keep]}")
    done
    new_lines=("${fit[@]:0:$rows}")
    [ "${#fit[@]}" -le "$rows" ] || new_lines[rows - 1]="${DIM}… $(( ${#fit[@]} - rows + 1 )) more lines: make the window taller${R}"
  fi

  local i row new_n="${#new_lines[@]}" prev_n="${#prev_lines[@]}"
  # No autowrap while painting: a row that is still too wide is cut, not folded.
  $interactive_watch && printf '\033[?7l'
  for ((i = 0; i < new_n; i++)); do
    row=$((i + 1))
    if [ "$i" -ge "$prev_n" ] || [ "${new_lines[$i]}" != "${prev_lines[$i]}" ]; then
      printf '\033[%d;1H\033[K%s' "$row" "${new_lines[$i]}"
    fi
  done
  if [ "$prev_n" -gt "$new_n" ]; then
    for ((i = new_n; i < prev_n; i++)); do
      printf '\033[%d;1H\033[K' "$((i + 1))"
    done
  fi
  $interactive_watch && printf '\033[?7h'
  prev_lines=("${new_lines[@]}")
}

# toggle_daemon <index> — start or stop that project's orchestrator daemon,
# through its own lv-exec.sh so the versioned dispatch stays intact, then
# refresh that project's own fields. `--daemon` never returns on its own
# (it sweeps forever), so starting it backgrounds via nohup with its
# stdout/stderr kept in the client's own orchestrator logs, the same place
# every worker log already lives — nowhere in this repo, on purpose,
# since lv-rack is a viewer/dispatcher, not a place client state
# belongs. A short sleep gives it time to either write daemon.pid or fail
# fast (already running, orchestrator.enabled: false) before we re-check.
toggle_daemon() {
  local i="$1" log=""
  local path="${paths[$i]}" name="${names[$i]}"
  if [ "${f_daemon[$i]}" = "running" ]; then
    echo "  stopping daemon for ${name}..."
    (cd "$path" && hx lv-orchestrate.sh --stop)
  else
    local logdir="$path/.claude/orchestrator/logs"
    mkdir -p "$logdir"
    log="$logdir/daemon.out"
    echo "  starting daemon for ${name}..."
    (cd "$path" && hx_resolve . lv-orchestrate.sh && nohup "$HX_EXEC" "$HX_NAME" --daemon >>"$log" 2>&1 &)
    sleep 1
  fi
  refresh_one "$i"
  if [ "${f_daemon[$i]}" = "running" ]; then
    echo "  ${name}: daemon running"
  elif [ -n "$log" ]; then
    echo "  ${name}: daemon off — check ${log#$path/} for why"
  else
    echo "  ${name}: daemon off"
  fi
}

# daemon_toggle_screen <index> — the whole screen behind the `d` key: name the
# project, toggle its daemon (or say why it can't be), and leave the result on
# screen. Does not wait for a keypress and does not restore the caller's
# screen, because the callers differ on both: the grid redraws itself through
# resume_board, a drill level repaints its own pane.
daemon_toggle_screen() {
  local i="$1"
  printf '\033[2J\033[H'
  printf '%s%s%s  %s%s%s\n\n' "$B" "${names[$i]}" "$R" "$DIM" "${paths[$i]}" "$R"
  if [ "${statuses[$i]}" = "ok" ]; then
    toggle_daemon "$i"
  else
    printf '  status: %s — orchestrator unreachable\n' "${statuses[$i]}"
  fi
}

# sweep_now <index> — one foreground `lv-orchestrate.sh --sweep`: dispatch
# everything eligible right now and return, no daemon left running. Same
# require_enabled gate as the daemon, same reason a disabled project just
# prints why and does nothing.
sweep_now() {
  local i="$1"
  local path="${paths[$i]}" name="${names[$i]}"
  echo "  sweeping ${name}..."
  (cd "$path" && hx lv-orchestrate.sh --sweep)
  refresh_one "$i"
}

# regress_now <index> — the full regression on that project's release tip
# (lv-regress.sh): started in the background, or queued behind a running suite.
# Then what is already known about the tip.
regress_now() {
  local i="$1"
  echo "  full regression for ${names[$i]}..."
  (cd "${paths[$i]}" && { hx lv-regress.sh; hx lv-regress.sh --status; }) 2>&1 | sed 's/^/  /'
}

# has_intake <index> — the project declares tester-feedback intake (an
# `intake:` block in its levain.yml). Only those get the feedback action:
# everywhere else lv-intake.sh would just refuse.
has_intake() {
  grep -q '^intake:' "${paths[$1]}/levain.yml" 2>/dev/null
}

# feedback_now <index> — one tester-feedback sweep (lv-intake.sh --run) in the
# foreground, instead of waiting out intake.everyMinutes for the daemon's next
# tick. It runs whether or not intake.enabled is on, the same as /lv-intake by
# hand; the script's own lock keeps it from racing a tick already running, and
# its per-run and per-day caps still hold. Then the status line, so what it
# filed today is on screen.
feedback_now() {
  local i="$1"
  echo "  feedback sweep for ${names[$i]}..."
  (cd "${paths[$i]}" && { hx lv-intake.sh --run; hx lv-intake.sh --status; }) 2>&1 | sed 's/^/  /'
  refresh_one "$i"
}

# kill_all <index> — daemon down AND every live worker terminated. The one
# action here that can cut off in-progress work rather than just stop new
# work from starting, so it asks first.
kill_all() {
  local i="$1" confirm
  local path="${paths[$i]}" name="${names[$i]}"
  printf '  kill the daemon AND every live worker for %s? [y/N] ' "$name"
  IFS= read -r confirm
  case "$confirm" in
    y|Y) ;;
    *) echo "  cancelled"; return ;;
  esac
  (cd "$path" && hx lv-orchestrate.sh --kill-all)
  refresh_one "$i"
}

# tail_events <index> — that project's last 15 events.log lines, same
# columns lv-tray.sh's own EVENTS section uses (time, type, artifact, msg),
# read directly rather than through lv-exec.sh since it's a plain file, not
# a versioned script.
tail_events() {
  local i="$1"
  local path="${paths[$i]}" name="${names[$i]}"
  local log="$path/.claude/orchestrator/events.log"
  printf '\n%s%s — last events%s\n' "$B" "$name" "$R"
  if [ -s "$log" ]; then
    tail -15 "$log" | while IFS=$'\t' read -r ets etype eart emsg; do
      printf '  %s%s%s  %-11s %-11s %s\n' "$DIM" "${ets#*T}" "$R" "$etype" "$eart" "$emsg"
    done
  else
    printf '  %sno events yet%s\n' "$DIM" "$R"
  fi
}

# show_gates <index> — that project's /lv-attend queue: what's gated, on
# whom, and how much it's blocking. Same source lv-list-gates.sh feeds the
# full (non---fields) lv-tray.sh GATES section, called through lv-exec.sh
# since it's a versioned script.
show_gates() {
  local i="$1" gates
  local path="${paths[$i]}" name="${names[$i]}"
  printf '\n%s%s — gated plans%s\n' "$B" "$name" "$R"
  gates=$(cd "$path" && hx lv-list-gates.sh 2>/dev/null || true)
  if [ -z "$gates" ]; then
    printf '  %snone — nothing is waiting on you%s\n' "$DIM" "$R"
    return
  fi
  printf '%s\n' "$gates" | while IFS=$'\t' read -r gid gname gage gq gctx gblk gstate gfit gqfit; do
    [ -n "$gid" ] || continue
    local c="$YEL"
    [[ "$gname" == *stuck* ]] && c="$RED"
    printf '  %s%-14s%s %-11s %s%s\n' "$c" "$gname" "$R" "$gid" "$gq" "$R"
    if [ "${gblk:-0}" -gt 0 ] 2>/dev/null; then
      printf '    %s(blocking %s other plan(s))%s\n' "$DIM" "$gblk" "$R"
    fi
    [ "$gfit" = "mismatch" ] && printf '    %s(state is now %s — this gate no longer fits)%s\n' "$DIM" "$gstate" "$R"
    [ "$gqfit" = "moved" ] && printf '    %s(collision: its upstream or directives moved since this was asked — do not approve)%s\n' "$RED" "$R"
  done
}

# read_key <var> [timeout] — one keypress into <var>, resolving a 3-byte
# arrow escape (ESC [ A/B/C/D) into a single comparable token. The second
# read has to be short (not 0, or a lone ESC/Alt-key press hangs forever)
# but long enough that the two trailing bytes — which the terminal always
# sends back-to-back with the first — are never mistaken for "no more
# input coming". Sets `key_rc` to the first read's exit status: 0 for a
# real keypress, nonzero for a `-t` timeout, so callers can tell "Enter" (rc 0,
# empty key) apart from "nothing pressed before the clock ran out" (rc
# nonzero, key also empty) — the empty string is otherwise identical.
read_key() {
  local __var="$1" __timeout="${2:-}" __k="" __rest="" __t0=0 __elapsed=0
  if [ -n "$__timeout" ]; then
    __t0=$(date +%s)
    IFS= read -rs -t "$__timeout" -n 1 __k
    key_rc=$?
    __elapsed=$(( $(date +%s) - __t0 ))
  else
    IFS= read -rs -n 1 __k
    key_rc=$?
  fi
  # EOF is not a timeout, and the difference matters in both directions.
  #
  # A caller that loops on "no key yet" spins forever on a closed stdin
  # (`< /dev/null`, or a test driving the browser from a pipe), burning a
  # core and never returning. But calling an expiry EOF is worse, because
  # every polled screen bails out on it: the drill browser and the file
  # pager each `return` on key_eof, so one second after opening a level it
  # was replaced by a full repaint of the grid — the sub-screen bounced back
  # to the board on the very first poll tick.
  #
  # bash 4+ reports a -t expiry as >128 and EOF as 1, which tells them apart
  # exactly. bash 3.2 — what macOS ships, and what this runs under — reports
  # BOTH as 1. So an exit 1 from a TIMED read is classified by how long the
  # read actually took: an expiry waits the timeout out, a closed stdin
  # returns instantly. Whole-second clocks make a single instant-looking
  # expiry possible right on a second boundary, so only a RUN of instant
  # ones is called EOF — a closed stdin returns instantly forever, while a
  # boundary misread costs one extra poll and nothing else.
  key_eof=false
  if [ "$key_rc" -eq 1 ]; then
    if [ -z "$__timeout" ]; then
      key_eof=true
    elif [ "$__elapsed" -lt "$__timeout" ]; then
      eof_streak=$(( eof_streak + 1 ))
      [ "$eof_streak" -ge 3 ] && key_eof=true
    else
      eof_streak=0
    fi
  else
    eof_streak=0
  fi
  if [ "$key_rc" -eq 0 ] && [ "$__k" = $'\x1b' ]; then
    # macOS ships bash 3.2, whose `read -t` only accepts whole seconds — a
    # fractional value like 0.05 is a hard error ("invalid timeout
    # specification"), not a shorter wait. That error skips the read
    # entirely, leaving the arrow's trailing "[A"/"[B"/"[C"/"[D" bytes
    # unconsumed in the input buffer, where they get misread as bogus
    # keypresses on every subsequent read_key call from here on — a
    # keyboard that silently goes stale two bytes at a time. 1 whole
    # second is still effectively instant for a real arrow key, since the
    # terminal writes both trailing bytes in the same burst as the ESC;
    # it only shows up as a wait for a genuine lone Escape press.
    IFS= read -rs -t 1 -n 2 __rest
    __k+="$__rest"
  fi
  printf -v "$__var" '%s' "$__k"
}

# ── Drill-down: what is behind a number ─────────────────────────────────
#
# The grid answers "project-a has 3 running and 2 gates". Everything under
# that used to mean opening a terminal in the project and knowing which script
# to run. Enter on a CELL now opens it: the row's items, then one item's
# files, then the log a worker is writing right now. Esc bubbles back up one
# level at a time.
#
# The coordinator knows none of that structure and must not: each level is one call to
# that project's own scripts/lv-exec.sh lv-tray-drill.sh, whose list lines
# carry the argv of the next call (`<display>\t<kind>\t<target>`; see that
# script's header). So a new kind of thing to drill into is added in the
# library, deployed to clients, and appears here with no change to this file
# — the same division of labour as --fields and the grid itself.

# The terminal's size, read from the terminal itself. Every caller runs these
# inside $(...), where stdout is a pipe; `tput cols 2>/dev/null` there has no
# tty on stdout or stderr and answers terminfo's default, 80x24, whatever the
# window really is — which held the board to three or four columns on any
# screen. `stty size` asks the tty directly: /dev/tty first, then stdin or
# stderr when either is one. LV_RACK_COLS / LV_RACK_ROWS override, for tests.
term_size() {
  local s=""
  s=$(stty size 2>/dev/null </dev/tty) || s=""
  [ -z "$s" ] && [ -t 0 ] && s=$(stty size 2>/dev/null)
  [ -z "$s" ] && [ -t 2 ] && s=$(stty size <&2 2>/dev/null)
  case "$s" in [1-9]*' '[1-9]*) printf '%s' "$s" ;; *) return 1 ;; esac
}
term_rows() {
  [ -n "${LV_RACK_ROWS:-}" ] && { echo "$LV_RACK_ROWS"; return; }
  local s; s=$(term_size) && { echo "${s% *}"; return; }
  tput lines 2>/dev/null || echo 30
}
term_cols() {
  [ -n "${LV_RACK_COLS:-}" ] && { echo "$LV_RACK_COLS"; return; }
  local s; s=$(term_size) && { echo "${s#* }"; return; }
  tput cols 2>/dev/null || echo 100
}

# view_file <heading> <path> <followable> [project_path]
#
# A pager for one file — a worker's log, a plan's progress.md, a gate. Reads
# the window it draws with sed rather than slurping the file: a long
# implement log is megabytes, and this repaints on every keypress.
#
# A log opens at the END and can be FOLLOWED (`f`) — that is the whole point
# of drilling this far, to watch a live worker write. Follow polls rather than
# holding `tail -f` open, so the same keyboard handling works for it as for
# every other view and Esc gets out immediately.
# The fourth argument is the project this file belongs to, carried only so the
# board's own action keys (d/a/s/R) work here too — reading a worker's log is
# the commonest place to decide that its daemon should be off.
view_file() {
  local heading="$1" path="$2" followable="$3" ppath="${4:-}"
  local top=0 follow=false key total h w last_total=-1 repaint=true

  h=$(( $(term_rows) - 5 )); [ "$h" -lt 5 ] && h=5
  w=$(term_cols)
  total=$(wc -l < "$path" 2>/dev/null | tr -d ' '); [ -n "$total" ] || total=0
  # A log's useful end is its end; a document's is its beginning.
  if [ "$followable" = "yes" ]; then
    top=$(( total - h )); [ "$top" -lt 0 ] && top=0
  fi

  while true; do
    if $repaint; then
      printf '\033[2J\033[H'
      printf '%s%s%s\n' "$B" "$heading" "$R"
      printf '%s%s%s\n\n' "$DIM" "$path" "$R"
      if [ -s "$path" ]; then
        sed -n "$((top + 1)),$((top + h))p" "$path" 2>/dev/null | cut -c "1-$w"
      else
        printf '  %s(empty)%s\n' "$DIM" "$R"
      fi
      printf '\n%s' "$DIM"
      if $follow; then
        printf 'following — any key stops   %s-%s of %s' "$((top + 1))" "$((top + h))" "$total"
      elif [ "$followable" = "yes" ]; then
        printf '↑/↓ scroll, g top, G end, f follow, d daemon, esc back, m main   %s-%s of %s' \
          "$((top + 1))" "$((top + h))" "$total"
      else
        printf '↑/↓ scroll, g top, G end, d daemon, esc back, m main   %s-%s of %s' \
          "$((top + 1))" "$((top + h))" "$total"
      fi
      printf '%s\n' "$R"
      repaint=false
    fi

    if $follow; then
      read_key key 1
      $key_eof && return
      if [ "$key_rc" -eq 0 ]; then follow=false; repaint=true; continue; fi
      board_tick >/dev/null
      last_total="$total"
      total=$(wc -l < "$path" 2>/dev/null | tr -d ' '); [ -n "$total" ] || total=0
      if [ "$total" != "$last_total" ]; then
        top=$(( total - h )); [ "$top" -lt 0 ] && top=0
        repaint=true
      fi
      continue
    fi

    # Polled rather than blocking, so the portfolio behind this file keeps
    # refreshing while it is being read. Reading a worker's log for two
    # minutes used to freeze every other project's numbers at whatever they
    # were when the file was opened, and the board you came back to was that
    # old — and then had to re-collect before it would draw at all.
    read_key key 1
    $key_eof && return
    if [ "$key_rc" -ne 0 ]; then board_tick >/dev/null; continue; fi
    case "$key" in
      $'\x1b[A'|k) [ "$top" -gt 0 ] && { top=$((top - 1)); repaint=true; } ;;
      $'\x1b[B'|j) [ "$((top + h))" -lt "$total" ] && { top=$((top + 1)); repaint=true; } ;;
      $'\x1b[D'|$'\x1b'|b|B) return ;;
      ' ')  [ "$((top + h))" -lt "$total" ] && { top=$((top + h)); repaint=true; } ;;
      g)    top=0; repaint=true ;;
      G)    top=$(( total - h )); [ "$top" -lt 0 ] && top=0; repaint=true ;;
      f|F)  if [ "$followable" = "yes" ]; then
              follow=true
              total=$(wc -l < "$path" 2>/dev/null | tr -d ' '); [ -n "$total" ] || total=0
              top=$(( total - h )); [ "$top" -lt 0 ] && top=0
              repaint=true
            fi ;;
      ''|$'\n') repaint=true ;;
      m|M) to_main=true; return ;;
      *) board_action_key "$key" "$ppath" && repaint=true; $to_main && return ;;
    esac
  done
}

# drill_fetch <project_path> <argv...> — one level, from the project's own
# harness. stdout is whatever lv-tray-drill.sh printed; the exit status is
# its own (1 = this node is empty, 2 = this harness doesn't know the node),
# which the browser reports rather than showing an empty pane.
#
# Keyed on the PATH rather than an array index, because the arrays now move
# under the browser: board_tick refreshes the portfolio while a level is open,
# and the activity sort can put a different project at index 3 than the one
# the browser was opened on.
drill_fetch() {
  local path="$1"; shift
  ( cd "$path" && hx lv-tray-drill.sh "$@" 2>&1 )
}

# idx_of_path <project_path> — where that project sits in the arrays right
# now, or "" if a refresh dropped it. The browser holds a path for the life of
# a visit and re-resolves the index whenever it needs live numbers.
idx_of_path() {
  local p="$1" i
  for i in "${!paths[@]}"; do
    [ "${paths[$i]}" = "$p" ] && { printf '%s' "$i"; return 0; }
  done
  return 1
}

# ── One drill level, fetched behind the frame you are reading ───────────
#
# A level is fetched in the background and its answer cached, the same shape
# the grid's own refresh already had. The visible consequence: a level you
# have opened before paints from its snapshot the instant you arrive, and the
# fetch that confirms it lands underneath a screen you are already reading.
node_pid=""
node_out=""
node_argv=""
node_rc=0
node_text=""

# node_job_cancel — drop an in-flight level fetch. Called when leaving a
# level, because its answer is about to be irrelevant and its temp files
# would otherwise outlive the visit.
node_job_cancel() {
  if [ -n "$node_pid" ]; then
    kill "$node_pid" 2>/dev/null
    wait "$node_pid" 2>/dev/null
  fi
  [ -n "$node_out" ] && rm -f "$node_out" "$node_out.rc" 2>/dev/null
  node_pid=""; node_out=""; node_argv=""
}

# node_job_start <project_path> <argv> — fetch one level in the background.
# The exit status is written to a sibling file because it is meaning, not
# noise: rc 1 ("nothing here right now") and a failed call both produce no
# lines at all, and the difference is the whole message.
node_job_start() {
  node_job_cancel
  node_out=$(mktemp "${TMPDIR:-/tmp}/lv-drill-node.XXXXXX" 2>/dev/null) || { node_out=""; return 1; }
  node_argv="$2"
  local p="$1" a="$2" f="$node_out"
  (
    # Deliberate word splitting: the target field IS an argv.
    # shellcheck disable=SC2086
    out=$(cd "$p" && hx lv-tray-drill.sh $a 2>&1); rc=$?
    printf '%s' "$out" > "$f"
    printf '%s' "$rc" > "$f.rc"
  ) >/dev/null 2>&1 &
  node_pid=$!
  return 0
}

# node_job_ready — has the background level fetch finished?
node_job_ready() {
  [ -n "$node_pid" ] || return 1
  ! kill -0 "$node_pid" 2>/dev/null
}

# node_job_finish — reap it into node_rc/node_text. A missing or unreadable
# status file is treated as rc 2 (unknown node), the same as a harness that
# could not answer: never as 0, which would render a failure as an empty list.
node_job_finish() {
  wait "$node_pid" 2>/dev/null
  node_text=""; node_rc=2
  if [ -n "$node_out" ]; then
    [ -f "$node_out" ] && node_text=$(cat "$node_out" 2>/dev/null)
    [ -f "$node_out.rc" ] && node_rc=$(cat "$node_out.rc" 2>/dev/null)
    rm -f "$node_out" "$node_out.rc" 2>/dev/null
  fi
  case "$node_rc" in ''|*[!0-9]*) node_rc=2 ;; esac
  node_pid=""; node_out=""
}

# parse_items <text> — the three-field lines into the browser's arrays. Items
# come only from a SUCCESSFUL call; the caller enforces that, because a
# failure's output is prose on stderr and prose has no tabs in it, so parsing
# it anyway yields exactly one item with an empty kind — an error rendered as
# something to select, with nothing saying anything went wrong.
d_disp=(); d_kind=(); d_targ=()
parse_items() {
  d_disp=(); d_kind=(); d_targ=()
  local d k t
  while IFS=$'\t' read -r d k t; do
    [ -n "$d" ] || continue
    d_disp+=("$d"); d_kind+=("$k"); d_targ+=("$t")
  done <<< "$1"
}

# drill_rows_lines <index> — the "which row?" level, built here rather than
# in the client: it is a menu of the grid's own rows with the numbers already
# on screen, so it needs the arrays this script holds and nothing the client
# knows. Same line format as lv-tray-drill.sh, so the browser below cannot
# tell the two apart.
drill_rows_lines() {
  local i="$1" label val
  for label in "${ROW_LABELS[@]}"; do
    case "$label" in
      daemon)   val="${f_daemon[$i]}" ;;
      services) local sdecl sup; read -r sdecl sup <<< "$(sv_counts "${paths[$i]}")"
                val="${sup:-0}/${sdecl:-0}" ;;
      running)  val="${f_running[$i]}" ;;
      gates)    val="${f_gates[$i]}"
                [ "${f_gates_stuck[$i]:-0}" -gt 0 ] 2>/dev/null && val="$val (${f_gates_stuck[$i]} stuck)" ;;
      attn)     val="${f_attn[$i]:--}"; val="${val//>/ blocks }" ;;
      intake)   val="${f_intake[$i]:-0}${f_intake_group[$i]:+ ${f_intake_group[$i]}}" ;;
      ideas)    val="${f_ideas[$i]}"
                [ "${f_ideas_drift[$i]:-0}" -gt 0 ] 2>/dev/null && val="$val (+${f_ideas_drift[$i]} not indexed)" ;;
      draft)    val="${f_draft[$i]}" ;;
      ready)    val="${f_ready[$i]}" ;;
      active)   val="${f_active[$i]}" ;;
      verify)   val="${f_verify[$i]}" ;;
      testing)  val="${f_testing[$i]}" ;;
      accept)   val="${f_accept[$i]:-0}" ;;
      complete) val="${f_complete[$i]}" ;;
      abandoned) val="${f_abandoned[$i]}" ;;
      release)  val="${f_release[$i]}" ;;
      deploy)   val="${f_deploy[$i]}"
                case "$(push_wait_of "$i")" in
                  "")   ;;
                  held) val="$val (held: deploy-health is open)" ;;
                  *)    val="$val (next push at $(push_wait_of "$i") or later)" ;;
                esac ;;
      registry) val="${f_registry[$i]}" ;;
      *)        val="" ;;
    esac
    printf '%-10s %s\t%s\t%s\n' "$label" "$val" "list" "row $label"
  done
}

# drill_browse <index> <title> <argv> — the browser itself. Keeps a stack of
# levels: Enter on a `list` item pushes the argv it carries, Esc pops, and an
# empty stack returns to the board. A `log`/`file` item opens the pager above;
# a `text` item is fetched and shown the same way, through a temp file, so
# every leaf has one implementation instead of three.
#
# Every level is cache-first: whatever that level said last time is on screen
# before the fetch that refreshes it has even started, and the pane says how
# old it is. Only a level never visited before blocks, and only the once.
drill_browse() {
  local dpath="${paths[$1]}" dname="${names[$1]}"
  local -a st_title=("$2") st_argv=("$3") st_sel=(0)
  local body_file; body_file=$(mktemp "${TMPDIR:-/tmp}/lv-drill.XXXXXX")

  while [ "${#st_argv[@]}" -gt 0 ]; do
    local depth=$(( ${#st_argv[@]} - 1 ))
    local argv="${st_argv[$depth]}"
    local rc=0 out="" level_ts=0 is_rows=false
    local ridx=""

    d_disp=(); d_kind=(); d_targ=()

    if [ "$argv" = "@rows" ]; then
      # The rows level is this script's own grid data, so it has no fetch and
      # no cache of its own: it is exactly as fresh as the column it is built
      # from, and board_tick keeps that current underneath.
      is_rows=true
      if ridx=$(idx_of_path "$dpath"); then
        out=$(drill_rows_lines "$ridx"); rc=0; level_ts="${f_ts[$ridx]:-0}"
        parse_items "$out"
      else
        rc=2; out="$dname is no longer in the project registry"
      fi
    else
      # Cache first. Its first line carries the timestamp and the exit status
      # the lines were produced with; everything after it is the lines.
      local cached
      if cached=$(node_cache_load "$dpath" "$argv") && [ -n "$cached" ]; then
        local head_line; head_line=$(printf '%s' "$cached" | head -1)
        level_ts=$(printf '%s' "$head_line" | cut -d$'\x1f' -f1)
        rc=$(printf '%s' "$head_line" | cut -d$'\x1f' -f2)
        case "$level_ts" in ''|*[!0-9]*) level_ts=0 ;; esac
        case "$rc" in ''|*[!0-9]*) rc=2 ;; esac
        out=$(printf '%s' "$cached" | tail -n +2)
        [ "$rc" -eq 0 ] && parse_items "$out"
      fi
      node_job_start "$dpath" "$argv"
      # Nothing cached: there is no frame to read while it loads, so wait for
      # this one — but say so, since a cold level on a slow client is a
      # couple of seconds of otherwise blank screen.
      if [ "${#d_disp[@]}" -eq 0 ] && [ "$level_ts" -eq 0 ]; then
        printf '\033[2J\033[H'
        printf '%s%s — %s%s\n\n' "$B" "$dname" "${st_title[$depth]}" "$R"
        printf '  %sloading…%s\n' "$DIM" "$R"
        if [ -n "$node_pid" ]; then
          while ! node_job_ready; do board_tick >/dev/null; sleep 1; done
          node_job_finish
        else
          # No temp file to hand the background job, so do it in the
          # foreground rather than wait on a job that was never started.
          # shellcheck disable=SC2086
          node_text=$(drill_fetch "$dpath" $argv); node_rc=$?
        fi
        node_cache_save "$dpath" "$argv" "$node_rc" "$node_text"
        rc="$node_rc"; out="$node_text"; level_ts=$(date +%s)
        [ "$rc" -eq 0 ] && parse_items "$out"
      fi
    fi

    local n="${#d_disp[@]}" sel="${st_sel[$depth]}"
    [ "$n" -gt 0 ] && [ "$sel" -ge "$n" ] && sel=$((n - 1))
    local redraw=true key age_sig="" new_sig="" stage=""

    while true; do
      if $redraw; then
        n="${#d_disp[@]}"
        [ "$n" -gt 0 ] && [ "$sel" -ge "$n" ] && sel=$((n - 1))
        [ "$sel" -lt 0 ] && sel=0
        local h=$(( $(term_rows) - 7 )); [ "$h" -lt 5 ] && h=5
        local w; w=$(term_cols)
        printf '\033[2J\033[H'
        # Breadcrumb: the project, then every level down to here, so you can
        # see how deep you are without popping back out to find out. The age
        # rides on the end of it — this pane may be a cached answer from
        # minutes ago, and it says so rather than looking live.
        local crumb="${B}${dname}${R}" lvl
        for ((lvl = 0; lvl < ${#st_title[@]}; lvl++)); do
          crumb="$crumb ${DIM}›${R} ${st_title[$lvl]}"
        done
        local tint; tint=$(age_color "$level_ts")
        crumb="$crumb   ${tint}$(age_phrase "$level_ts")${R}"
        [ -n "$node_pid" ] && crumb="$crumb ${DIM}⌛${R}"
        printf '%s\n\n' "$crumb"

        if [ "$n" -eq 0 ]; then
          # Either the node is legitimately empty (rc 1 — no running workers,
          # no open gates) or this client's harness is older than the drill
          # script (rc 2, or lv-exec.sh's own complaint). Either way the
          # answer is a message, not a blank pane you have to guess at.
          if [ "$rc" -eq 1 ]; then
            printf '  %snothing here right now%s\n' "$DIM" "$R"
          else
            printf '%s\n' "$out" | head -10 | sed 's/^/  /'
            printf '\n  %sif this says lv-tray-drill.sh is unknown, that client needs a newer harness%s\n' "$DIM" "$R"
          fi
        else
          local view_top=0
          [ "$sel" -ge "$h" ] && view_top=$(( sel - h + 1 ))
          local a
          for ((a = view_top; a < n && a < view_top + h; a++)); do
            local marker="  " style=""
            case "${d_kind[$a]}" in
              list) marker=" ›" ;;
              log)  marker=" ▸"; style="$GRN" ;;
              file|text) marker=" ·" ;;
              *)    marker="  "; style="$DIM" ;;
            esac
            if [ "$a" -eq "$sel" ]; then
              printf '%s%s %s%s\n' "$REV" "$marker" "${d_disp[$a]:0:$((w - 4))}" "$R"
            else
              printf '%s%s %s%s\n' "$style" "$marker" "${d_disp[$a]:0:$((w - 4))}" "$R"
            fi
          done
          [ "$n" -gt "$h" ] && printf '\n  %s%s of %s%s\n' "$DIM" "$((sel + 1))" "$n" "$R"
        fi
        stage=$(level_stage "$argv")
        $is_rows && [ -z "$stage" ] && [ "$n" -gt 0 ] && stage=$(level_stage "${d_targ[$sel]:-}")
        printf '\n%s↑/↓ move, enter open, esc back, r refresh, t %s, d daemon, a actions, m main%s\n' \
          "$DIM" "$([ -n "$stage" ] && echo "/lv-$stage" || echo attend)" "$R"
        redraw=false
        age_sig=$(age_bucket "$level_ts")
      fi

      # A one-second poll rather than a blocking read: it is what lets a
      # background level fetch land under the frame, keeps the portfolio
      # behind this screen refreshing (board_tick), and lets the pane's own
      # age darken while you look at it.
      read_key key 1
      # stdin closed — leave rather than spin on an EOF that will not change.
      if $key_eof; then node_job_cancel; st_title=(); st_argv=(); st_sel=(); break; fi
      if [ "$key_rc" -ne 0 ]; then
        board_tick >/dev/null
        if node_job_ready; then
          node_job_finish
          node_cache_save "$dpath" "$argv" "$node_rc" "$node_text"
          rc="$node_rc"; out="$node_text"; level_ts=$(date +%s)
          d_disp=(); d_kind=(); d_targ=()
          [ "$rc" -eq 0 ] && parse_items "$out"
          redraw=true
          continue
        fi
        if $is_rows && ridx=$(idx_of_path "$dpath"); then
          # The rows level is a view of the grid, and the grid just may have
          # moved underneath it.
          local fresh; fresh=$(drill_rows_lines "$ridx")
          if [ "$fresh" != "$out" ] || [ "${f_ts[$ridx]:-0}" != "$level_ts" ]; then
            out="$fresh"; level_ts="${f_ts[$ridx]:-0}"
            parse_items "$out"; redraw=true; continue
          fi
        fi
        new_sig=$(age_bucket "$level_ts")
        [ "$new_sig" != "$age_sig" ] && redraw=true
        continue
      fi
      case "$key" in
        $'\x1b[A'|k) [ "$n" -gt 0 ] && sel=$(( (sel - 1 + n) % n )); redraw=true ;;
        $'\x1b[B'|j) [ "$n" -gt 0 ] && sel=$(( (sel + 1) % n )); redraw=true ;;
        r)
          # An explicit refresh skips the cache — it is the one case where
          # "what it said last time" is precisely not the answer wanted.
          # Lowercase only: `R` is resume-the-stopped-daemons everywhere else
          # on this board, and a key cannot mean two things one level apart.
          st_sel[$depth]="$sel"
          node_job_cancel
          if $is_rows; then
            board_tick >/dev/null
          else
            rm -f "$(node_cache_file "$dpath" "$argv")" 2>/dev/null
          fi
          break ;;
        $'\x1b[D'|$'\x1b'|b|B)
          st_sel[$depth]="$sel"
          node_job_cancel
          unset 'st_title[$depth]' 'st_argv[$depth]' 'st_sel[$depth]'
          break ;;
        m|M)
          node_job_cancel
          to_main=true
          break ;;
        ''|$'\n'|$'\x1b[C')
          [ "$n" -gt 0 ] || { redraw=true; continue; }
          st_sel[$depth]="$sel"
          case "${d_kind[$sel]}" in
            list)
              # The services row has no node in lv-tray-drill.sh: it is this
              # script's own screen, so open that instead of pushing a level.
              if [ "${d_targ[$sel]}" = "row services" ]; then
                services_screen "$dpath"; $to_main && { node_job_cancel; break; }
                redraw=true; continue
              fi
              node_job_cancel
              st_title+=("${d_disp[$sel]}"); st_argv+=("${d_targ[$sel]}"); st_sel+=(0)
              break ;;
            log)  view_file "${dname} — ${d_disp[$sel]}" "${d_targ[$sel]}" yes "$dpath"; redraw=true ;;
            file) view_file "${dname} — ${d_disp[$sel]}" "${d_targ[$sel]}" no "$dpath";  redraw=true ;;
            text)
              # shellcheck disable=SC2086
              drill_fetch "$dpath" ${d_targ[$sel]} > "$body_file" 2>&1
              view_file "${dname} — ${d_disp[$sel]}" "$body_file" no "$dpath"
              redraw=true ;;
            *) : ;;
          esac ;;
        t|T)
          st_sel[$depth]="$sel"
          node_job_cancel
          # A release or deploy level is ABOUT the promotion, not the plans it
          # lists, so `t` runs the promotion skill itself: /lv-release or
          # /lv-deploy answers its own RELEASE/DEPLOY gate, where /lv-attend
          # only answers one already open (coordinator LVI-021).
          if [ -n "$stage" ]; then
            skill_session "$dpath" "lv-$stage"
          else
            attend_session "$dpath" "$(attend_id "${d_targ[$sel]:-}" "$argv" "${st_argv[*]}")"
          fi
          # Answering a gate moves the plan, so what this level lists is stale.
          $is_rows || rm -f "$(node_cache_file "$dpath" "$argv")" 2>/dev/null
          break ;;
        *)
          if board_action_key "$key" "$dpath"; then
            # An action changed what this level is a view of — a daemon just
            # started has workers this list does not list yet — so leave the
            # level and come back to it cache-free, exactly as `r` does,
            # rather than repainting the answer from before the action.
            st_sel[$depth]="$sel"
            node_job_cancel
            $is_rows || rm -f "$(node_cache_file "$dpath" "$argv")" 2>/dev/null
            break
          fi ;;
      esac
      # m in a log opened from here, or in the project menu (a).
      if $to_main; then node_job_cancel; break; fi
    done
    # m, or a Claude session run from here, directly (t) or from the project
    # menu (a): leave every level, not just this one.
    if $to_main; then st_title=(); st_argv=(); st_sel=(); fi
  done
  node_job_cancel
  rm -f "$body_file"
}

# refresh_all_fields — re-fetch every project's numbers in place. Unlike
# collect_all this does NOT rebuild or re-sort the arrays, so the caller's
# index keeps pointing at the project it was pointing at — which is the whole
# reason it exists: a portfolio-wide action run from inside project_menu must
# not shuffle the menu out from under itself.
refresh_all_fields() {
  local k
  if collector_refresh all && snapshot_apply_in_place; then return 0; fi
  for k in "${!names[@]}"; do apply_record "$(fetch_one "${paths[$k]}")" "$k"; done
}

# pm_action <index> <action> — run one project_menu action. Split out of the
# menu so the arrow-driven Enter and the digit shortcut dispatch through the
# same table instead of two hand-kept copies that drift apart (they did: the
# digits were a literal 1-6 that would not have grown with the list).
pm_action() {
  local i="$1"
  case "$2" in
    0) toggle_daemon "$i" ;;
    1) sweep_now "$i" ;;
    2) kill_all "$i" ;;
    3) tail_events "$i" ;;
    4) show_gates "$i" ;;
    5) drill_browse "$i" "rows" "@rows" ;;
    # Portfolio-wide, not this project — the same pair the picker offers on
    # 's'/'R', repeated here because this menu is where a daemon gets turned
    # on and off, and "now stop the rest of them" is the next thought.
    # Both touch every project's daemon, so every column's numbers are stale
    # afterwards, not just this one's.
    6) suspend_all; refresh_all_fields ;;
    7) resume_suspended; refresh_all_fields ;;
    # Start a promotion by hand (coordinator LVI-021). The skill claims RELEASE or
    # DEPLOY first, so a daemon already running it makes the session stand
    # down rather than race it. Both move plans, so the numbers are stale.
    8) skill_session "${paths[$i]}" lv-release; refresh_one "$i" ;;
    9) skill_session "${paths[$i]}" lv-deploy;  refresh_one "$i" ;;
    # Past the digit row: `g` in both menus, and a line in the daemon's.
    10) regress_now "$i" ;;
    # The daemon menu's feedback line, for a project that declares intake.
    11) feedback_now "$i" ;;
  esac
}

# project_menu <index> — act on one project: toggle its daemon, run one
# sweep, kill everything live, tail its events, or list what's gated, plus
# the portfolio-wide stop-all/resume pair.
# Up/Down (or j/k) move a highlighted action, Enter runs it; the digit
# still runs that action directly, for muscle memory from before this was
# arrow-driven.
project_menu() {
  local i="$1" key sub=0
  local -a actions=(
    "toggle daemon" "run one sweep now" "kill daemon + all live workers"
    "tail recent events" "list gated plans"
    "open rows, items and logs"
    "stop ALL daemons (whole portfolio)" "resume the daemons that were stopped"
    "start /lv-release" "start /lv-deploy"
  )
  local n_actions="${#actions[@]}"
  while true; do
    printf '\033[2J\033[H'
    printf '%s%s%s  %s%s%s\n' "$B" "${names[$i]}" "$R" "$DIM" "${paths[$i]}" "$R"
    if [ "${statuses[$i]}" != "ok" ]; then
      printf '  status: %s — orchestrator unreachable\n' "${statuses[$i]}"
      printf '  b) back   m) main\n'
      read_key key
      $key_eof && return
      [ "$key_rc" -eq 0 ] || continue
      case "$key" in ''|b|B|$'\x1b') return ;; m|M) to_main=true; return ;; esac
      continue
    fi

    actions[0]="$([ "${f_daemon[$i]}" = "running" ] && echo "stop daemon" || echo "start daemon")"
    local su=""
    su=$(surge_until_of "$i") && su="   surge: x2 until $(date -r "$su" "+%a %H:%M" 2>/dev/null || date -d "@$su" "+%a %H:%M") (u ends it)" || su="   (u surge)"
    printf '  daemon: %s   running: %s   gates: %s%s\n\n' \
      "${f_daemon[$i]}" "${f_running[$i]}" "${f_gates[$i]}" "$su"
    local a
    for a in "${!actions[@]}"; do
      if [ "$a" -eq "$sub" ]; then
        printf '  %s> %d) %s%s\n' "$REV" "$(( (a + 1) % 10 ))" "${actions[$a]}" "$R"
      else
        printf '    %d) %s\n' "$(( (a + 1) % 10 ))" "${actions[$a]}"
      fi
    done
    printf '  b) back   m) main\n\n  arrows + enter, a digit, b or m   %s(d daemon, s stop all, R resume — same keys as the board; g full regression)%s\n' \
      "$DIM" "$R"

    read_key key
    $key_eof && return
    [ "$key_rc" -eq 0 ] || continue
    case "$key" in
      $'\x1b[A') sub=$(( (sub - 1 + n_actions) % n_actions )) ;;
      $'\x1b[B') sub=$(( (sub + 1) % n_actions )) ;;
      ''|$'\n')
        # The browser paints and clears its own screens, so it is the one
        # action that must NOT be followed by a "press any key" prompt on
        # top of the menu it already redrew.
        pm_action "$i" "$sub"
        $to_main && return
        # 5, 8 and 9 hand the screen to something that ends on its own prompt.
        case "$sub" in 5|8|9) continue ;; esac
        printf '\n  (press any key to continue) '; read_key key ;;
      [0-9])
        # 0 is the tenth action, the way a keyboard's digit row reads.
        local pick=$(( key == 0 ? 9 : key - 1 ))
        [ "$pick" -lt "$n_actions" ] || continue
        pm_action "$i" "$pick"
        $to_main && return
        case "$pick" in 5|8|9) continue ;; esac
        printf '\n  (press any key to continue) '; read_key key ;;
      b|B|$'\x1b') return ;;
      m|M) to_main=true; return ;;
      # The board's own action letters, on the numbered actions that already do
      # the same thing: `d` is action 1, `s`/`R` are 7 and 8. `a` is not one of
      # them — this IS the action menu — so it falls through to nothing rather
      # than opening a second copy of itself.
      d|D) pm_action "$i" 0; printf '\n  (press any key to continue) '; read_key key ;;
      u)   surge_toggle "$i"; printf '\n  (press any key to continue) '; read_key key ;;
      s|S) pm_action "$i" 6; printf '\n  (press any key to continue) '; read_key key ;;
      R)   pm_action "$i" 7; printf '\n  (press any key to continue) '; read_key key ;;
      g)   pm_action "$i" 10; printf '\n  (press any key to continue) '; read_key key ;;
      *) : ;;
    esac
  done
}

# daemon_menu <index> — what Enter on a daemon cell opens: the actions that are
# about the daemon itself, a subset of project_menu's, run through pm_action so
# the two cannot drift. "open its logs" is the drill the daemon row used to open
# directly. Same keys as project_menu: arrows + Enter, a digit, b or Esc, m.
daemon_menu() {
  local i="$1" key sub=0 a pick
  local -a acts=(0 1 2 3 daemon-logs 10)
  local -a labels=("" "run one sweep now" "kill daemon + all live workers" "tail recent events" "open its logs" "run the full regression now (g)")
  # Tester feedback is swept hourly by the daemon; this line runs it now.
  # Last, so the digits above it keep meaning what they meant.
  if has_intake "$i"; then
    acts+=(11); labels+=("run the feedback sweep now (f)")
  fi
  local n="${#acts[@]}"
  while true; do
    printf '\033[2J\033[H'
    printf '%s%s%s / daemon  %s%s%s\n' "$B" "${names[$i]}" "$R" "$DIM" "${paths[$i]}" "$R"
    if [ "${statuses[$i]}" != "ok" ]; then
      printf '  status: %s — orchestrator unreachable\n  b) back   m) main\n' "${statuses[$i]}"
      read_key key
      $key_eof && return
      [ "$key_rc" -eq 0 ] || continue
      case "$key" in ''|b|B|$'\x1b') return ;; m|M) to_main=true; return ;; esac
      continue
    fi
    labels[0]="$([ "${f_daemon[$i]}" = "running" ] && echo "stop daemon" || echo "start daemon")"
    printf '  daemon: %s   running: %s\n\n' "${f_daemon[$i]}" "${f_running[$i]}"
    for a in "${!labels[@]}"; do
      if [ "$a" -eq "$sub" ]; then printf '  %s> %d) %s%s\n' "$REV" "$((a + 1))" "${labels[$a]}" "$R"
      else printf '    %d) %s\n' "$((a + 1))" "${labels[$a]}"; fi
    done
    printf '  b) back   m) main\n\n  arrows + enter, a digit, b or m\n'

    read_key key
    $key_eof && return
    [ "$key_rc" -eq 0 ] || continue
    pick=""
    case "$key" in
      $'\x1b[A') sub=$(( (sub - 1 + n) % n )) ;;
      $'\x1b[B') sub=$(( (sub + 1) % n )) ;;
      ''|$'\n') pick="$sub" ;;
      [1-9]) [ "$key" -le "$n" ] && pick=$((key - 1)) ;;
      d|D) pick=0 ;;
      g) pick=5 ;;
      f|F) [ "$n" -gt 6 ] && pick=6 ;;
      b|B|$'\x1b') return ;;
      m|M) to_main=true; return ;;
    esac
    [ -n "$pick" ] || continue
    if [ "${acts[$pick]}" = daemon-logs ]; then
      # The browser paints its own screens and ends on Esc; no prompt on top.
      drill_browse "$i" "daemon" "row daemon"
      $to_main && return
      continue
    fi
    pm_action "$i" "${acts[$pick]}"
    printf '\n  (press any key to continue) '; read_key key
  done
}

# board_action_key <key> <project_path> — the grid's own action keys, honoured
# at every level below it.
#
# The grid offers `d` (toggle that project's daemon), `a` (its action menu) and
# the portfolio-wide `s`/`R` pair. Those used to exist only on the grid, so
# noticing from two levels down a drill that a daemon should be off meant
# Esc, Esc, d — and the actions a level is *about* were the ones you could not
# reach from it: the daemon row's own drill listed the daemon's logs and had no
# way to stop it. Every level that reads a keyboard routes through here first,
# so the keys mean the same thing wherever they are pressed.
#
# Takes the project's PATH, not an array index, for the same reason
# drill_browse does: a background refresh re-sorts the arrays underneath an
# open level, and the index that was right when the level opened is not
# necessarily right now.
#
# Returns 0 when it handled the key — the caller should assume the screen is
# gone and repaint — and 1 when the key is not one of these.
# level_stage <argv> — `release` or `deploy` when a drill argv is that grid
# row, empty otherwise. The two rows are the promotions, and the keys that act
# on a promotion (t) need to know they are on one.
level_stage() {
  case "${1:-}" in
    "row release") echo release ;;
    "row deploy")  echo deploy ;;
  esac
}

# attend_id <text...> — the first plan, bug or brief id in the text, if any.
attend_id() {
  printf '%s\n' "$*" | grep -oE "($LV_WORK_RE)-[0-9]+" | head -1
}

# rack_session_note — appended to the system prompt of every Claude session
# the board opens (LVI-064). The board is suspended while that session runs and
# the operator gets back to it only by ending the session, so the session has
# to know it is a short detour, not the operator's working terminal: a suite, a
# deploy or a multi-step change run from here strands them away from the
# board until it finishes.
#
# A promotion skill is the exception (LVI-070): /lv-release and /lv-deploy are
# opened from a release or deploy cell to run the promotion, suite and all, so
# "do not start a deploy" told them not to do the one job they were opened for.
# `rack_session_note task <skill>` says the skill IS the task instead.
rack_session_note() {
  if [ "${1:-}" = task ]; then
    cat <<NOTE
You were opened from the coordinator's rack (lv-rack) to run /${2:-the skill}.
That skill IS your task: the operator opened this session for it, so run it
to completion, including the test suites, merges and deploy steps it calls
for. Do not hand it off to another session or write a prompt for one instead.
The rack is suspended while you run; when the skill is finished, tell the
operator they can exit to return to the rack.
NOTE
    return 0
  fi
  cat <<'NOTE'
You were opened from the coordinator's rack (lv-rack), and you are TEMPORARY.
The rack is suspended while you run, and the operator gets back to it only by
ending this session. So keep it short: answer, make the small change, and hand
back. Do not start anything long-running here: a full test suite, a deploy, a
daemon, a sweep, or a change of more than a few steps. For anything like that,
write a ready-to-paste prompt for a dedicated session (the project directory
it should run in, and the task in full, since that session starts with none of
this context). On macOS, offer to open it yourself in a new Terminal window
with osascript. Then tell the operator they can exit to return to the rack.
NOTE
}

# skill_session <path> <lv-skill> [<arg>] — hand the terminal to an
# interactive Claude session in that project on /<lv-skill> (its wf- name on a
# 13.x client), and take it back when it exits.
skill_session() {
  local path="$1" skill="$2" arg="${3:-}" k
  local cmd="${LV_ATTEND_CMD:-${WF_ATTEND_CMD:-claude}}"
  printf '\033[?25h\033[2J\033[H'
  printf '%s/%s%s %s%s\n\n' "$B" "$skill" "$R" "$(basename "$path")" "${arg:+ — $arg}"
  if ! command -v "$cmd" >/dev/null 2>&1; then
    printf '  %s%s not found on PATH%s\n' "$DIM" "$cmd" "$R"
  else
    [ -d "$path/.claude/skills/$skill" ] || skill="wf-${skill#lv-}"
    local note
    case "$skill" in
      lv-release|lv-deploy|wf-release|wf-deploy) note=$(rack_session_note task "$skill") ;;
      *) note=$(rack_session_note) ;;
    esac
    ( cd "$path" && "$cmd" "/$skill${arg:+ $arg}" --append-system-prompt "$note" ) || true
  fi
  printf '\n  (press any key to return to the board) '; read_key k
  back_to_board=true; to_main=true
}

# chat_session <path> — a fresh interactive Claude session in <path>, with no
# first message, so it is ready for whatever the operator types (LVI-063). The
# board's `c` opens one in the highlighted project, `C` in the coordinator.
chat_session() {
  local path="$1" k
  local cmd="${LV_ATTEND_CMD:-${WF_ATTEND_CMD:-claude}}"
  printf '\033[?25h\033[2J\033[H'
  printf '%sclaude%s %s %s— exit to return to the board%s\n\n' "$B" "$R" "$(basename "$path")" "$DIM" "$R"
  if [ ! -d "$path" ]; then
    printf '  %sno directory at %s%s\n' "$DIM" "$path" "$R"
  elif ! command -v "$cmd" >/dev/null 2>&1; then
    printf '  %s%s not found on PATH%s\n' "$DIM" "$cmd" "$R"
  else
    ( cd "$path" && "$cmd" --append-system-prompt "$(rack_session_note)" ) || true
  fi
  printf '\n  (press any key to return to the board) '; read_key k
}

# attend_session <path> [<ID>] — skill_session on /lv-attend.
attend_session() { skill_session "$1" lv-attend "${2:-}"; }

board_action_key() {
  local key="$1" path="${2:-}" i="" k
  case "$key" in
    d|D|a|A|s|S|R) ;;
    *) return 1 ;;
  esac
  printf '\033[?25h'
  case "$key" in
    d|D|a|A)
      if i=$(idx_of_path "$path"); then
        case "$key" in
          d|D) daemon_toggle_screen "$i"
               printf '\n  (press any key to continue) '; read_key k ;;
          # The menu paints and clears its own screens and ends on `b`, so it
          # needs no prompt of its own on top of them.
          a|A) project_menu "$i" ;;
        esac
      else
        printf '\033[2J\033[H  %sthat project is no longer in the project registry%s\n' "$DIM" "$R"
        printf '\n  (press any key to continue) '; read_key k
      fi ;;
    s|S) printf '\033[2J\033[H'; suspend_all; refresh_all_fields
         printf '\n  (press any key to continue) '; read_key k ;;
    R)   printf '\033[2J\033[H'; resume_suspended; refresh_all_fields
         printf '\n  (press any key to continue) '; read_key k ;;
  esac
  return 0
}

# menu_loop — top-level "pick a project" prompt. Only reached when both
# stdin and stdout are a real terminal (see the call site below): a piped
# or redirected invocation gets the board and exits, same as before this
# existed.
menu_loop() {
  local choice i
  while true; do
    printf '\n%sselect a project%s (1-%d), %sr%s refresh, %ss%s stop all daemons, %sR%s resume, %sz%s on/dormant, %sv%s services, %sU%s deploy library, %sW%s sweep library, %s%s%s %s:\n' \
      "$B" "$R" "${#names[@]}" "$B" "$R" "$B" "$R" "$B" "$R" "$B" "$R" "$B" "$R" "$B" "$R" "$B" "$R" \
      "$B" "$($watch_mode && echo m || echo q)" "$R" "$($watch_mode && echo main || echo quit)"
    for i in "${!names[@]}"; do
      printf '  %d) %s\n' "$((i + 1))" "${names[$i]}"
    done
    printf '> '
    IFS= read -r choice || break
    case "$choice" in
      '') break ;;
      # Under --watch this picker is a screen below the board, so it leaves
      # on m like the rest; without --watch it IS the main screen, and q quits.
      m|M) $watch_mode && break; echo "  not a valid choice" ;;
      q|Q) $watch_mode && { echo "  not a valid choice"; continue; }; break ;;
      r) printf '\033[2J\033[H'; render ;;
      s) suspend_all; printf '\n  (press enter to continue) '; IFS= read -r _
         printf '\033[2J\033[H'; render ;;
      R) resume_suspended; printf '\n  (press enter to continue) '; IFS= read -r _
         printf '\033[2J\033[H'; render ;;
      z) dormant_screen
         if $to_main; then $watch_mode && break; to_main=false; fi
         printf '\033[2J\033[H'; render ;;
      v) services_screen
         if $to_main; then $watch_mode && break; to_main=false; fi
         printf '\033[2J\033[H'; render ;;
      h) hosts_screen
         if $to_main; then $watch_mode && break; to_main=false; fi
         printf '\033[2J\033[H'; render ;;
      U) printf '\033[2J\033[H'; deploy_library; printf '\n  (press enter to continue) '; IFS= read -r _
         printf '\033[2J\033[H'; render ;;
      W) printf '\033[2J\033[H'; sweep_library; printf '\n  (press enter to continue) '; IFS= read -r _
         printf '\033[2J\033[H'; render ;;
      *)
        if [[ "$choice" =~ ^[0-9]+$ ]] && [ "$choice" -ge 1 ] && [ "$choice" -le "${#names[@]}" ]; then
          project_menu "$((choice - 1))"
          # Under --watch the board is the main screen, so m and a finished
          # Claude session go back to it; without --watch this picker is the
          # main screen, and render below already collects fresh.
          if $to_main; then
            $watch_mode && break
            to_main=false; back_to_board=false
          fi
          printf '\033[2J\033[H'; render
        else
          echo "  not a valid choice"
        fi
        ;;
    esac
  done
}

# reload_now — a synchronous, blocking collect_all + render. Used for the
# cases where fresh data is actually expected before continuing (right
# after a menu action changed something) rather than merely convenient —
# unlike the poll loop below, there is no stale frame worth showing here.
reload_now() {
  # Any background refresh in flight is now stale AND in the way: its results
  # are older than the collect below, and leaving `refreshing` true means the
  # poll loop never starts another one — the board silently stops updating
  # from here on. Long pauses make that easy to hit (a log open in the
  # drill-down for a minute), so the in-flight job is dropped, not awaited.
  if [ -n "$refresh_pid" ]; then
    kill "$refresh_pid" 2>/dev/null
    wait "$refresh_pid" 2>/dev/null
    [ -n "$refresh_file" ] && rm -f "$refresh_file"
    refresh_pid=""; refresh_file=""; refreshing=false
  fi
  collect_all
  compute_shown
  next_refresh_at=$(( $(date +%s) + watch_secs ))
  render_frame
}

# resume_board — come back to the grid from something that owned the screen
# (the drill browser, the project menu, the project picker). Repaints from the
# snapshot already in memory and asks for a refresh on the next tick; it does
# NOT collect.
#
# This is the whole difference between Esc feeling instant and Esc feeling
# like a wall. reload_now shells into every client before it will draw
# anything, which is seconds of blank screen for data that is, at worst, one
# poll old — and while the browser was open, board_tick has very likely
# refreshed it already. The cases that genuinely need fresh numbers before
# continuing (a menu action that just changed something) call refresh_one for
# the one project they touched, which is immediate and exact.
#
# Back from a Claude session it is a real refresh, not just a request: a
# collect already in flight started before the session moved anything, so it
# is dropped (as reload_now does) and next_refresh_at=0 starts a new one on
# the first tick, behind the repainted grid.
resume_board() {
  to_main=false
  if $back_to_board; then
    back_to_board=false
    $USE_COLLECTOR && collector_request all
    if [ -n "$refresh_pid" ]; then
      kill "$refresh_pid" 2>/dev/null
      wait "$refresh_pid" 2>/dev/null
      [ -n "$refresh_file" ] && rm -f "$refresh_file"
      refresh_pid=""; refresh_file=""; refreshing=false
    fi
  fi
  printf '\033[2J\033[?25l'
  prev_lines=()
  compute_shown
  next_refresh_at=0
  render_frame
}

# ── Suspend / resume every daemon ───────────────────────────────────────

# each_project — project paths from the registry, one per line. collect()
# reads the same file, but suspend/resume has to work when a client's
# lv-tray.sh cannot run at all, so it takes the list directly and never
# shells into a client just to find out what is deployed.
each_project() {
  [ -f "$DEPLOYMENTS" ] || return 0
  local p
  while IFS= read -r p || [ -n "$p" ]; do
    [[ -z "$p" || "$p" == \#* ]] && continue
    is_coordinator "$p" && continue
    printf '%s\n' "$p"
  done < "$DEPLOYMENTS"
}

# scan_projects — the projects the grid collects: each_project minus the
# dormant ones, except a dormant project whose daemon is live (always on) and
# everything under --include-dormant. collect() and the background refresh both read this,
# so the hide is one rule, not two loops that can drift.
# surge_project <path> [lv-surge.sh args] — start (or with --off end) a surge
# in that project, through its own harness (the coordinator's LVI-080).
surge_project() {
  local p="$1"; shift
  if ! has_harness "$p"; then
    printf '  %s: no harness — skipped\n' "$(basename "$p")"; return 1
  fi
  printf '  %s: ' "$(basename "$p")"
  (cd "$p" && hx lv-surge.sh --by "operator (rack)" "$@" 2>&1) | sed 's/^lv-surge: //'
  return "${PIPESTATUS[0]}"
}

# surge_until_of <index> — the epoch that project's surge lapses at, from its
# `lv-tray.sh --fields` line; fails when none is in force (or it has lapsed
# since the line was collected). An older client emits no key: no surge.
surge_until_of() {
  local u
  u=$(printf '%s' "${f_tray[$1]:-}" | tr '\t' '\n' | sed -n 's/^surge=//p' | head -1)
  [[ "$u" =~ ^[0-9]+$ ]] && [ "$u" -gt "$(date +%s)" ] || return 1
  printf '%s' "$u"
}

# surge_toggle <index> — the board's `u`: start a 24h surge in the highlighted
# project, or end the one in force.
surge_toggle() {
  local i="$1"
  printf '\033[2J\033[H%s%s%s  %s%s%s\n\n' "$B" "${names[$i]}" "$R" "$DIM" "${paths[$i]}" "$R"
  if surge_until_of "$i" >/dev/null; then surge_project "${paths[$i]}" --off
  else surge_project "${paths[$i]}"; fi
  refresh_one "$i"
}

scan_projects() {
  local p
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    if ! $include_dormant && is_dormant "$p" && ! daemon_alive "$p"; then continue; fi
    printf '%s\n' "$p"
  done <<< "$(each_project)"
}

# is_dormant <project_path> — is it in the coordinator's dormant set?
is_dormant() { [ -f "$DORMANT_STATE" ] && grep -qxF -- "$1" "$DORMANT_STATE"; }

# resolve_project <name|path> — the registry path it names, by exact path or
# by basename. Fails (and prints nothing) for anything not in the registry,
# so --sleep cannot record a typo that then silently matches nothing.
resolve_project() {
  local want="$1" p
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    if [ "$p" = "$want" ] || [ "$(basename "$p")" = "$want" ]; then printf '%s\n' "$p"; return 0; fi
  done <<< "$(each_project)"
  return 1
}

# set_dormant <project_path> <on|off> — put a project to sleep or wake it.
# Sleeping is refused (exit 3) while its daemon is live: a running pipeline is
# always on. Written through a temp-and-rename, like the suspend record.
set_dormant() {
  local p="$1" want="$2" tmp
  if [ "$want" = on ] && daemon_alive "$p"; then
    printf '  %s: daemon running — always on; stop it first\n' "$(basename "$p")"
    return 3
  fi
  mkdir -p "$(dirname "$DORMANT_STATE")" 2>/dev/null || true
  tmp=$(mktemp "${TMPDIR:-/tmp}/lv-rack-dormant.XXXXXX") || return 1
  [ -f "$DORMANT_STATE" ] && grep -vxF -- "$p" "$DORMANT_STATE" > "$tmp"
  [ "$want" = on ] && printf '%s\n' "$p" >> "$tmp"
  if [ -s "$tmp" ]; then sort -u "$tmp" > "$DORMANT_STATE"; else rm -f "$DORMANT_STATE"; fi
  rm -f "$tmp"
  if [ "$want" = on ]; then printf '  %s: dormant\n' "$(basename "$p")"
  else printf '  %s: on\n' "$(basename "$p")"; fi
}

# stop_and_sleep <project_path> — stop its daemon, wait for the pidfile to clear, then
# make it dormant. A daemon that will not stop leaves the project on and says so.
stop_and_sleep() {
  local p="$1"
  if has_harness "$p"; then (cd "$p" && hx lv-orchestrate.sh --stop >/dev/null 2>&1) || true; fi
  if ! wait_until_stopped "$p"; then
    printf '  %s%s: daemon still live — left on%s\n' "$RED" "$(basename "$p")" "$R"
    return 3
  fi
  set_dormant "$p" on
}

# dormant_state <project_path> — what the toggle list shows for it: `always on`
# (daemon live), `dormant`, or `on`.
dormant_state() {
  if daemon_alive "$1"; then echo "always on"
  elif is_dormant "$1"; then echo "dormant"
  else echo "on"; fi
}

# list_dormant — every registered project and its state, for --dormant.
list_dormant() {
  local p
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    printf '%-24s %s\n' "$(basename "$p")" "$(dormant_state "$p")"
  done <<< "$(each_project)"
}

# dormant_screen — the list behind `z`: every registered project, Up/Down to
# move, Space or Enter to toggle, Esc to leave, m for the main screen. Returns 0 when something
# changed, so the caller knows the grid's column set is now wrong.
dormant_screen() {
  local -a ps=(); local p key sel=0 changed=1 msg="" k st c
  while IFS= read -r p; do [ -n "$p" ] && ps+=("$p"); done <<< "$(each_project)"
  if [ "${#ps[@]}" -eq 0 ]; then
    printf '\033[2J\033[H  %sthe project registry is empty%s\n' "$DIM" "$R"
    printf '\n  (press any key to continue) '; read_key key
    return 1
  fi
  while true; do
    printf '\033[2J\033[H%sPROJECTS ON THE BOARD%s  %s↑↓ move · space toggle · esc back · m main%s\n\n' "$B" "$R" "$DIM" "$R"
    for k in "${!ps[@]}"; do
      st=$(dormant_state "${ps[$k]}")
      case "$st" in on) c="$GRN" ;; dormant) c="$DIM" ;; *) c="$YEL" ;; esac
      if [ "$k" -eq "$sel" ]; then printf '  %s> %-24s%s %s%s%s\n' "$REV" "$(basename "${ps[$k]}")" "$R" "$c" "$st" "$R"
      else printf '    %-24s %s%s%s\n' "$(basename "${ps[$k]}")" "$c" "$st" "$R"; fi
    done
    [ -n "$msg" ] && printf '\n%s\n' "$msg"
    msg=""
    read_key key
    $key_eof && break
    case "$key" in
      $'\x1b[A'|k) sel=$(( (sel - 1 + ${#ps[@]}) % ${#ps[@]} )) ;;
      $'\x1b[B'|j) sel=$(( (sel + 1) % ${#ps[@]} )) ;;
      ' '|''|$'\n')
        p="${ps[$sel]}"
        # Putting a project to sleep while its daemon runs is refused, so offer the stop
        # here rather than send the operator to the grid's `d` and back.
        if ! is_dormant "$p" && daemon_alive "$p"; then
          printf '\n  %s: daemon running — stop it and make it dormant? [y/N] ' "$(basename "$p")"
          read_key key
          case "$key" in
            y|Y) printf '\n  stopping %s…\n' "$(basename "$p")"; msg=$(stop_and_sleep "$p") ;;
            *)   msg="  $(basename "$p"): left on" ;;
          esac
        elif is_dormant "$p"; then msg=$(set_dormant "$p" off); else msg=$(set_dormant "$p" on); fi
        # set_dormant's refusal is an answer, not a change.
        [ "$(dormant_state "$p")" = "always on" ] || changed=0 ;;
      $'\x1b') break ;;
      m|M) to_main=true; break ;;
    esac
  done
  return "$changed"
}

# ── Services: what each project runs on this machine ────────────────────
#
# A project declares its long-running things (a web container and its tunnel, a worker
# watching a folder) under `services:` in levain.yml, and its launchers leave a beacon while
# they run (lv-services.sh). `v` on the board, or --services, lists every project's, with the
# checkout each one runs from: a worker started from a feature worktree shows as that branch,
# flagged, instead of as nothing. Like the grid, every fact comes from one call to the
# project's own `lv-services.sh status`; this file knows no service by name.

# sv_counts <project_path> — "<declared> <up>": how many services its levain.yml declares, and
# how many distinct ones are up. The board asks on every frame, so the manifest is read once
# per collect (SVC_KEY/SVC_VAL), and with it each health: URL is probed once — a service the
# project's daemon or a terminal started has no beacon, yet answers, and `v` calls it up. Per
# frame the rest is builtins: a glob and kill -0. A detached record (pid 0) counts as up until
# `v` or --services probes it and removes it.
SVC_KEY=(); SVC_VAL=()
# sv_manifest <project_path> — "<declared>\t<slug>\t<ids up by health>": the half of
# sv_counts that reads levain.yml and curls each health: URL. The collector runs it inside
# fetch_one, so the snapshot carries it (field `services`) and a board never probes; a board
# with no snapshot behind it still runs it here, once per collect.
sv_manifest() {
  local p="$1" k v rest probed="" hid hurl code
  v=$(awk -v base="$(basename "$p")" '
      /^project_slug:/ { s=$0; sub(/^project_slug:[ \t]*/, "", s); gsub(/["\047]/, "", s); sub(/[ \t]*#.*$/, "", s); slug=s }
      /^[^ #]/ { insv = ($0 ~ /^services:[ \t]*$/) ; next }
      insv && /^  [A-Za-z0-9_-]+:/ { n++; cur=$1; sub(/:$/, "", cur) }
      insv && /^    health:/ { h=$0; sub(/^    health:[ \t]*/, "", h); sub(/[ \t]+#.*$/, "", h); gsub(/["\047]/, "", h)
                             if (h != "") hs = hs " " cur "=" h }
      END { if (slug == "") slug = base; printf "%d\t%s\t%s", n, slug, hs }' "$p/levain.yml" 2>/dev/null)
  [ -n "$v" ] || v="0"$'\t'"$(basename "$p")"$'\t'
  rest="${v#*$'\t'}"
  for k in ${rest#*$'\t'}; do
    hid="${k%%=*}"; hurl="${k#*=}"
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time "${LV_SERVICES_PROBE_SECS:-1}" "$hurl" 2>/dev/null || true)
    [ "${code:-0}" -ge 200 ] 2>/dev/null && [ "$code" -lt 500 ] && probed="$probed $hid"
  done
  v="${v%%$'\t'*}"$'\t'"${rest%%$'\t'*}"$'\t'"$probed"
  printf '%s' "$v"
}

sv_counts() {
  local p="$1" k v="" decl dir f pid id seen=" " up=0 rest slug probed=""
  for k in "${!SVC_KEY[@]}"; do [ "${SVC_KEY[$k]}" = "$p" ] && { v="${SVC_VAL[$k]}"; break; }; done
  if [ -z "$v" ]; then
    # The snapshot's probe first, when the collector took one for this project.
    for k in "${!paths[@]}"; do [ "${paths[$k]}" = "$p" ] && { v="${f_svc[$k]:-}"; break; }; done
    [ -n "$v" ] || v=$(sv_manifest "$p")
    SVC_KEY+=("$p"); SVC_VAL+=("$v")
  fi
  decl="${v%%$'\t'*}"; rest="${v#*$'\t'}"; slug="${rest%%$'\t'*}"; probed="${rest#*$'\t'}"
  for id in $probed; do up=$((up + 1)); seen="$seen$id "; done
  dir="${LV_SERVICES_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/levain/services}/$slug"
  for f in "$dir"/*.rec; do
    [ -e "$f" ] || continue
    f="${f##*/}"; f="${f%.rec}"; pid="${f##*.}"; id="${f%.*}"
    case "$seen" in *" $id "*) continue ;; esac
    if [ "$pid" = 0 ] || kill -0 "$pid" 2>/dev/null; then up=$((up + 1)); seen="$seen$id "; fi
  done
  printf '%s %s\n' "$decl" "$up"
}

sv_reset() {
  SV_P=(); SV_NAME=(); SV_ID=(); SV_STATE=(); SV_DETAIL=(); SV_CO=(); SV_BRANCH=(); SV_COMMIT=(); SV_SINCE=(); SV_FLAGS=(); SV_URL=()
  SV_PST=(); SV_PAGE=(); SV_SUM=(); SV_CTL=(); SV_REP=()
}

# sv_collect [project_path] — every project's services, or only that one's. Fields 11-15 are
# progress (the coordinator's LVI-052) and throttle (LVI-041); an older harness prints none,
# which reads as `-`.
sv_collect() {
  local only="${1:-}" p out id st de co br cm si pid fl url pst pag sum ctl rep
  sv_reset
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    [ -z "$only" ] || [ "$p" = "$only" ] || continue
    has_harness "$p" || continue
    out=$(cd "$p" && hx lv-services.sh status 2>/dev/null) || continue
    while IFS=$'\t' read -r id st de co br cm si pid fl url pst pag sum ctl rep; do
      [ -n "$id" ] || continue
      SV_P+=("$p"); SV_NAME+=("$(basename "$p")"); SV_ID+=("$id"); SV_STATE+=("$st"); SV_DETAIL+=("$de")
      SV_CO+=("$co"); SV_BRANCH+=("$br"); SV_COMMIT+=("$cm"); SV_SINCE+=("$si"); SV_FLAGS+=("$fl"); SV_URL+=("${url:--}")
      SV_PST+=("${pst:--}"); SV_PAGE+=("${pag:--}"); SV_SUM+=("${sum:--}"); SV_CTL+=("${ctl:--}"); SV_REP+=("${rep:--}")
    done <<< "$out"
  done <<< "$(each_project)"
}

# sv_has_more <i> — does the service declare progress: or throttle:, so there is a drill?
sv_has_more() { [ "${SV_PST[$1]:--}" != - ] || [ "${SV_CTL[$1]:--}" != - ]; }

# sv_refresh_progress — re-read only the progress and throttle facts, for the services that have
# them: no health probe, so a poll tick costs a file read per such service, not a curl timeout.
sv_refresh_progress() {
  local i facts pst pag sum ctl rep
  for i in "${!SV_ID[@]}"; do
    sv_has_more "$i" || continue
    facts=$(cd "${SV_P[$i]}" && hx lv-services.sh progress "${SV_ID[$i]}" 2>/dev/null | sed -n '2p')
    [ -n "$facts" ] || continue
    IFS=$'\t' read -r pst pag sum ctl rep <<< "$facts"
    SV_PST[$i]="${pst:--}"; SV_PAGE[$i]="${pag:--}"; SV_SUM[$i]="${sum:--}"; SV_CTL[$i]="${ctl:--}"; SV_REP[$i]="${rep:--}"
  done
}

# sv_ctl_tag <control state> — the throttle's word for the row, nothing while it runs.
sv_ctl_tag() {
  case "$1" in
    pause) printf '%s⏸ paused%s ' "$YEL" "$R" ;;
    stop-for-day) printf '%s⏹ stopped for the day%s ' "$YEL" "$R" ;;
    unreadable) printf '%scontrol file unreadable%s ' "$RED" "$R" ;;
  esac
}

# sv_prog_text <i> [width] — the progress cell: the throttle's tag, then the summary, dim when
# it is stale (older than heartbeat:). Width 0 or none means no limit.
sv_prog_text() {
  local i="$1" w="${2:-0}" t="" c=""
  case "${SV_PST[$i]:--}" in
    -) ;;
    missing) t="no progress yet"; c="$DIM" ;;
    unreadable) t="progress unreadable"; c="$DIM" ;;
    stale) t="${SV_SUM[$i]} ($(sv_age "${SV_PAGE[$i]}") old)"; c="$DIM" ;;
    undated) t="${SV_SUM[$i]} (undated)"; c="$DIM" ;;
    *) t="${SV_SUM[$i]}" ;;
  esac
  [ "$t" = - ] && t=""
  [ "$w" -gt 1 ] 2>/dev/null && [ "${#t}" -gt "$w" ] && t="${t:0:$((w - 1))}…"
  printf '%s%s%s%s' "$(sv_ctl_tag "${SV_CTL[$i]:--}")" "$c" "$t" "$R"
}

# SV_PW — the width left for the progress cell beside the row; under 20, it goes on a line of its
# own beneath. 0 is unlimited (--plain, a pipe).
SV_PW=0
# SV_NW — 0 for the wide table (118 columns), else the window's width: the row is
# then cut to it, and the selected service's address goes under the list.
SV_NW=0
sv_width() {
  local cols
  SV_NW=0
  if $plain || [ ! -t 1 ]; then SV_PW=0; return; fi
  cols=$(term_cols); SV_PW=$(( cols - 118 ))
  [ "$cols" -ge 118 ] || SV_NW="$cols"
  [ "$SV_PW" -ge 20 ] || SV_PW=$(( -(cols - 10) ))
}

# sv_state <i> — state and detail, short: "up", "up homehost", "down".
sv_state() {
  local st="${SV_STATE[$1]}" de="${SV_DETAIL[$1]}" n="" host=""
  case "$de" in *' on '*) host=" ${de##* on }"; de="${de%% on *}" ;; esac
  case "$de" in *' containers') n="${de%% *}"; de="" ;; -|200|000) de="" ;; esac
  # How many containers matters when it is more than the one expected.
  [ "${n:-0}" -gt 1 ] 2>/dev/null && de="$n ctr"
  [ "$st" = down ] && host=""
  printf '%s%s%s' "$st" "${de:+ $de}" "$host"
}

# sv_cut <var> <width> <text>
sv_cut() {
  local t="$3"
  [ "${#t}" -gt "$2" ] && t="${t:0:$(( $2 - 1 ))}…"
  printf -v "$1" '%-*s' "$2" "$t"
}

# sv_narrow <i> <selected> — the row at SV_NW columns: name, id, state, where, since.
sv_narrow() {
  local i="$1" a b c d where room
  room=$(( SV_NW - 4 - 15 - 13 - 17 - 5 )); [ "$room" -ge 6 ] || room=6
  sv_cut a 14 "${SV_NAME[$i]}"; sv_cut b 12 "${SV_ID[$i]}"; sv_cut c 16 "$(sv_state "$i")"
  where=$(sv_where "$i"); [ "$where" = - ] && where=""
  sv_cut d "$room" "$where"
  local since; since=$(sv_age "${SV_SINCE[$i]}"); [ "$since" = - ] && since=""
  if $2; then printf '  %s> %s %s%s ' "$REV" "$a" "$b" "$R"; else printf '    %s %s ' "$a" "$b"; fi
  printf '%s%s%s %s %s\n' "$(sv_color "${SV_STATE[$i]}")" "$c" "$R" "$d" "$since"
}

# sv_about <i> — what the selected service is: its label:, address and needs:, which
# the table has no room for. "bridge-dev" alone does not say it is the model bridge.
sv_about() {
  local i="$1" t lab need id url="${SV_URL[$1]:--}" j st
  t=$(awk -v id="${SV_ID[$i]}" '
      /^[^ #]/ { insv = ($0 ~ /^services:[ \t]*$/); next }
      insv && /^  [A-Za-z0-9_-]+:/ { cur=$1; sub(/:$/, "", cur) }
      insv && cur == id && /^    (label|needs):/ {
        k=$1; v=$0; sub(/^    [a-z]+:[ \t]*/, "", v)
        if (v ~ /^"/) { sub(/^"/, "", v); sub(/".*$/, "", v) } else sub(/[ \t]+#.*$/, "", v)
        if (k == "label:") l=v; else n=v }
      END { print l; print n }' "${SV_P[$i]}/levain.yml" 2>/dev/null)
  lab="${t%%$'\n'*}"; need=""; case "$t" in *$'\n'*) need="${t#*$'\n'}" ;; esac
  t="${B}${SV_ID[$i]}${R}${lab:+: $lab}"
  [ "$url" = - ] || t="$t · $url"
  for id in $need; do
    st="?"; for j in "${!SV_ID[@]}"; do [ "${SV_P[$j]}" = "${SV_P[$i]}" ] && [ "${SV_ID[$j]}" = "$id" ] && st="${SV_STATE[$j]}"; done
    t="$t · needs $id ($(sv_color "$st")$st$R)"
  done
  wrap_text "$(term_cols)" 2 ' · ' "$t"
}

sv_age() {
  local s="$1"
  case "$s" in ''|-) echo - ;; *)
    if [ "$s" -lt 60 ]; then echo "${s}s"; elif [ "$s" -lt 3600 ]; then echo "$((s / 60))m"
    elif [ "$s" -lt 86400 ]; then echo "$((s / 3600))h"; else echo "$((s / 86400))d"; fi ;;
  esac
}

# sv_where <i> — main @commit, or the branch it runs from, flagged.
sv_where() {
  local i="$1" fl="${SV_FLAGS[$1]}" w behind=""
  [ "${SV_CO[$i]}" = - ] && { echo -; return; }
  case ",$fl," in *,offmain,*) w="${SV_BRANCH[$i]#feature/} ⚠" ;; *) w="main @${SV_COMMIT[$i]}" ;; esac
  case ",$fl," in *,behind=*) behind="${fl##*behind=}"; behind="${behind%%,*}"; w="$w, behind $behind" ;; esac
  echo "$w"
}

sv_color() {
  case "$1" in up) printf '%s' "$GRN" ;; stale) printf '%s' "$YEL" ;; *) printf '%s' "$DIM" ;; esac
}

sv_line() { # sv_line <i> <selected:true|false>
  local i="$1" c state prog="" below=""
  c=$(sv_color "${SV_STATE[$i]}")
  state="${SV_STATE[$i]} ${SV_DETAIL[$i]}"; [ "${SV_DETAIL[$i]}" = - ] && state="${SV_STATE[$i]}"
  [ "$SV_PW" -eq 0 ] || sv_cut state 14 "$(sv_state "$i")"
  if sv_has_more "$i"; then
    if [ "$SV_PW" -lt 0 ]; then below=$(sv_prog_text "$i" $(( -SV_PW ))); else prog=$(sv_prog_text "$i" "$SV_PW"); fi
  fi
  if [ "$SV_NW" -gt 0 ]; then sv_narrow "$i" "$2"
  elif $2; then printf '  %s> %-16s %-12s%s %s%-14s%s %-34s %-6s %-26s %s\n' "$REV" "${SV_NAME[$i]}" "${SV_ID[$i]}" "$R" "$c" "$state" "$R" "$(sv_where "$i")" "$(sv_age "${SV_SINCE[$i]}")" "${SV_URL[$i]:--}" "$prog"
  else printf '    %-16s %-12s %s%-14s%s %-34s %-6s %-26s %s\n' "${SV_NAME[$i]}" "${SV_ID[$i]}" "$c" "$state" "$R" "$(sv_where "$i")" "$(sv_age "${SV_SINCE[$i]}")" "${SV_URL[$i]:--}" "$prog"; fi
  [ -z "$below" ] || printf '      ↳ %s\n' "$below"
}

sv_header() {
  if [ "$SV_NW" -gt 0 ]; then
    printf '    %s%-14s %-12s %-16s %-*s %s%s\n' "$B" PROJECT SERVICE STATE $(( SV_NW > 60 ? SV_NW - 54 : 6 )) FROM UP "$R"
    return
  fi
  printf '    %s%-16s %-12s %-14s %-34s %-6s %-26s %s%s\n' "$B" PROJECT SERVICE STATE CHECKOUT SINCE URL PROGRESS "$R"
}

sv_table() {
  local i
  if [ "${#SV_ID[@]}" -eq 0 ]; then
    printf '  %sno project declares services: in levain.yml%s\n' "$DIM" "$R"; return 0
  fi
  sv_width
  sv_header
  for i in "${!SV_ID[@]}"; do sv_line "$i" false; done
}

# sv_do <i> <lv-services args...> — one quick action in that project; its output becomes the
# screen's note instead of a screen of its own.
sv_do() {
  local i="$1" out rc; shift
  out=$(cd "${SV_P[$i]}" && hx lv-services.sh "$@" 2>&1); rc=$?
  out="${out%%$'\n'*}"
  if [ "$rc" -eq 0 ]; then SV_NOTE="${GRN}${out}${R}"; else SV_NOTE="${RED}${out:-lv-services.sh $1 failed (exit $rc)}${R}"; fi
  return "$rc"
}

# sv_toggle_pause <i> — pause a throttled service, or resume a paused (or stopped-for-the-day) one.
sv_toggle_pause() {
  local i="$1"
  case "${SV_CTL[$i]:--}" in
    -) SV_NOTE="${DIM}${SV_ID[$i]} declares no throttle:${R}"; return 1 ;;
    pause|stop-for-day) sv_do "$i" throttle "${SV_ID[$i]}" resume ;;
    *) sv_do "$i" throttle "${SV_ID[$i]}" pause ;;
  esac
}

# sv_set_value <i> — choose one of the throttle's declared keys, then type its new value.
sv_set_value() {
  local i="$1" line n choice val; local -a keys=() vals=()
  while IFS=$'\t' read -r line val _; do
    case "$line" in ''|control|state|updatedAt) continue ;; esac
    keys+=("$line"); vals+=("$val")
  done <<< "$(cd "${SV_P[$i]}" && hx lv-services.sh throttle "${SV_ID[$i]}" show 2>/dev/null)"
  [ "${#keys[@]}" -gt 0 ] || { SV_NOTE="${DIM}${SV_ID[$i]} declares no throttle: values${R}"; return 0; }
  printf '\033[2J\033[H%sTHROTTLE %s / %s%s\n\n' "$B" "${SV_NAME[$i]}" "${SV_ID[$i]}" "$R"
  for n in "${!keys[@]}"; do printf '  %d) %-14s %s\n' "$((n + 1))" "${keys[$n]}" "${vals[$n]}"; done
  printf '\n  number, or enter to cancel: '
  printf '\033[?25h'; IFS= read -r choice || return 0
  [[ "$choice" =~ ^[0-9]+$ ]] && [ "$choice" -ge 1 ] && [ "$choice" -le "${#keys[@]}" ] || return 0
  printf '  new %s (now %s), or enter to cancel: ' "${keys[$((choice - 1))]}" "${vals[$((choice - 1))]}"
  IFS= read -r val || return 0
  [ -n "$val" ] || return 0
  sv_do "$i" throttle "${SV_ID[$i]}" set "${keys[$((choice - 1))]}" "$val"
}

# sv_detail <i> — one service's progress and throttle, re-read every two seconds: the summary,
# the detail lines, how old they are, and the throttle as the control file and the manifest set
# it. p pause/resume · d stop for the day · s set a value · l follow its log · esc back.
sv_detail() {
  local i="$1" key prog thr pfile facts pst pag sum ctl rep line k v src n=0
  SV_NOTE=""
  while true; do
    prog=$(cd "${SV_P[$i]}" && hx lv-services.sh progress "${SV_ID[$i]}" 2>/dev/null)
    thr=""; [ "${SV_CTL[$i]:--}" != - ] && thr=$(cd "${SV_P[$i]}" && hx lv-services.sh throttle "${SV_ID[$i]}" show 2>/dev/null)
    pfile=$(sed -n 's/^file\t//p' <<< "$prog" | head -1)
    facts=$(sed -n '2p' <<< "$prog")
    IFS=$'\t' read -r pst pag sum ctl rep <<< "$facts"
    SV_PST[$i]="${pst:--}"; SV_PAGE[$i]="${pag:--}"; SV_SUM[$i]="${sum:--}"; SV_CTL[$i]="${ctl:--}"; SV_REP[$i]="${rep:--}"
    printf '\033[2J\033[H%s%s / %s%s  %s' "$B" "${SV_NAME[$i]}" "${SV_ID[$i]}" "$R" "$(sv_color "${SV_STATE[$i]}")${SV_STATE[$i]}${R}"
    printf '  %s%s · l log · esc back · m main%s\n\n' "$DIM" "$([ "${SV_CTL[$i]}" != - ] && echo 'p pause/resume · d stop for the day · s set a value')" "$R"
    if [ "${SV_PST[$i]}" != - ]; then
      printf '  %sPROGRESS%s  %s%s%s\n' "$B" "$R" "$DIM" "${pfile:--}" "$R"
      case "${SV_PST[$i]}" in
        missing)    printf '    %sno progress yet: the file is not there%s\n' "$DIM" "$R" ;;
        unreadable) printf '    %sthe file does not parse as a JSON object%s\n' "$DIM" "$R" ;;
        *)
          printf '    %s\n' "$(sv_prog_text "$i")"
          case "${SV_PST[$i]}" in
            stale)   printf '    %supdated %s ago, longer than its heartbeat:%s\n' "$DIM" "$(sv_age "${SV_PAGE[$i]}")" "$R" ;;
            undated) printf '    %sno readable updatedAt%s\n' "$DIM" "$R" ;;
            *)       printf '    %supdated %s ago%s\n' "$DIM" "$(sv_age "${SV_PAGE[$i]}")" "$R" ;;
          esac
          [ "${SV_REP[$i]}" != - ] && printf '    %sit reports:%s %s\n' "$DIM" "$R" "${SV_REP[$i]}"
          n=0
          while IFS= read -r line; do
            [ "$n" -eq 0 ] && printf '\n'
            n=$((n + 1)); printf '    %s\n' "$line"
          done < <(sed -n '3,$p' <<< "$prog")
          ;;
      esac
      printf '\n'
    fi
    if [ -n "$thr" ]; then
      printf '  %sTHROTTLE%s  %s%s%s\n' "$B" "$R" "$DIM" "$(sed -n 's/^control\t//p' <<< "$thr")" "$R"
      while IFS=$'\t' read -r k v src; do
        case "$k" in ''|control) continue ;; esac
        if [ "$k" = state ]; then printf '    %-14s %s%s%s %s(%s)%s\n' "$k" "$( [ "$v" = run ] && echo "$GRN" || echo "$YEL")" "$v" "$R" "$DIM" "$src" "$R"
        else printf '    %-14s %s %s(%s)%s\n' "$k" "$v" "$DIM" "$src" "$R"; fi
      done <<< "$thr"
    fi
    [ -n "$SV_NOTE" ] && printf '\n  %s\n' "$SV_NOTE"
    read_key key 2
    $key_eof && return 0
    [ "$key_rc" -eq 0 ] || continue
    SV_NOTE=""
    case "$key" in
      p|P) sv_toggle_pause "$i" ;;
      d|D) [ "${SV_CTL[$i]}" != - ] && sv_do "$i" throttle "${SV_ID[$i]}" stop-for-day ;;
      s|S) [ "${SV_CTL[$i]}" != - ] && sv_set_value "$i" ;;
      l|L) sv_do "$i" log "${SV_ID[$i]}" ;;
      $'\x1b'|$'\x1b[D'|b) return 0 ;;
      m|M) to_main=true; return 0 ;;
    esac
  done
}

# sv_run <i> <lv-services args...> — one action, in that project, then wait for a key.
sv_run() {
  local i="$1" k; shift
  printf '\033[2J\033[H'
  (cd "${SV_P[$i]}" && hx lv-services.sh "$@") || true
  printf '\n  (press any key to continue) '; read_key k
}

# sv_pick_worktree <i> — choose a checkout, then start from it.
sv_pick_worktree() {
  local i="$1" line n choice; local -a wts=()
  while IFS= read -r line; do [ -n "$line" ] && wts+=("$line"); done \
    <<< "$(cd "${SV_P[$i]}" && hx lv-services.sh worktrees 2>/dev/null)"
  printf '\033[2J\033[H%sSTART %s / %s FROM%s\n\n' "$B" "${SV_NAME[$i]}" "${SV_ID[$i]}" "$R"
  for n in "${!wts[@]}"; do printf '  %d) %-28s %s\n' "$((n + 1))" "${wts[$n]#*$'\t'}" "${wts[$n]%%$'\t'*}"; done
  printf '\n  number, or enter to cancel: '
  printf '\033[?25h'; IFS= read -r choice || return 0
  [[ "$choice" =~ ^[0-9]+$ ]] && [ "$choice" -ge 1 ] && [ "$choice" -le "${#wts[@]}" ] || return 0
  sv_run "$i" start "${SV_ID[$i]}" --checkout "${wts[$((choice - 1))]%%$'\t'*}"
}

# sv_copy <text> — onto the clipboard: LV_CLIPBOARD (a command reading stdin), else pbcopy,
# wl-copy or xclip. Fails when none is there.
sv_copy() {
  local c="${LV_CLIPBOARD:-}"
  if [ -z "$c" ]; then
    for c in pbcopy wl-copy "xclip -selection clipboard" ""; do
      [ -n "$c" ] && command -v "${c%% *}" >/dev/null 2>&1 && break
    done
  fi
  [ -n "$c" ] || return 1
  printf '%s' "$1" | $c 2>/dev/null
}

# services_screen [project_path] — the list behind `v`, or behind Enter on one project's
# services cell, scoped to that project (`v` there widens it to every project).
# ↑↓ move, enter copy the service's URL (or, with none, open its progress), i its progress and
# throttle (sv_detail), p pause or resume a throttled one, u start from main, w start from a
# worktree, x stop, l follow a detached start's log, o the project's own console, r refresh,
# esc back, m main. Every five seconds without a key, the progress and throttle cells are
# re-read (sv_refresh_progress); the rest waits for r.
# sv_rows <i> — the rows sv_line takes: two when progress goes underneath.
sv_rows() { if [ "$SV_PW" -lt 0 ] && sv_has_more "$1"; then echo 2; else echo 1; fi; }

services_screen() {
  local only="${1:-}" key sel=0 i n title widen="" note="" head about room first used hidden
  printf '\033[2J\033[H  %scollecting services…%s\n' "$DIM" "$R"
  sv_collect "$only"
  while true; do
    n="${#SV_ID[@]}"
    title="SERVICES"; widen=""
    [ -n "$only" ] && { title="SERVICES — $(basename "$only")"; widen=" · v all projects"; }
    head=$(wrap_text "$(term_cols)" 0 ' · ' "$B$title$R  ${DIM}↑↓ move · enter copy url · i progress · p pause/resume · u start · w start from a worktree · x stop · l log · o console · r refresh$widen · esc back · m main")
    printf '\033[2J\033[H\033[?7l%s\n\n' "$head"
    if [ "$n" -eq 0 ]; then
      if [ -n "$only" ]; then printf '  %s%s declares no services: in levain.yml%s\n' "$DIM" "$(basename "$only")" "$R"
      else printf '  %sno project declares services: in levain.yml%s\n' "$DIM" "$R"; fi
    else
      sv_width
      sv_header
      [ "$sel" -lt "$n" ] || sel=0
      about=$(sv_about "$sel")
      # As many rows as the window has left, moved so the selected one is on it.
      room=$(( $(term_rows) - $(wc -l <<< "$head") - $(wc -l <<< "$about") - 7 )); [ "$room" -ge 3 ] || room=3
      first=$sel; used=$(sv_rows "$sel")
      while [ "$first" -gt 0 ] && [ $(( used + $(sv_rows $((first - 1))) )) -le "$room" ]; do first=$((first - 1)); used=$((used + $(sv_rows "$first"))); done
      used=0; hidden=$first
      for ((i = first; i < n; i++)); do
        used=$((used + $(sv_rows "$i")))
        [ "$used" -le "$room" ] || [ "$i" -le "$sel" ] || { hidden=$((hidden + n - i)); break; }
        if [ "$i" -eq "$sel" ]; then sv_line "$i" true; else sv_line "$i" false; fi
      done
      if [ "$hidden" -gt 0 ]; then printf '    %s%s more, ↑↓ to reach them%s\n' "$DIM" "$hidden" "$R"; else printf '\n'; fi
      printf '%s\n' "$about"
    fi
    [ -n "$note" ] && printf '\n  %s\n' "$note"
    note=""; printf '\033[?7h'
    # Polled, so a service's progress keeps moving while the list is open.
    read_key key 5
    $key_eof && break
    if [ "$key_rc" -ne 0 ]; then sv_refresh_progress; continue; fi
    case "$key" in
      i|I) [ "$n" -gt 0 ] && if sv_has_more "$sel"; then sv_detail "$sel"; $to_main && break; sv_collect "$only"
           else note="${DIM}${SV_ID[$sel]} declares no progress: or throttle:${R}"; fi ;;
      p|P) [ "$n" -gt 0 ] && { sv_toggle_pause "$sel"; note="$SV_NOTE"; sv_collect "$only"; } ;;
      l|L) [ "$n" -gt 0 ] && { sv_do "$sel" log "${SV_ID[$sel]}"; note="$SV_NOTE"; } ;;
      ''|$'\n') [ "$n" -gt 0 ] && case "${SV_URL[$sel]:--}" in
             -) if sv_has_more "$sel"; then sv_detail "$sel"; $to_main && break; sv_collect "$only"
                else note="${DIM}${SV_ID[$sel]} has no url: or health: to copy${R}"; fi ;;
             *) if sv_copy "${SV_URL[$sel]}"; then note="${GRN}copied${R} ${SV_URL[$sel]}"
                else note="${YEL}no clipboard tool${R} — ${SV_URL[$sel]}"; fi ;;
           esac ;;
      $'\x1b[A'|k) [ "$n" -gt 0 ] && sel=$(( (sel - 1 + n) % n )) ;;
      $'\x1b[B'|j) [ "$n" -gt 0 ] && sel=$(( (sel + 1) % n )) ;;
      u|U) [ "$n" -gt 0 ] && { sv_run "$sel" start "${SV_ID[$sel]}"; sv_collect "$only"; } ;;
      w|W) [ "$n" -gt 0 ] && { sv_pick_worktree "$sel"; sv_collect "$only"; } ;;
      x|X) [ "$n" -gt 0 ] && { sv_run "$sel" stop "${SV_ID[$sel]}"; sv_collect "$only"; } ;;
      o|O) [ "$n" -gt 0 ] && sv_run "$sel" console ;;
      r) printf '\033[2J\033[H  %scollecting services…%s\n' "$DIM" "$R"; sv_collect "$only" ;;
      v|V) [ -n "$only" ] && { only=""; sel=0; printf '\033[2J\033[H  %scollecting services…%s\n' "$DIM" "$R"; sv_collect; } ;;
      $'\x1b') break ;;
      m|M) to_main=true; break ;;
    esac
  done
  return 0
}

# ── Hosts ───────────────────────────────────────────────────────────────────
#
# The machines the owner runs things on (a home server: is it up, is its disk unlocked), and
# what can be done to each. The library knows no host: every fact and action comes from the
# `hosts` hook (hooks.default/hosts), which a pack answers. `h` on the board, or --hosts.
# Actions run in the rack's own terminal, so one may prompt (an SSH passphrase) — never under
# an agent, which has no terminal to answer from.

hk() { CLAUDE_PROJECT_DIR="$COORD_DIR" "$HERE/lv-hook.sh" hosts "$@"; }

HS_ID=(); HS_STATE=(); HS_SUM=()
hs_collect() {
  local out id st sum
  HS_ID=(); HS_STATE=(); HS_SUM=()
  out=$(hk list </dev/null 2>/dev/null) || return 0
  while IFS=$'\t' read -r id st sum; do
    [ -n "$id" ] || continue
    HS_ID+=("$id"); HS_STATE+=("${st:-down}"); HS_SUM+=("${sum:-}")
  done <<< "$out"
}

hs_color() {
  case "$1" in up) printf '%s' "$GRN" ;; locked|warn) printf '%s' "$YEL" ;; *) printf '%s' "$RED" ;; esac
}

hs_table() {
  local i
  if [ "${#HS_ID[@]}" -eq 0 ]; then
    printf '  %sno hosts — a pack answers the hosts hook (lv-hook.sh --which hosts)%s\n' "$DIM" "$R"; return 0
  fi
  for i in "${!HS_ID[@]}"; do
    printf '    %-16s %s%-8s%s %s\n' "${HS_ID[$i]}" "$(hs_color "${HS_STATE[$i]}")" "${HS_STATE[$i]}" "$R" "${HS_SUM[$i]}"
  done
}

# hosts_screen — ↑↓ pick a host; its detail lines and actions show under it, and each action's
# key runs it here. r refresh, esc back, m main.
hosts_screen() {
  local key sel=0 n i acts detail line k label md note="" ans
  printf '\033[2J\033[H  %sasking the hosts…%s\n' "$DIM" "$R"
  hs_collect
  while true; do
    n="${#HS_ID[@]}"
    [ "$sel" -lt "$n" ] || sel=0
    acts=""; detail=""
    if [ "$n" -gt 0 ]; then
      acts=$(hk actions "${HS_ID[$sel]}" </dev/null 2>/dev/null || true)
      detail=$(hk detail "${HS_ID[$sel]}" </dev/null 2>/dev/null || true)
    fi
    printf '\033[2J\033[H%sHOSTS%s  %s↑↓ move · r refresh · esc back · m main%s\n\n' "$B" "$R" "$DIM" "$R"
    if [ "$n" -eq 0 ]; then hs_table
    else
      for i in "${!HS_ID[@]}"; do
        if [ "$i" -eq "$sel" ]; then
          printf '  %s> %-16s%s %s%-8s%s %s\n' "$REV" "${HS_ID[$i]}" "$R" "$(hs_color "${HS_STATE[$i]}")" "${HS_STATE[$i]}" "$R" "${HS_SUM[$i]}"
        else
          printf '    %-16s %s%-8s%s %s\n' "${HS_ID[$i]}" "$(hs_color "${HS_STATE[$i]}")" "${HS_STATE[$i]}" "$R" "${HS_SUM[$i]}"
        fi
      done
      if [ -n "$detail" ]; then
        printf '\n'
        while IFS= read -r line; do printf '      %s%s%s\n' "$DIM" "$line" "$R"; done <<< "$detail"
      fi
      if [ -n "$acts" ]; then
        printf '\n  %s%s%s\n' "$B" "${HS_ID[$sel]}" "$R"
        while IFS=$'\t' read -r k label md; do
          [ -n "$k" ] && printf '    %s%s%s  %s%s\n' "$B" "$k" "$R" "$label" "$([ "$md" = confirm ] && printf ' %s(asks first)%s' "$DIM" "$R")"
        done <<< "$acts"
      fi
    fi
    [ -n "$note" ] && printf '\n  %s\n' "$note"
    note=""
    read_key key 30
    $key_eof && break
    if [ "$key_rc" -ne 0 ]; then hs_collect; continue; fi
    case "$key" in
      $'\x1b[A'|k) [ "$n" -gt 0 ] && sel=$(( (sel - 1 + n) % n )) ;;
      $'\x1b[B'|j) [ "$n" -gt 0 ] && sel=$(( (sel + 1) % n )) ;;
      r) printf '\033[2J\033[H  %sasking the hosts…%s\n' "$DIM" "$R"; hs_collect ;;
      $'\x1b') break ;;
      m|M) to_main=true; break ;;
      *)
        [ "$n" -gt 0 ] || continue
        md=$(printf '%s\n' "$acts" | awk -F'\t' -v k="$key" '$1 == k { print $3; exit }')
        label=$(printf '%s\n' "$acts" | awk -F'\t' -v k="$key" '$1 == k { print $2; exit }')
        [ -n "$label" ] || continue
        if [ -n "${CLAUDECODE:-}" ]; then note="${YEL}refused under an agent${R}: host actions run in the owner's terminal"; continue; fi
        printf '\033[?25h\033[2J\033[H%s%s%s — %s\n\n' "$B" "${HS_ID[$sel]}" "$R" "$label"
        if [ "$md" = confirm ]; then
          printf '  %s on %s? [y/N] ' "$label" "${HS_ID[$sel]}"; IFS= read -r ans
          case "$ans" in y|Y|yes) ;; *) note="${DIM}not done${R}"; continue ;; esac
        fi
        if hk run "${HS_ID[$sel]}" "$key"; then note="${GRN}done${R} $label"
        else note="${RED}failed${R} $label (exit $?)"; fi
        printf '\n  (press any key to continue) '; read_key key
        printf '\033[2J\033[H  %sasking the hosts…%s\n' "$DIM" "$R"; hs_collect ;;
    esac
  done
  return 0
}

# ── Dependencies (--deps, `g` live) ──────────────────────────────────────
# Who builds against whom, as each project's config declares it:
# `dependencies:` (what it builds against, where /lv-bug files) and
# `dependents:` (who /lv-dep-notify reaches). The two are hand-kept on
# opposite sides of each edge and nothing scans one from the other
# (lv-dep-notify.sh's header), so they drift; this view puts both sides next
# to each other and names every edge only one side declares.

# dp_list <project_path> <key> — the names in a top-level list key of that
# project's config, one per line: `- "name:/path"` items, read until the first
# line that is not an item, comment or blank. Same reading as wf_cfg_list,
# without its tie to the current checkout.
dp_list() {
  local cfg; lv_config_into cfg "$1"
  [ -f "$cfg" ] || return 0
  awk -v key="$2" '
    { line = $0; sub(/\r$/, "", line) }
    !on { if (line ~ "^" key ":[ \t]*(#.*)?$") on = 1; next }
    { probe = line; sub(/^[ \t]*/, "", probe) }
    probe == "" || probe ~ /^#/ { next }
    probe ~ /^- / {
      item = probe; sub(/^-[ \t]*/, "", item); sub(/[ \t]+#.*$/, "", item)
      gsub(/^["\047]|["\047]$/, "", item)
      sub(/:.*/, "", item)
      if (item != "") print item
      next
    }
    { exit }
  ' "$cfg"
}

# DP_NAME / DP_DEPS / DP_DEPTS: per registered project, its name and the
# space-separated names it lists under dependencies: and dependents:.
DP_NAME=(); DP_DEPS=(); DP_DEPTS=()
dp_collect() {
  local p
  DP_NAME=(); DP_DEPS=(); DP_DEPTS=()
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    DP_NAME+=("$(basename "$p")")
    DP_DEPS+=("$(dp_list "$p" dependencies | tr '\n' ' ' | sed 's/ $//')")
    DP_DEPTS+=("$(dp_list "$p" dependents | tr '\n' ' ' | sed 's/ $//')")
  done <<< "$(each_project)"
}

# dp_has <word> <space-separated list>
dp_has() { case " $2 " in *" $1 "*) return 0 ;; esac; return 1; }

# dp_idx <name> — its index in DP_NAME, or nothing.
dp_idx() { local i; for i in "${!DP_NAME[@]}"; do [ "${DP_NAME[$i]}" = "$1" ] && { echo "$i"; return 0; }; done; return 1; }

# dp_mismatches — one line per edge only one side declares, and per name that
# is not a registered project. Prints nothing when both sides agree.
dp_mismatches() {
  local i d j
  for i in "${!DP_NAME[@]}"; do
    for d in ${DP_DEPS[$i]}; do
      if ! j=$(dp_idx "$d"); then
        printf '%s depends on %s, which is not on the registry\n' "${DP_NAME[$i]}" "$d"
      elif ! dp_has "${DP_NAME[$i]}" "${DP_DEPTS[$j]}"; then
        printf '%s depends on %s but is missing from its dependents: — %s notices never reach it\n' "${DP_NAME[$i]}" "$d" "$d's"
      fi
    done
    for d in ${DP_DEPTS[$i]}; do
      if ! j=$(dp_idx "$d"); then
        printf '%s lists %s as a dependent, which is not on the registry\n' "${DP_NAME[$i]}" "$d"
      elif ! dp_has "${DP_NAME[$i]}" "${DP_DEPS[$j]}"; then
        printf '%s lists %s as a dependent, but %s does not declare it under dependencies:\n' "${DP_NAME[$i]}" "$d" "$d"
      fi
    done
  done
}

# dp_table — both directions per project, then the mismatches. Returns 3 when
# there are any, like --list-daemons does when daemons are live.
dp_table() {
  local i used mm
  if [ "${#DP_NAME[@]}" -eq 0 ]; then
    printf '  %sthe project registry is empty%s\n' "$DIM" "$R"; return 0
  fi
  printf '  %s%-20s %-34s %s%s\n' "$B" "PROJECT" "DEPENDS ON" "USED BY" "$R"
  for i in "${!DP_NAME[@]}"; do
    used=$(for j in "${!DP_NAME[@]}"; do dp_has "${DP_NAME[$i]}" "${DP_DEPS[$j]}" && printf '%s ' "${DP_NAME[$j]}"; done | sed 's/ $//')
    printf '  %-20s %-34s %s\n' "${DP_NAME[$i]}" "${DP_DEPS[$i]:--}" "${used:--}"
  done
  printf '  %sUSED BY is read from the other projects'"'"' dependencies:%s\n' "$DIM" "$R"
  mm=$(dp_mismatches)
  if [ -z "$mm" ]; then
    printf '\n  %sdependents: agrees with dependencies: everywhere%s\n' "$GRN" "$R"; return 0
  fi
  printf '\n  %sMISMATCHED (%d)%s\n' "$YEL" "$(printf '%s\n' "$mm" | wc -l | tr -d ' ')" "$R"
  while IFS= read -r i; do printf '    %s\n' "$i"; done <<< "$mm"
  return 3
}

# deps_screen — the table behind `g`. r refresh, esc back, m main.
deps_screen() {
  local key
  while true; do
    dp_collect
    printf '\033[2J\033[H%sDEPENDENCIES%s  %sr refresh · esc back · m main%s\n\n' "$B" "$R" "$DIM" "$R"
    dp_table || true
    read_key key
    $key_eof && break
    case "$key" in
      r|R) continue ;;
      m|M) to_main=true; break ;;
      *) break ;;
    esac
  done
}

# ── The project order (LVI-117) ─────────────────────────────────────────
# lv-order.sh owns the order, the boosts and the queue; the board only asks it.
# A frame never waits for the answer: a background run writes ORDER_CACHE every
# ORDER_SECS, and frames read the last one.
ORDER_CACHE="$CACHE_DIR/order.tsv"
ORDER_SECS="${LV_RACK_ORDER_SECS:-10}"
order_next=0
order_pid=""

order_run() {
  # A board on a registry of its own (the test seam) has an order of its own.
  local seam="${LV_DEPLOYMENTS:-${WF_DEPLOYMENTS:-}}"
  LV_DEPLOYMENTS="$seam" LV_ORDER_REGISTRY="$(cat "$DEPLOYMENTS" 2>/dev/null)" "$HERE/lv-order.sh" "$@"
}

order_fetch() {
  local tmp="$ORDER_CACHE.tmp.$$.$RANDOM"
  mkdir -p "$CACHE_DIR" 2>/dev/null
  if order_run --fields > "$tmp" 2>/dev/null; then mv -f "$tmp" "$ORDER_CACHE"; else rm -f "$tmp"; fi
}

# order_refresh [now] — ask again when due. `now` waits for the answer.
order_refresh() {
  local t; t=$(date +%s)
  if [ "${1:-}" = now ]; then order_fetch; order_next=$((t + ORDER_SECS)); return 0; fi
  [ "$t" -ge "$order_next" ] || return 0
  [ -n "$order_pid" ] && kill -0 "$order_pid" 2>/dev/null && return 0
  order_next=$((t + ORDER_SECS))
  order_fetch </dev/null >/dev/null 2>&1 &
  order_pid=$!
}

# order_cells <name> — "rank|queued|held" for one column, `-` for nothing:
# "#4 PLN-012^" (^ boosted), "2: 3 ahead 40m", "2 by you".
order_cells() {
  [ -f "$ORDER_CACHE" ] || { printf -- '-|-|-'; return 0; }
  awk -F'\t' -v n="$1" -v now="$(date +%s)" '
    $1 == "rank" && $3 == n { r = "#" $2 }
    $1 == "boost" && $2 == n && b == "" { b = $3 "^" }
    $1 == "queue" && $2 == n { if (!q++) { a = $3; t = now - $6 } }
    $1 == "held" && $2 == n { h++ }
    END {
      if (b != "") r = r (r == "" ? "" : " ") b
      w = t >= 5400 ? int((t + 1800) / 3600) "h" : int(t / 60) "m"
      printf "%s|%s|%s", (r == "" ? "-" : r), (q ? (q > 1 ? q ": " : "") a " ahead " w : "-"), (h ? h : "-")
    }' "$ORDER_CACHE"
}

# order_screen [name] — pick a project and it rises to number 1. Starts on the
# board's highlighted column.
order_screen() {
  local key at="${1:-}" cur=0 n i id note="" mark
  local -a on=()
  order_fetch
  while true; do
    on=(); while IFS= read -r id; do [ -n "$id" ] && on+=("$id"); done <<< "$(awk -F'\t' '$1 == "rank" { print $3 }' "$ORDER_CACHE" 2>/dev/null)"
    # No order yet: the board's own columns, so that a first pick can make one.
    [ "${#on[@]}" -gt 0 ] || on=(${names[@]+"${names[@]}"})
    n=${#on[@]}
    [ "$n" -gt 0 ] || return 0
    if [ -n "$at" ]; then for ((i = 0; i < n; i++)); do [ "${on[$i]}" = "$at" ] && cur=$i; done; at=""; fi
    [ "$cur" -lt "$n" ] || cur=$((n - 1))
    printf '\033[2J\033[H%sPROJECT ORDER%s  %swhose tests go first, on this machine%s\n' "$B" "$R" "$DIM" "$R"
    awk -F'\t' -v d="$DIM" -v r="$R" '$1 == "source" {
      if ($2 == "") s = "none set: deploy, release, then first come, first served"
      else if ($2 == "operator") s = "picked by you" ($3 == "differs" ? ", differs from your ranking (r goes back to it)" : "")
      else s = "from your ranking"
      printf "%s%s%s\n\n", d, s, r }' "$ORDER_CACHE" 2>/dev/null
    for ((i = 0; i < n; i++)); do
      mark="  "; [ "$i" -eq "$cur" ] && mark="> "
      printf '%s%s%2d  %-18s%s %s\n' "$([ "$i" -eq "$cur" ] && printf '%s' "$REV")" "$mark" "$((i + 1))" "${on[$i]}" "$R" \
        "$(awk -F'\t' -v n="${on[$i]}" '$1 == "boost" && $2 == n { printf "%s%s boosted", s, $3; s = ", " }' "$ORDER_CACHE" 2>/dev/null)"
    done
    awk -F'\t' -v now="$(date +%s)" -v B="$B" -v R="$R" '
      $1 == "queue" { q = q sprintf("  %-18s %-22s %s ahead, waited %dm%s\n", $2, $5, $3, (now - $6) / 60, ($7 == "" ? "" : " — " $7)) }
      $1 == "held"  { h = h sprintf("  %-18s %-10s by %s — %s\n", $2, $3, $4, substr($5, 1, 80)) }
      END { if (q != "") printf "\n%sQUEUED%s  clears by itself\n%s", B, R, q
            if (h != "") printf "\n%sHELD%s  until somebody releases it\n%s", B, R, h }' "$ORDER_CACHE" 2>/dev/null
    [ -n "$note" ] && printf '\n  %s\n' "$note"
    printf '\n  %sarrows pick · enter/t to the top · b boost a plan · x end a boost · r back to your ranking · esc back · m main%s\n' "$DIM" "$R"
    read_key key 10
    $key_eof && break
    [ "$key_rc" -eq 0 ] || { order_fetch; continue; }
    note=""
    case "$key" in
      $'\x1b[A') cur=$(( (cur - 1 + n) % n )) ;;
      $'\x1b[B') cur=$(( (cur + 1) % n )) ;;
      ''|$'\n'|t|T) at="${on[$cur]}"; note=$(order_run --top "$at" 2>&1 | tail -1); order_fetch ;;
      b|B|x|X)
        printf '\n  %s: which plan or bug (PLN-012), or enter to cancel: ' "${on[$cur]}"
        IFS= read -r id || break
        id=$(printf '%s' "$id" | tr -d '[:space:]' | tr '[:lower:]' '[:upper:]')
        [ -n "$id" ] || continue
        case "$key" in b|B) i=--boost ;; *) i=--unboost ;; esac
        note=$(order_run "$i" "${on[$cur]}" "$id" 2>&1 | tail -1); order_fetch ;;
      r|R) note=$(order_run --reset 2>&1 | tail -1); order_fetch ;;
      m|M) to_main=true; break ;;
      q|Q|$'\x1b') break ;;
    esac
  done
  order_next=0
}

# ── The machine (LVI-119) ────────────────────────────────────────────────
# lv-resources.sh measures; the collector keeps its one line fresh, so drawing
# a frame costs a file read.
RESOURCES_FILE="${XDG_CACHE_HOME:-$HOME/.cache}/levain/resources"

collector_resources() {   # <now> — every 15 seconds, in the background
  [ $(( $1 - ${resources_at:-0} )) -ge 15 ] || return 0
  resources_at=$1
  (cd "$COORD_DIR" 2>/dev/null && exec "$HERE/lv-resources.sh" save) </dev/null >/dev/null 2>&1 &
}

machine_line() {   # nothing when no collector has measured for two minutes
  local mt label value level c out=""
  [ -s "$RESOURCES_FILE" ] && mt=$(file_mtime "$RESOURCES_FILE") && [ $(( $(date +%s) - ${mt:-0} )) -lt 120 ] || return 0
  while IFS=$'\t' read -r label value level; do
    case "$level" in ok) c="$GRN" ;; warn) c="$YEL" ;; bad) c="$B$RED" ;; idle) c="$DIM" ;; *) continue ;; esac
    out="$out · $label $R$c$value$R$DIM"
  done < "$RESOURCES_FILE"
  [ -z "$out" ] || printf '%s%s (p)' "$DIM" "${out# · }"
}

machine_screen() {
  local key
  while true; do
    printf '\033[2J\033[H%sMACHINE%s  %swhat is running, and what test runs cost%s\n\n' "$B" "$R" "$DIM" "$R"
    (cd "$COORD_DIR" && "$HERE/lv-resources.sh") 2>&1
    printf '\n  %sgreen = fine · yellow = busy · red = in trouble · load and mem are used/total · quick = test runs of a few tests%s' "$DIM" "$R"
    printf '\n  %susual = half the runs are shorter · long = nine in ten are · refreshes every 10 s · any key back%s\n' "$DIM" "$R"
    read_key key 10
    $key_eof && break
    [ "$key_rc" -eq 0 ] || continue
    case "$key" in m|M) to_main=true ;; esac
    break
  done
}

# ── Follow-ups (LVI-120) ─────────────────────────────────────────────────
# lv-followup.sh owns them and its own watcher runs them; the board shows them
# and passes on what a person decides.
FOLLOWUP_DIR="${LV_FOLLOWUP_DIR:-$COORD_DIR/.claude/orchestrator/followups}"

followup_run() {
  local seam="${LV_DEPLOYMENTS:-${WF_DEPLOYMENTS:-}}"
  LV_COORD_DIR="$COORD_DIR" LV_FOLLOWUP_DIR="$FOLLOWUP_DIR" \
    LV_ORDER_REGISTRY="${LV_ORDER_REGISTRY:-${seam:+$(cat "$DEPLOYMENTS" 2>/dev/null)}}" "$HERE/lv-followup.sh" "$@"
}

# followup_ensure — the watcher starts itself with each follow-up; after a
# reboot nothing else would. Cheap: a file read unless one is due.
followup_ensure() {
  local w="" r=""
  [ -f "$FOLLOWUP_DIR/summary" ] && read -r w r _ < "$FOLLOWUP_DIR/summary"
  [ "$(( ${w:-0} + ${r:-0} ))" -gt 0 ] || return 0
  followup_run ensure </dev/null >/dev/null 2>&1 &
}

# dispatch_ensure — the same for the watch-only dispatcher trial (LVI-118).
dispatch_ensure() {
  [ -f "$COORD_DIR/.claude/orchestrator/dispatch-trial/on" ] || return 0
  LV_COORD_DIR="$COORD_DIR" "$HERE/lv-dispatch.sh" ensure </dev/null >/dev/null 2>&1 &
}

# followup_line — "follow-ups: 2 waiting · 1 needs you (f)", or nothing. From
# the summary file only: every frame draws it.
followup_line() {
  local w=0 r=0 q=0 f=0 out=""
  [ -f "$FOLLOWUP_DIR/summary" ] && read -r w r q f < "$FOLLOWUP_DIR/summary"
  [ "${q:-0}" -gt 0 ] && out="$out · ${YEL}$q needs you${R}${DIM}"
  [ "${f:-0}" -gt 0 ] && out="$out · ${RED}$f failed${R}${DIM}"
  [ "${r:-0}" -gt 0 ] && out="$out · $r running"
  [ "${w:-0}" -gt 0 ] && out="$out · $w waiting"
  [ -z "$out" ] || printf '%sfollow-ups: %s (f)' "$DIM" "${out# · }"
}

# followup_ask <var> <question> — one typed line; empty cancels.
followup_ask() {
  local _a=""
  printf '\n  %s: ' "$2"
  IFS= read -r _a || true
  printf -v "$1" '%s' "$_a"
}

followup_screen() {
  local key n text title when note="" all="" log
  while true; do
    printf '\033[2J\033[H%sFOLLOW-UPS%s  %swhat runs by itself when something finishes%s\n\n' "$B" "$R" "$DIM" "$R"
    followup_run list $all 2>&1
    [ -n "$note" ] && printf '\n  %s\n' "$note"
    printf '\n  %sn new · enter open one · w answer · r run now · e edit · x cancel · h finished too · esc back · m main%s\n' "$DIM" "$R"
    read_key key 10
    $key_eof && break
    [ "$key_rc" -eq 0 ] || continue
    note=""; n=""
    case "$key" in
      h|H) if [ -n "$all" ]; then all=""; else all=--all; fi; continue ;;
      m|M) to_main=true; break ;;
      q|Q|$'\x1b') break ;;
      n|N)
        printf '\n  %swhen: done:<project>:<PLN or BUG> · clear:<project>:<PLN or BUG> (passes over what waits for you) · group:<project>:<name> · deploy:<project> · issue:<LVI> · after:<number> · at:2027-01-05T09:00%s\n' "$DIM" "$R"
        followup_ask when "when"; [ -n "$when" ] || continue
        followup_ask text "then (in your own words)"; [ -n "$text" ] || continue
        title=$(printf '%s' "$text" | cut -c1-60)
        note=$(followup_run add "$title" --when "$when" --tell "$text" 2>&1 | tail -1) ;;
      ''|$'\n'|w|W|r|R|e|E|x|X)
        followup_ask n "which number"; [ -n "$n" ] || continue
        case "$key" in
          w|W) followup_ask text "your answer"; [ -n "$text" ] && note=$(followup_run answer "$n" "$text" 2>&1 | tail -1) ;;
          e|E) followup_ask text "the new instruction"; [ -n "$text" ] && note=$(followup_run edit "$n" "$text" 2>&1 | tail -1) ;;
          r|R) note=$(followup_run run "$n" 2>&1 | tail -1) ;;
          x|X) note=$(followup_run cancel "$n" 2>&1 | tail -1) ;;
          *) printf '\033[2J\033[H'; followup_run show "$n" 2>&1
             log="$FOLLOWUP_DIR/$n/log"
             [[ "$n" =~ ^[0-9]+$ ]] && [ -f "$log" ] && { printf '\n%slast lines%s\n' "$DIM" "$R"; tail -15 "$log"; }
             printf '\n  (press any key) '; read_key key ;;
        esac ;;
    esac
  done
}

# daemon_alive <project_path> — is that client's orchestrator daemon live?
# Reads the pidfile rather than asking lv-tray.sh --fields, because this has
# to stay truthful for a client whose harness is broken, half-deployed, or too
# old to know --fields — exactly the cases where a stray daemon is most likely
# and least visible. `kill -0` is a liveness probe, not a signal delivery.
daemon_alive() {
  local pidfile="$1/.claude/orchestrator/daemon.pid" pid
  [ -f "$pidfile" ] || return 1
  pid=$(cat "$pidfile" 2>/dev/null || echo "")
  [ -n "$pid" ] || return 1
  kill -0 "$pid" 2>/dev/null
}

# wait_until_stopped <project_path> — poll for up to 15s. `--stop` signals the
# daemon and lets it finish the sweep it is already in, so the pidfile does not
# clear instantly. Returning early would report a stop that has not happened —
# precisely the false "safe to deploy now" this feature exists to prevent.
wait_until_stopped() {
  local path="$1" i
  for ((i = 0; i < 15; i++)); do
    daemon_alive "$path" || return 0
    sleep 1
  done
  ! daemon_alive "$path"
}

# list_daemons — live daemons, one path per line. Exit 3 when there is at
# least one, so `lv-rack --list-daemons || stop-them-first` reads
# correctly from a deploy script.
list_daemons() {
  local p n=0
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    if daemon_alive "$p"; then printf '%s\n' "$p"; n=$((n + 1)); fi
  done <<< "$(each_project)"
  [ "$n" -gt 0 ] && return 3
  return 0
}

# suspend_all — stop every live daemon, recording which ones so --resume can
# put exactly those back.
suspend_all() {
  local p name failed=0 stopped=0 tmp remembered=0
  mkdir -p "$(dirname "$SUSPEND_STATE")" 2>/dev/null || true
  tmp=$(mktemp "${TMPDIR:-/tmp}/lv-rack-suspend.XXXXXX") || return 1
  # Union, never overwrite. A second --stop-all — a retried deploy, or a
  # second session — finds nothing running and would rewrite the record as
  # empty, silently turning --resume into a no-op that leaves every daemon off.
  [ -f "$SUSPEND_STATE" ] && cat "$SUSPEND_STATE" >> "$tmp"
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    daemon_alive "$p" || continue
    name=$(basename "$p")
    printf '  stopping %s\n' "$name"
    printf '%s\n' "$p" >> "$tmp"
    if has_harness "$p"; then
      (cd "$p" && hx lv-orchestrate.sh --stop >/dev/null 2>&1) || true
    fi
    if wait_until_stopped "$p"; then
      stopped=$((stopped + 1))
    else
      printf '  %s%s: still live — do NOT deploy over it%s\n' "$RED" "$name" "$R"
      failed=$((failed + 1))
    fi
  done <<< "$(each_project)"
  sort -u "$tmp" > "$SUSPEND_STATE" 2>/dev/null
  rm -f "$tmp"
  # An empty record is worse than no record: a file called daemons-suspended
  # sitting there says something is suspended, and you have to open it to find
  # out otherwise. Nothing stopped, nothing remembered, no file.
  [ -s "$SUSPEND_STATE" ] || rm -f "$SUSPEND_STATE"
  if [ -f "$SUSPEND_STATE" ]; then
    remembered=$(grep -c . "$SUSPEND_STATE" 2>/dev/null)
    [[ "$remembered" =~ ^[0-9]+$ ]] || remembered=0
  fi
  if [ "$stopped" -eq 0 ] && [ "$failed" -eq 0 ]; then
    printf '  no daemons were running'
    [ "$remembered" -gt 0 ] && printf ' (%s still recorded for --resume)' "$remembered"
    printf '\n'
    return 0
  fi
  printf '  stopped %s, %s recorded for --resume\n' "$stopped" "$remembered"
  [ "$failed" -gt 0 ] && return 3
  return 0
}

# resume_suspended — start exactly what suspend_all stopped, then clear the
# record. Anything that fails to come back stays recorded, so a later --resume
# retries it instead of losing it.
resume_suspended() {
  if [ ! -s "$SUSPEND_STATE" ]; then
    printf '  nothing recorded — no daemons to resume\n'
    return 0
  fi
  local p name started=0 failed=0 tmp logdir
  tmp=$(mktemp "${TMPDIR:-/tmp}/lv-rack-resume.XXXXXX") || return 1
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    name=$(basename "$p")
    if daemon_alive "$p"; then
      printf '  %s already running\n' "$name"
      started=$((started + 1))
      continue
    fi
    if ! has_harness "$p"; then
      printf '  %s%s: no harness — left recorded%s\n' "$YEL" "$name" "$R"
      printf '%s\n' "$p" >> "$tmp"
      failed=$((failed + 1))
      continue
    fi
    logdir="$p/.claude/orchestrator/logs"
    mkdir -p "$logdir" 2>/dev/null || true
    printf '  starting %s\n' "$name"
    (cd "$p" && hx_resolve . lv-orchestrate.sh && nohup "$HX_EXEC" "$HX_NAME" --daemon >>"$logdir/daemon.out" 2>&1 &)
    sleep 2
    if daemon_alive "$p"; then
      started=$((started + 1))
    else
      # Usually orchestrator.enabled: false, which is an answer rather than a
      # fault — but it WAS running when --stop-all found it, so say so and keep
      # it recorded rather than dropping it silently.
      printf '  %s%s: did not start — see .claude/orchestrator/logs/daemon.out%s\n' "$YEL" "$name" "$R"
      printf '%s\n' "$p" >> "$tmp"
      failed=$((failed + 1))
    fi
  done < "$SUSPEND_STATE"
  if [ -s "$tmp" ]; then
    sort -u "$tmp" > "$SUSPEND_STATE"
  else
    rm -f "$SUSPEND_STATE"
  fi
  rm -f "$tmp"
  printf '  started %s, %s left recorded\n' "$started" "$failed"
  [ "$failed" -gt 0 ] && return 3
  return 0
}

# LV_RACK_LIB=1 + `source` loads the functions and stops here, without
# drawing a board. A TUI cannot be exercised by running it: the drill-down
# owns the screen and reads single keypresses, so the test drives the
# functions directly with keys on stdin (tests/rack.sh).
# Same seam-not-a-feature status as LV_DEPLOYMENTS above.
#
# Only when SOURCED. The variable is usually exported, so every board a
# sourcing shell then runs as a command inherits it — a suite run from such a
# shell (an agent's `LV_RACK_LIB=1 source lv-rack.sh; deploy_library_run`)
# saw each `bash lv-rack.sh --hosts` exit 0 having printed nothing, and
# tests/rack.sh went red on whatever ran the board as a command (LVI-072).
if [ -n "${LV_RACK_LIB:-${WF_BOARD_ALL_LIB:-}}" ] && [ "${BASH_SOURCE[0]}" != "$0" ]; then
  return 0
fi

case "$mode" in
  stop-all)     suspend_all; exit $? ;;
  resume)       resume_suspended; exit $? ;;
  list-daemons) list_daemons; exit $? ;;
  dormant)      list_dormant; exit 0 ;;
  services)     sv_collect; sv_table; exit 0 ;;
  hosts)        hs_collect; hs_table; exit 0 ;;
  deps)         dp_collect; dp_table; exit $? ;;
  order)        order_run --show; exit $? ;;
  followups)    followup_run list; exit $? ;;
  machine)      (cd "$COORD_DIR" && "$HERE/lv-resources.sh"); exit $? ;;
  collect)      collector_main; exit $? ;;
  decide)       refresh_library_count; decide_list; exit 0 ;;
  surge)
    if [ "$mode_arg" = all ]; then
      rc=0
      while IFS= read -r target; do
        [ -n "$target" ] || continue
        surge_project "$target" ${surge_args[@]+"${surge_args[@]}"} || rc=1
      done <<< "$(scan_projects)"
      exit "$rc"
    fi
    target=$(resolve_project "$mode_arg") || { echo "lv-rack: '$mode_arg' is not in the project registry" >&2; exit 1; }
    surge_project "$target" ${surge_args[@]+"${surge_args[@]}"}; exit $? ;;
  sleep|wake)
    target=$(resolve_project "$mode_arg") || { echo "lv-rack: '$mode_arg' is not in the project registry" >&2; exit 1; }
    if [ "$mode" = sleep ]; then set_dormant "$target" on; else set_dormant "$target" off; fi
    exit $? ;;
esac

if $watch_mode; then
  # HUP too: a closed terminal sends it, and a board that outlived its window
  # kept polling every project on old code for days (the coordinator's LVI-103).
  trap 'printf "\033[?7h\033[?25h\n"; [ -n "$refresh_pid" ] && kill "$refresh_pid" 2>/dev/null; reader_drop; board_unregister; exit 0' INT TERM HUP
  trap 'board_unregister' EXIT
  printf '\033[2J\033[?25l'

  # Hybrid mode: still auto-refreshes, but a keypress acts without waiting
  # out the interval. Only offered when stdin/stdout are a real TTY — a
  # piped or cron'd --watch keeps the old sleep-only behaviour untouched.
  [ -t 0 ] && [ -t 1 ] && interactive_watch=true
  if $interactive_watch; then
    sel_idx=0; sel_row=0
    BOARD_TTY=$(tty 2>/dev/null) || BOARD_TTY=""
    board_register
    collector_upgrade || true
  fi

  if ! $interactive_watch; then
    # No keyboard to stay responsive for, so there's nothing an async
    # refresh buys here: read the collector's snapshot (or, with none,
    # collect in-process), paint, sleep.
    while true; do
      if $USE_COLLECTOR && snapshot_from_collector; then reader_touch; else collect_all; fi
      compute_shown
      maybe_auto_heal
      render_frame
      sleep "$watch_secs"
    done
  fi

  # Interactive. The first frame comes from the last session's snapshot when
  # there is one — instantly, and tinted dark grey so it is plainly old — and
  # the collect that replaces it runs behind it. Only a genuinely cold start
  # (no cache, or no jq) blocks on a collect before drawing anything.
  #
  # After that every refresh runs in the background via start_refresh_async
  # while this loop polls read_key on POLL_SECS. That poll is what keeps
  # arrow keys, digits and the spinner responsive even while a refresh —
  # several seconds of shelling out to every client's lv-tray.sh — is in
  # flight: navigating and repainting only ever touch the arrays in memory.
  # With a collector (LVI-048) the board collects nothing itself: it registers
  # as a reader, makes sure a collector is running, and paints each snapshot
  # the collector saves. Only without one (no jq, LV_RACK_COLLECTOR=off) does
  # it fall back to the in-process refresh below.
  if $USE_COLLECTOR; then reader_touch; ensure_collector; fi
  if snapshot_load; then
    compute_shown
    set_sel_idx "$sel_idx"
    next_refresh_at=0
    render_frame
  elif $USE_COLLECTOR && ui_wait_first; then
    compute_shown
    set_sel_idx "$sel_idx"
    render_frame
  else
    USE_COLLECTOR=false
    reload_now
  fi
  set_sel_idx "$sel_idx"
  age_sig=$(age_signature)

  while true; do
    now=$(date +%s)
    if ! $USE_COLLECTOR && ! $refreshing && [ "$now" -ge "$next_refresh_at" ]; then
      start_refresh_async
    fi

    key=""
    read_key key "$POLL_SECS"
    if [ "$key_rc" -ne 0 ]; then
      # The window closed under us: end with it (the coordinator's LVI-103).
      board_terminal_gone && { reader_drop; board_unregister; exit 0; }
      # Timeout tick, no key pressed. Repaint when there is a reason to: a
      # refresh is in flight (spinner), one just landed (new numbers), or a
      # column crossed an age boundary and has to change shade. Anything
      # else would be a blank diff against an identical frame, once a
      # second, forever.
      repaint_tick=false
      if $USE_COLLECTOR; then
        was_refreshing=$refreshing
        ui_tick && repaint_tick=true
        if $refreshing; then spin_i=$(( (spin_i + 1) % ${#SPIN_FRAMES[@]} )); repaint_tick=true
        elif $was_refreshing; then repaint_tick=true; fi
      elif $refreshing; then
        if refresh_ready; then
          finish_refresh
          next_refresh_at=$(( $(date +%s) + watch_secs ))
        else
          spin_i=$(( (spin_i + 1) % ${#SPIN_FRAMES[@]} ))
        fi
        repaint_tick=true
      fi
      new_sig=$(age_signature)
      if [ "$new_sig" != "$age_sig" ]; then age_sig="$new_sig"; repaint_tick=true; fi
      # Bash 3.2's read -t takes whole seconds only, so the rainbow steps once a tick.
      if any_cooking; then rainbow_phase=$(( (rainbow_phase + 1) % ${#RAINBOW[@]} )); repaint_tick=true; fi
      # The library line: hearts step while a sweep runs; a sweep ending, a
      # deploy landing or the count moving repaints it once.
      maybe_auto_heal
      sweep_running && heart_i=$(( (heart_i + 1) % ${#HEART_FRAMES[@]} ))
      new_lsig="$(library_sweep_line)$(followup_line)$(machine_line)$(term_size)"
      if [ "$new_lsig" != "${lib_sig:-}" ]; then lib_sig="$new_lsig"; repaint_tick=true; fi
      $repaint_tick && render_frame
      continue
    fi

    case "$key" in
      $'\x1b[C')                        # right — slide the window one column once the highlight runs past its right edge
        total_n="${#names[@]}"
        if [ "$sel_idx" -lt "$((total_n - 1))" ]; then
          set_sel_idx $((sel_idx + 1))
          if [ "$sel_idx" -ge "$win_end" ]; then
            win_start=$((win_start + 1)); win_end=$((win_start + shown_n))
          fi
        fi
        render_frame ;;
      $'\x1b[D')                        # left — same, sliding back once the highlight runs past the left edge
        if [ "$sel_idx" -gt 0 ]; then
          set_sel_idx $((sel_idx - 1))
          if [ "$sel_idx" -lt "$win_start" ]; then
            win_start=$((win_start - 1)); win_end=$((win_start + shown_n))
          fi
        fi
        render_frame ;;
      $'\x1b[A')                        # up — previous metric row
        sel_row=$(( (sel_row - 1 + NAV_ROWS) % NAV_ROWS ))
        render_frame ;;
      $'\x1b[B')                        # down — next metric row
        sel_row=$(( (sel_row + 1) % NAV_ROWS ))
        render_frame ;;
      ''|$'\n')                         # enter — open the highlighted CELL
        printf '\033[?25h'
        case "${ROW_LABELS[$sel_row]:-library}" in
          library)  library_enter ;;
          daemon)   daemon_menu "$sel_idx" ;;
          services) services_screen "${paths[$sel_idx]}" ;;
          *)        drill_browse "$sel_idx" "${ROW_LABELS[$sel_row]}" "row ${ROW_LABELS[$sel_row]}" ;;
        esac
        resume_board
        age_sig=$(age_signature)
        ;;
      a|A)                              # act on the highlighted project
        printf '\033[?25h'
        project_menu "$sel_idx"
        resume_board
        age_sig=$(age_signature)
        ;;
      d|D)                              # start/stop the highlighted project's daemon, without the menu
        # Enter on the daemon row opens that row's logs, which is the right
        # thing to read but not the thing you most often want to DO. The
        # toggle used to be one Enter away (this grid's Enter opened the
        # project menu before the drill-down took that key), so it gets its
        # own key rather than living only two levels down.
        # Shared with every level below this one through board_action_key, so
        # `d` on a drill level or in a log does exactly what `d` does here.
        printf '\033[?25h'
        daemon_toggle_screen "$sel_idx"
        printf '\n  (press any key to continue) '; read_key key
        resume_board
        age_sig=$(age_signature)
        ;;
      [1-9])                           # digit — the Nth column currently on screen, not an absolute index
        rel=$((key - 1))
        if [ "$rel" -lt "$shown_n" ]; then
          idx=$((win_start + rel))
          set_sel_idx "$idx"
          printf '\033[?25h'
          project_menu "$idx"
          resume_board
          age_sig=$(age_signature)
        fi
        ;;
      m|M)
        printf '\033[?25h'
        menu_loop
        resume_board
        age_sig=$(age_signature)
        ;;
      s|S|R)                            # stop / resume every daemon in the portfolio
        # The same pair the project picker and the action menu offer. It was
        # reachable from both of those and not from the board they are opened
        # from, which is backwards: every level speaks the same keys.
        board_action_key "$key" "${paths[$sel_idx]}"
        resume_board
        age_sig=$(age_signature)
        ;;
      z|Z)                              # which projects are on the board (LVI-027)
        printf '\033[?25h'
        # A change alters which columns exist, so refresh at once rather than
        # at the next interval; the old columns stay until it lands.
        if dormant_screen; then next_refresh_at=0; $USE_COLLECTOR && collector_request all; fi
        resume_board
        age_sig=$(age_signature)
        ;;
      v|V)                              # every project's services, and where each runs from
        printf '\033[?25h'
        services_screen
        resume_board
        age_sig=$(age_signature)
        ;;
      h|H)                              # the hosts the owner runs things on, and their actions
        printf '\033[?25h'
        hosts_screen
        resume_board
        age_sig=$(age_signature)
        ;;
      u)                                # surge the highlighted project, or end its surge (LVI-080)
        printf '\033[?25h'
        surge_toggle "$sel_idx"
        printf '\n  (press any key to continue) '; read_key key
        resume_board
        age_sig=$(age_signature)
        ;;
      g|G)                              # who depends on whom, and edges only one side declares
        printf '\033[?25h'
        deps_screen
        resume_board
        age_sig=$(age_signature)
        ;;
      o|O)                              # which project goes first, and what is waiting (LVI-117)
        printf '\033[?25h'
        order_screen "${names[$sel_idx]:-}"
        resume_board
        age_sig=$(age_signature)
        ;;
      f|F)                              # what runs by itself when something finishes (LVI-120)
        printf '\033[?25h'
        followup_screen
        resume_board
        age_sig=$(age_signature)
        ;;
      p|P)                              # what the machine is doing, and what runs cost (LVI-119)
        printf '\033[?25h'
        machine_screen
        resume_board
        age_sig=$(age_signature)
        ;;
      U)                                # deploy the library to every client (LVI-026)
        printf '\033[?25h\033[2J\033[H'
        deploy_library
        printf '\n  (press any key to continue) '; read_key key
        resume_board
        age_sig=$(age_signature)
        ;;
      W)                                # blind library sweep, detached (LVI-031)
        printf '\033[?25h\033[2J\033[H'
        sweep_library
        printf '\n  (press any key to continue) '; read_key key
        resume_board
        age_sig=$(age_signature)
        ;;
      X)                                # restart on the newest deployed version
        restart_board
        ;;
      c|C)                              # a ready-to-type Claude session: c in the highlighted project, C in the coordinator (LVI-063)
        if [ "$key" = C ]; then chat_session "$COORD_DIR"; else chat_session "${paths[$sel_idx]:-$COORD_DIR}"; fi
        resume_board
        age_sig=$(age_signature)
        ;;
      ,)                                # the board's settings: auto-heal
        printf '\033[?25h'
        settings_screen
        resume_board
        age_sig=$(age_signature)
        ;;
      q|Q)
        [ -n "$refresh_pid" ] && kill "$refresh_pid" 2>/dev/null
        reader_drop
        printf '\033[?25h\n'
        exit 0
        ;;
    esac
  done
else
  render
  if [ -t 0 ] && [ -t 1 ]; then
    menu_loop
  fi
fi
exit 0
