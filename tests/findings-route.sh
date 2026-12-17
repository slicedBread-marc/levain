#!/usr/bin/env bash
# findings-route.sh — lv-findings-route.sh and lv-findings-guard.sh on
# security findings (a client's LVI-068, LVI-069).
#
#   1. An indented `**Security**:` checkbox is read as a top-level finding.
#   2. An unchecked BROAD-SCOPE line routes `active` unless it names a bug that
#      exists under bugs/{open,triaged,closed}/; named and filed, it travels.
#   3. A clean security pass written as plain text is not a finding.
#   4. lv-findings-guard.sh reopens a security tick or scope tag introduced by
#      any commit but a verify( one, and the router runs it before routing.
#
# Usage: ./tests/findings-route.sh   Exit 0 if all pass, 1 on any failure.

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$REPO_ROOT/scripts/v2.00"
PASS=0; FAIL=0
TEST_DIR=$(mktemp -d)
cleanup() { [ -z "${KEEP:-}" ] && rm -rf "$TEST_DIR"; return 0; }
trap cleanup EXIT

ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want [$2], got [$3]"; fi; }
assert_has() { if printf '%s' "$3" | grep -F -- "$2" >/dev/null; then ok "$1"; else bad "$1" "no [$2] in: $(printf '%s' "$3" | head -c 400)"; fi; }

C="$TEST_DIR/client"
mkdir -p "$C/plans/PLN-001-x" "$C/bugs/open/BUG-005-leak" "$C/bugs/closed/BUG-006-old"
cd "$C" || exit 1
git init -q -b develop . && git config user.email t@t && git config user.name t
printf 'project_slug: t\n' > levain.yml
git add -A && git commit -qm init

F="plans/PLN-001-x/findings.md"
route() { "$S/lv-findings-route.sh" plans/PLN-001-x 2>"$TEST_DIR/err"; }

echo "1. indented security findings"
cat > "$F" <<'MD'
## Verify — 2026-12-17

- [x] **Code**: fixed
  - [ ] **Security**: reset link built from Host header ← PLAN-SCOPED
MD
assert_eq "an indented PLAN-SCOPED security line escalates" "escalated" "$(route)"
cat > "$F" <<'MD'
## Verify — 2026-12-17

Some prose
    - [ ] **Security**: no attempt limit on sign-in
MD
assert_eq "an indented untagged security line routes active" "active" "$(route)"
cat > "$F" <<'MD'
## Verify — 2026-12-17

  - [ ] **Code**: an indented non-security checkbox is still not a finding
MD
assert_eq "indented non-security checkboxes keep their old reading" "clean" "$(route)"

echo "2. BROAD-SCOPE must name a filed bug"
cat > "$F" <<'MD'
## Verify — 2026-12-17

- [ ] **Security**: No CSRF on any POST endpoint ← BROAD-SCOPE
MD
assert_eq "an unnamed BROAD-SCOPE line routes active" "active" "$(route)"
assert_has "and says why on stderr" "BROAD-SCOPE finding without a filed bug:" "$(cat "$TEST_DIR/err")"
printf -- '- [ ] **Security**: No CSRF ← BROAD-SCOPE BUG-099\n' > "$F"
assert_eq "a named bug that does not exist routes active" "active" "$(route)"
printf -- '- [ ] **Security**: No CSRF ← BROAD-SCOPE BUG-005\n' > "$F"
assert_eq "a named open bug lets the finding travel" "clean" "$(route)"
printf -- '- [ ] **Code**: flaky test in another plan, filed as BUG-006 ← BROAD-SCOPE\n' > "$F"
assert_eq "a closed bug named before the tag also counts" "clean" "$(route)"
printf -- '- [ ] **Code**: unrelated defect ← BROAD-SCOPE\n' > "$F"
assert_eq "non-security BROAD-SCOPE lines need a bug too" "active" "$(route)"
printf -- '- [x] **Security**: No CSRF ← BROAD-SCOPE\n' > "$F"
assert_eq "a checked BROAD-SCOPE line is not held" "clean" "$(route)"

echo "3. a clean pass is plain text"
printf '## Verify — 2026-12-17\n\nSecurity: no findings (sonnet)\n' > "$F"
assert_eq "a plain-text clean pass routes clean" "clean" "$(route)"

echo "4. only verify may clear a security finding (LVI-069)"
G="$S/lv-findings-guard.sh"
commit_as() { git add -A && git commit -qm "$1"; }
cat > "$F" <<'MD'
## Verify — 2026-12-17

- [ ] **Security**: no attempt limit on sign-in (src/Auth.cs:10)
- [ ] **Security**: reset link trusts Host (src/Reset.cs:4)
- [ ] **Code**: missing test
MD
commit_as "verify(PLN-001-x): 3 findings — back to active for fixes"
sed -i.bak 's/^- \[ \] \*\*Security\*\*: no attempt limit on sign-in (src\/Auth.cs:10)$/- [x] **Security**: no attempt limit on sign-in (src\/Auth.cs:10)/' "$F"
sed -i.bak 's/^- \[ \] \*\*Security\*\*: reset link trusts Host (src\/Reset.cs:4)$/- [ ] **Security**: reset link trusts Host (src\/Reset.cs:4) ← BROAD-SCOPE BUG-005/' "$F"
sed -i.bak 's/^- \[ \] \*\*Code\*\*/- [x] **Code**/' "$F"
rm -f "$F.bak"
"$G" plans/PLN-001-x 2>/dev/null
assert_eq "uncommitted changes are not judged" "1" "$(grep -c '^- \[x\] \*\*Security' "$F" | xargs)"
commit_as "implement(PLN-001-x): fixes"
out=$("$G" plans/PLN-001-x 2>&1)
assert_has "a security tick made outside verify is reopened" \
  "- [ ] **Security**: no attempt limit on sign-in (src/Auth.cs:10) — reopened: ticked outside verify" "$(cat "$F")"
assert_has "a scope tag added outside verify is stripped and reopened" \
  "- [ ] **Security**: reset link trusts Host (src/Reset.cs:4) — reopened: ticked outside verify" "$(cat "$F")"
assert_has "a non-security tick is left alone" "- [x] **Code**: missing test" "$(cat "$F")"
assert_has "the guard says what it reopened" "reopened, ticked or tagged outside verify" "$out"
assert_eq "one findings-guard event per reopened line" "2" \
  "$(grep -c "$(printf '\tfindings-guard\t')" .claude/orchestrator/events.log | xargs)"
before=$(cat "$F"); "$G" plans/PLN-001-x 2>/dev/null
assert_eq "a second run changes nothing" "$before" "$(cat "$F")"
commit_as "verify(PLN-001-x): reopened lines"
sed -i.bak 's/^- \[ \] \*\*Security\*\*: no attempt limit on sign-in (src\/Auth.cs:10) — reopened: ticked outside verify$/- [x] **Security**: no attempt limit on sign-in (src\/Auth.cs:10) — fixed in abc123/' "$F"; rm -f "$F.bak"
commit_as "verify(PLN-001-x): re-checked — clean"
"$G" plans/PLN-001-x 2>/dev/null
assert_has "a tick made by a verify( commit stands" "- [x] **Security**: no attempt limit on sign-in (src/Auth.cs:10) — fixed in abc123" "$(cat "$F")"
printf -- '- [ ] **Security**: implementer retag ← PLAN-SCOPED\n' >> "$F"
commit_as "implement(PLN-001-x): retag"
assert_eq "the router runs the guard first, so a retag outside verify cannot escalate" "active" "$(route)"
assert_has "…and the line was reopened" "- [ ] **Security**: implementer retag — reopened: ticked outside verify" "$(cat "$F")"

echo
echo "findings-route: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
