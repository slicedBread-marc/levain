#!/usr/bin/env bash
# fresh-account.sh — lv-fresh-account.sh (a client's LVI-063).
#
# Usage: ./tests/fresh-account.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="${LV_TEST_SCRIPT_DIR:-$REPO_ROOT/scripts/v2.00}"
PASS=0; FAIL=0
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT

ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want [$2], got [$3]"; fi; }

cd "$T" || exit 1
git init -qb develop; git config user.email t@t; git config user.name t
mkdir -p plans; printf '# Plan Registry\n' > plans/REGISTRY.md

echo "fresh-account.sh"

printf 'test_account_note: "sign in as dev@example.com"\n' > levain.yml
out=$("$S/lv-fresh-account.sh" c1-abc1234); rc=$?
eval "$out"
assert_eq "unset: never an error" 0 "$rc"
assert_eq "unset: no account" "false" "$FRESH_ACCOUNT_AVAILABLE"
case "$FRESH_ACCOUNT_NOTE" in *"fresh accounts unavailable"*) ok "unset: the line to record says so" ;; *) bad "unset note" "$FRESH_ACCOUNT_NOTE" ;; esac

cat > levain.yml <<'CFG'
test_account_fresh_command: "echo provisioning >&2; echo noise; echo \"t-$ACCOUNT_SUFFIX@$FEATURE_PORT.test\""
test_signin_url: "{origin}/dev/sign-in?as={account}&returnUrl={return}"
CFG
out=$(FEATURE_PORT=5123 "$S/lv-fresh-account.sh" c3-a1b2c3d 2>/dev/null); rc=$?
eval "$out"
assert_eq "set: exit 0" 0 "$rc"
assert_eq "the last line printed is the account, suffix and port passed in" "t-c3-a1b2c3d@5123.test" "$FRESH_ACCOUNT"
assert_eq "and the sign-in URL is filled in" "http://localhost:5123/dev/sign-in?as=t-c3-a1b2c3d%405123.test&returnUrl=%2F" "$FRESH_SIGNIN_URL"

printf 'test_account_fresh_command: "exit 3"\n' > levain.yml
FEATURE_PORT=5123 "$S/lv-fresh-account.sh" c3-a1b2c3d >/dev/null 2>&1; rc=$?
assert_eq "a failing command is a setup failure (exit 1)" 1 "$rc"
printf 'test_account_fresh_command: "true"\n' > levain.yml
FEATURE_PORT=5123 "$S/lv-fresh-account.sh" c3-a1b2c3d >/dev/null 2>&1; rc=$?
assert_eq "so is one that prints nothing" 1 "$rc"
"$S/lv-fresh-account.sh" >/dev/null 2>&1; rc=$?
assert_eq "no suffix is usage" 2 "$rc"

echo ""
echo "fresh-account: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
