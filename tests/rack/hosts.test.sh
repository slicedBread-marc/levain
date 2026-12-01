#!/usr/bin/env bash
# hosts.test.sh — the rack's hosts screen (`h`, --hosts): every fact and action comes from the
# `hosts` hook, which a pack answers; the default knows none. An action runs in the rack's own
# terminal, a `confirm` one only after y, and none under an agent.
#
#   tests/rack/hosts.test.sh
#
# The pack is a fixture: nothing here reads the operator's own packs or hosts.
#
# Exit 0 if every assertion passes, 1 otherwise.

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPTS="${LV_TEST_SCRIPT_DIR:-$REPO_ROOT/scripts/v2.00}"
BOARD="$SCRIPTS/lv-rack.sh"

FIX="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/lv-rack-hosts.XXXXXX")" && pwd -P)"
trap 'rm -rf "$FIX"' EXIT

fails=0
ok()  { printf '  ok   %s\n' "$1"; }
bad() { printf '  FAIL %s\n' "$1"; fails=$((fails + 1)); }
ck()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 — want [$3], got [$2]"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 — [$3] not in [$2]" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1 — [$3] in [$2]" ;; *) ok "$1" ;; esac; }

unset CLAUDECODE
mkdir -p "$FIX/empty"
export LV_DEPLOYMENTS="$FIX/deployments.txt" LV_BOARD_CACHE="$FIX/cache" LV_DORMANT_STATE="$FIX/dormant"
: > "$LV_DEPLOYMENTS"

echo "── no pack: no hosts ──"
out=$(LV_PACKS="$FIX/empty" bash "$BOARD" --hosts --plain </dev/null 2>&1); rc=$?
ck "--hosts with no pack exits 0" "$rc" "0"
has "and says no pack answers" "$out" "no hosts"

echo "── a pack's hosts ──"
PACK="$FIX/pack"; mkdir -p "$PACK/hooks"
cat > "$PACK/hooks/hosts" <<H
#!/usr/bin/env bash
case "\$1" in
  list) printf 'box\tup\tunlocked · 41°C\nlid\tlocked\twaiting for the disk passphrase\n' ;;
  detail) echo "detail of \$2" ;;
  actions) printf 'u\tunlock\trun\nb\treboot\tconfirm\n' ;;
  run) echo "ran \$2 \$3" >> "$FIX/ran" ;;
  *) exit 3 ;;
esac
H
chmod +x "$PACK/hooks/hosts"
export LV_PACKS="$PACK"
out=$(bash "$BOARD" --hosts --plain </dev/null 2>&1)
has "--hosts lists each host" "$out" "box"
has "with its state and summary" "$(grep lid <<< "$out")" "locked"
has "and its summary" "$(grep lid <<< "$out")" "waiting for the disk passphrase"

export LV_RACK_LIB=1
# shellcheck disable=SC1090
source "$BOARD"
hs_collect
ck "hs_collect reads every host" "${#HS_ID[@]}" "2"
ck "and its state" "${HS_STATE[1]}" "locked"

out=$(printf 'u\n\x1b' | hosts_screen 2>&1)
has "the screen lists the selected host's actions" "$out" "unlock"
has "a confirm action says it asks first" "$out" "(asks first)"
has "the selected host's detail shows" "$out" "detail of box"
ck "a run action runs at once, on the selected host" "$(cat "$FIX/ran" 2>/dev/null)" "ran box u"
rm -f "$FIX/ran"
out=$(printf 'bn\n\n\x1b' | hosts_screen 2>&1)
ck "a confirm action answered no does nothing" "$(cat "$FIX/ran" 2>/dev/null)" ""
has "and says so" "$out" "not done"
out=$(printf 'jby\n\n\x1b' | hosts_screen 2>&1)
ck "answered y it runs, on the host moved to" "$(cat "$FIX/ran" 2>/dev/null)" "ran lid b"
rm -f "$FIX/ran"
out=$(printf 'z\x1b' | hosts_screen 2>&1)
ck "a key no action declares does nothing" "$(cat "$FIX/ran" 2>/dev/null)" ""
out=$(printf 'u\x1b' | CLAUDECODE=1 hosts_screen 2>&1)
ck "no action runs under an agent" "$(cat "$FIX/ran" 2>/dev/null)" ""
has "and it says why" "$out" "refused under an agent"

echo
if [ "$fails" -eq 0 ]; then echo "hosts: all passed"; exit 0; fi
echo "hosts: $fails failed"; exit 1
