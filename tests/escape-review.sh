#!/usr/bin/env bash
# escape-review.sh — every bug that escaped a shipped plan teaches the pipeline
# which stage should have caught it (a client's LVI-082).
#
#   1. lv-escape.sh --candidates: bugs naming a plan in **Regresses:** and
#      with no escape.md.
#   2. --file: spec/verify/test file an lv-issue against that skill, catalogue
#      one against lv-test, none-foreseeable nothing; an open issue with the
#      same source and class covers it; escape.md is committed.
#   3. lv-quality.sh reports escapes by the stage that missed them.
#   4. The escape-review daemon role: a stub worker on the lv-escape-review
#      skill, alongside a fix that holds the bug's claim, never blocking it.
#
# Usage: ./tests/escape-review.sh   Exit 0 if all pass, 1 on any failure.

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
unset LV_UNATTENDED LV_ROLE LV_ARTIFACT LV_ESCAPE_TICK LV_SECURITY_TICK
export LV_HOUSEKEEP=0 LV_CLAUDE_PROJECTS="$TEST_DIR/projects"

C="$TEST_DIR/client"; git init -q -b develop "$C"; cd "$C" || exit 1
git config user.email t@t; git config user.name t
printf 'project_slug: "er"\norchestrator:\n  enabled: true\n' > levain.yml
mkdir -p plans/PLN-005-reset bugs/open bugs/closed; printf '.claude/\n' > .gitignore
{
  printf '# Plan Registry\n\n| ID | Slug | State | Priority | Branch | Updated | WF | Tags | Deps |\n|-|-|-|-|-|-|-|-|-|\n'
  printf '| PLN-005 | reset | complete | — | — | 2026-12-01 | 16.88.0 | — | — |\n'
  printf '\n<!-- Counter: 9 -->\n'
} > plans/REGISTRY.md
printf '# Reset\n\n## Goal\nReset links.\n' > plans/PLN-005-reset/plan.md
git add -A; git commit -qm init
newbug() { "$S/lv-bug-new.sh" "$@" 2>/dev/null | sed -n "s/^BUG_ID='\(.*\)'$/\1/p"; }
B1=$(newbug "reset link trusts Host" --regresses PLN-005 --severity High)
B2=$(newbug "reset link expires late" --regresses PLN-005)
B3=$(newbug "old defect" --regresses pre-existing)
B4=$(newbug "csrf on reset" --regresses PLN-005)
B5=$(newbug "upstream change" --regresses PLN-005)
dir() { ls -d bugs/*/"$1"-* | head -1; }
esc() {  # esc <bug> <missed-by> [why] [change]
  printf '# Escape review — %s\n\n**Bug:** %s — x\n**Plan:** PLN-005\n**Missed by:** %s\n**Why:** %s\n**Change that would have caught it:** %s\n' \
    "$1" "$1" "$2" "${3:-The diff changed link building and no review read it.}" "${4:-lv-verify checks every emailed link is built from configuration, not the request.}" > "$(dir "$1")/escape.md"
}

echo "1. --candidates"
out=$("$S/lv-escape.sh" --candidates)
assert_has "a bug regressing a plan is a candidate" "$B1" "$out"
if printf '%s' "$out" | grep -x "$B3" >/dev/null; then bad "pre-existing is not"; else ok "pre-existing is not"; fi

echo "1b. the review may write its file while the bug's fix holds the claim (a client's LVI-006)"
sleep 60 & holder=$!
"$S/lv-claim.sh" "$B1" --pid "$holder" >/dev/null 2>&1
may() { printf '{"tool_name":"Write","tool_input":{"file_path":"%s"}}' "$1" | "$S/lv-guard-write.sh" >/dev/null 2>&1; echo $?; }
assert_eq "the bug itself is guarded" 2 "$(may "$(dir "$B1")/bug.md")"
assert_eq "escape.md is not" 0 "$(may "$(dir "$B1")/escape.md")"
"$S/lv-unclaim.sh" "$B1" >/dev/null 2>&1; kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null

echo "2. --file"
esc "$B1" verify
out=$("$S/lv-escape.sh" --file "$B1"); rc=$?
assert_eq "exit 0" "0" "$rc"
assert_has "verify files an lv-issue" "ESCAPE_ACTION=filed" "$out"
wi=$(cat WORKFLOW-ISSUES.md 2>/dev/null)
assert_has "…against lv-verify" "— lv-verify —" "$wi"
assert_has "…with the change as expected behaviour" "lv-verify checks every emailed link is built from configuration" "$wi"
assert_has "…and the class in its context" "escape: verify; $B1 regresses PLN-005" "$wi"
assert_eq "escape.md is committed" "" "$(git status --porcelain "$(dir "$B1")/escape.md")"
assert_has "…by escape(BUG-NNN)" "escape($B1): missed by verify" "$(git log -1 --format=%s -- "$(dir "$B1")/escape.md")"
if printf '%s' "$("$S/lv-escape.sh" --candidates)" | grep -x "$B1" >/dev/null; then bad "a reviewed bug is no longer a candidate"; else ok "a reviewed bug is no longer a candidate"; fi
lvi=$(printf '%s\n' "$out" | sed -n 's/^ESCAPE_ACTION=filed //p')
esc "$B2" verify "Another miss." "lv-verify checks expiry."
out=$("$S/lv-escape.sh" --file "$B2")
assert_has "the same source and class open: covered, nothing filed" "ESCAPE_ACTION=covered $lvi" "$out"
assert_has "…written into escape.md" "**Covered by:** $lvi" "$(cat "$(dir "$B2")/escape.md")"
assert_eq "…still one issue" "1" "$(grep -c '^## LVI-' WORKFLOW-ISSUES.md)"
esc "$B4" catalogue "No entry covers CSRF on reset." "SEC-CSRF applies to every reset form."
out=$("$S/lv-escape.sh" --file "$B4")
assert_has "catalogue files against lv-test" "— lv-test —" "$(cat WORKFLOW-ISSUES.md)"
assert_has "…proposing a catalogue entry" "A security/test catalogue entry: SEC-CSRF applies to every reset form." "$(cat WORKFLOW-ISSUES.md)"
esc "$B5" none-foreseeable "An upstream API changed after ship." ""
out=$("$S/lv-escape.sh" --file "$B5")
assert_has "none-foreseeable files nothing" "ESCAPE_ACTION=none" "$out"
assert_eq "…still two issues" "2" "$(grep -c '^## LVI-' WORKFLOW-ISSUES.md)"
printf '# Escape review\n**Missed by:** whoever\n' > "$(dir "$B3")/escape.md"
"$S/lv-escape.sh" --file "$B3" >/dev/null 2>&1; rc=$?
assert_eq "a malformed escape.md is refused" "1" "$rc"
rm -f "$(dir "$B3")/escape.md"

echo "3. lv-quality.sh: escapes by stage"
sum=$("$S/lv-escape.sh" --summary)
assert_has "--summary counts by stage" "verify	2" "$sum"
q=$("$S/lv-quality.sh" --days 3650)
assert_has "lv-quality reports escapes by Missed by" "| Escapes by stage that missed them | catalogue 1 · none-foreseeable 1 · verify 2 |" "$q"

echo "4. the escape-review role"
B6=$(newbug "another escape" --regresses PLN-005)
git add -A >/dev/null 2>&1; git commit -qm bugs >/dev/null 2>&1
STUB_BIN="$TEST_DIR/bin"; mkdir -p "$STUB_BIN"
cat > "$STUB_BIN/claude" <<STUB
#!/usr/bin/env bash
{ echo "ARGS: \$*"; echo "ROLE=\$LV_ROLE ARTIFACT=\$LV_ARTIFACT"; } >> "$TEST_DIR/claude.log"
exit 0
STUB
chmod +x "$STUB_BIN/claude"; export PATH="$STUB_BIN:$PATH"
# The bug's fix is in flight: a live claim on it.
num=${B6#*-}; mkdir -p ".claude/orchestrator/claims/$num"
printf '%s\n%s\n%s\n' "$(date +%s)" "$$" "$B6" > ".claude/orchestrator/claims/$num/.wf-claim"
: > "$TEST_DIR/claude.log"
"$S/lv-orchestrate.sh" --sweep >/dev/null 2>&1; sleep 1
assert_eq "a one-off --sweep never starts one" "" "$(grep 'lv-escape-review' "$TEST_DIR/claude.log")"
LV_ESCAPE_TICK=1 "$S/lv-orchestrate.sh" --sweep >/dev/null 2>&1
for _ in $(seq 1 50); do grep -q 'lv-escape-review' "$TEST_DIR/claude.log" && ! ls .claude/orchestrator/logs/*-escape-review.pid >/dev/null 2>&1 && break; sleep 0.2; done
log=$(cat "$TEST_DIR/claude.log")
assert_has "the daemon dispatches the role for a bug with no escape.md" ".claude/skills/lv-escape-review/SKILL.md" "$log"
assert_has "…on sonnet by default" "--model sonnet" "$log"
assert_has "…as escape-review on the bug" "ROLE=escape-review ARTIFACT=$B6" "$log"
assert_has "…while the fix holds the bug's claim, untouched" "$$" "$(sed -n 2p ".claude/orchestrator/claims/$num/.wf-claim")"
assert_eq "concurrency 1" "1" "$(grep -c 'ROLE=escape-review' "$TEST_DIR/claude.log")"
assert_has "orchestrator.models.escapeReview is rendered by install.sh" "lv-escape-review) echo escapeReview" "$(grep -F 'lv-escape-review)' "$REPO_ROOT/install.sh")"

echo ""
echo "escape-review: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
