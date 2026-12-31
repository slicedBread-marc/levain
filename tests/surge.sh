#!/usr/bin/env bash
# surge.sh — the coordinator's LVI-080: a time-boxed surge doubles
# max_concurrent and selfAnswerMaxPerDay, lapses by itself, and starts on its
# own after a burst of filings.
#
#   1. lv-surge.sh: start, --show, never shortened, --for past 72h refused,
#      --off, a hand-edited file clamped to 72h, a lapsed surge is off.
#   2. The dispatcher: implement capped at 2 normally, 4 under a surge; the
#      cap drops back when the surge lapses. release/deploy stay singletons.
#   3. The self-answer cap: parks at 2 normally, at 4 under a surge.
#   4. Five filings from one batch within an hour start a 12h surge; four do
#      not, nor five from different sources.
#   5. /lv-tray shows the surge in its header and in --fields.
#
# Usage: ./tests/surge.sh
# Exit 0 if all pass, 1 on any failure.

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$REPO_ROOT/scripts/v2.00"
TEST_DIR=""
PASS=0
FAIL=0

cleanup() { [ -z "${KEEP:-}" ] && [ -n "$TEST_DIR" ] && [ -d "$TEST_DIR" ] && rm -rf "$TEST_DIR"; return 0; }
trap cleanup EXIT

ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want [$2], got [$3]"; fi; }
assert_has() { if printf '%s' "$3" | grep -F -- "$2" >/dev/null; then ok "$1"; else bad "$1" "no [$2] in: $(printf '%s' "$3" | head -c 400)"; fi; }
assert_not() { if printf '%s' "$3" | grep -F -- "$2" >/dev/null; then bad "$1" "unexpected [$2]"; else ok "$1"; fi; }

TEST_DIR=$(mktemp -d)
export XDG_CACHE_HOME="$TEST_DIR/xdg-cache"   # machine worker slots and the usage hold (LVI-106)
CLIENT="$TEST_DIR/client"
ORCH=".claude/orchestrator"
G="$ORCH/gates"

row() { printf '| %s | %s | %s | — | — | 2026-12-10 | 16.0.0 | — | — |\n' "$1" "$2" "$3"; }

new_client() {
  rm -rf "$CLIENT"
  git init -q -b develop "$CLIENT"
  cd "$CLIENT" || exit 1
  git config user.email t@t; git config user.name "Op Erator"
  cat > levain.yml <<'YML'
project_slug: "surge-test"
projectProfile:
  tier: pre-launch
  selfAnswerMaxPerDay: 2
orchestrator:
  enabled: true
  max_concurrent:
    spec: 1
    implement: 2
    verify: 2
    test: 1
  max_spawns_per_hour: 20
YML
  mkdir -p plans "$ORCH/gates" "$ORCH/logs" "$ORCH/attempts" bugs/open
  printf '.claude/orchestrator/\n' > .gitignore
  {
    printf '# Plan Registry\n\n| ID | Slug | State | Priority | Branch | Updated | WF | Tags | Deps |\n|-|-|-|-|-|-|-|-|-|\n'
    for n in 01 02 03 04 05; do row "PLN-0$n" "p$n" ready; done
    printf '\n<!-- Counter: 10 -->\n'
  } > plans/REGISTRY.md
  for n in 01 02 03 04 05; do
    mkdir -p "plans/PLN-0$n-p$n"
    printf '# p%s\n\n> **ID:** PLN-0%s\n> **schema_version:** 6\n\n## Review\n> **Result:** Approved\n' "$n" "$n" > "plans/PLN-0$n-p$n/plan.md"
  done
  git add -A; git commit -qm init
}

now=$(date +%s)
spawns() { "$S/lv-orchestrate.sh" --sweep --dry-run 2>/dev/null | grep -c 'would spawn: implement' | tr -d ' '; }

echo "surge.sh"
echo "========"

# ── 1. lv-surge.sh ─────────────────────────────────────────────────────────
echo ""
echo "1. lv-surge.sh starts, shows, ends and bounds a surge"
new_client
"$S/lv-surge.sh" --show >/dev/null 2>&1; assert_eq "no surge: --show exits 1" 1 "$?"
out=$("$S/lv-surge.sh" --by tester 2>&1); rc=$?
assert_eq "start: exit 0" 0 "$rc"
assert_has "…says until when" "surge on until" "$out"
eval "$("$S/lv-surge.sh" --show 2>/dev/null)"
assert_eq "--show: on" on "$SURGE"
assert_eq "…by whom" tester "$SURGE_BY"
d=$((SURGE_UNTIL - now))
assert_eq "…for 24h by default" true "$([ "$d" -gt 86000 ] && [ "$d" -le 86500 ] && echo true || echo false)"
assert_has "events.log has surge-start" "surge-start" "$(cat $ORCH/events.log)"
"$S/lv-surge.sh" --for 2h >/dev/null 2>&1
eval "$("$S/lv-surge.sh" --show 2>/dev/null)"
assert_eq "a shorter start never shortens it" true "$([ $((SURGE_UNTIL - now)) -gt 86000 ] && echo true || echo false)"
"$S/lv-surge.sh" --for 73h >/dev/null 2>&1; assert_eq "--for past 72h is refused (exit 2)" 2 "$?"
"$S/lv-surge.sh" --for soon >/dev/null 2>&1; assert_eq "--for that is no duration is refused (exit 2)" 2 "$?"
"$S/lv-surge.sh" --off >/dev/null 2>&1
"$S/lv-surge.sh" --show >/dev/null 2>&1; assert_eq "--off ends it" 1 "$?"
assert_has "events.log has surge-end" "surge-end" "$(cat $ORCH/events.log)"
printf '%s\t%s\thand\tedit\n' "$((now + 30 * 86400))" "$now" > "$ORCH/surge"
eval "$("$S/lv-surge.sh" --show 2>/dev/null)"
assert_eq "a hand-edited end is clamped to 72h" "$((now + 72 * 3600))" "$SURGE_UNTIL"
printf '%s\t%s\thand\tedit\n' "$((now - 10))" "$((now - 3600))" > "$ORCH/surge"
"$S/lv-surge.sh" --show >/dev/null 2>&1; assert_eq "a lapsed surge is off" 1 "$?"
rm -f "$ORCH/surge"

# ── 2. The dispatcher's caps ───────────────────────────────────────────────
echo ""
echo "2. The dispatcher doubles max_concurrent while it is in force"
assert_eq "no surge: implement capped at 2" 2 "$(spawns)"
"$S/lv-surge.sh" >/dev/null 2>&1
assert_eq "surge: implement capped at 4" 4 "$(spawns)"
assert_eq "…and it lapses by itself: 2 again a day later" 2 "$(LV_SURGE_NOW=$((now + 25 * 3600)) spawns)"
assert_eq "release and deploy stay singletons" "1 1" \
  "$(source "$S/lv-orch-lib.sh"; cfg_cap_release=1; cfg_cap_deploy=1
     eval "$(sed -n '/^max_concurrent() {/,/^}/p' "$S/lv-orchestrate.sh")"
     printf '%s %s' "$(max_concurrent release)" "$(max_concurrent deploy)")"
"$S/lv-surge.sh" --off >/dev/null 2>&1

# ── 3. The self-answer cap ─────────────────────────────────────────────────
echo ""
echo "3. selfAnswerMaxPerDay doubles, and still parks"
for i in 1 2; do
  LV_UNATTENDED=1 "$S/lv-gate-open.sh" PLN-001 needs-input "Question $i?" --recommend "answer $i" >/dev/null 2>&1
done
out=$(LV_UNATTENDED=1 "$S/lv-gate-open.sh" PLN-001 needs-input "Question 3?" --recommend "answer 3" 2>&1)
assert_has "no surge: the third today parks" "self-answered 2 times today" "$out"
"$S/lv-gate-close.sh" PLN-001 "ok" --only needs-input >/dev/null 2>&1
"$S/lv-surge.sh" >/dev/null 2>&1
for i in 4 5; do
  LV_UNATTENDED=1 "$S/lv-gate-open.sh" PLN-002 needs-input "Question $i?" --recommend "answer $i" >/dev/null 2>&1
done
out=$(LV_UNATTENDED=1 "$S/lv-gate-open.sh" PLN-002 needs-input "Question 6?" --recommend "answer 6" 2>&1)
assert_has "surge: the third is answered" "answered by its recommendation" "$out"
LV_UNATTENDED=1 "$S/lv-gate-open.sh" PLN-002 needs-input "Question 7?" --recommend "answer 7" >/dev/null 2>&1
out=$(LV_UNATTENDED=1 "$S/lv-gate-open.sh" PLN-002 needs-input "Question 8?" --recommend "answer 8" 2>&1)
assert_has "…and the fifth still parks: raised, never lifted" "self-answered 4 times today" "$out"
"$S/lv-gate-close.sh" PLN-002 "ok" --only needs-input >/dev/null 2>&1
"$S/lv-surge.sh" --off >/dev/null 2>&1

# ── 4. A burst of filings starts one ───────────────────────────────────────
echo ""
echo "4. Five filings from one batch within an hour start a 12h surge"
new_client
export LV_SURGE_LOAD5=0   # not this machine's own load (LVI-111)
file() { "$S/lv-bug-new.sh" "report $1" --source "$2" --description d --steps s --expected e --actual a >/dev/null 2>"$TEST_DIR/err"; }
for i in 1 2 3 4; do file "$i" "cross-project:coord"; done
"$S/lv-surge.sh" --show >/dev/null 2>&1; assert_eq "four filings: no surge" 1 "$?"
file 5 "cross-project:other"
"$S/lv-surge.sh" --show >/dev/null 2>&1; assert_eq "a fifth from another batch: no surge" 1 "$?"
file 6 "cross-project:coord"
eval "$("$S/lv-surge.sh" --show 2>/dev/null)"
assert_eq "the fifth from one batch: surge on" on "$SURGE"
assert_eq "…started by auto" auto "$SURGE_BY"
d=$((SURGE_UNTIL - $(date +%s)))
assert_eq "…for 12h" true "$([ "$d" -gt 43000 ] && [ "$d" -le 43300 ] && echo true || echo false)"
assert_has "…and the filer is told" "surge on until" "$(cat "$TEST_DIR/err")"
"$S/lv-surge.sh" --for 36h >/dev/null 2>&1
file 7 "cross-project:coord"
eval "$("$S/lv-surge.sh" --show 2>/dev/null)"
assert_eq "a filing never shortens a longer surge" true "$([ $((SURGE_UNTIL - $(date +%s))) -gt 120000 ] && echo true || echo false)"
assert_not "…nor says anything about it" "surge" "$(cat "$TEST_DIR/err")"
rm -f "$ORCH/surge"
printf '%s\tcross-project:old\n' $(( $(date +%s) - 7200 )) $(( $(date +%s) - 7100 )) $(( $(date +%s) - 7000 )) $(( $(date +%s) - 6900 )) >> "$ORCH/surge-filings"
file 8 "cross-project:old"
"$S/lv-surge.sh" --show >/dev/null 2>&1; assert_eq "filings older than an hour do not count" 1 "$?"
# Bugs filed into an Open group are held until it is sealed, so there is
# nothing for more workers to do (the coordinator's LVI-116).
rm -f "$ORCH/surge" "$ORCH/surge-filings"
"$S/lv-bug-group.sh" open calm "held for a test" >/dev/null 2>&1
for i in 1 2 3 4 5 6; do
  "$S/lv-bug-new.sh" "held $i" --group calm --source "cross-project:grp" --description d --steps s --expected e --actual a >/dev/null 2>"$TEST_DIR/err"
done
assert_eq "six bugs went into the group" 6 "$(grep -l 'calm' bugs/open/*/bug.md 2>/dev/null | wc -l | tr -d ' ')"
"$S/lv-surge.sh" --show >/dev/null 2>&1; assert_eq "…and start no surge while it is open" 1 "$?"
rm -f "$ORCH/surge" "$ORCH/surge-filings"
export LV_SURGE_LOAD5=9999
for i in 11 12 13 14 15; do file "$i" "cross-project:busy"; done
"$S/lv-surge.sh" --show >/dev/null 2>&1; assert_eq "no automatic surge on an overloaded machine (LVI-111)" 1 "$?"
assert_has "…and the filer is told why" "no automatic surge" "$(cat "$TEST_DIR/err")"
assert_has "…and the event log has it" "surge-skip" "$(cat "$ORCH/events.log")"
"$S/lv-surge.sh" >/dev/null 2>&1
"$S/lv-surge.sh" --show >/dev/null 2>&1; assert_eq "one started by hand still starts" 0 "$?"
"$S/lv-surge.sh" --off >/dev/null 2>&1
export LV_SURGE_LOAD5=0

# ── 5. /lv-tray ────────────────────────────────────────────────────────────
echo ""
echo "5. /lv-tray shows it"
assert_has "--fields: surge=- with none" "	surge=-	" "$("$S/lv-tray.sh" --fields 2>/dev/null)"
"$S/lv-surge.sh" >/dev/null 2>&1
eval "$("$S/lv-surge.sh" --show 2>/dev/null)"
assert_has "--fields: surge=<epoch>" "	surge=$SURGE_UNTIL	" "$("$S/lv-tray.sh" --fields 2>/dev/null)"
assert_has "the board's header says SURGE" "SURGE until" "$("$S/lv-tray.sh" 2>/dev/null)"

echo ""
echo "surge.sh: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
