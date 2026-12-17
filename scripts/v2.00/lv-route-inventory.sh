#!/usr/bin/env bash
# lv-route-inventory.sh [<base>] [--tree | --removed]
#
# Lists the entry points — endpoints, routes and their auth attributes — that a
# diff declares or changes, so verify's security reviewer judges every one of
# them, not only the files it happened to open (a client's LVI-073). The same
# patterns over the whole tracked tree with --tree, for the periodic
# whole-product review (LVI-080).
#
# A HEURISTIC, by design: it reads added lines (or, with --tree, every line)
# for the shapes below and file paths for file-based routing. It misses a route
# built by a helper it cannot see, and lists a matching line that is not a
# route. The reviewer reads the code; this is the checklist of where to look.
#
#   aspnet-map     .MapGet( .MapPost( .MapPut( .MapDelete( .MapPatch( .MapMethods(
#                  .MapGroup( .MapFallback( .MapControllers( .MapRazorPages( .MapHub(
#   aspnet-attr    [HttpGet] [HttpPost] [HttpPut] [HttpDelete] [HttpPatch] [Route(
#   auth-attr      [Authorize [AllowAnonymous .RequireAuthorization( .AllowAnonymous(
#   express        app.get( router.post( … (app|router|server).<verb>( and .use(
#   file-route     changed files under app/ or pages/ (page.*, route.*, api/),
#                  routes/, Pages/*.cshtml, *.razor carrying @page
#
# --removed reads the lines the diff REMOVED instead (base-side line numbers,
# deleted files for file-route) — the routes a plan took away, for
# lv-docs-drift.sh (a client's LVI-085).
#
# Output: one per line, `file:line<TAB>kind<TAB>excerpt` (excerpt cut at 120
# characters; a file-route line has line 0 and the path as its excerpt). Exit 0,
# with nothing printed when nothing matched; 2 on a usage error.

set -uo pipefail

# shellcheck source=lv-orch-lib.sh
source "$(dirname "$0")/lv-orch-lib.sh"

base="develop"; tree=false; removed=false
while [ $# -gt 0 ]; do
  case "$1" in
    --tree) tree=true; shift ;;
    --removed) removed=true; shift ;;
    -h|--help) wf_usage; exit 0 ;;
    -*) wf_bad_option "$1" ;;
    *) base="$1"; shift ;;
  esac
done

top=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "lv-route-inventory: not in a git repository" >&2; exit 2; }
cd "$top" || exit 2

RE_MAP='\.Map(Get|Post|Put|Delete|Patch|Methods|Group|Fallback|Controllers|RazorPages|Hub|Blazor[A-Za-z]*)[[:space:]]*(<[^>]*>)?\('
RE_ATTR='\[(Http(Get|Post|Put|Delete|Patch|Head|Options)|Route)([](]|$)'
RE_AUTH='\[(Authorize|AllowAnonymous)|\.RequireAuthorization\(|\.AllowAnonymous\('
RE_EXPRESS='(^|[^A-Za-z0-9_.])(app|router|server|api)\.(get|post|put|delete|patch|all|use|route)[[:space:]]*\('
RE_FILE='(^|/)(app|pages)/(.*/)?(page|route|layout)\.(t|j)sx?$|(^|/)pages/api/|(^|/)src/routes/|(^|/)routes/[^/]+\.(t|j)s$|(^|/)Pages/.*\.cshtml$|\.razor$'

if $tree; then
  stream() { git grep -I -n --full-name -e '' HEAD -- . 2>/dev/null | sed 's/^HEAD://' \
    | awk '{ i = index($0, ":"); f = substr($0, 1, i - 1); r = substr($0, i + 1); j = index(r, ":");
             printf "%s\t%s\t%s\n", f, substr(r, 1, j - 1), substr(r, j + 1) }'; }
  files() { git ls-files 2>/dev/null; }
elif $removed; then
  git rev-parse --verify -q "$base^{commit}" >/dev/null 2>&1 || { echo "lv-route-inventory: no such base '$base'" >&2; exit 2; }
  stream() { git diff --no-color -U0 "$base...HEAD" 2>/dev/null | awk '
    /^diff --git / { hdr = 1; next }
    hdr && /^--- / { f = substr($0, 5); sub(/^a\//, "", f); next }
    hdr && /^\+\+\+ / { next }
    /^@@ / { hdr = 0; split($0, a, "-"); split(a[2], b, /[, ]/); ln = b[1] + 0; next }
    hdr { next }
    /^-/ { if (f != "/dev/null") printf "%s\t%d\t%s\n", f, ln, substr($0, 2); ln++ }'; }
  files() { git diff --name-only --diff-filter=D "$base...HEAD" 2>/dev/null; }
else
  git rev-parse --verify -q "$base^{commit}" >/dev/null 2>&1 || { echo "lv-route-inventory: no such base '$base'" >&2; exit 2; }
  stream() { git diff --no-color -U0 "$base...HEAD" 2>/dev/null | awk '
    /^\+\+\+ / { f = substr($0, 5); sub(/^b\//, "", f); next }
    /^@@ / { split($0, a, "+"); split(a[2], b, /[, ]/); ln = b[1] + 0; next }
    /^\+/ { if (f != "/dev/null") printf "%s\t%d\t%s\n", f, ln, substr($0, 2); ln++ }'; }
  files() { git diff --name-only --diff-filter=AMR "$base...HEAD" 2>/dev/null; }
fi

tmp=$(mktemp "${TMPDIR:-/tmp}/lv-routes.XXXXXX")
trap 'rm -f "$tmp"' EXIT
stream > "$tmp"

emit() {   # emit <kind> <ERE>
  LC_ALL=C grep -E -- "$2" "$tmp" 2>/dev/null | awk -F'\t' -v k="$1" '{
    x = $3; gsub(/^[ \t]+|[ \t]+$/, "", x); if (length(x) > 120) x = substr(x, 1, 117) "..."
    printf "%s:%s\t%s\t%s\n", $1, $2, k, x }'
}
{
  emit aspnet-map "$RE_MAP"
  emit aspnet-attr "$RE_ATTR"
  emit auth-attr "$RE_AUTH"
  emit express "$RE_EXPRESS"
  files | grep -E -- "$RE_FILE" | while IFS= read -r f; do
    case "$f" in
      *.razor) $removed || grep -q '^@page' "$f" 2>/dev/null || continue ;;
    esac
    printf '%s:0\tfile-route\t%s\n' "$f" "$f"
  done
} | sort -u
exit 0
