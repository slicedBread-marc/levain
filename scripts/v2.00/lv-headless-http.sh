#!/usr/bin/env bash
# lv-headless-http.sh <url> [options]
#
# One HTTP request (or a run of them), judged on status, headers and body — for
# the `[security]` criteria the catalogue writes (catalogue/security/web.md, a
# client's LVI-078): an attempt limit, an open redirect, a missing CSRF token,
# Host-header trust, cross-account access, security headers. curl only, no
# browser. lv-headless-run.sh runs it as the `http` runner, so the check is
# saved beside the plan and replayed on the release tip (LVI-061, LVI-066).
#
# Request:
#   -X, --method <M>           default GET
#   -H, --header '<N>: <v>'    repeatable; a forged Host is sent as given
#   -d, --data <body>          form-encoded body (sets POST unless -X is given)
#   --repeat <n>               send n times; the LAST response is judged
#   --follow                   follow redirects (default: judge the first answer)
#
# Checks (all given must hold):
#   --expect-status <list>     e.g. 403 | 403,404 | 4xx | 429,423
#   --expect-header '<N>: <ERE>'   the header is present and its value matches
#   --https-header  '<N>: <ERE>'   as --expect-header, enforced only on https
#   --absent-header <N>        the header is not sent
#   --expect-body <ERE>        the body matches
#   --never <ERE>              matches neither any header nor the body
#   --expect-local-redirect    a Location, if any, is a local path: not
#                              absolute, not //, not /\, no control characters
#   --expect-no-redirect       no Location header (a refused form re-renders)
#   --cookie-flags             every Set-Cookie carries Secure (on https),
#                              HttpOnly and SameSite
#   --same-as-data <body>      send the request again with this body and
#                              require the same status, the same Location and
#                              the same page, with both bodies' submitted
#                              values and every value="…" attribute (CSRF
#                              tokens) removed — account enumeration
#
# Output: the request line and what was judged — status, header NAMES, never
# a cookie or header value from the request — then one verdict line:
#   PASS <what held> | FAIL <what did not> | ERROR <why>
# Exit 0 PASS · 1 FAIL · 2 ERROR (no answer, bad arguments).

set -uo pipefail

[ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ] && { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; exit 0; }

url="${1:-}"; shift || true
[ -n "$url" ] || { echo "ERROR usage: lv-headless-http.sh <url> [options]"; exit 2; }
method=""; data=""; data_set=false; repeat=1; follow=false
headers=(); expect_status=""; expect_hdr=(); https_hdr=(); absent_hdr=(); expect_body=(); never=()
local_redirect=false; no_redirect=false; cookie_flags=false; same_data=""; same_set=false
while [ $# -gt 0 ]; do
  case "$1" in
    -X|--method) method="${2:?}"; shift 2 ;;
    -H|--header) headers+=("${2:?}"); shift 2 ;;
    -d|--data) data="${2-}"; data_set=true; shift 2 ;;
    --repeat) repeat="${2:?}"; shift 2 ;;
    --follow) follow=true; shift ;;
    --expect-status) expect_status="${2:?}"; shift 2 ;;
    --expect-header) expect_hdr+=("${2:?}"); shift 2 ;;
    --https-header) https_hdr+=("${2:?}"); shift 2 ;;
    --absent-header) absent_hdr+=("${2:?}"); shift 2 ;;
    --expect-body) expect_body+=("${2:?}"); shift 2 ;;
    --never) never+=("${2:?}"); shift 2 ;;
    --expect-local-redirect) local_redirect=true; shift ;;
    --expect-no-redirect) no_redirect=true; shift ;;
    --cookie-flags) cookie_flags=true; shift ;;
    --same-as-data) same_data="${2-}"; same_set=true; shift 2 ;;
    *) echo "ERROR unknown option: $1"; exit 2 ;;
  esac
done
case "$repeat" in ''|*[!0-9]*|0) echo "ERROR --repeat takes a positive number"; exit 2 ;; esac
[ -n "$method" ] || { $data_set && method=POST || method=GET; }
command -v curl >/dev/null 2>&1 || { echo "ERROR curl is not installed"; exit 2; }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/lv-http.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

send() {   # send <tag> <body-or-empty> <has-body> → $tmp/<tag>.h, .b; echoes status
  local args=(-sS -o "$tmp/$1.b" -D "$tmp/$1.h" -w '%{http_code}' --max-time 20 -X "$method")
  $follow && args+=(-L)
  local h; for h in ${headers[@]+"${headers[@]}"}; do args+=(-H "$h"); done
  [ "$3" = true ] && args+=(--data-raw "$2")
  curl "${args[@]}" "$url" 2>"$tmp/$1.err"
}

status=""; i=0
while [ "$i" -lt "$repeat" ]; do
  status=$(send r "$data" "$data_set") || { echo "ERROR no answer from $url: $(head -1 "$tmp/r.err")"; exit 2; }
  i=$((i + 1))
done
# With --follow the header file holds every hop; judge the last.
awk 'BEGIN { RS = "\r?\n\r?\n" } NF { last = $0 } END { print last }' "$tmp/r.h" | tr -d '\r' > "$tmp/last.h"
hdr_val() { awk -v n="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')" -F': ' 'tolower($1) == n { sub(/^[^:]*:[ ]*/, ""); print }' "$tmp/last.h"; }

echo "HTTP $method ${url%%\?*}$([ "$repeat" -gt 1 ] && echo " ×$repeat") → $status"
fails=(); held=()

if [ -n "$expect_status" ]; then
  ok=false
  IFS=',' read -ra want <<< "$expect_status"
  for w in "${want[@]}"; do
    w=$(printf '%s' "$w" | tr -d ' ')
    case "$w" in
      [1-5]xx) [ "${status:0:1}" = "${w:0:1}" ] && ok=true ;;
      *) [ "$status" = "$w" ] && ok=true ;;
    esac
  done
  $ok && held+=("status $status") || fails+=("status $status, wanted $expect_status")
fi
check_hdr() {   # check_hdr '<N>: <ERE>'
  local n="${1%%:*}" re="${1#*:}"; re="${re# }"
  local v; v=$(hdr_val "$n")
  if [ -z "$v" ]; then fails+=("no $n header")
  elif printf '%s\n' "$v" | grep -E -- "$re" >/dev/null; then held+=("$n present")
  else fails+=("$n does not match /$re/"); fi
}
for spec in ${expect_hdr[@]+"${expect_hdr[@]}"}; do check_hdr "$spec"; done
case "$url" in https://*) for spec in ${https_hdr[@]+"${https_hdr[@]}"}; do check_hdr "$spec"; done ;; esac
for n in ${absent_hdr[@]+"${absent_hdr[@]}"}; do
  [ -z "$(hdr_val "$n")" ] && held+=("no $n") || fails+=("$n is sent")
done
for re in ${expect_body[@]+"${expect_body[@]}"}; do
  grep -qE -- "$re" "$tmp/r.b" && held+=("body matches") || fails+=("body does not match /$re/")
done
for re in ${never[@]+"${never[@]}"}; do
  if grep -qiE -- "$re" "$tmp/last.h"; then fails+=("/$re/ appears in a response header ($(grep -iE -- "$re" "$tmp/last.h" | head -1 | cut -d: -f1))")
  elif grep -qiE -- "$re" "$tmp/r.b"; then fails+=("/$re/ appears in the body")
  else held+=("/$re/ nowhere"); fi
done
loc=$(hdr_val Location | head -1)
if $local_redirect; then
  if [ -z "$loc" ]; then held+=("no redirect")
  elif printf '%s' "$loc" | LC_ALL=C grep '[[:cntrl:]]' >/dev/null \
       || printf '%s' "$loc" | grep -iE '^([a-z][a-z0-9+.-]*:|//|/\\|\\)' >/dev/null; then
    fails+=("redirects off-site: $(printf '%s' "$loc" | cut -c1-80)")
  else held+=("redirect stays local"); fi
fi
if $no_redirect; then [ -z "$loc" ] && held+=("no redirect") || fails+=("redirected to $(printf '%s' "$loc" | cut -c1-80)"); fi
if $cookie_flags; then
  bad_c=0
  while IFS= read -r c; do
    [ -n "$c" ] || continue
    name="${c%%=*}"
    miss=()
    printf '%s' "$c" | grep -i 'httponly' >/dev/null || miss+=(HttpOnly)
    printf '%s' "$c" | grep -i 'samesite=' >/dev/null || miss+=(SameSite)
    case "$url" in https://*) printf '%s' "$c" | grep -i '; *secure' >/dev/null || miss+=(Secure) ;; esac
    if [ "${#miss[@]}" -gt 0 ]; then fails+=("cookie $name lacks ${miss[*]}"); bad_c=1; fi
  done < <(hdr_val Set-Cookie)
  [ "$bad_c" -eq 0 ] && held+=("cookie flags")
fi
if $same_set; then
  s1="$status"
  s2=$(send s "$same_data" true) || { echo "ERROR no answer to the second request"; exit 2; }
  awk 'BEGIN { RS = "\r?\n\r?\n" } NF { last = $0 } END { print last }' "$tmp/s.h" | tr -d '\r' > "$tmp/s.last.h"
  l2=$(awk -F': ' 'tolower($1) == "location" { sub(/^[^:]*:[ ]*/, ""); print; exit }' "$tmp/s.last.h")
  norm() {   # norm <file> → the body with submitted values and value="…" removed
    local f="$1" v
    sed -E 's/value="[^"]*"/value=""/g' "$f" > "$f.n"
    # Longest value first, so one value inside another (known@ in unknown@)
    # cannot leave a stub behind.
    while IFS= read -r v; do
      [ -n "$v" ] || continue
      v=$(printf '%s' "$v" | sed 's/[][\.*^$/]/\\&/g')
      sed -i.bak "s/$v//g" "$f.n" && rm -f "$f.n.bak"
    done < <(printf '%s&%s\n' "$data" "$same_data" | tr '&' '\n' | while IFS= read -r kv; do
               v="${kv#*=}"; v="${v//+/ }"; printf '%b\n' "${v//%/\\x}"; done \
             | awk '{ print length($0) "\t" $0 }' | sort -rn | cut -f2-)
    cat "$f.n"
  }
  if [ "$s1" != "$s2" ]; then fails+=("answers differ: $s1 vs $s2")
  elif [ "$loc" != "$l2" ]; then fails+=("redirects differ")
  elif [ "$(norm "$tmp/r.b")" != "$(norm "$tmp/s.b")" ]; then fails+=("pages differ")
  else held+=("answers alike ($s1)"); fi
fi

if [ "${#fails[@]}" -gt 0 ]; then
  echo "FAIL $(IFS=';'; printf '%s' "${fails[*]}" | sed 's/;/; /g')"
  exit 1
fi
[ "${#held[@]}" -gt 0 ] || held=("answered $status")
echo "PASS $(IFS=';'; printf '%s' "${held[*]}" | sed 's/;/; /g')"
exit 0
