#!/usr/bin/env bash
# lv-ships-code.sh <base> <tip>
#
# Does promoting or pushing <tip> over <base> change anything a deploy builds?
# Compares <tip> with its merge-base against <base>, ignoring the harness's own
# files (plans/, bugs/, WORKFLOW.md, WORKFLOW-ISSUES.md,
# .claude/workflow-version — LV_BOOKKEEPING_PATHS in lv-orch-lib.sh) and the
# paths the project lists under `non_shipping_paths` in levain.yml (LVI-067).
#
# A client's LVI-061: a production-push gate was opened for a main whose whole
# lead over origin/main was harness bookkeeping, and pushing it would have
# redeployed an identical binary. /lv-deploy asks this first and leaves such a
# lead on main, where it rides along with the next batch that ships code.
#
#   Exit 0  ships code (or the refs cannot be read — the safe answer is "ask")
#   Exit 1  bookkeeping and non_shipping_paths only, or nothing at all
#   Exit 2  usage error
#
# Reads only; never fetches. Run from the develop root (lv-exec.sh does).

set -euo pipefail

SELF_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lv-orch-lib.sh
source "$SELF_DIR/lv-orch-lib.sh"

[ $# -eq 2 ] || { echo "Usage: $0 <base> <tip>" >&2; exit 2; }
cd "$(wf_develop_root)"

if wf_ships_code "$1" "$2"; then
  echo "$2 over $1: ships code"
  exit 0
fi
own=$(wf_cfg_list non_shipping_paths | paste -sd' ' -)
echo "$2 over $1: harness bookkeeping${own:+ and non_shipping_paths ($own)} only — nothing a deploy builds changes"
exit 1
