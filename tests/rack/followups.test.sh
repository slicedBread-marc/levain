#!/usr/bin/env bash
# followups.test.sh — the rack's follow-ups (`f`, --followups; the coordinator's
# LVI-120): the board's line, and what each key passes to lv-followup.sh.
#
#   tests/rack/followups.test.sh
#
# Exit 0 if every assertion passes, 1 otherwise.
# shellcheck disable=SC1090,SC2034,SC2015  # the board is sourced, and reads what is set here
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPTS="${LV_TEST_SCRIPT_DIR:-$REPO_ROOT/scripts/v2.00}"
BOARD="$SCRIPTS/lv-rack.sh"
FIX="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/lv-rack-followups.XXXXXX")" && pwd -P)"
trap 'rm -rf "${FIX:?}"' EXIT
fails=0
ok()  { printf '  ok   %s\n' "$1"; }
bad() { printf '  FAIL %s\n' "$1"; fails=$((fails + 1)); }
ck()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 — want [$3], got [$2]"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 — [$3] not in [$2]" ;; esac; }

unset CLAUDECODE LV_UNATTENDED LV_OPERATOR_CONFIG LV_ORDER_REGISTRY LV_FOLLOWUP_DIR XDG_CONFIG_HOME
mkdir -p "$FIX/nopack" "$FIX/one/plans" "$FIX/boss" "$FIX/home"
export HOME="$FIX/home" XDG_CACHE_HOME="$FIX/xdg" LV_PACKS="$FIX/nopack" LV_COORD_DIR="$FIX/boss" LV_FOLLOWUP_NO_WATCH=1
export LV_DEPLOYMENTS="$FIX/deployments.txt" LV_BOARD_CACHE="$FIX/cache" LV_DORMANT_STATE="$FIX/dormant"
printf 'project_slug: one\n' > "$FIX/one/levain.yml"; printf 'role: coordinator\nproject_slug: boss\n' > "$FIX/boss/levain.yml"
printf '%s\n' "$FIX/one" > "$LV_DEPLOYMENTS"
S="$FIX/boss/.claude/orchestrator/followups"

# Keys come from a list; the typed lines from stdin.
run() {   # run <keys...> — drives followup_screen, prints what it painted
  ( KEYS=("$@"); k=0; set --
    LV_RACK_LIB=1 source "$BOARD"
    B=""; DIM=""; R=""; to_main=false
    read_key() { key_eof=false; key_rc=0
      if [ "$k" -lt "${#KEYS[@]}" ]; then printf -v "$1" '%s' "${KEYS[$k]}"; k=$((k + 1)); else key_eof=true; fi; }
    followup_screen ) 2>&1
}
line() { ( LV_RACK_LIB=1 source "$BOARD"; B=""; DIM=""; R=""; YEL=""; RED=""; followup_line ) 2>&1; }

ck "nothing queued, no line on the board" "$(line)" ""
has "and the screen says so" "$(run </dev/null)" "no follow-ups"
out=$(printf 'at:2099-01-01T09:00\nLook at one.\n' | run n)
has "n queues one" "$out" "follow-up 1 waits: until 2099-01-01"
ck "in the owner's words" "$(cat "$S/1/instruction")" "Look at one."
ck "the board says one is waiting" "$(line)" "follow-ups: 1 waiting (f)"
has "a bad event is explained" "$(printf 'done:nope:PLN-1\nx\n' | run n)" "not in the project registry"
has "e changes it" "$(printf '1\nLook again.\n' | run e)" "follow-up 1 changed"
ck "to the new words" "$(cat "$S/1/instruction")" "Look again."
has "r runs it" "$(printf '1\n' | run r)" "runs at the next look"
sed -i.bak 's/^status=.*/status=needs/' "$S/1/item"; echo "Shall I?" > "$S/1/result"; printf '0 0 1 0\n' > "$S/summary"
ck "the board says it needs you" "$(line)" "follow-ups: 1 needs you (f)"
has "with its question" "$(run </dev/null)" "Shall I?"
has "enter opens it" "$(printf '1\n' | run '')" "Look again."
has "w answers it" "$(printf '1\nYes.\n' | run w)" "runs at the next look"
has "and the answer is kept" "$(cat "$S/1/instruction")" "Yes."
has "x cancels it" "$(printf '1\n' | run x)" "follow-up 1 cancelled"
ck "and the line goes" "$(line)" ""
has "--followups prints the list" "$(bash "$BOARD" --followups </dev/null 2>&1)" "no follow-ups"


# The machine line (LVI-119) shipped calling a helper the board does not load,
# and nothing drew it with a reading there: every frame printed the error.
mach() { ( LV_RACK_LIB=1 source "$BOARD"; B=""; DIM=""; R=""; GRN=""; YEL=""; RED=""; machine_line ) 2>&1; }
ck "no reading, no machine line" "$(mach)" ""
mkdir -p "$XDG_CACHE_HOME/levain"; printf 'cpu\t5%%\tok\nload\t1.0/12\tok\n' > "$XDG_CACHE_HOME/levain/resources"
ck "a fresh reading is drawn, and nothing else" "$(mach)" "cpu 5% · load 1.0/12 (p)"
touch -t 202001010000 "$XDG_CACHE_HOME/levain/resources"; ck "an old one is not" "$(mach)" ""
rm -f "$XDG_CACHE_HOME/levain/resources"
( LV_RACK_LIB=1 source "$BOARD"; resources_at=0; collector_resources "$(date +%s)"; wait ) >/dev/null 2>&1
has "the collector's reading is one the board can draw" "$(mach)" "cpu "
has "p shows the whole of it" "$( ( LV_RACK_LIB=1 source "$BOARD"; read_key() { key_eof=true; }; machine_screen ) 2>&1)" "Past test runs"

echo ""
if [ "$fails" -eq 0 ]; then echo "followups.test: all passed"; else echo "followups.test: $fails FAILED"; exit 1; fi
