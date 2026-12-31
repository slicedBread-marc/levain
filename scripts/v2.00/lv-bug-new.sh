#!/usr/bin/env bash
# lv-bug-new.sh "<title>" [options]
#
# Files a bug: allocates its ID through the counter, writes bug.md in the shape
# the rest of the pipeline parses, and commits it.
#
#   --severity  Critical|High|Medium|Low   (default: Medium)
#   --kind      bug|request|notice         (default: bug — request is a capability ask, not a
#                                           defect; notice is an upstream change announcement
#                                           filed by lv-dep-notify.sh, not local to this project)
#   --source    <who filed it>             (default: human; agents pass agent:lv-verify etc.)
#   --project   <repo or app>
#   --slug      <kebab-case>               (default: derived from the title)
#   --description / --steps / --expected / --actual / --links / --notes  <text>
#   --no-commit                            leave it staged for the caller (and unpushed)
#   --regresses PLN-NNN|pre-existing|unknown  the shipped plan this bug escaped from
#                                           (a client's LVI-075): writes `**Regresses:**`
#                                           in bug.md, read by lv-quality.sh's escape rate.
#                                           A person proposes it from `git log` on the files
#                                           named; a worker names a plan only when one
#                                           completed plan clearly touched the code
#   --lane      express|trusted|normal     (default: normal) declare the express lane —
#                                           no human gate, if the written plan passes
#                                           lv-lane.sh's eligibility check. `trusted`
#                                           also waives that check's warnings while the
#                                           project is pre-launch (plain express when it
#                                           is not). A human's statement: refused under
#                                           LV_UNATTENDED=1. Not given, the
#                                           operator's standing lane.default in
#                                           levain.yml applies (below); `normal`
#                                           opts one report out of it
#   --lane-by   <who>                      who declared it (default: git user.name)
#   --contributor <ref>                    the work comes from a contributor (inbox#12,
#                                           a Task handback): writes `**Contributor:**`
#                                           and a contributor-source event. It then
#                                           always holds spec-approval for the operator
#                                           and never takes the express or trusted lane
#                                           (the coordinator's LVI-084; wf_contributor_source)
#   --group     <slug>                     file straight into an intake group, opening it
#                                           if absent (lv-bug-group.sh): held off /lv-spec
#                                           until the overseer seals it. Refused under
#                                           LV_UNATTENDED=1. A bug whose --links says
#                                           "Amends BUG-NNN" joins that bug's Open group
#                                           without being told (LVI-024)
#
# Output is an eval contract:
#   BUG_ID='BUG-041'
#   BUG_DIR='bugs/open/BUG-041-login-crash'
# Everything else goes to stderr.
#
# THE STANDING LANE (the coordinator's LVI-075)
#
#   lane:
#     default: trusted        # or express
#     set_by: "Op Erator"
#     set_on: 2026-12-08
#
# The operator's declaration for every report they or a coordinator file here,
# so nobody has to remember --lane on each one. It is read only when --lane was
# not given, while the project is pre-launch (wf_prelaunch), and only with
# set_by and set_on, because a lane is somebody's statement. A worker's own
# filing never gets it: not under LV_UNATTENDED=1, not with an agent: source,
# not from another project that is no coordinator. lv-lane.sh drops the
# declaration once the project is live.
#
# WHY THIS EXISTS
#
# Every skill that files a bug — lv-bug, lv-verify's broad-scope security path,
# lv-implement's out-of-scope defect path — carried the same instruction as a
# comment: "create bugs/open/BUG-NNN-<slug>/bug.md with these fields". A comment
# addressed to a model is a suggestion. client-a filed BUG-051 and BUG-052 by
# hand without going near lv-counter-next.sh, then reported that no script for
# this existed at all and reached for a `lv-bug-new.sh` that wasn't there
# (WFI-133). The counter is described everywhere as the only allocator; it is
# only actually the only allocator if using it is easier than not.
#
# Exit 0 on success, 1 on error.

set -euo pipefail

SELF_DIR="$(cd "$(dirname "$0")" && pwd)"

# Bug work is develop-root work: the paths below are relative, and a verify or
# implement worker's CWD is inside a feature worktree, where bugs/ is excluded.
# shellcheck source=lv-orch-lib.sh
source "$(dirname "$0")/lv-orch-lib.sh"

cd "$(wf_develop_root)"   # plans/* is develop-root work — see lv-orch-lib.sh

title=""
severity="Medium"
kind="bug"
source_who="human"
project=""
slug=""
description=""
steps=""
expected=""
actual=""
links=""
notes=""
do_commit=true
lane=""
lane_by=""
lane_why=""
group=""
contributor=""
regresses=""

while [ $# -gt 0 ]; do
  case "$1" in
    --severity)    severity="${2:?--severity requires a value}"; shift 2 ;;
    --kind)        kind="${2:?--kind requires a value}"; shift 2 ;;
    --source)      source_who="${2:?--source requires a value}"; shift 2 ;;
    --project)     project="${2:?--project requires a value}"; shift 2 ;;
    --slug)        slug="${2:?--slug requires a value}"; shift 2 ;;
    --description) description="${2:?--description requires a value}"; shift 2 ;;
    --steps)       steps="${2:?--steps requires a value}"; shift 2 ;;
    --expected)    expected="${2:?--expected requires a value}"; shift 2 ;;
    --actual)      actual="${2:?--actual requires a value}"; shift 2 ;;
    --links)       links="${2:?--links requires a value}"; shift 2 ;;
    --notes)       notes="${2:?--notes requires a value}"; shift 2 ;;
    --no-commit)   do_commit=false; shift ;;
    --lane)        lane="${2:?--lane requires a value}"; shift 2 ;;
    --lane-by)     lane_by="${2:?--lane-by requires a name}"; shift 2 ;;
    --contributor) contributor="${2:?--contributor requires the source, e.g. inbox#12}"; shift 2 ;;
    --group)       group="${2:?--group requires a slug}"; shift 2 ;;
    --regresses)   regresses="${2:?--regresses requires PLN-NNN, pre-existing or unknown}"; shift 2 ;;
    -*) echo "Unknown option: $1" >&2; exit 1 ;;
    *)  if [ -z "$title" ]; then title="$1"; else
          echo "Error: unexpected argument '$1' — the title is one argument, quote it" >&2; exit 1
        fi; shift ;;
  esac
done

if [ -z "$title" ]; then
  echo "Usage: $0 \"<title>\" [--severity Critical|High|Medium|Low] [--source <who>] [--slug <kebab>] ..." >&2
  exit 1
fi

case "$severity" in
  Critical|High|Medium|Low) ;;
  *) echo "Error: --severity must be Critical, High, Medium or Low (got '$severity')" >&2; exit 1 ;;
esac

if [ -n "$regresses" ]; then
  if [[ "$regresses" =~ ^($LV_PLN_RE)-[0-9]+$ ]] || [ "$regresses" = pre-existing ] || [ "$regresses" = unknown ]; then :
  else
    echo "Error: --regresses must be $LV_PLN-NNN, pre-existing or unknown (got '$regresses')" >&2; exit 1
  fi
fi

case "$kind" in
  bug|request|notice) ;;
  *) echo "Error: --kind must be 'bug', 'request' or 'notice' (got '$kind')" >&2; exit 1 ;;
esac

# Contributor work never takes a lane: not by --lane, not by lane.default
# (the coordinator's LVI-084). The source is one token, because it is read back
# as one (wf_contributor_source).
if [ -n "$contributor" ]; then
  if ! [[ "$contributor" =~ ^[A-Za-z0-9#:._/-]+$ ]]; then
    echo "Error: --contributor takes one token naming the source (inbox#12, task:TSK-004), not '$contributor'. Nothing was filed." >&2
    exit 1
  fi
  case "$lane" in
    ""|normal) lane=normal ;;
    *) echo "Error: --lane $lane on contributor work: a contributor's work never takes the express or trusted lane (LVI-084). Nothing was filed." >&2
       exit 1 ;;
  esac
fi

# No --lane: the operator's standing declaration, when this is the operator's or
# a coordinator's filing. LV_GROUP_FROM is how lv-dep-notify.sh says which kind
# of project is calling.
if [ -z "$lane" ]; then
  lane=normal
  standing=$(wf_cfg lane.default "")
  case "$source_who" in
    # The monthly grouped dependency bug — patch and minor updates only — may
    # take a standing trusted lane; nothing else an agent files does (a
    # client's LVI-086).
    agent:deps) { [ "${LV_DEPS_GROUPED:-}" = 1 ] && [ "$standing" = trusted ]; } || standing="" ;;
    agent:*) standing="" ;;
    cross-project:*) case "${LV_GROUP_FROM:-}" in coordinator:*) ;; *) standing="" ;; esac ;;
  esac
  if [ "${LV_UNATTENDED:-}" = "1" ] || ! wf_prelaunch; then standing=""; fi
  case "$standing" in
    ""|normal|null|'~') ;;
    express|trusted)
      set_by=$(wf_cfg lane.set_by ""); set_on=$(wf_cfg lane.set_on "")
      if [ -n "$set_by" ] && [[ "$set_on" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
        lane="$standing"; lane_by="$set_by"
        lane_why=" by lane.default in levain.yml, set $set_on"
        echo "lv-bug-new: $standing lane, from lane.default in levain.yml ($set_by, $set_on); --lane normal opts out" >&2
      else
        echo "Note: lane.default is ignored — it needs lane.set_by and lane.set_on (YYYY-MM-DD). Filing in the normal lane." >&2
      fi ;;
    *) echo "Note: lane.default '$standing' is ignored — expected trusted or express. Filing in the normal lane." >&2 ;;
  esac
fi

case "$lane" in
  normal|express|trusted) ;;
  *) echo "Error: --lane must be 'express', 'trusted' or 'normal' (got '$lane')" >&2; exit 1 ;;
esac

# Checked before a number is allocated: a refused declaration must not leave a
# bug behind that the filer believes is in the express lane (LVI-025).
if [ "$lane" != normal ] && [ "${LV_UNATTENDED:-}" = "1" ]; then
  echo "Error: --lane express is a human's statement, and this is an unattended worker (LV_UNATTENDED=1)." >&2
  echo "       A worker never declares its own work safe to ship unseen. Nothing was filed." >&2
  exit 1
fi
[ -n "$lane_by" ] || lane_by=$(git config user.name 2>/dev/null || whoami)
# Trust waives the lane's warnings only while there are no users to protect
# (lv-lane.sh, TRUSTED). Filed anyway on a live project — as plain express —
# because a dependent filing into several projects cannot know each one's tier.
lane_kind=express; lane_tag=""
if [ "$lane" = trusted ]; then
  if wf_prelaunch; then
    lane_kind="express, trusted"; lane_tag=" (trusted)"
  else
    echo "Note: --lane trusted needs a pre-launch project (projectProfile.tier / live_from); this one is not — filing as plain express." >&2
  fi
  lane=express
fi

# An intake group is the overseer's (lv-bug-group.sh): refused before a number
# is allocated, for the same reason as the express lane above.
if [ -n "$group" ] && [ "${LV_UNATTENDED:-}" = "1" ]; then
  echo "Error: --group holds intake for the overseer, and this is an unattended worker (LV_UNATTENDED=1). Nothing was filed." >&2
  exit 1
fi
if [ -n "$group" ] && ! [[ "$group" =~ ^[a-z0-9][a-z0-9-]*$ ]]; then
  echo "Error: --group '$group' is not a kebab-case slug. Nothing was filed." >&2
  exit 1
fi
# A correction joins the batch it corrects. Without this, an amender filed
# after its target was grouped would be the one bug of the batch left
# offered on its own — the exact failure the group exists to stop (LVI-024).
if [ -z "$group" ] && [ -n "$links" ] && [ "${LV_UNATTENDED:-}" != "1" ]; then
  for t in $(printf '%s' "$links" | grep -oE "Amends[[:space:]]+($LV_BUG_RE)-[0-9]+" | grep -oE "($LV_BUG_RE)-[0-9]+" || true); do
    loc=$(wf_bug_md "$t"); [ -n "$loc" ] || continue
    g=$(wf_bug_field "${loc#*$'\t'}" Group)
    if [ -n "$g" ] && [ "$(wf_group_field "$g" Status)" = "Open" ]; then
      group="$g"; echo "lv-bug-new: amends $t, which is in open intake group $g — joining it" >&2; break
    fi
  done
fi

# Derive the slug from the title when none was given: lowercase, non-alphanumerics
# to single hyphens, trimmed, capped at 6 words so the folder name stays readable.
if [ -z "$slug" ]; then
  slug=$(printf '%s' "$title" \
    | tr '[:upper:]' '[:lower:]' \
    | sed -e 's/[^a-z0-9]\{1,\}/-/g' -e 's/^-//' -e 's/-$//' \
    | awk -F'-' '{ n = (NF > 6) ? 6 : NF; out = $1; for (i = 2; i <= n; i++) out = out "-" $i; print out }' \
    | sed -E 's/-(a|an|the|of|on|in|to|is|it|at|by|for|and|or|when|with|from|that)$//')
fi
[ -n "$slug" ] || slug="untitled"

# The counter is the allocator, and it commits its own increment — an
# allocation that is not committed can be taken back by a stash or a concurrent
# checkout, and the same number then goes out twice.
bug_id=$("$SELF_DIR/lv-counter-next.sh" bug)
bug_dir="bugs/open/$bug_id-$slug"

kind_label="Bug"
[ "$kind" = "request" ] && kind_label="Request"
[ "$kind" = "notice" ] && kind_label="Notice"

if [ -e "$bug_dir" ]; then
  echo "Error: $bug_dir already exists — refusing to overwrite it" >&2
  exit 1
fi

mkdir -p "$bug_dir"

{
  printf '# %s\n\n' "$title"
  printf '> **Status:** Open\n'
  printf '> **ID:** %s\n' "$bug_id"
  printf '> **Kind:** %s\n' "$kind_label"
  printf '> **Filed:** %s\n' "$(date +%Y-%m-%d)"
  [ -n "$project" ] && printf '> **Project:** %s\n' "$project"
  printf '> **Severity:** %s\n' "$severity"
  printf '> **Source:** %s\n' "$source_who"
  [ -n "$contributor" ] && printf '> **Contributor:** %s — the operator answers spec-approval; no express or trusted lane (LVI-084)\n' "$contributor"
  printf '> **Plan:** _(none — link added by /lv-spec when a fix plan is created)_\n'
  printf '> **Links:** %s\n' "${links:-_(none)_}"
  [ -n "$regresses" ] && printf '> **Regresses:** %s\n' "$regresses"
  [ "$lane" = express ] && printf '> **Lane:** %s (declared by %s, %s)\n' "$lane_kind" "$lane_by$lane_why" "$(wf_today)"
  printf '\n## Description\n%s\n' "${description:-TBD}"
  printf '\n## Steps to Reproduce\n%s\n' "${steps:-TBD}"
  printf '\n## Expected\n%s\n' "${expected:-TBD}"
  printf '\n## Actual\n%s\n' "${actual:-TBD}"
  printf '\n## Notes\n%s\n' "${notes:-—}"
} > "$bug_dir/bug.md"

echo "$bug_id filed → $bug_dir" >&2

# The contributor mark's second copy, outside the text (wf_contributor_source).
[ -n "$contributor" ] && wf_event contributor-source "$bug_id" "$contributor"

# The events.log line is what lv-lane.sh corroborates the header field with: a
# Lane field typed into a bug by anything else does not count.
if [ "$lane" = express ]; then
  wf_event lane-declare "$bug_id" "express declared by $lane_by$lane_why$lane_tag"
  "$SELF_DIR/lv-lane.sh" precheck "$bug_id" || true
fi

if $do_commit; then
  # >&2: stdout is the eval contract above, and lv-commit.sh reports what it
  # committed on stdout. A caller running `eval "$(lv-bug-new.sh …)"` would
  # otherwise execute that report as shell.
  if ! "$SELF_DIR/lv-commit.sh" "bug($bug_id): $title" --add "$bug_dir" >&2; then
    echo "lv-bug-new: $bug_dir is written but could not be committed — commit it before another worker does" >&2
  fi
fi

if [ -n "$group" ]; then
  if $do_commit; then
    "$SELF_DIR/lv-bug-group.sh" add "$group" "$bug_id" \
      --create "opened by filing $bug_id ($source_who)" >&2 \
      || echo "lv-bug-new: $bug_id is filed but NOT in group $group — it is offered to /lv-spec on its own. lv-bug-group.sh add $group $bug_id" >&2
  else
    echo "lv-bug-new: --no-commit — $bug_id is not added to group $group; run lv-bug-group.sh add $group $bug_id once it is committed" >&2
  fi
fi

# A burst of filings from one batch starts a surge by itself (lv-surge.sh, the
# coordinator's LVI-080): five from the same intake group, or else the same
# source, within an hour. Every filing comes through here — lv-dep-notify, /lv-bug,
# a sweep — so this is the one place that sees the whole batch. Best-effort:
# its stdout is discarded because ours is the eval contract; the line saying a
# surge started reaches the filer on stderr.
# Not into an Open group: nothing in it can be worked until it is sealed, so a
# surge would only add workers for everything else (the coordinator's LVI-116).
if $do_commit && ! { [ -n "$group" ] && grep -qE '^> \*\*Status:\*\* Open' "$(wf_develop_root)/bugs/groups/$group.md" 2>/dev/null; }; then
  "$SELF_DIR/lv-surge.sh" --filed "${group:-$source_who}" >/dev/null || true
fi

# The filing is published as soon as it is committed (the coordinator's
# LVI-085): a contributor's duplicate check reads the pushed develop, so a
# filing left local is invisible to it. lv-filing-push.sh is best-effort, never
# forces, always exits 0 and says on stderr what it did; filings.push: false in
# levain.yml turns it off. Last, so the group's own commit rides along.
if $do_commit; then
  "$SELF_DIR/lv-filing-push.sh" "$bug_id" >/dev/null || true
fi

printf "BUG_ID='%s'\n" "$bug_id"
printf "BUG_DIR='%s'\n" "$bug_dir"
