#!/usr/bin/env bash
# windows-portability.sh — the static check that keeps the library checkout-able
# and runnable on native Windows (the coordinator's LVI-105, point 4). Public CI
# runs it as a blocking job on ubuntu-latest; it is also part of the local suite.
#
#   tests/windows-portability.sh            check the library, then the fixtures
#   tests/windows-portability.sh --check <git-dir>   check one tree, print offences
#
# A tree fails on any of:
#   1. a tracked *.sh holding a CR (index or working tree);
#   2. no tracked .gitattributes;
#   3. `ps -o`, or a bare python3 call, in shipped shell (install.sh,
#      scripts/*.sh, scripts/v2.00/*.sh) outside lv-portable.sh. Comment lines
#      do not count, the same rule as the `sed -i ''` guard in
#      tests/orchestrator.sh. `command -v python3` is not a call, and a python3
#      inside quotes is a word, not a command. scripts/v1.x is the frozen
#      pre-2.0 generation and is not checked, as it is not for `sed -i ''`;
#   4. a tracked path holding one of : * ? " < > | \ or a component whose name
#      before its first dot is CON PRN AUX NUL COM1-9 LPT1-9, in any case;
#   5. two tracked paths, or directories, that differ only in case.
#
# Then each rule is shown to fire, against a fixture repository that breaks it.
# Exit 0 when the library is clean and every rule fires, 1 otherwise.
set -uo pipefail
LIB_ROOT="$(cd "$(dirname "$0")/.." && pwd)"

# check_tree <dir> — one "RULE<n> <what>" line per offence; exit 1 when any.
check_tree() {
  local dir="$1" out="" f cr
  # 1. CR in a tracked *.sh, in the index or on disk.
  cr=$(printf '\r')
  out+=$(git -C "$dir" grep -l --cached -I -e "$cr" -- '*.sh' 2>/dev/null | sed 's/^/RULE1 CR in the index: /')$'\n'
  out+=$(git -C "$dir" grep -l -I -e "$cr" -- '*.sh' 2>/dev/null | sed 's/^/RULE1 CR on disk: /')$'\n'
  # 2. .gitattributes is tracked.
  git -C "$dir" ls-files --error-unmatch .gitattributes >/dev/null 2>&1 \
    || out+="RULE2 no tracked .gitattributes"$'\n'
  # 3. ps -o and bare python3 in shipped shell.
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    case "$f" in */lv-portable.sh) continue ;; esac
    [ -f "$dir/$f" ] || continue
    out+=$(grep -nE '(^|[[:space:];|&(])python3([[:space:]]|$)|ps -o' "$dir/$f" \
             | grep -vE '^[0-9]+:[[:space:]]*#' | grep -v 'command -v python3' \
             | sed "s|^|RULE3 $f:|")$'\n'
  done < <(git -C "$dir" ls-files -- install.sh 'scripts/*.sh' 'scripts/v2.00/*.sh' 2>/dev/null \
             | grep -E '^(install\.sh|scripts/[^/]+\.sh|scripts/v2\.00/[^/]+\.sh)$')
  # 4 and 5 over every tracked path and every directory above one.
  local paths
  paths=$(git -C "$dir" -c core.quotepath=off ls-files -z 2>/dev/null | tr '\0' '\n')
  out+=$(printf '%s\n' "$paths" | grep -E '[:*?"<>|\\]' | sed 's/^/RULE4 illegal character: /')$'\n'
  out+=$(printf '%s\n' "$paths" | awk -F/ '
    NF { for (i = 1; i <= NF; i++) {
           b = toupper($i); sub(/\..*/, "", b)
           if (b ~ /^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])$/) { print "RULE4 reserved name: " $0; break }
         } }')$'\n'
  out+=$(printf '%s\n' "$paths" | awk -F/ '
    NF { p = ""; for (i = 1; i <= NF; i++) { p = (i == 1 ? $i : p "/" $i); print p } }' \
    | LC_ALL=C sort -u | awk '{ k = tolower($0); if (k in seen) print "RULE5 case collision: " seen[k] " / " $0; else seen[k] = $0 }')$'\n'
  out=$(printf '%s' "$out" | grep -v '^$')
  [ -z "$out" ] && return 0
  printf '%s\n' "$out"
  return 1
}

if [ "${1:-}" = "--check" ]; then
  check_tree "${2:?--check needs a git directory}"
  exit $?
fi

PASS=0; FAIL=0
ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
fires() {  # fires <name> <rule> <output>
  case "$3" in *"$2"*) ok "$1" ;; *) bad "$1" "no [$2] in: $3" ;; esac
}

echo "── the library ──"
out=$(check_tree "$LIB_ROOT"); rc=$?
if [ "$rc" -eq 0 ]; then ok "the library tree is clean"; else bad "the library tree is clean" "$out"; fi

echo "── each rule fires ──"
T=$(cd "$(mktemp -d)" && pwd -P); trap 'rm -rf "$T"' EXIT
F="$T/fx"; mkdir -p "$F/scripts/v2.00" "$F/scripts/v1.x"
git -C "$F" init -q
git -C "$F" config core.autocrlf false
printf '* text=auto eol=lf\n*.sh -text\n' > "$F/.gitattributes"
printf '#!/bin/bash\necho ok\n' > "$F/install.sh"
git -C "$F" add -A && git -C "$F" -c user.name=t -c user.email=t@t commit -qm seed
out=$(check_tree "$F"); rc=$?
assert_clean=$([ "$rc" -eq 0 ] && echo yes || echo "no: $out")
[ "$assert_clean" = yes ] && ok "a clean fixture passes" || bad "a clean fixture passes" "$assert_clean"

# 1. CR in a tracked script (the fixture's .gitattributes keeps *.sh binary-safe).
printf '#!/bin/bash\r\necho crlf\r\n' > "$F/scripts/v2.00/lv-crlf.sh"; git -C "$F" add scripts/v2.00/lv-crlf.sh
fires "a CRLF script fails" "RULE1 CR in the index: scripts/v2.00/lv-crlf.sh" "$(check_tree "$F")"
git -C "$F" rm -q --cached scripts/v2.00/lv-crlf.sh; rm -f "$F/scripts/v2.00/lv-crlf.sh"

# 2. No .gitattributes.
git -C "$F" rm -q --cached .gitattributes
fires "a missing .gitattributes fails" "RULE2" "$(check_tree "$F")"
git -C "$F" add .gitattributes

# 3. ps -o and python3, in code and not in comments, quotes or v1.x.
cat > "$F/scripts/v2.00/lv-calls.sh" <<'SH'
#!/bin/bash
# ps -o comm= -p $$ in a comment is fine, and so is python3 -c here
command -v python3 >/dev/null 2>&1 && echo "python3 is a word in quotes"
name=$(ps -o comm= -p "$$")
v=$(python3 -c 'print(1)')
printf '{}' | python3 -m json.tool
SH
printf '#!/bin/bash\nps -o comm= -p $$\npython3 -c 1\n' > "$F/scripts/v1.x/lv-old.sh"
printf '#!/bin/bash\nps -o comm= -p "$1"\npython3 -c 1\n' > "$F/scripts/v2.00/lv-portable.sh"
git -C "$F" add scripts
out=$(check_tree "$F")
fires "ps -o in code fails" "RULE3 scripts/v2.00/lv-calls.sh:4:" "$out"
fires "python3 in a capture fails" "RULE3 scripts/v2.00/lv-calls.sh:5:" "$out"
fires "python3 after a pipe fails" "RULE3 scripts/v2.00/lv-calls.sh:6:" "$out"
n=$(printf '%s\n' "$out" | grep -c '^RULE3')
[ "$n" = 3 ] && ok "comments, command -v, quoted words, lv-portable.sh and v1.x do not" \
  || bad "comments, command -v, quoted words, lv-portable.sh and v1.x do not" "$out"
git -C "$F" rm -q --cached scripts/v2.00/lv-calls.sh; rm -f "$F/scripts/v2.00/lv-calls.sh"

# 4. Illegal characters and reserved names. Only the index matters, so the
# names that the host filesystem might refuse never touch the disk.
blob=$(printf 'x\n' | git -C "$F" hash-object -w --stdin)
for p in 'docs/a:b.md' 'docs/what?.md' 'docs/back\slash.md' 'docs/pipe|.md' 'docs/"q".md'; do
  git -C "$F" update-index --add --cacheinfo "100644,$blob,$p"
  fires "illegal character: $p" "RULE4 illegal character: $p" "$(check_tree "$F")"
  git -C "$F" update-index --force-remove "$p"
done
for p in 'docs/CON' 'docs/nul.txt' 'Com1.tar.gz' 'lpt9/x.md' 'docs/Aux.md'; do
  git -C "$F" update-index --add --cacheinfo "100644,$blob,$p"
  fires "reserved name: $p" "RULE4 reserved name: $p" "$(check_tree "$F")"
  git -C "$F" update-index --force-remove "$p"
done
for p in 'docs/console.md' 'docs/com10.md' 'docs/nullable.md'; do
  git -C "$F" update-index --add --cacheinfo "100644,$blob,$p"
  out=$(check_tree "$F") && ok "not reserved: $p" || bad "not reserved: $p" "$out"
  git -C "$F" update-index --force-remove "$p"
done

# 5. Case-only collisions, of files and of directories.
git -C "$F" update-index --add --cacheinfo "100644,$blob,docs/Readme.md"
git -C "$F" update-index --add --cacheinfo "100644,$blob,docs/README.md"
fires "two files differing in case fail" "RULE5 case collision: docs/README.md / docs/Readme.md" "$(check_tree "$F")"
git -C "$F" update-index --force-remove docs/Readme.md docs/README.md
git -C "$F" update-index --add --cacheinfo "100644,$blob,Docs/a.md"
git -C "$F" update-index --add --cacheinfo "100644,$blob,docs/b.md"
fires "two directories differing in case fail" "RULE5 case collision: Docs / docs" "$(check_tree "$F")"

echo
echo "Passed: $PASS   Failed: $FAIL"
[ "$FAIL" -eq 0 ]
