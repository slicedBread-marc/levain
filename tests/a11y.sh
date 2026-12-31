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
fi

echo ""
echo "a11y: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
