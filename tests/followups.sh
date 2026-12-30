#!/usr/bin/env bash
# followups.sh — "when this finishes, do that" (the coordinator's LVI-120):
# lv-followup.sh's events, its scripted steps, the one worker an instruction
# costs, and who may queue one. `claude` and the dispatcher are fakes; no
# watcher is started except where one is the subject.
#
# Usage: ./tests/followups.sh
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="${LV_TEST_SCRIPT_DIR:-$REPO_ROOT/scripts/v2.00}"
F="$S/lv-followup.sh"
PASS=0; FAIL=0
T=$(cd "$(mktemp -d)" && pwd -P); trap 'rm -rf "${T:?}"' EXIT
ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; echo "      $2"; FAIL=$((FAIL + 1)); }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want [$2], got [$3]"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1" "[$3] not in: $2" ;; esac; }
section() { echo ""; echo "── $1"; }

unset LV_UNATTENDED LV_DEPLOYMENTS LV_MACHINE_MAX_LOAD LV_ORDER_REGISTRY LV_COORD_DIR
export HOME="$T/home" XDG_CACHE_HOME="$T/cache" LV_OPERATOR_CONFIG="$T/operator.yml" LV_PACKS="$T/nopack"
export LV_FOLLOWUP_NO_WATCH=1 LV_FOLLOWUP_DIR="$T/state" LV_FOLLOWUP_EXEC="$T/exec" LV_FOLLOWUP_CLAUDE="$T/claude"
mkdir -p "$HOME" "$T/nopack" "$T/boss"; : > "$LV_OPERATOR_CONFIG"
printf 'role: coordinator\nproject_slug: boss\n' > "$T/boss/levain.yml"
printf '# Issues\n\n## LVI-007 — x — d\n\n**Status:** open\n\n## LVI-008 — y — d\n\n**Status:** resolved 2026-01-01 — v1\n' > "$T/boss/WORKFLOW-ISSUES.md"
for p in alpha beta; do
  mkdir -p "$T/$p/plans" "$T/$p/bugs/open" "$T/$p/bugs/triaged" "$T/$p/bugs/closed" "$T/$p/bugs/groups" "$T/$p/scripts"
  printf 'project_slug: %s\n' "$p" > "$T/$p/levain.yml"
done
LV_ORDER_REGISTRY=$(printf '%s\n' "$T/alpha" "$T/boss" "$T/beta"); export LV_ORDER_REGISTRY
cat > "$T/exec" <<EOF
#!/usr/bin/env bash
printf '%s unattended=%s\n' "\$*" "\${LV_UNATTENDED:-}" >> "$T/calls"
[ ! -f "$T/exec-fails" ] || { echo "refused by fixture"; exit 1; }
EOF
cat > "$T/claude" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$@" > "$T/prompt"; pwd > "$T/cwd"; echo "\${LV_UNATTENDED:-}" > "$T/unattended"
cat "$T/says"; exit "\$(cat "$T/rc" 2>/dev/null || echo 0)"
EOF
chmod +x "$T/exec" "$T/claude"
cd "$T/boss" && git init -q . || exit 1

registry() { local p="$1" r; shift
  { echo '| ID | Slug | State | Priority | Branch | Updated | WF | Tags | Deps |'; echo '|-|-|-|-|-|-|-|-|-|'
    # shellcheck disable=SC2086
    for r in "$@"; do set -- $r; echo "| $1 | x | $2 | — | — | d | 1 | t | — |"; done; } > "$T/$p/plans/REGISTRY.md"; }
bug() {   # <project> <stage> <BUG-n> [plan]
  mkdir -p "$T/$1/bugs/$2/$3-x"
  printf '# b\n\n> **Status:** Open\n> **ID:** %s\n> **Plan:** %s\n> **Group:** batch\n' "$3" "${4:-—}" > "$T/$1/bugs/$2/$3-x/bug.md"; }
st()  { sed -n 's/^status=//p' "$T/state/$1/item"; }
res() { cat "$T/state/$1/result" 2>/dev/null; }
settle() { local i; for ((i = 0; i < 100; i++)); do [ "$(st "$1")" = running ] || return 0; sleep 0.1; done; }
tick() { "$F" tick; }

section "a scripted step waits for its plan, then runs once"
registry alpha "PLN-001 active" "PLN-002 complete" "PLN-003 abandoned"
registry beta "PLN-009 ready"
out=$("$F" add "boost beta" --when done:alpha:PLN-001,PLN-002 --do "boost beta PLN-009")
has "it says what it waits for" "$out" "PLN-001 is active"
tick; eq "it waits" waiting "$(st 1)"
eq "nothing ran" "" "$(grep -c boost "$T/calls" 2>/dev/null | grep -v '^0$')"
eq "the board's summary counts it" "1 0 0 0" "$(cat "$T/state/summary")"
registry alpha "PLN-001 complete" "PLN-002 complete" "PLN-003 abandoned"
tick; settle 1
eq "it fired" "done" "$(st 1)"; has "with a result" "$(res 1)" "boosted beta PLN-009"
has "through the dispatcher, not as a worker" "$(cat "$T/calls")" "lv-order.sh --boost beta PLN-009 unattended="
has "and it is on the activity log" "$(cat "$T/calls")" "activity-log follow-up 1 (boost beta): done"
tick; tick; eq "only once" 1 "$(grep -c 'lv-order.sh --boost' "$T/calls")"
[ -f "$T/prompt" ] && bad "no model for a scripted step" "claude ran" || ok "no model for a scripted step"

section "events"
ev() { "$F" add "e" --when "$1" --do "boost beta PLN-009" 2>&1; }
has "an abandoned plan is refused at once" "$(ev done:alpha:PLN-003)" "can never happen"
has "so is a project nobody has" "$(ev done:gamma:PLN-1)" "not in the project registry"
has "a missing bug" "$(ev done:alpha:BUG-99)" "does not exist"
bug alpha open BUG-020; bug alpha triaged BUG-021 PLN-001; bug alpha closed BUG-022
has "a bug with no plan yet waits" "$(ev done:alpha:BUG-020)" "BUG-020 has no plan yet"
has "a bug whose plan is complete is done" "$(ev done:alpha:BUG-021,BUG-022)" "nothing left"
printf '# g\n\n> **Status:** Open\n\n## Members\n- BUG-020\n- BUG-021\n' > "$T/alpha/bugs/groups/batch.md"
has "a group waits for every member" "$(ev group:alpha:batch)" "BUG-020 has no plan yet"
has "an open issue waits" "$(ev issue:LVI-007)" "LVI-007 is open"
has "a resolved one does not" "$(ev issue:LVI-008)" "nothing left"
has "a time that is no time is refused" "$(ev at:tomorrow)" "is not a time"
has "a time to come waits" "$(ev at:2099-01-01T09:00)" "until 2099-01-01"
git -C "$T/alpha" init -q -b main . && git -C "$T/alpha" -c user.name=t -c user.email=t@t commit -q --allow-empty -m a
has "a deploy waits for main to move" "$(ev deploy:alpha)" "alpha has not deployed since"
n=$(find "$T/state" -name item | sed "s,/item,,; s,.*/,," | sort -n | tail -1)
git -C "$T/alpha" -c user.name=t -c user.email=t@t commit -q --allow-empty -m b
for i in 1 2 3 4 5 6 7 8; do tick; settle "$n"; sleep 0.1; [ "$(st "$n")" = "done" ] && break; done
eq "and fires when it has" "done" "$(st "$n")"
has "an unknown step is refused" "$("$F" add x --when at:2020-01-01T00:00 --do "deploy alpha" 2>&1)" "not a step"

fresh() { rm -rf "${T:?}/state"; rm -f "${T:?}/calls" "${T:?}/prompt" "${T:?}/rc" "${T:?}/exec-fails"; }

section "what waits for a person gives up its place"
fresh; mkdir -p "$T/alpha/.claude/orchestrator/gates"; g="$T/alpha/.claude/orchestrator/gates"
reg() { { echo '| ID | Slug | State | Priority | Branch | Updated | WF | Tags | Deps |'; echo '|-|-|-|-|-|-|-|-|-|'
  echo "| PLN-001 | x | $1 | — | — | d | 1 | t | — |"; echo "| PLN-002 | x | testing | — | — | d | 1 | t | — |"
  echo "| PLN-003 | x | ready | — | — | d | 1 | t | PLN-002 |"; } > "$T/alpha/plans/REGISTRY.md"; }
reg active; bug alpha triaged BUG-030 PLN-002; touch "$g/PLN-002.gate"
"$F" add next --when clear:alpha:PLN-001,BUG-030,PLN-003 --do "boost beta PLN-009" >/dev/null
"$F" add strict --when done:alpha:PLN-002 --do "boost beta PLN-010" >/dev/null
tick; has "a gate just opened may be answered by the daemon" "$(sed -n 's/^note=//p' "$T/state/1/item")" "PLN-002 is testing"
touch -t 202001010000 "$g/PLN-002.gate"; tick
eq "work that can still move keeps its place" waiting "$(st 1)"
eq "and only that is waited for" "PLN-001 is active" "$(sed -n 's/^note=//p' "$T/state/1/item")"
reg complete; tick; settle 1; eq "the rest goes ahead" "done" "$(st 1)"
has "saying what it passed" "$(res 1)" "PLN-002 waits for you, PLN-003 needs PLN-002 waits for you; boosted beta PLN-009"
eq "done still means done" waiting "$(st 2)"; rm -f "$g/PLN-002.gate"

section "what it waits for can no longer happen"
fresh; registry alpha "PLN-001 active"
"$F" add w --when done:alpha:PLN-001 --do "boost beta PLN-009" >/dev/null
registry alpha "PLN-001 abandoned"
tick; tick; eq "two looks could be a file caught mid-write" waiting "$(st 1)"
tick; eq "three ask a person" needs "$(st 1)"; has "naming why" "$(res 1)" "PLN-001 was abandoned"
"$F" run 1 >/dev/null; tick; settle 1; eq "run goes ahead anyway" "done" "$(st 1)"

section "an instruction costs one worker"
fresh; echo 'looked. FOLLOWUP_DONE is my line' > "$T/says"; echo 'FOLLOWUP_DONE alpha was fine' >> "$T/says"
"$F" add "ask" --when at:2020-01-01T00:00 --do "boost beta PLN-009" --tell "Find out why alpha is slow." >/dev/null
tick; settle 1
eq "done" "done" "$(st 1)"; eq "its line is the result" "alpha was fine" "$(res 1)"
has "it got the owner's words" "$(cat "$T/prompt")" "Find out why alpha is slow."
has "and what the steps did" "$(cat "$T/prompt")" "boosted beta PLN-009"
has "under the baseline" "$(cat "$T/state/1/settings.json")" "lv-guard-baseline.sh"
eq "as an unattended worker" 1 "$(cat "$T/unattended")"; eq "rooted at the coordinator" "$T/boss" "$(cat "$T/cwd")"
sleep 0.3; eq "its machine slot is given back" 0 "$(find "$XDG_CACHE_HOME" -type d -name 'slot-*' | grep -c .)"

section "it asks, and is answered"
fresh; echo 'FOLLOWUP_NEEDS Deploy alpha now?' > "$T/says"
"$F" add "ask" --when at:2020-01-01T00:00 --tell "Look at alpha." >/dev/null; tick; settle 1
eq "needs you" needs "$(st 1)"; eq "the question" "Deploy alpha now?" "$(res 1)"
eq "counted on the board" "0 0 1 0" "$(cat "$T/state/summary")"
tick; eq "it is not asked twice" needs "$(st 1)"
echo 'FOLLOWUP_DONE left alone' > "$T/says"; "$F" answer 1 "No, leave it." >/dev/null; tick; settle 1
eq "it ran again" "done" "$(st 1)"; has "with the answer" "$(cat "$T/prompt")" "No, leave it."

section "failures are shown, not retried"
fresh; echo 'mumble' > "$T/says"
"$F" add "a" --when at:2020-01-01T00:00 --tell "Look." >/dev/null; tick; settle 1
eq "no closing line is a failure" failed "$(st 1)"; rm -f "$T/prompt"; tick; tick
[ -f "$T/prompt" ] && bad "it is not retried" "it ran again" || ok "it is not retried"
echo 'You have hit your usage limit' > "$T/says"; echo 1 > "$T/rc"; "$F" run 1 >/dev/null; tick; settle 1
eq "a usage limit waits instead" waiting "$(st 1)"; tick; eq "and not at once" waiting "$(st 1)"
fresh; touch "$T/exec-fails"
"$F" add "b" --when at:2020-01-01T00:00 --do "boost beta PLN-009" --do "boost beta PLN-010" >/dev/null; tick; settle 1
eq "a failed step stops the rest" failed "$(st 1)"; eq "one step was tried" 1 "$(grep -c -- --boost "$T/calls")"
rm -f "$T/exec-fails"; "$F" run 1 >/dev/null; tick; settle 1; eq "run picks up from it" "done" "$(st 1)"
fresh; "$F" add "c" --when at:2020-01-01T00:00 --do "boost beta PLN-009" >/dev/null
sed -i.bak 's/^status=.*/status=running/' "$T/state/1/item"; printf 'started=1\npid=999999\n' >> "$T/state/1/item"
tick; eq "a run killed partway is a failure" failed "$(st 1)"

section "order"
fresh; echo 'FOLLOWUP_DONE ok' > "$T/says"
"$F" add one --when at:2020-01-01T00:00 --do "boost beta PLN-009" >/dev/null
"$F" add two --when after:1 --do "boost beta PLN-010" >/dev/null
"$F" add three --when at:2020-01-01T00:00 --do "boost beta PLN-011" >/dev/null
tick; eq "one at a time" waiting "$(st 3)"; settle 1
tick; settle 2; tick; settle 3
eq "a chain, in order" "PLN-009 PLN-010 PLN-011" "$(grep -oE 'boost beta PLN-[0-9]+' "$T/calls" | awk '{print $3}' | uniq | paste -sd ' ' -)"
"$F" add four --when at:2099-01-01T00:00 --do "boost beta PLN-009" >/dev/null; "$F" add five --when after:4 --do "boost beta PLN-009" >/dev/null
"$F" cancel 4 >/dev/null; tick; tick; tick; eq "cancelling one asks about what followed it" needs "$(st 5)"

section "holds and groups"
fresh
"$F" add seal --when at:2020-01-01T00:00 --do "seal alpha batch" >/dev/null; tick; settle 1
has "an open group is sealed by the overseer's own command" "$(cat "$T/calls")" "lv-bug-group.sh --project alpha seal batch"
"$F" add rel --when at:2020-01-01T00:00 --do "release-hold beta PLN-009" >/dev/null; tick; settle 2
eq "releasing what is not held is no error" "beta PLN-009 was not held" "$(res 2)"

section "a daemon"
fresh; mkdir -p "$T/beta/.claude/orchestrator"
cat > "$T/beta/scripts/lv-exec.sh" <<'EOF'
#!/usr/bin/env bash
case "$2" in --daemon) echo $$ > .claude/orchestrator/daemon.pid; exec sleep 30 ;;
             --stop) kill "$(cat .claude/orchestrator/daemon.pid)" ;; esac
EOF
chmod +x "$T/beta/scripts/lv-exec.sh"
"$F" add on --when at:2020-01-01T00:00 --do "start-daemon beta" >/dev/null; tick; settle 1
eq "started" "started beta's daemon" "$(res 1)"
kill -0 "$(cat "$T/beta/.claude/orchestrator/daemon.pid")" 2>/dev/null && ok "and it outlives the run" || bad "and it outlives the run" "gone"
"$F" add on --when at:2020-01-01T00:00 --do "start-daemon beta" --do "stop-daemon beta" >/dev/null; tick; settle 2
eq "one already on is left alone, then stopped" "beta's daemon was already on; stopped beta's daemon" "$(res 2)"

section "who may queue one"
fresh; "$F" add a --when at:2099-01-01T00:00 --do "boost beta PLN-009" >/dev/null
for c in "add b --when at:2020-01-01T00:00 --tell x" "run 1" "cancel 1" "edit 1 x" "tick"; do
  # shellcheck disable=SC2086
  LV_UNATTENDED=1 "$F" $c >/dev/null 2>&1; eq "a worker is refused: ${c%% *}" 3 "$?"
done
LV_UNATTENDED=1 "$F" list >/dev/null; eq "it may look" 0 "$?"
"$F" cancel 77 >/dev/null 2>&1; eq "an unknown number" 1 "$?"
"$F" add >/dev/null 2>&1; "$F" add x --when at:2099-01-01T00:00 --do "boost beta PLN-009" >/dev/null; eq "an error leaves no lock behind" 0 "$?"

section "the watcher"
fresh; unset LV_FOLLOWUP_NO_WATCH; export LV_FOLLOWUP_SECS=1; registry alpha "PLN-001 active"
"$F" add w --when done:alpha:PLN-001 --do "boost beta PLN-009" >/dev/null; sleep 0.7
p=$(cat "$T/state/watch.pid" 2>/dev/null); kill -0 "$p" 2>/dev/null && ok "add starts it" || bad "add starts it" "pid [$p]"
"$F" ensure; sleep 1.5; eq "there is only one, and it keeps its pid" "$p" "$(cat "$T/state/watch.pid")"
registry alpha "PLN-001 complete"
for ((i = 0; i < 80; i++)); do [ ! -f "$T/state/watch.pid" ] && break; sleep 0.1; done
eq "it fired with nobody looking" "done" "$(st 1)"
[ -f "$T/state/watch.pid" ] && bad "and it ends when nothing waits" "still on" || ok "and it ends when nothing waits"

echo ""; echo "followups: $PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]
