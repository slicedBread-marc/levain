#!/usr/bin/env bash
# kill-all.sh — lv-orchestrate.sh --kill-all stops the daemon, every worker,
# and the claude session under each worker. It used to kill only the worker's
# shell, so the session under it kept running and kept its plan (found by the
# public workflow's native-claude test, the coordinator's LVI-090).
#
# Usage: ./tests/kill-all.sh     Exit 0 if all pass, 1 on any failure.
set -uo pipefail
LIB_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT_FOLDER=$(awk '{sub(/#.*/, "")} NF >= 2 {folder = $2} END {print folder}' "$LIB_ROOT/scripts/version-map.txt")
S="${LV_TEST_SCRIPT_DIR:-$LIB_ROOT/scripts/$SCRIPT_FOLDER}"
PASS=0; FAIL=0
T=$(cd "$(mktemp -d)" && pwd -P)
cleanup() { ( cd "$T/p" 2>/dev/null && "$S/lv-orchestrate.sh" --kill-all >/dev/null 2>&1 )
  pkill -f "$T/bin/claude" 2>/dev/null; rm -rf "$T"; return 0; }
trap cleanup EXIT
ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
export XDG_CACHE_HOME="$T/xdg" LV_HOUSEKEEP=0 LV_PACKS=
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

# A stub claude that only holds: it records that it started, then sleeps.
mkdir -p "$T/bin"
printf '#!/usr/bin/env bash\necho "started $$" >> "%s/started"\nsleep 120\n' "$T" > "$T/bin/claude"
chmod +x "$T/bin/claude"; export PATH="$T/bin:$PATH"

mkdir -p "$T/p/plans" "$T/p/bugs/open" "$T/p/.claude"; cd "$T/p" || exit 1
git init -q -b develop
printf 'project_slug: "ka"\norchestrator:\n  enabled: true\n  sweep_interval: 1\n' > levain.yml
printf '# Plan Registry\n\n| ID | Slug | State | Priority | Branch | Updated | WF | Tags | Deps |\n|-|-|-|-|-|-|-|-|-|\n| PLN-001 | held | ready | — | — | 2026-12-17 | %s | — | — |\n\n<!-- Counter: 10 -->\n' "${SCRIPT_FOLDER#v}" > plans/REGISTRY.md
mkdir -p plans/PLN-001-held
printf '# PLN-001-held\n\n## Goal\nA goal.\n\n## Review\n> **2026-12-17 — Plan Review**\n> **Result:** Approved\n' > plans/PLN-001-held/plan.md
cat "$LIB_ROOT/VERSION" > .claude/workflow-version
git add -A && git commit -qm seed

"$S/lv-orchestrate.sh" --daemon > "$T/daemon.log" 2>&1 &
for _ in $(seq 1 60); do [ -s "$T/started" ] && break; sleep 1; done
cpid=$(awk '{ print $2 }' "$T/started" 2>/dev/null | head -1)
[ -n "$cpid" ] && ok "the daemon dispatched a worker whose session holds" || bad "the daemon dispatched a worker" "$(tail -5 "$T/daemon.log")"
"$S/lv-orchestrate.sh" --kill-all > "$T/kill.log" 2>&1
for _ in 1 2 3 4 5; do kill -0 "${cpid:-0}" 2>/dev/null || break; sleep 1; done
kill -0 "${cpid:-0}" 2>/dev/null && bad "--kill-all stops the session under the worker" "$(cat "$T/kill.log")" || ok "--kill-all stops the session under the worker"
dpid=$(cat .claude/orchestrator/daemon.pid 2>/dev/null || true)
{ [ -z "$dpid" ] || ! kill -0 "$dpid" 2>/dev/null; } && ok "and the daemon" || bad "and the daemon"

echo
echo "Passed: $PASS   Failed: $FAIL"
[ "$FAIL" -eq 0 ]
