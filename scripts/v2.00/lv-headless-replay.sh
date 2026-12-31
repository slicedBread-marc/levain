#!/usr/bin/env bash
# lv-headless-replay.sh <PLN-ID> [N...] [--no-save]
#
# Replays a plan's saved headless checks (plans/PLN-NNN-<slug>/headless/
# c<N>.json, written by lv-headless-run.sh) against the app on $FEATURE_PORT,
# and updates each file's verdict, build and output (a client's LVI-061).
# With no N, every saved check is replayed, in criterion order.
#
# /lv-accept step 6 and an lv-test rerun after a fix cycle replay first, and
# write a new check only for a criterion with no file, or one whose replay
# still prints ERROR. A client's accepting session rewrote from scratch what
# lv-test had already attempted two days earlier.
#
# The saved URLs carry the port of the run that wrote them; every
# http://localhost:<port> and http://127.0.0.1:<port> in the arguments, where
# <port> is the app's own (never a sign-in server's), is pointed at $FEATURE_PORT before the run. The account is the saved one.
# A screenshot replays as CAPTURED: Read it and record the verdict with
# `lv-headless-run.sh <PLN-ID> <N> --judge PASS|FAIL`.
#
# --no-save replays without touching the files (lv-regress.sh's release-tip
# replay, LVI-066): same runs, same lines, nothing written.
#
# Output: each check's own output, then one line per criterion:
#   REPLAY c<N> <verdict line>
#
# Exit 0 every replay PASS (or CAPTURED), 1 any FAIL, 2 any ERROR and no
# FAIL, 3 nothing saved to replay, 64 usage (no FEATURE_PORT, unknown plan).

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lv-orch-lib.sh
source "$SELF_DIR/lv-orch-lib.sh"

case "${1:-}" in -h|--help) sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;; esac
plan_id=$(printf '%s' "${1:-}" | grep -oE "($LV_PLN_RE)-[0-9]+" || true)
[ -n "$plan_id" ] || { echo "Usage: $0 <PLN-ID> [N...]" >&2; exit 64; }
shift
[ -n "${FEATURE_PORT:-}" ] || { echo "lv-headless-replay: FEATURE_PORT is not set — bring the app up with lv-docker-up.sh first" >&2; exit 64; }

ROOT="$(wf_develop_root)"
slug=$(wf_registry_field "$plan_id" slug "$ROOT/plans/REGISTRY.md")
[ -n "$slug" ] || { echo "lv-headless-replay: $plan_id is not in the registry" >&2; exit 64; }
DIR="$ROOT/plans/$plan_id-$slug/headless"

no_save=0; wanted=()
for a in "$@"; do
  case "$a" in --no-save) no_save=1 ;; *) wanted+=("$a") ;; esac
done
if [ ${#wanted[@]} -eq 0 ]; then
  while IFS= read -r f; do wanted+=("$f"); done < <(ls "$DIR" 2>/dev/null | sed -n 's/^c\([0-9][0-9]*\)\.json$/\1/p' | sort -n)
fi
[ ${#wanted[@]} -gt 0 ] || { echo "lv-headless-replay: nothing saved for $plan_id ($DIR)" >&2; exit 3; }

field() { sed -n "s/^  \"$2\": \"\(.*\)\",\{0,1\}\$/\1/p" "$1" 2>/dev/null | head -1; }

any_fail=false; any_error=false; replayed=0
for n in ${wanted[@]+"${wanted[@]}"}; do
  f="$DIR/c$n.json"
  if [ ! -f "$f" ]; then
    echo "REPLAY c$n ERROR no saved check (plans/$plan_id-$slug/headless/c$n.json)"
    any_error=true; continue
  fi
  runner=$(field "$f" runner)
  account=$(field "$f" account)
  gap=$(field "$f" verbGap)
  # The args array, NUL-separated: node is what every replay runs on anyway.
  args=()
  while IFS= read -r -d '' a; do args+=("$a"); done < <(node -e '
    const j = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
    for (const a of j.args || []) process.stdout.write(String(a) + "\0");' "$f" 2>/dev/null)
  # Only the app's own port moves: a sign-in server on another local port is
  # another app, and pointing it at this one broke every check that signs in
  # (a client's LVI-067). The port is recorded as appPort; a file saved before
  # that has the app's in its first URL, the page the check opens.
  app_port=$(field "$f" appPort)
  [ -n "$app_port" ] || app_port=$(printf '%s\n' ${args[@]+"${args[@]}"} \
    | grep -oE 'https?://(localhost|127\.0\.0\.1):[0-9]+' | head -1 | sed 's/.*://')
  for i in "${!args[@]}"; do
    [ -n "$app_port" ] || break
    args[$i]=$(printf '%s' "${args[$i]}" | sed -E "s#(https?://(localhost|127\.0\.0\.1)):$app_port([^0-9]|\$)#\1:$FEATURE_PORT\3#g")
  done
  if [ "$runner" = mjs ]; then
    [ -f "$DIR/c$n.mjs" ] || { echo "REPLAY c$n ERROR c$n.mjs is missing beside c$n.json"; any_error=true; continue; }
    args[0]="$DIR/c$n.mjs"
    out=$(LV_HEADLESS_NO_SAVE=$no_save "$SELF_DIR/lv-headless-run.sh" "$plan_id" "$n" --account "$account" --verb-gap "${gap:-recorded before verb-gap was required}" mjs "${args[@]}" 2>/dev/null)
  else
    out=$(LV_HEADLESS_NO_SAVE=$no_save "$SELF_DIR/lv-headless-run.sh" "$plan_id" "$n" --account "$account" "$runner" ${args[@]+"${args[@]}"} 2>/dev/null)
  fi
  rc=$?
  [ -n "$out" ] && printf '%s\n' "$out"
  replayed=$((replayed + 1))
  if [ "$no_save" = 1 ]; then
    line=$(printf '%s\n' "$out" | grep -E '^(PASS|FAIL|ERROR|OK)( |$)' | tail -1)
    echo "REPLAY c$n ${line:-ERROR (exit $rc, no verdict line)}"
  else
    echo "REPLAY c$n $(field "$f" output)"
  fi
  case "$rc" in 0) ;; 1) any_fail=true ;; *) any_error=true ;; esac
done

$any_fail && exit 1
$any_error && exit 2
exit 0
