#!/usr/bin/env bash
# dispatch.sh — the watch-only dispatcher (the coordinator's LVI-118, step 1):
# whose turn it says it is, what its report makes of what really started, and
# that neither it nor the dry run under it changes anything.
#
# Usage: ./tests/dispatch.sh
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="${LV_TEST_SCRIPT_DIR:-$REPO_ROOT/scripts/v2.00}"
F="$S/lv-dispatch.sh"
PASS=0; FAIL=0
T=$(cd "$(mktemp -d)" && pwd -P); trap 'rm -rf "${T:?}"' EXIT
ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; echo "      $2"; FAIL=$((FAIL + 1)); }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want [$2], got [$3]"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1" "[$3] not in: $2" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1" "[$3] in: $2" ;; *) ok "$1" ;; esac; }
section() { echo ""; echo "── $1"; }

unset LV_UNATTENDED LV_DEPLOYMENTS LV_MACHINE_MAX_LOAD LV_ORDER_REGISTRY LV_COORD_DIR LV_ORDER_DIR
export HOME="$T/home" XDG_CACHE_HOME="$T/cache" LV_OPERATOR_CONFIG="$T/cfg/operator.yml" LV_PACKS="$T/nopack"
export LV_DISPATCH_NO_WATCH=1 LV_DISPATCH_DIR="$T/trial" LV_DISPATCH_SECS=60
mkdir -p "$HOME" "$T/cfg" "$T/nopack" "$T/boss"; : > "$LV_OPERATOR_CONFIG"
printf 'role: coordinator\n' > "$T/boss/levain.yml"; git -C "$T/boss" init -q; cd "$T/boss" || exit 1
for p in alpha beta gamma; do
  mkdir -p "$T/$p/scripts" "$T/$p/plans" "$T/$p/.claude/orchestrator"; printf 'project_slug: %s\n' "$p" > "$T/$p/levain.yml"
  cat > "$T/$p/scripts/lv-exec.sh" <<'X'
#!/usr/bin/env bash
echo "$*" >> asked
[ ! -f hang ] || { sleep 30 & echo $! > hung; wait; }
[ ! -f broken ] || exit 1
cat would 2>/dev/null; echo "sweep: n worker(s) would be dispatched"
X
  chmod +x "$T/$p/scripts/lv-exec.sh"; echo $$ > "$T/$p/.claude/orchestrator/daemon.pid"; : > "$T/$p/.claude/orchestrator/events.log"
done
LV_ORDER_REGISTRY=$(printf '%s\n' "$T/alpha" "$T/boss" "$T/beta" "$T/gamma"); export LV_ORDER_REGISTRY
order() { { echo '# source=operator'; printf '%s\n' "$@" | awk '{ print $1 "\t" $1 }'; } > "$T/cfg/project-order"; }
would() { local p="$1"; shift; printf '  would spawn: %s\n' "$@" > "$T/$p/would"; }
once() { "$F" once 2>&1; }

section "whose turn it is"
would beta "spec BUG-020-a-slug" "implement PLN-002-x"; would alpha "verify PLN-001-x"
has "no order: the registry's" "$(once)" "would start alpha verify PLN-001"
order beta alpha gamma; rm -f "$T"/*/asked
out=$(once); has "the owner's first project, and its first job, by number" "$out" "would start beta spec BUG-020"
has "it says the order it used" "$out" "on, in order: beta,alpha,gamma"
[ ! -f "$T/alpha/asked" ] && ok "and nobody below it is asked" || bad "and nobody below it is asked" "alpha was"
eq "the only thing it runs is a dry-run sweep" "lv-orchestrate.sh --sweep --dry-run" "$(sort -u "$T/beta/asked")"
: > "$T/beta/would"; has "a first project with nothing ready gives up its turn" "$(once)" "would start alpha verify"
printf '  would SKIP: spec BUG-1 (rc=2)\n      a reason\n' > "$T/beta/would"; has "a refused job is not a pick" "$(once)" "would start alpha"
printf '  would resume test for PLN-009-z: Suite /x/y.log finished: pass\n' > "$T/beta/would"; has "a parked worker's return is" "$(once)" "would start beta test PLN-009"
would beta "release RELEASE"; has "a release, which has no number" "$(once)" "would start beta release RELEASE"
rm "$T/beta/.claude/orchestrator/daemon.pid"; out=$(once); has "a project whose daemon is off is passed over" "$out" "on, in order: alpha,gamma"
echo $$ > "$T/beta/.claude/orchestrator/daemon.pid"
printf '| ID | Slug | State | P | B | U | W | T | Deps |\n|-|-|-|-|-|-|-|-|-|\n| PLN-007 | x | ready | — | — | d | 1 | t | — |\n' > "$T/gamma/plans/REGISTRY.md"
would gamma "spec BUG-030-q" "implement PLN-007-x"
printf '%s\tgamma\tgamma\tPLN-007\t%s\n' "$(date +%s)" "$T/gamma" > "$T/cfg/boosts"
has "a boosted plan goes ahead of every project" "$(once)" "would start gamma implement PLN-007 (boosted)"
would gamma "spec BUG-030-q"; has "but only that plan does" "$(once)" "would start beta release"
rm "$T/cfg/boosts"; mkdir -p "$XDG_CACHE_HOME/levain"
printf '%s\tlimit\n' "$(( $(date +%s) + 900 ))" > "$XDG_CACHE_HOME/levain/limit-hold"
has "with the usage limit held, nothing" "$(once)" "the usage limit is held"; rm "$XDG_CACHE_HOME/levain/limit-hold"

section "a project that fails or hangs"
touch "$T/beta/hang"; t0=$(date +%s); out=$(LV_DISPATCH_LIMIT=2 "$F" once 2>&1)
has "the next one gets the turn" "$out" "would start alpha"; has "and it is named" "$out" "no answer from beta"
[ $(( $(date +%s) - t0 )) -lt 20 ] && ok "in the time it is given" || bad "in the time it is given" "$(( $(date +%s) - t0 ))s"
sleep 0.3; kill -0 "$(cat "$T/beta/hung")" 2>/dev/null && bad "what it left running is ended" "still there" || ok "what it left running is ended"
rm "$T/beta/hang"

section "the trial"
out=$(LV_UNATTENDED=1 "$F" trial 2>&1); eq "an unattended worker may not start one" 3 "$?"
"$F" trial 0 >/dev/null 2>&1; eq "no hours is no trial" 1 "$?"
rm "$T/beta/.claude/orchestrator/daemon.pid" "$T/gamma/.claude/orchestrator/daemon.pid"
has "it says it starts nothing" "$("$F" trial 1)" "starting nothing"
"$F" trial >/dev/null 2>&1; eq "one at a time" 3 "$?"
has "down is said out loud" "$("$F" status)" "DOWN"
# One turn of the watcher: it re-executes itself after the sleep, so end it there.
turn() { ( unset LV_DISPATCH_NO_WATCH; LV_DISPATCH_SECS=30 "$F" _watch & w=$!; b=$(cat "$T/trial/beat" 2>/dev/null)
  for _ in $(seq 1 150); do sleep 0.1; [ "$(cat "$T/trial/beat" 2>/dev/null)" != "$b" ] && { sleep 0.7; break; }; [ -f "$T/trial/on" ] || break; done
  kill "$w" 2>/dev/null; wait "$w" 2>/dev/null ) 2>/dev/null; }
turn; [ ! -f "$T/trial/begun" ] && ok "one project on: the hours have not begun" || bad "one project on: the hours have not begun" "begun"
echo $$ > "$T/beta/.claude/orchestrator/daemon.pid"; sleep 1; turn
[ -f "$T/trial/begun" ] && ok "two on: they have" || bad "two on: they have" "not begun"
eq "one look is written" 1 "$(wc -l < "$T/trial/looks.tsv" 2>/dev/null | tr -d ' ')"
touch "$T/beta/broken"; for _ in 1 2 3; do sleep 1; turn; done
eq "three failures in a row set a project aside" 0 "$(cut -d' ' -f1 "$T/trial/fails/beta" 2>/dev/null)"
n=$(wc -l < "$T/beta/asked"); sleep 1; turn; eq "and it is not asked" "$n" "$(wc -l < "$T/beta/asked")"; rm "$T/beta/broken"
echo $(( $(date +%s) - 3700 )) > "$T/trial/begun"; sleep 1; turn
[ ! -f "$T/trial/on" ] && ok "it ends by itself when the hours are up" || bad "it ends by itself when the hours are up" "still on"
has "with its report written" "$(cat "$T/trial/report" 2>/dev/null)" "WATCH-ONLY DISPATCHER"
has "and status says so" "$("$F" status)" "the trial is over"

section "the report"
D="$T/trial"; rm -rf "$D"; mkdir -p "$D"; printf 'alpha\t%s\nbeta\t%s\n' "$T/alpha" "$T/beta" > "$D/projects"
B=1800000000
iso() { python3 -c 'import sys,time; print(time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(int(sys.argv[1]))))' "$1"; }
l() { printf '%s\tpick\t%s\t4\t%s\t%s\t%s\t%s\tbeta,alpha\t\n' $((B + $1)) "$2" "$3" "$4" "$5" "${6:-rank}" >> "$D/looks.tsv"; }
ev() { printf '%s\t%s\t%s\t%s\n' "$(iso $((B + $2)))" "$3" "$4" "$5" >> "$T/$1/.claude/orchestrator/events.log"; }
l 0 3 beta spec BUG-1;       ev beta 20 spawn BUG-1 "spec (opus) pid 1"
l 60 4 beta spec BUG-2;      ev alpha 80 spawn PLN-1 "verify (opus) pid 2"; ev beta 90 spawn BUG-2 "spec (opus) pid 3"
l 120 1 beta spec BUG-3;     ev alpha 130 spawn PLN-2 "implement (sonnet) pid 4"
l 180 0 beta spec BUG-3;     ev beta 190 spawn BUG-3 "spec (opus) pid 5"
l 240 3 alpha test PLN-3;    ev beta 250 spawn BUG-4 "spec (opus) pid 6"; ev alpha 260 spawn PLN-3 "test (haiku) pid 7"
l 300 3 alpha test PLN-4;    ev alpha 310 spawn PLN-4 "test (haiku) pid 8"
l 330 3 alpha test PLN-4
out=$("$F" report)
has "every start is counted" "$out" "really started: 8"
has "whose turn it was" "$out" "5 were the project whose turn"
has "a higher-ranked one that became ready after the look" "$out" "1 became ready between two looks"
has "one that went first with room for both" "$out" "1 went before a higher-ranked project with slots left"
has "one that took the last slot" "$out" "1 took the last free slot"; has "named, with who was waiting" "$out" "alpha implement PLN-2  before  beta spec BUG-3"
has "every pick was started by its own project" "$out" "0 never were"
has "the verdict" "$(tail -1 <<< "$out")" "READY for two projects: it picked nothing wrongly, and would have put 1 start"
l 360 3 beta spec BUG-9; ev beta 365 skip BUG-9 "spec: gate open"; l 420 3 beta spec BUG-9; l 3000 3 alpha test PLN-5; ev alpha 3010 spawn PLN-5 "test (haiku) pid 9"
out=$("$F" report)
has "a pick nobody started is listed with the reason" "$out" "beta spec BUG-9, seen 2 times: spec: gate open"
has "and it stops the next step" "$(tail -1 <<< "$out")" "NOT READY"; has "a gap in the looks is said" "$out" "No look from"
: > "$D/looks.tsv"; "$F" report >/dev/null; eq "nothing recorded is no report" 1 "$?"

section "a dry-run sweep leaves no trace"
C="$T/client"; git init -q -b develop "$C"; cd "$C" || exit 1; git config user.email t@t; git config user.name t
printf 'project_slug: "sp"\norchestrator:\n  enabled: true\n' > levain.yml; mkdir -p plans/PLN-004-p bugs/open; printf '.claude/\n' > .gitignore
printf '# Plan Registry\n\n| ID | Slug | State | Priority | Branch | Updated | WF | Tags | Deps |\n|-|-|-|-|-|-|-|-|-|\n| PLN-004 | p | testing | — | — | 2026-12-01 | 16.88.0 | — | — |\n\n<!-- Counter: 9 -->\n' > plans/REGISTRY.md
printf '# p\n' > plans/PLN-004-p/plan.md; git add -A; git commit -qm init
O=.claude/orchestrator; mkdir -p "$O/progress" "$O/attempts" "$O/logs"; echo "active:0/1:-" > "$O/progress/PLN-004"; echo 3 > "$O/attempts/PLN-004.test"
trace() { find .claude .git -type f -exec cksum {} + 2>/dev/null | LC_ALL=C sort; }
before=$(trace); out=$(GIT_OPTIONAL_LOCKS=0 "$S/lv-orchestrate.sh" --sweep --dry-run 2>&1)
has "progress since the last sweep renews the attempts, in the preview too" "$out" "would spawn: test PLN-004-p"
eq "and not one file is written" "" "$(diff <(printf '%s\n' "$before") <(trace))"

echo ""
echo "dispatch: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
