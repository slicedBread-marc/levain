#!/usr/bin/env bash
# security-daily.sh — the daily scan of main (a client's LVI-079).
#
#   1. --due: at or past security.scanHour, once a local day, only with a main.
#   2. --now: a stub scan's high/critical advisories become `security: <pkg>
#      <advisory>` bugs (High, agent:security-scan, pre-existing); moderate ones,
#      and ones an open bug already names, file nothing.
#   3. --tick runs detached and claims the day first; --status; /lv-tray shows
#      the age; a one-off --sweep never starts it, the daemon's tick does.
#
# Usage: ./tests/security-daily.sh   Exit 0 if all pass, 1 on any failure.

set -uo pipefail
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PASS=0; FAIL=0
TEST_DIR=$(mktemp -d)
export XDG_CACHE_HOME="$TEST_DIR/xdg-cache"   # machine worker slots and the usage hold (LVI-106)
cleanup() { [ -z "${KEEP:-}" ] && rm -rf "$TEST_DIR"; return 0; }
trap cleanup EXIT
ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want [$2], got [$3]"; fi; }
assert_has() { if printf '%s' "$3" | grep -F -- "$2" >/dev/null; then ok "$1"; else bad "$1" "no [$2] in: $(printf '%s' "$3" | head -c 600)"; fi; }
unset LV_UNATTENDED LV_ROLE

S="$TEST_DIR/scripts"; cp -R "$REPO_ROOT/scripts/v2.00" "$S"
cat > "$S/lv-security-scan.sh" <<'STUB'
#!/usr/bin/env bash
# A stub scan: records where it ran, prints a receipt with a findings file.
[ "${1:-}" = --secrets ] && exit 0      # lv-commit.sh's staged-secret scan
echo "$(git rev-parse --abbrev-ref HEAD) $(git rev-parse HEAD) $*" >> "${STUB_LOG:?}"
f="$(mktemp "${TMPDIR:-/tmp}/stubfind.XXXXXX")"
printf 'audit\thigh\tNewtonsoft.Json\tGHSA-aaaa-1111\tpre-existing\n' > "$f"
printf 'audit\tcritical\tSystem.Text.Json\tGHSA-bbbb-2222\tpre-existing\n' >> "$f"
printf 'audit\tmoderate\tSerilog\tGHSA-cccc-3333\tpre-existing\n' >> "$f"
printf 'audit\thigh\tDapper\tGHSA-dddd-4444\tpre-existing\n' >> "$f"
echo "SECSCAN_FINDINGS=$f"
echo "SECSCAN_RESULT=fail"
exit 1
STUB
chmod +x "$S/lv-security-scan.sh"
export STUB_LOG="$TEST_DIR/stub.log"; : > "$STUB_LOG"

C="$TEST_DIR/client"; git init -q -b develop "$C"; cd "$C" || exit 1
git config user.email t@t; git config user.name "Op Erator"
printf 'project_slug: "sd"\nsecurity:\n  scanHour: 06\n' > levain.yml
mkdir -p plans bugs/open/BUG-003-dapper bugs/triaged bugs/closed
printf '# Bug\n\nDapper GHSA-dddd-4444, known.\n' > bugs/open/BUG-003-dapper/bug.md
printf '.claude/orchestrator/\n' > .gitignore
printf '# Plan Registry\n\n| ID | Slug | State | Priority | Branch | Updated | WF | Tags | Deps |\n|-|-|-|-|-|-|-|-|-|\n\n<!-- Counter: 9 -->\n' > plans/REGISTRY.md
git add -A; git commit -qm init
D="$S/lv-security-daily.sh"

echo "1. --due"
LV_DAILY_HOUR=09 "$D" --due >/dev/null; assert_eq "no main: not due" "1" "$?"
git branch main
LV_DAILY_HOUR=05 "$D" --due >/dev/null; assert_eq "before scanHour: not due" "1" "$?"
out=$(LV_DAILY_HOUR=06 "$D" --due); rc=$?
assert_eq "at scanHour with a main: due" "0" "$rc"
assert_has "…saying why" "daily scan of main (scanHour 6)" "$out"

echo "2. --now"
out=$(LV_DAILY_HOUR=07 "$D" --now 2>&1)
assert_has "it reports what it filed" "2 bug(s) filed, 1 already open" "$out"
assert_eq "the scan ran on main, never develop" "HEAD $(git rev-parse main) --tree --no-reuse" "$(tail -1 "$STUB_LOG")"
b1=$(ls -d bugs/open/*newtonsoft* 2>/dev/null | head -1)
assert_eq "a high advisory is filed" "true" "$([ -n "$b1" ] && echo true || echo false)"
md=$(cat "$b1/bug.md" 2>/dev/null)
assert_has "…titled security: <package> <advisory>" "security: Newtonsoft.Json GHSA-aaaa-1111" "$md"
assert_has "…severity High" "High" "$md"
assert_has "…from agent:security-scan" "agent:security-scan" "$md"
assert_has "…regressing nothing shipped" "pre-existing" "$md"
assert_eq "a critical one is filed too" "1" "$(ls -d bugs/open/*system-text-json* 2>/dev/null | wc -l | tr -d ' ')"
assert_eq "a moderate one is not" "0" "$(grep -rl GHSA-cccc-3333 bugs | wc -l | tr -d ' ')"
assert_eq "one an open bug already names is not filed again" "1" "$(grep -rl GHSA-dddd-4444 bugs | wc -l | tr -d ' ')"
assert_eq "the bugs are committed" "" "$(git status --porcelain bugs)"
assert_has "on the record" "main scanned: fail; 2 filed, 1 already open" "$(cat .claude/orchestrator/events.log)"
LV_DAILY_HOUR=09 "$D" --due >/dev/null; assert_eq "once a day: not due again today" "1" "$?"
n0=$(ls bugs/open | wc -l | tr -d ' ')
LV_DAILY_TODAY=2099-01-01 LV_DAILY_HOUR=07 "$D" --now >/dev/null 2>&1
assert_eq "tomorrow's run files nothing already filed" "$n0" "$(ls bugs/open | wc -l | tr -d ' ')"

echo "3. --tick, --status, /lv-tray, the daemon"
st=$("$D" --status)
assert_has "--status names the last run" "DAILY_SCAN_RESULT=fail" "$st"
assert_has "…and its age" "DAILY_SCAN_AGE_DAYS=0" "$st"
assert_has "/lv-tray shows the scan's age" "security scan of main: today (fail)" "$("$S/lv-tray.sh" 2>/dev/null)"
: > "$STUB_LOG"
out=$(LV_DAILY_TODAY=2099-01-02 LV_DAILY_HOUR=08 "$D" --tick)
assert_has "--tick starts it when due" "security scan started" "$out"
assert_eq "…claiming the day before it forks" "2099-01-02" "$(cut -f1 .claude/orchestrator/security/daily.state)"
LV_DAILY_TODAY=2099-01-02 LV_DAILY_HOUR=08 "$D" --tick >/dev/null
for _ in $(seq 1 50); do [ -d .claude/orchestrator/security/daily.lock ] || break; sleep 0.2; done
assert_eq "…once: a second tick the same day starts nothing" "1" "$(wc -l < "$STUB_LOG" | tr -d ' ')"
printf 'orchestrator:\n  enabled: true\nsecurity:\n  scanHour: 06\n' >> levain.yml
: > "$STUB_LOG"
LV_DAILY_TODAY=2099-01-03 LV_DAILY_HOUR=08 "$S/lv-orchestrate.sh" --sweep --dry-run >/dev/null 2>&1
LV_DAILY_TODAY=2099-01-03 LV_DAILY_HOUR=08 "$S/lv-orchestrate.sh" --sweep >/dev/null 2>&1
sleep 1
assert_eq "a one-off --sweep never starts the scan" "0" "$(wc -l < "$STUB_LOG" | tr -d ' ')"
out=$(LV_SECURITY_TICK=1 LV_DAILY_TODAY=2099-01-03 LV_DAILY_HOUR=08 "$S/lv-orchestrate.sh" --sweep --dry-run 2>&1)
assert_has "the daemon's tick would (dry run)" "would start the security scan (daily scan of main" "$out"
git checkout -q -- levain.yml 2>/dev/null || true

echo
echo "security-daily: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
