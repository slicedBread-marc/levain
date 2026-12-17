#!/usr/bin/env bash
# lv-findings-guard.sh <plan-dir>
#
# Only verify may clear a security finding (a client's LVI-069).
#
# For every `**Security**:` checkbox in findings.md (at any indentation, the
# way lv-findings-route.sh reads them) that is CHECKED, or that carries a scope
# tag (← PLAN-SCOPED / ← BROAD-SCOPE), the commit that introduced that state
# must be a `verify(` commit — what lv-verify's commits carry. "Introduced" is
# `git log -S '<line>' -1` on findings.md: the newest commit that changed how
# often that exact line occurs. For a wrapped finding both the checkbox line
# and the block's last line (where a tag sits) are judged.
#
# A state introduced by anything else — the implementer ticking its own
# finding, retagging it out of scope, a gate answer, a spec amendment — is
# restored: the box unchecked, the scope tag (and the bug id after it) removed,
# and ` — reopened: ticked outside verify` appended. One `findings-guard` event
# is logged per reopened line. The next verify round re-checks it and decides.
#
# Lines not yet committed are not judged. The router runs inside verify before
# verify commits, so an uncommitted tick is verify's own; the next run after it
# commits judges it like any other.
#
# Prints one line per reopened finding on stderr. Exit 0 always (it is run by
# the router, and a guard that cannot look must not block routing); exit 1
# only on a usage error or a plan directory that does not exist.

set -euo pipefail

# shellcheck source=lv-orch-lib.sh
source "$(dirname "$0")/lv-orch-lib.sh"

plan_dir="${1:-}"
[ -n "$plan_dir" ] || { echo "Usage: $0 <plan-dir>" >&2; exit 1; }

if [ "${plan_dir#/}" != "$plan_dir" ]; then
  resolved="$plan_dir"
elif [ -d "$PWD/$plan_dir" ]; then
  resolved="$PWD/$plan_dir"
else
  resolved="$(wf_develop_root)/$plan_dir"
fi
[ -d "$resolved" ] || { echo "lv-findings-guard: plan directory not found: $plan_dir" >&2; exit 1; }

findings="$resolved/findings.md"
[ -f "$findings" ] || exit 0

repo=$(cd "$resolved" && git rev-parse --show-toplevel 2>/dev/null) || exit 0
# The path git knows it by. Prefix-stripping $repo fails where the temp dir is
# a symlink (/var → /private/var on macOS).
rel=$(cd "$resolved" && git ls-files --full-name -- findings.md 2>/dev/null)
[ -n "$rel" ] || exit 0
committed=$(git -C "$repo" show "HEAD:$rel" 2>/dev/null) || exit 0

plan_id=$(basename "$resolved" | grep -oE "^($LV_PLN_RE)-[0-9]+" || basename "$resolved")
TAG_RE="[[:space:]]*(←|<-)[[:space:]]*(PLAN-SCOPED|BROAD-SCOPE)([[:space:]]+($LV_BUG_RE)-[0-9]+)?[[:space:]]*$"

# introduced_by_verify <physical line> → 0 when it is uncommitted (not judged)
# or the newest commit changing its occurrence count is a verify( commit.
introduced_by_verify() {
  local line="$1" subj
  printf '%s\n' "$committed" | grep -xF -- "$line" >/dev/null || return 0
  subj=$(git -C "$repo" log -1 -S"$line" --format=%s -- "$rel" 2>/dev/null || true)
  case "$subj" in verify\(*) return 0 ;; esac
  return 1
}

# Blocks: start line number and end line number of each security checkbox
# finding, using the flattener's rules (continuations until the next checkbox,
# heading, blank line or nested list item).
blocks=$(awk '
  function flush() { if (open) print start " " last; open = 0; nested = 0 }
  /^[[:space:]]*-[[:space:]]*\[[ xX]\]/ {
    flush()
    if ($0 ~ /^[[:space:]]*- \[[ xX]\][[:space:]]*\*\*Security\*\*:/) { open = 1; start = NR; last = NR }
    next
  }
  /^[[:space:]]*#{1,6}[[:space:]]/ { flush(); next }
  /^[[:space:]]*$/ { flush(); next }
  /^[[:space:]]+([-*+]|[0-9]+[.)])[[:space:]]/ { nested = 1; next }
  { if (open && !nested) last = NR }
  END { flush() }
' "$findings")

[ -n "$blocks" ] || exit 0

reopen=""
while read -r s e; do
  first=$(sed -n "${s}p" "$findings")
  lastl=$(sed -n "${e}p" "$findings")
  checked=""; tagged=""
  printf '%s' "$first" | grep -E '^[[:space:]]*- \[[xX]\]' >/dev/null && checked=1
  printf '%s' "$lastl" | grep -E -- "$TAG_RE" >/dev/null && tagged=1
  [ -n "$checked$tagged" ] || continue
  if introduced_by_verify "$first" && { [ "$s" = "$e" ] || introduced_by_verify "$lastl"; }; then
    continue
  fi
  reopen="$reopen $s:$e"
done <<< "$blocks"

[ -n "$reopen" ] || exit 0

tmp=$(mktemp "${TMPDIR:-/tmp}/wf-guard.XXXXXX")
trap 'rm -f "$tmp"' EXIT
REOPEN="$reopen" TAGRE="$TAG_RE" awk '
  BEGIN {
    n = split(ENVIRON["REOPEN"], pairs, " ")
    for (i = 1; i <= n; i++) { split(pairs[i], p, ":"); first[p[1]] = 1; last[p[2]] = 1 }
  }
  {
    line = $0
    if (NR in first) sub(/- \[[xX]\]/, "- [ ]", line)
    if (NR in last) {
      sub(ENVIRON["TAGRE"], "", line)
      sub(/[[:space:]]+$/, "", line)
      line = line " — reopened: ticked outside verify"
      print line > "/dev/stderr"
    }
    print line
  }
' "$findings" 2>"$tmp.err" > "$tmp"
cat "$tmp" > "$findings"

while IFS= read -r l; do
  [ -n "$l" ] || continue
  echo "lv-findings-guard: reopened, ticked or tagged outside verify: $l" >&2
  wf_event findings-guard "$plan_id" "reopened: $(printf '%s' "$l" | cut -c1-160)" 2>/dev/null || true
done < "$tmp.err"
rm -f "$tmp.err"
exit 0
