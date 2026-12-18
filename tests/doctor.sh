#!/usr/bin/env bash
# doctor.sh — lv-doctor.sh in an installed project (the coordinator's LVI-090).
#
#   1. A fresh install passes every required check, exit 0, one line each.
#   2. A python3 that does not say "Python 3" (the Windows store stub) fails,
#      when python and py -3 are no better.
#   3. scripts/current naming no build fails.
#   4. A SKILL.md with no closing --- or no description fails, by name.
#   5. Outside an install it fails on lv-exec.sh.
#
# Usage: ./tests/doctor.sh     Exit 0 if all pass, 1 on any failure.
set -uo pipefail
LIB_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PASS=0; FAIL=0
T=$(cd "$(mktemp -d)" && pwd -P); trap 'rm -rf "$T"' EXIT
ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1" "no [$3] in: $2" ;; esac; }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "expected [$3], got [$2]"; fi; }
export LV_PACKS= GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

P="$T/p"; mkdir -p "$P"; ( cd "$P" && git init -q -b main )
printf 'project_slug: "doc"\n' > "$P/levain.yml"
LV_INSTALL_NO_COMMIT=1 bash "$LIB_ROOT/install.sh" "$P" >/dev/null 2>&1 || { echo "install failed"; exit 1; }
doctor() { ( cd "$P" && "$@" scripts/lv-exec.sh lv-doctor.sh 2>&1 ); }

echo "── a fresh install ──"
out=$(doctor env); rc=$?
assert_eq "passes, exit 0" "$rc" "0"
has "one line per check" "$out" "ok    git"
has "the installed build is resolved" "$out" "ok    installed build "
has "every skill's frontmatter parses" "$out" "frontmatter parses)"
has "the tier comes first" "$(printf '%s\n' "$out" | head -1)" "ok    tier: "
has "python names the command it resolved" "$out" " via python3)"
has "and it says so" "$out" "lv-doctor: all required checks passed"

echo "── a python3 that is not Python 3, and no other ──"
# Every candidate lv_python tries (python3, python, py -3) is the stub.
mkdir -p "$T/stub"
for py in python3 python py; do printf '#!/bin/sh\nexit 9009\n' > "$T/stub/$py"; chmod +x "$T/stub/$py"; done
out=$(doctor env PATH="$T/stub:$PATH"); rc=$?
assert_eq "fails, exit 1" "$rc" "1"
has "on python3" "$out" "FAIL  python3"

echo "── a pointer to no build ──"
cp "$P/scripts/current" "$T/current.bak"; echo "9.9.9-nowhere" > "$P/scripts/current"
doctor env >/dev/null; assert_eq "lv-exec.sh itself refuses it, non-zero" "$([ $? -ne 0 ] && echo yes)" "yes"
out=$(cd "$P" && bash "$LIB_ROOT/scripts/v2.00/lv-doctor.sh" 2>&1)
has "and the doctor, run directly, names it" "$out" "FAIL  installed build — scripts/current names 9.9.9-nowhere"
cp "$T/current.bak" "$P/scripts/current"

echo "── a broken skill ──"
f="$P/.claude/skills/lv-tray/SKILL.md"; cp "$f" "$T/skill.bak"
printf -- '---\nname: lv-tray\n' > "$f"
out=$(doctor env); has "no closing --- fails, by name" "$out" "FAIL  skill lv-tray — no closing ---"
printf -- '---\nname: lv-tray\n---\nbody\n' > "$f"
out=$(doctor env); has "no description fails" "$out" "FAIL  skill lv-tray — no description"
cp "$T/skill.bak" "$f"

echo "── outside an install ──"
mkdir -p "$T/bare"; ( cd "$T/bare" && git init -q )
out=$(cd "$T/bare" && bash "$LIB_ROOT/scripts/v2.00/lv-doctor.sh" 2>&1); rc=$?
assert_eq "fails" "$rc" "1"
has "on lv-exec.sh" "$out" "FAIL  lv-exec.sh"

echo
echo "Passed: $PASS   Failed: $FAIL"
[ "$FAIL" -eq 0 ]
