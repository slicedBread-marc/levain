#!/usr/bin/env bash
# lv-doctor.sh — check that an installed Levain can run here (the coordinator's LVI-090).
#
#   scripts/lv-exec.sh lv-doctor.sh
#
# Run in a project Levain is installed in. One line per check, then a summary:
#   ok    <check>
#   FAIL  <check> — <why>
#   warn  <check> — <why>      (optional tools: some features will not run)
#
# It checks:
#   - the support tier it detects, as the first line: macOS, Linux, WSL2, or
#     native Windows Git Bash (core pipeline only, see README#windows);
#   - bash is 3.2 or newer;
#   - the tools the installed scripts and install.sh call are on PATH: git,
#     Python 3 (python3, python or py -3 that says so, not a stub that only
#     opens a store), awk, sed,
#     grep, find, sort, cut, tr, mktemp, date, ps, head, tail, wc, mv, cp;
#     jq, gh and docker are optional and only warned about;
#   - lv-exec.sh resolves the installed build: scripts/current names a build
#     under scripts/gen/ that holds this script;
#   - every installed .claude/skills/lv-*/SKILL.md has frontmatter that parses
#     (an opening and a closing ---, and a name and a description).
#
# Exit 0 when every required check passes, 1 when any fails. Read-only: it
# writes nothing and starts nothing.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="${LV_DOCTOR_ROOT:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
failed=0
# shellcheck source=lv-portable.sh
source "$SELF_DIR/lv-portable.sh"

ok()   { printf 'ok    %s\n' "$1"; }
fail() { printf 'FAIL  %s — %s\n' "$1" "$2"; failed=$((failed + 1)); }
warn() { printf 'warn  %s — %s\n' "$1" "$2"; }

# The tier this platform is supported at (README#windows).
case "$(lv_platform)" in
  macos) ok "tier: macOS (supported)" ;;
  linux) ok "tier: Linux (supported)" ;;
  wsl2) ok "tier: WSL2 (supported like Linux)" ;;
  windows-gitbash) ok "tier: native Windows Git Bash (core pipeline only; the orchestrator daemon, rack services, the runner, lv-suite-run --detach and lv-docker-up need WSL2, see README#windows)" ;;
  *) warn "tier: $(uname -s 2>/dev/null) (unknown)" "not a platform Levain is tested on" ;;
esac

# bash
if [ "${BASH_VERSINFO[0]}" -gt 3 ] || { [ "${BASH_VERSINFO[0]}" -eq 3 ] && [ "${BASH_VERSINFO[1]}" -ge 2 ]; }; then
  ok "bash $BASH_VERSION"
else
  fail "bash $BASH_VERSION" "3.2 or newer is needed"
fi

# Required tools
for t in git awk sed grep find sort cut tr mktemp date ps head tail wc mv cp; do
  if command -v "$t" >/dev/null 2>&1; then ok "$t"; else fail "$t" "not on PATH"; fi
done
# Python 3 is python3, python or `py -3`, whichever runs and says it is
# Python 3: on Windows a python3 on PATH can be a stub that opens the Microsoft
# Store and prints nothing useful (lv_python, lv-portable.sh).
if lv_has_python; then
  pyv=$(lv_strip_cr lv_python --version 2>&1) || pyv=""
  ok "python3 (${pyv#Python } via $(lv_python_cmd))"
else
  fail "python3" "no python3, python or py -3 on PATH that says it is Python 3"
fi
# Optional tools
command -v jq >/dev/null 2>&1 && ok "jq" || warn "jq" "not on PATH: the rack collects in-process instead"
command -v gh >/dev/null 2>&1 && ok "gh" || warn "gh" "not on PATH: upstream listing and the inbox will not run"
command -v docker >/dev/null 2>&1 && ok "docker" || warn "docker" "not on PATH: local and staging environments will not start"

# The installed build
if [ ! -x "$ROOT/scripts/lv-exec.sh" ]; then
  fail "lv-exec.sh" "no executable scripts/lv-exec.sh in $ROOT: Levain is not installed here"
else
  ok "lv-exec.sh"
  cur=""; [ -f "$ROOT/scripts/current" ] && IFS= read -r cur < "$ROOT/scripts/current"
  cur=$(printf '%s' "$cur" | tr -d '\r')
  if [ -z "$cur" ]; then
    fail "installed build" "scripts/current is missing or empty"
  elif [ ! -d "$ROOT/scripts/gen/$cur" ]; then
    fail "installed build" "scripts/current names $cur, which is not under scripts/gen/"
  elif ! ls "$ROOT/scripts/gen/$cur"/*/lv-doctor.sh >/dev/null 2>&1; then
    fail "installed build" "scripts/gen/$cur holds no lv-doctor.sh"
  else
    ok "installed build $cur"
  fi
  ver=$(tr -d '[:space:]' < "$ROOT/.claude/workflow-version" 2>/dev/null)
  if [ -n "$ver" ]; then ok "workflow version $ver"; else fail "workflow version" ".claude/workflow-version is missing"; fi
fi

# Skills
n=0; bad=0
for f in "$ROOT"/.claude/skills/lv-*/SKILL.md; do
  [ -f "$f" ] || continue
  n=$((n + 1))
  why=$(awk '
    { sub(/\r$/, "") }
    NR == 1 { if ($0 != "---") { err = "no opening ---"; exit } ; next }
    $0 == "---" { closed = 1; exit }
    /^name:[ \t]*[^ \t]/ { name = 1 }
    /^description:[ \t]*[^ \t]/ { desc = 1 }
    END {
      if (err != "") print err
      else if (NR == 0) print "empty"
      else if (!closed) print "no closing ---"
      else if (!name) print "no name"
      else if (!desc) print "no description"
    }' "$f")
  if [ -n "$why" ]; then fail "skill $(basename "$(dirname "$f")")" "$why"; bad=$((bad + 1)); fi
done
if [ "$n" -eq 0 ]; then
  fail "skills" "no .claude/skills/lv-*/SKILL.md installed"
elif [ "$bad" -eq 0 ]; then
  ok "skills ($n, frontmatter parses)"
fi

echo
if [ "$failed" -eq 0 ]; then echo "lv-doctor: all required checks passed"; exit 0; fi
echo "lv-doctor: $failed check(s) failed"
exit 1
