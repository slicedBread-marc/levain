#!/usr/bin/env bash
# tests/changelog.sh — githooks/pre-commit turns CHANGELOG.md's Unreleased lines
# into the new version's section, refuses a version with no entry unless
# LV_CHANGELOG=skip, and a retry after commit-msg's refusal stamps the same
# section again instead of refusing or duplicating it (LVI-089).
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
pass=0 fail=0
ok()   { echo "  ✓ $1"; pass=$((pass+1)); }
bad()  { echo "  ✗ $1"; fail=$((fail+1)); }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected $2, got $3)"; fi; }
unset LV_BUMP WF_BUMP LV_CHANGELOG

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cd "$T" && git init -q -b main && git config user.email t@example.com && git config user.name t
mkdir hooks && cp "$HERE/githooks/pre-commit" hooks/ && echo hooks > .git/info/exclude
echo "1.4.2" > VERSION && git add VERSION && git commit -qm init --no-verify
git config core.hooksPath hooks
today=$(date +%F)
entry() { awk -v e="- $1" '{ print } /^## Unreleased/ { print ""; print e }' CHANGELOG.md > c && mv c CHANGELOG.md; }
heads() { git show HEAD:CHANGELOG.md | grep '^## ' | tr '\n' '|'; }
version() { git show HEAD:VERSION; }

echo a > w && git add w && git commit -qm "fix: a" >/dev/null 2>&1
check "no CHANGELOG.md: the commit is not asked for an entry" "0 1.4.3" "$? $(version)"

printf '# Changelog\n\n## Unreleased\n\n- first thing\n' > CHANGELOG.md
git add CHANGELOG.md && LV_BUMP=minor git commit -qm "feat: b" >/dev/null 2>&1
check "an entry commits" 0 $?
check "its section is the new version, dated, under an empty Unreleased" \
  "## Unreleased|## 1.5.0 — $today|" "$(heads)"
check "the tree is clean afterwards" "" "$(git status --porcelain)"

echo b > w && git add w
out=$(git commit -qm "fix: c" 2>&1); rc=$?
check "an empty Unreleased refuses" 1 "$rc"
case "$out" in *LV_CHANGELOG=skip*) ok "the refusal says how to skip" ;; *) bad "the refusal says how to skip ($out)" ;; esac
check "a refusal leaves VERSION alone" "1.5.0" "$(cat VERSION)"
LV_CHANGELOG=skip git commit -qm "docs: c" >/dev/null 2>&1
check "LV_CHANGELOG=skip commits and bumps, adding no section" "0 1.5.1 ## Unreleased|## 1.5.0 — $today|" "$? $(version) $(heads)"

echo c > w && git add w && entry "unstaged thing"
git commit -qm "fix: d" >/dev/null 2>&1; check "an entry left unstaged refuses" 1 $?
git add CHANGELOG.md && entry "a second, unstaged"
out=$(git commit -qm "fix: d" 2>&1); rc=$?
check "edits on top of the staged entry refuse" 1 "$rc"
case "$out" in *"not staged"*) ok "and say so" ;; *) bad "and say so ($out)" ;; esac
git add CHANGELOG.md

# commit-msg refuses after the section is stamped; the retry changes the level.
printf '#!/bin/sh\n! grep -q refuse "$1"\n' > hooks/commit-msg && chmod +x hooks/commit-msg
git commit -qm "refuse me" >/dev/null 2>&1; check "commit-msg refuses" 1 $?
LV_BUMP=minor git commit -qm "feat: d" >/dev/null 2>&1; check "the reworded retry commits" 0 $?
check "the retry restamps one section at its own level" \
  "## Unreleased|## 1.6.0 — $today|## 1.5.0 — $today|" "$(heads)"
body=$(git show HEAD:CHANGELOG.md)
check "both entries are in it, once" 2 "$(printf '%s\n' "$body" | grep -c 'unstaged')"
check "older sections are untouched" 1 "$(printf '%s\n' "$body" | grep -c 'first thing')"

echo d > w && git add w && LV_BUMP=none git commit -qm "chore: e" >/dev/null 2>&1
check "LV_BUMP=none makes no version, so it needs no entry" "0 1.6.0" "$? $(version)"

# The library's own file is one the hook can stamp.
check "the library's CHANGELOG.md has one Unreleased heading" 1 "$(grep -c '^## Unreleased$' "$HERE/CHANGELOG.md")"

echo "  $pass passed, $fail failed"
[ "$fail" = 0 ]
