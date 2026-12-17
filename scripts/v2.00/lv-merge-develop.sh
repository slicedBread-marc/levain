#!/usr/bin/env bash
# lv-merge-develop.sh
# Merges develop into the current feature branch, auto-resolving conflicts
# in plans/ and .plan-ref by taking develop's version (these files belong
# to develop, not feature branches).
#
# lv-merge-develop.sh --if-recipe-stale
#   Merges only when the branch is older than develop's test recipe: when any
#   of test_account_note, test_account_command, test_account_fresh_command or test_signin_url in the
#   branch's own levain.yml differs from develop's. Otherwise prints
#   "Test recipe current" and touches nothing.
#
#   The tester reads the recipe from develop and runs it against the BRANCH'S
#   build. A client's LVI-020: a feature branch cut before PLN-087 merged was
#   tested with develop's note, whose `GET /dev/round` reset did not exist in
#   that build — 404, and a run that could not reach the step it was testing.
#   The operator's answer was to merge develop into such a branch, so the
#   branch carries the recipe and the dev route together, and then run.
#
# Exit codes:
#   0 — merge succeeded (clean or auto-resolved), or --if-recipe-stale found
#       the recipe current and merged nothing
#   1 — non-plan conflicts remain (caller must resolve)

set -euo pipefail

# shellcheck source=lv-orch-lib.sh
source "$(dirname "$0")/lv-orch-lib.sh"

# Must be on a feature branch
branch=$(git branch --show-current)
[[ "$branch" == feature/* ]] || { echo "Error: not on a feature branch (on $branch)" >&2; exit 1; }

if [ "${1:-}" = "--if-recipe-stale" ]; then
  _here=$(git rev-parse --show-toplevel)
  _stale=""
  for _k in test_account_note test_account_command test_account_fresh_command test_signin_url; do
    if [ "$(wf_cfg_text "$_k" "" 2>/dev/null)" != "$(LV_CFG_ROOT="$_here" wf_cfg_text "$_k" "" 2>/dev/null)" ]; then
      _stale="$_stale $_k"
    fi
  done
  if [ -z "$_stale" ]; then
    echo "Test recipe current — the branch's levain.yml matches develop's; nothing merged."
    exit 0
  fi
  echo "Test recipe stale on $branch:$_stale differ(s) from develop — merging develop so the build carries what the recipe uses (LVI-020)."
  unset _here _stale _k
elif [ -n "${1:-}" ]; then
  wf_bad_option "$1"
fi

# ── The auto-claim goes to the CANONICAL path ─────────────────────────────
#
# It used to be written at plans/<artifact>/.wf-claim — the pre-v5.6 location
# claims were moved out of in the first place, because a claim keyed on the
# plan FOLDER cannot cover a brief or a bug, which have none (WFI-004).
# Everything else moved; these two writers did not, and nothing noticed,
# because wf_claim_held still reads the old path as a compatibility fallback.
# So the harness kept manufacturing the very "pre-v5.6 claim left over from an
# upgrade" that the fallback exists to tolerate.
#
# client-d WFI-021 is that claim, seen from the other end. A live claim sat at
# plans/PLN-020-tile-claude-handoff/.wf-claim while claims/20/ was empty: every
# daemon sweep deferred the implement spawn and lv-claim.sh --list answered "No
# live claims", so PLN-020 went undispatched for ten minutes with the daemon
# logging "stalled — nothing dispatchable". The report ends "Not investigated:
# what wrote a legacy-path claim at 14:33 today, given lv-claim.sh migrates
# legacy claims to the canonical dir." This did.
#
# Auto-claim: mark this plan as actively being worked on.
develop_root=$(wf_develop_root)
plan_name=$(echo "$branch" | sed 's#^feature/##')
if [ -d "$develop_root/plans/$plan_name" ] \
   && claim_dir=$(wf_claim_dir "$plan_name"); then
  wf_claim_write "$claim_dir" "" "$plan_name"
fi

# ── Refresh the harness, before and after ───────────────────────────────────
#
# The three runtime paths a session needs on disk (.claude/skills/lv-*,
# .claude/workflow.md, scripts/lv-exec.sh) are GITIGNORED as of v5.0.0, so they
# are invisible to git: they cannot be dirty, cannot conflict, and cannot abort
# this merge. All of the reconciliation that used to live here — an infra-sync
# commit before merging, and `git checkout develop --` for a dozen paths — was
# managing a problem that no longer exists.
#
# The pre-merge call is what makes the v5.0.0 migration self-healing. A feature
# branch cut BEFORE the untrack commit still tracks those paths; merging
# develop applies the deletion and strips them from this worktree mid-plan. The
# post-merge call puts them straight back as ignored files, so the session
# survives a migration that happened underneath it.
# Before merging: if the harness is still TRACKED here — a branch cut before
# the v5.0.0 migration — a deploy will have left it modified, and `git merge`
# aborts on that ("your local changes would be overwritten") BEFORE it can
# deliver the very commit that untracks it. The worktree would be permanently
# unable to take the migration.
#
# Discarding those modifications is safe precisely because the content is
# generated: the post-merge copy below reproduces it from the main worktree.
# The wf-* paths are the same harness before the 14.0.0 rename, which is what
# a pre-v5 branch actually tracks.
for _p in .claude/workflow.md scripts/lv-exec.sh .claude/skills/lv-*/SKILL.md \
          scripts/wf-exec.sh .claude/skills/wf-*/SKILL.md; do
  git ls-files --error-unmatch "$_p" >/dev/null 2>&1 || continue
  git checkout -- "$_p" 2>/dev/null || true
done

# NOTE: no harness COPY here, only the clean above. Copying before the merge
# re-dirties the very files just restored — the main worktree holds develop's
# newer content, which is exactly what makes them differ from this branch's
# committed blob. The copy belongs after the merge, once they are untracked and
# git can no longer see them (wf_restore_harness below).

# ── Reset develop-only content for non-sparse worktrees ─────────────────────
# Legacy (non-sparse) worktrees still track plans/, bugs/ and templates/ —
# reset them to develop's version before merging so they cannot cause
# dirty-tree failures or conflicts. Sparse worktrees never have them on disk.
if ! git config core.sparseCheckout 2>/dev/null | grep true >/dev/null; then
  needs_sync=false
  # Do NOT sync .claude/workflow-version — it's the plan's immovable WF stamp
  # and must not change mid-flight. Dispatcher routes on this value.
  git checkout develop -- plans/ 2>/dev/null && needs_sync=true || true
  git checkout develop -- bugs/ 2>/dev/null && needs_sync=true || true
  git checkout develop -- briefs/ 2>/dev/null && needs_sync=true || true
  git checkout develop -- templates/ 2>/dev/null && needs_sync=true || true
  if $needs_sync; then
    "$(dirname "$0")/lv-commit.sh" "chore: sync plan content from develop" \
      --add plans/ bugs/ briefs/ templates/ >/dev/null 2>&1 || true
  fi
fi

# Restore the harness after the merge, on every successful path.
#
# This is the half that makes the v5.0.0 migration self-healing: a feature
# branch cut before the untrack commit still tracks those paths, so merging
# develop DELETES them from this worktree. Putting them back as ignored files
# leaves the session working and the tree clean.
# In a feature worktree the main worktree still has the files, so copying is
# enough — and copying is all that is wanted: a worktree needs only the three
# paths lv-worktree-harness.sh delivers, because lv-exec.sh resolves scripts/v*/
# from the main worktree. Reaching into git history there would put a stale
# TRACKED copy back on a branch that no longer wants one.
#
# The main worktree is the case with nowhere to copy from — client-c lost
# the harness outright on the release side (WFI-006) — so only there does the
# fallback apply. See wf_restore_harness (lv-orch-lib.sh) for the shared body.

# Attempt clean merge first
if git merge develop --no-edit 2>/dev/null; then
  wf_restore_harness
  echo "Merged develop cleanly."
  exit 0
fi

echo "Merge conflicts detected — auto-resolving plan files..."

# If no MERGE_HEAD, the merge was aborted (dirty working tree), not conflicted.
if ! git rev-parse MERGE_HEAD >/dev/null 2>&1; then
  echo "Error: merge aborted — working tree has uncommitted changes that would be overwritten." >&2
  echo "Run 'git status' to see which files are dirty, then commit or stash them." >&2
  exit 1
fi

# Auto-resolve plans/ and .plan-ref by taking develop's version
# Use ls-files -u instead of diff --diff-filter=U: the latter skips files excluded
# by sparse checkout, leaving hidden unmerged index entries that block git commit.
conflicted=$(git ls-files -u | awk '{print $4}' | sort -u)
has_non_plan_conflicts=false

while IFS= read -r file; do
  [ -z "$file" ] && continue
  if [[ "$file" == plans/* ]] || [[ "$file" == bugs/* ]] || [[ "$file" == briefs/* ]] || [[ "$file" == .claude/* ]] || [[ "$file" == scripts/* ]] || [[ "$file" == skills/* ]] || [[ "$file" == templates/* ]]; then
    if git cat-file -e "develop:$file" 2>/dev/null; then
      git checkout develop -- "$file" 2>/dev/null || git checkout --theirs -- "$file" 2>/dev/null || true
      git add -- "$file"
      echo "  resolved: $file (took develop's version)"
    else
      # MODIFY/DELETE: develop no longer has this path, so there is no "their
      # version" to take and `git checkout develop -- <file>` fails outright
      # ("does not have their version"), leaving the merge stuck.
      #
      # This is the shape of the v5.0.0 harness migration on any branch that
      # ever ran the old infra-sync: that script COMMITTED develop's bytes onto
      # the feature branch, so the branch carries its own modifications to paths
      # develop has since deleted. Every client with a live worktree hits it.
      #
      # Accept the deletion. For harness paths the post-merge restore copies
      # them straight back as ignored files; for anything else develop deleting
      # it is the intent.
      git rm -q -f -- "$file" 2>/dev/null || true
      echo "  resolved: $file (deleted on develop — accepted)"
    fi
  elif [[ "$file" == .plan-ref ]]; then
    # Only reachable on a branch cut before v6.0.0, when .plan-ref was still
    # committed. It is per-worktree state now (docs/worktrees.md), so resolve by
    # dropping it from the INDEX while leaving the correct ID on disk — the
    # session still reads the file, git no longer carries it to develop.
    #
    # Deriving the ID from the branch name beats `git checkout --ours`, which
    # fails with "pathspec did not match" in some conflict states.
    plan_id=$(echo "$branch" | sed 's#^feature/##' | grep -oE "^($LV_PLN_RE)-[0-9]+" || echo "${branch#feature/}")
    git rm --cached -q -f -- "$file" 2>/dev/null || true
    echo "$plan_id" > "$file"
    echo "  resolved: $file (untracked; $plan_id kept on disk)"
  else
    has_non_plan_conflicts=true
    echo "  CONFLICT: $file (requires manual resolution)"
  fi
done <<< "$conflicted"

if $has_non_plan_conflicts; then
  echo ""
  echo "Error: non-plan conflicts remain. Resolve them, then run: git commit --no-edit"
  exit 1
fi

git commit --no-edit
wf_restore_harness
echo "Merged develop with auto-resolved plan files."
