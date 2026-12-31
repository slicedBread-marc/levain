#!/usr/bin/env bash
# width.test.sh — the board and the services list in windows too small for them:
# every row lands where the board counts it, so no row is drawn twice.
#
#   tests/rack/width.test.sh
#
# What was painted is replayed on a small terminal (screen.py below) that wraps
# and scrolls as a real one does. Exit 0 if every assertion passes, 1 otherwise.
# shellcheck disable=SC1090,SC2034,SC2015,SC2329,SC2154,SC2086,SC2001  # the board is sourced, and reads what is set here
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPTS="${LV_TEST_SCRIPT_DIR:-$REPO_ROOT/scripts/v2.00}"
FIX="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/lv-rack-width.XXXXXX")" && pwd -P)"
trap 'rm -rf "${FIX:?}"' EXIT
fails=0
ok()  { printf '  ok   %s\n' "$1"; }
bad() { printf '  FAIL %s\n' "$1"; fails=$((fails + 1)); }
ck()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 — want [$3], got [$2]"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 — [$3] not in [$2]" ;; esac; }

export LC_ALL="${LC_ALL:-en_US.UTF-8}"
unset CLAUDECODE LV_UNATTENDED LV_OPERATOR_CONFIG LV_ORDER_REGISTRY LV_FOLLOWUP_DIR XDG_CONFIG_HOME NO_COLOR
mkdir -p "$FIX/nopack" "$FIX/boss" "$FIX/home" "$FIX/xdg/levain" "$FIX/one"
export HOME="$FIX/home" XDG_CACHE_HOME="$FIX/xdg" LV_PACKS="$FIX/nopack" LV_COORD_DIR="$FIX/boss"
export LV_DEPLOYMENTS="$FIX/deployments.txt" LV_BOARD_CACHE="$FIX/cache" LV_DORMANT_STATE="$FIX/dormant"
printf 'role: coordinator\nproject_slug: boss\n' > "$FIX/boss/levain.yml"; echo "$FIX/one" > "$LV_DEPLOYMENTS"
cat > "$FIX/one/levain.yml" <<'YML'
project_slug: one
services:
  bridge-dev:
    label: "Model bridge (dev rounds)"
    start: "true"
    needs: "dev"
  dev:
    label: "Dev site"
YML

cat > "$FIX/screen.py" <<'PY'
import re, sys
cols, rows = int(sys.argv[1]), int(sys.argv[2])
s = sys.stdin.buffer.read().decode("utf-8", "replace")
g = [[" "] * cols for _ in range(rows)]; r = c = 0; wrap = True; scrolled = folded = 0
def down():
    global r, scrolled
    if r == rows - 1: g.pop(0); g.append([" "] * cols); scrolled += 1
    else: r += 1
i = 0
while i < len(s):
    m = re.compile(r"\x1b\[(\??)([\d;]*)([A-Za-z])").match(s, i)
    if m:
        i = m.end(); q, a, k = m.groups(); n = [int(x or 1) for x in a.split(";")] if a else [1, 1]
        if k == "H": r, c = min(rows, n[0]) - 1, min(cols, (n + [1])[1]) - 1
        elif k == "K": g[r][c:] = [" "] * (cols - c)
        elif k == "J": g = [[" "] * cols for _ in range(rows)]
        elif q and a == "7": wrap = k == "h"
        continue
    ch = s[i]; i += 1
    if ch == "\n": down(); c = 0; continue
    if c >= cols:
        if wrap: down(); c = 0; folded += 1
        else: c = cols - 1
    g[r][c] = ch; c += 1
print(f"scrolled={scrolled} folded={folded}")
print("\n".join("".join(x).rstrip() for x in g))
PY
screen() { python3 "$FIX/screen.py" "$1" "$2"; }

LV_RACK_LIB=1 source "$SCRIPTS/lv-rack.sh"
set +e
B=$'\033[1m'; DIM=$'\033[2m'; R=$'\033[0m'; GRN=$'\033[32m'; YEL=$'\033[33m'; RED=$'\033[31m'; REV=$'\033[7m'
plain=false

echo "wrapping"
vis_len n "${RED}abc${R} d"; ck "colour codes take no room" "$n" 5
out=$(wrap_text 12 2 ' · ' "aaaa · ${RED}bbbb · cccc${R}")
ck "it breaks at a separator, inside the width" "$(sed $'s/\033\\[[0-9;]*m//g' <<< "$out")" $'  aaaa\n  bbbb\n  cccc'
has "and the next row keeps the colour" "$(sed -n 3p <<< "$out")" "${RED}cccc"
ck "text that fits is one row" "$(wrap_text 80 0 ', ' 'a, b, c' | wc -l | tr -d ' ')" 1

echo "the machine line"
: > "$RESOURCES_FILE"; printf 'cpu\t30%%\tok\nload\t26.0/12\tbad\ndisk\t50G free\twarn\ntests\t0/2\tidle\n' > "$RESOURCES_FILE"
l=$(machine_line)
has "danger is red" "$l" "load $R$B${RED}26.0/12"; has "fine is green" "$l" "cpu $R${GRN}30%"
has "busy is yellow" "$l" "disk $R${YEL}50G free"; has "idle is dim" "$l" "tests $R${DIM}0/2"
echo "CPU 5% · load 1.0" > "$RESOURCES_FILE"; ck "a reading by an older version is not drawn" "$(machine_line)" ""

echo "the board"
grid=$'PORTFOLIO BOARD\n'; for k in held daemon services gates; do grid="$grid  $k          1"$'\n'; done
grid="$grid"$'\n'"  ideas   0"$'\n\n'"  wide $(printf 'x%.0s' $(seq 1 200))"
long="library 16 · held (3) · ${YEL}heal (70)${R} · last sweep: fixed 3 · left 13 · deployed and published to every client"
render_text() { printf '%s\n' "$grid"; info_line "$long"; info_line "$(printf 'cpu 30%% · load 8.0/12 · mem 6/96G · disk 2.6T free · tests 1/2 · quick 0/1 · workers %s/8 (p)' "$tick")"; }
order_refresh() { :; }; compute_shown() { :; }; boards_other_count() { echo 0; }
names=(one two); f_daemon=(running off); sel_idx=0; shown_n=2; interactive_watch=true; watch_secs=5
frames() {   # <cols> <rows> — three frames, as a refresh draws them
  LV_RACK_COLS=$1 LV_RACK_ROWS=$2; prev_lines=(); frame_size=""
  for tick in 0 1 2; do render_frame; done
}
for size in "89 31" "60 24" "160 50" "89 12"; do
  s=$(frames $size | screen $size)
  ck "$size: nothing folds or scrolls" "$(head -1 <<< "$s")" "scrolled=0 folded=0"
  ck "$size: the title and each row are there once" "$(grep -c '^PORTFOLIO BOARD\|^  daemon\|^  held' <<< "$s")" 3
  ck "$size: the machine line is there once, up to date" "$(grep -c 'cpu 30%' <<< "$s")" 1
done
s=$(frames 89 31 | screen 89 31)
has "no part of a long line is lost" "$s" "every client"; has "nor the last key" "$s" "q quit"
has "too short a window says so" "$(frames 89 12 | screen 89 12)" "make the window taller"
s=$({ LV_RACK_COLS=160 LV_RACK_ROWS=50; tick=0; render_frame; LV_RACK_COLS=89; render_frame; } | screen 89 50 | grep -c '^  daemon')
ck "a resize redraws from clean" "$s" 1
interactive_watch=false; has "a piped board is not cut" "$(frames 89 12)" "$(printf 'x%.0s' $(seq 1 200))"

echo "the services list"
sv_collect() { :; }; sv_refresh_progress() { :; }
sv_reset
add() { SV_P+=("$FIX/one"); SV_NAME+=(one); SV_ID+=("$1"); SV_STATE+=("$2"); SV_DETAIL+=("$3"); SV_CO+=("$4"); SV_BRANCH+=(main); SV_COMMIT+=(b9d7c53); SV_SINCE+=(-)
        SV_FLAGS+=(-); SV_URL+=("${5:--}"); SV_PST+=("${6:--}"); SV_PAGE+=(-); SV_SUM+=("${7:--}"); SV_CTL+=(-); SV_REP+=(-); }
add bridge-dev down - -; add dev down 000 - "http://localhost:8087/"; add household up "1 containers on homehost" x
add synth down - - - fresh "$(printf 'y%.0s' $(seq 1 200))"
for i in $(seq 1 20); do add "svc$i" up 200 x "http://127.0.0.1:8086/"; done
sv_width() { SV_NW=0; [ "$LV_RACK_COLS" -ge 118 ] || SV_NW=$LV_RACK_COLS; SV_PW=$(( -(LV_RACK_COLS - 10) )); }
keys=0
read_key() { key_rc=0; key_eof=false; if [ "$keys" -gt 0 ]; then keys=$((keys - 1)); key=$'\x1b[B'; else key_eof=true; fi; }
svc() { LV_RACK_COLS=$1 LV_RACK_ROWS=$2 keys=$3; services_screen; }
for size in "89 31" "70 20" "130 31"; do
  for down in 0 23; do
    s=$(svc $size $down | screen $size)
    ck "$size, $down down: nothing folds or scrolls" "$(head -1 <<< "$s")" "scrolled=0 folded=0"
    ck "$size, $down down: the selected one is on screen" "$(grep -c '^  > ' <<< "$s")" 1
  done
done
s=$(svc 89 31 0 | screen 89 31)
has "the selected service says what it is" "$s" "bridge-dev: Model bridge (dev rounds)"
has "and what must be up first" "$s" "needs dev (down)"
has "the state is short" "$s" "up homehost"
has "a wide window shortens the state as well" "$(svc 130 31 1 | screen 130 31)" "up homehost    main @b9d7c53"
has "the address is under the list" "$(svc 89 31 1 | screen 89 31)" "http://localhost:8087/"

echo ""
if [ "$fails" -eq 0 ]; then echo "width.test: all passed"; else echo "width.test: $fails FAILED"; exit 1; fi
