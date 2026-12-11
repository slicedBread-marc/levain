#!/usr/bin/env bash
# lv-filing-push.sh [<artifact-id>]
#
# Pushes this project's develop to its upstream right after a filing lands, so
# the remote always shows current tickets (the coordinator's LVI-085). Called by
# lv-bug-new.sh after its commit — the one path every bug, request and notice
# takes, lv-dep-notify's included — and by /lv-brainstorm after a brief's commit.
#
# Best-effort, and never forced. It always exits 0: the filing is committed
# whatever happens here, and a push that fails must not read as a filing that
# failed. What happened is one line on stderr:
#
#   pushed develop → origin/develop (BUG-041)
#   not pushed — <why>
#
# Not pushed, and said so, when:
#   - levain.yml sets `filings: { push: false }` — a client with no remote, or
#     one whose develop only its operator pushes by hand
#   - develop has no upstream (`git branch -u origin/develop develop` sets one);
#     a fixture or a never-published repo stays quiet past this one line
#   - the remote refuses it (diverged, no rights, offline, no credentials). It
#     is reported, never retried with --force. A remote that already holds this
#     tip — a concurrent filing's push got there first — is not a refusal.
#
# Never prompts: GIT_TERMINAL_PROMPT=0 and ssh BatchMode, and the push is cut
# off after LV_FILING_PUSH_TIMEOUT seconds (default 30), because an unattended
# worker files bugs too and nobody is there to type a passphrase.
#
# WHY. A contributor's Claude reads tickets from the pushed develop to check for
# duplicates before filing. lv-dep-notify used to report "(not pushed — that
# project's own push)" and every session then asked the operator whether to push,
# so a filing sat invisible to that check until someone remembered.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lv-orch-lib.sh
source "$SELF_DIR/lv-orch-lib.sh"

case "${1:-}" in
  -h|--help) wf_usage; exit 0 ;;
  -*) wf_bad_option "$1" ;;
esac
id="${1:-}"
for_id="${id:+ ($id)}"

root=$(wf_develop_root 2>/dev/null) || { echo "not pushed — no develop checkout found$for_id" >&2; exit 0; }
cd "$root" || exit 0

case "$(wf_cfg filings.push true)" in
  false|no|off|0)
    echo "not pushed — filings.push is off in levain.yml$for_id" >&2; exit 0 ;;
esac

branch=develop
git rev-parse -q --verify "refs/heads/$branch" >/dev/null 2>&1 \
  || { echo "not pushed — no local $branch branch$for_id" >&2; exit 0; }

remote=$(git config --get "branch.$branch.remote" 2>/dev/null || true)
merge=$(git config --get "branch.$branch.merge" 2>/dev/null || true)
if [ -z "$remote" ] || [ -z "$merge" ] || [ "$remote" = "." ]; then
  echo "not pushed — $branch has no upstream$for_id" >&2
  exit 0
fi
merge="${merge#refs/heads/}"
tracking="refs/remotes/$remote/$merge"

tip=$(git rev-parse "refs/heads/$branch")

# Already there: nothing to send.
if git rev-parse -q --verify "$tracking" >/dev/null 2>&1 \
   && git merge-base --is-ancestor "$tip" "$tracking" 2>/dev/null; then
  echo "pushed $branch → $remote/$merge — already there$for_id" >&2
  exit 0
fi

secs="${LV_FILING_PUSH_TIMEOUT:-30}"
log=$(mktemp "${TMPDIR:-/tmp}/lv-filing-push.XXXXXX")
# The tip read above, not the branch name: a filing committed while this push
# runs is the next filing's push, and this one stays a fast-forward.
GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="${GIT_SSH_COMMAND:-ssh -o BatchMode=yes}" \
  git push --quiet "$remote" "$tip:refs/heads/$merge" >"$log" 2>&1 &
pid=$!
( sleep "$secs"; kill -TERM "$pid" 2>/dev/null; sleep 2; kill -KILL "$pid" 2>/dev/null ) \
  </dev/null >/dev/null 2>&1 &
wd=$!
rc=0
wait "$pid" 2>/dev/null || rc=$?
kill "$wd" 2>/dev/null || true
wait "$wd" 2>/dev/null || true

if [ "$rc" -eq 0 ]; then
  # Keep the tracking ref honest, so the next filing's "already there" holds.
  git update-ref "$tracking" "$tip" 2>/dev/null || true
  echo "pushed $branch → $remote/$merge$for_id" >&2
  rm -f "$log"
  exit 0
fi

# A concurrent filing pushed a later tip first, and its tracking ref says so.
if git rev-parse -q --verify "$tracking" >/dev/null 2>&1 \
   && git merge-base --is-ancestor "$tip" "$tracking" 2>/dev/null; then
  echo "pushed $branch → $remote/$merge — already there$for_id" >&2
  rm -f "$log"
  exit 0
fi

reason=$(grep -v '^[[:space:]]*$' "$log" | tail -1)
[ "$rc" -ge 128 ] && reason="no answer from $remote within ${secs}s"
rm -f "$log"
echo "not pushed — $remote refused $branch: ${reason:-git push exited $rc}. The filing is committed locally; push $branch by hand, never with --force$for_id" >&2
exit 0
