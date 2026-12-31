#!/usr/bin/env bash
# a11y.sh — pages a plan changes are checked for accessibility (a client's LVI-084).
#
#   1. lv-headless-a11y.sh: usage and argument errors are exit 2, never a pass.
#   2. Live (the cached Chromium and axe-core): a fixture with a missing label
#      and an unlabeled button; lv-a11y-check.sh writes the baseline on the
#      first run (report only), sends a new serious violation back as a
#      PLAN-SCOPED finding, reports below-failOn ones only, honours
#      enabled: false and --refresh.
#
# Usage: ./tests/a11y.sh   Exit 0 if all pass, 1 on any failure.

set -uo pipefail
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$REPO_ROOT/scripts/v2.00"
PASS=0; FAIL=0
TEST_DIR=$(mktemp -d)
cleanup() { [ -z "${KEEP:-}" ] && rm -rf "$TEST_DIR"; return 0; }
trap cleanup EXIT
ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want [$2], got [$3]"; fi; }
assert_has() { if printf '%s' "$3" | grep -F -- "$2" >/dev/null; then ok "$1"; else bad "$1" "no [$2] in: $(printf '%s' "$3" | head -c 600)"; fi; }
assert_not() { if printf '%s' "$3" | grep -F -- "$2" >/dev/null; then bad "$1" "found [$2]"; else ok "$1"; fi; }
unset LV_UNATTENDED

echo "1. usage"
out=$("$S/lv-headless-a11y.sh"); rc=$?
assert_eq "no url: exit 2" "2" "$rc"
assert_has "…ERROR usage" "ERROR usage" "$out"
out=$(LV_HEADLESS_CACHE="$TEST_DIR/x" "$S/lv-headless-a11y.sh" http://x '{"type":"click"}'); rc=$?
assert_eq "actions not an array: exit 2" "2" "$rc"
assert_has "axe-core is pinned in lv-headless-common.sh" 'LV_AXE_VERSION="4.14.1"' "$(grep LV_AXE_VERSION= "$S/lv-headless-common.sh")"

echo "2. live"
REAL_CACHE="$HOME/.cache/wf-headless-browser"
if ! command -v node >/dev/null 2>&1 || [ ! -f "$REAL_CACHE/.installed" ] || [ ! -d "$REAL_CACHE/node_modules/playwright" ]; then
  echo "  - skipped: no cached headless browser on this machine"
else
  export LV_HEADLESS_CACHE="$TEST_DIR/cache"
  mkdir -p "$LV_HEADLESS_CACHE"
  ln -s "$REAL_CACHE/node_modules" "$LV_HEADLESS_CACHE/node_modules"
  touch "$LV_HEADLESS_CACHE/.installed"
  # axe-core, borrowed the same way when this machine has it; else installed.
  [ -d "$REAL_CACHE/axe-4.14.1" ] && ln -s "$REAL_CACHE/axe-4.14.1" "$LV_HEADLESS_CACHE/axe-4.14.1"

  W="$TEST_DIR/www"; mkdir -p "$W"
  cat > "$W/form.html" <<'HTML'
<!doctype html><html lang="en"><head><title>Form</title></head><body><main><h1>Sign up</h1>
<form><input id="email" type="email"><button id="go"></button></form></main></body></html>
HTML
  cat > "$W/ok.html" <<'HTML'
<!doctype html><html lang="en"><head><title>Fine</title></head><body><main><h1>Fine</h1>
<form><label for="e">Email</label><input id="e" type="email"><button id="go">Go</button></form></main></body></html>
HTML
  out=$("$S/lv-headless-a11y.sh" "file://$W/form.html"); rc=$?
  assert_eq "violations: exit 1" "1" "$rc"
  assert_has "a missing label" '{"rule":"label","impact":"critical","target":"#email","count":1}' "$out"
  assert_has "an unlabeled button" '{"rule":"button-name","impact":"critical","target":"#go","count":1}' "$out"
  out=$("$S/lv-headless-a11y.sh" "file://$W/ok.html"); rc=$?
  assert_eq "a clean page: exit 0, []" "0|[]" "$rc|$out"
  for f in form ok; do
    sed "s#<head>#<head><meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; script-src 'none'\">#" "$W/$f.html" > "$W/csp-$f.html"
  done
  out=$("$S/lv-headless-a11y.sh" "file://$W/csp-form.html"); rc=$?
  assert_has "a page that forbids every script is still checked (a client's LVI-055)" '"rule":"label"' "$rc $out"
  assert_eq "…and a clean one passes" "0|[]" "$(out=$("$S/lv-headless-a11y.sh" "file://$W/csp-ok.html"); echo "$?|$out")"
  away='[{"type":"goto","url":"file://'"$W"'/form.html"}]'
  out=$("$S/lv-headless-a11y.sh" "file://$W/ok.html" "$away")
  assert_has "actions that end on another page are no verdict (LVI-109)" "ERROR the actions ended on" "$out"

  C="$TEST_DIR/client"; git init -q -b develop "$C"; cd "$C" || exit 1
  git config user.email t@t; git config user.name t
  printf 'project_slug: "ay"\n' > levain.yml; printf '.claude/\n' > .gitignore
  mkdir -p plans/PLN-008-form
  printf '# Plan Registry\n\n| ID | Slug | State | Priority | Branch | Updated | WF | Tags | Deps |\n|-|-|-|-|-|-|-|-|-|\n| PLN-008 | form | testing | — | — | 2026-12-01 | 16.91.0 | — | — |\n\n<!-- Counter: 9 -->\n' > plans/REGISTRY.md
  printf '# Findings\n' > plans/PLN-008-form/findings.md
  git add -A; git commit -qm init
  cp "$W/ok.html" "$W/page.html"
  out=$("$S/lv-a11y-check.sh" PLN-008 "file://$W" /page.html /form.html); rc=$?
  assert_eq "no baseline: report only, exit 0" "0" "$rc"
  assert_has "…the baseline is written" "A11Y=baseline-written" "$out"
  assert_has "…keyed by path + rule + target" '"/form.html|label|#email"' "$(cat .levain/a11y-baseline.json)"
  assert_eq "…and committed on develop" "" "$(git status --porcelain .levain)"
  out=$("$S/lv-a11y-check.sh" PLN-008 "file://$W" /form.html); rc=$?
  assert_eq "known violations pass" "0|A11Y=pass" "$rc|$(printf '%s\n' "$out" | tail -1)"
  cp "$W/form.html" "$W/page.html"
  out=$("$S/lv-a11y-check.sh" PLN-008 "file://$W" /page.html); rc=$?
  assert_eq "a new serious violation: exit 1" "1" "$rc"
  assert_has "…as a PLAN-SCOPED line" "**A11y**: /page.html label (critical) #email ← PLAN-SCOPED" "$out"
  assert_has "…appended unchecked to findings.md" "- [ ] **A11y**: /page.html button-name (critical) #go ← PLAN-SCOPED" "$(cat plans/PLN-008-form/findings.md)"
  assert_has "…routing the plan back to active" "active" "$("$S/lv-findings-route.sh" plans/PLN-008-form 2>/dev/null)"

  # A client's LVI-090: a header button baselined on one page was charged to a
  # plan that only visited another page of the same layout.
  hdr='<header><button id="lang"></button></header>'
  page() { printf '<!doctype html><html lang="en"><head><title>P</title></head><body>%s<main><h1>P</h1>%s</main></body></html>\n' "$1" "$2"; }
  page "$hdr" "" > "$W/round.html"; page "$hdr" "<p>x</p>" > "$W/pass.html"
  page "$hdr" '<button id="own"></button>' > "$W/own.html"
  page '<header><button id="fresh"></button></header>' "" > "$W/fresh.html"
  page "" '<header><button id="lang"></button></header>' > "$W/inmain.html"
  cp .levain/a11y-baseline.json "$TEST_DIR/bl.json"
  printf '{"/round.html|button-name|#lang": {"impact": "critical"}, "__paths__": ["/round.html"]}\n' > .levain/a11y-baseline.json
  one() { "$S/lv-a11y-check.sh" PLN-008 "file://$W" "$1" 2>&1; echo "rc=$?"; }
  one /pass.html > "$TEST_DIR/o1"; one /own.html > "$TEST_DIR/o2"; one /fresh.html > "$TEST_DIR/o3"; one /inmain.html > "$TEST_DIR/o4"
  assert_eq "a layout violation baselined on another page: pass" "rc=0" "$(tail -1 "$TEST_DIR/o1")"
  assert_has "…said in one report-only line" "1 violation(s) in the shared layout" "$(cat "$TEST_DIR/o1")"
  assert_eq "the page's own new violation still fails" "rc=1" "$(tail -1 "$TEST_DIR/o2")"
  assert_has "…naming it" "/own.html button-name (critical) #own ← PLAN-SCOPED" "$(cat "$TEST_DIR/o2")"
  assert_not "…and not the header's" "#lang ←" "$(cat "$TEST_DIR/o2")"
  assert_eq "a layout violation in no baseline fails" "rc=1" "$(tail -1 "$TEST_DIR/o3")"
  assert_eq "the same selector inside main is the page's own: fails" "rc=1" "$(tail -1 "$TEST_DIR/o4")"
  cp "$TEST_DIR/bl.json" .levain/a11y-baseline.json

  printf 'project_slug: "ay"\naccessibility:\n  failOn: critical\n  viewports:\n    - 390x844\n    - 1024x768\n' > levain.yml
  cat > "$W/low.html" <<'HTML'
<!doctype html><html lang="en"><head><title>Low</title></head><body><main><h1>Low</h1>
<p style="color:#777;background:#888">faint</p></main></body></html>
HTML
  out=$("$S/lv-a11y-check.sh" PLN-008 "file://$W" /low.html); rc=$?
  assert_eq "below failOn: report only, exit 0" "0" "$rc"
  assert_has "…one summary line" "below critical" "$out"
  printf 'project_slug: "ay"\naccessibility:\n  enabled: false\n' > levain.yml
  assert_has "enabled: false skips it" "A11Y=disabled" "$("$S/lv-a11y-check.sh" PLN-008 "file://$W" /page.html)"
  printf 'project_slug: "ay"\n' > levain.yml
  out=$("$S/lv-a11y-check.sh" --refresh "file://$W"); rc=$?
  assert_has "--refresh rewrites the baseline from what is there now" "A11y baseline refreshed" "$out"
  assert_has "…so the page's violations are known" '"/page.html|label|#email"' "$(cat .levain/a11y-baseline.json)"

  # Pages that were not served, and pages behind a sign-in (the coordinator's
  # LVI-126, clients' LVI-081 and LVI-083), on a real server.
  cat > "$TEST_DIR/srv.py" <<'PY'
import http.server, sys
from urllib.parse import urlsplit, quote
OK = '<!doctype html><html lang="en"><head><title>P</title></head><body><main><h1>P</h1>%s</main></body></html>'
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def send(self, code, body="", ctype="text/html", **h):
        b = body.encode(); self.send_response(code)
        for k, v in h.items(): self.send_header(k.replace("_", "-"), v)
        self.send_header("Content-Type", ctype); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
    def do_GET(self):
        u = urlsplit(self.path); signed = "in=1" in (self.headers.get("Cookie") or "")
        if u.path == "/code": return self.send(200, OK % "") if u.query else self.send(404)
        if u.path == "/health": return self.send(200, "Healthy", "text/plain")
        if u.path == "/open": return self.send(200, OK % "")
        if u.path == "/signin": return self.send(200, OK % '<a id="go" href="/enter">Enter</a>')
        if u.path == "/enter": return self.send(302, Location="/open", Set_Cookie="in=1")
        if u.path == "/account":
            return self.send(200, OK % '<button id="bare"></button>') if signed else self.send(302, Location="/signin?returnUrl=" + quote(self.path, safe=""))
        self.send(404)
s = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H); print(s.server_port, flush=True); s.serve_forever()
PY
  python3 "$TEST_DIR/srv.py" > "$TEST_DIR/port" & srv=$!
  trap 'kill "$srv" 2>/dev/null; cleanup' EXIT
  for _ in $(seq 50); do [ -s "$TEST_DIR/port" ] && break; sleep 0.1; done
  U="http://127.0.0.1:$(cat "$TEST_DIR/port")"
  steps='[{"type":"goto","url":"'"$U"'/signin"},{"type":"click","selector":"#go"}]'
  a11y() { "$S/lv-headless-a11y.sh" "$U$1" > "$TEST_DIR/r$2" 2>&1; echo "rc=$?" >> "$TEST_DIR/r$2"; }
  a11y /code 1 & p1=$!; a11y "/code?x=1" 2 & p2=$!; a11y /health 3 & p3=$!; a11y /account 4 & p4=$!
  wait "$p1" "$p2" "$p3" "$p4"
  assert_has "an empty 404 is no result, with its status (LVI-126)" "ERROR the page answered 404" "$(cat "$TEST_DIR/r1")"
  assert_has "…exit 2" "rc=2" "$(cat "$TEST_DIR/r1")"
  assert_eq "the same page with its query passes" "[] rc=0" "$(paste -sd' ' - < "$TEST_DIR/r2")"
  assert_has "an answer that is not HTML is no result" "not HTML" "$(cat "$TEST_DIR/r3")"
  assert_has "a redirect to sign-in is no result" "sent the browser to sign in" "$(cat "$TEST_DIR/r4")"

  cp plans/PLN-008-form/findings.md "$TEST_DIR/f0"
  out=$("$S/lv-a11y-check.sh" PLN-008 "$U" /code /open 2>&1); rc=$?
  assert_has "a path that answers 404 is reported as not checked" "/code@390x844(the page answered 404" "$out"
  assert_eq "…and is no finding" "0|same" "$rc|$(cmp -s plans/PLN-008-form/findings.md "$TEST_DIR/f0" && echo same)"
  assert_eq "…nor kept for --refresh" "" "$(grep -xF /code .claude/orchestrator/state/a11y-paths)"
  mkdir -p plans/PLN-008-form/headless
  printf '{"runner":"eval","args":["http://localhost:8108/code?x=1","true","[]"]}\n' > plans/PLN-008-form/headless/c1.json
  out=$("$S/lv-a11y-check.sh" PLN-008 "$U" /code 2>&1); rc=$?
  assert_has "a bare path is checked at the address its saved check used (LVI-083)" "/code is checked as /code?x=1" "$out"
  assert_eq "…and passes" "0|A11Y=pass" "$rc|$(printf '%s\n' "$out" | tail -1)"
  assert_has "without --sign-in a signed-in page is an error" "A11Y=error" "$("$S/lv-a11y-check.sh" PLN-008 "$U" /account 2>&1)"
  out=$("$S/lv-a11y-check.sh" PLN-008 "$U" --sign-in "$steps" /account /open 2>&1); rc=$?
  assert_eq "--sign-in checks the page behind it (LVI-081)" "1" "$rc"
  assert_has "…against the page's own path" "/account button-name (critical) #bare ← PLAN-SCOPED" "$out"
  assert_not "…and nothing is left unchecked" "not checked" "$out"
  "$S/lv-a11y-check.sh" PLN-008 "$U" --sign-in nope /open >/dev/null 2>&1; assert_eq "--sign-in that is no array: exit 2" "2" "$?"

  printf '{"/account|button-name|#bare": {"impact": "critical"}, "/code|html-has-lang|html": {"impact": "serious"}, "/health|document-title|html": {"impact": "serious"}, "__paths__": ["/account", "/code", "/health", "/open"]}\n' > .levain/a11y-baseline.json
  : > .claude/orchestrator/state/a11y-paths
  "$S/lv-a11y-check.sh" --refresh "$U" --no-commit >/dev/null 2>&1
  bl=$(cat .levain/a11y-baseline.json)
  assert_has "--refresh keeps what it knew of a page it could not open signed out" '"/account|button-name|#bare"' "$bl"
  assert_not "…drops a page production does not have" '/code' "$bl"
  assert_not "…and one that is not HTML" '/health' "$bl"
fi

echo ""
echo "a11y: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
