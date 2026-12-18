#!/usr/bin/env bash
# plan-lint.sh — lv-plan-lint.sh and the ## Security section (a client's LVI-077).
#
#   1. Detection fires → the section is required, every sub-head filled, entry
#      points say who may call them, abuse cases have ids and automated
#      [security] Tests rows; Manual only with (external).
#   2. Detection does not fire → not required; an older WF version is exempt.
#   3. Pre-launch spec-approval is self-answered approve only on a review whose
#      Security verdict is Approved; otherwise reject, and the plan stays draft.
#
# Usage: ./tests/plan-lint.sh   Exit 0 if all pass, 1 on any failure.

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
assert_has() { if printf '%s' "$3" | grep -F -- "$2" >/dev/null; then ok "$1"; else bad "$1" "no [$2] in: $(printf '%s' "$3" | head -c 700)"; fi; }
assert_not() { if printf '%s' "$3" | grep -F -- "$2" >/dev/null; then bad "$1" "unexpected [$2]"; else ok "$1"; fi; }
unset LV_UNATTENDED

C="$TEST_DIR/c"; git init -q -b develop "$C"; cd "$C" || exit 1
git config user.email t@t; git config user.name t
printf 'project_slug: "pl"\n' > levain.yml; printf '.claude/\n' > .gitignore
mkdir -p plans/PLN-001-reset plans/PLN-002-label plans/PLN-003-old
{
  printf '# Plan Registry\n\n| ID | Slug | State | Priority | Branch | Updated | WF | Tags | Deps |\n|-|-|-|-|-|-|-|-|-|\n'
  printf '| PLN-001 | reset | draft | — | — | 2026-12-17 | 16.83.0 | — | — |\n'
  printf '| PLN-002 | label | draft | — | — | 2026-12-17 | 16.83.0 | — | — |\n'
  printf '| PLN-003 | old | draft | — | — | 2026-12-01 | 16.70.0 | — | — |\n'
  printf '\n<!-- Counter: 9 -->\n'
} > plans/REGISTRY.md
head_part() { cat <<'P'
# Password reset

## Goal
Add a password reset endpoint that emails a reset link.

## Steps

### Step 1: Endpoint
- **Files:** modify `src/Web/ResetEndpoints.cs`
- **What:** MapPost("/reset") sends the link.

## Tests

| ID | Type | Description | Command |
|-|-|-|-|
P
}
write() {   # write <tests rows> <security body> [manual]
  { head_part; printf '%s\n' "$1"; printf '\n## Design Decisions\n- none\n\n## Security\n%s\n' "$2"
    printf '\n## Verification Checklist\n\n### Human Test Criteria\n\n#### Manual\n%s\n\n## Review\n%s\n' "${3:-}" "${4:-}"; } > plans/PLN-001-reset/plan.md
}
FULL='### Assets
- accounts

### Entry points
- `POST /reset` — who may call it: anonymous

### Trust boundaries
- the email address from the form

### Abuse cases
- **AC1** — **Attacker:** anyone — **Action:** requests 50 resets — **Expected refusal:** 429 after 5

### Security events logged
- refused resets, without the address'
lint() { "$S/lv-plan-lint.sh" "$1" 2>&1; }

echo "1. detection fires"
write '| T1 | Unit | reset sends a link | x |' ''
sed -i.bak '/^## Security$/d' plans/PLN-001-reset/plan.md; rm -f plans/PLN-001-reset/plan.md.bak
out=$(lint PLN-001); rc=$?
assert_eq "no section fails" "1" "$rc"
assert_has "…saying detection fired" "no ## Security section, and detection fires" "$out"
write '| T1 | Unit | reset | x |' 'Not applicable: tiny'
assert_has "Not applicable is refused when detection fires" "says Not applicable" "$(lint PLN-001)"
write '| T1 | Unit | [security] AC1 the 6th reset in a minute gets 429 | x |' "$FULL"
out=$(lint PLN-001); rc=$?
assert_eq "a full section with an automated [security] row passes" "0" "$rc"
assert_has "…and says it was required" "PLAN_LINT_SECURITY=required" "$out"
write '| T1 | Manual | [security] AC1 try it by hand | x |' "$FULL"
assert_has "an abuse case tested only by hand fails" "AC1 is tested only by a Manual [security] row" "$(lint PLN-001)"
write '| T1 | Unit | reset | x |' "$FULL" '- [ ] (external) [security] AC1 the provider throttles at 5'
assert_eq "…unless it is an (external) #### Manual criterion" "0" "$(lint PLN-001 >/dev/null; echo $?)"
write '| T1 | Unit | reset | x |' "$FULL"
assert_has "an abuse case with no [security] row fails" "AC1 has no automated ## Tests row tagged [security]" "$(lint PLN-001)"
write '| T1 | Unit | [security] AC1 x | x |' "$(printf '%s' "$FULL" | sed 's/ — who may call it: anonymous//')"
assert_has "an entry point must say who may call it" "does not say who may call it" "$(lint PLN-001)"
write '| T1 | Unit | [security] AC1 x | x |' "$(printf '%s' "$FULL" | sed 's/^- refused resets.*$//')"
assert_has "an empty sub-head fails" "### Security events logged is missing or empty" "$(lint PLN-001)"
write '| T1 | Unit | [security] AC1 x | x |' "$(printf '%s' "$FULL" | sed 's/\*\*AC1\*\* — //')"
assert_has "an abuse case needs an id" "Abuse case has no id" "$(lint PLN-001)"

echo "2. detection does not fire, and older plans"
printf '# Label\n\n## Goal\nRename the print button label.\n\n## Steps\n\n### Step 1: Label\n- **Files:** modify `src/App/print.html`\n' > plans/PLN-002-label/plan.md
out=$(lint PLN-002); rc=$?
assert_eq "a UI label change needs nothing" "0" "$rc"
assert_has "…not-required" "PLAN_LINT_SECURITY=not-required" "$out"
cp plans/PLN-001-reset/plan.md plans/PLN-003-old/plan.md; sed -i.bak '/^## Security$/,$d' plans/PLN-003-old/plan.md; rm -f plans/PLN-003-old/plan.md.bak
assert_has "a plan from before the rule is exempt" "PLAN_LINT_SECURITY=exempt (WF 16.70.0)" "$(lint PLN-003)"

echo "3. pre-launch spec-approval needs an Approved security verdict"
printf 'project_slug: "pl"\nprojectProfile:\n  tier: pre-launch\n' > levain.yml
write '| T1 | Unit | [security] AC1 x | x |' "$FULL" '' '- Result: Approved
- Security verdict: Blocked — no attempt limit on the code check'
git add -A; git commit -qm plans
LV_UNATTENDED=1 "$S/lv-gate-open.sh" PLN-001 spec-approval "Approve PLN-001?" --recommend "approve" >/dev/null 2>&1
eval "$("$S/lv-gate-status.sh" PLN-001 spec-approval 2>/dev/null)"
assert_eq "a Blocked security verdict is answered reject" "reject" "${GATE_DECISION:-}"
assert_eq "…and the plan stays draft" "draft" "$(wf() { awk -F'|' '$2 ~ /PLN-001/ { gsub(/ /, "", $4); print $4 }' plans/REGISTRY.md; }; wf)"
assert_has "…logged" "security-self-answer-refused	PLN-001" "$(cat .claude/orchestrator/events.log)"
# A markdown-bold label, as the template writes **Result:** (a client's LVI-079).
write '| T1 | Unit | [security] AC1 x | x |' "$FULL" '' '> **Result:** Approved
> **Security verdict:** Approved'
sed -i.bak 's/^- \*\*What:\*\* MapPost("\/reset") sends the link\./&  At most 5 a minute per address./' plans/PLN-001-reset/plan.md; rm -f plans/PLN-001-reset/plan.md.bak   # the fix loop amends the plan
git add -A; git commit -qm "bold"
LV_UNATTENDED=1 "$S/lv-gate-open.sh" PLN-001 spec-approval "Approve PLN-001, bold?" --recommend "approve" >/dev/null 2>&1
GATE_DECISION=""; eval "$("$S/lv-gate-status.sh" PLN-001 spec-approval 2>/dev/null)"
assert_eq "a bold '**Security verdict:** Approved' is self-answered approve" "approve" "${GATE_DECISION:-}"
assert_not "…not refused as ' Approved'" "not Approved ( Approved)" "$(cat .claude/orchestrator/events.log)"
write '| T1 | Unit | [security] AC1 x | x |' "$FULL" '' '- Result: Approved
- Security verdict: Approved'
sed -i.bak 's/^- \*\*What:\*\* MapPost("\/reset") sends the link\./&  Refusals are logged./' plans/PLN-001-reset/plan.md; rm -f plans/PLN-001-reset/plan.md.bak   # the fix loop amends the plan
git add -A; git commit -qm "round 3"
LV_UNATTENDED=1 "$S/lv-gate-open.sh" PLN-001 spec-approval "Approve PLN-001, round 3?" --recommend "approve" >/dev/null 2>&1
GATE_DECISION=""; eval "$("$S/lv-gate-status.sh" PLN-001 spec-approval 2>/dev/null)"
assert_eq "an Approved security verdict is self-answered approve" "approve" "${GATE_DECISION:-}"

echo "4. the security catalogue (a client's LVI-078)"
CAT="$S/lv-security-catalogue.sh"
ids=$("$CAT" --list | cut -f1 | paste -sd' ' -)
assert_eq "the catalogue lists its nine entries" "SEC-RATE SEC-ENUM SEC-REDIRECT SEC-CSRF SEC-HOST SEC-XACCT SEC-ROLE SEC-HEADERS SEC-PASSWORD" "$ids"
out=$("$CAT" --match PLN-001); rc=$?
assert_eq "a reset entry point matches" "0" "$rc"
assert_has "…attempt limits" "[security] SEC-RATE:" "$out"
assert_has "…enumeration" "[security] SEC-ENUM:" "$out"
assert_has "…the password policy" "[security] SEC-PASSWORD:" "$out"
assert_has "…as a Chrome-Assisted criterion with a [start:] token" "[start: anonymous] — [security] SEC-ENUM" "$out"
assert_has "…and its check as a comment" "<!-- check: lv-headless-http.sh" "$out"
case "$out" in *SEC-ROLE*) bad "…but not the admin entry" "$out" ;; *) ok "…but not the admin entry" ;; esac
# What --match prints passes the start-token lint (LVI-065).
{ printf '\n#### Chrome-Assisted\n'; printf '%s\n' "$out"; } > "$TEST_DIR/crit.md"
awk -v f="$TEST_DIR/crit.md" '/^#### Manual/ { while ((getline l < f) > 0) print l; print ""; } { print }' plans/PLN-001-reset/plan.md > plans/PLN-001-reset/plan.md.new && mv plans/PLN-001-reset/plan.md.new plans/PLN-001-reset/plan.md
lo=$("$S/lv-manual-lint.sh" PLN-001 2>&1 || true)
case "$lo" in *no-start*|*unknown-start*) bad "the proposed criteria pass lv-manual-lint's start tokens" "$lo" ;; *) ok "the proposed criteria pass lv-manual-lint's start tokens" ;; esac
out=$("$CAT" --match PLN-001); case "$out" in *SEC-RATE*) bad "an entry the plan already names is not proposed again" "$out" ;; *) ok "an entry the plan already names is not proposed again" ;; esac
"$CAT" --check SEC-RATE >/dev/null 2>&1; assert_eq "a check with no configured path is unresolved (exit 3)" "3" "$?"
printf 'project_slug: "pl"\nsecurity:\n  attemptLimit: 3\n  minPasswordLength: 10\n  paths:\n    signin: /Account/Login\n    register: /Account/Register\n' > levain.yml
assert_has "paths and the attempt limit fill the check" "lv-headless-http.sh http://x.test/Account/Login -X POST" "$("$CAT" --check SEC-RATE --base http://x.test)"
assert_has "…attemptLimit + 1 attempts" "--repeat 4 --expect-status 429,423" "$("$CAT" --check SEC-RATE --base http://x.test)"
pw=$("$CAT" --check SEC-PASSWORD --base http://x.test | sed -n 's/.*&Password=\([^&]*\)&.*/\1/p')
assert_eq "a short password is minPasswordLength - 1 characters" "9" "${#pw}"

echo "5. ## Success Signal is warned, never failed (a client's LVI-081)"
sed -i.bak 's/^| PLN-002 | label | draft | — | — | 2026-12-17 | 16.83.0 |/| PLN-002 | label | draft | — | — | 2026-12-17 | 16.87.0 |/' plans/REGISTRY.md; rm -f plans/REGISTRY.md.bak
printf '# Label\n\n> **Brief:** briefs/label.md\n\n## Goal\nRename the print button label.\n\n## Steps\n\n### Step 1: Label\n- **Files:** modify `src/App/print.html`\n' > plans/PLN-002-label/plan.md
out=$(lint PLN-002); rc=$?
assert_has "a brief's plan with no signal is warned" "LINT-WARN: plan comes from a brief and has no ## Success Signal" "$out"
assert_eq "…and still passes" "0" "$rc"
printf '# Label\n\n> **Brief:** briefs/label.md\n\n## Goal\nRename it.\n\n## Success Signal\n- clicks rise — check: auto true — after: 14d\n' > plans/PLN-002-label/plan.md
assert_not "a signal silences it" "LINT-WARN" "$(lint PLN-002)"
printf '# Label\n\n> **Bug:** BUG-004 — label\n\n## Goal\nRename it.\n' > plans/PLN-002-label/plan.md
assert_not "a bug-fix plan is not warned" "LINT-WARN" "$(lint PLN-002)"
printf '# Old\n\n> **Brief:** briefs/old.md\n\n## Goal\nx\n' > plans/PLN-003-old/plan.md
assert_not "an older plan is not warned (no retroactive edits)" "LINT-WARN" "$(lint PLN-003)"

echo
echo "plan-lint: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
