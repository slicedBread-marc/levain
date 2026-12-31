#!/usr/bin/env bash
# rack-boards.sh — one rack window, one board (the coordinator's LVI-103).
#
#   tests/rack-boards.sh
#
# Boards whose terminals had closed kept running for days on old library code.
# A board now keeps a pidfile, and one that starts stops the orphans it finds.
# Proves, with a stubbed tty check (LV_RACK_TTY_PROBE) and stand-in board
# processes whose command line reads like a board's: a dead pidfile is
# removed; a live board with no terminal is sent TERM and reported; a live
# board on another terminal is left alone and reported, and counted in the
# footer; a pid reused by something that is not a board is never signalled;
# and a board on newer library code replaces the running collector, while an
# older one leaves it be. Never touches a real board: every process here is
# this test's own, in its own temp dir.
#
# Exit 0 if every assertion passes, 1 otherwise.

set -uo pipefail
export LV_PACKS=

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BOARD="${LV_TEST_SCRIPT_DIR:-$REPO_ROOT/scripts/v2.00}/lv-rack.sh"
FIX="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/lv-rack-boards.XXXXXX")" && pwd -P)"
CACHE="$FIX/coord/cache"
PIDS=()
cleanup() {
  local p
  # The stand-in boards are started inside $(...), so they are listed in a file.
  for p in $(cat "$FIX/fake.pids" 2>/dev/null); do kill "$p" 2>/dev/null; done
  for p in ${PIDS[@]+"${PIDS[@]}"}; do kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; done
  if [ -f "$CACHE/collector.log" ]; then
    for p in $(awk '/ start /{print $2}' "$CACHE/collector.log"); do kill "$p" 2>/dev/null; done
  fi
  rm -rf "$FIX"
}
trap cleanup EXIT

fails=0
ok()  { printf '  ok   %s\n' "$1"; }
bad() { printf '  FAIL %s\n' "$1"; fails=$((fails + 1)); }
ck()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 — want [$3], got [$2]"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 — [$3] not in [$2]" ;; esac; }
until_true() {
  local n=$(( $1 * 5 )); shift
  while [ "$n" -gt 0 ]; do "$@" && return 0; sleep 0.2; n=$((n - 1)); done
  return 1
}
gone() { ! kill -0 "$1" 2>/dev/null; }

mkdir -p "$FIX/coord" "$FIX/fake" "$FIX/boards"
: > "$FIX/deployments.txt"
export LV_COORD_DIR="$FIX/coord" LV_BOARD_CACHE="$CACHE" LV_RACK_BOARDS="$FIX/boards"
export LV_DEPLOYMENTS="$FIX/deployments.txt" LV_DORMANT_STATE="$FIX/dormant"
export LV_LIBRARY_DIR="$FIX/nolib" LV_SUSPEND_STATE="$FIX/suspended"
export LV_RACK_COLLECT_SECS=600 LV_RACK_IDLE_SECS=30 LV_RACK_STALE_SECS=4
unset LV_RACK_LIB LV_RACK_COLLECTOR

# A stand-in board: its command line is "bash …/lv-rack.sh --watch", as a real
# board's is, and it only sleeps.
printf '#!/usr/bin/env bash\nsleep 600\n' > "$FIX/fake/lv-rack.sh"
fake_board() { bash "$FIX/fake/lv-rack.sh" --watch >/dev/null 2>&1 & echo "$!" | tee -a "$FIX/fake.pids"; }
# The stubbed tty check: a board's terminal is alive when its tty is listed.
cat > "$FIX/probe" <<STUB
#!/usr/bin/env bash
grep -qxF "\$2" "$FIX/live-ttys"
STUB
chmod +x "$FIX/probe"
printf '/dev/ttys901\n' > "$FIX/live-ttys"
export LV_RACK_TTY_PROBE="$FIX/probe"
pidfile() { printf 'tty=%s\nversion=%s\nstarted=%s\n' "$2" "$3" "2026-12-10T00:00:00Z" > "$FIX/boards/$1"; }

# lib <code-version> <script> — run <script> with the board's functions loaded.
lib() { LV_RACK_CODE_V="$1" LV_RACK_LIB=1 bash -c 'f=$1; s=$2; set --; source "$f"; eval "$s"' _ "$BOARD" "$2" </dev/null 2>&1; }

echo "── a starting board reaps the others ──"
ORPHAN=$(fake_board); pidfile "$ORPHAN" /dev/ttys900 16.37.5
LIVE=$(fake_board);   pidfile "$LIVE" /dev/ttys901 16.57.1
sleep 600 & NOTBOARD=$!; PIDS+=("$NOTBOARD"); pidfile "$NOTBOARD" /dev/ttys900 16.38.2
DEAD=99999; while kill -0 "$DEAD" 2>/dev/null; do DEAD=$((DEAD - 1)); done
pidfile "$DEAD" /dev/ttys900 16.38.2
out=$(lib 16.95.0 'BOARD_TTY=/dev/ttys902; board_register; printf "%s\n" "$BOARD_NOTES"; echo "others=$(boards_other_count)"; echo "self=$( [ -f "$BOARDS_DIR/$$" ] && echo yes)"')
has "an orphaned board is stopped and reported" "$out" "stopped an orphaned board ($ORPHAN, 16.37.5, 2026-12-10T00:00:00Z)"
until_true 5 gone "$ORPHAN" && ok "and the orphan is gone" || bad "and the orphan is gone"
ck "its pidfile is removed" "$([ -f "$FIX/boards/$ORPHAN" ] && echo yes || echo no)" "no"
has "a live board on another terminal is reported" "$out" "another rack is open on /dev/ttys901"
kill -0 "$LIVE" 2>/dev/null && ok "and left running" || bad "and left running"
ck "a dead board's pidfile is removed" "$([ -f "$FIX/boards/$DEAD" ] && echo yes || echo no)" "no"
kill -0 "$NOTBOARD" 2>/dev/null && ok "a reused pid that is not a board is never signalled" || bad "a reused pid that is not a board is never signalled"
ck "and its stale pidfile is removed" "$([ -f "$FIX/boards/$NOTBOARD" ] && echo yes || echo no)" "no"
has "the board records itself" "$out" "self=yes"
has "and counts the one other live board" "$out" "others=1"

echo "── two live boards ──"
LIVE2=$(fake_board); pidfile "$LIVE2" /dev/ttys901 16.95.0
out=$(lib 16.95.0 'BOARD_TTY=/dev/ttys903; board_register; printf "%s\n" "$BOARD_NOTES"; echo "others=$(boards_other_count)"')
ck "both are reported, neither stopped" "$(printf '%s\n' "$out" | grep -c 'another rack is open')" "2"
has "the footer count is two" "$out" "others=2"
kill -0 "$LIVE" 2>/dev/null && kill -0 "$LIVE2" 2>/dev/null && ok "both still run" || bad "both still run"
out=$(lib 16.95.0 'BOARD_TTY=/dev/ttys903; board_register; board_unregister; [ -f "$BOARDS_DIR/$$" ] && echo left || echo removed')
has "a board's pidfile goes when it unregisters" "$out" "removed"
out=$(lib 16.95.0 'board_terminal_gone && echo gone || echo here')
ck "a board with no terminal reads its terminal as gone" "$out" "gone"

echo "── the collector follows the newest board ──"
if ! command -v jq >/dev/null 2>&1; then
  echo "  skip: no jq, so no collector"
else
  hb_pid() { [ -f "$CACHE/collector.hb" ] && awk '{print $1}' "$CACHE/collector.hb"; }
  LV_RACK_CODE_V=16.90.0 bash "$BOARD" --collect </dev/null >/dev/null 2>&1 & PIDS+=("$!")
  until_true 10 test -s "$CACHE/collector.hb" && ok "a collector on 16.90.0 is running" || bad "a collector on 16.90.0 is running"
  C1=$(hb_pid)
  ck "it records its version" "$(cat "$CACHE/collector.version" 2>/dev/null)" "$C1 16.90.0"
  lib 16.80.0 'collector_upgrade && echo replaced || echo kept' > "$FIX/older.out"
  ck "an older board leaves it alone" "$(cat "$FIX/older.out")" "kept"
  ck "same collector" "$(hb_pid)" "$C1"
  lib 16.95.0 'collector_upgrade && echo replaced || echo kept' > "$FIX/newer.out"
  ck "a newer board replaces it" "$(cat "$FIX/newer.out")" "replaced"
  until_true 5 gone "$C1" && ok "the old collector got TERM" || bad "the old collector got TERM"
  until_true 10 eval '[ -n "$(hb_pid)" ] && [ "$(hb_pid)" != "$C1" ]' && ok "a new collector is running" || bad "a new collector is running"
  C2=$(hb_pid); PIDS+=("$C2")
  until_true 5 eval 'grep -q "16.95.0" "$CACHE/collector.version"' && ok "on the newer code" || bad "on the newer code ($(cat "$CACHE/collector.version" 2>/dev/null))"
  lib 16.95.0 'collector_upgrade && echo replaced || echo kept' > "$FIX/same.out"
  ck "the same version does not restart it" "$(cat "$FIX/same.out")" "kept"
  LV_RACK_CODE_V=16.99.0 bash "$BOARD" --collect </dev/null >/dev/null 2>&1; rc=$?
  ck "a second collector exits at once while one is live" "$rc" "0"
  ck "and the live one stays" "$(hb_pid)" "$C2"
fi

echo
if [ "$fails" -eq 0 ]; then echo "all passed"; exit 0; fi
echo "$fails failed"; exit 1
