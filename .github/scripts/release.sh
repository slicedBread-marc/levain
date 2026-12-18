#!/usr/bin/env bash
# release.sh — tag the pushed version, and open a Release for a new minor.
#
# Run by .github/workflows/release.yml on a push to the public repo's main,
# from a full checkout (tags included), with GH_TOKEN set to the workflow's
# GITHUB_TOKEN (contents: write). Never run in the private library: the
# workflow's repository guard keeps it to the public copy.
#
#   VERSION is X.Y.Z. The pushed commit is tagged vX.Y.Z unless that tag
#   exists already, so a rerun finishes what a failed run started. When X.Y differs from the newest existing
#   v* tag's (or there is none, the first run), a GitHub Release vX.Y.0 is
#   created on the commit that first carried X.Y.0 (HEAD when none did, or
#   when that commit's .github/workflows differ from HEAD's), its
#   notes the CHANGELOG.md sections of every version after the previous
#   Release, up to X.Y.Z. On the first run, with no Release yet, the notes
#   are the current minor's sections only: nothing older is backfilled.
#   Patch versions are tagged only; their notes roll into the next minor's.
#
# The CHANGELOG has already passed check-denylist.sh in the private pre-push
# hook, so it is not scrubbed again here.
#
# Writes to $GITHUB_OUTPUT (when set): release=<tag or empty>, version=X.Y.Z.
# Exit 0 on success or a no-op; 1 on a failure.

set -euo pipefail

V=$(tr -d '[:space:]' < VERSION)
case "$V" in [0-9]*.[0-9]*.[0-9]*) ;; *) echo "release.sh: VERSION is not X.Y.Z: '$V'" >&2; exit 1 ;; esac
TAG="v$V"
out() { [ -n "${GITHUB_OUTPUT:-}" ] && printf '%s\n' "$1" >> "$GITHUB_OUTPUT"; return 0; }
out "version=$V"

git fetch --tags --force --quiet origin 2>/dev/null || true

# version_key X.Y.Z — sortable.
version_key() { awk -F. '{ printf "%06d%06d%06d\n", $1, $2, $3 }' <<< "$1"; }
if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
  echo "release.sh: $TAG exists already"
else
  git tag "$TAG" HEAD
  git push origin "refs/tags/$TAG"
  echo "release.sh: tagged $TAG"
fi

# A minor's Release is due until it exists, so one a failed run left out is
# opened by the next push, whichever patch that carries.
minor="${V%.*}"
REL="v$minor.0"
if gh release view "$REL" >/dev/null 2>&1; then
  echo "release.sh: Release $REL exists already; $V's notes roll into the next minor's"
  out "release="
  exit 0
fi

# The previous Release is the highest one below this minor, by version: gh
# lists Releases by creation, and the backfill of older ones (the
# coordinator's LVI-088) created them after newer ones.
cur=$(version_key "${minor}.0")
prev_rel=$(gh release list --limit 1000 --json tagName --jq '.[].tagName' 2>/dev/null \
  | sed 's/^v//' | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' \
  | while read -r t; do k=$(version_key "$t"); [ "$((10#$k))" -lt "$((10#$cur))" ] && printf '%s %s\n' "$k" "$t"; done \
  | sort | tail -1 | cut -d' ' -f2 || true)
# Sections with lo < version <= V; on the first run, lo is X.Y.-1, so only this minor.
if [ -n "$prev_rel" ]; then lo=$(version_key "$prev_rel"); else lo=$(version_key "${minor}.0"); lo=$((10#$lo - 1)); fi
hi=$(version_key "$V")
notes=$(mktemp)
awk -v lo="$lo" -v hi="$hi" '
  function key(v,   p) { split(v, p, "."); return sprintf("%06d%06d%06d", p[1], p[2], p[3]) + 0 }
  /^## [0-9]+\.[0-9]+\.[0-9]+/ { v = $2; take = (key(v) > lo + 0 && key(v) <= hi + 0) }
  /^## Unreleased/ { take = 0 }
  take { print }
' CHANGELOG.md > "$notes"
[ -s "$notes" ] || printf 'Levain %s.\n' "$V" > "$notes"

target=$(git log --reverse --format=%H -G "^${minor//./\\.}\\.0\$" -- VERSION | awk 'NR == 1')
# GitHub refuses the workflow token a new ref on a commit whose workflow files
# differ from the pushed ones (it needs the workflows permission), so such a
# minor's Release goes on the pushed commit instead.
if [ -n "$target" ] && ! git diff --quiet "$target" HEAD -- .github/workflows; then
  echo "release.sh: $minor.0's commit has other workflow files; the Release goes on the pushed commit"
  target=""
fi
[ -n "$target" ] || target=$(git rev-parse HEAD)
if ! git rev-parse -q --verify "refs/tags/$REL" >/dev/null; then
  git tag "$REL" "$target"
  git push origin "refs/tags/$REL"
fi
gh release create "$REL" --title "Levain $minor" --notes-file "$notes" --verify-tag
rm -f "$notes"
echo "release.sh: created Release $REL"
out "release=$REL"
