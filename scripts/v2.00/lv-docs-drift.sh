#!/usr/bin/env bash
# lv-docs-drift.sh <base> | --tree
#
# A change that renames or removes something documented also fixes the docs
# that mention it (a client's LVI-085). lv-verify runs this on every plan, every
# lane, express included: one client's CLAUDE.md went on sending harness
# faults to a pre-14.0 archive repo and a script that no longer existed.
#
# <base>   (verify: develop) — only drift THIS plan caused. Identifiers the
#          diff base...HEAD removed or renamed, and that no longer appear in
#          any tracked non-markdown file:
#            · deleted or moved file paths, and their basenames (scripts too)
#            · config keys removed from appsettings*.json, levain.yml and
#              .env.example
#            · environment variable names (process.env.X,
#              GetEnvironmentVariable("X"), os.environ/getenv, .env.example)
#            · route templates (lv-route-inventory.sh --removed)
#            · public type names (C# public class/record/interface/enum/struct,
#              TS/JS export class/interface/type/enum/function/const)
#          Each is looked for in tracked *.md outside plans/, bugs/,
#          CHANGELOG.md, decisions/, docs/archive/ and levain.yml's
#          docs.drift.exclude globs. Each hit:
#            **Docs**: <file>:<line> still mentions <identifier>, removed in this plan ← PLAN-SCOPED
#          at most 20, then one summary line. Fixing the docs is in scope for
#          any plan without an amendment.
# --tree   a manual whole-repo run, never scheduled: backticked paths and
#          script names in those docs that name no tracked file
#
# Output ends DOCS_DRIFT=clean | <n> hit(s). Exit 0 clean · 1 hits · 2 usage.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lv-orch-lib.sh
source "$SELF_DIR/lv-orch-lib.sh"

arg="${1:-}"
case "$arg" in -h|--help) wf_usage; exit 0 ;; '') wf_usage >&2; exit 2 ;; esac
top=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "lv-docs-drift: not in a git repository" >&2; exit 2; }
cd "$top" || exit 2

# The docs searched: tracked markdown minus history and the excluded globs.
exclude=(':!plans/**' ':!bugs/**' ':!CHANGELOG.md' ':!**/CHANGELOG.md' ':!decisions/**' ':!**/decisions/**' ':!docs/archive/**')
while IFS= read -r g; do [ -n "$g" ] && exclude+=(":!$g"); done < <(wf_cfg_list docs.drift.exclude 2>/dev/null)
DOCS=('*.md' "${exclude[@]}")

CAP=20
report() {   # report <hits file> — the capped lines, the summary, the verdict
  local n
  n=$(grep -c . "$1" 2>/dev/null || true); n=${n:-0}
  if [ "$n" -eq 0 ]; then echo "DOCS_DRIFT=clean"; return 0; fi
  head -n "$CAP" "$1"
  [ "$n" -gt "$CAP" ] && echo "**Docs**: …and $((n - CAP)) more mention(s) of removed identifiers — run lv-docs-drift.sh $arg for the full list ← PLAN-SCOPED"
  echo "DOCS_DRIFT=$n hit(s)"
  return 1
}
hits=$(mktemp "${TMPDIR:-/tmp}/lv-docs-drift.XXXXXX"); trap 'rm -f "$hits" "$hits".*' EXIT

if [ "$arg" = --tree ]; then
  git ls-files > "$hits.files"
  git grep -n -o -E '`[^` ]+`' -- "${DOCS[@]}" 2>/dev/null | while IFS= read -r m; do
    f=${m%%:*}; rest=${m#*:}; ln=${rest%%:*}; tok=${rest#*:}; tok=${tok#\`}; tok=${tok%\`}
    case "$tok" in
      http*|*://*|-*|*'$'*|*'<'*|*'*'*|*'{'*) continue ;;
      */*.*|*.sh|*.ps1|*.py|*.mjs) ;;
      *) continue ;;
    esac
    tok=${tok#./}
    if grep -qxF -- "$tok" "$hits.files" || grep -qE -- "(^|/)$(printf '%s' "$tok" | sed 's/[.[\*^$/]/\\&/g')$" "$hits.files"; then continue; fi
    printf '**Docs**: %s:%s mentions %s, which no tracked file is ← PLAN-SCOPED\n' "$f" "$ln" "$tok"
  done > "$hits"
  report "$hits"; exit $?
fi

base="$arg"
git rev-parse --verify -q "$base^{commit}" >/dev/null 2>&1 || { echo "lv-docs-drift: no such base '$base'" >&2; exit 2; }
mb=$(git merge-base "$base" HEAD 2>/dev/null || echo "$base")

ids="$hits.ids"; : > "$ids"
# Paths and basenames: deleted, or the old side of a rename.
git diff --name-status -M "$mb" HEAD 2>/dev/null | awk -F'\t' '$1 == "D" { print $2 } $1 ~ /^R/ { print $2 }' | while IFS= read -r p; do
  printf '%s\n' "$p"
  b=$(basename "$p")
  # A basename some other tracked file still carries is not gone.
  git ls-files | grep -E "(^|/)$(printf '%s' "$b" | sed 's/[.[\*^$]/\\&/g')$" >/dev/null || printf '%s\n' "$b"
done >> "$ids"

# Config keys removed: appsettings*.json (A:B:C), levain.yml (a.b.c), .env.example (NAME).
keys_at() {   # keys_at <rev> <file>
  git show "$1:$2" 2>/dev/null | case "$2" in
    *.json) lv_strip_cr lv_python -c '
import json, sys
def walk(d, p):
    if isinstance(d, dict):
        for k, v in d.items():
            q = p + [k]; print(":".join(q)); walk(v, q)
try: walk(json.load(sys.stdin), [])
except Exception: pass' ;;
    *.yml|*.yaml) awk '{ sub(/\r$/, "") } /^[ ]*#/ || /^[ ]*$/ || /^[ ]*- / { next }
                      { match($0, /^ */); lvl = RLENGTH / 2; k = $0; sub(/^ */, "", k)
                        if (k !~ /^[A-Za-z0-9_.-]+:/) next; sub(/:.*/, "", k)
                        path[lvl] = k; s = path[0]; for (i = 1; i <= lvl; i++) s = s "." path[i]; print s }' ;;
    *) sed -nE 's/^[[:space:]]*(export[[:space:]]+)?([A-Z_][A-Z0-9_]*)=.*/\2/p' ;;
  esac | sort -u
}
for f in $( { git ls-tree -r --name-only "$mb"; git ls-files; } 2>/dev/null | grep -E '(^|/)(appsettings[^/]*\.json|levain\.yml|\.env\.example)$' | sort -u); do
  comm -23 <(keys_at "$mb" "$f") <(keys_at HEAD "$f") >> "$ids"
done

# Removed lines: environment variables and public types.
git diff --no-color -U0 "$mb" HEAD 2>/dev/null | grep -E '^-[^-]' | sed 's/^-//' > "$hits.removed"
{
  grep -oE 'process\.env\.[A-Z_][A-Z0-9_]*|GetEnvironmentVariable\("[A-Za-z_][A-Za-z0-9_]*"\)|os\.environ(\.get\(|\[)["'\''][A-Za-z_][A-Za-z0-9_]*|getenv\(["'\''][A-Za-z_][A-Za-z0-9_]*' "$hits.removed" \
    | sed -E 's/.*[."'\''(\[]([A-Za-z_][A-Za-z0-9_]*)["'\'')]*$/\1/'
  grep -oE 'public[[:space:]]+((sealed|static|abstract|partial|readonly)[[:space:]]+)*(class|record|interface|enum|struct)[[:space:]]+[A-Z][A-Za-z0-9_]*' "$hits.removed" | awk '{ print $NF }'
  grep -oE 'export[[:space:]]+(default[[:space:]]+)?(abstract[[:space:]]+)?(class|interface|type|enum|function|const)[[:space:]]+[A-Za-z_][A-Za-z0-9_]*' "$hits.removed" | awk '{ print $NF }'
} >> "$ids"

# Route templates the diff removed.
"$SELF_DIR/lv-route-inventory.sh" "$base" --removed 2>/dev/null | cut -f3 \
  | grep -oE '"/[^"]*"|'\''/[^'\'']*'\''' | tr -d '"'\''' >> "$ids"

# Still in the code (outside markdown) → renamed nowhere, not gone. Too short
# to mean anything → skipped.
sort -u "$ids" | while IFS= read -r id; do
  [ "${#id}" -ge 4 ] || continue
  git grep -qwF -- "$id" HEAD -- . ':!*.md' 2>/dev/null && continue
  git grep -nwF -- "$id" -- "${DOCS[@]}" 2>/dev/null | while IFS= read -r m; do
    f=${m%%:*}; rest=${m#*:}; ln=${rest%%:*}
    printf '**Docs**: %s:%s still mentions %s, removed in this plan ← PLAN-SCOPED\n' "$f" "$ln" "$id"
  done
done | sort -u > "$hits"
report "$hits"
