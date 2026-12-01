#!/usr/bin/env bash
# services.test.sh — lv-services.sh and the rack's services view: the manifest is read from
# levain.yml, a beacon says what runs and from which checkout, a dead pid's record goes, a
# stale heartbeat shows, start and stop refuse what they should, a window start runs detached
# with only a tail in the window, a worktree a service runs from cannot be drained, and `v`'s
# table shows a worker running off main as its branch.
#
#   tests/rack/services.test.sh
#
# Every repo, record and window is a fixture: nothing here reads the operator's portfolio,
# and LV_SERVICES_OPENER stands in for Terminal.
#
# Exit 0 if every assertion passes, 1 otherwise.

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPTS="${LV_TEST_SCRIPT_DIR:-$REPO_ROOT/scripts/v2.00}"
BOARD="$SCRIPTS/lv-rack.sh"
SVC="$SCRIPTS/lv-services.sh"

FIX="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/lv-rack-services.XXXXXX")" && pwd -P)"
PIDS=()
cleanup() {
  local p f
  for p in "${PIDS[@]}"; do kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; done
  for f in "$FIX"/state/*/*.launch; do [ -f "$f" ] && kill "$(sed -n 's/^pid=//p' "$f")" 2>/dev/null; done
  rm -rf "$FIX"; return 0
}
trap cleanup EXIT

fails=0
ok()  { printf '  ok   %s\n' "$1"; }
bad() { printf '  FAIL %s\n' "$1"; fails=$((fails + 1)); }
ck()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 — want [$3], got [$2]"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 — [$3] not in [$2]" ;; esac; }

unset CLAUDECODE
export LV_SERVICES_DIR="$FIX/state"
export LV_SERVICES_OPENER="$FIX/opener"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$1" >> "%s/opened"\n' "$FIX" > "$LV_SERVICES_OPENER"
chmod +x "$LV_SERVICES_OPENER"

# ── Fixture: a project on develop, with main and a feature worktree ─────
P="$FIX/alpha"
git init -q -b develop "$P"
git -C "$P" -c user.email=t@t -c user.name=t commit -q --allow-empty -m one
git -C "$P" branch main
git -C "$P" worktree add -q "$P/release-branches/main" main
git -C "$P" worktree add -q -b feature/PLN-9-x "$P/feature-branches/PLN-9-x"
MAIN="$P/release-branches/main"; FEAT="$P/feature-branches/PLN-9-x"
cat > "$P/levain.yml" <<'YML'
project_slug: "alpha"
services:
  web:
    label: "Web"
    start: "echo web-up > started.txt"
    stop: "echo web-down > stopped.txt"
    health: "http://127.0.0.1:9/health"
  worker:
    label: "Worker"
    start: "tools/worker.sh"
    stop: signal
    window: true
    checkout: any
    heartbeat: 60
    url: "http://worker.test/queue"
  gated:
    start: "true"
    needs: "web"
  probe:
    label: "Status only"
    compose: "alpha-nothing-runs-here"
services_console: "tools/board.sh"
other: 1
YML
svc() { (cd "$1" && shift && "$SVC" "$@"); }
live() { sleep 600 & PIDS+=($!); LAST=$!; }

echo "── the manifest ──"
ck "services: ids in file order, nothing past the block" "$(svc "$P" list | cut -f1 | tr '\n' ' ')" "web worker gated probe "
ck "a service with no start: is status-only" "$(svc "$P" list | awk -F'\t' '$1=="probe"{print $3}')" "status-only"
ck "checkout defaults to main" "$(svc "$P" list | awk -F'\t' '$1=="web"{print $4}')" "main"
ck "worktrees: main's first" "$(svc "$P" worktrees | head -1)" "$MAIN	main"

echo "── the beacon ──"
live; W=$LAST
(cd "$FEAT" && "$SVC" beacon up worker --pid "$W")
row=$(svc "$P" status | awk -F'\t' '$1=="worker"')
ck "a live beacon is up" "$(cut -f2 <<< "$row")" "up"
ck "it names the checkout it was started from" "$(cut -f4 <<< "$row")" "$FEAT"
ck "and its branch" "$(cut -f5 <<< "$row")" "feature/PLN-9-x"
has "off main is flagged" "$(cut -f9 <<< "$row")" "offmain"
f="$LV_SERVICES_DIR/alpha/worker.$W.rec"
sed -i.bak 's/^heartbeat=.*/heartbeat=1/' "$f"; rm -f "$f.bak"
ck "a heartbeat older than heartbeat: is stale" "$(svc "$P" status | awk -F'\t' '$1=="worker"{print $2}')" "stale"
(cd "$FEAT" && "$SVC" beacon beat worker --pid "$W")
ck "beat refreshes it" "$(svc "$P" status | awk -F'\t' '$1=="worker"{print $2}')" "up"
if grep -qiE 'key|secret|token' "$f"; then bad "a record holds no secret-shaped field"; else ok "a record holds no secret-shaped field"; fi

echo "── the worktree guard ──"
out=$("$SVC" guard "$FEAT" 2>&1); rc=$?
ck "guard refuses a worktree a service runs from" "$rc" "2"
has "and names the service and pid" "$out" "alpha worker, pid $W"
"$SVC" guard "$MAIN" 2>/dev/null; ck "guard passes a worktree nothing runs from" "$?" "0"
(cd "$P" && "$SCRIPTS/lv-worktree-preserve.sh" "$FEAT" >/dev/null 2>&1); rc=$?
ck "lv-worktree-preserve refuses the removal (exit 2)" "$rc" "2"

echo "── start and stop ──"
out=$(svc "$P" start worker 2>&1); rc=$?
ck "a second start is refused while one runs" "$rc" "6"
has "naming where it runs" "$out" "$FEAT"
out=$(CLAUDECODE=1 svc "$P" start web 2>&1); ck "start refuses under an agent" "$?" "2"
out=$(CLAUDECODE=1 svc "$P" stop worker 2>&1); ck "stop refuses under an agent" "$?" "2"
out=$(svc "$P" start web --checkout "$FEAT" 2>&1); ck "a main-only service refuses a feature checkout" "$?" "3"
out=$(svc "$P" start web --checkout "$FIX" 2>&1); ck "a path that is no worktree is refused" "$?" "3"
out=$(svc "$P" start gated 2>&1); ck "an unmet need is refused" "$?" "5"
out=$(svc "$P" start probe 2>&1); ck "a status-only service has nothing to start" "$?" "7"
out=$(svc "$P" stop probe 2>&1); ck "a status-only service has nothing to stop" "$?" "7"
has "and says it is status-only" "$out" "status-only"
mkdir -p "$FIX/bin"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/docker-args"; echo c1\n' "$FIX" > "$FIX/bin/docker"; chmod +x "$FIX/bin/docker"
sed -i.bak 's|compose: "alpha-nothing-runs-here"|compose: "alpha-hh/cloudflared"|' "$P/levain.yml"; rm -f "$P/levain.yml.bak"
ck "compose: project/service probes one container" "$(PATH="$FIX/bin:$PATH" svc "$P" status | awk -F'\t' '$1=="probe"{print $2}')" "up"
has "filtered by the compose service" "$(cat "$FIX/docker-args")" "com.docker.compose.service=cloudflared"
# host: probes the compose project on that docker context, and says so (a home host).
: > "$FIX/docker-args"
sed -i.bak 's|    compose: "alpha-hh/cloudflared"|    compose: "alpha-hh/cloudflared"\n    host: "hh"|' "$P/levain.yml"; rm -f "$P/levain.yml.bak"
row=$(DOCKER_HOST=tcp://elsewhere PATH="$FIX/bin:$PATH" svc "$P" status | awk -F'\t' '$1=="probe"')
ck "host: a container there is up" "$(printf '%s' "$row" | cut -f2)" "up"
ck "host: the detail names the host" "$(printf '%s' "$row" | cut -f3)" "1 containers on hh"
ck "host: status carries it as field 16" "$(printf '%s' "$row" | cut -f16)" "hh"
has "host: docker is asked on that context" "$(cat "$FIX/docker-args")" "--context hh ps"
printf '#!/usr/bin/env bash\n[ -z "${DOCKER_HOST:-}" ] || echo host-leaked >> "%s/docker-args"; exit 1\n' "$FIX" > "$FIX/bin/docker"
row=$(DOCKER_HOST=tcp://elsewhere PATH="$FIX/bin:$PATH" svc "$P" status | awk -F'\t' '$1=="probe"')
ck "host: unreachable is down" "$(printf '%s' "$row" | cut -f2)" "down"
ck "host: and says the host is unreachable" "$(printf '%s' "$row" | cut -f3)" "hh unreachable"
case "$(cat "$FIX/docker-args")" in *host-leaked*) bad "host: DOCKER_HOST is dropped for a context" ;; *) ok "host: DOCKER_HOST is dropped for a context" ;; esac
ck "no host: field 16 is -" "$(svc "$P" status | awk -F'\t' '$1=="web"{print $16}')" "-"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/docker-args"; echo c1\n' "$FIX" > "$FIX/bin/docker"
sed -i.bak '/^    host: "hh"$/d' "$P/levain.yml"; rm -f "$P/levain.yml.bak"
sed -i.bak 's|compose: "alpha-hh/cloudflared"|compose: "alpha-nothing-runs-here"|' "$P/levain.yml"; rm -f "$P/levain.yml.bak"
svc "$P" start web >/dev/null 2>&1
ck "an inline start runs from main's worktree" "$(cat "$MAIN/started.txt" 2>/dev/null)" "web-up"
svc "$P" stop worker >/dev/null 2>&1
sleep 0.3
kill -0 "$W" 2>/dev/null && bad "stop: signal sends TERM" || ok "stop: signal sends TERM"
ck "and its record is gone" "$(ls "$LV_SERVICES_DIR/alpha" | grep -c '^worker\.' )" "0"

echo "── a window start runs detached; the window only follows its log (LVI-049) ──"
# wait_for <secs> <command...> — poll until the command succeeds.
wait_for() { local n=$(( $1 * 10 )); shift; while [ "$n" -gt 0 ]; do "$@" && return 0; sleep 0.1; n=$((n - 1)); done; return 1; }
mkdir -p "$FEAT/tools" "$MAIN/tools"
cat > "$FEAT/tools/worker.sh" <<SH
#!/usr/bin/env bash
pwd -P > ran-from.txt
if [ -t 0 ]; then echo tty > stdin.txt; else echo notty > stdin.txt; fi
echo "worker says hi"; echo "worker complains" >&2
"$SVC" beacon up worker --pid \$\$
trap '"$SVC" beacon down worker --pid \$\$; exit 0' TERM
while :; do sleep 0.2; done
SH
printf '#!/usr/bin/env bash\nwhile :; do sleep 0.2; done\n' > "$MAIN/tools/held.sh"
printf '#!/usr/bin/env bash\necho "no key for you" >&2; exit 3\n' > "$MAIN/tools/refuses.sh"
chmod +x "$FEAT/tools/worker.sh" "$MAIN/tools/held.sh" "$MAIN/tools/refuses.sh"
LOG="$LV_SERVICES_DIR/alpha/worker.log"
out=$(svc "$P" start worker --checkout "$FEAT" 2>&1); rc=$?
ck "a window start succeeds" "$rc" "0"
has "and says it runs detached" "$out" "started detached"
ck "the window is given only a tail of the service's log" "$(tail -1 "$FIX/opened" 2>/dev/null)" "cd $FEAT && tail -n 200 -F $LOG"
wait_for 3 test -s "$FEAT/ran-from.txt"
ck "the command ran from the chosen checkout, with no window's shell involved" "$(cat "$FEAT/ran-from.txt" 2>/dev/null)" "$FEAT"
ck "with stdin closed, not a terminal" "$(cat "$FEAT/stdin.txt" 2>/dev/null)" "notty"
wait_for 3 grep -q "worker complains" "$LOG"
has "stdout reaches the log" "$(cat "$LOG" 2>/dev/null)" "worker says hi"
has "and so does stderr" "$(cat "$LOG" 2>/dev/null)" "worker complains"
LP=$(sed -n 's/^pid=//p' "$LV_SERVICES_DIR/alpha/worker.launch" 2>/dev/null)
kill -0 "${LP:-0}" 2>/dev/null && ok "the launch record names a live pid" || bad "the launch record names a live pid"
ck "in a session and process group of its own" "$(ps -o pgid= -p "${LP:-0}" 2>/dev/null | tr -d ' ')" "$LP"
(cd "$P" && wait_for 3 bash -c '"$0" status | grep -q "^worker	up"' "$SVC")
ck "its own beacon reports it up" "$(svc "$P" status | awk -F'\t' '$1=="worker"{print $2 $8}')" "up$LP"
out=$(svc "$P" start worker --checkout "$FEAT" 2>&1); ck "a second start is refused" "$?" "6"
ck "log --path names the log" "$(svc "$P" log worker --path)" "$LOG"
svc "$P" log worker >/dev/null 2>&1
ck "log reopens a window on it" "$(tail -1 "$FIX/opened")" "cd $LV_SERVICES_DIR/alpha && tail -n 200 -F $LOG"
out=$(svc "$P" stop worker 2>&1); rc=$?
ck "stop: signal stops it" "$rc" "0"
wait_for 3 bash -c "! kill -0 $LP 2>/dev/null"
kill -0 "$LP" 2>/dev/null && bad "TERM reached the detached pid" || ok "TERM reached the detached pid"
ck "and the launch record is gone" "$(ls "$LV_SERVICES_DIR/alpha" | grep -c '^worker\.launch')" "0"
svc "$P" start worker --checkout "$FEAT" >/dev/null 2>&1
LP=$(sed -n 's/^pid=//p' "$LV_SERVICES_DIR/alpha/worker.launch" 2>/dev/null)
[ -f "$LOG.1" ] && ok "a restart keeps the previous log as .log.1" || bad "a restart keeps the previous log as .log.1"
svc "$P" stop worker >/dev/null 2>&1; wait_for 3 bash -c "! kill -0 ${LP:-0} 2>/dev/null"
cp "$P/levain.yml" "$FIX/levain.yml.orig"
awk '{ print } /compose: "alpha-nothing-runs-here"/ {
  print "  held:"; print "    start: \"tools/held.sh\""; print "    stop: signal"
  print "  refuses:"; print "    start: \"tools/refuses.sh\""
  print "  detaches:"; print "    start: \"echo detached > detached.txt\""; print "    stop: signal"; print "    window: false"
}' "$FIX/levain.yml.orig" > "$P/levain.yml"
svc "$P" start held >/dev/null 2>&1
has "a signal-stopped service with no window: still runs detached and opens a window (LVI-045)" "$(tail -1 "$FIX/opened" 2>/dev/null)" "cd $MAIN && tail -n 200 -F $LV_SERVICES_DIR/alpha/held.log"
HP=$(sed -n 's/^pid=//p' "$LV_SERVICES_DIR/alpha/held.launch" 2>/dev/null)
out=$(svc "$P" start held 2>&1); ck "a launcher that leaves no beacon still refuses a second start" "$?" "6"
out=$(svc "$P" stop held 2>&1); ck "and stop: signal reaches it by its launch pid" "$?" "0"
wait_for 3 bash -c "! kill -0 ${HP:-0} 2>/dev/null"
kill -0 "${HP:-0}" 2>/dev/null && bad "the beaconless launcher is stopped" || ok "the beaconless launcher is stopped"
n_open=$(wc -l < "$FIX/opened")
out=$(svc "$P" start refuses 2>&1); rc=$?
ck "a start that dies at once exits 8" "$rc" "8"
has "and shows the end of its log" "$out" "no key for you"
ck "and opens no window" "$(wc -l < "$FIX/opened")" "$n_open"
printf '#!/usr/bin/env bash\nexit 1\n' > "$FIX/opener-fails"; chmod +x "$FIX/opener-fails"
out=$(LV_SERVICES_OPENER="$FIX/opener-fails" svc "$P" start held 2>&1); rc=$?
ck "a window that cannot open does not fail a start that runs" "$rc" "0"
has "and says how to follow it" "$out" "tail -F"
svc "$P" stop held >/dev/null 2>&1
svc "$P" start detaches >/dev/null 2>&1
ck "window: false keeps a signal-stopped start in this terminal" "$(cat "$MAIN/detached.txt" 2>/dev/null)" "detached"
[ -f "$LV_SERVICES_DIR/alpha/detaches.launch" ] && bad "window: false records no launch" || ok "window: false records no launch"
cp "$FIX/levain.yml.orig" "$P/levain.yml"
svc "$P" console >/dev/null 2>&1
has "console opens the project's own board" "$(tail -1 "$FIX/opened")" "tools/board.sh"

echo "── records that outlive what they name ──"
live; D=$LAST; (cd "$MAIN" && "$SVC" beacon up worker --pid "$D"); kill "$D"; wait "$D" 2>/dev/null
svc "$P" status >/dev/null
ck "a dead pid's record is removed by status" "$(ls "$LV_SERVICES_DIR/alpha" | grep -c "worker.$D.rec")" "0"
(cd "$MAIN" && "$SVC" beacon up web --detached)
ck "a detached record goes once its probe says down" "$(svc "$P" status | awk -F'\t' '$1=="web"{print $2 $4}'; ls "$LV_SERVICES_DIR/alpha" | grep -c '^web\.0')" "down-
0"

echo "── the rack's view ──"
mkdir -p "$P/scripts"
printf '#!/usr/bin/env bash\nn=$1; shift; exec "%s/$n" "$@"\n' "$SCRIPTS" > "$P/scripts/lv-exec.sh"
chmod +x "$P/scripts/lv-exec.sh"
live; W2=$LAST; (cd "$FEAT" && "$SVC" beacon up worker --pid "$W2")
export LV_DEPLOYMENTS="$FIX/deployments.txt" LV_BOARD_CACHE="$FIX/cache" LV_DORMANT_STATE="$FIX/dormant" LV_RACK_LIB=1
printf '%s\n' "$P" "$FIX/no-harness" > "$LV_DEPLOYMENTS"
mkdir -p "$FIX/no-harness"
# shellcheck disable=SC1090
source "$BOARD"
sv_collect
ck "every service of every project with a harness" "${#SV_ID[@]}" "4"
table=$(sv_table)
has "a worker off main shows as its branch, flagged" "$table" "PLN-9-x ⚠"
has "a down service shows down" "$(grep ' web ' <<< "$table")" "down"
ck "the board's services cell: declared, then distinct ids up" "$(sv_counts "$P")" "4 1"
ck "a project with no services: block declares none" "$(sv_counts "$FIX/no-harness")" "0 0"
ck "status ends in the url: health:'s origin" "$(svc "$P" status | awk -F'\t' '$1=="web"{print $10}')" "http://127.0.0.1:9/"
ck "url: wins over the origin" "$(svc "$P" status | awk -F'\t' '$1=="worker"{print $10; exit}')" "http://worker.test/queue"
ck "and a service with neither has none" "$(svc "$P" status | awk -F'\t' '$1=="probe"{print $10}')" "-"
B2="$FIX/beta"; mkdir -p "$B2"
printf 'project_slug: beta\nservices:\n  site:\n    start: "true"\n    health: "http://beta.test/"\n  other:\n    start: "true"\n' > "$B2/levain.yml"
printf '#!/usr/bin/env bash\ncase "$*" in *beta.test*) printf 302 ;; *) printf 000 ;; esac\n' > "$FIX/bin/curl"; chmod +x "$FIX/bin/curl"
ck "a service up by health: with no beacon counts on the grid" "$(PATH="$FIX/bin:$PATH" sv_counts "$B2")" "2 1"
SVC_KEY=(); SVC_VAL=()
rm -f "$FIX/bin/curl"
sv_collect "$P"
out=$(printf '\n\x1b' | LV_CLIPBOARD="tee $FIX/clip" services_screen "$P" 2>&1)
ck "enter copies the selected service's url" "$(cat "$FIX/clip" 2>/dev/null)" "${SV_URL[0]}"
has "and says so" "$out" "copied"
has "the screen has a url column" "$out" "URL"
sv_collect "$P"
ck "a services cell scopes the list to its project" "${#SV_ID[@]}" "4"
sv_collect "$FIX/no-harness"
ck "and a project with none lists nothing" "${#SV_ID[@]}" "0"
out=$(printf '\x1b' | services_screen "$P" 2>&1)
has "the scoped screen names its project" "$out" "SERVICES — alpha"
has "and offers widening to every project" "$out" "v all projects"
has "ROW_LABELS puts services under the cursor" " ${ROW_LABELS[*]} " " services "

echo "── z: making a project dormant stops its daemon first ──"
mkdir -p "$P/.claude/orchestrator"
live; DM=$LAST; echo "$DM" > "$P/.claude/orchestrator/daemon.pid"
hx() { kill "$(cat "$P/.claude/orchestrator/daemon.pid")"; }
out=$(stop_and_sleep "$P"); rc=$?; wait "$DM" 2>/dev/null
ck "stop_and_sleep succeeds" "$rc" "0"
kill -0 "$DM" 2>/dev/null && bad "the daemon is stopped" || ok "the daemon is stopped"
ck "and the project is dormant" "$(dormant_state "$P")" "dormant"
set_dormant "$P" off >/dev/null
live; DM=$LAST; echo "$DM" > "$P/.claude/orchestrator/daemon.pid"
hx() { :; }; wait_until_stopped() { return 1; }
out=$(stop_and_sleep "$P"); rc=$?
ck "a daemon that will not stop leaves it on (exit 3)" "$rc" "3"
ck "still not dormant" "$(is_dormant "$P" && echo dormant || echo on)" "on"
rm -f "$P/.claude/orchestrator/daemon.pid"

out=$(LV_RACK_LIB= bash "$BOARD" --services --plain </dev/null 2>&1)
has "--services prints the table" "$out" "PROJECT"
has "--services lists the project" "$out" "alpha"

echo
[ "$fails" -eq 0 ] && { echo "services: all passed"; exit 0; }
echo "services: $fails failed"; exit 1
