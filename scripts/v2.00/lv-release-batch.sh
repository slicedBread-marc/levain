#!/usr/bin/env bash
# lv-release-batch.sh --due [--peek] | --status
#
# When the daemon should dispatch a release: as soon as there is something to
# release, or once a batch has gathered. Only WHEN; how a release is built is
# /lv-release's, unchanged.
#
#   --due      exit 0 — dispatch now, and why on stdout; exit 1 — hold, and
#              "next release in Nm (K waiting)" on stdout. Records when each
#              waiting item was first seen, unless --peek (a dry-run sweep,
#              which must leave no trace)
#   --status   the same line for /lv-tray, or nothing when no release is
#              waiting or batching is off. Records nothing
#
# WHY THIS EXISTS (a client's LVI-074)
#
# The daemon dispatched a release the moment one plan completed, and every
# promotion runs the release, deploy and post-merge suites: one client promoted
# about six times in 36 hours, one plan each. Several plans finishing close
# together now ship in one release and pay for one full suite.
#
# levain.yml:
#   release:
#     batchWindowMinutes: 120   # the oldest waiting item's wait, at most
#     batchMax: 4               # or this many waiting, whichever comes first
#
# Dispatch at once, whatever the window:
#   - batchWindowMinutes: 0 (batching off)
#   - a waiting plan that fixes a High or Critical bug
#   - an unfinished release: local release ahead of origin/release
# An explicit /lv-release or `lv-orchestrate.sh RELEASE` never asks this
# script, so it is never held. Every tier batches; a governed project keeps its
# deploy gate, which is downstream of this.
#
# Waiting items are the complete plans a release would carry
# (wf_promotable_plans develop → release); work that names no plan counts as
# one item. An item's wait starts when this script first sees it, in
# .claude/orchestrator/release-batch/. LV_NOW (epoch seconds) stands in for the
# clock in tests.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lv-orch-lib.sh
source "$SELF_DIR/lv-orch-lib.sh"

mode="${1:-}"
case "$mode" in --due|--status) ;; *) echo "Usage: lv-release-batch.sh --due [--peek] | --status" >&2; exit 2 ;; esac
record=false
[ "$mode" = "--due" ] && [ "${2:-}" != "--peek" ] && record=true

ROOT="$(wf_develop_root)"
ST="$(wf_orch_dir)/release-batch"
now="${LV_NOW:-$(date +%s)}"

window=$(wf_cfg release.batchWindowMinutes 120)
max=$(wf_cfg release.batchMax 4)
case "$window" in ''|*[!0-9]*) window=120 ;; esac
case "$max" in ''|*[!0-9]*|0) max=4 ;; esac

if [ "$window" -eq 0 ]; then
  [ "$mode" = "--due" ] && echo "batching off (release.batchWindowMinutes: 0)"
  exit 0
fi

if [ "$mode" = "--due" ] && git -C "$ROOT" rev-parse --verify --quiet origin/release >/dev/null 2>&1 \
   && [ -n "$(git -C "$ROOT" rev-list origin/release..release -1 2>/dev/null)" ]; then
  echo "an unfinished release: local release is ahead of origin/release"
  exit 0
fi

items=$(wf_promotable_plans "$ROOT" develop release)
[ -n "$items" ] || items="(work)"
k=$(printf '%s\n' "$items" | grep -c .)

# First sight of each item; forget what no longer waits.
oldest="$now"
if $record; then
  mkdir -p "$ST"
  for f in "$ST"/*; do
    [ -f "$f" ] || continue
    printf '%s\n' "$items" | grep -xF -- "$(basename "$f")" >/dev/null || rm -f "$f"
  done
fi
while IFS= read -r it; do
  [ -n "$it" ] || continue
  t=$(cat "$ST/$it" 2>/dev/null || true)
  if [ -z "$t" ]; then
    t="$now"
    $record && printf '%s\n' "$t" > "$ST/$it"
  fi
  [ "$t" -lt "$oldest" ] && oldest="$t"
done <<< "$items"

waited=$(( (now - oldest) / 60 ))
left=$(( window - waited ))
[ "$left" -lt 0 ] && left=0

# A High or Critical bug fix does not wait for company.
urgent=""
while IFS= read -r it; do
  case "$it" in ""|"(work)") continue ;; esac
  loc=$(wf_bug_md "$LV_BUG-${it#*-}")
  [ -n "$loc" ] || continue
  case "$(wf_bug_field "${loc#*$'\t'}" Severity)" in
    High*|Critical*) urgent="$it"; break ;;
  esac
done <<< "$items"

if [ "$mode" = "--status" ]; then
  if [ -n "$urgent" ] || [ "$k" -ge "$max" ] || [ "$left" -eq 0 ]; then
    echo "release due now ($k waiting)"
  else
    echo "next release in ${left}m ($k waiting)"
  fi
  exit 0
fi

if [ -n "$urgent" ]; then echo "$urgent fixes a High or Critical bug"; exit 0; fi
if [ "$k" -ge "$max" ]; then echo "$k waiting (release.batchMax: $max)"; exit 0; fi
if [ "$waited" -ge "$window" ]; then echo "the oldest has waited ${waited}m (release.batchWindowMinutes: $window)"; exit 0; fi
echo "next release in ${left}m ($k waiting)"
exit 1
