#!/usr/bin/env bash
# lv-docker-cleanup.sh [--images]
# Removes orphaned Docker containers, and native app runs, from completed plans.
# Scans for {{project_slug}}-pln* compose projects and tears down any whose
# plan is no longer in testing/verify/active state — with `down -v --rmi
# local`, so the images its compose project built go with it.
#
#   --images   also reclaim the disk Docker keeps after that (a client's
#              LVI-076): images built by a {{project_slug}}-pln* compose
#              project whose plan is not active, verify, testing or accept;
#              dangling images; and build cache beyond the operator's
#              docker.buildCacheKeepGB (default 5) in ~/.config/levain/config.yml.
#              Never an image a container uses, and never one no plan's
#              compose project built. Prints what it reclaimed, and records
#              what Docker still calls reclaimable for /lv-tray.
#
# WHY --images. `down -v` keeps images and nothing else removed them: one
# client measured 33 images, 22.5 GB (20.5 GB reclaimable, ~570 MB per plan
# image) and 20.2 GB of build cache with nothing in use. /lv-deploy runs this
# after a green deploy, /lv-test on its ship path, and the daemon once a day
# (lv-housekeep.sh). With no Docker daemon it is a silent no-op.
#
# {{project_slug}} is baked in by install.sh at deploy time.
#
# Safe to run anytime — only removes containers for finished plans.

set -euo pipefail

images=false
while [ $# -gt 0 ]; do
  case "$1" in
    --images) images=true; shift ;;
    -h|--help) sed -n '2,/^$/p' "$0"; exit 0 ;;
    *) echo "lv-docker-cleanup.sh: unknown option '$1'" >&2; exit 2 ;;
  esac
done

# shellcheck source=lv-orch-lib.sh
source "$(dirname "$0")/lv-orch-lib.sh"

cd "$(wf_develop_root)"   # plans/* is develop-root work — see lv-orch-lib.sh

REGISTRY="plans/REGISTRY.md"
[ -f "$REGISTRY" ] || exit 0

prefix="{{project_slug}}-pln"

# keep_state <compose-name> — is the plan behind {{project_slug}}-plnNNN still
# in a state that may be using its app? Sets $state; returns 0 to keep.
keep_state() {
  local num="${1#$prefix}" padded
  # Zero-pad to 3 digits for registry lookup. `10#` first: the name carries
  # the number already padded, and printf reads a leading zero as octal — so
  # pln008/pln009 were skipped forever ("invalid number") and pln010 was looked
  # up as PLN-008, tearing down a plan still in testing whenever PLN-008 was done.
  state=""
  case "$num" in ''|*[!0-9]*) return 0 ;; esac
  padded=$(printf "%03d" "$((10#$num))")
  state=$(wf_state_of "$LV_PLN-${padded}" "$REGISTRY")   # found under any plan prefix
  case "$state" in accept|testing|verify|active) return 0 ;; esac
  return 1
}

cleaned=0

# Native runs first. A project with no compose file has no `docker compose ls`
# entry, so its finished plans' servers were never reaped by anything (the
# coordinator's LVI-039: 19 of them, 11-35 days old).
for pidf in "$(wf_app_run_dir)/lv-app-$prefix"*.pid "${TMPDIR:-/tmp}/lv-app-$prefix"*.pid; do
  [ -f "$pidf" ] || continue
  name=$(basename "$pidf" .pid); name="${name#lv-app-}"
  keep_state "$name" && continue
  if out=$(wf_stop_native "$name" 2>&1); then
    echo "Cleaned up native $name (plan state: ${state:-not found})"
    cleaned=$((cleaned + 1))
  else
    printf '%s\n' "$out" >&2
  fi
done

# Get list of {{project_slug}}-pln* compose projects
projects=$(docker compose ls --format json 2>/dev/null \
  | PREFIX="$prefix" lv_strip_cr lv_python -c "import os,sys,json; p=os.environ['PREFIX']; [print(x['Name']) for x in json.load(sys.stdin) if x['Name'].startswith(p)]" 2>/dev/null) || true

while IFS= read -r proj; do
  [ -n "$proj" ] || continue
  keep_state "$proj" && continue

  # Plan is complete/draft/missing — tear down, and drop the images its compose
  # project built (LVI-076): `down -v` alone left ~570 MB per plan behind.
  docker compose -p "$proj" down --remove-orphans -v --rmi local 2>/dev/null || true
  echo "Cleaned up $proj (plan state: ${state:-not found})"
  cleaned=$((cleaned + 1))
done <<< "$projects"

[ "$cleaned" -gt 0 ] && echo "Removed $cleaned orphaned container(s)/app(s)" >&2
$images || exit 0

# ── --images (a client's LVI-076) ─────────────────────────────────────────

# No daemon, nothing to reclaim, and nothing worth saying.
docker info >/dev/null 2>&1 || exit 0

bytes_of() {   # "1.5GB" / "570MB" / "12kB" / "0B" → bytes, for a total
  awk -v v="$1" 'BEGIN {
    n = v + 0; u = v; sub(/^[0-9.]+/, "", u); u = toupper(u)
    m = 1
    if (u == "KB") m = 1e3; else if (u == "MB") m = 1e6; else if (u == "GB") m = 1e9; else if (u == "TB") m = 1e12
    printf "%.0f", n * m }'
}
human() { awk -v b="$1" 'BEGIN { split("B kB MB GB TB", u, " "); i = 1; while (b >= 1000 && i < 5) { b /= 1000; i++ } printf (i == 1 ? "%d%s" : "%.1f%s"), b, u[i] }'; }

reclaimed=0

# Images a plan's compose project built are named <project>-<service>:
# {{project_slug}}-plnNNN-web. Only those, only for a plan that is finished,
# and never one a container (running or stopped) still uses.
while IFS=$'\t' read -r ref id size; do
  [ -n "$ref" ] || continue
  proj=$(printf '%s' "${ref%%:*}" | sed -nE "s/^(${prefix}[0-9]+)-.*/\1/p")
  [ -n "$proj" ] || continue
  keep_state "$proj" && continue
  [ -z "$(docker ps -a -q --filter "ancestor=$id" 2>/dev/null)" ] || continue
  if docker image rm "$ref" >/dev/null 2>&1; then
    echo "Removed image $ref (plan state: ${state:-not found})"
    reclaimed=$((reclaimed + $(bytes_of "$size")))
  fi
done < <(docker images --format '{{.Repository}}:{{.Tag}}	{{.ID}}	{{.Size}}' 2>/dev/null | grep "^$prefix" || true)

# Dangling images: `prune` without -a removes only those, and never one in use.
out=$(docker image prune -f 2>/dev/null || true)
r=$(printf '%s\n' "$out" | sed -n 's/^Total reclaimed space: *//p' | tail -1)
[ -n "$r" ] && reclaimed=$((reclaimed + $(bytes_of "$r")))

# Build cache, keeping the newest docker.buildCacheKeepGB. Newer Docker calls
# the floor --reserved-space; older Docker, --keep-storage.
keep=$(wf_operator_cfg docker.buildCacheKeepGB 5)
case "$keep" in ''|*[!0-9]*) keep=5 ;; esac
if docker builder prune --help 2>/dev/null | grep -- '--reserved-space' >/dev/null; then
  out=$(docker builder prune -f --reserved-space "${keep}gb" 2>/dev/null || true)
else
  out=$(docker builder prune -f --keep-storage "${keep}gb" 2>/dev/null || true)
fi
r=$(printf '%s\n' "$out" | sed -nE 's/^Total( reclaimed space)?:[[:space:]]*//p' | tail -1)
[ -n "$r" ] && reclaimed=$((reclaimed + $(bytes_of "$r")))

echo "Docker: reclaimed $(human "$reclaimed")"

# What Docker still calls reclaimable, for /lv-tray, which must not call
# docker on every frame.
{
  printf 'AT=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  docker system df --format '{{.Type}}={{.Reclaimable}}' 2>/dev/null | tr ' ' '_'
} > "$(wf_orch_dir)/docker-reclaimable" 2>/dev/null || true
exit 0
