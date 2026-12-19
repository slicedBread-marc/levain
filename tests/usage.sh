#!/usr/bin/env bash
# usage.sh — what a worker costs, and whether a plan's Goal was met (a client's LVI-081).
#
#   1. lv-usage.sh over a fixture transcript: per-model sums, one count per
#      message id, subagent transcripts, 1h cache writes, price overrides;
#      a missing transcript is `unknown` and exits 0.
#   2. lv-spawn.sh starts the worker with --session-id, keeps the uuid in
#      logs/<num>-<role>.session, and writes a usage event after it exits.
#   3. lv-quality.sh sums usage per plan, stage and model; --summary has MTD.
#   4. lv-outcome-check.sh: an auto signal met and not met (Low bug), an eyes
#      signal onto the post-ship checklist, nothing before it is due, once only.
#
# Usage: ./tests/usage.sh   Exit 0 if all pass, 1 on any failure.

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
assert_not() { if printf '%s' "$3" | grep -F -- "$2" >/dev/null; then bad "$1" "unexpected [$2]"; else ok "$1"; fi; }
unset LV_UNATTENDED LV_ROLE LV_ARTIFACT

C="$TEST_DIR/client"; git init -q -b develop "$C"; cd "$C" || exit 1
C=$(pwd -P)
git config user.email t@t; git config user.name t
printf 'project_slug: "us"\norchestrator:\n  enabled: true\n' > levain.yml
mkdir -p plans/PLN-001-a bugs/open; printf '.claude/\n' > .gitignore
{
  printf '# Plan Registry\n\n| ID | Slug | State | Priority | Branch | Updated | WF | Tags | Deps |\n|-|-|-|-|-|-|-|-|-|\n'
  printf '| PLN-001 | a | complete | — | — | 2026-12-01 | 16.87.0 | — | — |\n'
  printf '| PLN-002 | b | ready | — | — | 2026-12-01 | 16.87.0 | — | — |\n'
  printf '\n<!-- Counter: 9 -->\n'
} > plans/REGISTRY.md
mkdir -p plans/PLN-002-b; printf '# b\n' > plans/PLN-002-b/plan.md
git add -A; git commit -qm init
EV=.claude/orchestrator/events.log
export LV_CLAUDE_PROJECTS="$TEST_DIR/projects"
ENC=$(printf '%s' "$C" | sed 's/[^A-Za-z0-9-]/-/g')
P="$LV_CLAUDE_PROJECTS/$ENC"; mkdir -p "$P"

echo "1. lv-usage.sh over a fixture transcript"
U=11111111-2222-3333-4444-555555555555
msg() {  # msg <id> <model> <in> <out> <cw> <cr> [h1]
  printf '{"type":"assistant","message":{"id":"%s","model":"%s","usage":{"input_tokens":%s,"output_tokens":%s,"cache_creation_input_tokens":%s,"cache_read_input_tokens":%s,"cache_creation":{"ephemeral_1h_input_tokens":%s,"ephemeral_5m_input_tokens":0}}}}\n' "$1" "$2" "$3" "$4" "$5" "$6" "${7:-0}"
}
{
  printf '{"type":"user","message":{"role":"user","content":"hi"}}\n'
  msg m1 claude-sonnet-5-5 1000000 100000 0 0
  msg m1 claude-sonnet-5-5 1000000 100000 0 0          # the same message, streamed twice
  msg m2 claude-sonnet-5-5 0 0 1000000 1000000
  printf 'not json\n'
} > "$P/$U.jsonl"
mkdir -p "$P/$U/subagents"
msg s1 claude-haiku-5-5 1000000 1000000 0 0 > "$P/$U/subagents/agent-1.jsonl"
out=$("$S/lv-usage.sh" "$U" "$C" --id PLN-001 --role implement --model sonnet --print); rc=$?
assert_eq "exits 0" "0" "$rc"
# sonnet-5-5: 1M in × 2 + 0.1M out × 10 + 1M cw × 2.5 + 1M cr × 0.10 = 2 + 1 + 2.5 + 0.1
assert_has "one count per message id, priced from the table" "usage PLN-001 implement claude-sonnet-5-5 in=1000000 out=100000 cw=1000000 cr=1000000 usd=5.60" "$out"
assert_has "subagent transcripts are summed under their own model" "claude-haiku-5-5 in=1000000 out=1000000 cw=0 cr=0 usd=0.60" "$out"
assert_has "…and written as usage events" "usage	PLN-001	implement claude-sonnet-5-5 in=1000000" "$(cat "$EV")"
msg m3 claude-sonnet-5-5 1000000 0 0 0 >> "$P/$U.jsonl"
assert_has "a resumed session is charged only for what it added" "claude-sonnet-5-5 in=1000000 out=0 cw=0 cr=0 usd=2.00" "$("$S/lv-usage.sh" "$U" "$C" --print)"
U2=22222222-2222-3333-4444-555555555555; U3=33333333-2222-3333-4444-555555555555
msg h1 claude-opus-5-5 0 0 1000000 0 1000000 > "$P/$U2.jsonl"; cp "$P/$U2.jsonl" "$P/$U3.jsonl"
assert_has "a 1h cache write is priced at twice the input price" "usd=8.00" "$("$S/lv-usage.sh" "$U2" "$C" --print)"
printf 'project_slug: "us"\norchestrator:\n  enabled: true\n  prices:\n    opus: "1 1 1 1"\n' > levain.yml
assert_has "orchestrator.prices.<family> overrides the table (1h write = 2 × input)" "usd=2.00" "$("$S/lv-usage.sh" "$U3" "$C" --print)"
printf 'project_slug: "us"\norchestrator:\n  enabled: true\n' > levain.yml
out=$("$S/lv-usage.sh" 99999999-0000-0000-0000-000000000000 "$C" --id PLN-002 --role test --model haiku --print); rc=$?
assert_eq "a missing transcript never fails…" "0" "$rc"
assert_has "…and says unknown" "usage PLN-002 test haiku unknown" "$out"

echo "2. lv-spawn.sh runs the worker under a session id"
STUB_BIN="$TEST_DIR/bin"; mkdir -p "$STUB_BIN"
cat > "$STUB_BIN/claude" <<STUB
#!/usr/bin/env bash
echo "ARGS: \$*" >> "$TEST_DIR/claude.log"
sid=""; while [ \$# -gt 0 ]; do [ "\$1" = --session-id ] && sid="\$2"; shift; done
[ -n "\$sid" ] && printf '{"type":"assistant","message":{"id":"w1","model":"claude-haiku-5-5","usage":{"input_tokens":1000000,"output_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}\n' > "$P/\$sid.jsonl"
exit 0
STUB
chmod +x "$STUB_BIN/claude"
PATH="$STUB_BIN:$PATH" LV_TEST_SESSION_ID=aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee "$S/lv-spawn.sh" implement PLN-002-b --foreground >/dev/null 2>&1
assert_has "claude -p gets --session-id <uuid>" "--session-id aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee" "$(cat "$TEST_DIR/claude.log")"
assert_has "the uuid is kept beside the pidfile" "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee	sonnet	PLN-002-b" "$(cat .claude/orchestrator/logs/002-implement.session 2>/dev/null)"
assert_has "the exit writes the worker's usage event" "usage	PLN-002	implement claude-haiku-5-5 in=1000000 out=0 cw=0 cr=0 usd=0.10" "$(cat "$EV")"
: > "$TEST_DIR/claude.log"
PATH="$STUB_BIN:$PATH" "$S/lv-spawn.sh" implement PLN-002-b --foreground >/dev/null 2>&1
assert_eq "without the test override the uuid is fresh" "1" "$(grep -cE -- '--session-id [0-9a-f]{8}-[0-9a-f]{4}-' "$TEST_DIR/claude.log")"

echo "3. lv-quality.sh: cost per plan, stage and model"
T=$'\t'; NOW=$(date -u +%Y-%m)
cat > "$EV" <<EOF
${NOW}-01T01:00:00Z${T}transition${T}PLN-001${T}ready→active human:x
${NOW}-01T02:00:00Z${T}usage${T}PLN-001${T}implement claude-sonnet-5-5 in=1 out=1 cw=0 cr=0 usd=1.50
${NOW}-01T03:00:00Z${T}usage${T}PLN-001${T}verify claude-sonnet-5-5 in=1 out=1 cw=0 cr=0 usd=0.50
${NOW}-01T04:00:00Z${T}usage${T}BUG-003${T}spec claude-opus-5-5 in=1 out=1 cw=0 cr=0 usd=2.00
${NOW}-01T05:00:00Z${T}usage${T}PLN-002${T}test haiku unknown
EOF
out=$(LV_QUALITY_NOW="${NOW}-02T00:00:00Z" "$S/lv-quality.sh" --days 30)
assert_has "per plan" "| PLN-001 | \$2.00 est. |" "$out"
assert_has "per stage" "| implement | \$1.50 est. |" "$out"
assert_has "per model" "| claude-opus-5-5 | \$2.00 est. |" "$out"
assert_has "the total says spawned workers only, and counts the unknown run" "| Workers cost (spawned workers only) | \$4.00 est. + 1 run(s) with no transcript |" "$out"
assert_has "interactive sessions are said not to count" "interactive sessions are not counted" "$out"
assert_has "--summary adds month-to-date est. spend" "est. spend MTD \$4.00" "$(LV_QUALITY_NOW="${NOW}-02T00:00:00Z" "$S/lv-quality.sh" --summary)"

echo "4. lv-outcome-check.sh"
cat > plans/PLN-001-a/plan.md <<'EOF'
# a

## Goal
Something.

## Success Signal
- the health page answers — check: auto true — after: 3d
- signups double — check: auto false — after: 3d
- the page reads well on an iPad — check: eyes — after: 7d

## Steps
1. x
EOF
printf '# Findings\n' > plans/PLN-001-a/findings.md
git add -A; git commit -qm plan
export LV_OUTCOME_STAGE=main
out=$(LV_OUTCOME_TODAY=2026-12-01 "$S/lv-outcome-check.sh")
assert_has "first sight on main: nothing due yet, eyes listed" "0 checked (0 met, 0 not met), 1 eyes signal(s) listed" "$out"
assert_has "…on the post-ship checklist with its due date" "- [ ] Success signal (due 2026-12-08): the page reads well on an iPad" "$(cat plans/PLN-001-a/plan.md)"
assert_has "…and lv-end-state.sh lists it" "Success signal (due 2026-12-08)" "$("$S/lv-end-state.sh")"
assert_has "the deploy date is the first day it is seen on main" "2026-12-01" "$(cat .claude/orchestrator/state/outcomes/PLN-001.deployed)"
out=$(LV_OUTCOME_TODAY=2026-12-03 "$S/lv-outcome-check.sh")
assert_has "before after: Nd nothing runs" "0 checked" "$out"
out=$(LV_OUTCOME_TODAY=2026-12-04 "$S/lv-outcome-check.sh")
assert_has "on the due day both auto checks run" "2 checked (1 met, 1 not met)" "$out"
f=$(cat plans/PLN-001-a/findings.md)
assert_has "## Outcome is appended to findings.md" "## Outcome — 2026-12-04" "$f"
assert_has "…met, with evidence" "- met: the health page answers — \`true\` exit 0" "$f"
assert_has "…not met, with evidence" "- not met: signups double — \`false\` exit 1" "$f"
assert_eq "…committed on develop" "0" "$(git status --porcelain plans/PLN-001-a/findings.md | grep -c . || true)"
assert_eq "not met files one Low bug" "1" "$(grep -rl '^# outcome: PLN-001 signal not met' bugs/open | wc -l | tr -d ' ')"
assert_has "…from agent:outcome-check" "agent:outcome-check" "$(cat bugs/open/*/bug.md)"
assert_eq "the plan is never reopened" "complete" "$(grep '^| PLN-001 ' plans/REGISTRY.md | awk -F'|' '{gsub(/ /,"",$4); print $4}')"
out=$(LV_OUTCOME_TODAY=2026-12-05 "$S/lv-outcome-check.sh")
assert_has "each signal is acted on once" "0 checked (0 met, 0 not met), 0 eyes" "$out"
assert_has "lv-quality.sh reports the signal-met rate" "| Success signals met (\`## Outcome\`) | 50% (1/2) |" "$(LV_QUALITY_NOW=2026-12-10T00:00:00Z "$S/lv-quality.sh" --days 30)"
assert_has "the daily tick runs it" "lv-outcome-check.sh" "$(grep 'step outcomes' "$S/lv-housekeep.sh")"
unset LV_OUTCOME_STAGE
assert_has "the template carries ## Success Signal after ## Goal" "## Success Signal" "$(awk '/^## Goal/{g=1} g && /^## Success Signal/{print; exit}' "$REPO_ROOT/templates/plans/TEMPLATE.md")"

echo ""
echo "usage: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
