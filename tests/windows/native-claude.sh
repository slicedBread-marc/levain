#!/usr/bin/env bash
# native-claude.sh — the orchestrator against a NATIVE fake claude (the
# coordinator's LVI-090, point 8). Run by the public workflow's Windows legs,
# where the bash stubs the suite uses run as MSYS processes but the real claude
# is a native one; runs anywhere node does.
#
#   tests/windows/native-claude.sh
#
# Puts `claude` (an npm-style shim: exec node tests/fixtures/fake-claude.js)
# and `claude.cmd` (the same, for cmd) first on PATH, then, under WSL2, Linux
# or macOS:
#   1. drive-one, happy path: a ready plan is driven to complete;
#   2. hold, then stop: the daemon dispatches a worker that holds, and
#      --kill-all stops the daemon and the native worker.
# Under native Windows Git Bash the orchestrator is WSL2-only (the
# coordinator's LVI-105), so there it asserts the refusal instead: drive-one
# and --daemon each exit 3, say "needs WSL2 on native Windows", and start
# nothing: no worker runs, no daemon pid, the plan stays ready. Never a skip.
# LV_TEST_UNAME=MINGW64_NT-10.0 takes that branch anywhere.
# Exit 0 if every assertion passes, 1 otherwise; 2 when node is missing.

set -uo pipefail
LIB_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPT_FOLDER=$(awk '{sub(/#.*/, "")} NF >= 2 {folder = $2} END {print folder}' "$LIB_ROOT/scripts/version-map.txt")
S="${LV_TEST_SCRIPT_DIR:-$LIB_ROOT/scripts/$SCRIPT_FOLDER}"
command -v node >/dev/null 2>&1 || { echo "native-claude.sh: needs node" >&2; exit 2; }
PASS=0; FAIL=0
T=$(cd "$(mktemp -d)" && pwd -P)
cleanup() { ( cd "$T/p" 2>/dev/null && "$S/lv-orchestrate.sh" --kill-all >/dev/null 2>&1 ); rm -rf "$T"; return 0; }
trap cleanup EXIT
ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "expected [$3], got [$2]"; fi; }

FAKE="$LIB_ROOT/tests/fixtures/fake-claude.js"
mkdir -p "$T/bin"
printf '#!/bin/sh\nexec node "%s" "$@"\n' "$FAKE" > "$T/bin/claude"; chmod +x "$T/bin/claude"
printf '@echo off\r\nnode "%s" %%*\r\n' "$FAKE" > "$T/bin/claude.cmd"
export PATH="$T/bin:$PATH" STUB_SCRIPT_DIR="$S" STUB_ARGV_LOG="$T/argv.log" STUB_ENV_LOG="$T/env.log"
export XDG_CACHE_HOME="$T/xdg" LV_HOUSEKEEP=0 LV_PACKS=
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

mkdir -p "$T/p/plans" "$T/p/bugs/open" "$T/p/.claude"; cd "$T/p" || exit 1
git init -q -b develop
cat > levain.yml <<'YML'
project_slug: "native"
orchestrator:
  enabled: true
  sweep_interval: 1
  max_attempts_per_plan: 2
  max_spawns_per_hour: 20
YML
cat > plans/REGISTRY.md <<'SEED'
# Plan Registry

| ID | Slug | State | Priority | Branch | Updated | WF | Tags | Deps |
|-|-|-|-|-|-|-|-|-|

<!-- Counter: 10 -->
SEED
cat "$LIB_ROOT/VERSION" > .claude/workflow-version
add_plan() {  # <id> <slug> <state>
  awk -v row="| $1 | $2 | $3 | — | — | 2026-12-17 | ${SCRIPT_FOLDER#v} | — | — |" \
    '/<!-- Counter:/ && !d { print row; d = 1 } { print }' plans/REGISTRY.md > r.tmp && mv r.tmp plans/REGISTRY.md
  mkdir -p "plans/$1-$2"
  printf '# %s-%s\n\n## Goal\nA goal.\n\n## Review\n> **2026-12-17 — Plan Review**\n> **Result:** Approved\n' "$1" "$2" > "plans/$1-$2/plan.md"
}
state_of() { awk -F'|' -v id="$1" '{ gsub(/ /, "", $2) } $2 == id { gsub(/ /, "", $4); print $4 }' plans/REGISTRY.md; }
add_plan PLN-001 happy ready
add_plan PLN-002 held ready
git add -A && git commit -qm seed

echo "── the fake is the claude on PATH ──"
assert_eq "claude resolves to the shim" "$(command -v claude)" "$T/bin/claude"
out=$(claude --version 2>/dev/null | tr -d '\r')
assert_eq "it runs, natively, and writes CRLF" "$out" "done"

# shellcheck source=../../scripts/v2.00/lv-portable.sh
source "$S/lv-portable.sh"
if lv_native_windows; then
  refused() {  # refused <name> <log> <rc>
    if [ "$3" = 3 ] && grep -q 'needs WSL2 on native Windows, see README#windows' "$2"; then
      ok "$1 exits 3: needs WSL2"
    else
      bad "$1 exits 3: needs WSL2" "rc=$3: $(cat "$2")"
    fi
  }
  echo "── native Windows: the orchestrator refuses ──"
  rc=0; "$S/lv-orchestrate.sh" PLN-001 >"$T/drive.log" 2>&1 || rc=$?
  refused "drive-one" "$T/drive.log" "$rc"
  rc=0; STUB_MODE=hold STUB_HOLD=120 "$S/lv-orchestrate.sh" --daemon >"$T/daemon.log" 2>&1 || rc=$?
  refused "--daemon" "$T/daemon.log" "$rc"
  sleep 2
  assert_eq "no worker ran" "$(grep -c 'artifact=PLN-' "$T/env.log" 2>/dev/null | xargs)" "0"
  assert_eq "no daemon pid was written" "$([ -e .claude/orchestrator/daemon.pid ] && echo present || echo none)" "none"
  assert_eq "the plans are where they were" "$(state_of PLN-001) $(state_of PLN-002)" "ready ready"
  echo
  echo "Passed: $PASS   Failed: $FAIL"
  [ "$FAIL" -eq 0 ]
  exit
fi

echo "── drive-one, happy path ──"
rc=0; "$S/lv-orchestrate.sh" PLN-001 >"$T/drive.log" 2>&1 || rc=$?
assert_eq "drive-one exits 0" "$rc" "0"
assert_eq "the plan reached complete" "$(state_of PLN-001)" "complete"
assert_eq "three workers ran unattended" "$(grep -c 'artifact=PLN-001.*unattended=1' "$T/env.log" | xargs)" "3"

echo "── hold, then stop ──"
STUB_MODE=hold STUB_HOLD=120 "$S/lv-orchestrate.sh" --daemon >"$T/daemon.log" 2>&1 &
for _ in $(seq 1 60); do grep -q 'artifact=PLN-002' "$T/env.log" 2>/dev/null && break; sleep 1; done
wpid=$(grep 'artifact=PLN-002' "$T/env.log" | tail -1 | sed 's/.*pid=//' | tr -d '\r')
[ -n "$wpid" ] && ok "the daemon dispatched a native worker (pid $wpid)" || bad "the daemon dispatched a native worker" "$(tail -5 "$T/daemon.log")"
"$S/lv-orchestrate.sh" --kill-all >"$T/kill.log" 2>&1
sleep 3
dpid=$(cat .claude/orchestrator/daemon.pid 2>/dev/null || true)
[ -z "$dpid" ] || ! kill -0 "$dpid" 2>/dev/null && ok "--kill-all stops the daemon" || bad "--kill-all stops the daemon" "$(cat "$T/kill.log")"
alive=$(node -e 'try { process.kill(Number(process.argv[1]), 0); console.log("alive") } catch (e) { console.log("gone") }' "${wpid:-0}" | tr -d '\r')
assert_eq "and the native worker is gone" "$alive" "gone"

echo
echo "Passed: $PASS   Failed: $FAIL"
[ "$FAIL" -eq 0 ]
