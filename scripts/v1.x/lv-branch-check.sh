#!/usr/bin/env bash
# lv-branch-check.sh <expected-branch> [auto-switch]
# Checks current branch matches expected. If auto-switch is "true" and on
# wrong branch, switches automatically.
#
# Examples:
#   lv-branch-check.sh develop true    → switches to develop if not on it
#   lv-branch-check.sh release         → prints error if not on release
#   lv-branch-check.sh feature         → checks if on any feature/* branch
#
# Output: CURRENT_BRANCH=<branch-name>
# Exit 0 if on correct branch (or switched), 1 if wrong branch.

set -euo pipefail

expected="${1:-}"
auto_switch="${2:-false}"

if [ -z "$expected" ]; then
  echo "Usage: $0 <expected-branch> [auto-switch]" >&2
  exit 1
fi

current=$(git branch --show-current)

# Special case: "feature" matches any feature/* branch
if [ "$expected" = "feature" ]; then
  if echo "$current" | grep "^feature/" >/dev/null; then
    echo "CURRENT_BRANCH=$current"
    exit 0
  else
    echo "Error: expected a feature/* branch, on '$current'" >&2
    exit 1
  fi
fi

if [ "$current" = "$expected" ]; then
  echo "CURRENT_BRANCH=$current"
  exit 0
fi

if [ "$auto_switch" = "true" ]; then
  # Reset infra files before switching — prevents unmerged/dirty conflicts
  # Use HEAD to resolve both dirty and unmerged (U) states
  # stdout goes to stderr: callers eval this script's output, and git prints
  # the carried-over "M <file>" list to stdout when it switches a dirty tree
  # (WFI-124).
  git checkout HEAD -- .claude/workflow-version .claude/workflow.md >/dev/null 2>&1 || true
  git checkout "$expected" >/dev/null 2>&1
  echo "CURRENT_BRANCH=$expected"
  echo "SWITCHED_FROM=$current"
  exit 0
fi

echo "Error: expected branch '$expected', on '$current'" >&2
exit 1
