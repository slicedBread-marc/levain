#!/usr/bin/env bash
# lv-suite-wait.sh <handle> [--timeout <seconds>]
#
# Waits for a suite started by `lv-suite-run.sh --detach` and reports its
# verdict — or says, truthfully, that it is still running.
#
# WHY THIS EXISTS
#
# A foreground call is capped at 10 minutes and a real suite can take longer,
# so an unattended promotion worker has no single call it can wait in. Left to
# improvise, one backgrounded the suite and ended: client-a's WFI-255, a
# DEPLOY worker that merged `release` into `main`, wrote "Full test suite
# running (expected ~13 min)" and "Awaiting test results", then exited rc=0
# sixty seconds later, leaving local `main` merged on a suite that was red.
#
# This is the shape that works. Each call blocks for a BOUNDED slice — well
# under the cap — and exits 3 if the suite has not finished. The caller loops
# on 3. Every iteration is a tool call, so the session keeps producing output
# and stays alive, and no verdict is ever asserted that no one waited for.
#
#   <handle>              the SUITE_LOG / SUITE_HANDLE path --detach printed
#   --timeout <seconds>   how long THIS call waits, in wall-clock seconds
#                         (default 540 = 9 minutes)
#
# Exit 0 the suite passed, 1 it failed, 2 the handle names nothing, 3 it is
# still running, or still queued for a suite slot (SUITE_RESULT=queued …,
# LVI-070) — CALL AGAIN. 3 is not a failure and not a pass; a caller that
# treats it as either is the bug this script exists to make impossible.

set -uo pipefail

handle="${1:-}"
[ -n "$handle" ] && shift
timeout=540

while [ $# -gt 0 ]; do
  case "$1" in
    --timeout) timeout="${2:-540}"; shift 2 ;;
    -h|--help) sed -n '2,/^$/p' "$0"; exit 0 ;;
    *) echo "lv-suite-wait.sh: unknown option '$1'" >&2; exit 2 ;;
  esac
done

if [ -z "$handle" ]; then
  echo "Usage: lv-suite-wait.sh <handle> [--timeout <seconds>]" >&2
  exit 2
fi

status="$handle.status"

# The log itself is written the moment the child starts, so an absent log means
# the handle is wrong — a different mistake from "not finished yet", and worth
# separating: waiting 9 minutes on a typo is 9 minutes of nothing.
if [ ! -f "$handle" ] && [ ! -f "$status" ]; then
  echo "Error: no suite run at '$handle' — neither the log nor its status file exists." >&2
  echo "       The handle is the SUITE_LOG path that 'lv-suite-run.sh --detach' printed." >&2
  exit 2
fi

# The slice is measured in WALL-CLOCK seconds, not counted sleep iterations
# (a client's LVI-043). `sleep` does not advance while the host is asleep, so
# a Mac that dropped into idle sleep mid-wait kept counting from where it
# stopped, and a --timeout 200 call ran past the 600s Bash cap and was
# backgrounded. Reading the clock each pass means the first pass after a wake
# ends the slice.
#
# And while this call waits, the host is asked not to idle-sleep: a suite left
# running on a sleeping Mac makes no progress either. `caffeinate -i -w $$`
# holds an idle-sleep assertion only for this process's lifetime, so it ends
# with the call — no leaked keep-awake. Absent off macOS; best-effort.
if command -v caffeinate >/dev/null 2>&1 && [ -z "${LV_SUITE_WAIT_NO_CAFFEINATE:-}" ]; then
  caffeinate -i -w $$ >/dev/null 2>&1 &
fi

started=$(date +%s)
deadline=$((started + timeout))
waited=0
while [ ! -f "$status" ]; do
  now=$(date +%s)
  waited=$((now - started))
  [ "$now" -ge "$deadline" ] && break
  left=$((deadline - now))
  [ "$left" -gt 5 ] && left=5
  sleep "$left"
done

if [ ! -f "$status" ] && [ -f "$handle.queued" ]; then
  # Waiting for a machine-wide suite slot (a client's LVI-070): not started,
  # so not "running", and its queue time is not part of the run. Still exit 3.
  echo "SUITE_LOG=$handle"
  echo "SUITE_RESULT=queued ($(sed -n 's/^SUITE_QUEUED=//p' "$handle.queued" | head -1); ${waited}s waited in this call)"
  echo "Queued for a suite slot. Call lv-suite-wait.sh $handle again — do not report a result."
  exit 3
fi
if [ ! -f "$status" ]; then
  echo "SUITE_LOG=$handle"
  echo "SUITE_RESULT=running (${waited}s waited in this call, no verdict yet)"
  echo "Still running. Call lv-suite-wait.sh $handle again — do not report a result."
  # Last few lines, so a caller can see it is alive rather than wedged.
  tail -3 "$handle" 2>/dev/null | sed 's/^/  | /'
  exit 3
fi

# The verdict reached a caller. Recorded, because the opposite — a suite that
# finished and whose verdict nobody ever collected — is otherwise invisible,
# and it is the shape three promotion workers failed in across five days
# (WFI-255, WFI-265, WFI-266). lv-suite-receipts.sh --abandoned reads this.
# Best-effort: a read-only log directory must not turn a verdict into an error.
printf 'READ_AT=%s\nREAD_BY_PID=%s\n' \
  "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$PPID" > "$status.read" 2>/dev/null || true

cat "$status"
grep -q '^SUITE_RESULT=pass' "$status" && exit 0
exit 1
