#!/usr/bin/env bash
# lv-staging-deploy.sh [--target | --status | --pending]
#
# Deploy the pushed `release` branch to the project's declared staging (the
# coordinator's LVI-076). A live project that declares projectProfile.staging
# runs the pre-launch posture up to and including release and this deploy, and
# the strict one from the promotion to main on (lv-staging-promote.sh). /lv-release
# runs this after it pushes `release`; it does nothing on a project with no
# complete declaration (wf_staging_declared), and says so.
#
# What deploys is exactly origin/release, from release's own worktree
# (release-branches/release), through the `staging-deploy` hook with
# projectProfile.staging.deploy_target — the same shape as lv-production-deploy.sh,
# and never the same target: a staging target equal to deploy_target is refused,
# since then the staging posture would be shipping to production.
#
#   --target   print the staging target ("" when none is declared) and exit 0
#   --status   print the last outcome: `ok|failed <sha>`
#   --pending  exit 0 when staging is declared and origin/release has no
#              recorded deploy, 1 otherwise
#
# Exit 0 deployed, or nothing to do; 2 refused (no release worktree, dirty, not
# pushed, or the target is production's); otherwise the hook's exit code, 64
# when nothing implements the target.
set -euo pipefail

# shellcheck source=lv-orch-lib.sh
source "$(dirname "$0")/lv-orch-lib.sh"
HERE="$(cd "$(dirname "$0")" && pwd)"

target=""
wf_staging_declared && target=$(wf_cfg projectProfile.staging.deploy_target "")
STATE="$(wf_orch_dir)/staging-deploy"
record() { printf '%s %s\n' "$1" "$2" > "$STATE"; }
case "${1:-}" in
  --target) printf '%s\n' "$target"; exit 0 ;;
  --status) cat "$STATE" 2>/dev/null || true; exit 0 ;;
  --pending)
    [ -n "$target" ] || exit 1
    tip=$(git -C "$(wf_develop_root)" rev-parse -q --verify origin/release 2>/dev/null) || exit 1
    if [ "$(awk '{print $2}' "$STATE" 2>/dev/null)" = "$tip" ]; then exit 1; fi
    exit 0 ;;
  "") ;;
  *) sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64 ;;
esac

if [ -z "$target" ]; then
  echo "staging-deploy: no staging declared (projectProfile.staging, live projects only) — nothing to do."
  exit 0
fi
if [ "$target" = "$(wf_cfg deploy_target "")" ]; then
  echo "staging-deploy: projectProfile.staging.deploy_target '$target' is production's deploy_target — refusing; staging must be its own deploy" >&2
  exit 2
fi

wt=$(git worktree list --porcelain | awk '/^worktree /{w=substr($0,10)} /^branch refs\/heads\/release$/{print w; exit}')
[ -n "$wt" ] || { echo "staging-deploy: no worktree has release checked out (/lv-release pins release-branches/release)" >&2; exit 2; }
if [ -n "$(git -C "$wt" status --porcelain --untracked-files=no)" ]; then
  echo "staging-deploy: $wt has uncommitted changes; refusing to deploy something that is not a commit" >&2; exit 2
fi
git -C "$wt" fetch -q origin release 2>/dev/null || true
head=$(git -C "$wt" rev-parse HEAD)
remote=$(git -C "$wt" rev-parse -q --verify origin/release 2>/dev/null || true)
if [ "$head" != "$remote" ]; then
  echo "staging-deploy: release (${head:0:7}) is not what origin/release holds (${remote:0:7}); push release first — staging runs a pushed commit" >&2
  exit 2
fi

echo "staging-deploy: deploying ${head:0:7} to $target"
rc=0; CLAUDE_PROJECT_DIR="${CLAUDE_PROJECT_DIR:-$(wf_develop_root)}" "$HERE/lv-hook.sh" staging-deploy "$target" "$wt" || rc=$?
if [ "$rc" -eq 0 ]; then
  record ok "$head"; wf_event staging-deploy release "staging $target runs ${head:0:7}"
  echo "staging-deploy: $target runs ${head:0:7}"
else
  record failed "$head"; wf_event staging-deploy release "staging $target failed for ${head:0:7} (exit $rc)"
  echo "staging-deploy: deploying ${head:0:7} to $target failed (exit $rc)" >&2
fi
exit "$rc"
