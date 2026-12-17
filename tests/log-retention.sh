#!/usr/bin/env bash
# log-retention.sh — the daily tick prunes orchestrator logs and spawns-*
# files past orchestrator.logRetentionDays (a client's LVI-078).
#
# A client held 2,278 logs back three months and 119 spawns-* files, and
# nothing was ever removed. These tests build a fixture log dir with old, new
# and referenced files and check exactly what `lv-housekeep.sh --logs` keeps.
#
# Usage: ./tests/log-retention.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PASS=0
FAIL=0
TEST_DIR=$(mktemp -d)
trap 'rm -rf "$TEST_DIR"' EXIT
export LV_HOUSEKEEP=0

ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want [$2], got [$3]"; fi; }
has() { if grep -qE -- "$3" <<< "$2"; then ok "$1"; else bad "$1" "no /$3/ in: $2"; fi; }
section() { echo ""; echo "── $1"; }
kept() { if [ -e "$L/$1" ]; then ok "keeps $1${2:+ — $2}"; else bad "keeps $1${2:+ — $2}" "it was removed"; fi; }
gone() { if [ -e "$L/$1" ]; then bad "removes $1${2:+ — $2}" "it is still there"; else ok "removes $1${2:+ — $2}"; fi; }

SD="$TEST_DIR/scripts"
cp -R "${LV_TEST_SCRIPT_DIR:-$REPO_ROOT/scripts/v2.00}" "$SD"

P="$TEST_DIR/proj"
mkdir -p "$P/plans/PLN-010-live" "$P/plans/PLN-011-done" "$P/bugs/closed/BUG-020-fixed" "$P/bugs/open/BUG-021-open"
cd "$P" || exit 1
git init -q -b develop . && git config user.email t@t && git config user.name T
cat > plans/REGISTRY.md <<'REG'
| ID | Slug | State | Priority | Branch | Updated | WF |
|-|-|-|-|-|-|-|
| PLN-010 | live | testing | High | - | 2026-12-01 | 16 |
| PLN-011 | done | complete | High | - | 2026-12-01 | 16 |
| PLN-012 | dropped | abandoned | Low | - | 2026-12-01 | 16 |

<!-- Counter: 22 -->
REG
echo "Verified by suite-verify-PLN-010-20261101-010101-1.log" > plans/PLN-010-live/findings.md
echo "Old proof: suite-release-20261001-010101-7.log" > plans/PLN-011-done/progress.md
git add -A && git commit -qm init

O="$P/.claude/orchestrator"; L="$O/logs"
mkdir -p "$L" "$O/state" "$O/gates"
old() { touch -t 202610010000 "$@"; }
mk() { for f in "$@"; do mkdir -p "$(dirname "$L/$f")"; echo data > "$L/$f"; done; }

# Old suite receipts: two release runs (the newer one is the stage's newest),
# one cited by a live plan, one cited only by a finished plan.
mk suite-release-20261001-010101-7.log suite-release-20261001-010101-7.log.meta suite-release-20261001-010101-7.log.status \
   suite-release-20261002-010101-8.log suite-release-20261002-010101-8.log.meta \
   suite-verify-PLN-010-20261101-010101-1.log suite-verify-PLN-010-20261101-010101-1.log.meta \
   suite-implement-PLN-011-20261001-010101-3.log suite-implement-PLN-011-20261001-010101-3.log.status.read \
   suite-implement-PLN-011-20261003-010101-4.log \
   suite-deploy-20261001-010101-5.log suite-deploy-20261001-010101-5.log.meta
mkdir -p "$L/suite-release-20261001-010101-7.results" && echo x > "$L/suite-release-20261001-010101-7.results/r.xml"
# Old worker logs: a live plan's, a finished plan's, an abandoned plan's, a
# closed bug's, an open bug's, a promotion's; and a pidfile.
mk PLN-010-live-test-20261001-010101.log PLN-011-done-implement-20261001-010101.log \
   PLN-012-dropped-spec-20261001-010101.log BUG-020-spec-20261001-010101.log BUG-021-spec-20261001-010101.log \
   RELEASE-20261001-010101.log 010-test.pid
# New files of every kind.
mk suite-test-PLN-011-new-20261216-010101-9.log RELEASE-20261216-010101.log
echo 3 > "$O/spawns-2026100101"; echo 1 > "$O/spawns-2026121601"
echo s > "$O/state/old-state"; echo g > "$O/gates/old-gate"
old "$L"/*20261001* "$L"/*20261002* "$L"/*20261003* "$L"/*20261101* "$L"/010-test.pid "$L"/suite-release-20261001-010101-7.results \
    "$O/spawns-2026100101" "$O/state/old-state" "$O/gates/old-gate"

# ═══════════════════════════════════════════════════════════════════════
section "Older than 14 days: removed, unless something still needs it"

out=$("$SD/lv-housekeep.sh" --logs 2>&1)
gone suite-release-20261001-010101-7.log "an old release receipt, cited only by a finished plan"
gone suite-release-20261001-010101-7.log.meta "with its .meta"
gone suite-release-20261001-010101-7.log.status "and .status"
gone suite-release-20261001-010101-7.results "and its results dir"
kept suite-release-20261002-010101-8.log "the newest release receipt"
kept suite-release-20261002-010101-8.log.meta "with its .meta"
kept suite-deploy-20261001-010101-5.log "the newest deploy receipt, however old"
kept suite-deploy-20261001-010101-5.log.meta
kept suite-verify-PLN-010-20261101-010101-1.log "a receipt a live plan cites"
kept suite-verify-PLN-010-20261101-010101-1.log.meta
kept suite-implement-PLN-011-20261003-010101-4.log "the newest implement receipt"
gone suite-implement-PLN-011-20261001-010101-3.log "an older implement receipt of a finished plan"
gone suite-implement-PLN-011-20261001-010101-3.log.status.read
kept PLN-010-live-test-20261001-010101.log "a plan still in testing"
gone PLN-011-done-implement-20261001-010101.log "a complete plan's"
gone PLN-012-dropped-spec-20261001-010101.log "an abandoned plan's"
gone BUG-020-spec-20261001-010101.log "a closed bug's"
kept BUG-021-spec-20261001-010101.log "an open bug's"
gone RELEASE-20261001-010101.log "an old promotion log"
kept 010-test.pid "a pidfile is never a log"
kept suite-test-PLN-011-new-20261216-010101-9.log "anything newer than 14 days"
kept RELEASE-20261216-010101.log
assert_eq "an old spawns-* file is removed, a new one kept" "no:yes" \
  "$([ -e "$O/spawns-2026100101" ] && echo yes || echo no):$([ -e "$O/spawns-2026121601" ] && echo yes || echo no)"
assert_eq "state/ and gates/ are never touched" "s:g" "$(cat "$O/state/old-state"):$(cat "$O/gates/old-gate")"
has "one line: files and bytes removed" "$out" "^logs: removed 11 files, [0-9.]+[kMG]?B \(older than 14 days\)$"

section "orchestrator.logRetentionDays"
mk RELEASE-20261210-010101.log; touch -t "$(date -v-5d +%Y%m%d%H%M 2>/dev/null || date -d '5 days ago' +%Y%m%d%H%M)" "$L/RELEASE-20261210-010101.log"
printf 'orchestrator:\n  logRetentionDays: 3\n' >> levain.yml
"$SD/lv-housekeep.sh" --logs >/dev/null 2>&1
gone RELEASE-20261210-010101.log "five days old, past a 3-day retention"

echo ""
echo "log-retention: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
