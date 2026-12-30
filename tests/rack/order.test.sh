#!/usr/bin/env bash
# order.test.sh — the rack's project order (`o`, --order; the coordinator's
# LVI-117): the rank, queued and held rows appear only when there is something
# in them, and a pick on the screen raises that project to number 1.
#
#   tests/rack/order.test.sh
#
# Exit 0 if every assertion passes, 1 otherwise.
# shellcheck disable=SC1090,SC2034  # the board is sourced, and reads what is set here
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPTS="${LV_TEST_SCRIPT_DIR:-$REPO_ROOT/scripts/v2.00}"
BOARD="$SCRIPTS/lv-rack.sh"
FIX="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/lv-rack-order.XXXXXX")" && pwd -P)"
trap 'rm -rf "$FIX"' EXIT
fails=0
ok()  { printf '  ok   %s\n' "$1"; }
bad() { printf '  FAIL %s\n' "$1"; fails=$((fails + 1)); }
ck()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 — want [$3], got [$2]"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 — [$3] not in [$2]" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1 — [$3] in [$2]" ;; *) ok "$1" ;; esac; }

unset CLAUDECODE LV_UNATTENDED LV_OPERATOR_CONFIG LV_ORDER_DIR
mkdir -p "$FIX/nopack" "$FIX/one/plans" "$FIX/two/plans" "$FIX/home"
export HOME="$FIX/home" XDG_CACHE_HOME="$FIX/xdg" LV_PACKS="$FIX/nopack"
unset XDG_CONFIG_HOME
export LV_DEPLOYMENTS="$FIX/deployments.txt" LV_BOARD_CACHE="$FIX/cache" LV_DORMANT_STATE="$FIX/dormant"
for p in one two; do printf 'project_slug: %s\n' "$p" > "$FIX/$p/levain.yml"; done
printf '%s\n' "$FIX/one" "$FIX/two" > "$LV_DEPLOYMENTS"

# The board's own functions, without a terminal: keys come from a list.
run() {   # run <keys...> — drives order_screen, prints what it painted
  ( KEYS=("$@"); k=0; set --
    # shellcheck source=/dev/null
    LV_RACK_LIB=1 source "$BOARD"
    B=""; DIM=""; R=""; REV=""; to_main=false; names=(one two)
    read_key() { key_eof=false; key_rc=0
      if [ "$k" -lt "${#KEYS[@]}" ]; then printf -v "$1" '%s' "${KEYS[$k]}"; k=$((k + 1)); else key_eof=true; fi; }
    order_screen one ) 2>&1
}
cells() { ( n="$1"; set --; LV_RACK_LIB=1 source "$BOARD"; order_cells "$n" ) 2>&1; }

echo "── no order ──"
out=$(run)
has "the screen says none is set" "$out" "none set"
ck "and the board has no rank for it" "$(cells one)" "-|-|-"

echo "── a pick ──"
out=$(run $'\x1b[B' t)
has "it says so" "$out" "two is number 1"
ck "the picked project is first" "$(cells two)" "#1|-|-"
ck "the one above moved down" "$(cells one)" "#2|-|-"
[ -f "$FIX/levain-order/project-order" ] && ok "a fixture registry keeps its own order" || bad "no fixture order file"
[ -e "$HOME/.config/levain" ] && bad "the machine's order was touched" || ok "the machine's order is untouched"
has "--order prints it" "$(bash "$BOARD" --order </dev/null 2>&1)" "1  two"

echo "── queued ──"
q="$XDG_CACHE_HOME/levain/suite-slots/queue"; mkdir -p "$q"
printf 'project=one\nstage=test-PLN-1\nsince=x\nlive=0\n' > "$q/2-$(($(date +%s) - 600))-$$"
printf 'project=two\nstage=test-PLN-2\nsince=x\nlive=0\n' > "$q/2-$(($(date +%s) - 60))-$$"
out=$(run)
has "the screen lists the wait" "$out" "1 ahead, waited 10m"
ck "and the column says it" "$(cells one)" "#2|1 ahead 10m|-"

echo ""
if [ "$fails" -eq 0 ]; then echo "order.test: all passed"; else echo "order.test: $fails FAILED"; exit 1; fi
