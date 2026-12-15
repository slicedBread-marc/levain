#!/usr/bin/env bash
# lv-dep-bug.sh --host <name> "<title>" [options]
#
# Files a bug or request against a DEPENDENCY project — for when THIS project
# hits a defect or wants a capability change in a project it depends on (e.g.
# client-e integrating client-c's OIDC), not a bug in this project
# itself. For that, use /lv-bug (lv-bug-new.sh) as normal.
#
# The dependency must be a local checkout of a project running this same
# harness, declared in THIS project's levain.yml:
#
#   dependencies:
#     - "client-c:/path/to/client-c"
#
# One name, one absolute path, joined by the first ':'. See
# docs/cross-project-reports.md for the full convention.
#
# HOW IT WORKS
#
# This does not write into the dependency's files directly. It runs the
# host's own scripts/lv-exec.sh lv-bug-new.sh in the host's own checkout, so
# the bug is allocated through THAT project's own counter and registry — not
# this one's — landing exactly where a human on that project would have
# filed it by hand. Their own /lv-spec picks it up like any other bug; there
# is no second triage path for the host to learn.
#
# It NEVER switches the host's branch. A host whose shared checkout is
# already on `develop` — its permanent home, docs/release-worktrees.md:
# "Never leaves develop. Ever." — files normally. Anything else (a human's
# feature/* work included) is refused outright (exit 2, nothing written)
# rather than displaced.
#
# This used to force the host onto `develop` first (lv-branch-check.sh),
# file, then switch back — and it silently did so even when the host was on
# a feature/* branch, moving a human's or the host's own orchestrator's work
# out from under them for the duration. Giving the filer its own worktree
# (the release-branches/{release,main} fix for the analogous shared-checkout
# problem, docs/release-worktrees.md) does NOT generalize here: `develop` is
# the shared checkout's own home branch, so a second worktree pinned to it
# fails outright whenever the host is in its normal state ("already checked
# out" — git refuses the same branch in two worktrees at once). Worse,
# lv-counter-next.sh — what actually allocates the bug ID — resolves
# plans/REGISTRY.md via wf_develop_root(), always the host's MAIN worktree,
# never wherever lv-bug-new.sh itself runs from; a second worktree would not
# even decouple the write. Refusing cleanly, rather than moving the host's
# branch, is the fix that's actually available without changing what
# wf_develop_root() means project-wide.
#
# It never runs `git push` itself. The host's own lv-bug-new.sh pushes the
# host's develop after its commit (lv-filing-push.sh), unless the host's
# levain.yml sets filings.push: false. The closing line reads the host's refs
# and says which happened.
#
#   --host <name>          required — must match an entry in dependencies:
#   --kind bug|request      default: bug
#   --severity Critical|High|Medium|Low   default: Medium
#   --description / --steps / --expected / --actual / --notes  <text>
#   --links        <text>   free text for the new report's Links: field — a
#                            ticket, a decision record, a related artifact in
#                            the host project
#   --amends <BUG-id>       this report CORRECTS one already filed in the host.
#                            Sets Links on both sides, in the host's own repo:
#                            the new one says "Amends <ID>", the named one
#                            gains "Amended by <new ID>" (coordinator WFI-001)
#
# The reporting project is recorded automatically: --source is stamped
# "cross-project:<this project's slug>" on the host's side. Write the title
# and description for the HOST's reader — say what they need to know, not
# just how it looks from here.
#
# Output is an eval contract:
#   DEP_BUG_ID='BUG-041'
#   DEP_BUG_HOST='client-c'
#   DEP_BUG_PATH='/path/to/client-c'
#   DEP_BUG_DIR='bugs/open/BUG-041-login-crash'      (relative to DEP_BUG_PATH)
# Everything else goes to stderr.
#
# Exit 0 on success. Exit 1 on bad usage, missing config, or a host that
# isn't a harness-enabled local checkout. Exit 2 when the host's checkout
# isn't on develop right now — nothing was written; try again once it is.

set -euo pipefail

SELF_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lv-orch-lib.sh
source "$SELF_DIR/lv-orch-lib.sh"

host_name=""
title=""
kind="bug"
severity="Medium"
description=""
steps=""
expected=""
actual=""
notes=""
links=""
amends=""

while [ $# -gt 0 ]; do
  case "$1" in
    --host)        host_name="${2:?--host requires a value}"; shift 2 ;;
    --kind)        kind="${2:?--kind requires a value}"; shift 2 ;;
    --severity)    severity="${2:?--severity requires a value}"; shift 2 ;;
    --description) description="${2:?--description requires a value}"; shift 2 ;;
    --steps)       steps="${2:?--steps requires a value}"; shift 2 ;;
    --expected)    expected="${2:?--expected requires a value}"; shift 2 ;;
    --actual)      actual="${2:?--actual requires a value}"; shift 2 ;;
    --notes)       notes="${2:?--notes requires a value}"; shift 2 ;;
    --links)       links="${2:?--links requires a value}"; shift 2 ;;
    --amends)      amends="${2:?--amends requires a bug ID}"; shift 2 ;;
    -h|--help)     wf_usage; exit 0 ;;
    -*) wf_bad_option "$1" ;;
    *)  if [ -z "$title" ]; then title="$1"; else
          echo "Error: unexpected argument '$1' — the title is one argument, quote it" >&2; exit 1
        fi; shift ;;
  esac
done

if [ -z "$host_name" ] || [ -z "$title" ]; then
  echo "Usage: $0 --host <name> \"<title>\" [--kind bug|request] [--severity ...] ... — see --help" >&2
  exit 1
fi

case "$kind" in
  bug|request) ;;
  *) echo "Error: --kind must be 'bug' or 'request' (got '$kind')" >&2; exit 1 ;;
esac

# ── Resolve the host from THIS project's own config ────────────────────────
caller_root="$(wf_develop_root)"
caller_slug=$(wf_cfg project_slug "$(basename "$caller_root")")

host_path=""
while IFS= read -r entry; do
  [ -n "$entry" ] || continue
  name="${entry%%:*}"
  path="${entry#*:}"
  if [ "$name" = "$host_name" ]; then host_path="$path"; break; fi
done < <(wf_cfg_list dependencies)

if [ -z "$host_path" ]; then
  echo "Error: no dependency named '$host_name' in $caller_root/levain.yml" >&2
  configured=$(wf_cfg_list dependencies | sed 's/:.*//' | paste -sd, - 2>/dev/null || true)
  if [ -n "$configured" ]; then
    echo "Configured dependencies: $configured" >&2
  else
    echo "No 'dependencies:' key found — add one, e.g.:" >&2
    echo "  dependencies:" >&2
    echo "    - \"$host_name:/absolute/path/to/$host_name\"" >&2
  fi
  exit 1
fi

# ── Validate the host is a real, harness-enabled local checkout ────────────
if [ ! -d "$host_path" ]; then
  echo "Error: dependency '$host_name' path does not exist: $host_path" >&2
  exit 1
fi
if [ ! -x "$host_path/scripts/lv-exec.sh" ]; then
  echo "Error: $host_path has no scripts/lv-exec.sh — it is not running this harness (or deploy-all.sh has not reached it yet)" >&2
  exit 1
fi

# ── File it in the host, exactly as the host would file it itself ──────────
source_tag="cross-project:$caller_slug"
kind_note=""
[ "$kind" = "request" ] && kind_note="This is a capability request from $caller_slug, not a defect found locally in $host_name."

# The host's shared checkout is the ONLY place this can write: lv-bug-new.sh
# allocates through lv-counter-next.sh, which resolves plans/REGISTRY.md via
# wf_develop_root() — always the host's main worktree, never wherever this
# script itself is invoked from. Pointing lv-bug-new.sh at a different
# worktree would still update the counter back at the shared checkout, so a
# separate worktree does not actually decouple filing from the host's branch
# — it would just add a second place to go wrong.
#
# So: proceed only when the shared checkout is ALREADY on develop — its
# stated permanent home (docs/release-worktrees.md: "Never leaves develop.
# Ever."). That is the normal state and nothing needs to move. When it's
# anything else — a human's feature/* work included — refuse (exit 2)
# instead of the silent switch-file-switch-back this used to do. That old
# behavior moved a stranger's checkout out from under them whenever it
# happened to be parked on a feature/* branch (the `develop|feature/*)` ;;
# no-op case below lv-branch-check.sh's foreign-branch guard, which only
# ever covered non-pipeline branches, release and main — never feature/*).
# A report that can't land right now is a no-op; one that silently moved
# someone else's branch is not.
host_branch=$(cd "$host_path" && git branch --show-current)
if [ "$host_branch" != "develop" ]; then
  echo "Error: $host_name's checkout is on '$host_branch', not 'develop'. Nothing was written." >&2
  echo "       Filing a cross-project report never switches the host's branch — that already" >&2
  echo "       belongs to whoever has it parked there. Try again once $host_name is back on develop." >&2
  exit 2
fi

# An array, not `${links:+--links "$links"}`: an unquoted conditional expansion
# word-splits, which turns a multi-word link into several arguments.
[ -n "$amends" ] && links="${links:+$links; }Amends $amends"
link_args=()
[ -n "$links" ] && link_args=(--links "$links")

bug_out=""
if ! bug_out=$(cd "$host_path" && scripts/lv-exec.sh lv-bug-new.sh "$title" \
    --kind "$kind" \
    --severity "$severity" \
    --source "$source_tag" \
    --description "${description:-TBD}" \
    --steps "${steps:-TBD}" \
    --expected "${expected:-TBD}" \
    --actual "${actual:-TBD}" \
    "${link_args[@]+"${link_args[@]}"}" \
    --notes "${kind_note}${kind_note:+$'\n\n'}${notes:-—}"); then
  echo "Error: filing in $host_name failed — see output above" >&2
  exit 1
fi
eval "$bug_out"

# The other half of --amends: the report being corrected has to say so too, or
# a reader who opens it first never learns a correction exists. Written by the
# HOST's own lv-bug-link.sh, through the host's own lv-exec.sh — this script
# never edits another project's files directly (coordinator WFI-001).
if [ -n "$amends" ]; then
  if (cd "$host_path" && scripts/lv-exec.sh lv-bug-link.sh "$amends" "Amended by $BUG_ID" >&2); then
    echo "$amends in $host_name now links $BUG_ID" >&2
    # lv-bug-new.sh pushed before this link was committed, so the host pushes
    # once more — its own script, its own filings.push.
    (cd "$host_path" && scripts/lv-exec.sh lv-filing-push.sh "$amends" >/dev/null) || true
  else
    echo "Warning: $BUG_ID was filed, but back-linking $amends FAILED — $BUG_ID says it amends $amends and $amends does not mention it. Link it in $host_name before its triage reads only one side." >&2
  fi
fi

echo "$BUG_ID filed in $host_name → $host_path/$BUG_DIR" >&2
# Read from the host's refs, not assumed: this line used to say "Not pushed"
# right under lv-filing-push.sh's "pushed develop" (a client's LVI-052). No
# upstream makes the lookup fail, which is also "not pushed".
if git -C "$host_path" merge-base --is-ancestor develop 'develop@{upstream}' 2>/dev/null; then
  echo "Pushed — $host_name's remote develop has it." >&2
else
  echo "Not pushed — $host_name's develop is ahead of its remote, or has none; the 'not pushed' line above says why. That push is $host_name's own: leave it, and tell the user." >&2
fi

printf "DEP_BUG_ID='%s'\n" "$BUG_ID"
printf "DEP_BUG_HOST='%s'\n" "$host_name"
printf "DEP_BUG_PATH='%s'\n" "$host_path"
printf "DEP_BUG_DIR='%s'\n" "$BUG_DIR"
