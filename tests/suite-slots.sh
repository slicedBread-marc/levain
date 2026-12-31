#!/usr/bin/env bash
# suite-slots.sh — lv-suite-run.sh's machine-wide suite slots (a client's LVI-070).
#
# Several full suites at once on one machine took a ~7-minute suite to 30-60
# minutes and failed runs on host-start timeouts. A full suite now waits for a
# slot under $XDG_CACHE_HOME/levain/suite-slots. These tests run stubbed suites
# that record when they start and end, and prove: two full suites serialise, a
# filtered one does not queue behind it but takes a scoped slot (LVI-081),
# a dead holder is reclaimed, deploy jumps the
# queue, and a detached run waiting for its slot reads as `queued`.
#
# Usage: ./tests/suite-slots.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PASS=0
FAIL=0
TEST_DIR=$(mktemp -d)
trap 'rm -rf "$TEST_DIR"' EXIT

ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want [$2], got [$3]"; fi; }
has() { if grep -qE -- "$3" <<< "$2"; then ok "$1"; else bad "$1" "no /$3/ in: $2"; fi; }
hasnt() { if grep -qE -- "$3" <<< "$2"; then bad "$1" "unexpected /$3/ in: $2"; else ok "$1"; fi; }
section() { echo ""; echo "── $1"; }

SD="$TEST_DIR/scripts"
cp -R "${LV_TEST_SCRIPT_DIR:-$REPO_ROOT/scripts/v2.00}" "$SD"
RUN="$SD/lv-suite-run.sh"
WAIT="$SD/lv-suite-wait.sh"

export XDG_CACHE_HOME="$TEST_DIR/cache"
export LV_OPERATOR_CONFIG="$TEST_DIR/operator.yml"
export LV_SUITE_SLOT_POLL=0.2
export LV_SUITE_QUEUE_NOTICE=1
export LV_SUITE_WAIT_NO_CAFFEINATE=1
unset LV_SUITE_SLOTS LV_SUITE_SCOPED_SLOTS LV_UNATTENDED LV_SUITE_ATTENDED_MAX_WAIT LV_MACHINE_MAX_LOAD LV_MACHINE_LOAD
SLOTS="$XDG_CACHE_HOME/levain/suite-slots"
SSLOTS="$XDG_CACHE_HOME/levain/suite-slots-scoped"
EV="$TEST_DIR/events"
: > "$EV"

R="$TEST_DIR/repo"
git init -q "$R"
cd "$R" || exit 1
git config user.email t@t.com; git config user.name T
printf '.claude/\n' > .gitignore
mkdir -p .claude; echo "16.0.0" > .claude/workflow-version
cat > levain.yml <<EOF
project_slug: fixture
test_command: "echo start \$TAG >> $EV; sleep \${HOLD:-1}; echo end \$TAG >> $EV; echo 5 total"
test_exclude_e2e: "--filtered"
suiteToolchain:
  - "echo tc"
EOF
git add -A && git commit -q -m base

order() { awk '{ printf "%s%s ", $1, $2 }' "$EV" | sed 's/ $//'; }
wait_slot() {   # wait until somebody holds a slot
  local i
  for i in $(seq 1 50); do ls "$SLOTS"/slot-*/info >/dev/null 2>&1 && return 0; sleep 0.1; done
  return 1
}

# ═══════════════════════════════════════════════════════════════════════
section "Two full suites serialise behind one slot"

TAG=A HOLD=2 "$RUN" --label release --no-reuse > "$TEST_DIR/a.out" 2>&1 &
pa=$!
wait_slot || bad "A never took a slot"
has "the slot names its holder's project and stage" "$(cat "$SLOTS"/slot-*/info)" "project=fixture"
out=$(TAG=B HOLD=0 "$RUN" --label implement-PLN-1 --no-reuse 2>&1); rc=$?
wait "$pa"
assert_eq "both pass" "0" "$rc"
assert_eq "B starts only after A ends" "startA endA startB endB" "$(order)"
has "the waiter says whom it is behind" "$out" "SUITE_QUEUED behind fixture release since "
has "the receipt records the wait" "$out" "^SUITE_QUEUED=[0-9]+$"
has "and so does the log" "$(cat "$(sed -n 's/^SUITE_LOG=//p' <<< "$out" | tail -1)")" "queued=[0-9]+s"
assert_eq "the receipt's last line is still SUITE_RESULT" "SUITE_RESULT=pass (exit 0)" "$(tail -1 <<< "$out")"
assert_eq "both slots and queue entries are given back" "" "$(ls "$SLOTS"/slot-* "$SLOTS"/queue/* 2>/dev/null)"

# ═══════════════════════════════════════════════════════════════════════
section "A filtered run does not queue behind a full one"

: > "$EV"
TAG=A HOLD=2 "$RUN" --label release --no-reuse > /dev/null 2>&1 &
pa=$!
wait_slot
out=$(TAG=F HOLD=0 "$RUN" --label verify-PLN-1 --exclude-e2e --no-reuse 2>&1)
wait "$pa"
assert_eq "the filtered run finishes while the full one holds the slot" "startA startF endF endA" "$(order)"
hasnt "and never says it queued" "$out" "SUITE_QUEUED behind"
has "it took a scoped slot instead (LVI-081)" "$out" "slot: +queued=[0-9]+s \(slot [0-9]+ of [0-9]+ scoped\)"
assert_eq "and gave it back" "" "$(ls "$SSLOTS"/slot-* "$SSLOTS"/queue/* 2>/dev/null)"

# ═══════════════════════════════════════════════════════════════════════
section "Filtered runs are bounded by the scoped pool (LVI-081)"

: > "$EV"
wait_sslot() { local _; for _ in $(seq 1 50); do ls "$SSLOTS"/slot-*/info >/dev/null 2>&1 && return 0; sleep 0.1; done; return 1; }
LV_UNATTENDED=1 LV_SUITE_SCOPED_SLOTS=1 TAG=F1 HOLD=2 "$RUN" --label implement-PLN-1 --exclude-e2e --no-reuse > /dev/null 2>&1 &
pf=$!
wait_sslot || bad "F1 never took a scoped slot"
out=$(LV_UNATTENDED=1 LV_SUITE_SCOPED_SLOTS=1 TAG=F2 HOLD=0 "$RUN" --label implement-PLN-2 --exclude-e2e --no-reuse 2>&1)
wait "$pf"
assert_eq "an unattended filtered run waits for the scoped slot" "startF1 endF1 startF2 endF2" "$(order)"
has "and says whom it is behind" "$out" "SUITE_QUEUED behind fixture implement-PLN-1"

: > "$EV"
LV_UNATTENDED=1 LV_SUITE_SCOPED_SLOTS=1 TAG=F1 HOLD=3 "$RUN" --label implement-PLN-1 --exclude-e2e --no-reuse > /dev/null 2>&1 &
pf=$!
wait_sslot
out=$(LV_SUITE_SCOPED_SLOTS=1 LV_SUITE_ATTENDED_MAX_WAIT=1 TAG=H HOLD=0 "$RUN" --label verify-PLN-3 --exclude-e2e --no-reuse 2>&1); rc=$?
wait "$pf"
assert_eq "an attended one runs anyway once its wait is up" "0:startF1 startH endH endF1" "$rc:$(order)"
has "with a warning" "$out" "WARNING — attended run waited [0-9]+s for a scoped slot"
assert_eq "and leaves no queue entry behind" "" "$(ls "$SSLOTS"/queue/* 2>/dev/null)"

# ═══════════════════════════════════════════════════════════════════════
section "A slot whose pid is dead is reclaimed"

: > "$EV"
sleep 0 & dead=$!; wait "$dead"
mkdir -p "$SLOTS/slot-0"
printf 'pid=%s\nproject=gone\nstage=deploy\nstarted=2026-01-01T00:00:00Z\n' "$dead" > "$SLOTS/slot-0/info"
start=$(date +%s)
out=$(TAG=C HOLD=0 "$RUN" --label release --no-reuse 2>&1); rc=$?
assert_eq "it runs at once" "0:yes" "$rc:$([ $(( $(date +%s) - start )) -lt 5 ] && echo yes || echo no)"
hasnt "without queueing behind the dead holder" "$out" "SUITE_QUEUED behind gone"

# ═══════════════════════════════════════════════════════════════════════
section "Deploy jumps the queue; within a class, first come first served"

: > "$EV"
TAG=A HOLD=3 "$RUN" --label release --no-reuse > /dev/null 2>&1 &
pa=$!
wait_slot
TAG=T HOLD=0 "$RUN" --label test-PLN-2 --no-reuse > /dev/null 2>&1 &
pt=$!
sleep 1.1
TAG=D HOLD=0 "$RUN" --label deploy --no-reuse > /dev/null 2>&1 &
pd=$!
wait "$pa" "$pt" "$pd"
assert_eq "deploy, queued later, runs before the earlier test suite" "startA endA startD endD startT endT" "$(order)"

# ═══════════════════════════════════════════════════════════════════════
section "A detached run waiting for its slot reads as queued"

: > "$EV"
TAG=A HOLD=3 "$RUN" --label release --no-reuse > /dev/null 2>&1 &
pa=$!
wait_slot
h=$(TAG=Q HOLD=0 "$RUN" --label deploy --no-reuse --detach 2>&1 | sed -n 's/^SUITE_HANDLE=//p' | head -1)
sleep 1
out=$("$WAIT" "$h" --timeout 0 2>&1); rc=$?
assert_eq "wait exits 3, still not finished" "3" "$rc"
has "and says queued, not running" "$out" "^SUITE_RESULT=queued \(behind fixture release"
wait "$pa"
out=$("$WAIT" "$h" --timeout 20 2>&1); rc=$?
assert_eq "then it runs and passes" "0" "$rc"
has "its status records the queue time" "$out" "^SUITE_QUEUED=[0-9]+$"

# ═══════════════════════════════════════════════════════════════════════
section "A suite that dies in the queue never ran, and says so (a client's LVI-003)"

# A reboot ended about twenty queued suites; each was reported as a red suite.
queued_run() {   # sets $h and $qpid: a detached run waiting behind A
  h=$(TAG=Q HOLD=0 "$RUN" --label implement-PLN-3 --no-reuse --detach 2>&1 | sed -n 's/^SUITE_HANDLE=//p' | head -1)
  for _ in $(seq 1 50); do [ -f "$h.queued" ] && break; sleep 0.1; done
  qpid=$(sed -n 's/^SUITE_PID=//p' "$h.meta" | tail -1)
}
: > "$EV"
TAG=A HOLD=6 "$RUN" --label release --no-reuse > /dev/null 2>&1 &
pa=$!
wait_slot
queued_run
kill -TERM "$qpid"
for _ in $(seq 1 30); do [ -f "$h.status" ] && break; sleep 0.1; done
out=$("$WAIT" "$h" --timeout 0 2>&1); rc=$?
assert_eq "TERM while queued: exit 1, never a pass" "1" "$rc"
has "…it says it never ran" "$out" "^SUITE_RESULT=fail \(never ran"
has "…and is inconclusive, so no deploy memo records it" "$out" "^SUITE_INCONCLUSIVE=1$"
queued_run
kill -KILL "$qpid"; sleep 0.3
out=$("$WAIT" "$h" --timeout 0 2>&1); rc=$?
assert_eq "KILL while queued leaves no verdict; the wait gives one, exit 1" "1" "$rc"
has "…never ran, not queued for ever" "$out" "^SUITE_RESULT=fail \(never ran"
hasnt "…and neither run started a test" "$(cat "$EV")" "Q"
wait "$pa"

h=$(TAG=K HOLD=5 "$RUN" --label release --no-reuse --detach 2>&1 | sed -n 's/^SUITE_HANDLE=//p' | head -1)
for _ in $(seq 1 50); do grep -q "start K" "$EV" && break; sleep 0.1; done
out=$("$WAIT" "$h" --timeout 0 2>&1); rc=$?
assert_eq "a live run is still running" "3" "$rc"
kill -KILL "$(sed -n 's/^SUITE_PID=//p' "$h.meta" | tail -1)"; sleep 0.3
out=$("$WAIT" "$h" --timeout 0 2>&1); rc=$?
assert_eq "KILL mid-run: exit 1" "1" "$rc"
has "…died before it finished" "$out" "^SUITE_RESULT=fail \(the suite process died"
hasnt "…which is not 'never ran'" "$out" "never ran"

# ═══════════════════════════════════════════════════════════════════════
section "Slot count: LV_SUITE_SLOTS, then the operator's suite.slots"

# shellcheck source=/dev/null
( cd "$R" && source "$SD/lv-orch-lib.sh"
  printf 'suite:\n  slots: 3\n' > "$LV_OPERATOR_CONFIG"
  echo "op=$(wf_slot_count) env=$(LV_SUITE_SLOTS=2 wf_slot_count)"
  rm -f "$LV_OPERATOR_CONFIG"
  echo "default=$(wf_slot_count)" ) > "$TEST_DIR/count.out"
assert_eq "operator config, env override, default" "op=3 env=2 default=1" "$(tr '\n' ' ' < "$TEST_DIR/count.out" | sed 's/ $//')"

( cd "$R" && source "$SD/lv-orch-lib.sh"
  printf 'suite:\n  scopedSlots: 5\n' > "$LV_OPERATOR_CONFIG"
  echo "op=$(wf_slot_count scoped) env=$(LV_SUITE_SCOPED_SLOTS=3 wf_slot_count scoped)"
  rm -f "$LV_OPERATOR_CONFIG"
  c=$(getconf _NPROCESSORS_ONLN); d=$((c / 4)); [ "$d" -ge 2 ] || d=2
  [ "$(wf_slot_count scoped)" = "$d" ] && echo "default=ok" || echo "default=$(wf_slot_count scoped)/$d" ) > "$TEST_DIR/scount.out"
assert_eq "scoped: operator config, env override, max(2, cores/4)" "op=5 env=3 default=ok" "$(tr '\n' ' ' < "$TEST_DIR/scount.out" | sed 's/ $//')"

# ═══════════════════════════════════════════════════════════════════════
section "A filter naming every test project takes a full slot (LVI-111)"

D="$TEST_DIR/dn"
git init -q "$D"; cd "$D" || exit 1
git config user.email t@t.com; git config user.name T
printf '.claude/\n' > .gitignore
mkdir -p .claude src/App tests/App.Tests bin; echo "16.0.0" > .claude/workflow-version
echo '<Project Sdk="Microsoft.NET.Sdk.Web"/>' > src/App/App.csproj
echo '<Project><PackageReference Include="xunit" /></Project>' > tests/App.Tests/App.Tests.csproj
printf '#!/bin/sh\necho "cores=$DOTNET_PROCESSOR_COUNT"\necho "Passed: 5"\n' > bin/dotnet; chmod +x bin/dotnet
printf 'project_slug: dn\ntest_command: "dotnet test App.slnx"\nsuiteToolchain:\n  - "echo tc"\n' > levain.yml
git add -A && git commit -q -m base
dn() { PATH="$D/bin:$PATH" "$RUN" --label verify-PLN-9 --no-reuse --extra-args "$1" 2>&1; }

out=$(dn "--filter 'FullyQualifiedName~App.Tests'")
has "the only test project named: a full slot" "$out" "slot 0 of 1\)"
has "…and the log says why" "$out" "names every test project"
hasnt "a class in it stays scoped" "$(dn "--filter 'FullyQualifiedName~App.Tests.HomeTests'")" "slot 0 of 1\)"
has "…in the scoped pool" "$(dn "--filter 'FullyQualifiedName~HomeTests'")" "scoped\)"
has "an exclusion stays scoped" "$(dn "--filter 'FullyQualifiedName~App.Tests&FullyQualifiedName!~E2E'")" "scoped\)"
has "the MTP form counts too" "$(dn '--filter-class "*App.Tests*" --ignore-exit-code 8')" "slot 0 of 1\)"
mkdir -p tests/Core.Specs; echo '<Project><PackageReference Include="Microsoft.NET.Test.Sdk" /></Project>' > tests/Core.Specs/Core.Specs.csproj
git add -A && git commit -q -m second
has "one of two test projects stays scoped" "$(dn "--filter 'FullyQualifiedName~App.Tests'")" "scoped\)"
has "both named: a full slot" "$(dn "--filter 'FullyQualifiedName~App.Tests|FullyQualifiedName~Core.Specs'")" "slot 0 of 1\)"

# ═══════════════════════════════════════════════════════════════════════
section "suite.cores caps one run (LVI-111)"

unset DOTNET_PROCESSOR_COUNT LV_SUITE_CORES
F="--filter 'FullyQualifiedName~HomeTests'"
has "unset: no cap" "$(dn "$F")" "^cores=$"
printf 'suite:\n  cores: 3\n' > "$LV_OPERATOR_CONFIG"
has "the operator's cap reaches dotnet" "$(dn "$F")" "^cores=3$"
has "LV_SUITE_CORES overrides it" "$(LV_SUITE_CORES=2 dn "$F")" "^cores=2$"
has "a lower count already set wins" "$(DOTNET_PROCESSOR_COUNT=1 dn "$F")" "^cores=1$"
printf 'suite:\n  cores: lots\n' > "$LV_OPERATOR_CONFIG"
has "a value that is not a number is ignored" "$(dn "$F")" "^cores=$"
rm -f "$LV_OPERATOR_CONFIG"

# ═══════════════════════════════════════════════════════════════════════
section "Past the load limit no suite starts beside another (LVI-112)"

cd "$R" || exit 1
# K's runner was killed above and its test sleeps on: on a fast machine its end
# landed in this section's events (the coordinator's LVI-121).
for _ in $(seq 1 100); do grep -q 'end K' "$EV" && break; sleep 0.1; done
export LV_SUITE_SLOTS=2 LV_MACHINE_MAX_LOAD=18
: > "$EV"
has "alone, a suite starts whatever the load" "$(LV_MACHINE_LOAD=40 TAG=A HOLD=0 "$RUN" --label release --no-reuse 2>&1)" "slot 0 of 2"
pair() {   # pair <load> — B starts while A holds a slot
  : > "$EV"
  TAG=A HOLD=3 LV_MACHINE_LOAD=1 "$RUN" --label release --no-reuse > "$TEST_DIR/a.out" 2>&1 &
  pa=$!
  for _ in $(seq 1 100); do grep -q 'start A' "$EV" && break; sleep 0.1; done
  out=$(LV_MACHINE_LOAD="$1" TAG=B HOLD=0 "$RUN" --label implement-PLN-1 --no-reuse 2>&1)
  wait "$pa"
}
pair 40
assert_eq "overloaded: the second waits though a slot is free" "startA endA startB endB" "$(order)"
has "…and says why" "$out" "SUITE_QUEUED behind .*machine load is 40, past the limit of 18"
pair 5
assert_eq "not overloaded: the two overlap" "startA startB endB endA" "$(order)"
unset LV_SUITE_SLOTS LV_MACHINE_MAX_LOAD

echo ""
echo "suite-slots: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
