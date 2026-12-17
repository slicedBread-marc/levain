#!/usr/bin/env bash
# release.sh — tag the pushed version, and open a Release for a new minor.
#
# Run by .github/workflows/release.yml on a push to the public repo's main,
# from a full checkout (tags included), with GH_TOKEN set to the workflow's
# GITHUB_TOKEN (contents: write). Never run in the private library: the
# workflow's repository guard keeps it to the public copy.
#
#   VERSION is X.Y.Z. If the tag vX.Y.Z exists, nothing happens. Otherwise the
#   pushed commit is tagged vX.Y.Z. When X.Y differs from the newest existing
#   v* tag's (or there is none, the first run), a GitHub Release vX.Y.0 is
#   created on the commit that first carried X.Y.0 (HEAD when none did), its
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
if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
  echo "release.sh: $TAG exists already; nothing to do"
  out "release="
  exit 0
fi

# version_key X.Y.Z — sortable.
version_key() { awk -F. '{ printf "%06d%06d%06d\n", $1, $2, $3 }' <<< "$1"; }
newest_tag=$(git tag -l 'v[0-9]*.[0-9]*.[0-9]*' | sed 's/^v//' \
  | while IFS= read -r t; do printf '%s %s\n' "$(version_key "$t")" "$t"; done | sort | tail -1 | cut -d' ' -f2)

git tag "$TAG" HEAD
git push origin "refs/tags/$TAG"
echo "release.sh: tagged $TAG"

minor="${V%.*}"
if [ -n "$newest_tag" ] && [ "${newest_tag%.*}" = "$minor" ]; then
  echo "release.sh: $V is a patch of $minor; its notes roll into the next minor's Release"
  out "release="
  exit 0
fi

REL="v$minor.0"
if gh release view "$REL" >/dev/null 2>&1; then
  echo "release.sh: Release $REL exists already"
  out "release="
  exit 0
fi

prev_rel=$(gh release list --limit 1 --json tagName --jq '.[0].tagName // ""' 2>/dev/null || true)
prev_rel="${prev_rel#v}"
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
[ -n "$target" ] || target=$(git rev-parse HEAD)
if ! git rev-parse -q --verify "refs/tags/$REL" >/dev/null; then
  git tag "$REL" "$target"
  git push origin "refs/tags/$REL"
fi
gh release create "$REL" --title "Levain $minor" --notes-file "$notes" --verify-tag
rm -f "$notes"
echo "release.sh: created Release $REL"
out "release=$REL"
