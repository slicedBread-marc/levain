#!/usr/bin/env bash
# lv-fresh-account.sh <suffix>
#
# A sign-in no earlier criterion has used, for a headless criterion that
# changes what an account holds (a client's LVI-063).
#
# lv-docker-up.sh provisions one account set, and every criterion after the
# first inherits whatever the ones before it did to that account. A client's
# accepting session found "the learner account finished its evaluation on my
# last run" and made a fresh account by hand; reused state can pass or fail a
# criterion for reasons that have nothing to do with the build, and two sign-in
# rate-limit errors in a month came from reusing one account.
#
# Config (levain.yml, optional):
#   test_account_fresh_command: eval'd with FEATURE_PORT and ACCOUNT_SUFFIX
#     exported. Prints ONE line on stdout: the sign-in identifier, usable as
#     test_signin_url's {account}. Anything else it has to say goes to stderr.
#
# <suffix> is what makes the account unique; lv-test, its level 2 and
# lv-accept pass c<N>-<build short sha>, so a rerun on the same build reuses
# the criterion's own account and nothing else does.
#
# Output (eval-safe), exit 0:
#   FRESH_ACCOUNT='<identifier>'          empty when unavailable
#   FRESH_ACCOUNT_AVAILABLE='true|false'
#   FRESH_SIGNIN_URL='<url>'              test_signin_url with {account},
#                                         {origin}, {port} and {return}=/ filled
#                                         in; empty when either is unset
#   FRESH_ACCOUNT_NOTE='<line>'           with the key unset: the one line the
#                                         caller records in test-progress.md,
#                                         once — never an error
#
# Exit 1 only when the command is set and fails or prints nothing: that is a
# setup failure (reason: setup-failed), not a criterion result. Exit 2 usage.

set -uo pipefail

# shellcheck source=lv-orch-lib.sh
source "$(dirname "$0")/lv-orch-lib.sh"

case "${1:-}" in
  -h|--help) sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  ""|-*) echo "Usage: $0 <suffix>   (e.g. c3-a1b2c3d)" >&2; exit 2 ;;
esac
suffix="$1"

cmd=$(wf_cfg test_account_fresh_command "")
if [ -z "$cmd" ]; then
  wf_emit FRESH_ACCOUNT ""
  wf_emit FRESH_ACCOUNT_AVAILABLE false
  wf_emit FRESH_SIGNIN_URL ""
  wf_emit FRESH_ACCOUNT_NOTE "fresh accounts unavailable — no test_account_fresh_command in levain.yml; criteria use test_account_note's accounts"
  exit 0
fi

export FEATURE_PORT="${FEATURE_PORT:-}" ACCOUNT_SUFFIX="$suffix"
out=$(eval "$cmd" < /dev/null) ; rc=$?
account=$(printf '%s\n' "$out" | awk 'NF { last = $0 } END { print last }' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
if [ "$rc" -ne 0 ] || [ -z "$account" ]; then
  echo "lv-fresh-account: test_account_fresh_command failed (exit $rc${account:+, printed '$account'}${account:-, printed nothing}) for suffix $suffix — a setup failure, not a result" >&2
  exit 1
fi

urlenc() {
  local s="$1" i c out=""
  for (( i = 0; i < ${#s}; i++ )); do
    c="${s:i:1}"
    case "$c" in
      [a-zA-Z0-9.~_-]) out="$out$c" ;;
      *) out="$out$(printf '%%%02X' "'$c")" ;;
    esac
  done
  printf '%s' "$out"
}

url=""
template=$(wf_cfg test_signin_url "")
if [ -n "$template" ]; then
  url="$template"
  url="${url//\{account\}/$(urlenc "$account")}"
  url="${url//\{origin\}/http://localhost:${FEATURE_PORT}}"
  url="${url//\{port\}/${FEATURE_PORT}}"
  url="${url//\{return\}/%2F}"
fi

wf_emit FRESH_ACCOUNT "$account"
wf_emit FRESH_ACCOUNT_AVAILABLE true
wf_emit FRESH_SIGNIN_URL "$url"
wf_emit FRESH_ACCOUNT_NOTE ""
exit 0
