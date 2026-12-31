#!/usr/bin/env bash
# security-scan.sh — lv-security-scan.sh (a client's LVI-071).
#
#   1. --tree: a stub audit's high finding fails; the receipt names counts.
#   2. The allowlist: a valid entry suppresses; no expiry, >90 days out or
#      expired does not.
#   3. Secrets: a fake key generated here (never a literal in this file) is
#      reported as file:line rule, and its value is printed nowhere.
#   4. --diff: only lines added since the base are scanned for secrets.
#   5. --secrets --staged, and the LV_SECRET_SCAN=skip bypass, logged.
#   6. A missing tool: a warning pre-launch, exit 3 (refused) when live.
#   7. Reuse on the same tree and config; npm's text report is parsed;
#      a gitleaks that will not run falls back to the built-in patterns.
#
# Usage: ./tests/security-scan.sh   Exit 0 if all pass, 1 on any failure.

set -uo pipefail
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCAN="$REPO_ROOT/scripts/v2.00/lv-security-scan.sh"
PASS=0; FAIL=0
TEST_DIR=$(mktemp -d)
export XDG_CACHE_HOME="$TEST_DIR/xdg-cache"   # machine worker slots and the usage hold (LVI-106)
cleanup() { [ -z "${KEEP:-}" ] && rm -rf "$TEST_DIR"; return 0; }
trap cleanup EXIT
ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want [$2], got [$3]"; fi; }
assert_has() { if printf '%s' "$3" | grep -F -- "$2" >/dev/null; then ok "$1"; else bad "$1" "no [$2] in: $(printf '%s' "$3" | head -c 600)"; fi; }
assert_not() { if printf '%s' "$3" | grep -F -- "$2" >/dev/null; then bad "$1" "unexpected [$2]"; else ok "$1"; fi; }

day() { date -j -v"$1"d +%Y-%m-%d 2>/dev/null || date -d "$1 days" +%Y-%m-%d; }
# A fake AWS-shaped key, built at run time so no literal key sits in the repo.
# From $RANDOM, not `tr -dc … < /dev/urandom | head`: that pipeline never ended on
# the macOS CI runners (the test printed nothing more until the 20-minute kill).
# Base32 letters, which both the built-in pattern and gitleaks' rule accept.
_b32=ABCDEFGHIJKLMNOPQRSTUVWXYZ234567; FAKE=AKIA
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16; do FAKE="$FAKE${_b32:$((RANDOM % 32)):1}"; done

C="$TEST_DIR/client"; mkdir -p "$C/bin" "$C/.levain"; cd "$C" || exit 1
git init -q -b develop . && git config user.email t@t && git config user.name tester
cat > bin/audit-stub <<'SH'
#!/bin/sh
echo "Project 'App' has the following vulnerable packages"
echo "   [net10.0]: "
echo "   Top-level Package      Requested   Resolved   Severity   Advisory URL"
echo "   > OpenTelemetry.Api    1.9.0       1.9.0      High       https://github.com/advisories/GHSA-aaaa-bbbb-cccc"
exit 0
SH
chmod +x bin/audit-stub
cfg() {   # cfg <audit_command> [tier]
  cat > levain.yml <<YML
project_slug: t
projectProfile:
  tier: ${2:-pre-launch}
security:
  audit_command: "$1"
  secret_scan: auto
  failOn: high
YML
}
cfg "$C/bin/audit-stub"
printf 'hello\n' > app.txt
git add -A && git commit -qm init
export LV_SECSCAN_REUSE=0

echo "1. tree audit"
out=$("$SCAN" --tree 2>&1); rc=$?
assert_eq "a high finding fails the scan" "1" "$rc"
assert_has "the receipt counts it" "SECSCAN_AUDIT=fail (0 critical, 1 high)" "$out"
assert_has "secrets pass on a clean tree" "SECSCAN_SECRETS=pass" "$out"
assert_has "no SAST configured is a skip" "SECSCAN_SAST=skipped" "$out"
assert_has "the tree sha is on the receipt" "SECSCAN_TREE=$(git rev-parse HEAD)" "$out"
findings=$(printf '%s' "$out" | sed -n 's/^SECSCAN_FINDINGS=//p')
assert_has "the finding names package and advisory" "OpenTelemetry.Api	GHSA-aaaa-bbbb-cccc" "$(cat "$findings")"

echo "1b. an audit that fails without a word (a client's LVI-015)"
printf '#!/bin/sh\necho x >> "%s"\n[ "$(wc -l < "%s")" -ge "${QUIET_UNTIL:-2}" ] || exit 1\necho "no vulnerable packages"\n' "$C/tries" "$C/tries" > "$C/bin/audit-quiet"
chmod +x "$C/bin/audit-quiet"; cfg "$C/bin/audit-quiet"; : > "$C/tries"
out=$(LV_SECSCAN_RETRY_SECS=0 "$SCAN" --tree 2>&1); rc=$?
assert_eq "is run again, and its answer counts" "0 2" "$rc $(wc -l < "$C/tries" | tr -d ' ')"
: > "$C/tries"
out=$(LV_SECSCAN_REUSE=1 QUIET_UNTIL=99 LV_SECSCAN_RETRY_SECS=0 "$SCAN" --tree --no-reuse 2>&1); rc=$?
assert_eq "three silent failures are still a red gate" "1 3" "$rc $(wc -l < "$C/tries" | tr -d ' ')"
out=$(LV_SECSCAN_REUSE=1 "$SCAN" --tree 2>&1); rc=$?
assert_eq "and the next scan runs, not reusing it" "0" "$rc"
assert_not "…" "SECSCAN_REUSED" "$out"
rm -f "$C/tries" "$C/bin/audit-quiet"; cfg "$C/bin/audit-stub"

echo "2. allowlist"
printf 'GHSA-aaaa-bbbb-cccc %s accepted until the upgrade lands\n' "$(day +30)" > .levain/security-allow.txt
out=$("$SCAN" --tree 2>&1); assert_eq "a valid entry suppresses" "0" "$?"
printf 'GHSA-aaaa-bbbb-cccc %s too far\n' "$(day +120)" > .levain/security-allow.txt
"$SCAN" --tree >/dev/null 2>&1; assert_eq "an entry over 90 days out is invalid" "1" "$?"
printf 'GHSA-aaaa-bbbb-cccc forever\n' > .levain/security-allow.txt
"$SCAN" --tree >/dev/null 2>&1; assert_eq "an entry without expiry is invalid" "1" "$?"
printf 'GHSA-aaaa-bbbb-cccc %s lapsed\n' "$(day -1)" > .levain/security-allow.txt
"$SCAN" --tree >/dev/null 2>&1; assert_eq "an expired entry stops suppressing" "1" "$?"
printf 'GHSA-aaaa-bbbb-cccc %s ok\n' "$(day +30)" > .levain/security-allow.txt

echo "3. secrets in the tree"
printf 'a = 1\nkey = "%s"\n' "$FAKE" > config.txt
git add -A && git commit -qm key
out=$("$SCAN" --tree 2>&1); rc=$?
assert_eq "a planted key fails" "1" "$rc"
assert_has "reported as file:line rule" "config.txt:2 aws-access-key" "$out"
assert_has "counted as critical" "SECSCAN_SECRETS=fail (1 critical, 0 high)" "$out"
assert_not "the value is never printed" "$FAKE" "$out"
log=$(printf '%s' "$out" | sed -n 's/^SECSCAN_LOG=//p')
assert_not "nor written to the log" "$FAKE" "$(cat "$log" "$(printf '%s' "$out" | sed -n 's/^SECSCAN_FINDINGS=//p')")"
printf 'config.txt:aws-access-key %s test fixture\n' "$(day +10)" >> .levain/security-allow.txt
"$SCAN" --tree >/dev/null 2>&1; assert_eq "a secret's fingerprint can be allowlisted" "0" "$?"
git rm -q config.txt && git commit -qm unkey
head -1 .levain/security-allow.txt > .levain/a && mv .levain/a .levain/security-allow.txt

echo "4. diff"
base=$(git rev-parse HEAD)
printf 'token = "%s"\n' "$FAKE" > new.txt; git add -A && git commit -qm add
out=$("$SCAN" --diff "$base" 2>&1)
assert_has "an added key is found in the diff" "new.txt:1 aws-access-key" "$out"
base2=$(git rev-parse HEAD); printf 'x\n' >> app.txt; git add -A && git commit -qm more
out=$("$SCAN" --diff "$base2" 2>&1)
assert_has "a key outside the diff is not the diff's" "SECSCAN_SECRETS=pass" "$out"
printf 'GHSA-aaaa-bbbb-cccc' > .levain/security-allow.txt   # no expiry: the finding counts
out=$("$SCAN" --diff "$base2" 2>&1)
assert_has "an audit finding with no manifest change is pre-existing" "GHSA-aaaa-bbbb-cccc	pre-existing" \
  "$(cat "$(printf '%s' "$out" | sed -n 's/^SECSCAN_FINDINGS=//p')")"
printf 'GHSA-aaaa-bbbb-cccc %s ok\n' "$(day +30)" > .levain/security-allow.txt
git rm -q new.txt && git commit -qm clean

echo "5. staged"
printf 'k = "%s"\n' "$FAKE" > staged.txt; git add staged.txt
out=$("$SCAN" --secrets --staged -- staged.txt 2>&1); rc=$?
assert_eq "a staged key is refused" "1" "$rc"
assert_has "as file:line rule only" "staged.txt:1 aws-access-key" "$out"
assert_not "without the value" "$FAKE" "$out"
out=$("$SCAN" --secrets --staged -- app.txt 2>&1); assert_eq "paths limit the staged scan" "0" "$?"
LV_SECRET_SCAN=skip "$SCAN" --secrets --staged >/dev/null 2>&1; assert_eq "LV_SECRET_SCAN=skip bypasses" "0" "$?"
assert_has "and the bypass is logged with the user" "LV_SECRET_SCAN=skip by tester" "$(cat .claude/orchestrator/events.log)"
git rm -q --cached staged.txt; rm -f staged.txt

echo "6. a missing tool"
cfg "no-such-audit-tool-xyz --json"
out=$("$SCAN" --tree 2>&1); rc=$?
assert_eq "pre-launch: a warning, not a refusal" "0" "$rc"
assert_has "the receipt names the missing tool" "SECSCAN_MISSING=no-such-audit-tool-xyz" "$out"
assert_has "as a skip" "SECSCAN_AUDIT=skipped (no-such-audit-tool-xyz not installed)" "$out"
cfg "no-such-audit-tool-xyz --json" governed
"$SCAN" --tree >/dev/null 2>&1; assert_eq "live: refused (exit 3)" "3" "$?"
mkdir -p plans; printf '# Plan Registry\n\n| ID | Slug | State | Priority | Branch | Updated | WF | Tags | Deps |\n|-|-|-|-|-|-|-|-|-|\n<!-- Counter: 1 -->\n' > plans/REGISTRY.md
assert_has "lv-tray names the missing tool" "not installed — no-such-audit-tool-xyz" \
  "$("$REPO_ROOT/scripts/v2.00/lv-tray.sh" --plain 2>&1)"

echo "7. reuse, npm, gitleaks fallback"
cfg "$C/bin/audit-stub"
unset LV_SECSCAN_REUSE
"$SCAN" --tree >/dev/null 2>&1
out=$("$SCAN" --tree 2>&1); assert_has "same tree and config is reused" "SECSCAN_REUSED=" "$out"
out=$("$SCAN" --tree --no-reuse 2>&1); assert_not "--no-reuse runs again" "SECSCAN_REUSED=" "$out"
export LV_SECSCAN_REUSE=0
cat > bin/npm-stub <<'SH'
#!/bin/sh
cat <<'R'
# npm audit report

lodash  <4.17.21
Severity: critical
Prototype Pollution - https://github.com/advisories/GHSA-dddd-eeee-ffff
fix available via `npm audit fix`
node_modules/lodash

1 critical severity vulnerability
R
exit 1
SH
chmod +x bin/npm-stub; cfg "$C/bin/npm-stub"
out=$("$SCAN" --tree 2>&1)
assert_has "npm's text report is parsed" "SECSCAN_AUDIT=fail (1 critical, 0 high)" "$out"
assert_has "with package and advisory" "lodash	GHSA-dddd-eeee-ffff" "$(cat "$(printf '%s' "$out" | sed -n 's/^SECSCAN_FINDINGS=//p')")"
printf '#!/bin/sh\nexit 2\n' > bin/gitleaks; chmod +x bin/gitleaks
cfg "$C/bin/audit-stub"
printf 'k = "%s"\n' "$FAKE" > g.txt; git add g.txt && git commit -qm g
out=$(PATH="$C/bin:$PATH" "$SCAN" --tree 2>&1)
assert_has "a broken gitleaks falls back to the built-in patterns" "g.txt:1 aws-access-key" "$out"

echo
echo "security-scan: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
