#!/usr/bin/env bash
# project-order.sh — the machine-wide project order (the coordinator's LVI-117):
# lv-order.sh's picks, boosts and seeding, and the schedule wf_slot_schedule
# gives the suite queue from them. The queue is a fixture of slot files held by
# this test's own pid, so nothing here waits on a real suite.
#
# Usage: ./tests/project-order.sh
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="${LV_TEST_SCRIPT_DIR:-$REPO_ROOT/scripts/v2.00}"
PASS=0; FAIL=0
T=$(cd "$(mktemp -d)" && pwd -P); trap 'rm -rf "$T"' EXIT
ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; echo "      $2"; FAIL=$((FAIL + 1)); }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want [$2], got [$3]"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1" "[$3] not in: $2" ;; esac; }
section() { echo ""; echo "── $1"; }

unset LV_UNATTENDED LV_SUITE_SLOTS LV_SUITE_MAX_WAIT LV_MACHINE_MAX_LOAD LV_ORDER_REGISTRY LV_DEPLOYMENTS
export XDG_CACHE_HOME="$T/cache" LV_ORDER_DIR="$T/cfg" LV_OPERATOR_CONFIG="$T/operator.yml"
printf 'suite:\n  slots: 2\n' > "$LV_OPERATOR_CONFIG"
D="$XDG_CACHE_HOME/levain"; Q="$D/suite-slots/queue"
O="$S/lv-order.sh"

for p in alpha beta gamma delta; do
  mkdir -p "$T/$p/plans" "$T/$p/bugs/open" "$T/$p/bugs/triaged"
  printf 'project_slug: %s-slug\n' "$p" > "$T/$p/levain.yml"
done
mkdir -p "$T/boss"; printf 'role: coordinator\n' > "$T/boss/levain.yml"
LV_ORDER_REGISTRY=$(printf '%s\n' "$T/alpha" "$T/boss" "$T/beta" "$T/gamma" "$T/delta"); export LV_ORDER_REGISTRY
PACK="$T/pack"; mkdir -p "$PACK/hooks" "$T/nopack"; export LV_PACKS="$T/nopack"
cd "$T/boss" && git init -q . || exit 1

order() { "$O" --fields | awk -F'\t' '$1 == "rank" { printf "%s%s", s, $3; s = " " }'; }
registry() {   # <project> <row>...   row: ID state deps
  local p="$1" r; shift
  { echo '| ID | Slug | State | Priority | Branch | Updated | WF | Tags | Deps |'; echo '|-|-|-|-|-|-|-|-|-|'
    # shellcheck disable=SC2086
    for r in "$@"; do set -- $r; echo "| $1 | x | $2 | — | — | d | 1 | t | $3 |"; done; } > "$T/$p/plans/REGISTRY.md"
}
clear_queue() { rm -rf "$D"; mkdir -p "$Q"; }
now=$(date +%s)
wait_in() {   # <project> <stage> <class> <seconds ago> [live]
  local t=$((now - $4)); seq=$((seq + 1))
  printf 'project=%s-slug\nstage=%s\nsince=x\nlive=%s\n' "$1" "$2" "${5:-0}" > "$Q/$3-$(printf %010d "$t")-$seq"
}
seq=1000
hold() {   # <pool> <n> <project> <stage>
  mkdir -p "$D/$1/slot-$2"; printf 'pid=%s\nproject=%s-slug\nstage=%s\nstarted=x\n' "$$" "$3" "$4" > "$D/$1/slot-$2/info"
}
# "<project>:<start|wait>" for each waiter, in the order they will be served.
sched() { ( set +u; source "$S/lv-orch-lib.sh"; wf_slot_schedule "$@" ) | awk -F'\t' '{ sub(/-slug$/, "", $4); printf "%s%s:%s", s, $4, $2; s = " " }'; }

section "No order: the queue is what it always was"
eq "nothing is seeded without a ranking" "" "$(order)"
[ -e "$LV_ORDER_DIR/project-order" ] && bad "no file is written" "found one" || ok "no file is written"
clear_queue; wait_in delta implement-PLN-1 2 50; wait_in alpha test-PLN-2 2 40; wait_in beta release 1 10; wait_in gamma deploy 0 5
eq "deploy, release, then first come" "gamma:start beta:start delta:wait alpha:wait" "$(sched)"
clear_queue; wait_in delta implement-PLN-1 2 99999; wait_in beta release 1 10; wait_in gamma deploy 0 5
eq "a long wait changes nothing" "gamma:start beta:start delta:wait" "$(sched)"

section "Seeding from the owner's ranking"
rank_hook() { printf '#!/usr/bin/env bash\nprintf "%s"\n' "$1" > "$PACK/hooks/project-ranking"; chmod +x "$PACK/hooks/project-ranking"; }
rank_hook 'gamma\nnobody\nlast\talpha\n'; export LV_PACKS="$PACK"
eq "ranked, unmentioned, last; unknown names and coordinators dropped" "gamma beta delta alpha" "$(order)"
rank_hook 'delta\ngamma\nlast\talpha\n'
eq "it follows the ranking while nobody has picked" "delta gamma beta alpha" "$(order)"

section "A pick"
"$O" --top beta >/dev/null
eq "beta rises, the ones above move down, the rest keep their order" "beta delta gamma alpha" "$(order)"
rank_hook 'alpha\nbeta\n'
eq "a pick outlives a change of ranking" "beta delta gamma alpha" "$(order)"
has "and says it differs" "$("$O" --show)" "differs from the owner's ranking"
"$O" --top alpha >/dev/null
eq "the next pick goes above it" "alpha beta delta gamma" "$(order)"
"$O" --top nobody >/dev/null 2>&1; eq "an unknown project is refused" "1" "$?"
LV_UNATTENDED=1 "$O" --top gamma >/dev/null 2>&1; eq "an unattended worker is refused" "3" "$?"
eq "…and changed nothing" "alpha beta delta gamma" "$(order)"

section "The order rules the queue"
clear_queue; wait_in gamma implement-PLN-1 2 50; wait_in delta test-PLN-2 2 40; wait_in alpha test-PLN-3 2 5; wait_in alpha test-PLN-4 2 9
eq "rank first, then first come within a project; one slot for all below the top" "alpha:start alpha:start delta:wait gamma:wait" "$(sched)"
"$O" --top gamma >/dev/null
eq "a new pick reaches runs already waiting" "gamma:start alpha:start alpha:wait delta:wait" "$(sched)"
"$O" --top alpha >/dev/null
clear_queue; wait_in delta release 1 50 0; wait_in alpha test-PLN-3 2 5; wait_in gamma deploy 0 1 1
eq "only a live project's deploy goes ahead of the order" "gamma:start alpha:start delta:wait" "$(sched)"
clear_queue; wait_in delta test-PLN-1 2 20000; wait_in alpha test-PLN-3 2 5
eq "past the longest wait, a run goes to the front once" "delta:start alpha:start" "$(sched)"

section "Lower-ranked work does not block a priority task"
clear_queue; hold worker-slots 0 alpha "implement PLN-9"; hold suite-slots 0 delta test-PLN-1; wait_in gamma test-PLN-2 2 50
eq "one slot is kept while the top project is at work" "gamma:wait" "$(sched)"
has "and the queue says why" "$("$O" --queue)" "a slot is kept for higher-ranked work"
wait_in alpha test-PLN-9 2 1
eq "the top project takes it" "alpha:start gamma:wait" "$(sched)"
clear_queue; hold suite-slots 0 delta test-PLN-1; hold worker-slots 0 delta "test PLN-1"; wait_in delta test-PLN-2 2 50
eq "with nothing above at work, both slots are used" "delta:start" "$(sched)"
printf 'suite:\n  slots: 1\n' > "$LV_OPERATOR_CONFIG"
clear_queue; hold worker-slots 0 alpha "implement PLN-9"; wait_in gamma test-PLN-2 2 50
eq "a single slot never stands idle" "gamma:start" "$(sched)"
printf 'suite:\n  slots: 2\n' > "$LV_OPERATOR_CONFIG"

section "A boosted plan"
registry gamma "PLN-10 complete —" "PLN-11 active PLN-10" "PLN-12 ready PLN-11,other:PLN-13" "PLN-13 ready —"
out=$("$O" --boost gamma PLN-12)
has "a boost names what comes with it" "$out" "(with PLN-11)"
clear_queue; wait_in alpha test-PLN-12 2 50; wait_in gamma test-PLN-13 2 40; wait_in gamma test-PLN-11 2 5; wait_in gamma verify-PLN-12 2 1
eq "it and its dependency go first; the project's other plan, and another project's PLN-12, keep their rank" \
  "test-PLN-11 verify-PLN-12 test-PLN-12 test-PLN-13" \
  "$( ( set +u; source "$S/lv-orch-lib.sh"; wf_slot_schedule ) | cut -f5 | paste -sd' ' -)"
clear_queue; hold worker-slots 0 gamma "implement PLN-12"; hold suite-slots 0 delta x; wait_in alpha test-PLN-3 2 5
eq "while it is at work even number 1 keeps to one slot" "alpha:wait" "$(sched)"
registry gamma "PLN-11 complete —" "PLN-12 complete PLN-11" "PLN-13 ready —"
eq "complete: the project order applies again by itself" "alpha:start" "$(sched)"
has "and the boost is gone from the list" "[$("$O" --fields | grep '^boost' || true)]" "[]"
"$O" --boost gamma PLN-12 >/dev/null 2>&1; eq "a finished plan cannot be boosted" "1" "$?"

section "A boosted bug follows into its plan"
bug() { mkdir -p "$T/gamma/bugs/$1/$2-x"; printf '> **Links:** %s\n' "$3" > "$T/gamma/bugs/$1/$2-x/bug.md"; }
ids() { ( set +u; source "$S/lv-orch-lib.sh"; wf_boost_ids "$T/gamma" "$1" ) | paste -sd' ' -; }
bug open BUG-20 "BUG-19"; bug triaged BUG-19 "—"
mkdir -p "$T/gamma/plans/PLN-19-y"; printf '> **Bug:** BUG-19 — y, before BUG-20\n' > "$T/gamma/plans/PLN-19-y/plan.md"
registry gamma "PLN-19 active —"
"$O" --boost gamma BUG-20 >/dev/null; eq "a filed bug can be boosted" "0" "$?"
eq "with the plan of the bug it links to" "BUG-20 PLN-19" "$(ids BUG-20)"
rm -rf "$T/gamma/bugs/open/BUG-20-x"; bug triaged BUG-20 "BUG-19"
mkdir -p "$T/gamma/plans/PLN-20-x"; printf '> **Bug:** BUG-20 — x\n' > "$T/gamma/plans/PLN-20-x/plan.md"
registry gamma "PLN-19 complete —" "PLN-20 active PLN-19"
eq "once specced it covers the plan" "BUG-20 PLN-20" "$(ids BUG-20)"
registry gamma "PLN-19 complete —" "PLN-20 abandoned PLN-19"
eq "and ends with it" "" "$(ids BUG-20)"
registry gamma "PLN-30 ready —" "PLN-31 ready —"
"$O" --boost gamma PLN-30 >/dev/null; "$O" --boost gamma PLN-31 >/dev/null
eq "the latest boost goes first" "PLN-31 PLN-30" "$("$O" --fields | awk -F'\t' '$1 == "boost" { printf "%s%s", s, $3; s = " " }')"
"$O" --unboost gamma PLN-31 >/dev/null
eq "and can be ended early" "PLN-30" "$("$O" --fields | awk -F'\t' '$1 == "boost" { print $3 }')"

section "Held is not queued"
registry delta "PLN-40 ready —" "PLN-41 complete —"
for p in 40 41; do
  mkdir -p "$T/delta/plans/PLN-$p-x"
  printf '# Directives\n\n## D-1 — hold\n> **Author:** boss\n> **Date:** d\n> **Status:** open\n> **Supersedes:** —\n\nGives way for now.\n' > "$T/delta/plans/PLN-$p-x/directives.md"
done
clear_queue
eq "an unfinished held plan is listed with who and why; a finished one is not" $'held\tdelta\tPLN-40\tboss\tGives way for now.' "$("$O" --fields | grep '^held')"
"$O" --fields >/dev/null; eq "with an empty queue --fields still succeeds" "0" "$?"

section "Going back"
"$O" --reset >/dev/null
eq "--reset is the owner's ranking" "alpha beta gamma delta" "$(order)"
"$O" --off >/dev/null
eq "--off is no order, and nothing re-seeds it" "" "$(order)"

echo ""; echo "project-order: $PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]
