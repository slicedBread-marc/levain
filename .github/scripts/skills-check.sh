#!/usr/bin/env bash
# skills-check.sh <SKILL.md>... — the mechanical part of docs/prompt-contract.md
# conformance for the skills a pull request changed (the coordinator's LVI-100):
# frontmatter that opens and closes with ---, a name equal to its folder and a
# description, the help line, and a ## Usage block (tests/skill-help.sh's rules,
# applied to each changed file by name; an alias, whose description starts
# "Alias:", needs neither). The contract's judgement calls (role,
# done-condition, decision table, catch-all) stay the maintainer's read.
# Exit 0 when every file passes, 1 otherwise.
set -uo pipefail
failed=0
for f in "$@"; do
  [ -f "$f" ] || { echo "ok    $f (deleted)"; continue; }
  dir=$(basename "$(dirname "$f")")
  why=$(awk -v dir="$dir" '
    { sub(/\r$/, "") }
    NR == 1 { if ($0 != "---") { err = "no opening ---"; exit } ; next }
    !closed && $0 == "---" { closed = 1; next }
    !closed && /^name:/ { n = $0; sub(/^name:[ \t]*/, "", n); gsub(/"/, "", n) }
    !closed && /^description:[ \t]*[^ \t]/ { desc = 1; if ($0 ~ /^description:[ \t]*"?Alias:/) alias = 1 }
    closed && /^\*\*`help` \/ `--help`:\*\*/ { help = 1 }
    closed && /^## Usage[ \t]*$/ { usage = 1 }
    END {
      if (err != "") print err
      else if (!closed) print "no closing ---"
      else if (n != dir) print "name \"" n "\" is not its folder \"" dir "\""
      else if (!desc) print "no description"
      else if (alias) exit
      else if (!help) print "no **`help` / `--help`:** line"
      else if (!usage) print "no ## Usage block"
    }' "$f")
  if [ -z "$why" ]; then echo "ok    $f"; else echo "FAIL  $f — $why"; failed=$((failed + 1)); fi
done
[ "$failed" -eq 0 ]
