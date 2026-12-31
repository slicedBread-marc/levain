#!/usr/bin/env bash
# lv-suite-run.sh [--label <name>] [--build]
#
# Runs the project's CONFIGURED test command, verbatim, and issues a receipt
# that names what it ran.
#
# WHY THIS EXISTS
#
# /lv-release step 7 and /lv-deploy step 8 are the release aggregation
# guarantee: every test a feature branch skipped under tiered gating runs here,
# whole, before anything reaches production. Both skills stated that as a
# comment above a `{{test_command}}` placeholder and left the running of it to
# the model — so the guarantee was a request, and nothing downstream could tell
# a full run from a filtered one.
#
# client-a's WFI-252: a RELEASE worker reported exactly one line of
# evidence, "E2E tests passed: 474 passed, 0 failed", and pushed `release`.
# 474 is the size of one assembly (Tracker.Core.Tests). The configured suite on
# that same content measures 3100 total with 121 failures, all of them in the
# E2E assembly the run claimed had passed. /lv-deploy caught it at its own full
# run and reset `main`; nothing reached production, and nothing except that
# second full run would have.
#
# So the harness runs it. The command comes from levain.yml and is not
# the caller's to choose, narrow or re-type, and the receipt below is what the
# skill quotes — a caller cannot report a pass this script did not print.
#
#   --label <name>   tag for the log file name (default: suite)
#   --build          run build_command first; a failure there is exit 1 too
#   --detach         start the run in a process that outlives this call and
#                    return immediately; wait for it with lv-suite-wait.sh
#   --exclude-e2e    append test_exclude_e2e (lv-implement, lv-verify's
#                    unscoped fallback). Empty in levain.yml = the full suite
#   --only-e2e       append test_only_e2e (lv-test step 4). With no --extra-args
#                    and a filter that matches no test, the full suite runs
#                    instead and the receipt is a full-suite one (LVI-069)
#   --extra-args <s> append <s> — a plan's E2E scope. Anything appended makes
#                    the run a FILTERED one; /lv-release and /lv-deploy never
#                    pass any of these three, and must not (WFI-252)
#   --e2e-scope-from <plan.md>
#                    the same, read from the plan's ## E2E Scope; a section
#                    that is blank or says "None…" is no scope
#   --reuse          accept an earlier PASS receipt for this exact key instead
#                    of running (see REUSE below)
#   --reuse-stage release|deploy
#                    --reuse, but only if levain.yml `suiteReuse:` lets that
#                    promotion stage reuse: none | release | deploy (default;
#                    deploy implies release). The deploy stage says whether
#                    main's tree matches a release pass, and if not, why
#   --no-reuse       never reuse, whatever else was passed; so does
#                    LV_SUITE_REUSE=0 in the environment — for chasing a flake
#
# Output, on stdout, as the last lines:
#   SUITE_CMD=<the command that ran, verbatim>
#   SUITE_LOG=<absolute path to the full output>
#   SUITE_RESULT=pass|fail (exit <code of the command>)
#   SUITE_RESULT=fail (inconclusive — …)  — the runner printed its banner and
#                    then nothing; exit 1 like any non-pass, and <log>.status
#                    carries SUITE_INCONCLUSIVE=1 (LVI-010). Retry it; never
#                    record it as a red suite
#   SUITE_RESULT=fail (never ran — …)  — the process died while still queued for
#                    a suite slot, so no test ran (a client's LVI-003). The
#                    status carries SUITE_INCONCLUSIVE=1: run it again
#   SUITE_RESULT=pass (reused <log>, <tip>, <ended>)   — on a reuse hit, with
#   SUITE_REUSED_FROM=<the original log>, which holds the real output
#
#   SUITE_RESULT=pass (flaky: N)  — a full suite whose 1..20 failures all
#                    passed when rerun alone, with SUITE_FLAKY=<a;b> before it;
#                    a pass. Still failing: SUITE_FAILED=<only those> and a fail
#                    (see "Failed-only rerun" in the body)
#   SUITE_QUEUED=<seconds>  — before those, on a run that took a slot: how
#                    long it waited for its machine-wide slot (SUITE SLOTS below)
#
# SUITE SLOTS (a client's LVI-070)
#
# An unfiltered run waits for one of the machine's suite slots before its
# build: ${XDG_CACHE_HOME:-~/.cache}/levain/suite-slots, shared by every
# project on the machine. One slot by default; LV_SUITE_SLOTS, or `suite:
# slots:` in the operator's ~/.config/levain/config.yml, raises it. Deploy
# goes first, then release, then the rest, first come first served within a
# class; a dead holder is reclaimed. Waiting prints "SUITE_QUEUED behind
# <project> <stage> since <time>" every minute.
#
# A filtered or smoke run takes a slot of its own pool (a client's LVI-081):
# suite-slots-scoped beside it, max(2, cores/4) slots by default, set by
# LV_SUITE_SCOPED_SLOTS or `suite: scopedSlots:`. Same priority and reaping.
# It never waits behind a full suite, and an attended run (no LV_UNATTENDED)
# waits at most 10 minutes (LV_SUITE_ATTENDED_MAX_WAIT) before running anyway
# with a warning.
#
# A filter that names every test project is a full suite in all but name, and
# takes a full slot (the coordinator's LVI-111; covers_whole_suite below).
#
# `suite: cores:` in the same operator config (or LV_SUITE_CORES) caps the cores
# one run's build and tests spread over. Unset, a run uses them all. It reaches
# .NET as DOTNET_PROCESSOR_COUNT, which sets MSBuild's and xUnit's parallelism;
# any other runner can read LV_SUITE_CORES in its own command.
#
# RELAXED TEST MODE (the coordinator's LVI-074, phase 2)
#
# While wf_test_mode answers `relaxed` (pre-launch only), a run asked for with
# --exclude-e2e or --only-e2e in a feature worktree (one with a .plan-ref) runs
# the plan's own scope instead: lv-test-scope.sh --args, never the full suite.
# --only-e2e with --extra-args is the plan's own E2E scope and runs as always.
# A plan with nothing in scope gets the build and no test, and SUITE_CMD= says
# so. If the scope cannot be computed at all (no yq), the strict command runs.
#
# A run with --reuse-stage (/lv-release and /lv-deploy, nobody else) runs
# build_command and then `smoke_command`, or the build alone when that is
# unset; SUITE_SCOPE=smoke (phase 4). The full suite on the release tip is
# lv-regress.sh's, which passes neither kind of flag and is never narrowed.
#
# RECEIPTS AND REUSE (LVI-035)
#
# Every run, inline or detached, leaves <log>.meta and <log>.status in the
# develop root's .claude/orchestrator/logs. Before this, only a detached run
# did, and lv-implement, lv-verify and lv-test typed {{test_command}} into a
# haiku agent, so a client with no testScopes ran its whole suite about six
# times per plan — three of them on the same commit — at 65-110s each.
#
# A pass is reusable only for the exact thing it measured. SUITE_KEY is a
# sha256 over:
#   - HEAD^{tree} — the tree, not the commit, so a merge that changes nothing
#     measures the same code. The WHOLE tracked tree: an include-list of
#     "code" paths would turn every input left out (appsettings, fixtures,
#     lockfiles, compose files) into a way to reuse a stale pass
#   - the resolved test command as run (extras included) and build command
#   - the toolchain: `suiteToolchain:` commands from levain.yml, or by
#     default the version of each of dotnet/node/npm/python3/go/rustc/java
#     found on PATH, plus DOTNET_ROOT and JAVA_HOME — a SDK upgrade with no
#     code change must force a real run
#   - the runner: a hash of this script and lv-run-tmp.sh, the harness code
#     a test can feel. Not the Levain version (.claude/workflow-version):
#     that is recorded in .meta as SUITE_LEVAIN for the reader and keys
#     nothing, because a library release that leaves the runner alone left a
#     client's identical tree re-running a 13-minute suite (LVI-059)
#   - the VALUE of each env var named in levain.yml `suiteKeyEnv:` — hashed,
#     never written to .meta or the log
# and is written with its components (SUITE_TREE, SUITE_CMD_HASH,
# SUITE_TOOLCHAIN) to .meta. A receipt is reusable only when the tree was
# clean — `git status --porcelain` empty, untracked files included, because
# they are outside the tree hash — at both the start and the end of the run.
# Ignored build output is fine; build_command regenerates it.
#
# A run with --build satisfies a later request with or without --build (a
# build that passed followed by a suite that passed implies the suite passed);
# a run without it satisfies only requests without it. A fail, a dirty tree,
# a reused receipt and a different filter are never reused. The receipt is
# written by this script, not by the caller, so a reuse is never a claim a
# model made (WFI-252 stays closed).
#
# Exit 0 the suite passed, 1 it failed (or the build did), 2 no test_command is
# configured for this project — which is a fact to report, never a pass, 3
# --detach on native Windows (Git Bash), which needs WSL2 and starts nothing.
#
# THIS IS A LONG-RUNNING COMMAND, AND WAITING FOR IT IS THE HARD PART.
#
# A foreground call is capped at 10 minutes; client-a's suite takes about
# 13. An UNATTENDED worker cannot solve that by backgrounding, because a
# headless run ends the moment it stops producing output and takes every
# background job with it. client-a's WFI-255: a DEPLOY worker merged
# `release` into `main`, wrote "Full test suite running (expected ~13 min)"
# and "Awaiting test results", and exited rc=0 sixty seconds later. It never
# awaited them. The suite was red.
#
# `--detach` is the way to wait. The run is handed to a process that outlives
# this call and writes its verdict to <log>.status; lv-suite-wait.sh then
# blocks for a bounded slice and reports "still running" rather than lying.
# A worker loops on that, so every individual call stays under the cap while
# the session keeps producing output and therefore stays alive.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lv-orch-lib.sh
source "$SELF_DIR/lv-orch-lib.sh"

label="suite"
do_build=false
detach=false
extras_cfg=""      # test_exclude_e2e / test_only_e2e key name
extra_args=""
reuse=false
reuse_stage=""
no_reuse=false
build_only=false   # internal: relaxed mode found nothing in the plan's scope
smoke=false        # internal: relaxed mode, a promotion stage
scope_error=""     # why the plan's E2E scope cannot run, when it cannot
# plan_e2e_scope <plan.md> — the section's lines on one line, or nothing. "None.
# The browser tests are in the unit project." was passed on as arguments, and
# MSBuild died on it before a test ran (a client's LVI-065).
plan_e2e_scope() {
  [ -f "$1" ] || { echo "lv-suite-run.sh: no plan at '$1'" >&2; return 1; }
  no_scope "$(awk '/^## E2E Scope/{f=1;next} f && /^## /{exit} f && /[^[:space:]]/ && !/^_/{gsub(/^[ \t]+|[ \t\r]+$/, ""); printf "%s%s", s, $0; s=" "}' "$1")"
}
no_scope() { [[ "$1" =~ ^[[:space:]*\`_-]*([Nn]one|[Nn]/[Aa])([^A-Za-z0-9_/]|$) ]] || printf '%s' "$1"; }
# Set by the re-exec below so the detached child runs the suite for real.
child="${LV_SUITE_CHILD_LOG:-}"
while [ $# -gt 0 ]; do
  case "$1" in
    --label) label="${2:-suite}"; shift 2 ;;
    --build) do_build=true; shift ;;
    --detach) detach=true; shift ;;
    --exclude-e2e) extras_cfg="test_exclude_e2e"; shift ;;
    --only-e2e) extras_cfg="test_only_e2e"; shift ;;
    --extra-args) extra_args="${2:-}"; shift 2 ;;
    --e2e-scope-from) extra_args=$(plan_e2e_scope "${2:?--e2e-scope-from needs a plan.md}") || exit 2; shift 2 ;;
    --reuse) reuse=true; shift ;;
    --reuse-stage) reuse_stage="${2:?--reuse-stage requires release or deploy}"; shift 2 ;;
    --no-reuse) no_reuse=true; shift ;;
    --build-only-child) build_only=true; shift ;;   # a detached child of that run
    --smoke-child) smoke=true; shift ;;             # likewise
    -h|--help) sed -n '2,/^$/p' "$0"; exit 0 ;;
    *) echo "lv-suite-run.sh: unknown option '$1'" >&2; exit 2 ;;
  esac
done
# A detached run outlives its caller in a session of its own: WSL2 only on native
# Windows (LVI-105). The foreground run works there.
if $detach; then lv_wsl_only "lv-suite-run.sh --detach"; fi

TEST_CMD=$(wf_cfg test_command)
if [ -z "$TEST_CMD" ]; then
  echo "Error: no test_command in levain.yml — this project has no configured suite." >&2
  echo "       That is a gap to report, not a suite that passed." >&2
  echo "SUITE_RESULT=unconfigured"
  exit 2
fi

DEVELOP_ROOT="$(wf_develop_root)"

# ── Relaxed test mode ─────────────────────────────────────────────────────
# The resolved scope replaces the flag, so a detached child is handed the
# exact arguments and never works them out a second time.

# relaxed_plan → the full plan name of the worktree we stand in, or nothing.
relaxed_plan() {
  local top id d
  top=$(git rev-parse --show-toplevel 2>/dev/null) || return 1
  [ -f "$top/.plan-ref" ] || return 1
  id=$(tr -d '[:space:]' < "$top/.plan-ref")
  [ -n "$id" ] || return 1
  for d in "$DEVELOP_ROOT/plans/$id"-*/; do
    [ -d "$d" ] && { basename "$d"; return 0; }
  done
  return 1
}

[ "$extras_cfg" = "test_only_e2e" ] && extra_args=$(no_scope "$extra_args")
if [ -n "$extras_cfg" ] && [ -z "${extra_args//[[:space:]]/}" ] \
   && [ "$(wf_test_mode)" = "relaxed" ] && plan=$(relaxed_plan); then
  if scoped=$(LV_TEST_SCOPE_FALLBACK=none "$SELF_DIR/lv-test-scope.sh" "$plan" --args); then
    extras_cfg=""
    extra_args="$scoped"
    if [ -n "$scoped" ]; then
      echo "testMode: relaxed — running $plan's test scope, not the full suite." >&2
    else
      echo "testMode: relaxed — no test is in $plan's scope; build only." >&2
      build_only=true
    fi
  else
    echo "testMode: relaxed — could not compute $plan's test scope (above); running the strict command." >&2
  fi
fi
if [ -n "$reuse_stage" ] && [ -z "$extras_cfg$extra_args" ] && [ "$(wf_test_mode)" = "relaxed" ]; then
  smoke=true
  echo "testMode: relaxed — build and smoke test only; lv-regress.sh runs the full suite on release." >&2
fi
if $build_only || $smoke; then do_build=true; fi

# A plan's E2E Scope is "test file paths or patterns" (plans/TEMPLATE.md), and
# for most runners a path is a scope. `dotnet test` takes one project or
# solution, so a .cs path appended to `dotnet test X.slnx` died in MSBuild
# ("MSB1008: Only one project can be specified") before any test ran, and the
# runner's failure was recorded as a red suite (a client's LVI-006, LVI-008).
# So under `dotnet test`, an E2E scope made only of .cs paths runs as the test
# classes those files are named for, in the project's filter style — the same
# vstest / mtp / none choice lv-test-scope.sh makes from testFilterStyle. A
# class named otherwise than its file matches nothing, which fails loudly as
# "no tests ran".
#
# A directory, a glob or a .csproj is a path to MSBuild too, and died the same
# way (a client's LVI-010: "tests/App.Tests/Browser/"). Each is resolved from
# the worktree's root to the .cs files under it, and those run as the classes
# they declare — read from the file, because nobody named these files one by
# one and a class the filter missed would go unnoticed. One that matches no
# .cs file returns 1 with the reason on stdout, and the run fails with it.
#
# A scope that is already a filter (any "-" option), or has a word that is
# neither, is left exactly as the plan wrote it.
# dotnet_filter_style <root> — vstest, mtp or none: testFilterStyle, or by
# default what the tree's global.json and project files say.
dotnet_filter_style() {
  local style
  style=$(wf_cfg testFilterStyle auto)
  if [ "$style" = "auto" ]; then
    style=vstest
    if grep -q '"runner"[[:space:]]*:[[:space:]]*"Microsoft.Testing.Platform"' "$1/global.json" 2>/dev/null \
       || grep -rlq '<TestingPlatformDotnetTestSupport>[[:space:]]*true' "$1" --include='*.csproj' 2>/dev/null; then
      style=mtp
    fi
  fi
  printf '%s' "$style"
}

dotnet_e2e_scope() {
  local scope="$1" tok style root flag filter="" args="" n spec files f had
  local -a toks names=()
  read -ra toks <<< "$scope"
  for tok in "${toks[@]}"; do
    case "$tok" in -*) printf '%s' "$scope"; return 0 ;; esac
  done
  root=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
  for tok in "${toks[@]}"; do
    case "$tok" in
      *[*?[]*|*.csproj) ;;
      *.cs) names+=("$(basename "$tok" .cs)"); continue ;;
      */*) ;;
      *) [ -d "$root/$tok" ] || { printf '%s' "$scope"; return 0; } ;;
    esac
    spec="${tok#./}"
    case "$spec" in *.csproj) spec=$(dirname "$spec") ;; esac
    spec="${spec%/}"
    files=$(cd "$root" && git -c core.quotepath=off ls-files --cached --others --exclude-standard -- ":(glob)$spec" 2>/dev/null | grep '\.cs$')
    if [ -z "$files" ]; then
      printf "E2E Scope '%s' matches no C# file in %s" "$tok" "$root"
      return 1
    fi
    had=${#names[@]}
    while IFS= read -r f; do
      n=$(sed -nE 's/^[[:space:]]*((public|internal|sealed|abstract|partial|static|file)[[:space:]]+)*class[[:space:]]+([A-Za-z_][A-Za-z0-9_]*).*/\3/p' "$root/$f" 2>/dev/null)
      while IFS= read -r n; do [ -n "$n" ] && names+=("$n"); done <<< "$n"
    done <<< "$files"
    if [ ${#names[@]} -eq "$had" ]; then
      printf "E2E Scope '%s' matches C# files that declare no class" "$tok"
      return 1
    fi
  done
  [ ${#names[@]} -gt 0 ] || { printf '%s' "$scope"; return 0; }
  # Once each, in order: two parts of a partial class are one class.
  files=$(printf '%s\n' "${names[@]}" | awk '!seen[$0]++')
  names=()
  while IFS= read -r n; do names+=("$n"); done <<< "$files"
  style=$(dotnet_filter_style "$root")
  case "$style" in
    none)
      echo "E2E Scope names C# files, and testFilterStyle: none never filters — running the full suite." >&2
      return 0 ;;
    mtp)
      for n in "${names[@]}"; do args="$args --filter-class '*$n*'"; done
      args="${args# } --ignore-exit-code 8" ;;
    *)
      flag=$(wf_cfg test_filter_flag --filter)
      for n in "${names[@]}"; do filter="$filter|FullyQualifiedName~$n"; done
      args="$flag '${filter#|}'" ;;
  esac
  echo "E2E Scope names C# files; dotnet test runs them as their classes: $args" >&2
  printf '%s' "$args"
}
if [ "$extras_cfg" = "test_only_e2e" ] && [ -n "${extra_args//[[:space:]]/}" ] \
   && printf '%s' "$TEST_CMD" | grep -E '(^|[[:space:]/])dotnet[[:space:]]+test([[:space:]]|$)' >/dev/null; then
  # On failure the scope stays as written, so a detached child meets the same
  # error and records it where lv-suite-wait.sh looks.
  if resolved=$(dotnet_e2e_scope "$extra_args"); then
    extra_args="$resolved"
  else
    scope_error="$resolved"
  fi
fi

# What actually runs: the configured command plus whatever the caller's scope
# flag resolves to. An empty test_exclude_e2e leaves the full suite, and the
# receipt says so — the key below is over this string, so a filtered pass can
# never stand in for a full one.
EXTRAS=""
[ -n "$extras_cfg" ] && EXTRAS=$(wf_cfg "$extras_cfg")
[ -n "$extra_args" ] && EXTRAS="${EXTRAS:+$EXTRAS }$extra_args"
TEST_RUN="$TEST_CMD${EXTRAS:+ $EXTRAS}"
SCOPE="full"
[ -n "$EXTRAS" ] && SCOPE="filtered"
if $build_only; then
  TEST_RUN="true # no test in the plan's scope: build only (testMode: relaxed)"
  SCOPE="none"
fi
if $smoke; then
  TEST_RUN=$(wf_cfg smoke_command)
  [ -n "$TEST_RUN" ] || TEST_RUN="true # no smoke_command in levain.yml: build only (testMode: relaxed)"
  SCOPE="smoke"
fi

BUILD_CMD=""
$do_build && BUILD_CMD=$(wf_cfg build_command)

LOG_DIR="$DEVELOP_ROOT/.claude/orchestrator/logs"
mkdir -p "$LOG_DIR" 2>/dev/null || LOG_DIR="${TMPDIR:-/tmp}"
# The pid as well as the second: two runs started in the same second would
# otherwise share one log, and one receipt would describe the other run.
LOG="${child:-$LOG_DIR/suite-$label-$(date +%Y%m%d-%H%M%S)-$$.log}"

# ── The key ───────────────────────────────────────────────────────────────

sha256() { { shasum -a 256 2>/dev/null || sha256sum; } | awk '{print $1}'; }

tree_now() { git rev-parse --verify --quiet 'HEAD^{tree}' 2>/dev/null || true; }

# Clean means nothing outside the tree hash could have reached the suite:
# no staged, unstaged or untracked change. Ignored output does not count.
clean_now() {
  local st
  st=$(git status --porcelain 2>/dev/null) || { echo 0; return; }
  [ -z "$st" ] && echo 1 || echo 0
}

# One line per tool: "<probe> => <first line it printed>". The probes run
# here, in the caller's tree and environment, because that is what the suite
# runs under — a global.json or .nvmrc in the tree picks the version.
toolchain_lines() {
  local probes=() p first
  while IFS= read -r p; do [ -n "$p" ] && probes+=("$p"); done < <(wf_cfg_list suiteToolchain)
  if [ ${#probes[@]} -eq 0 ]; then
    for p in "dotnet --version" "node --version" "npm --version" \
             "python3 --version" "go version" "rustc --version" "java -version"; do
      command -v "${p%% *}" >/dev/null 2>&1 && probes+=("$p")
    done
  fi
  for p in ${probes[@]+"${probes[@]}"}; do
    first=$(eval "$p" < /dev/null 2>&1 | head -1)
    printf '%s => %s\n' "$p" "$first"
  done
  printf 'DOTNET_ROOT=%s\nJAVA_HOME=%s\n' "${DOTNET_ROOT:-}" "${JAVA_HOME:-}"
}

# The values of suiteKeyEnv go into the hash and nowhere else. Their NAMES
# may be printed; a value is somebody's secret as often as not.
env_lines() {
  local n
  while IFS= read -r n; do
    [ -n "$n" ] || continue
    printf '%s=%s\n' "$n" "$(printenv "$n" 2>/dev/null || true)"
  done < <(wf_cfg_list suiteKeyEnv)
}

# key <build command, or empty> — over components computed once below.
key_for() {
  printf 'tree=%s\ntest=%s\nbuild=%s\nrunner=%s\n%s\n%s\n' \
    "$K_TREE" "$TEST_RUN" "${1:-}" "$K_RUNNER" "$K_TOOLCHAIN" "$K_ENV" | sha256
}

# runner_hash — what this harness contributes to a run: this script and the
# per-run temp dir it hands the tests (lv-run-tmp.sh). Not the Levain
# VERSION: a release that touches neither changes nothing a test can see, and
# keying on it reran a client's 13-minute suite on an identical tree after
# every library release (a client's LVI-059).
runner_hash() {
  local f
  for f in "$SELF_DIR/lv-suite-run.sh" "$SELF_DIR/lv-run-tmp.sh"; do
    [ -f "$f" ] && { printf '%s\n' "${f##*/}"; cat "$f"; }
  done | sha256
}

K_TREE=""; K_CLEAN=0; K_LEVAIN=""; K_RUNNER=""; K_TOOLCHAIN=""; K_ENV=""
REQ_KEY=""; SATISFIES=""
compute_key() {
  K_TREE=$(tree_now)
  K_CLEAN=$(clean_now)
  K_LEVAIN=$(tr -d '[:space:]' < "$DEVELOP_ROOT/.claude/workflow-version" 2>/dev/null || true)
  K_LEVAIN="${K_LEVAIN:-unknown}"
  K_RUNNER=$(runner_hash)
  K_TOOLCHAIN=$(toolchain_lines)
  K_ENV=$(env_lines)
  [ -n "$K_TREE" ] || return 0
  REQ_KEY=$(key_for "$BUILD_CMD")
  # A build+suite pass also vouches for the suite alone.
  SATISFIES="$REQ_KEY"
  [ -n "$BUILD_CMD" ] && SATISFIES="$REQ_KEY $(key_for "")"
}

field() { sed -n "s/^$2=//p" "$1" 2>/dev/null | head -1; }

# Newest passing, clean, non-reused receipt whose SUITE_SATISFIES holds the key.
find_receipt() {
  local want="$1" st meta
  for st in $(ls -t "$LOG_DIR"/*.status 2>/dev/null); do
    meta="${st%.status}.meta"
    [ -f "$meta" ] || continue
    # A flaky pass (LVI-072) is a pass: its failures passed when rerun.
    case "$(field "$st" SUITE_RESULT)" in "pass (exit 0)"|"pass (flaky: "*) ;; *) continue ;; esac
    [ "$(field "$st" SUITE_CLEAN_END)" = "1" ] || continue
    [ "$(field "$meta" SUITE_CLEAN)" = "1" ] || continue
    [ -z "$(field "$meta" SUITE_REUSED_FROM)" ] || continue
    case " $(field "$meta" SUITE_SATISFIES) " in
      *" $want "*) printf '%s' "${st%.status}"; return 0 ;;
    esac
  done
  return 1
}

write_meta() {
  {
    printf 'SUITE_LABEL=%s\nSUITE_DIR=%s\nSUITE_BRANCH=%s\nSUITE_TIP=%s\nSUITE_STARTED=%s\n' \
      "$label" "$(pwd -P)" \
      "$(git branch --show-current 2>/dev/null || echo '(detached)')" \
      "$(git rev-parse HEAD 2>/dev/null || echo unknown)" \
      "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    printf 'SUITE_SCOPE=%s\nSUITE_TREE=%s\nSUITE_CLEAN=%s\nSUITE_CMD_HASH=%s\nSUITE_LEVAIN=%s\n' \
      "$SCOPE" "${K_TREE:-unknown}" "$K_CLEAN" \
      "$(printf 'test=%s\nbuild=%s\n' "$TEST_RUN" "$BUILD_CMD" | sha256)" "$K_LEVAIN"
    printf 'SUITE_RUNNER=%s\n' "$K_RUNNER"
    printf 'SUITE_TOOLCHAIN=%s\n' "$(printf '%s' "$K_TOOLCHAIN" | tr '\n' ';')"
    printf 'SUITE_KEY=%s\n' "${REQ_KEY:-none}"
    # Only a clean tree's run can vouch for anything later.
    [ "$K_CLEAN" = "1" ] && [ -n "$SATISFIES" ] && printf 'SUITE_SATISFIES=%s\n' "$SATISFIES"
    [ -n "${1:-}" ] && printf 'SUITE_REUSED_FROM=%s\n' "$1"
  } > "$LOG.meta"
}

# receipt_is_full — the filtered command matched no test and the full suite is
# about to run in its place, so the receipt must describe that run. It was
# written for the command asked for: a 52-minute, 974-test pass stayed
# SUITE_SCOPE=filtered, so lv-suite-receipts.sh --for skipped it and the next
# full-suite --reuse ran it all again (a client's LVI-069). Call it after
# TEST_RUN is the full command. SUITE_KEY stays the key that was asked for;
# SUITE_SATISFIES gains the full suite's, only if this is still the clean tree
# the receipt names.
receipt_is_full() {
  local sat
  SCOPE="full"
  sat=$(field "$LOG.meta" SUITE_SATISFIES)
  compute_key
  if [ -n "$sat" ] && [ "$K_CLEAN" = "1" ] && [ "$K_TREE" = "$(field "$LOG.meta" SUITE_TREE)" ]; then
    sat="$sat $SATISFIES"
  fi
  {
    grep -vE '^SUITE_(SCOPE|CMD_HASH|SATISFIES)=' "$LOG.meta"
    printf 'SUITE_SCOPE=full\nSUITE_CMD_HASH=%s\n' \
      "$(printf 'test=%s\nbuild=%s\n' "$TEST_RUN" "$BUILD_CMD" | sha256)"
    [ -n "$sat" ] && printf 'SUITE_SATISFIES=%s\n' "$sat"
  } > "$LOG.meta.tmp"
  mv -f "$LOG.meta.tmp" "$LOG.meta"
}

# deploy_miss_reason — why the deploy stage found no release pass to reuse,
# against the newest passing release receipt (a client's LVI-071). The usual
# answer is that main's tree is not release's: something on main that release
# lacks, which the promote merge's own tree check names path by path.
deploy_miss_reason() {
  local st meta rtree
  for st in $(ls -t "$LOG_DIR"/suite-release-*.status 2>/dev/null); do
    meta="${st%.status}.meta"
    [ "$(field "$st" SUITE_RESULT)" = "pass (exit 0)" ] || continue
    [ -z "$(field "$meta" SUITE_REUSED_FROM)" ] || continue
    rtree=$(field "$meta" SUITE_TREE)
    if [ "$rtree" != "$K_TREE" ]; then
      echo "Deploy: tree does not match release pass ${st%.status} — main's tree ${K_TREE:0:12}, release passed ${rtree:0:12}."
    else
      echo "Deploy: tree matches release pass ${st%.status}, but its command, build, toolchain, runner (lv-suite-run.sh) or suiteKeyEnv differ — or it ran on a dirty tree."
    fi
    return 0
  done
  echo "Deploy: no passing release receipt to compare against."
}

# ── Reuse ─────────────────────────────────────────────────────────────────

if [ -z "$child" ]; then
  compute_key

  if [ -n "$reuse_stage" ]; then
    # Default `deploy` (a client's LVI-071). With `release`, a deploy whose
    # merged main is the very tree release just passed ran the whole suite
    # again: 61+ deploy suites in one client, each repeating a release pass on
    # the same content. The key is unchanged — tree, commands, toolchain,
    # Levain version, suiteKeyEnv — so a deploy reuses only that exact tree,
    # and a governed project's full suite still ran on it, at release.
    policy=$(wf_cfg suiteReuse)
    policy="${policy:-deploy}"
    case "$policy:$reuse_stage" in
      release:release|deploy:release|deploy:deploy) reuse=true ;;
      none:*|release:deploy)
        [ "$reuse_stage" = "deploy" ] && echo "Deploy: suiteReuse: $policy — not reusing a release pass; running the suite." >&2 ;;
      *) echo "lv-suite-run: suiteReuse: '$policy' / --reuse-stage '$reuse_stage' not understood — running the suite." >&2 ;;
    esac
  fi
  if $no_reuse || [ "${LV_SUITE_REUSE:-1}" = "0" ]; then reuse=false; fi

  if $reuse; then
    if [ -z "$REQ_KEY" ]; then
      echo "Reuse: not a git tree here — running the suite." >&2
    elif [ "$K_CLEAN" != "1" ]; then
      echo "Reuse: the tree has uncommitted or untracked changes — running the suite." >&2
    elif orig=$(find_receipt "$REQ_KEY"); then
      [ "$reuse_stage" = "deploy" ] && echo "Deploy: tree matches release pass $orig" >&2
      ost="$orig.status"
      ended=$(field "$ost" SUITE_ENDED)
      otip=$(field "$ost" SUITE_TIP); otip="${otip:0:9}"
      ocmd=$(field "$ost" SUITE_CMD)
      result="pass (reused $orig, ${otip:-?}, ${ended:-?})"
      # What the original ran, which is the full suite when its filter matched
      # nothing — not what this request would have been.
      oscope=$(field "$orig.meta" SUITE_SCOPE)
      [ -n "$oscope" ] && SCOPE="$oscope"
      write_meta "$orig"
      {
        echo "Reused a passing receipt — the suite was NOT run again."
        echo "  same tree ${K_TREE:0:12}, command, toolchain and Levain version as:"
        echo "  $orig"
        echo "  Its full output is in that log. Force a real run with --no-reuse."
      } | tee "$LOG"
      {
        printf 'SUITE_CMD=%s\nSUITE_LOG=%s\nSUITE_REUSED_FROM=%s\nSUITE_RESULT=%s\n' \
          "$ocmd" "$LOG" "$orig" "$result"
        printf 'SUITE_BRANCH=%s\nSUITE_TIP=%s\nSUITE_ENDED=%s\nSUITE_CLEAN_END=1\n' \
          "$(git branch --show-current 2>/dev/null || echo '(detached)')" \
          "$(git rev-parse HEAD 2>/dev/null || echo unknown)" \
          "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
      } > "$LOG.status"
      if $detach; then
        # lv-suite-wait.sh collects it, as for any detached run.
        echo "SUITE_HANDLE=$LOG"
        echo "Wait for it: lv-suite-wait.sh $LOG"
      else
        printf 'READ_AT=%s\nREAD_BY_PID=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$$" > "$LOG.status.read" 2>/dev/null || true
      fi
      printf 'SUITE_CMD=%s\nSUITE_LOG=%s\nSUITE_REUSED_FROM=%s\nSUITE_RESULT=%s\n' \
        "$ocmd" "$LOG" "$orig" "$result"
      exit 0
    else
      echo "Reuse: no passing receipt for this tree, command and toolchain — running the suite." >&2
      [ "$reuse_stage" = "deploy" ] && deploy_miss_reason >&2
    fi
  fi
fi

# ── --detach: hand the run to a process that outlives this call ───────────
#
# `setsid` where it exists, `nohup` otherwise: the child must survive the
# session that started it, because the whole point is that the session cannot
# hold a 13-minute foreground call. The status file is written by the child
# when it finishes and is the only thing lv-suite-wait.sh trusts — a running
# child has none, which is exactly how "still running" is told apart from
# "finished and passed".
if $detach && [ -z "$child" ]; then
  rm -f "$LOG.status" "$LOG.status.read"
  # Create the handle here, not in the child: lv-suite-wait.sh tells "bad
  # handle" from "not finished yet" by whether the log exists, and a child that
  # has not been scheduled yet would otherwise look like a typo.
  : > "$LOG"
  # What was under test, recorded before the run rather than reconstructed
  # after it. A verdict nobody collected is only useful if the tree it measured
  # can still be named — see lv-suite-receipts.sh (client-a WFI-266).
  write_meta
  args=(--label "$label")
  $do_build && args+=(--build)
  $build_only && args+=(--build-only-child)
  $smoke && args+=(--smoke-child)
  [ "$extras_cfg" = "test_exclude_e2e" ] && args+=(--exclude-e2e)
  [ "$extras_cfg" = "test_only_e2e" ] && args+=(--only-e2e)
  [ -n "$extra_args" ] && args+=(--extra-args "$extra_args")
  launcher=(nohup)
  command -v setsid >/dev/null 2>&1 && launcher=(setsid nohup)
  LV_SUITE_CHILD_LOG="$LOG" "${launcher[@]}" "$0" "${args[@]}" >/dev/null 2>&1 &
  echo "SUITE_LOG=$LOG"
  echo "SUITE_HANDLE=$LOG"
  echo "SUITE_RESULT=running (detached pid $!)"
  echo "Wait for it: lv-suite-wait.sh $LOG"
  exit 0
fi

# An inline run records its receipt too: the next step may reuse it.
[ -z "$child" ] && write_meta
# The process the suite lives in, so lv-regress.sh can tell a run in progress
# from one that was killed. A detached run's child appends its own.
printf 'SUITE_PID=%s\n' "$$" >> "$LOG.meta"

# The child records its verdict where lv-suite-wait.sh will look for it. A
# `trap` rather than a line at the bottom: a child killed mid-suite must leave
# a verdict that says so, not an absent file that reads as "still running"
# forever.
#
# The same exit path gives back the machine-wide suite slot (LVI-070): a run
# that dies holding it would otherwise queue every suite on the machine behind
# a dead pid until somebody reaped it.
finished=false
RUN_RESULT=""
QUEUE_ENTRY=""
#
# A run that dies still queued for its slot ran no test, and says so (a
# client's LVI-003): a reboot ended about twenty queued suites at once, and
# each one read as a red suite.
on_exit() {
  if [ -n "$child" ] && ! $finished && [ -n "$QUEUE_ENTRY" ]; then
    wf_suite_never_ran "$LOG"
  elif [ -n "$child" ] && ! $finished; then
    printf "SUITE_LOG=%s\nSUITE_RESULT=fail (the suite process died before it finished — see the log)\n" "$LOG" > "$LOG.status"
  fi
  slot_release
  # A pass's temp files are spent; anything else keeps them for diagnosis
  # (LVI-077). lv-housekeep.sh removes those two days on.
  case "$RUN_RESULT" in pass*) [ -n "$RUN_TMP" ] && rm -rf "$RUN_TMP" ;; esac
}

# ── Per-run temp dir (a client's LVI-077) ────────────────────────────────
#
# The build and the suite run with TMPDIR, TMP and TEMP at a fresh
# $TMPDIR/lv-run-<label>-<id>/ (lv-run-tmp.sh): a client's $TMPDIR had grown
# to ~7 GB in 171k entries from test runs. Removed after a pass; after a fail
# it is kept, and named in the receipt as SUITE_TMP_KEPT=. The library does not
# edit a project's tests, so what they still write straight to the machine's
# temp dir is named as SUITE_TMP_LEAKS= — the top-level names that appeared
# there during the run — and left where it is.
RUN_TMP=""; PARENT_TMP=""
run_tmp_setup() {
  [ -z "$RUN_TMP" ] || return 0
  PARENT_TMP="${TMPDIR:-/tmp}"; PARENT_TMP="${PARENT_TMP%/}"
  RUN_TMP=$(wf_run_tmp_make "$label") || { RUN_TMP=""; return 0; }
  # The start of the run, as a file nothing else writes: what appeared in the
  # machine's temp dir after it is what the run left there. One pass of find
  # rather than two listings: that dir can hold six figures of entries.
  : > "$RUN_TMP/.lv-run-start"
  export TMPDIR="$RUN_TMP/" TMP="$RUN_TMP" TEMP="$RUN_TMP"
}
tmp_receipt() {
  local leaks
  [ -n "$RUN_TMP" ] || return 0
  case "$1" in pass*) ;; *) printf 'SUITE_TMP_KEPT=%s\n' "$RUN_TMP" ;; esac
  leaks=$(find "$PARENT_TMP" -mindepth 1 -maxdepth 1 -newer "$RUN_TMP/.lv-run-start" ! -name 'lv-run-*' 2>/dev/null \
    | sed 's|.*/||' | sort | head -10 | paste -sd ';' -)
  [ -n "$leaks" ] && printf 'SUITE_TMP_LEAKS=%s\n' "$leaks"
  return 0
}

# ── What the run costs (the coordinator's LVI-119) ───────────────────────
#
# From the slot on, lv-resources.sh follows this process and all it starts. The
# receipt gets SUITE_RAN= (seconds, waiting left out), SUITE_CPU= (processor
# seconds), SUITE_CPU_PEAK= (cores) and SUITE_MEM_PEAK= (MB), and the machine's
# history one line. A measurement that fails never touches the verdict.
RUN_T0=0
usage_start() {
  [ "$SCOPE" != none ] || return 0
  RUN_T0=$(date +%s)
  [ -x "$SELF_DIR/lv-resources.sh" ] || return 0
  "$SELF_DIR/lv-resources.sh" _watch "$$" "$LOG.usage" </dev/null >/dev/null 2>&1 &
}
usage_receipt() {   # <result>
  local ran cpu peak mem
  [ "$RUN_T0" -gt 0 ] || return 0
  ran=$(( $(date +%s) - RUN_T0 ))
  printf 'SUITE_RAN=%s\n' "$ran"
  IFS=$'\t' read -r cpu peak mem 2>/dev/null < "$LOG.usage" || return 0
  printf 'SUITE_CPU=%s\nSUITE_CPU_PEAK=%s\nSUITE_MEM_PEAK=%s\n' "$cpu" "$peak" "$mem"
  [ "${INCONCLUSIVE:-0}" = 1 ] || "$SELF_DIR/lv-resources.sh" _record "$(slot_project)" \
    "${reuse_stage:-$label}" "$SCOPE" "$1" "$ran" "$LOG.usage" >/dev/null 2>&1
  return 0
}
trap on_exit EXIT
trap 'exit 143' INT TERM

# ── Suite slots (a client's LVI-070) ─────────────────────────────────────
#
# A full suite waits for a machine-wide slot (lv-orch-lib.sh, wf_slot_*) before
# its build starts. Several at once on one machine took a ~7-minute suite to
# 30-60 minutes, and the host-start timeouts that contention causes failed
# runs that were then run whole again. A filtered feature-branch run does not
# queue; it is small, and holding it behind a deploy would cost more than the
# contention it avoids.
#
# The queue is FIFO by request time within a class: deploy first, then
# release, then everything else — under the machine's project order and plan
# boosts when a person has set them (wf_slot_schedule, LVI-117). Waiting prints SUITE_QUEUED every minute, and
# is not part of the run: the receipt records it as SUITE_QUEUED=<seconds>
# (queued=<seconds> in the log), and lv-suite-wait.sh reports a detached run
# still waiting for its slot as `queued`, not `running`.
SLOT_HELD=""
SLOT_POOL=""
QUEUE_ENTRY=""
QUEUED_S=0
slot_release() {
  [ -n "$QUEUE_ENTRY" ] && rm -f "$QUEUE_ENTRY"
  [ -n "$SLOT_HELD" ] && rm -rf "$SLOT_HELD"
  rm -f "$LOG.queued"
  QUEUE_ENTRY=""; SLOT_HELD=""; SLOT_POOL=""
}
slot_project() {
  local p
  p=$(wf_cfg project_slug)
  printf '%s' "${p:-$(basename "$DEVELOP_ROOT")}"
}
# slot_acquire [scoped] — the full-suite pool, or the scoped one (LVI-081). A
# run holding a slot of the other pool gives it back first: a filtered run
# that falls back to the full suite trades its scoped slot for a full one.
#
# An attended run (no LV_UNATTENDED) waits at most LV_SUITE_ATTENDED_MAX_WAIT
# seconds (600) for a scoped slot, then runs anyway with a warning: a person at
# a terminal is not queued behind the daemons' work indefinitely.
slot_acquire() {
  local pool="${1:-}"
  if [ -n "$SLOT_HELD" ]; then
    [ "$SLOT_POOL" = "$pool" ] && return 0
    slot_release
  fi
  local dir n stage prio t0 now last=0 turn i holder ahead label_n live=1
  local max_wait="" why
  dir=$(wf_slot_dir "$pool")
  n=$(wf_slot_count "$pool")
  label_n="$n"; [ -n "$pool" ] && label_n="$n $pool"
  if [ "$pool" = scoped ] && [ "${LV_UNATTENDED:-}" != 1 ]; then
    max_wait="${LV_SUITE_ATTENDED_MAX_WAIT:-600}"
  fi
  stage="${reuse_stage:-$label}"
  prio=$(wf_slot_priority "$stage")
  mkdir -p "$dir/queue" 2>/dev/null || return 0
  t0=$(date +%s)
  QUEUE_ENTRY=$(printf '%s/queue/%s-%010d-%s' "$dir" "$prio" "$t0" "$$")
  # Only a live project's deploy or release goes ahead of the project order.
  wf_prelaunch && live=0
  printf 'project=%s\nstage=%s\nsince=%s\nlive=%s\n' "$(slot_project)" "$stage" \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$live" > "$QUEUE_ENTRY"
  while :; do
    wf_slot_reap "$pool"
    turn=$(wf_slot_schedule "$pool" | awk -F'\t' -v e="${QUEUE_ENTRY##*/}" '$3 == e { print $1 "\t" $2 "\t" $7 }') || turn=""
    # The load gate: no suite starts beside another, in either pool, while the
    # machine is past its load limit (LVI-112).
    why=""
    wf_slot_reap; wf_slot_reap scoped
    if ls -d "$(wf_slot_dir)"/slot-* >/dev/null 2>&1 || ls -d "$(wf_slot_dir scoped)"/slot-* >/dev/null 2>&1; then
      why=$(wf_load_held) || why=""
    fi
    case "$turn" in *kept*) [ -n "$why" ] || why="${turn##*$'\t'}" ;; esac
    if [ -z "$why" ] && [ "$(cut -f2 <<< "$turn")" = start ]; then
      for ((i = 0; i < n; i++)); do
        if mkdir "$dir/slot-$i" 2>/dev/null; then
          printf 'pid=%s\nproject=%s\nstage=%s\nstarted=%s\n' "$$" "$(slot_project)" \
            "$stage" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$dir/slot-$i/info"
          SLOT_HELD="$dir/slot-$i"; SLOT_POOL="$pool"
          rm -f "$QUEUE_ENTRY" "$LOG.queued"; QUEUE_ENTRY=""
          QUEUED_S=$(( $(date +%s) - t0 ))
          echo "  slot:   queued=${QUEUED_S}s (slot $i of $label_n)" | tee -a "$LOG"
          return 0
        fi
      done
    fi
    now=$(date +%s)
    if [ -n "$max_wait" ] && [ $((now - t0)) -ge "$max_wait" ]; then
      rm -f "$QUEUE_ENTRY" "$LOG.queued"; QUEUE_ENTRY=""
      QUEUED_S=$((now - t0))
      echo "  slot:   WARNING — attended run waited ${QUEUED_S}s for a $pool slot; running without one" | tee -a "$LOG"
      return 0
    fi
    if [ $((now - last)) -ge "${LV_SUITE_QUEUE_NOTICE:-60}" ]; then
      last=$now
      holder=$(cat "$dir"/slot-*/info 2>/dev/null | awk -F= '
        $1 == "project" { p = $2 } $1 == "stage" { s = $2 }
        $1 == "started" { if (!t || $2 < t) { t = $2; out = p " " s " since " $2 } }
        END { print out }')
      if [ -z "$holder" ]; then
        ahead=$(ls "$dir/queue" 2>/dev/null | sort | head -1)
        [ -n "$ahead" ] && holder=$(awk -F= '$1=="project"{p=$2} $1=="stage"{s=$2} $1=="since"{t=$2} END{print p " " s " since " t}' "$dir/queue/$ahead" 2>/dev/null)
      fi
      echo "SUITE_QUEUED behind ${holder:-another suite}${why:+ ($why)}" | tee -a "$LOG"
      printf 'SUITE_QUEUED=behind %s\nQUEUED_SINCE=%s\nQUEUED_AHEAD=%s\n' "${holder:-another suite}" "$t0" "${turn%%$'\t'*}" > "$LOG.queued"
    fi
    sleep "${LV_SUITE_SLOT_POLL:-2}"
  done
}

# Runs where the caller is standing, on purpose: /lv-release tests the local
# merge inside release-branches/release, /lv-deploy tests merged `main` inside
# release-branches/main. Running either from the develop root would test
# develop — the wrong-tree-reported-as-success class (WFI-105, WFI-225).
echo "Running the configured suite in $(pwd)" | tee "$LOG"
echo "  branch: $(git branch --show-current 2>/dev/null || echo '(detached)')" | tee -a "$LOG"
echo "  head:   $(git rev-parse --short HEAD 2>/dev/null || echo unknown)" | tee -a "$LOG"

rc=0

# The receipt, in one place. A detached child's stdout goes nowhere, so its
# copy has to land in the status file — same three lines, so a caller reads an
# identical receipt whether it ran the suite inline or waited for one.
EXTRA_RECEIPT=""   # SUITE_FLAKY= / SUITE_FAILED= lines, from the rerun below
finish() {
  local result="$1" cmd="$2" clean_end=0 tmp_lines usage_lines
  RUN_RESULT="$result"
  tmp_lines=$(tmp_receipt "$result")
  usage_lines=$(usage_receipt "$result") || true
  [ -n "$SLOT_HELD" ] && printf 'SUITE_QUEUED=%s\n' "$QUEUED_S"
  [ -n "$tmp_lines" ] && printf '%s\n' "$tmp_lines"
  [ -n "$EXTRA_RECEIPT" ] && printf '%s\n' "$EXTRA_RECEIPT"
  printf 'SUITE_CMD=%s\nSUITE_LOG=%s\nSUITE_RESULT=%s\n' "$cmd" "$LOG" "$result"
  # Still the tree it started on, still clean? A commit or an edit made
  # during the run means the pass measured something no longer standing here,
  # so it may be reported but never reused.
  if [ "$(field "$LOG.meta" SUITE_CLEAN)" = "1" ] \
     && [ "$(tree_now)" = "$(field "$LOG.meta" SUITE_TREE)" ] \
     && [ "$(clean_now)" = "1" ]; then
    clean_end=1
  elif [ "$(field "$LOG.meta" SUITE_CLEAN)" = "1" ]; then
    # Started clean, ended dirty: usually the suite itself writes output the
    # project does not ignore (TestResults/, coverage/). Say which, or every
    # receipt here is silently unusable.
    {
      echo "Receipt not reusable: the tree changed during the run. First changes:"
      git status --porcelain 2>/dev/null | head -3 | sed 's/^/  /'
      echo "  Ignore what the suite writes (.gitignore) to make its passes reusable."
    } | tee -a "$LOG" >&2
  fi
  finished=true
  # A pass's results file is spent; a fail's is kept beside its log.
  case "$result" in pass*) [ -n "$RESULTS_DIR" ] && rm -rf "$RESULTS_DIR" ;; esac
  # The tip is stamped into the verdict, not left to be inferred from the
  # log's first lines. A green run whose caller vanished is re-usable only by
  # someone who can prove it measured the tree in front of them (WFI-266).
  {
    printf 'SUITE_CMD=%s\nSUITE_LOG=%s\nSUITE_RESULT=%s\n' "$cmd" "$LOG" "$result"
    printf 'SUITE_BRANCH=%s\nSUITE_TIP=%s\nSUITE_ENDED=%s\nSUITE_CLEAN_END=%s\n' \
      "$(git branch --show-current 2>/dev/null || echo '(detached)')" \
      "$(git rev-parse HEAD 2>/dev/null || echo unknown)" \
      "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$clean_end"
    [ "${INCONCLUSIVE:-0}" = "1" ] && printf 'SUITE_INCONCLUSIVE=1\n'
    [ -n "$SLOT_HELD" ] && printf 'SUITE_QUEUED=%s\n' "$QUEUED_S"
    [ -n "$tmp_lines" ] && printf '%s\n' "$tmp_lines"
    [ -n "$usage_lines" ] && printf '%s\n' "$usage_lines"
    [ -n "$EXTRA_RECEIPT" ] && printf '%s\n' "$EXTRA_RECEIPT"
  } > "$LOG.status"
  # Inline, the verdict reached its caller on stdout just now — so it is
  # collected, and lv-suite-receipts.sh --abandoned must not list it.
  if [ -z "$child" ]; then
    printf 'READ_AT=%s\nREAD_BY_PID=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$$" > "$LOG.status.read" 2>/dev/null || true
  fi
}

if [ -n "$scope_error" ]; then
  echo "  $scope_error — fix the plan's ## E2E Scope; no test ran." | tee -a "$LOG"
  finish "fail ($scope_error; no test ran)" "$TEST_RUN"
  exit 1
fi

# covers_whole_suite — does this filtered run select every test anyway? Six
# clients declared `testScopes: unit: <Project>.Tests`, the name of their only
# test assembly, so each verify ran the whole suite from the scoped pool: up to
# four whole suites at once on 12 cores, load 60-120 (the coordinator's LVI-111).
#
# Answered for `dotnet test` only, where a scope is a name: yes when every test
# project's name contains one of the filter's values. An exclusion or an "and"
# narrows in ways this does not work out, so those stay scoped.
covers_whole_suite() {
  local projects p name values v hit
  case "$TEST_CMD" in *"dotnet test"*) ;; *) return 1 ;; esac
  case "$EXTRAS" in *'!'*|*'&'*|*--filter-not-*) return 1 ;; esac
  values=$(printf '%s\n' "$EXTRAS" \
    | grep -oE "FullyQualifiedName~[A-Za-z0-9_.]+|--filter-(class|namespace)[ =]+[\"']?\*?[A-Za-z0-9_.]+" \
    | sed -E "s/^FullyQualifiedName~//; s/^--filter-(class|namespace)[ =]+[\"']?\*?//" | sort -u)
  [ -n "$values" ] || return 1
  projects=$(git ls-files -z -- '*.csproj' 2>/dev/null \
    | xargs -0 grep -lE 'Microsoft\.NET\.Test\.Sdk|<IsTestProject>true|Include="(xunit|TUnit|MSTest|NUnit)' 2>/dev/null) || true
  [ -n "$projects" ] || return 1
  while IFS= read -r p; do
    name=$(basename "$p" .csproj)
    hit=false
    while IFS= read -r v; do
      case "$name." in *"$v"*) hit=true; break ;; esac
    done <<< "$values"
    $hit || return 1
  done <<< "$projects"
  return 0
}

# The core cap. A lower DOTNET_PROCESSOR_COUNT already in the environment wins.
suite_cores="${LV_SUITE_CORES:-$(wf_operator_cfg suite.cores)}"
case "$suite_cores" in
  ''|0|*[!0-9]*) ;;
  *)
    export LV_SUITE_CORES="$suite_cores"
    case "${DOTNET_PROCESSOR_COUNT:-}" in
      ''|*[!0-9]*) export DOTNET_PROCESSOR_COUNT="$suite_cores" ;;
      *) [ "$DOTNET_PROCESSOR_COUNT" -le "$suite_cores" ] || export DOTNET_PROCESSOR_COUNT="$suite_cores" ;;
    esac
    echo "  cores:  at most $suite_cores" | tee -a "$LOG"
    ;;
esac

# The full suite queues for a full-suite slot; a filtered or smoke run for a
# scoped one (LVI-081). A scope that falls back to the full suite trades its
# slot at that point (below).
case "$SCOPE" in
  full)            slot_acquire ;;
  filtered)
    if covers_whole_suite; then
      echo "  slot:   the filter names every test project, so this queues as a full suite" | tee -a "$LOG"
      slot_acquire
    else
      slot_acquire scoped
    fi ;;
  smoke)           slot_acquire scoped ;;
esac
run_tmp_setup
usage_start

if [ -n "$BUILD_CMD" ]; then
  echo "  build:  $BUILD_CMD" | tee -a "$LOG"
  # `< /dev/null`: a build or test step that reads stdin blocks forever
  # otherwise, with no failure and no output to show for it (WFI-240).
  set -o pipefail
  eval "$BUILD_CMD" < /dev/null 2>&1 | tee -a "$LOG"
  rc=${PIPESTATUS[0]}
  if [ "$rc" -ne 0 ]; then
    echo ""
    finish "fail (build exit $rc — the suite never ran)" "$BUILD_CMD"
    exit 1
  fi
fi

echo "  suite:  $TEST_RUN" | tee -a "$LOG"
# test_only_e2e alone, with no plan scope, falls back to the full suite when it
# matches nothing (below). Say so up front: whoever reads only the head of the
# log otherwise takes a full run for a filtered one (a client's LVI-069).
full_if_none=false
[ "$SCOPE" = "filtered" ] && [ "$extras_cfg" = "test_only_e2e" ] && [ -z "$extra_args" ] && full_if_none=true
if $full_if_none; then
  echo "  scope:  FILTERED — if this matches no test, the full suite runs after it, under its own suite: line" | tee -a "$LOG"
elif [ "$SCOPE" = "filtered" ]; then
  echo "  scope:  FILTERED — not a full-suite run" | tee -a "$LOG"
fi
[ "$SCOPE" = "smoke" ] && echo "  scope:  SMOKE — not a full-suite run" | tee -a "$LOG"
[ "$SCOPE" = "none" ] && echo "  scope:  NONE — no test runs here" | tee -a "$LOG"
echo "" | tee -a "$LOG"

# no_tests_ran <from-line> — did the output from that line of the log on show a
# run that executed nothing? An exit 0 is not a pass when no test ran: VSTest
# exits 0 on "No test matches the given testcase filter", and test_only_e2e on
# a project with no E2E-named tests made that a zero-test "pass" on every plan
# (eleven client LVIs). A VSTest banner with no result summary after it is the
# same thing seen from the other side (a 2-second "pass" whose log ended at
# "test files matched the specified pattern").
#
# A filter over a solution matches nothing in SOME of its test projects, and
# each of those says so while another runs its tests. A count above zero
# anywhere is a run that executed something.
no_tests_ran() {
  if tail -n +"$1" "$LOG" | grep -iE 'No test matches the given testcase filter|No tests found|No test files found|(no|zero) tests ran|Total tests: 0\b' >/dev/null; then
    ! tail -n +"$1" "$LOG" | grep -iE '(Passed|Failed|Total|Total tests): *[1-9]' >/dev/null
    return
  fi
  node_none_matched "$1" || no_result_after_banner "$1"
}

# node_none_matched <from-line> — `node --test --test-name-pattern X` where X
# named no test. Node then reports each FILE as one passing test, so a run of
# zero tests read "tests 2 / pass 2" (a client's LVI-069). What ran is the
# summary's count, less the skipped and less the results that are only a file's
# path. Asked only of a name pattern: without one, a test file that is a plain
# script reports itself by path too, and really ran. An indented result is a
# test inside a suite, or inside its file in an old Node, and always counts.
node_none_matched() {
  case "$TEST_RUN" in *--test-name-pattern*) ;; *) return 1 ;; esac
  tail -n +"$1" "$LOG" | sed $'s/\033\\[[0-9;]*m//g' | awk '
    /^(ℹ|#) tests [0-9]+$/   { seen = 1; n += $3; next }
    /^(ℹ|#) skipped [0-9]+$/ { n -= $3; next }
    /# SKIP/ { next }
    /^[ \t]+(✔|✖|ok [0-9]+ -|not ok [0-9]+ -) / { inner = 1; next }
    /^✔ [^ \t]+\.[cm]?[jt]sx? \([0-9.]+ms\)$/ || /^ok [0-9]+ - [^ \t]+\.[cm]?[jt]sx?$/ { n-- }
    END { exit !(seen && !inner && n <= 0) }'
}

# no_result_after_banner <from-line> — the runner announced its test files and
# then printed nothing at all: no summary, no failure. That is the host cutting
# the run short (a hung testhost, a killed process), not a verdict on the code.
# It is still never a pass, but it is INCONCLUSIVE rather than red: a client's
# deploy memoized one as a failed suite and parked a one-commit batch for three
# days, and a manual re-run passed 320/320 in 10 s (LVI-010). The status file
# carries SUITE_INCONCLUSIVE=1 so lv-deploy-suite-memo.sh refuses to record it.
no_result_after_banner() {
  local out
  out=$(tail -n +"$1" "$LOG")
  printf '%s\n' "$out" | grep 'test files\? matched the specified pattern' >/dev/null \
    && ! printf '%s\n' "$out" | grep -iE 'Passed!|Failed!|Total tests:|Passed: +[0-9]|Failed: +[0-9]|summary: *total' >/dev/null
}

# failed_tests <from-line> — how many tests the output from that line on
# reported as failed. A run cut short before its summary (a host build timeout
# killed it) still exits 0 and prints no "Total tests:", so no_tests_ran used
# to call three xUnit [FAIL] lines "nothing was executed" (two client LVI-045/047).
# Counted: xUnit's "[FAIL]" lines or VSTest's "  Failed <Name> [time]" lines,
# whichever is more — `dotnet test` over xUnit prints both for one failure.
#
# Also counted: node --test's own summary, "ℹ fail N" and "ℹ cancelled N" (or
# "# fail N" / "# cancelled N" in TAP). A test file whose promise never settles
# is cancelled, and node can still exit 0: "941 pass, 0 fail, 1 cancelled"
# with "✖ tests/family-race.test.ts" was recorded as a pass, and --reuse then
# handed that pass to a later step (a client's LVI-071). A cancelled test is
# a test that did not pass.
failed_tests_node() {
  tail -n +"$1" "$LOG" | sed $'s/\033\\[[0-9;]*m//g' \
    | awk '/^(ℹ|#) (fail|cancelled) [0-9]+$/ { n += $3 } END { print n + 0 }'
}
failed_tests() {
  local x v n
  x=$(tail -n +"$1" "$LOG" | grep -cE '\[FAIL\]') || true
  v=$(tail -n +"$1" "$LOG" | grep -cE '^[[:space:]]+Failed [A-Za-z_][^[:space:]]* \[') || true
  n=$(failed_tests_node "$1")
  [ "${v:-0}" -gt "${x:-0}" ] && x=$v
  [ "${n:-0}" -gt "${x:-0}" ] && x=$n
  echo "${x:-0}"
}

# ── Failed-only rerun (a client's LVI-072) ───────────────────────────────
#
# A full suite that failed on a few tests is rerun on just those, once, before
# it is called red. Under contention most of a client's failures were
# host-start timeouts that passed alone, and the worker reran the whole suite:
# a deploy failed after an hour, and its rerun took 40 minutes more.
#
#   1..20 failed   rerun only them, with the runner's own filter
#                  all pass  → SUITE_RESULT=pass (flaky: N), SUITE_FLAKY=<names>,
#                              and one Low bug "flaky: <name>" each (filed once,
#                              bumped after); the pass counts for release and deploy
#                  any fail  → SUITE_RESULT=fail, SUITE_FAILED=<only those>; no
#                              automatic full rerun
#   more than 20   a plain fail, no rerun
#
# Names come from the runner's own report, never from scraping its console:
# dotnet (testFilterStyle vstest) writes VSTest's results file (TrxLogger)
# into <log>.results; jest, vitest
# and playwright are read from `test_results_path` when `test_results_format:`
# is junit or json. Anything else is not rerun. LV_SUITE_RERUN=0 turns it off.
RERUN_KIND=""; RESULTS_DIR=""; RESULTS_ARGS=""; RERUN_FLAG=""; RESULTS_PATH=""
rerun_setup() {
  local fmt
  RERUN_KIND=""; RESULTS_ARGS=""
  [ "${LV_SUITE_RERUN:-1}" != "0" ] && [ "$SCOPE" = "full" ] || return 0
  # Arguments are appended to the command; on a compound one they would land
  # on its last part, not on the runner.
  case "$TEST_CMD" in *'&&'*|*';'*|*'|'*) return 0 ;; esac
  if printf '%s' "$TEST_CMD" | grep -E '(^|[[:space:]/])dotnet[[:space:]]+test([[:space:]]|$)' >/dev/null; then
    [ "$(dotnet_filter_style "$(git rev-parse --show-toplevel 2>/dev/null || pwd)")" = "vstest" ] || return 0
    RERUN_KIND=vstest
    RESULTS_DIR="${LOG%.log}.results"
    rm -rf "$RESULTS_DIR"
    # The logger by its URI: the same TrxLogger its short name selects.
    RESULTS_ARGS=" --logger 'logger://Microsoft/TestPlatform/TrxLogger/v1' --results-directory '$RESULTS_DIR'"
    return 0
  fi
  fmt=$(wf_cfg test_results_format)
  RESULTS_PATH=$(wf_cfg test_results_path)
  case "$fmt" in junit|json) ;; *) return 0 ;; esac
  [ -n "$RESULTS_PATH" ] || return 0
  case "$TEST_CMD" in
    *playwright*) RERUN_FLAG="-g" ;;
    *jest*|*vitest*) RERUN_FLAG="-t" ;;
    *) return 0 ;;
  esac
  RERUN_KIND="$fmt"
  rm -f $RESULTS_PATH 2>/dev/null
}

# failed_names → the fully qualified names of the tests the last run's report
# says failed, one per line.
failed_names() {
  local f
  case "$RERUN_KIND" in
    vstest)
      # Every results file the logger wrote, one per test project; read by
      # content, not by name.
      find "$RESULTS_DIR" -type f 2>/dev/null | while IFS= read -r f; do
        grep -q '<UnitTestResult' "$f" 2>/dev/null || continue
        tr '\n' ' ' < "$f" | sed 's/</\n</g' | awk '
          /^<UnitTestResult / && /outcome="Failed"/ {
            if (match($0, /testId="[^"]*"/)) failed[substr($0, RSTART + 8, RLENGTH - 9)] = 1 }
          /^<UnitTest / { if (match($0, / id="[^"]*"/)) id = substr($0, RSTART + 5, RLENGTH - 6) }
          /^<TestMethod / {
            c = ""; n = ""
            if (match($0, /className="[^"]*"/)) c = substr($0, RSTART + 11, RLENGTH - 12)
            if (match($0, / name="[^"]*"/)) n = substr($0, RSTART + 7, RLENGTH - 8)
            sub(/,.*/, "", c)              # an assembly-qualified class name
            fq[id] = c "." n }
          END { for (i in failed) if (i in fq) print fq[i] }'
      done | sort -u ;;
    junit)
      # shellcheck disable=SC2086
      cat $RESULTS_PATH 2>/dev/null | tr '\n' ' ' | sed 's/<testcase/\n<testcase/g' | awk '
        /^<testcase/ && /<(failure|error)[ >\/]/ {
          if (match($0, / name="[^"]*"/)) print substr($0, RSTART + 7, RLENGTH - 8) }' \
        | sed 's/&quot;/"/g; s/&apos;/'"'"'/g; s/&lt;/</g; s/&gt;/>/g; s/&amp;/\&/g' | sort -u ;;
    json)
      lv_has_python || return 0
      # shellcheck disable=SC2086
      lv_strip_cr lv_python -I -c '
import json, sys
out = set()
def walk(o, path):
    if isinstance(o, dict):
        if o.get("status") == "failed" and "fullName" in o: out.add(o["fullName"])
        if "specs" in o or "suites" in o:          # playwright
            t = path + ([o["title"]] if o.get("title") else [])
            for s in o.get("specs", []):
                if any(r.get("status") not in ("passed", "skipped") for x in s.get("tests", []) for r in x.get("results", [])[-1:]):
                    out.add(s["title"])
            for s in o.get("suites", []): walk(s, t)
            return
        for v in o.values(): walk(v, path)
    elif isinstance(o, list):
        for v in o: walk(v, path)
for f in sys.argv[1:]:
    try: walk(json.load(open(f)), [])
    except Exception: pass
print("\n".join(sorted(out)))' $RESULTS_PATH 2>/dev/null ;;
  esac
}

# rerun_filter <names> → the runner's own filter for exactly those tests.
rerun_filter() {
  local n f="" re=""
  case "$RERUN_KIND" in
    vstest)
      while IFS= read -r n; do [ -n "$n" ] && f="$f|FullyQualifiedName=$n"; done <<< "$1"
      printf "%s '%s'" "$(wf_cfg test_filter_flag --filter)" "${f#|}" ;;
    *)
      while IFS= read -r n; do
        [ -n "$n" ] || continue
        re="$re|$(printf '%s' "$n" | sed 's/[][\.*^$(){}?+|/]/\\&/g')"
      done <<< "$1"
      printf "%s '^(%s)\$'" "$RERUN_FLAG" "$(printf '%s' "${re#|}" | sed "s/'/'\\\\''/g")" ;;
  esac
}

# file_flaky <name> <log> — one Low bug per flaky test, found again by its
# title on a later flake and bumped rather than filed twice. Best-effort: a
# filing that fails is said, and never changes the verdict.
file_flaky() {
  local name="$1" log="$2" b slug
  for b in "$DEVELOP_ROOT"/bugs/open/*/bug.md "$DEVELOP_ROOT"/bugs/triaged/*/bug.md; do
    [ -f "$b" ] || continue
    if [ "$(head -1 "$b")" = "# flaky: $name" ]; then
      printf -- '- Flaky again %s: failed in a full suite, passed alone (%s)\n' "$(date -u +%Y-%m-%d)" "$log" >> "$b"
      ( cd "$DEVELOP_ROOT" && "$SELF_DIR/lv-commit.sh" "bug: flaky again: $name" --add "${b#"$DEVELOP_ROOT"/}" >/dev/null 2>&1 ) \
        || echo "lv-suite-run: could not commit the bump to ${b#"$DEVELOP_ROOT"/}" >&2
      return 0
    fi
  done
  slug="flaky-$(printf '%s' "$name" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//' | cut -c1-50)"
  ( cd "$DEVELOP_ROOT" && LV_UNATTENDED=1 "$SELF_DIR/lv-bug-new.sh" "flaky: $name" --slug "$slug" \
      --severity Low --source agent:suite \
      --description "$name failed in a full suite run and passed when rerun alone, so the suite was recorded as a pass (flaky)." \
      --steps "Run the full suite under load; the failing run's output is $log" \
      --expected "The test passes whatever else is running." \
      --actual "It failed in the full suite and passed alone." >/dev/null 2>&1 ) \
    || echo "lv-suite-run: could not file the flaky-test bug for $name" >&2
}

# rerun_failed — the rerun. Returns when there is nothing to rerun (the caller
# reaches its plain verdict); otherwise exits with the rerun's verdict.
rerun_failed() {
  local names n still nstill from2 rc2 cmd
  [ -n "$RERUN_KIND" ] || return 0
  names=$(failed_names)
  n=$(printf '%s' "$names" | grep -c . || true)
  if [ "$n" -eq 0 ]; then return 0; fi
  if [ "$n" -gt 20 ]; then
    echo "  $n tests failed — more than 20, so no rerun." | tee -a "$LOG"
    return 0
  fi
  cmd="$TEST_CMD $(rerun_filter "$names")"
  {
    echo ""
    echo "  $n test(s) failed. Rerunning only those, once (LVI-072):"
    printf '%s\n' "$names" | sed 's/^/    /'
    echo "  rerun:  $cmd"
    echo ""
  } | tee -a "$LOG"
  [ "$RERUN_KIND" = "vstest" ] && rm -rf "$RESULTS_DIR"
  [ "$RERUN_KIND" != "vstest" ] && rm -f $RESULTS_PATH 2>/dev/null
  from2=$(( $(wc -l < "$LOG") + 1 ))
  eval "$cmd$RESULTS_ARGS" < /dev/null 2>&1 | tee -a "$LOG"
  rc2=${PIPESTATUS[0]}
  echo ""
  if [ "$rc2" -eq 0 ] && [ "$(failed_tests "$from2")" -eq 0 ] && ! no_tests_ran "$from2"; then
    EXTRA_RECEIPT="SUITE_FLAKY=$(printf '%s' "$names" | paste -sd ';' -)"
    while IFS= read -r t; do [ -n "$t" ] && file_flaky "$t" "$LOG"; done <<< "$names"
    finish "pass (flaky: $n)" "$TEST_RUN"
    exit 0
  fi
  still=$(failed_names)
  [ -n "$still" ] || still="$names"
  nstill=$(printf '%s' "$still" | grep -c . || true)
  EXTRA_RECEIPT="SUITE_FAILED=$(printf '%s' "$still" | paste -sd ';' -)"
  finish "fail ($nstill test(s) still failing after rerunning the $n that failed; no full rerun)" "$TEST_RUN"
  exit 1
}

set -o pipefail
from=$(( $(wc -l < "$LOG") + 1 ))
rerun_setup
eval "$TEST_RUN$RESULTS_ARGS" < /dev/null 2>&1 | tee -a "$LOG"
rc=${PIPESTATUS[0]}

# test_only_e2e alone, with no plan scope, is "whatever verify did not run".
# Where that is nothing, the skill's promise is the full suite, so run it
# rather than hand back a receipt for zero tests. A scope the plan named that
# matches nothing is the plan's error, and fails.
if $full_if_none && [ "$rc" -eq 0 ] && no_tests_ran "$from"; then
  {
    echo ""
    echo "  test_only_e2e matched no tests and the plan names no E2E scope —"
    echo "  running the full suite instead."
    echo "  suite:  $TEST_CMD"
    echo "  scope:  FULL — this run is the result; the filtered one above ran no test"
    echo ""
  } | tee -a "$LOG"
  TEST_RUN="$TEST_CMD"
  receipt_is_full
  waited=$(date +%s)
  slot_acquire
  RUN_T0=$(( RUN_T0 + $(date +%s) - waited ))   # a second wait is not running time either
  rerun_setup
  from=$(( $(wc -l < "$LOG") + 1 ))
  eval "$TEST_RUN$RESULTS_ARGS" < /dev/null 2>&1 | tee -a "$LOG"
  rc=${PIPESTATUS[0]}
fi

echo ""
nfail=$(failed_tests "$from")
if [ "$nfail" -gt 0 ] || [ "$rc" -ne 0 ]; then
  rerun_failed   # exits with the verdict when it reran anything
fi
if [ "$nfail" -gt 0 ]; then
  if [ "$rc" -eq 0 ]; then
    if [ "$(failed_tests_node "$from")" -gt 0 ]; then
      finish "fail ($nfail failed or cancelled test(s) — the runner's summary says so, though it exited 0; see the log)" "$TEST_RUN"
    else
      finish "fail ($nfail failed test(s) — exit 0 with no result summary, so the run was cut short; see the log)" "$TEST_RUN"
    fi
  else
    finish "fail ($nfail failed test(s), exit $rc)" "$TEST_RUN"
  fi
  exit 1
fi
if [ "$rc" -eq 0 ] && no_result_after_banner "$from"; then
  INCONCLUSIVE=1
  finish "fail (inconclusive — the runner printed no result after its banner, exit 0; this says nothing about the code, so run it again; see the log)" "$TEST_RUN"
  exit 1
fi
if [ "$rc" -eq 0 ] && no_tests_ran "$from"; then
  finish "fail (no tests ran — exit 0, but nothing was executed; see the log)" "$TEST_RUN"
  exit 1
fi
if [ "$rc" -eq 0 ]; then
  finish "pass (exit 0)" "$TEST_RUN"
  exit 0
fi
finish "fail (exit $rc)" "$TEST_RUN"
exit 1
