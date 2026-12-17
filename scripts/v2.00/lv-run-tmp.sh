#!/usr/bin/env bash
# lv-run-tmp.sh — sourced, not run. Gives one run its own temp dir.
# Sourced by lv-orch-lib.sh and by lv-headless-common.sh, which does not load
# the library (a headless run needs no develop root).
#
# WHY (a client's LVI-077). Test runs wrote into the shared $TMPDIR and nothing removed it: a client's
# held ~7 GB in 171k entries (seed databases, *-tests-* dirs, diagnostic
# sockets, ~135k keychain files), and macOS clears it only on reboot. So each
# run's children get TMPDIR, TMP and TEMP pointed at a fresh dir of their own,
# which Path.GetTempPath and os.tmpdir both honour: removed after a pass, kept
# two days after a fail for diagnosis (lv-housekeep.sh sweeps it then).

# wf_run_tmp_make <stage> → a fresh $TMPDIR/lv-run-<stage>-<id>, printed.
wf_run_tmp_make() {
  local base stage
  base="${TMPDIR:-/tmp}"; base="${base%/}"
  stage=$(printf '%s' "$1" | tr -c 'A-Za-z0-9._-' '-' | cut -c1-60)
  mktemp -d "$base/lv-run-$stage-XXXXXX" 2>/dev/null
}

# wf_run_in_tmp <stage> <command…> — run one command in its own temp dir.
# Exit 0 removes it; anything else keeps it and says where, on stderr.
wf_run_in_tmp() {
  local stage="$1" dir rc
  shift
  dir=$(wf_run_tmp_make "$stage") || { "$@"; return; }
  TMPDIR="$dir/" TMP="$dir" TEMP="$dir" "$@"; rc=$?
  if [ "$rc" -eq 0 ]; then
    rm -rf "$dir"
  else
    echo "Temp files of this run are kept for 2 days: $dir" >&2
  fi
  return "$rc"
}
