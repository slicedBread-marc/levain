#!/usr/bin/env bash
# lv-worktree-reap.sh [--dry-run] [--count] [ID...]
#
# Removes the feature worktrees of finished plans, so a finished plan takes no
# disk.
#
#   ID...       only these plans or bugs (lv-test's ship path and lv-deploy pass
#               the items they completed). No grace period.
#   (no ID)     every feature-branches/* worktree whose item is complete or
#               abandoned, at least 24 hours after its state changed — the
#               daily tick's call (lv-housekeep.sh)
#   --dry-run   print what would be removed, and why anything is kept; remove
#               nothing
#   --count     print the number of worktrees a sweep would consider, and stop.
#               No sizes, no checks; for /lv-tray
#
# WHY THIS EXISTS (a client's LVI-075)
#
# Nothing removed worktrees: lv-registry-audit.sh only printed a `git worktree
# remove` hint. Measured on one machine: ~50 GB in worktrees of complete plans,
# one client's nine at 3-7 GB each, mostly bin/obj and node_modules.
#
# For each candidate, in this order:
#   - kept, and said why, when it is listed in .levain/worktree-keep.txt (one
#     path or ID per line, then `# reason` — the reason is required), has
#     tracked changes not committed, holds untracked files that are not
#     gitignored, or holds git-ignored SOURCE files (lv-ignored-sources.sh)
#   - lv-worktree-preserve.sh copies out what `preserveIgnored:` names; a
#     non-zero exit keeps the worktree
#   - `git worktree remove`; --force only when what remains untracked is all
#     gitignored build output
#   - `git branch -d`, never -D: an unmerged branch is kept and reported
#
# Never touched, only reported: release-branches/, a detached worktree, and a
# worktree whose directory names no plan or bug.
#
# THE FIRST RUN IN A PROJECT IS A DRY RUN, whatever was asked: it prints what it
# would remove, and arms the next one (.claude/orchestrator/housekeeping/
# worktree-reap-armed). Nothing is deleted on the first sight of a project.
#
# Exit 0 always, unless the arguments are wrong (2).

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lv-orch-lib.sh
source "$SELF_DIR/lv-orch-lib.sh"

dry_run=false
count_only=false
ids=()
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) dry_run=true; shift ;;
    --count) count_only=true; shift ;;
    -h|--help) sed -n '2,/^$/p' "$0"; exit 0 ;;
    -*) echo "lv-worktree-reap.sh: unknown option '$1'" >&2; exit 2 ;;
    *) ids+=("$1"); shift ;;
  esac
done

ROOT="$(wf_develop_root)"
cd "$ROOT" || exit 2
REGISTRY="$ROOT/plans/REGISTRY.md"
KEEP="$ROOT/.levain/worktree-keep.txt"
ARMED="$(wf_orch_dir)/housekeeping/worktree-reap-armed"

if ! $count_only && [ ! -f "$ARMED" ]; then
  if ! $dry_run; then
    echo "First worktree reap in this project: a dry run. Nothing is removed until the next one."
  fi
  dry_run=true
  mkdir -p "$(dirname "$ARMED")" && date -u +%Y-%m-%dT%H:%M:%SZ > "$ARMED"
fi

num_of() { printf '%s' "$1" | grep -oE '[0-9]+$' | sed 's/^0*//'; }
wanted() {
  local i n
  [ ${#ids[@]} -eq 0 ] && return 0
  n=$(num_of "$1")
  for i in "${ids[@]}"; do [ "$(num_of "$i")" = "$n" ] && return 0; done
  return 1
}

# state_for <ID> → complete, abandoned, or whatever else; a bug with no plan
# row is complete once it is in bugs/closed.
state_for() {
  local s d
  s=$(wf_state_of "$1" "$REGISTRY")
  if [ "$s" = "—" ]; then
    for d in "$ROOT"/bugs/closed/*-"$(printf '%03d' "$((10#$(num_of "$1")))")"-*/; do
      [ -d "$d" ] && { echo complete; return; }
    done
  fi
  printf '%s' "$s"
}

# old_enough <ID> — 24 hours since the state changed. The Updated column is a
# date, so a change is taken to have happened at the end of that day.
old_enough() {
  local upd ep
  upd=$(wf_registry_field "$1" updated 2>/dev/null | grep -oE '^[0-9]{4}-[0-9]{2}-[0-9]{2}' || true)
  [ -n "$upd" ] || return 0
  ep=$(date -u -j -f '%Y-%m-%d %H:%M:%S' "$upd 23:59:59" +%s 2>/dev/null || date -u -d "$upd 23:59:59" +%s 2>/dev/null) || return 0
  [ $(( $(date +%s) - ep )) -ge 86400 ]
}

# keep_reason <rel-path> <ID> → the reason it is listed in worktree-keep.txt.
keep_reason() {
  [ -f "$KEEP" ] || return 1
  awk -v p="$1" -v a="$ROOT/$1" -v id="$2" '
    { line = $0; sub(/^[ \t]+/, "", line) }
    line == "" || line ~ /^#/ { next }
    {
      what = line; why = ""
      if (index(line, "#")) { what = substr(line, 1, index(line, "#") - 1); why = substr(line, index(line, "#") + 1) }
      gsub(/^[ \t]+|[ \t]+$/, "", what); gsub(/^[ \t]+|[ \t]+$/, "", why); sub(/\/$/, "", what)
      if (what == p || what == a || what == id) { print (why == "" ? "(no reason given — add one after #)" : why); found = 1; exit }
    }
    END { exit !found }' "$KEEP"
}

size_of() { du -sk "$1" 2>/dev/null | awk '{print $1 * 1024}'; }
human() { awk -v b="$1" 'BEGIN { split("B kB MB GB TB", u, " "); i = 1; while (b >= 1000 && i < 5) { b /= 1000; i++ } printf (i == 1 ? "%d%s" : "%.1f%s"), b, u[i] }'; }

removed=0; kept=0; freed=0; considered=0
say_kept() { echo "kept     $1 — $2"; kept=$((kept + 1)); }

while IFS=$'\t' read -r path branch; do
  [ -n "$path" ] && [ "$path" != "$ROOT" ] || continue
  rel="${path#"$ROOT"/}"
  case "$rel" in
    feature-branches/*) ;;
    release-branches/*) $count_only || echo "skipped  $rel — release-branches/ is never reaped"; continue ;;
    *) $count_only || echo "skipped  $rel — not under feature-branches/"; continue ;;
  esac
  id=$(basename "$rel" | grep -oE "^($LV_WORK_RE)-[0-9]+" || true)
  if [ -z "$id" ]; then $count_only || echo "skipped  $rel — names no plan or bug"; continue; fi
  wanted "$id" || continue
  if [ "$branch" = "(detached)" ]; then $count_only || echo "skipped  $rel — detached, not a plan branch"; continue; fi
  state=$(state_for "$id")
  case "$state" in complete|abandoned) ;; *) continue ;; esac
  if [ ${#ids[@]} -eq 0 ] && ! old_enough "$id"; then
    $count_only || echo "waiting  $rel — $id became $state less than 24 hours ago"
    continue
  fi
  considered=$((considered + 1))
  $count_only && continue

  if why=$(keep_reason "$rel" "$id"); then say_kept "$rel" "listed in .levain/worktree-keep.txt: $why"; continue; fi
  if [ -n "$(git -C "$path" status --porcelain --untracked-files=no 2>/dev/null)" ]; then
    say_kept "$rel" "tracked changes not committed"; continue
  fi
  untracked=$(git -C "$path" status --porcelain 2>/dev/null | sed -n 's/^?? //p')
  if [ -n "$untracked" ]; then
    say_kept "$rel" "untracked files that are not gitignored: $(printf '%s' "$untracked" | head -3 | paste -sd ' ' -)"; continue
  fi
  if printf '%s' "$id" | grep -E "^($LV_PLN_RE)-" >/dev/null; then
    srcs=$("$SELF_DIR/lv-ignored-sources.sh" "$id" --worktree "$path" 2>/dev/null); rc=$?
    if [ "$rc" -eq 1 ]; then
      say_kept "$rel" "git-ignored source files: $(printf '%s' "$srcs" | cut -f1 | head -3 | paste -sd ' ' -)"; continue
    fi
  fi

  size=$(size_of "$path")
  if $dry_run; then
    echo "would remove $rel ($id $state, $(human "${size:-0}")), then branch ${branch:-?}"
    continue
  fi
  if ! perr=$("$SELF_DIR/lv-worktree-preserve.sh" "$rel" 2>&1 >/dev/null); then
    say_kept "$rel" "lv-worktree-preserve.sh refused: $(printf '%s' "$perr" | head -1)"; continue
  fi
  if ! git worktree remove "$rel" 2>/dev/null; then
    # Only gitignored output left (checked above): that is what --force is for.
    if [ -z "$(git -C "$path" status --porcelain 2>/dev/null)" ] && git worktree remove --force "$rel" 2>/dev/null; then :; else
      say_kept "$rel" "git worktree remove refused"; continue
    fi
  fi
  removed=$((removed + 1)); freed=$((freed + ${size:-0}))
  echo "removed  $rel ($id $state, $(human "${size:-0}"))"
  if [ -n "$branch" ] && ! git branch -d "$branch" >/dev/null 2>&1; then
    echo "         branch $branch kept — not fully merged (git branch -d refused; never -D)"
  fi
done < <(git worktree list --porcelain 2>/dev/null | awk '
  /^worktree / { if (p != "") print p "\t" b; p = substr($0, 10); b = "" }
  /^branch /   { b = substr($0, 8); sub(/^refs\/heads\//, "", b) }
  /^detached/  { b = "(detached)" }
  END { if (p != "") print p "\t" b }')

if $count_only; then echo "$considered"; exit 0; fi
if $dry_run; then
  echo "worktrees: dry run — $considered finished, $kept kept"
else
  echo "worktrees: removed $removed ($(human "$freed")), kept $kept"
fi
exit 0
