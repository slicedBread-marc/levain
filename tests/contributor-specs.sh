#!/usr/bin/env bash
# contributor-specs.sh — the coordinator's LVI-084: work whose source is a
# contributor always holds spec-approval for the operator, even pre-launch, and
# never takes the express or trusted lane.
#
#   1. lv-bug-new.sh --contributor records the source twice (field + event),
#      refuses --lane, and ignores lane.default.
#   2. wf_contributor_source finds it from the bug, the plan of the same
#      number, a plan whose header names the bug, and a plan the bug's Plan:
#      names; either copy of the mark is enough.
#   3. Pre-launch, spec-approval with --recommend parks for the operator.
#   4. No unattended close passes; the operator's attended approve does.
#   5. lv-registry-update.sh refuses draft -> ready until then.
#   6. lv-lane.sh declares nothing on it and withdraws an inherited lane.
#   7. Work that is not a contributor's still self-answers (no regression).
#
# Usage: ./tests/contributor-specs.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$REPO_ROOT/scripts/v2.00"
TEST_DIR=$(mktemp -d)
PASS=0
FAIL=0
cleanup() { [ -z "${KEEP:-}" ] && rm -rf "$TEST_DIR"; return 0; }
trap cleanup EXIT

ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
assert_eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want [$2], got [$3]"; fi; }
assert_has() { if printf '%s' "$3" | grep -F -- "$2" >/dev/null; then ok "$1"; else bad "$1" "no [$2] in: $(printf '%s' "$3" | head -c 400)"; fi; }
assert_not() { if printf '%s' "$3" | grep -F -- "$2" >/dev/null; then bad "$1" "unexpected [$2]"; else ok "$1"; fi; }

export LV_PACKS="$TEST_DIR/nopack"
unset LV_UNATTENDED
G=".claude/orchestrator/gates"
EV=".claude/orchestrator/events.log"

plan() {   # plan <id> <slug> <state> [header line]
  mkdir -p "plans/$1-$2"
  cat > "plans/$1-$2/plan.md" <<P
# $2

> **ID:** $1
> **schema_version:** 6
${4:-}

## Goal
Show the label.

## Steps

### Step 1: Label
- **Files:** modify \`src/app.txt\`
- **What:** the label.
- **Acceptance:** it shows.

## Review
> **Result:** Approved
P
  printf '| %s | %s | %s | — | — | 2026-12-18 | 16.107.1 | — | — |\n' "$1" "$2" "$3" >> plans/REGISTRY.md.rows
}

new_client() {
  rm -rf "$TEST_DIR/client"; git init -q -b develop "$TEST_DIR/client"; cd "$TEST_DIR/client" || exit 1
  git config user.email t@t; git config user.name "Op Erator"
  printf 'project_slug: "contrib-test"\nprojectProfile:\n  tier: pre-launch\nlane:\n  default: trusted\n  set_by: "Op Erator"\n  set_on: 2026-12-01\n' > levain.yml
  mkdir -p plans .claude/orchestrator src bugs/open
  printf 'x\n' > src/app.txt
  printf '.claude/orchestrator/\n' > .gitignore
  : > plans/REGISTRY.md.rows
  plan PLN-001 alpha draft
  {
    printf '# Plan Registry\n\n| ID | Slug | State | Priority | Branch | Updated | WF | Tags | Deps |\n|-|-|-|-|-|-|-|-|-|\n'
    cat plans/REGISTRY.md.rows
    printf '\n<!-- Counter: 1 -->\n'
  } > plans/REGISTRY.md
  rm plans/REGISTRY.md.rows
  git add -A; git commit -qm init
}
row() {   # row <id> <slug> — add a draft row for a plan written after init
  sed -i.bak "s/^| PLN-001 | alpha | draft |.*/&\n| $1 | $2 | draft | — | — | 2026-12-18 | 16.107.1 | — | — |/" plans/REGISTRY.md && rm -f plans/REGISTRY.md.bak
  cat plans/REGISTRY.md.rows >/dev/null 2>&1; rm -f plans/REGISTRY.md.rows
  git add -A; git commit -qm "plan $1"
}
src() { bash -c '. "$1/lv-orch-lib.sh"; wf_contributor_source "$2"' _ "$S" "$1"; }

echo "contributor-specs.sh"
echo "===================="

# ── 1. Filing ──────────────────────────────────────────────────────────────
echo ""
echo "1. lv-bug-new.sh --contributor"
new_client
out=$("$S/lv-bug-new.sh" "Stickers on the room" --kind request --contributor "acme/inbox#3" 2>&1); rc=$?
assert_eq "files" 0 "$rc"
bug=$(ls bugs/open/*/bug.md | head -1)
assert_has "the field" "> **Contributor:** acme/inbox#3" "$(cat "$bug")"
assert_has "the event" "contributor-source	BUG-002	acme/inbox#3" "$(cat $EV)"
assert_not "lane.default is not applied to it" "**Lane:**" "$(cat "$bug")"
out=$("$S/lv-bug-new.sh" "Another" --contributor "acme/inbox#4" --lane express 2>&1); rc=$?
assert_eq "--lane express with --contributor is refused" 1 "$rc"
assert_has "…before a number is allocated" "Nothing was filed" "$out"
out=$("$S/lv-bug-new.sh" "Spaced" --contributor "two words" 2>&1); rc=$?
assert_eq "a source that is not one token is refused" 1 "$rc"
"$S/lv-bug-new.sh" "Operator's own" >/dev/null 2>&1
assert_has "the operator's own filing still takes lane.default" "**Lane:** express, trusted" "$(cat bugs/open/BUG-003-*/bug.md)"

# ── 2. Finding the source ──────────────────────────────────────────────────
echo ""
echo "2. wf_contributor_source"
assert_eq "the bug" "acme/inbox#3" "$(src BUG-002)"
plan PLN-002 stickers draft "> **Bug:** BUG-002"; row PLN-002 stickers
assert_eq "the plan of the same number" "acme/inbox#3" "$(src PLN-002)"
plan PLN-004 folded draft "> **Bug:** BUG-002"; row PLN-004 folded
assert_eq "a plan whose header names the bug" "acme/inbox#3" "$(src PLN-004)"
sed -i.bak 's/^> \*\*Plan:\*\*.*/> **Plan:** PLN-001-alpha/' "$bug" && rm -f "$bug.bak"; git commit -qam "link"
assert_eq "a plan the bug's Plan: names" "acme/inbox#3" "$(src PLN-001)"
sed -i.bak '/Contributor:/d' "$bug" && rm -f "$bug.bak"; git commit -qam "field edited out"
assert_eq "the field edited out: the event still marks it" "acme/inbox#3" "$(src BUG-002)"
mv $EV $EV.away
git checkout -q HEAD~1 -- "$bug"
assert_eq "no events.log: the field still marks it" "acme/inbox#3" "$(src BUG-002)"
mv $EV.away $EV; git checkout -q HEAD -- "$bug"
src BUG-003 >/dev/null; assert_eq "the operator's bug is not a contributor's" 1 "$?"

# ── 3–5. The gate and the transition ───────────────────────────────────────
echo ""
echo "3. pre-launch spec-approval with --recommend parks for the operator"
out=$(LV_UNATTENDED=1 "$S/lv-gate-open.sh" PLN-002 spec-approval "Approve PLN-002?" --recommend "approve" 2>&1); rc=$?
assert_eq "exit 0" 0 "$rc"
assert_has "the gate stays open" "GATE_NAME='spec-approval'" "$(cat $G/PLN-002.gate 2>/dev/null)"
assert_has "…held for the operator, saying why" "contributor-sourced work (acme/inbox#3)" "$(cat $G/PLN-002.gate 2>/dev/null)"
assert_has "…with the recommendation kept" "GATE_RECOMMENDED='approve'" "$(cat $G/PLN-002.gate 2>/dev/null)"

echo ""
echo "4. no unattended close passes"
for b in pre-launch verdict "human:$(git rev-parse HEAD)"; do
  out=$(LV_UNATTENDED=1 "$S/lv-gate-close.sh" PLN-002 "approved" --only spec-approval --basis "$b" --decision approve 2>&1); rc=$?
  assert_eq "--basis ${b%%:*} is refused" 4 "$rc"
done
assert_has "…and says whose answer it is" "the operator answers its spec-approval" "$out"
assert_has "the gate is still open" "spec-approval" "$(cat $G/PLN-002.gate 2>/dev/null)"

echo ""
echo "5. draft -> ready waits for the operator's approve"
out=$(LV_UNATTENDED=1 "$S/lv-registry-update.sh" PLN-002 draft ready 2>&1); rc=$?
assert_eq "refused while its gate is open" 1 "$rc"
out=$(LV_UNATTENDED=1 "$S/lv-registry-update.sh" PLN-004 draft ready 2>&1); rc=$?
assert_eq "refused with no gate at all" 1 "$rc"
assert_has "…naming the reason" "contributor-sourced (acme/inbox#3)" "$out"
out=$(LV_UNATTENDED=1 LV_ALLOW_UNGATED=1 "$S/lv-registry-update.sh" PLN-002 draft ready 2>&1); rc=$?
assert_eq "LV_ALLOW_UNGATED does not get a worker past it" 1 "$rc"
"$S/lv-gate-close.sh" PLN-002 "approved — read the plan" --only spec-approval --decision approve >/dev/null 2>&1
out=$(LV_UNATTENDED=1 "$S/lv-registry-update.sh" PLN-002 draft ready 2>&1); rc=$?
assert_eq "after the operator's attended approve, it goes ready" 0 "$rc"
"$S/lv-gate-close.sh" PLN-004 "approved" --gate spec-approval --basis pre-launch --decision approve >/dev/null 2>&1 || true
out=$(LV_UNATTENDED=1 "$S/lv-registry-update.sh" PLN-004 draft ready 2>&1); rc=$?
assert_eq "an approve recorded on a pre-launch basis is not the operator's" 1 "$rc"

# ── 6. Lanes ───────────────────────────────────────────────────────────────
echo ""
echo "6. no lane"
out=$("$S/lv-lane.sh" declare BUG-002 2>&1); rc=$?
assert_eq "declaring a lane on it is refused" 1 "$rc"
assert_has "…saying why" "never takes the express or trusted lane" "$out"
plan PLN-005 mixed draft "> **Bug:** BUG-003
> **Brief:** BUG-002"; row PLN-005 mixed
st=$("$S/lv-lane.sh" status PLN-005 2>/dev/null)
assert_has "an inherited lane is withdrawn from a plan with a contributor source" "LANE='normal'" "$st"
assert_has "…saying why" "never takes the express or trusted lane (LVI-084)" "$st"
st=$("$S/lv-lane.sh" status PLN-001 2>/dev/null)
assert_not "…the same as a plan a contributor's bug was consumed into" "LANE='express'" "$st"

# ── 7. Everyone else ───────────────────────────────────────────────────────
echo ""
echo "7. work that is not a contributor's still self-answers"
plan PLN-006 own draft "> **Bug:** BUG-003"; row PLN-006 own
out=$(LV_UNATTENDED=1 "$S/lv-gate-open.sh" PLN-006 spec-approval "Approve PLN-006?" --recommend "approve" 2>&1)
assert_has "answered by its recommendation" "answered by its recommendation (pre-launch)" "$out"
out=$(LV_UNATTENDED=1 "$S/lv-registry-update.sh" PLN-006 draft ready 2>&1); rc=$?
assert_eq "…and goes ready" 0 "$rc"

echo ""
echo "Passed: $PASS  Failed: $FAIL"
[ "$FAIL" -eq 0 ]
