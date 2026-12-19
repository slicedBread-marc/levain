#!/usr/bin/env bash
# security-audit.sh — the security-audit daemon role (a client's LVI-080).
#
#   1. lv-security-audit.sh --due: periodic (never audited, auditEveryDays),
#      pre-launch (14 days before live_from, once), requested; --started spends
#      the window.
#   2. The role: a stub `claude` worker is spawned with the lv-security-audit
#      skill on orchestrator.models.securityAudit (default opus), once per
#      window; `--security-audit` starts one by hand; a one-off --sweep never
#      starts a calendar audit; the role is in the docs' roles table.
#
# Usage: ./tests/security-audit.sh   Exit 0 if all pass, 1 on any failure.

set -uo pipefail
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$REPO_ROOT/scripts/v2.00"
PASS=0; FAIL=0
TEST_DIR=$(mktemp -d)
export XDG_CACHE_HOME="$TEST_DIR/xdg-cache"   # machine worker slots and the usage hold (LVI-106)
cleanup() { [ -z "${KEEP:-}" ] && rm -rf "$TEST_DIR"; return 0; }
trap cleanup EXIT
ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want [$2], got [$3]"; fi; }
assert_has() { if printf '%s' "$3" | grep -F -- "$2" >/dev/null; then ok "$1"; else bad "$1" "no [$2] in: $(printf '%s' "$3" | head -c 600)"; fi; }
unset LV_UNATTENDED LV_ROLE LV_SECURITY_TICK

C="$TEST_DIR/client"; git init -q -b develop "$C"; cd "$C" || exit 1
git config user.email t@t; git config user.name t
printf 'project_slug: "sa"\norchestrator:\n  enabled: true\n' > levain.yml
mkdir -p plans bugs/open; printf '.claude/orchestrator/\n' > .gitignore
printf '# Plan Registry\n\n| ID | Slug | State | Priority | Branch | Updated | WF | Tags | Deps |\n|-|-|-|-|-|-|-|-|-|\n\n<!-- Counter: 9 -->\n' > plans/REGISTRY.md
git add -A; git commit -qm init
A="$S/lv-security-audit.sh"

echo "1. --due"
LV_AUDIT_TODAY=2026-12-01 "$A" --due >/dev/null; rc=$?
assert_eq "never audited: the clock starts, nothing is due yet" "1|2026-12-01" "$rc|$(cat .claude/orchestrator/security/audit.first-seen)"
assert_eq "…29 days after first seen, still not" "1" "$(LV_AUDIT_TODAY=2026-12-30 "$A" --due >/dev/null; echo $?)"
assert_has "…auditEveryDays after first seen, due" "periodic: never audited, first seen 2026-12-01, every 30 days" "$(LV_AUDIT_TODAY=2026-12-31 "$A" --due)"
LV_AUDIT_TODAY=2027-01-10 "$A" --started
assert_eq "--started spends the window" "1" "$(LV_AUDIT_TODAY=2027-01-11 "$A" --due >/dev/null; echo $?)"
assert_eq "…29 days on, still not due" "1" "$(LV_AUDIT_TODAY=2027-02-08 "$A" --due >/dev/null; echo $?)"
assert_has "…30 days on, due again" "periodic: last audit 2027-01-10, every 30 days" "$(LV_AUDIT_TODAY=2027-02-09 "$A" --due)"
printf 'project_slug: "sa"\norchestrator:\n  enabled: true\nsecurity:\n  auditEveryDays: 7\n' > levain.yml
assert_eq "auditEveryDays sets the period" "0" "$(LV_AUDIT_TODAY=2027-01-17 "$A" --due >/dev/null; echo $?)"
printf 'project_slug: "sa"\norchestrator:\n  enabled: true\nprojectProfile:\n  tier: pre-launch\n  live_from: 2027-01-30\n' > levain.yml
assert_eq "15 days before live_from: not yet" "1" "$(LV_AUDIT_TODAY=2027-01-15 "$A" --due >/dev/null; echo $?)"
assert_has "14 days before live_from, no audit since: due" "pre-launch: live_from 2027-01-30 is 14 day(s) away" "$(LV_AUDIT_TODAY=2027-01-16 "$A" --due)"
LV_AUDIT_TODAY=2027-01-16 "$A" --started
assert_eq "…once in that window" "1" "$(LV_AUDIT_TODAY=2027-01-25 "$A" --due >/dev/null; echo $?)"
"$A" --request
assert_has "requested by hand: due whatever the calendar" "requested by hand" "$(LV_AUDIT_TODAY=2027-01-25 "$A" --due)"
assert_has "--status shows it" "SECAUDIT_REQUESTED=true" "$("$A" --status)"
LV_AUDIT_TODAY=2027-01-25 "$A" --started
assert_has "…and a start clears it" "SECAUDIT_REQUESTED=false" "$("$A" --status)"
assert_has "--status names the last start" "SECAUDIT_LAST=2027-01-25" "$("$A" --status)"

echo "2. the role, with a stub worker"
STUB_BIN="$TEST_DIR/bin"; mkdir -p "$STUB_BIN"
cat > "$STUB_BIN/claude" <<STUB
#!/usr/bin/env bash
{ echo "ARGS: \$*"; echo "ROLE=\$LV_ROLE ARTIFACT=\$LV_ARTIFACT UNATTENDED=\$LV_UNATTENDED"; } >> "$TEST_DIR/claude.log"
mkdir -p plans/security-audits && echo "# Security audit" > plans/security-audits/stub.md
exit 0
STUB
chmod +x "$STUB_BIN/claude"
export PATH="$STUB_BIN:$PATH"
printf 'project_slug: "sa"\norchestrator:\n  enabled: true\n' > levain.yml
rm -f .claude/orchestrator/security/audit.*
printf '2026-01-01\n' > .claude/orchestrator/security/audit.first-seen
waitw() { for _ in $(seq 1 50); do [ -s "$TEST_DIR/claude.log" ] && ! ls .claude/orchestrator/logs/*-security-audit.pid >/dev/null 2>&1 && break; sleep 0.2; done; }
: > "$TEST_DIR/claude.log"
"$S/lv-orchestrate.sh" --sweep >/dev/null 2>&1; sleep 1
assert_eq "a one-off --sweep never starts a calendar audit" "" "$(cat "$TEST_DIR/claude.log")"
out=$(LV_SECURITY_TICK=1 "$S/lv-orchestrate.sh" --sweep 2>&1); waitw
assert_has "the daemon's sweep dispatches it when due" "dispatched" "$out"
log=$(cat "$TEST_DIR/claude.log")
assert_has "…on opus by default" "--model opus" "$log"
assert_has "…with the lv-security-audit skill" ".claude/skills/lv-security-audit/SKILL.md" "$log"
assert_has "…unattended, as SECAUDIT" "ROLE=security-audit ARTIFACT=SECAUDIT UNATTENDED=1" "$log"
assert_eq "…and the window is spent at launch" "$(date +%Y-%m-%d)" "$(cat .claude/orchestrator/security/audit.last)"
: > "$TEST_DIR/claude.log"
LV_SECURITY_TICK=1 "$S/lv-orchestrate.sh" --sweep >/dev/null 2>&1; sleep 1
assert_eq "one run per window: the next sweep starts nothing" "" "$(cat "$TEST_DIR/claude.log")"
printf 'project_slug: "sa"\norchestrator:\n  enabled: true\n  models:\n    securityAudit: sonnet\n' > levain.yml
out=$("$S/lv-orchestrate.sh" --security-audit 2>&1); waitw
assert_has "--security-audit starts one by hand" "security audit started" "$out"
assert_has "…on orchestrator.models.securityAudit" "--model sonnet" "$(cat "$TEST_DIR/claude.log")"
assert_has "--security-audit --dry-run spawns nothing" "would start the security audit" "$("$S/lv-orchestrate.sh" --security-audit --dry-run 2>&1)"
assert_has "the role is in the docs' roles table" "| security-audit | opus (\`securityAudit\`) |" "$(cat "$REPO_ROOT/docs/orchestrator.md")"
assert_has "the skill writes only bugs and the report" "No source edits" "$(cat "$REPO_ROOT/skills/lv-security-audit/SKILL.md")"

echo
echo "security-audit: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
