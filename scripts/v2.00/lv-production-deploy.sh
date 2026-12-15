#!/usr/bin/env bash
# lv-production-deploy.sh [--target]
#
# The production deploy for a project whose `main` is not deployed by pushing it.
# Most projects deploy from a CI workflow on push to `main`, and for them this
# says so and does nothing. A project that sets `deploy_target` in levain.yml
# (a server hosted CI cannot reach, for example) is deployed here instead:
#
#   1. find the worktree holding `main` (release-branches/main), pinning it
#      there when none does, and refuse unless it is clean and exactly what
#      origin/main holds — what runs in production is always a pushed commit,
#      as it is for a CI deploy;
#   2. run deploy_prebuild_command there, if set: the steps a CI deploy
#      workflow runs before building (fetching shared assets, generating files);
#   3. hand over to the production-deploy hook: lv-hook.sh production-deploy
#      <target> <worktree>.
#
# /lv-deploy runs it straight after `git push origin main` (step 14).
#
# Each run records its outcome for the pushed commit in the orchestrator dir
# (production-deploy: `ok <sha>` or `failed <sha>`). A CI deploy is retried by
# nothing either, but at least starts on the push; here a session that dies
# between the push and this call would leave production behind origin/main with
# nothing to notice it. So lv-list-deploy.sh offers DEPLOY while --pending says
# yes, and /lv-deploy step 4 runs this instead of reporting nothing to deploy.
# A commit that already failed is not pending: a human reads the failure first,
# and the next push makes a new one, or /lv-attend's stuck-gate retry runs
# --retry, which forgets the failure so the same commit is pending again.
# Clearing the attempt counter alone never re-dispatched it (three clients'
# LVI-002/009/096: the daemon said "nothing dispatchable" until main moved).
#
#   --target   print deploy_target ("" when pushing deploys) and exit 0
#   --pending  exit 0 when deploy_target is set and origin/main has no recorded
#              outcome; 1 otherwise. Prints nothing; local refs only
#   --status   print the recorded outcome (`ok <sha>`, `failed <sha>`, or nothing)
#   --retry    forget a `failed <sha>` record so that commit is pending again;
#              exit 0 when one was cleared, 1 when none was (an `ok` record is
#              never touched)
#
# Exit 0 deployed (or nothing to do); 1 the prebuild failed, nothing deployed;
# 2 refused (no main worktree, dirty, or not pushed); otherwise the hook's exit
# code, 64 when nothing implements the target.
set -euo pipefail

# shellcheck source=lv-orch-lib.sh
source "$(dirname "$0")/lv-orch-lib.sh"
HERE="$(cd "$(dirname "$0")" && pwd)"

target=$(wf_cfg deploy_target "")
STATE="$(wf_orch_dir)/production-deploy"
record() { printf '%s %s\n' "$1" "$2" > "$STATE"; }
case "${1:-}" in
  --target) printf '%s\n' "$target"; exit 0 ;;
  --status) cat "$STATE" 2>/dev/null || true; exit 0 ;;
  --retry)
    read -r outcome sha < "$STATE" 2>/dev/null || true
    if [ "${outcome:-}" = failed ]; then
      rm -f "$STATE"
      echo "production-deploy: cleared the failed deploy of ${sha:0:7}; it is pending again"; exit 0
    fi
    echo "production-deploy: no failed deploy recorded${outcome:+ (last: $outcome ${sha:0:7})}; nothing to retry"; exit 1 ;;
  --pending)
    [ -n "$target" ] || exit 1
    tip=$(git -C "$(wf_develop_root)" rev-parse -q --verify origin/main 2>/dev/null) || exit 1
    if [ "$(awk '{print $2}' "$STATE" 2>/dev/null)" = "$tip" ]; then exit 1; fi
    exit 0 ;;
esac
[ $# -eq 0 ] || { sed -n '2,40p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }

if [ -z "$target" ]; then
  echo "production-deploy: deploy_target is not set — pushing main is the deploy (a workflow on main, if the project has one). Nothing to do here."
  exit 0
fi

main_wt() { git worktree list --porcelain | awk '/^worktree /{w=substr($0,10)} /^branch refs\/heads\/main$/{print w; exit}'; }
wt=$(main_wt)
# No worktree holds main: pin it where /lv-deploy step 6 would. Step 4 runs this
# for a main an earlier run pushed (--pending), before step 6 has pinned
# anything, and the refusal that used to stand here sent that worker to pin it
# by hand (a client's LVI-001). A fresh pin is fast-forwarded to origin/main
# when it is only behind, so what deploys is still exactly a pushed commit.
if [ -z "$wt" ]; then
  root=$(wf_develop_root)
  if (cd "$root" && "$HERE/lv-worktree-pin.sh" main release-branches/main >/dev/null); then
    wt=$(main_wt)
    git -C "$wt" fetch -q origin main 2>/dev/null || true
    git -C "$wt" merge -q --ff-only origin/main >/dev/null 2>&1 || true
    echo "production-deploy: no worktree had main checked out; pinned it at ${wt#"$root"/}"
  fi
fi
[ -n "$wt" ] || { echo "production-deploy: no worktree has main checked out, and pinning release-branches/main failed (above)" >&2; exit 2; }
if [ -n "$(git -C "$wt" status --porcelain --untracked-files=no)" ]; then
  echo "production-deploy: $wt has uncommitted changes; refusing to deploy something that is not a commit" >&2; exit 2
fi
git -C "$wt" fetch -q origin main 2>/dev/null || true
head=$(git -C "$wt" rev-parse HEAD)
remote=$(git -C "$wt" rev-parse -q --verify origin/main 2>/dev/null || true)
if [ "$head" != "$remote" ]; then
  echo "production-deploy: main ($(git -C "$wt" rev-parse --short HEAD)) is not what origin/main holds (${remote:0:7}); push main first — production only runs a pushed commit" >&2
  exit 2
fi

pre=$(wf_cfg deploy_prebuild_command "")
if [ -n "$pre" ]; then
  echo "production-deploy: prebuild: $pre"
  if ! (cd "$wt" && bash -c "$pre"); then
    record failed "$head"
    echo "production-deploy: the prebuild failed; nothing was deployed" >&2; exit 1
  fi
fi

echo "production-deploy: deploying $(git -C "$wt" rev-parse --short HEAD) to $target"
rc=0; CLAUDE_PROJECT_DIR="${CLAUDE_PROJECT_DIR:-$(wf_develop_root)}" "$HERE/lv-hook.sh" production-deploy "$target" "$wt" || rc=$?
if [ "$rc" -eq 0 ]; then
  record ok "$head"; echo "production-deploy: $target runs ${head:0:7}"
else
  record failed "$head"; echo "production-deploy: deploying ${head:0:7} to $target failed (exit $rc); recorded, so it is not retried until main moves or --retry clears it" >&2
fi
exit "$rc"
