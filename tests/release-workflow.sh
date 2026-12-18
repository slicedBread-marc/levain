#!/usr/bin/env bash
# release-workflow.sh — .github/scripts/release.sh, the public release job
# (the coordinator's LVI-087), against a local bare remote and a stubbed gh.
#
#   1. The first run tags the current VERSION and opens one Release for the
#      current minor, with only that minor's CHANGELOG sections.
#   2. A second run of the same VERSION does nothing.
#   3. A patch is tagged only.
#   4. The next minor opens its Release with every section since the last one.
#   5. A push that jumps past X.Y.0 tags the pushed commit and opens vX.Y.0 on
#      the commit that first carried X.Y.0.
#   6. A rerun after a run that tagged but opened no Release opens it.
#   7. When X.Y.0's commit has other workflow files than the pushed one, the
#      Release goes on the pushed commit (the workflow token cannot tag it).
#   8. Releases of older versions created later (the LVI-088 backfill) do
#      not become "the previous Release": it is the highest below, by version.
#
# Usage: ./tests/release-workflow.sh     Exit 0 if all pass, 1 on any failure.

set -uo pipefail
LIB_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REL="$LIB_ROOT/.github/scripts/release.sh"
PASS=0; FAIL=0
T=$(cd "$(mktemp -d)" && pwd -P); trap 'rm -rf "$T"' EXIT
ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "expected [$3], got [$2]"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1" "no [$3] in: $2" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1" "found [$3] in: $2" ;; *) ok "$1" ;; esac; }
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

# A stub gh: Releases are files in $T/releases/<tag> holding notes and target.
mkdir -p "$T/bin" "$T/releases"
cat > "$T/bin/gh" <<STUB
#!/usr/bin/env bash
case "\$1 \$2" in
  "release view") [ -f "$T/releases/\$3" ] ;;
  "release list") ls -tr "$T/releases" ;;
  "release create")
    tag="\$3"; shift 3; notes=""; target=""
    while [ \$# -gt 0 ]; do case "\$1" in --notes-file) notes="\$2"; shift 2 ;; --target) target="\$2"; shift 2 ;; *) shift ;; esac; done
    git rev-parse -q --verify "refs/tags/\$tag" >/dev/null || { echo "no tag \$tag" >&2; exit 1; }
    { echo "target=\$(git rev-parse "\$tag^{commit}")"; cat "\$notes"; } > "$T/releases/\$tag"; sleep 1 ;;
  *) exit 1 ;;
esac
STUB
chmod +x "$T/bin/gh"; export PATH="$T/bin:$PATH"
# gh release list's --jq is not run by the stub: it prints every tag, oldest
# created first, as a real list's order would not be relied on.

git init -q --bare "$T/remote.git"
git clone -q "$T/remote.git" "$T/w" 2>/dev/null; cd "$T/w" || exit 1
printf '# Changelog\n\n## Unreleased\n\n## 1.1.0 — 2026-01-01\n\n- old\n' > CHANGELOG.md
commit() {  # <version> — VERSION and a CHANGELOG section for it, committed and pushed
  printf '%s\n' "$1" > VERSION
  awk -v v="$1" '{ print } /^## Unreleased/ { print ""; print "## " v " — 2026-02-01"; print ""; print "- change " v }' CHANGELOG.md > c && mv c CHANGELOG.md
  git add -A && git commit -qm "v$1" && git push -q origin HEAD:main 2>/dev/null
}
run() { bash ${RELX:-} "$REL" 2>&1; }

echo "── first run ──"
commit 1.1.0; commit 1.2.0
out=$(run)
has "it tags the pushed version" "$(git ls-remote --tags origin)" "refs/tags/v1.2.0"
assert_eq "one Release, for the current minor" "v1.2.0" "$(ls "$T/releases" | xargs)"
notes=$(cat "$T/releases/v1.2.0")
has "its notes are this minor's section" "$notes" "- change 1.2.0"
hasnt "and nothing older" "$notes" "1.1.0"
hasnt "nor the Unreleased heading" "$notes" "Unreleased"

echo "── the same version again ──"
out=$(run)
has "is a no-op" "$out" "exists already"
assert_eq "still one Release" "1" "$(ls "$T/releases" | wc -l | xargs)"

echo "── a patch ──"
commit 1.2.1; out=$(run)
has "is tagged" "$(git ls-remote --tags origin)" "refs/tags/v1.2.1"
assert_eq "and opens no Release" "1" "$(ls "$T/releases" | wc -l | xargs)"

echo "── the next minor ──"
commit 1.2.2; commit 1.3.0; out=$(run)
has "opens its Release" "$(ls "$T/releases" | xargs)" "v1.3.0"
notes=$(cat "$T/releases/v1.3.0")
has "with the patches since the last Release" "$notes" "- change 1.2.1"
has "an untagged one included" "$notes" "- change 1.2.2"
has "and its own" "$notes" "- change 1.3.0"
hasnt "but not the last Release's" "$notes" "- change 1.2.0"

echo "── a push that jumps past X.Y.0 ──"
commit 1.4.0; first=$(git rev-parse HEAD); commit 1.4.1; out=$(run)
has "the pushed commit is tagged" "$(git ls-remote --tags origin)" "refs/tags/v1.4.1"
has "v1.4.0 is opened" "$(ls "$T/releases" | xargs)" "v1.4.0"
assert_eq "on the commit that first carried 1.4.0" "target=$first" "$(head -1 "$T/releases/v1.4.0")"
has "its notes reach the pushed version" "$(cat "$T/releases/v1.4.0")" "- change 1.4.1"

echo "── a rerun after a failure past the tag ──"
commit 1.5.0; git tag v1.5.0 HEAD && git push -q origin refs/tags/v1.5.0 2>/dev/null
out=$(run)
has "opens the Release the failed run left out" "$(ls "$T/releases")" "v1.5.0"
rm "$T/releases/v1.5.0"; commit 1.5.1; out=$(run)
has "and so does the next patch's push" "$(ls "$T/releases")" "v1.5.0"

echo "── X.Y.0's commit has other workflow files ──"
commit 1.6.0; mkdir -p .github/workflows; echo 'name: ci' > .github/workflows/ci.yml
commit 1.6.1; out=$(run)
has "v1.6.0 is opened" "$(ls "$T/releases")" "v1.6.0"
assert_eq "on the pushed commit instead" "target=$(git rev-parse HEAD)" "$(head -1 "$T/releases/v1.6.0")"
has "and says why" "$out" "other workflow files"

echo "── older Releases created after newer ones ──"
git tag v1.0.0 "$(git rev-list --max-parents=0 HEAD)" && git push -q origin refs/tags/v1.0.0 2>/dev/null
printf 'target=x\n- backfilled\n' > "$T/releases/v1.0.0"; sleep 1
commit 1.6.2; commit 1.7.0; out=$(run)
notes=$(cat "$T/releases/v1.7.0")
has "the next minor's notes start after its own previous Release" "$notes" "- change 1.6.2"
hasnt "not after the backfilled one" "$notes" "- change 1.5.0"

echo
echo "Passed: $PASS   Failed: $FAIL"
[ "$FAIL" -eq 0 ]
