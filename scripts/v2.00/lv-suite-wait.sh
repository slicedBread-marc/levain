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
#   --park                a worker the daemon spawned parks instead of waiting
#                         (a client's LVI-073, below)
#
# Exit 0 the suite passed, 1 it failed, 2 the handle names nothing, 3 it is
# still running, or still queued for a suite slot (SUITE_RESULT=queued …,
# LVI-070) — CALL AGAIN. 3 is not a failure and not a pass; a caller that
# treats it as either is the bug this script exists to make impossible.
# 4 (--park only) SUITE_PARKED: end the turn now and exit cleanly.
#
# A suite whose process is gone without leaving a verdict (kill -9, a power
# cut) is given one here, from the SUITE_PID its .meta records: exit 1, and
# "never ran" when it was still queued for a slot (a client's LVI-003).
# Otherwise it would read as queued or running for ever.
#
# PARKING (a client's LVI-073)
#
# A 30-60 minute suite waited for in 9-minute slices keeps a model session
# alive and re-prompting for the whole run. A worker the daemon spawned in the
# background (lv-spawn.sh exports LV_WORKER_SESSION, its CLI session id) may
# instead call this with --park: a verdict already in is returned as usual;
# a suite still running or queued writes .claude/orchestrator/parked/
# <num>-<role>.park, prints `SUITE_PARKED <handle>` and exits 4. The worker
# then ends its turn with the item left in its current state. Each daemon
# sweep checks the handle with --timeout 0 (no model) and, on a verdict,
# resumes the same session (`claude -p --resume <session-id>`) with
# "Suite <handle> finished: <SUITE_RESULT line>" — or, if the resume fails,
# starts a fresh worker of the same role with the handle and the receipt.
# Without LV_WORKER_SESSION (attended sessions, drive-one runs) --park is
# ignored and the call waits its slice as before.

set -uo pipefail

handle="${1:-}"
[ -n "$handle" ] && shift
timeout=540
park=false

while [ $# -gt 0 ]; do
  case "$1" in
    --timeout) timeout="${2:-540}"; shift 2 ;;
    --park) park=true; shift ;;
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
# Parked: no wait at all — a verdict already in is returned below; anything
# else is handed to the daemon (LVI-073).
if $park && [ -n "${LV_WORKER_SESSION:-}" ] && [ -n "${LV_ROLE:-}" ] && [ -n "${LV_ARTIFACT:-}" ]; then
  timeout=0
else
  park=false
fi

if ! $park && command -v caffeinate >/dev/null 2>&1 && [ -z "${LV_SUITE_WAIT_NO_CAFFEINATE:-}" ]; then
  caffeinate -i -w $$ >/dev/null 2>&1 &
fi

# suite_gone — the recorded process is not running any more. The command name is
# checked too: after a reboot the pid may belong to something else. No recorded
# pid (a child not yet scheduled) says nothing, so it is not gone.
suite_gone() {
  local pid
  pid=$(sed -n 's/^SUITE_PID=//p' "$handle.meta" 2>/dev/null | tail -1)
  [ -n "$pid" ] || return 1
  kill -0 "$pid" 2>/dev/null || return 0
  command -v ps >/dev/null 2>&1 || return 1
  case "$(ps -ww -o command= -p "$pid" 2>/dev/null)" in *lv-suite-run.sh*|"") return 1 ;; esac
  return 0
}

started=$(date +%s)
deadline=$((started + timeout))
waited=0
while [ ! -f "$status" ]; do
  # The status is looked for again after the process is found gone: a suite
  # writes its verdict and then exits.
  if suite_gone && [ ! -f "$status" ]; then
    if [ -f "$handle.queued" ]; then
      # shellcheck source=lv-orch-lib.sh
      source "$(cd "$(dirname "$0")" && pwd)/lv-orch-lib.sh"
      wf_suite_never_ran "$handle"
      rm -f "$handle.queued"
    else
      printf 'SUITE_LOG=%s\nSUITE_RESULT=fail (the suite process died before it finished — see the log)\n' "$handle" > "$status"
    fi
    break
  fi
  now=$(date +%s)
  waited=$((now - started))
  [ "$now" -ge "$deadline" ] && break
  left=$((deadline - now))
  [ "$left" -gt 5 ] && left=5
  sleep "$left"
done

if [ ! -f "$status" ] && $park; then
  # shellcheck source=lv-orch-lib.sh
  source "$(cd "$(dirname "$0")" && pwd)/lv-orch-lib.sh"
  case "$LV_ARTIFACT" in
    RELEASE|DEPLOY|SECAUDIT) pnum="$LV_ARTIFACT" ;;
    *) pnum=$(printf '%s' "$LV_ARTIFACT" | grep -oE '[0-9]+' | head -1) ;;
  esac
  pdir="$(wf_orch_dir)/parked"; mkdir -p "$pdir"
  # Absolute, so the daemon can check it from the develop checkout.
  case "$handle" in /*) ahandle="$handle" ;; *) ahandle="$(pwd)/$handle" ;; esac
  {
    printf 'PARK_HANDLE=%s\n' "$ahandle"
    printf 'PARK_SESSION=%s\n' "$LV_WORKER_SESSION"
    printf 'PARK_ROLE=%s\n' "$LV_ROLE"
    printf 'PARK_ARTIFACT=%s\n' "$LV_ARTIFACT"
    printf 'PARK_MODEL=%s\n' "${LV_WORKER_MODEL:-}"
    printf 'PARK_AT=%s\n' "$(date +%s)"
  } > "$pdir/$pnum-$LV_ROLE.park"
  wf_event parked "$LV_ARTIFACT" "$LV_ROLE parked on suite $ahandle"
  echo "SUITE_PARKED $ahandle"
  echo "Parked. End your turn now and exit cleanly, with the item left as it is: the daemon checks the suite"
  echo "and resumes this same session with its verdict. Do not wait, poll or report a result."
  exit 4
fi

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
