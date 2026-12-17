#!/usr/bin/env bash
# test-escalate.sh — lv-test's level 2: lv-test-escalate.sh prepare/collect
# and the CHROME_UNSETTLED list it takes from lv-manual-gate.sh (a client's
# LVI-062). The subagent itself is a stub: a canned reply file, the way the
# sweep tests stub claude.
#
# Usage: ./tests/test-escalate.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="${LV_TEST_SCRIPT_DIR:-$REPO_ROOT/scripts/v2.00}"
PASS=0; FAIL=0
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT

ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want [$2], got [$3]"; fi; }
has() { if grep -qE -- "$3" <<< "$2"; then ok "$1"; else bad "$1" "no /$3/ in: $2"; fi; }

cd "$T" || exit 1
git init -qb develop; git config user.email t@t; git config user.name t
mkdir -p plans/PLN-005-round .claude
cat > levain.yml <<'CFG'
test_account_note: "sign in at /dev/login as learner@example.test"
testEscalate:
  enabled: true
  model: opus
  maxCriteria: 2
  timeoutMinutes: 15
CFG
printf '# Plan Registry\n\n| ID | Slug | State | Priority | Branch | Updated | WF | Tags | Deps |\n|-|-|-|-|-|-|-|-|-|\n| PLN-005 | round | testing | — | — | 2026-12-17 | 16.70.0 | — | — |\n' > plans/REGISTRY.md
cat > plans/PLN-005-round/plan.md <<'P'
## Goal
Chapter rounds keep their answers.

## Verification Checklist

#### Chrome-Assisted
- [ ] /round — the first answer is shown
- [ ] /round — the answer survives browser Back
- [ ] /round — the draft survives a reload
- [ ] /round — the camera prompt appears on a phone
- [ ] /round — the stored draft is restored after editing localStorage
P
cat > plans/PLN-005-round/test-progress.md <<'TP'
| # | Criterion | Build | Result | Notes |
|-|-|-|-|-|
| 1 | /round — the first answer is shown | Dec 17 (abcdef0) | PASS | |
| 2 | /round — the answer survives browser Back | — | — | reason: unreached-state — headless/c2.json: ERROR no history-back verb |
| 4 | /round — the camera prompt appears on a phone | — | — | reason: needs-human — needs: device — a real phone camera |
TP
git add -A; git commit -qm init
echo "test-escalate.sh"

eval "$("$S/lv-manual-gate.sh" PLN-005)"
assert_eq "the gate lists what a model could still try" "2 3 5" "$CHROME_UNSETTLED"

mkdir -p plans/PLN-005-round/headless
printf '{\n  "criterion": 2,\n  "runner": "eval",\n  "build": "%s",\n  "verdict": "ERROR",\n  "output": "ERROR no history-back verb"\n}\n' "$(git rev-parse HEAD)" > plans/PLN-005-round/headless/c2.json
eval "$(FEATURE_PORT=5555 "$S/lv-test-escalate.sh" prepare PLN-005)"
assert_eq "prepare: level 2 runs" "true" "$ESCALATE"
assert_eq "on the configured model" "opus" "$ESCALATE_MODEL"
assert_eq "the first maxCriteria criteria" "2 3" "$ESCALATE_CRITERIA"
assert_eq "and the rest overflow" "5" "$ESCALATE_OVERFLOW"
brief=$(cat "$ESCALATE_BRIEF" 2>/dev/null)
has "the brief carries the port" "$brief" "localhost:5555"
has "the plan's goal" "$brief" "Chapter rounds keep their answers"
has "the sign-in recipe" "$brief" "learner@example.test"
has "each criterion's text" "$brief" "### 3\. /round — the draft survives a reload"
has "the first pass's saved line" "$brief" "ERROR no history-back verb"
has "and the output contract" "$brief" "SETTLED <N> PASS\|FAIL"
has "and the authority: no source edits" "$brief" "may NOT edit source"

# The stub subagent: settles 2 with a saved PASS, claims 3 without saving it.
printf '{\n  "criterion": 2,\n  "runner": "eval",\n  "build": "%s",\n  "verdict": "PASS",\n  "output": "PASS true"\n}\n' "$(git rev-parse HEAD)" > plans/PLN-005-round/headless/c2.json
printf 'Done.\nSETTLED 2 PASS headless/c2.json\nSETTLED 3 PASS headless/c3.json\n' > "$T/reply"
out=$("$S/lv-test-escalate.sh" collect PLN-005 "$T/reply")
has "a SETTLED the saved file backs stands" "$out" "^SETTLED 2 PASS headless/c2.json$"
has "a SETTLED with nothing saved is setup-failed" "$out" "^LEFT 3 setup-failed level 2 reported PASS but saved no headless/c3.json"
has "an overflow criterion is setup-failed" "$out" "^LEFT 5 setup-failed over testEscalate.maxCriteria"
printf 'SETTLED 2 FAIL headless/c2.json\nLEFT 3 unreached-state the fixture route 404s\n' > "$T/reply"
out=$("$S/lv-test-escalate.sh" collect PLN-005 "$T/reply")
has "a claim the file contradicts is refused" "$out" "^LEFT 2 setup-failed level 2 reported FAIL but headless/c2.json says PASS"
has "a typed LEFT passes through" "$out" "^LEFT 3 unreached-state the fixture route 404s$"
: > "$T/reply"
out=$("$S/lv-test-escalate.sh" collect PLN-005 "$T/reply")
has "no answer at all (timeout) is setup-failed" "$out" "^LEFT 2 setup-failed no answer from level 2"

# A client's LVI-064: lv-accept shows the typed reason, the saved check's last
# line and build, and the account — never the tester's prose.
printf '{\n  "criterion": 2,\n  "runner": "eval",\n  "account": "t-c2@x",\n  "build": "%s",\n  "verdict": "ERROR",\n  "output": "ERROR waitForURL timed out"\n}\n' "$(git rev-parse HEAD)" > plans/PLN-005-round/headless/c2.json
out=$("$S/lv-accept-why.sh" PLN-005 2 3)
has "a criterion with a saved check: reason, last line, build, account" "$out" \
  "^#2  reason: unreached-state  ·  last run: ERROR waitForURL timed out on $(git rev-parse --short=7 HEAD)  ·  account: t-c2@x$"
has "one with none says so, and invents nothing" "$out" "^#3  reason: unreached-state  ·  no headless attempt on record  ·  account: per the sign-in recipe$"
if grep -q "no history-back verb" <<< "$out"; then bad "the first pass's Notes prose is never shown"; else ok "the first pass's Notes prose is never shown"; fi

sed -i.bak 's/  enabled: true/  enabled: false/' levain.yml && rm -f levain.yml.bak
eval "$("$S/lv-test-escalate.sh" prepare PLN-005)"
assert_eq "enabled: false skips it" "false testEscalate.enabled is false" "$ESCALATE $ESCALATE_WHY"

echo ""
echo "test-escalate: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
