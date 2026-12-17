#!/usr/bin/env bash
# deps.test.sh — the dependency view (--deps, `g` live): each project's
# dependencies: and dependents: side by side, and every edge only one side
# declares named as a mismatch.
#
#   tests/rack/deps.test.sh
#
# Sourced with LV_RACK_LIB=1, like the other rack suites. Every config is a
# fixture: nothing here reads the operator's real portfolio.
#
# Exit 0 if every assertion passes, 1 otherwise.

set -uo pipefail
export LV_PACKS=

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BOARD="${LV_TEST_SCRIPT_DIR:-$REPO_ROOT/scripts/v2.00}/lv-rack.sh"

FIX="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/lv-rack-deps.XXXXXX")" && pwd -P)"
trap 'rm -rf "$FIX"' EXIT

fails=0
ok()  { printf '  ok   %s\n' "$1"; }
bad() { printf '  FAIL %s\n' "$1"; fails=$((fails + 1)); }
ck()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 — want [$3], got [$2]"; fi; }
has() { if printf '%s\n' "$2" | grep -F -- "$3" >/dev/null; then ok "$1"; else bad "$1 — no [$3] in: $2"; fi; }

# ── Fixture: core is depended on by app and web; core lists only app, and a
#    ghost that declares nothing; legacy still uses the 13.x config name ──
for c in core app web ghost legacy; do mkdir -p "$FIX/$c"; done
cat > "$FIX/core/levain.yml" <<YML
project_slug: core
dependents:
  - "app:$FIX/app"   # notified
  # a comment inside the list
  - 'ghost:$FIX/ghost'
other: x
YML
cat > "$FIX/app/levain.yml" <<YML
dependencies:
  - "core:$FIX/core"
# dependents: []
YML
cat > "$FIX/web/levain.yml" <<YML
dependencies:
  - "core:$FIX/core"
  - "nowhere:/nope"
YML
printf 'project_slug: ghost\n' > "$FIX/ghost/levain.yml"
cat > "$FIX/legacy/claude-workflow.yml" <<YML
dependencies:
  - "app:$FIX/app"
YML

export LV_DEPLOYMENTS="$FIX/deployments.txt"
export LV_DORMANT_STATE="$FIX/coord/dormant"
export LV_BOARD_CACHE="$FIX/coord/cache"
export LV_LIBRARY_DIR="$FIX/lib"
export LV_RACK_LIB=1
printf '%s\n' "$FIX/core" "$FIX/app" "$FIX/web" "$FIX/ghost" "$FIX/legacy" > "$LV_DEPLOYMENTS"
# shellcheck disable=SC1090
source "$BOARD"

echo "── reading a list ──"
ck "dependents: keeps names, drops paths, quotes and comments" "$(dp_list "$FIX/core" dependents | tr '\n' ' ')" "app ghost "
ck "a commented-out key is not a list" "$(dp_list "$FIX/app" dependents)" ""
ck "the 13.x config name is read" "$(dp_list "$FIX/legacy" dependencies)" "app"

echo "── the table ──"
plain=true; B=""; DIM=""; R=""; GRN=""; YEL=""
dp_collect
out=$(dp_table); rc=$?
ck "mismatches exit 3" "$rc" "3"
has "core is used by app and web" "$out" "core                 -                                  app web"
has "app's dependency is shown" "$out" "app                  core                               legacy"
has "web is missing from core's dependents" "$out" "web depends on core but is missing from its dependents:"
has "ghost is listed but declares nothing" "$out" "core lists ghost as a dependent, but ghost does not declare it under dependencies:"
has "a name off the registry is named" "$out" "web depends on nowhere, which is not on the registry"
ck "and nothing else is a mismatch" "$(dp_mismatches | wc -l | tr -d ' ')" "4"

echo "── agreement ──"
cat > "$FIX/core/levain.yml" <<YML
dependents:
  - "app:$FIX/app"
  - "web:$FIX/web"
YML
printf 'dependencies:\n  - "core:%s/core"\n' "$FIX" > "$FIX/web/levain.yml"
cat > "$FIX/app/levain.yml" <<YML
dependencies:
  - "core:$FIX/core"
dependents:
  - "legacy:$FIX/legacy"
YML
dp_collect
out=$(dp_table); rc=$?
ck "both sides agreeing exits 0" "$rc" "0"
has "and says so" "$out" "dependents: agrees with dependencies: everywhere"

echo "── the command ──"
out=$(LV_RACK_LIB= bash "$BOARD" --deps --plain); rc=$?
ck "--deps runs as a command" "$rc" "0"
has "and prints the table" "$out" "DEPENDS ON"

[ "$fails" -eq 0 ] && { echo "deps: all passed"; exit 0; }
echo "deps: $fails failed"; exit 1
