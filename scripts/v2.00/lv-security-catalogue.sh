#!/usr/bin/env bash
# lv-security-catalogue.sh --list
# lv-security-catalogue.sh --match <PLN-NNN>
# lv-security-catalogue.sh --check <SEC-ID> [--base <url>]
# lv-security-catalogue.sh --baseline [--base <url>]
#
# The library's security catalogue (catalogue/security/web.md, a client's
# LVI-078): weaknesses that recurred across projects after ship, written down
# once and tested in every plan they apply to.
#
#   --list      every entry: `<id>\t<title>`
#   --match     the entries whose Match hits a line of the plan's ## Security →
#               ### Entry points (LVI-077), each as the `#### Chrome-Assisted`
#               criterion /lv-spec adds, with its [start: …] token (LVI-065),
#               and the check under it as a comment. An entry the plan already
#               names (its SEC-ID appears in plan.md) is skipped.
#   --check     one entry's check, placeholders filled from levain.yml. Exit 3,
#               naming them, when a placeholder has no value.
#   --baseline  runs every entry listed in `security.baseline` against --base
#               (default http://localhost:$FEATURE_PORT), report only:
#                 BASELINE <id> PASS|FAIL|STALE <verdict line or why>
#               lv-regress.sh runs it on the release tip (LVI-066).
#
# The catalogue is read from the develop root's .claude/docs/catalogue/
# (where install.sh puts it), else the library's own copy, else
# $LV_SECURITY_CATALOGUE.
#
# Exit 0 · 1 --match found nothing / --baseline had a FAIL · 2 usage · 3 unresolved.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lv-orch-lib.sh
source "$SELF_DIR/lv-orch-lib.sh"

mode="${1:-}"; arg="${2:-}"; base=""
shift || true
case "$mode" in
  --list|--baseline) ;;
  --match|--check) [ -n "$arg" ] || { wf_usage; exit 2; }; shift ;;
  -h|--help) wf_usage; exit 0 ;;
  *) wf_usage >&2; exit 2 ;;
esac
while [ $# -gt 0 ]; do
  case "$1" in
    --base) base="${2:?--base requires a URL}"; shift 2 ;;
    *) wf_bad_option "$1" ;;
  esac
done

root="$(wf_develop_root)"
cat_file="${LV_SECURITY_CATALOGUE:-}"
for c in "$root/.claude/docs/catalogue/security/web.md" "$SELF_DIR/../../catalogue/security/web.md"; do
  [ -n "$cat_file" ] && break
  [ -f "$c" ] && cat_file="$c"
done
[ -f "${cat_file:-}" ] || { echo "lv-security-catalogue: no catalogue (catalogue/security/web.md) — re-run install.sh" >&2; exit 2; }

# entries → one TSV line each: id, title, match, start, route, criterion, check
entries() {
  awk '
    function flush() { if (id != "") print id "\t" title "\t" f["match"] "\t" f["start"] "\t" f["route"] "\t" f["criterion"] "\t" f["check"] }
    function unq(s) { sub(/^`/, "", s); sub(/`$/, "", s); return s }
    /^### SEC-/ { flush(); delete f; t = $0; sub(/^### /, "", t); id = t; sub(/ .*/, "", id); title = t; sub(/^[^ ]+ — /, "", title); next }
    id != "" && /^- \*\*[A-Za-z ]+:\*\*/ {
      k = $0; sub(/^- \*\*/, "", k); sub(/:\*\*.*/, "", k); k = tolower(k)
      v = $0; sub(/^- \*\*[A-Za-z ]+:\*\*[ ]*/, "", v)
      f[k] = unq(v)
    }
    END { flush() }' "$cat_file"
}

fill() {   # fill <text> → placeholders filled; unresolved ones left as {x}
  local t="$1" v lim minpw b="${base:-http://localhost:${FEATURE_PORT:-}}"
  t="${t//\{base\}/$b}"
  for k in signin register reset admin post; do
    v=$(wf_cfg "security.paths.$k" ""); [ -n "$v" ] && t="${t//\{${k}_path\}/$v}"
  done
  v=$(wf_cfg security.paths.otherResource ""); [ -n "$v" ] && t="${t//\{other_resource\}/$v}"
  t="${t//\{return_param\}/$(wf_cfg security.returnParam ReturnUrl)}"
  lim=$(wf_cfg security.attemptLimit 5); t="${t//\{attempts\}/$((lim + 1))}"
  minpw=$(wf_cfg security.minPasswordLength 12)
  t="${t//\{short_password\}/$(printf 'a1B!%.0s' $(seq 1 $(( (minpw + 2) / 4 ))) | cut -c1-$((minpw - 1)))}"
  printf '%s' "$t"
}

case "$mode" in
--list)
  entries | cut -f1,2
  ;;

--match)
  id=$(printf '%s' "$arg" | grep -oE "^($LV_PLN_RE)-[0-9]+" || true)
  [ -n "$id" ] || { echo "Usage: $0 --match <$LV_PLN-NNN>" >&2; exit 2; }
  slug=$(wf_registry_field "$id" slug)
  plan_md="$root/plans/$id-$slug/plan.md"
  [ -f "$plan_md" ] || { echo "lv-security-catalogue: no plan.md for $id" >&2; exit 2; }
  eps=$(wf_section_body "$plan_md" "Security" | awk '
    /^###[ \t]/ { on = (tolower($0) ~ /entry points/); next }
    on && /^[ \t]*[-*][ \t]/')
  [ -n "$eps" ] || { echo "lv-security-catalogue: $id has no ### Entry points under ## Security" >&2; exit 1; }
  found=0
  while IFS=$'\t' read -r eid title re start route crit check; do
    [ -n "$eid" ] || continue
    grep -qF "$eid" "$plan_md" && continue
    printf '%s\n' "$eps" | grep -iE -- "$re" >/dev/null || continue
    r=$(fill "$route"); case "$r" in *"{"*) r="$route" ;; esac
    printf -- '- [ ] %s [start: %s] — [security] %s: %s\n' "$r" "$start" "$eid" "$crit"
    printf '  <!-- check: %s -->\n' "$(fill "$check")"
    found=$((found + 1))
  done < <(entries)
  [ "$found" -gt 0 ] || exit 1
  ;;

--check)
  line=$(entries | awk -F'\t' -v id="$arg" '$1 == id')
  [ -n "$line" ] || { echo "lv-security-catalogue: no entry $arg" >&2; exit 2; }
  cmd=$(fill "$(printf '%s' "$line" | cut -f7)")
  printf '%s\n' "$cmd"
  un=$(printf '%s' "$cmd" | grep -oE '\{[a-z_]+\}' | sort -u | paste -sd' ' -)
  [ -z "$un" ] || { echo "lv-security-catalogue: $arg unresolved: $un" >&2; exit 3; }
  ;;

--baseline)
  ids=$(wf_cfg_list security.baseline)
  [ -n "$ids" ] || ids=$(wf_cfg security.baseline "" | tr -d '[]"' | tr ',' '\n' | sed 's/^ *//; s/ *$//' | grep . || true)
  [ -n "$ids" ] || exit 0
  any_fail=false
  for sid in $ids; do
    cmd=$(LV_SECURITY_CATALOGUE="$cat_file" "$0" --check "$sid" ${base:+--base "$base"} 2>/dev/null); rc=$?
    if [ "$rc" -eq 2 ]; then echo "BASELINE $sid STALE no such catalogue entry"; continue; fi
    if [ "$rc" -eq 3 ]; then
      echo "BASELINE $sid STALE not configured: $(printf '%s' "$cmd" | grep -oE '\{[a-z_]+\}' | sort -u | paste -sd' ' -)"; continue
    fi
    args=()
    eval "args=(${cmd#lv-headless-http.sh })" 2>/dev/null || { echo "BASELINE $sid STALE the check does not parse"; continue; }
    out=$("$SELF_DIR/lv-headless-http.sh" "${args[@]}" 2>&1); rc=$?
    v=$(printf '%s\n' "$out" | grep -E '^(PASS|FAIL|ERROR)( |$)' | tail -1)
    case "$rc" in
      0) echo "BASELINE $sid PASS ${v#PASS }" ;;
      1) echo "BASELINE $sid FAIL ${v#FAIL }"; any_fail=true ;;
      *) echo "BASELINE $sid STALE ${v:-no verdict}" ;;
    esac
  done
  $any_fail && exit 1
  ;;
esac
exit 0
