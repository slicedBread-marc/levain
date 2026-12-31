#!/usr/bin/env bash
# headless.sh — lv-headless-eval.sh, lv-headless-screenshot.sh, lv-headless-layout.sh,
# lv-headless-session.sh and the lv-headless-common.sh they share. /lv-test
# step 3c resolves Chrome-Assisted criteria through these, unattended, and
# their exit code IS the verdict: 0 PASS, 1 FAIL, 2 "could not run" — never a
# FAIL. A script that confused 1 and 2 would fail plans for a missing browser,
# or pass them for a broken selector. None of them had a test before 14.2.x.
#
# Two tiers:
#   contract  always runs: usage errors, no node, a failed install — with the
#             cache pointed at a scratch dir and npm stubbed
#   live      runs the real cached Chromium against local pages; skipped (and
#             said so) on a machine where the browser was never installed
#
# Usage: ./tests/headless.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SD="${LV_TEST_SCRIPT_DIR:-$REPO_ROOT/scripts/v2.00}"
PASS=0
FAIL=0
TEST_DIR=$(mktemp -d)
SERVER_PID=""
NAV_PID=""
trap '[ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null; [ -n "$NAV_PID" ] && kill "$NAV_PID" 2>/dev/null; rm -rf "$TEST_DIR"' EXIT

ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want [$2], got [$3]"; fi; }
has() { if printf '%s\n' "$2" | grep -E -- "$3" >/dev/null; then ok "$1"; else bad "$1" "no /$3/ in: $2"; fi; }
hasnt() { if printf '%s\n' "$2" | grep -E -- "$3" >/dev/null; then bad "$1" "unexpected /$3/ in: $2"; else ok "$1"; fi; }

# run <script> args… → "<exit>|<first stdout line>"
run() { local out rc; out=$(bash "$SD/$1" "${@:2}" 2>/dev/null); rc=$?; printf '%s|%s' "$rc" "$(printf '%s' "$out" | tail -1)"; }

echo "headless.sh"
echo "================"

# ═════════════════════════════════════════════════════════════════════════════
echo
echo "1. Contract (no browser needed)"
export LV_HEADLESS_CACHE="$TEST_DIR/empty-cache"

assert_eq "eval with no arguments: usage, exit 2"      "2|ERROR usage" \
  "$(run lv-headless-eval.sh | cut -c1-13)"
assert_eq "eval with a url but no expression"          "2|ERROR usage" \
  "$(run lv-headless-eval.sh http://x | cut -c1-13)"
assert_eq "screenshot with no output path"             "2|ERROR usage" \
  "$(run lv-headless-screenshot.sh http://x | cut -c1-13)"
assert_eq "layout with no url"                         "2|ERROR usage" \
  "$(run lv-headless-layout.sh | cut -c1-13)"
has "layout: --sizes that are not WxH" \
  "$(run lv-headless-layout.sh http://x --sizes big)" '^2\|ERROR --sizes must be'
has "layout: a third positional (split actions-json)" \
  "$(run lv-headless-layout.sh http://x '[{"type":"click"' '"selector":"x"}]')" '^2\|ERROR argument past the last one'
assert_eq "session with no spec"                       "2|ERROR usage" \
  "$(run lv-headless-session.sh | cut -c1-13)"
assert_eq "session @file that does not exist"          "2|ERROR session file not found: $TEST_DIR/nope.json" \
  "$(run lv-headless-session.sh "@$TEST_DIR/nope.json")"

# A misquoted actions-json is refused before anything touches the disk
# (LVI-026: a fragment in the output-path slot became a directory in the tree).
mkdir -p "$TEST_DIR/cwd"
r=$(cd "$TEST_DIR/cwd" && run lv-headless-screenshot.sh http://x '{"type":"goto","url":"/a/b"}')
has "screenshot: JSON in the output-path slot is refused" "$r" '^2\|ERROR output path looks like JSON'
assert_eq "  and no directory is made from it"           "" "$(ls -A "$TEST_DIR/cwd")"
has "screenshot: an output path with no image extension" \
  "$(run lv-headless-screenshot.sh http://x /tmp/shot)" '^2\|ERROR output path must end'
has "eval: split actions-json (extra arguments)" \
  "$(run lv-headless-eval.sh http://x true '[{"type":"click"' '"selector":"x"}]' 1 2)" '^2\|ERROR 1 argument\(s\) past'
has "eval: actions that are not one JSON array" \
  "$(run lv-headless-eval.sh http://x true 'type:click')" '^2\|ERROR actions-json must be'
has "eval: a width that is not a number" \
  "$(run lv-headless-eval.sh http://x true '[]' '"x"}]')" '^2\|ERROR width and height'

# No node: a PATH with the system tools and nothing else.
nonode=$(PATH=/usr/bin:/bin bash "$SD/lv-headless-eval.sh" http://x true 2>/dev/null); nonode="$nonode|$?"
has "no node/npm on the machine: ERROR, exit 2"        "$nonode" "^ERROR no node/npm.*\|2$"

# A failed first-use install: stub npm that fails, empty cache.
mkdir -p "$TEST_DIR/stub"
printf '#!/bin/sh\necho "npm ERR! network unreachable"\nexit 1\n' > "$TEST_DIR/stub/npm"
printf '#!/bin/sh\nexit 0\n' > "$TEST_DIR/stub/node"
chmod +x "$TEST_DIR/stub/npm" "$TEST_DIR/stub/node"
failed=$(PATH="$TEST_DIR/stub:/usr/bin:/bin" bash "$SD/lv-headless-eval.sh" http://x true 2>/dev/null); failed="$failed|$?"
has "install fails (no network): ERROR, exit 2"        "$failed" "^ERROR npm install playwright failed.*\|2$"
has "and the reason is the installer's own words"      "$failed" "network unreachable"
assert_eq "no install marker is left, so the next run retries" "false" \
  "$([ -f "$LV_HEADLESS_CACHE/.installed" ] && echo true || echo false)"

# ═════════════════════════════════════════════════════════════════════════════
echo
echo "2. Live (the cached Chromium)"
REAL_CACHE="$HOME/.cache/wf-headless-browser"
if ! command -v node >/dev/null 2>&1 || [ ! -f "$REAL_CACHE/.installed" ] || [ ! -d "$REAL_CACHE/node_modules/playwright" ]; then
  echo "  - skipped: no cached headless browser on this machine ($REAL_CACHE)"
  echo "    run any lv-headless-*.sh once with network to install it"
else
  # A scratch cache that borrows the real install, so the runners these
  # scripts write never touch the shared one.
  export LV_HEADLESS_CACHE="$TEST_DIR/cache"
  mkdir -p "$LV_HEADLESS_CACHE"
  ln -s "$REAL_CACHE/node_modules" "$LV_HEADLESS_CACHE/node_modules"
  touch "$LV_HEADLESS_CACHE/.installed"

  mkdir -p "$TEST_DIR/www"
  cat > "$TEST_DIR/www/index.html" <<'HTML'
<!doctype html><html><body>
<h1 id="t">hello</h1>
<button id="b" onclick="document.getElementById('t').textContent='clicked'">go</button>
<input id="i">
<button id="c" onclick="document.cookie='device=one; path=/'">cookie</button>
<div id="v"></div>
<span id="h" onmouseenter="this.textContent='hovered'">tray</span>
<x-menu id="m"></x-menu>
<script>
  customElements.define('x-menu', class extends HTMLElement {
    connectedCallback() { this.attachShadow({ mode: 'open' }).innerHTML = '<button id="s" onclick="this.textContent=\'shadow\'">in</button>'; }
  });
  const n = Number(localStorage.getItem('visits') || 0) + 1;
  localStorage.setItem('visits', n);
  document.getElementById('v').textContent = n;
  console.error('boom from the page');
</script>
</body></html>
HTML
  # A page that sends one POST per click and times it (LVI-045, LVI-046).
  cat > "$TEST_DIR/www/net.html" <<'HTML'
<!doctype html><html><body>
<button id="send" onclick="const t0 = performance.now(); fetch('/api/strokes', { method: 'POST', body: 'x' }).catch(() => {}).finally(() => { window.took = performance.now() - t0; document.getElementById('done').textContent = String(++window.sent); })">send</button>
<div id="done"></div>
<script>window.sent = 0;</script>
</body></html>
HTML
  # A passkey enrol + sign-in page (LVI-058). WebAuthn needs a secure context
  # and a domain rp id, so it is served as localhost, not 127.0.0.1.
  cat > "$TEST_DIR/www/passkey.html" <<'HTML'
<!doctype html><html><body>
<button id="enrol">enrol</button><button id="signin">sign in</button><div id="out"></div>
<script>
const out = document.getElementById('out');
const rand = () => crypto.getRandomValues(new Uint8Array(16));
document.getElementById('enrol').onclick = () => navigator.credentials.create({ publicKey: {
  challenge: rand(), rp: { name: 'test', id: 'localhost' },
  user: { id: rand(), name: 'a@b.test', displayName: 'a' },
  pubKeyCredParams: [{ type: 'public-key', alg: -7 }],
  authenticatorSelection: { residentKey: 'required', userVerification: 'required' } } })
  .then((c) => { out.textContent = 'enrolled'; }, (e) => { out.textContent = 'error ' + e.name; });
document.getElementById('signin').onclick = () => navigator.credentials.get({ publicKey: {
  challenge: rand(), rpId: 'localhost', userVerification: 'required' } })
  .then((c) => { out.textContent = 'signed in'; }, (e) => { out.textContent = 'error ' + e.name; });
</script>
</body></html>
HTML
  cat > "$TEST_DIR/www/files.html" <<'HTML'
<!doctype html><html><body>
<a id="dl" href="data:text/csv;charset=utf-8,name%2Cscore%0Aellie%2C9" download="scores.csv">export</a>
<input id="f" type="file" onchange="f.files[0].text().then(t => { out.textContent = f.files[0].name + ':' + t })">
<button id="pick" onclick="f.click()">choose</button>
<div id="out"></div>
<button id="copy" onclick="navigator.clipboard.writeText('share-code-42')">copy</button>
<textarea id="paste"></textarea>
<div id="shot" tabindex="0"></div>
<script>
document.addEventListener('paste', (e) => {
  const f = [...e.clipboardData.files][0];
  if (f) document.getElementById('shot').textContent = f.type + ':' + f.size;
});
</script>
</body></html>
HTML
  # The layout audit's two fixtures (LVI-044): one that passes at both widths,
  # and one with each defect a client's phone-width screenshots let through.
  cat > "$TEST_DIR/www/layout-good.html" <<'HTML'
<!doctype html><html><head><meta name="viewport" content="width=device-width"><style>
body{margin:0;padding:16px;font:16px/1.5 sans-serif} button,a.btn{display:inline-block;min-height:44px;padding:10px} label{display:flex;gap:8px;align-items:center;min-height:32px}
.sr{position:absolute;width:1px;height:1px;padding:0;margin:-1px;overflow:hidden;clip:rect(0,0,0,0);white-space:nowrap;border:0}
.cp{position:absolute;clip-path:inset(50%);width:1px;height:1px;white-space:nowrap}
a.cta{position:relative} .corner{position:absolute;right:-6px;top:-6px;width:12px;height:12px;border:2px solid}
</style></head><body>
<h1 class="sr">A landing heading kept for screen readers only (LVI-047)</h1>
<div class="cp">Skip to the main content of this page</div>
<p>Read the <a href="/g">guide</a> before you start the round today.</p>
<a class="btn" href="/x">Start</a> <button>Check</button>
<a class="btn cta" href="/y">Book a call<span class="corner"></span></a>
<form><label><input type="radio" name="q"> A long answer that wraps over more than one line at phone width easily enough</label>
<label for="e">Email</label><input id="e" style="height:40px"></form>
<svg viewBox="0 0 200 40" style="width:100%;display:block"><text x="54" y="20" font-size="12">Model 2400 Large</text><text x="120" y="35" font-size="12">Builder <tspan>Brand</tspan></text></svg>
</body></html>
HTML
  cat > "$TEST_DIR/www/layout-bad.html" <<'HTML'
<!doctype html><html><head><meta name="viewport" content="width=device-width"><style>
body{margin:0;font:16px/1.2 sans-serif} form.q label{display:inline-block} .wide{width:600px} .box{width:80px;white-space:nowrap}
a.guide{font-size:13px;display:block;line-height:18px}
</style></head><body>
<form class="q"><input type="radio" id="r1" name="q"><label for="r1">A long answer that wraps over more than one line at phone width, so the inline-block label drops below the radio</label></form>
<div><a class="guide" href="/guide">Guide</a></div>
<div class="box">marbles marbles marbles today</div>
<div class="wide">wide</div>
</body></html>
HTML
  cat > "$TEST_DIR/www/media.html" <<'HTML'
<!doctype html><html><head><style>
body{color:#000} @media (prefers-color-scheme: dark){body{color:#fff}}
@keyframes s{to{transform:rotate(1turn)}} #spin{animation:s 1s infinite}
@media (prefers-reduced-motion: reduce){#spin{animation:none}}
</style></head><body><div id="spin">x</div><div id="rm"></div>
<script>document.getElementById('rm').textContent = matchMedia('(prefers-reduced-motion: reduce)').matches ? 'reduce' : 'motion';</script>
</body></html>
HTML
  cat > "$TEST_DIR/www/pointer.html" <<'HTML'
<!doctype html><html><body style="margin:0">
<div id="pad" style="position:absolute;left:0;top:0;width:400px;height:300px;touch-action:none"></div>
<div id="log"></div>
<script>
const pad = document.getElementById('pad'); window.ev = []; window.held = 0; window.kind = '';
let downAt = 0;
pad.addEventListener('pointerdown', e => { ev.push('down'); downAt = performance.now(); kind = e.pointerType; });
pad.addEventListener('pointermove', e => { if (e.buttons || e.pointerType === 'touch') ev.push('move'); });
pad.addEventListener('pointerup', e => { ev.push('up'); held = performance.now() - downAt; });
pad.addEventListener('touchstart', () => ev.push('touchstart'));
pad.addEventListener('touchend', () => ev.push('touchend'));
</script></body></html>
HTML
  cat > "$TEST_DIR/www/tall.html" <<'HTML'
<!doctype html><html><body style="margin:0"><div style="height:2000px">tall</div></body></html>
HTML
  PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
  ( cd "$TEST_DIR/www" && exec python3 -m http.server "$PORT" --bind 127.0.0.1 >/dev/null 2>&1 ) &
  SERVER_PID=$!; disown "$SERVER_PID" 2>/dev/null
  for _ in $(seq 1 50); do curl -fsS "http://127.0.0.1:$PORT/" >/dev/null 2>&1 && break; sleep 0.1; done
  U="http://127.0.0.1:$PORT/index.html"

  echo "  eval"
  assert_eq "a true expression: PASS, exit 0"          '0|PASS true' \
    "$(run lv-headless-eval.sh "$U" "document.getElementById('t').textContent === 'hello'")"
  assert_eq "a false one: FAIL, exit 1"                '1|FAIL false' \
    "$(run lv-headless-eval.sh "$U" "document.title === 'nope'")"
  # A value that is not true or false is a probe, not a verdict: a truthy
  # JSON string printed PASS (a client's LVI-054). It is ERROR, carrying it.
  assert_eq "a string is ERROR, not a truthy PASS, and carries the value" '2|ERROR expression returned string, not true or false: "hello"' \
    "$(run lv-headless-eval.sh "$U" "document.getElementById('t').textContent")"
  assert_eq "a JSON.stringify probe is ERROR too"      '2|ERROR expression returned string, not true or false: "{\"n\":0}"' \
    "$(run lv-headless-eval.sh "$U" "JSON.stringify({n: 0})")"
  assert_eq "a number is ERROR"                        '2|ERROR expression returned number, not true or false: 390' \
    "$(run lv-headless-eval.sh "$U" "window.innerWidth")"
  assert_eq "a falsy non-boolean is ERROR, not FAIL"   '2|ERROR expression returned null, not true or false: null' \
    "$(run lv-headless-eval.sh "$U" "document.querySelector('#missing')")"
  assert_eq "undefined is ERROR"                       '2|ERROR expression returned undefined, not true or false: undefined' \
    "$(run lv-headless-eval.sh "$U" "void 0")"
  assert_eq "a promise of true is awaited"             '0|PASS true' \
    "$(run lv-headless-eval.sh "$U" "Promise.resolve(true)")"
  r=$(run lv-headless-eval.sh "$U" "document.querySelector('#missing').textContent")
  assert_eq "an expression that throws is ERROR (2), never FAIL" "2" "${r%%|*}"
  assert_eq "actions run before the expression (click)" '0|PASS true' \
    "$(run lv-headless-eval.sh "$U" "document.getElementById('t').textContent === 'clicked'" '[{"type":"click","selector":"#b"}]')"
  assert_eq "fill"                                     '0|PASS true' \
    "$(run lv-headless-eval.sh "$U" "document.getElementById('i').value === 'typed'" '[{"type":"fill","selector":"#i","value":"typed"}]')"
  assert_eq "hover"                                    '0|PASS true' \
    "$(run lv-headless-eval.sh "$U" "document.getElementById('h').textContent === 'hovered'" '[{"type":"hover","selector":"#h"}]')"
  assert_eq "a page-level Tab moves focus (no selector)" '0|PASS true' \
    "$(run lv-headless-eval.sh "$U" "document.activeElement.id === 'i'" '[{"type":"focus","selector":"#b"},{"type":"press","key":"Tab"}]')"
  assert_eq "keyboard: Shift+Tab goes back"            '0|PASS true' \
    "$(run lv-headless-eval.sh "$U" "document.activeElement.id === 'b'" '[{"type":"focus","selector":"#i"},{"type":"keyboard","key":"Shift+Tab"}]')"
  assert_eq "a CSS selector pierces open shadow DOM"   '0|PASS true' \
    "$(run lv-headless-eval.sh "$U" "document.getElementById('m').shadowRoot.getElementById('s').textContent === 'shadow'" '[{"type":"click","selector":"x-menu button"}]')"
  assert_eq "reload: state that survives a refresh"    '0|PASS true' \
    "$(run lv-headless-eval.sh "$U" "document.getElementById('v').textContent === '2'" '[{"type":"reload"}]')"
  assert_eq "consoleErrors holds the page's errors"    '0|PASS true' \
    "$(run lv-headless-eval.sh "$U" "consoleErrors.some(e => e.includes('boom from the page'))")"
  assert_eq "the default viewport is mobile, 390 wide" '0|PASS true' \
    "$(run lv-headless-eval.sh "$U" "window.innerWidth === 390")"
  assert_eq "width and height set a breakpoint"        '0|PASS true' \
    "$(run lv-headless-eval.sh "$U" "window.innerWidth === 1280" '[]' 1280 800)"
  # Downloads, uploads and the clipboard: an unattended tester had no verb for
  # any of them and recorded all 7 of a plan's criteria as "needs: device"
  # (LVI-036).
  F="http://127.0.0.1:$PORT/files.html"
  assert_eq "download: the file is kept, with its name and text" '0|PASS true' \
    "$(run lv-headless-eval.sh "$F" "downloads.length === 1 && downloads[0].filename === 'scores.csv' && downloads[0].text.startsWith('name,score')" '[{"type":"download","selector":"#dl"}]')"
  assert_eq "download: its size is reported"          '0|PASS true' \
    "$(run lv-headless-eval.sh "$F" "downloads[0].size === 18" '[{"type":"download","selector":"#dl"}]')"
  assert_eq "upload: inline content into a file input" '0|PASS true' \
    "$(run lv-headless-eval.sh "$F" "document.getElementById('out').textContent === 'a.csv:x,y'" '[{"type":"upload","selector":"#f","files":[{"name":"a.csv","mimeType":"text/csv","text":"x,y"}]},{"type":"waitForSelector","selector":"#out:not(:empty)"}]')"
  printf 'from disk' > "$TEST_DIR/note.txt"
  assert_eq "upload: a path, through the chooser a button opens" '0|PASS true' \
    "$(run lv-headless-eval.sh "$F" "document.getElementById('out').textContent === 'note.txt:from disk'" '[{"type":"upload","click":"#pick","files":["'"$TEST_DIR/note.txt"'"]},{"type":"waitForSelector","selector":"#out:not(:empty)"}]')"
  assert_eq "clipboard: what a copy button wrote"     '0|PASS true' \
    "$(run lv-headless-eval.sh "$F" "clipboard === 'share-code-42'" '[{"type":"click","selector":"#copy"},{"type":"clipboard"}]')"
  assert_eq "clipboardWrite seeds a paste"            '0|PASS true' \
    "$(run lv-headless-eval.sh "$F" "document.getElementById('paste').value === 'pasted-in'" '[{"type":"clipboardWrite","text":"pasted-in"},{"type":"focus","selector":"#paste"},{"type":"keyboard","key":"ControlOrMeta+V"}]')"
  # A pasted screenshot: clipboardWrite could seed only text, so a criterion
  # about pasting an image was recorded as needs: device (a client's LVI-007).
  PNG1='iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=='
  printf '%s' "$PNG1" | base64 -d > "$TEST_DIR/shot.png" 2>/dev/null || printf '%s' "$PNG1" | base64 -D > "$TEST_DIR/shot.png"
  assert_eq "clipboardWrite image (inline) pastes as a PNG file" '0|PASS true' \
    "$(run lv-headless-eval.sh "$F" "document.getElementById('shot').textContent.startsWith('image/png:')" '[{"type":"clipboardWrite","image":{"base64":"'"$PNG1"'"}},{"type":"focus","selector":"#shot"},{"type":"keyboard","key":"ControlOrMeta+V"},{"type":"waitForSelector","selector":"#shot:not(:empty)"}]')"
  assert_eq "clipboardWrite image (a path) pastes as a PNG file" '0|PASS true' \
    "$(run lv-headless-eval.sh "$F" "document.getElementById('shot').textContent.startsWith('image/png:')" '[{"type":"clipboardWrite","image":"'"$TEST_DIR/shot.png"'"},{"type":"focus","selector":"#shot"},{"type":"keyboard","key":"ControlOrMeta+V"},{"type":"waitForSelector","selector":"#shot:not(:empty)"}]')"
  has "clipboardWrite image that is not a PNG is ERROR, not FAIL" \
    "$(run lv-headless-eval.sh "$F" "true" '[{"type":"clipboardWrite","image":{"base64":"AAAA","mimeType":"image/jpeg"}}]')" '^2\|ERROR.*image/png'
  assert_eq "session exprs see downloads too"         '0|PASS true' \
    "$(run lv-headless-session.sh '{"contexts":[{"name":"a","url":"'"$F"'","actions":[{"type":"download","selector":"#dl"}]}],"expr":{"context":"a","js":"downloads[0].filename === \"scores.csv\""}}')"
  assert_eq "a session expr that is not true or false is ERROR" '2|ERROR expression returned string, not true or false: "scores.csv"' \
    "$(run lv-headless-session.sh '{"contexts":[{"name":"a","url":"'"$F"'","actions":[{"type":"download","selector":"#dl"}]}],"expr":{"context":"a","js":"downloads[0].filename"}}')"
  echo "  media emulation (a client's LVI-014, LVI-016, LVI-021)"
  M="http://127.0.0.1:$PORT/media.html"
  assert_eq "no emulation: light, motion allowed"      '0|PASS true' \
    "$(run lv-headless-eval.sh "$M" "getComputedStyle(document.body).color === 'rgb(0, 0, 0)' && !matchMedia('(prefers-reduced-motion: reduce)').matches")"
  assert_eq "emulateMedia colorScheme dark: CSS sees it" '0|PASS true' \
    "$(run lv-headless-eval.sh "$M" "getComputedStyle(document.body).color === 'rgb(255, 255, 255)'" '[{"type":"emulateMedia","colorScheme":"dark"}]')"
  assert_eq "emulateMedia reducedMotion reduce: the animation is off" '0|PASS true' \
    "$(run lv-headless-eval.sh "$M" "getComputedStyle(document.getElementById('spin')).animationName === 'none'" '[{"type":"emulateMedia","reducedMotion":"reduce"}]')"
  assert_eq "a reload after it: a load-time matchMedia read sees it" '0|PASS true' \
    "$(run lv-headless-eval.sh "$M" "document.getElementById('rm').textContent === 'reduce'" '[{"type":"emulateMedia","reducedMotion":"reduce"},{"type":"reload"}]')"
  r=$(run lv-headless-eval.sh "$M" "true" '[{"type":"emulateMedia"}]')
  has "emulateMedia with no setting is ERROR"         "$r" '^2\|ERROR emulateMedia needs one of'
  assert_eq "session: a context's own colorScheme, from its first load" '0|PASS true' \
    "$(run lv-headless-session.sh '{"contexts":[{"name":"phone","url":"'"$M"'","colorScheme":"dark","reducedMotion":"reduce"},{"name":"laptop","url":"'"$M"'"}],"expr":{"context":"phone","js":"document.getElementById(\"rm\").textContent === \"reduce\" && getComputedStyle(document.body).color === \"rgb(255, 255, 255)\""}}')"
  assert_eq "session: the other context keeps its own settings" '0|PASS true' \
    "$(run lv-headless-session.sh '{"contexts":[{"name":"phone","url":"'"$M"'","colorScheme":"dark"},{"name":"laptop","url":"'"$M"'"}],"expr":{"context":"laptop","js":"getComputedStyle(document.body).color === \"rgb(0, 0, 0)\""}}')"
  # A "works with JavaScript disabled" criterion went to the operator as
  # ERROR: no verb ran a page with JS off (a client's LVI-054). media.html
  # fills #rm from a script, so it stays empty only where scripts are off.
  assert_eq "session: javaScriptEnabled false runs the page with its scripts off" '0|PASS true' \
    "$(run lv-headless-session.sh '{"contexts":[{"name":"nojs","url":"'"$M"'","javaScriptEnabled":false}],"expr":{"context":"nojs","js":"document.getElementById(\"rm\").textContent === \"\""}}')"
  assert_eq "session: …and a context without it still runs them" '0|PASS true' \
    "$(run lv-headless-session.sh '{"contexts":[{"name":"nojs","url":"'"$M"'","javaScriptEnabled":false},{"name":"js","url":"'"$M"'"}],"expr":{"context":"js","js":"document.getElementById(\"rm\").textContent === \"motion\""}}')"
  echo "  network: a request log and a throttle (a client's LVI-045, LVI-046)"
  N="http://127.0.0.1:$PORT/net.html"
  assert_eq "requests: the page load is in the log from the first goto" '0|PASS true' \
    "$(run lv-headless-eval.sh "$N" "requests.some(r => r.method === 'GET' && r.path === '/net.html' && r.status === 200)")"
  assert_eq "clearRequests then two clicks: exactly two POSTs counted" '0|PASS true' \
    "$(run lv-headless-eval.sh "$N" "requests.length === 2 && requests.every(r => r.method === 'POST' && r.path === '/api/strokes')" '[{"type":"clearRequests"},{"type":"click","selector":"#send"},{"type":"waitForSelector","selector":"#done:not(:empty)"},{"type":"click","selector":"#send"},{"type":"waitForSelector","selector":"text=2"}]')"
  assert_eq "no throttle: a local request is fast" '0|PASS true' \
    "$(run lv-headless-eval.sh "$N" "window.took < 1500" '[{"type":"click","selector":"#send"},{"type":"waitForSelector","selector":"#done:not(:empty)"}]')"
  assert_eq "throttle Slow 3G: the same request takes DevTools' 2s latency" '0|PASS true' \
    "$(run lv-headless-eval.sh "$N" "window.took >= 1500" '[{"type":"throttle","preset":"Slow 3G"},{"type":"click","selector":"#send"},{"type":"waitForSelector","selector":"#done:not(:empty)","timeout":15000}]')"
  assert_eq "throttle offline: the request fails, and the log says so" '0|PASS true' \
    "$(run lv-headless-eval.sh "$N" "requests.length === 1 && requests[0].failure !== null" '[{"type":"throttle","offline":true},{"type":"clearRequests"},{"type":"click","selector":"#send"},{"type":"waitForSelector","selector":"#done:not(:empty)"}]')"
  r=$(run lv-headless-eval.sh "$N" "true" '[{"type":"throttle","preset":"dialup"}]')
  has "an unknown throttle preset is ERROR, naming the presets" "$r" '^2\|ERROR throttle preset must be one of Slow 3G'
  assert_eq "session exprs see their own context's requests" '0|PASS true' \
    "$(run lv-headless-session.sh '{"contexts":[{"name":"a","url":"'"$N"'"},{"name":"b","url":"'"$N"'"}],"steps":[{"context":"a","actions":[{"type":"clearRequests"},{"type":"click","selector":"#send"},{"type":"waitForSelector","selector":"#done:not(:empty)"}]}],"expr":{"context":"b","js":"requests.filter(r => r.method === \"POST\").length === 0"}}')"

  echo "  blocked requests (a client's LVI-053)"
  cat > "$TEST_DIR/www/home.html" <<'HTML'
<!doctype html><html><body><div id="s"></div><script>
fetch('/index.html?v=1').then(r => { s.textContent = r.ok ? 'ok' : 'status ' + r.status; }, () => { s.textContent = 'down'; });
</script></body></html>
HTML
  H="http://127.0.0.1:$PORT/home.html"
  assert_eq "blockRequests by path, then reload: the request fails and is in the log" '0|PASS true' \
    "$(run lv-headless-eval.sh "$H" "document.getElementById('s').textContent === 'down' && requests.some(r => r.path === '/index.html?v=1' && r.failure)" '[{"type":"blockRequests","url":"/index.html"},{"type":"clearRequests"},{"type":"reload"},{"type":"waitForSelector","selector":"#s:not(:empty)"}]')"
  assert_eq "a glob with a status answers instead of failing" '0|PASS true' \
    "$(run lv-headless-eval.sh "$H" "document.getElementById('s').textContent === 'status 500'" '[{"type":"blockRequests","url":"**/index.html*","status":500},{"type":"reload"},{"type":"waitForSelector","selector":"#s:not(:empty)"}]')"
  assert_eq "another path is untouched" '0|PASS true' \
    "$(run lv-headless-eval.sh "$H" "document.getElementById('s').textContent === 'ok'" '[{"type":"blockRequests","url":"/index"},{"type":"reload"},{"type":"waitForSelector","selector":"#s:not(:empty)"}]')"
  assert_eq "unblockRequests brings it back" '0|PASS true' \
    "$(run lv-headless-eval.sh "$H" "document.getElementById('s').textContent === 'ok'" '[{"type":"blockRequests","url":"/index.html"},{"type":"unblockRequests"},{"type":"reload"},{"type":"waitForSelector","selector":"#s:not(:empty)"}]')"
  has "blockRequests with no url is ERROR, naming what it needs" \
    "$(run lv-headless-eval.sh "$H" "true" '[{"type":"blockRequests"}]')" '^2\|ERROR blockRequests needs "url"'

  echo "  one delayed request (a client's LVI-054)"
  cat > "$TEST_DIR/www/slow.html" <<'HTML'
<!doctype html><html><body><div id="s"></div><div id="o"></div><script>
const t0 = performance.now();
fetch('/index.html?v=1').then(r => { window.took = performance.now() - t0; s.textContent = r.ok ? 'ok' : 'status ' + r.status; }, () => { s.textContent = 'down'; });
fetch('/home.html').then(() => { window.other = performance.now() - t0; o.textContent = 'ok'; });
</script></body></html>
HTML
  W="http://127.0.0.1:$PORT/slow.html"
  SLOW='{"type":"delayRequests","url":"/index.html","ms":1500}'
  THEN='{"type":"reload"},{"type":"waitForSelector","selector":"#s:not(:empty)"}'
  ERR500='{"type":"blockRequests","url":"/index.html","status":500}'
  LIFT='{"type":"unblockRequests"}'
  assert_eq "delayRequests holds the named request and no other" '0|PASS true' \
    "$(run lv-headless-eval.sh "$W" "window.took >= 1400 && window.other < 1000 && s.textContent === 'ok'" "[$SLOW,$THEN]")"
  assert_eq "while it is held, the page is waiting and the log says so" '0|PASS true' \
    "$(run lv-headless-eval.sh "$W" "s.textContent === '' && requests.some(r => r.path === '/index.html?v=1' && r.status === null && !r.failure)" '[{"type":"delayRequests","url":"/index.html","ms":60000},{"type":"clearRequests"},{"type":"reload"},{"type":"waitForSelector","selector":"#o:not(:empty)"}]')"
  assert_eq "after a block with a status, the error is what arrives late" '0|PASS true' \
    "$(run lv-headless-eval.sh "$W" "window.took >= 1400 && s.textContent === 'status 500'" "[$ERR500,$SLOW,$THEN]")"
  assert_eq "unblockRequests lifts the delay too" '0|PASS true' \
    "$(run lv-headless-eval.sh "$W" "window.took < 1000" "[$SLOW,$LIFT,$THEN]")"
  has "delayRequests with no ms is ERROR, naming what it needs" \
    "$(run lv-headless-eval.sh "$W" "true" '[{"type":"delayRequests","url":"/index.html"}]')" '^2\|ERROR delayRequests needs "ms"'
  has "…and with no url too" \
    "$(run lv-headless-eval.sh "$W" "true" '[{"type":"delayRequests","ms":10}]')" '^2\|ERROR delayRequests needs "url"'

  echo "  browser Back/Forward and a mid-flow script (a client's LVI-055)"
  cat > "$TEST_DIR/www/hist.html" <<'HTML'
<!doctype html><html><body><div id="v"></div><button id="next" onclick="history.pushState({}, '', '?step=2'); show()">next</button><script>
function show() { v.textContent = (location.search || '?step=1') + '|' + (localStorage.getItem('draft') || 'none'); }
addEventListener('popstate', show); show();
</script></body></html>
HTML
  Y="http://127.0.0.1:$PORT/hist.html"
  assert_eq "goBack across documents returns to the page before" '0|PASS true' \
    "$(run lv-headless-eval.sh "$Y" "location.pathname === '/hist.html'" '[{"type":"goto","url":"'"http://127.0.0.1:$PORT/home.html"'"},{"type":"goBack"}]')"
  assert_eq "goBack over a pushState entry fires popstate" '0|PASS true' \
    "$(run lv-headless-eval.sh "$Y" "v.textContent === '?step=1|none'" '[{"type":"click","selector":"#next"},{"type":"goBack"}]')"
  assert_eq "goForward redoes it" '0|PASS true' \
    "$(run lv-headless-eval.sh "$Y" "v.textContent.startsWith('?step=2')" '[{"type":"click","selector":"#next"},{"type":"goBack"},{"type":"goForward"}]')"
  has "goBack past the first page is ERROR, not FAIL" \
    "$(run lv-headless-eval.sh "$Y" "true" '[{"type":"goBack"}]')" '^2\|ERROR .*goBack: no history entry'
  assert_eq "evaluate edits storage mid-flow; a reload reads it" '0|PASS true' \
    "$(run lv-headless-eval.sh "$Y" "v.textContent === '?step=1|edited'" '[{"type":"evaluate","js":"localStorage.setItem(\"draft\", \"edited\")"},{"type":"reload"}]')"
  assert_eq "evaluate awaits a returned promise" '0|PASS true' \
    "$(run lv-headless-eval.sh "$Y" "window.late === 1" '[{"type":"evaluate","js":"new Promise(r => setTimeout(() => { window.late = 1; r(); }, 200))"}]')"
  has "a throw in evaluate is ERROR, not FAIL" \
    "$(run lv-headless-eval.sh "$Y" "true" '[{"type":"evaluate","js":"(() => { throw new Error(\"boom\") })()"}]')" '^2\|ERROR .*boom'
  has "evaluate with no js is ERROR, naming what it needs" \
    "$(run lv-headless-eval.sh "$Y" "true" '[{"type":"evaluate"}]')" '^2\|ERROR evaluate needs "js"'

  echo "  passkeys: a virtual authenticator (a client's LVI-058)"
  K="http://localhost:$PORT/passkey.html"
  assert_eq "enrol, then sign in with the passkey it made, all headless" '0|PASS true' \
    "$(run lv-headless-eval.sh "$K" "document.getElementById('out').textContent === 'signed in' && passkeys.length === 1 && passkeys[0].rpId === 'localhost' && passkeys[0].signCount >= 1" '[{"type":"virtualAuthenticator"},{"type":"click","selector":"#enrol"},{"type":"waitForSelector","selector":"text=enrolled"},{"type":"click","selector":"#signin"},{"type":"waitForSelector","selector":"text=signed in"}]')"
  assert_eq "isUserVerified false: the ceremony is refused, nothing is stored" '0|PASS true' \
    "$(run lv-headless-eval.sh "$K" "document.getElementById('out').textContent.startsWith('error') && passkeys.length === 0" '[{"type":"virtualAuthenticator","isUserVerified":false},{"type":"click","selector":"#enrol"},{"type":"waitForSelector","selector":"text=/^error/","timeout":15000}]')"
  assert_eq "no virtualAuthenticator: passkeys is empty, not undefined" '0|PASS true' \
    "$(run lv-headless-eval.sh "$K" "Array.isArray(passkeys) && passkeys.length === 0")"
  assert_eq "session: a passkey enrolled on one context is not on the other" '0|PASS true' \
    "$(run lv-headless-session.sh '{"contexts":[{"name":"a","url":"'"$K"'","actions":[{"type":"virtualAuthenticator"},{"type":"click","selector":"#enrol"},{"type":"waitForSelector","selector":"text=enrolled"}]},{"name":"b","url":"'"$K"'","actions":[{"type":"virtualAuthenticator"}]}],"expr":{"context":"b","js":"passkeys.length === 0"}}')"
  r=$(run lv-headless-eval.sh "$K" "true" '[{"type":"virtualAuthenticator"},{"type":"virtualAuthenticator"}]')
  has "a second virtualAuthenticator on one page is ERROR" "$r" '^2\|ERROR virtualAuthenticator: this page already has one'

  r=$(run lv-headless-eval.sh "$U" "true" '[{"type":"wave"}]')
  assert_eq "an unknown action is ERROR, naming it"    "2|ERROR unknown action type: wave" "$r"
  r=$(run lv-headless-eval.sh "$U" "true" '[{"type":"waitForSelector","selector":"#never","timeout":300}]')
  assert_eq "a selector that never appears is ERROR"   "2" "${r%%|*}"
  DEAD=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
  r=$(run lv-headless-eval.sh "http://127.0.0.1:$DEAD/" "true")
  assert_eq "a server that is not there is ERROR"      "2" "${r%%|*}"

  echo "  press, hold, drag, swipe (a client's LVI-024, LVI-025, LVI-027, LVI-028, LVI-029)"
  P="http://127.0.0.1:$PORT/pointer.html"
  assert_eq "mouseDown/wait/mouseUp: a press held in place, for the time asked" '0|PASS true' \
    "$(run lv-headless-eval.sh "$P" "ev[0] === 'down' && ev[ev.length-1] === 'up' && held >= 400 && kind === 'mouse'" '[{"type":"mouseDown","selector":"#pad"},{"type":"wait","ms":450},{"type":"mouseUp"}]')"
  assert_eq "drag: down, the moves asked for while pressed, up" '0|PASS true' \
    "$(run lv-headless-eval.sh "$P" "ev[0] === 'down' && ev.filter(e => e === 'move').length >= 20 && ev[ev.length-1] === 'up'" '[{"type":"drag","from":{"selector":"#pad","offsetX":-150},"to":{"x":350,"y":150},"steps":20}]')"
  assert_eq "drag holdMs: held before it moves" '0|PASS true' \
    "$(run lv-headless-eval.sh "$P" "held >= 300" '[{"type":"drag","points":[{"x":10,"y":10},{"x":100,"y":10},{"x":100,"y":100}],"steps":3,"holdMs":300}]')"
  assert_eq "touchSwipe: touch events, pointerType touch" '0|PASS true' \
    "$(run lv-headless-eval.sh "$P" "ev.includes('touchstart') && ev.includes('touchend') && kind === 'touch'" '[{"type":"touchSwipe","from":{"x":200,"y":250},"to":{"x":200,"y":50}}]')"
  r=$(run lv-headless-eval.sh "$P" "true" '[{"type":"drag"}]')
  has "drag with no points is ERROR, naming what it needs" "$r" '^2\|ERROR drag needs "from"'

  echo "  navigation (LVI-043)"
  # A submit the page starts a moment after the click (a POST, then 302 to a
  # new page). The next step used to run on the page being left: the
  # expression read the old URL, and a goto aborted the POST in flight, so no
  # mail was sent — a client's sign-in criterion recorded exactly that ERROR.
  cat > "$TEST_DIR/nav.py" <<'PY'
import http.server, sys, time
LATE = ("<input id='e'><button id='go' onclick=\"setTimeout(function(){var f=document.createElement('form');"
        "f.method='post';f.action='/signin';document.body.appendChild(f);f.submit();},120)\">Send</button>"
        "<button id='stay' onclick=\"this.textContent='stayed'\">x</button>")
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def page(self, body):
        self.send_response(200); self.send_header('Content-Type', 'text/html'); self.end_headers()
        self.wfile.write(body.encode())
    def do_GET(self):
        if self.path.startswith('/signin/sent'):
            self.page("<h1 id='sent'>sent</h1>")
        elif self.path.startswith('/mail'):
            self.page("<p id='mail'>%s</p>" % ('got' if 'signed=1' in (self.headers.get('Cookie') or '') else 'none'))
        elif self.path.startswith('/js'):
            self.page(LATE)
        else:
            self.page("<form method='post' action='/signin'><input id='e' name='e'><button id='go'>Send</button></form>")
    def do_POST(self):
        self.rfile.read(int(self.headers.get('Content-Length') or 0))
        time.sleep(0.4)
        self.send_response(302); self.send_header('Location', '/signin/sent')
        self.send_header('Set-Cookie', 'signed=1; Path=/'); self.end_headers()
http.server.ThreadingHTTPServer(('127.0.0.1', int(sys.argv[1])), H).serve_forever()
PY
  NPORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
  python3 "$TEST_DIR/nav.py" "$NPORT" >/dev/null 2>&1 &
  NAV_PID=$!; disown "$NAV_PID" 2>/dev/null
  for _ in $(seq 1 50); do curl -fsS "http://127.0.0.1:$NPORT/" >/dev/null 2>&1 && break; sleep 0.1; done
  N="http://127.0.0.1:$NPORT"
  assert_eq "a click whose submit starts late: the expression sees the new page" '0|PASS true' \
    "$(run lv-headless-eval.sh "$N/js" "location.pathname === '/signin/sent'" '[{"type":"click","selector":"#go"}]')"
  assert_eq "…and a goto after it does not abort the POST"  '0|PASS true' \
    "$(run lv-headless-eval.sh "$N/js" "document.getElementById('mail').textContent === 'got'" '[{"type":"click","selector":"#go"},{"type":"goto","url":"'"$N"'/mail"}]')"
  assert_eq "a form submit by Enter lands too"              '0|PASS true' \
    "$(run lv-headless-eval.sh "$N/" "location.pathname === '/signin/sent'" '[{"type":"fill","selector":"#e","value":"a@b"},{"type":"press","selector":"#e","key":"Enter"}]')"
  assert_eq "waitForURL names where it lands"               '0|PASS true' \
    "$(run lv-headless-eval.sh "$N/js" "!!document.getElementById('sent')" '[{"type":"click","selector":"#go","navGrace":0},{"type":"waitForURL","url":"**/signin/sent"}]')"
  assert_eq "waitForURL takes a /regex/"                    '0|PASS true' \
    "$(run lv-headless-eval.sh "$N/js" "!!document.getElementById('sent')" '[{"type":"click","selector":"#go","navGrace":0},{"type":"waitForURL","url":"/signin.sent$/"}]')"
  r=$(run lv-headless-eval.sh "$N/js" "true" '[{"type":"waitForURL","url":"**/never","timeout":400}]')
  assert_eq "waitForURL that never arrives is ERROR"        "2" "${r%%|*}"
  assert_eq "a click that navigates nowhere still just clicks" '0|PASS true' \
    "$(run lv-headless-eval.sh "$N/js" "document.getElementById('stay').textContent === 'stayed'" '[{"type":"click","selector":"#stay"}]')"
  assert_eq "a session step waits for the navigation too"   '0|PASS true' \
    "$(run lv-headless-session.sh '{"contexts":[{"name":"a","url":"'"$N"'/js"}],"steps":[{"context":"a","actions":[{"type":"click","selector":"#go"}]}],"expr":{"context":"a","js":"location.pathname === \"/signin/sent\""}}')"
  kill "$NAV_PID" 2>/dev/null

  echo "  layout (LVI-044)"
  L="http://127.0.0.1:$PORT"
  assert_eq "a clean page passes at both widths, visually-hidden text, decorative corners and scaled SVG text included (LVI-047, LVI-017, LVI-005)"          "0|PASS layout 390x844 1280x800: no overflow, targets >= 24px, radios and checkboxes on their label's line, no text overflow" \
    "$(run lv-headless-layout.sh "$L/layout-good.html")"
  lay=$(bash "$SD/lv-headless-layout.sh" "$L/layout-bad.html" 2>/dev/null); rc=$?
  assert_eq "a page with defects is FAIL, exit 1"          1 "$rc"
  has "…the verdict is the last line, with counts"          "$(printf '%s' "$lay" | tail -1)" '^FAIL layout 390x844 1280x800: 7 problem\(s\) — overflow 1, target 3, align 1, text 2$'
  has "horizontal overflow, naming what is past the edge"   "$lay" '^390x844 overflow: document — scrollWidth 600 > clientWidth 390 \(past the edge: div.wide'
  has "an 18px link is under the 24px target"               "$lay" '^390x844 target: a.guide "Guide" — 18px tall'
  has "a radio left alone above its inline-block label"     "$lay" '^390x844 align: label "A long answer'
  has "text wider than its box"                             "$lay" '^390x844 text: div.box "marbles'
  has "a link inside running text is exempt"                "$(bash "$SD/lv-headless-layout.sh" "$L/layout-good.html" --min-target 30 2>/dev/null)" '^PASS'
  assert_eq "--sizes picks the widths"                      "1|FAIL layout 1280x800: 3 problem(s) — target 2, text 1" \
    "$(run lv-headless-layout.sh "$L/layout-bad.html" --sizes 1280x800)"
  has "actions run before the audit"                        "$(run lv-headless-layout.sh "$U" '[{"type":"click","selector":"#b"}]' --sizes 390x844)" '^[01]\|(PASS|FAIL) layout 390x844'
  has "ending on another page is an ERROR, not its verdict (LVI-109)" \
    "$(run lv-headless-layout.sh "$L/layout-good.html" "[{\"type\":\"goto\",\"url\":\"$L/layout-bad.html\"}]" --sizes 390x844)" '^2\|ERROR the actions ended on .*layout-bad'
  has "…unless that page is the one meant" \
    "$(LV_HEADLESS_ANY_PAGE=1 run lv-headless-layout.sh "$L/layout-good.html" "[{\"type\":\"goto\",\"url\":\"$L/layout-bad.html\"}]" --sizes 390x844)" '^1\|FAIL layout.* — on .*layout-bad'
  cat > "$TEST_DIR/www/layout-closed.html" <<'HTML'
<!doctype html><title>Closed</title><body><details><summary style="display:inline-block;height:30px">Menu</summary>
<ul style="width:60px;padding:0"><li style="width:40px">Unbreakablelongwordinhere</li></ul></details></body>
HTML
  has "text inside a closed details is not measured (a client's LVI-066)" "$(run lv-headless-layout.sh "$L/layout-closed.html")" '^0\|PASS'
  r=$(run lv-headless-layout.sh "http://127.0.0.1:$DEAD/")
  assert_eq "a server that is not there is ERROR"           "2" "${r%%|*}"

  echo "  screenshot"
  png_size() { python3 -c 'import struct,sys; d=open(sys.argv[1],"rb").read(24); print("%dx%d" % struct.unpack(">II", d[16:24]) if d[:8]==b"\x89PNG\r\n\x1a\n" else "not-a-png")' "$1"; }
  S="$TEST_DIR/shots/full.png"
  assert_eq "saves and says where: OK, exit 0"         "0|OK $S" \
    "$(run lv-headless-screenshot.sh "http://127.0.0.1:$PORT/tall.html" "$S")"
  assert_eq "full page by default (the whole 2000px)"  "390x2000" "$(png_size "$S")"
  S2="$TEST_DIR/shots/fold.png"
  run lv-headless-screenshot.sh "http://127.0.0.1:$PORT/tall.html" "$S2" --viewport >/dev/null
  assert_eq "--viewport stops at the fold (390x844)"   "390x844" "$(png_size "$S2")"
  S3="$TEST_DIR/shots/desk.png"
  run lv-headless-screenshot.sh --viewport "http://127.0.0.1:$PORT/tall.html" "$S3" '[]' 1280 800 >/dev/null
  assert_eq "flags go anywhere; width/height apply"     "1280x800" "$(png_size "$S3")"
  r=$(run lv-headless-screenshot.sh "http://127.0.0.1:$DEAD/" "$TEST_DIR/shots/none.png")
  assert_eq "a failed navigation is ERROR, and no file" "2|false" \
    "${r%%|*}|$([ -f "$TEST_DIR/shots/none.png" ] && echo true || echo false)"

  echo "  session"
  two='{"contexts":[{"name":"a","url":"'"$U"'"},{"name":"b","url":"'"$U"'"}],
        "steps":[{"context":"a","actions":[{"type":"click","selector":"#c"}]},
                 {"context":"b","actions":[{"type":"reload"}]}],'
  assert_eq "a cookie set in one context is there"     '0|PASS true' \
    "$(run lv-headless-session.sh "$two"'"expr":{"context":"a","js":"document.cookie.includes(\"device=one\")"}}')"
  assert_eq "and not in the other: each is a device"   '0|PASS true' \
    "$(run lv-headless-session.sh "$two"'"expr":{"context":"b","js":"!document.cookie.includes(\"device=one\")"}}')"
  assert_eq "a falsy verdict is FAIL, exit 1"          '1|FAIL false' \
    "$(run lv-headless-session.sh "$two"'"expr":{"context":"b","js":"document.cookie.includes(\"device=one\")"}}')"
  printf '%s' "$two"'"expr":{"context":"a","js":"true"}}' > "$TEST_DIR/s.json"
  assert_eq "@file reads the spec from a file"         '0|PASS true' "$(run lv-headless-session.sh "@$TEST_DIR/s.json")"
  r=$(run lv-headless-session.sh '{"contexts": [')
  has "malformed JSON is ERROR"                        "$r" "^2\|ERROR session json is not valid JSON"
  assert_eq "no contexts is ERROR, pointing at eval"   "2|ERROR session has no contexts - use lv-headless-eval.sh for a single page" \
    "$(run lv-headless-session.sh '{"contexts":[],"expr":{"context":"a","js":"true"}}')"
  assert_eq "no expr is ERROR"                         "2|ERROR session has no expr.js - one boolean expression is the verdict" \
    "$(run lv-headless-session.sh '{"contexts":[{"name":"a"}]}')"
  assert_eq "a duplicate context name is ERROR"        '2|ERROR duplicate context name "a"' \
    "$(run lv-headless-session.sh '{"contexts":[{"name":"a"},{"name":"a"}],"expr":{"context":"a","js":"true"}}')"
  assert_eq "an expr naming no opened context is ERROR" '2|ERROR expr names context "z", which was never opened' \
    "$(run lv-headless-session.sh '{"contexts":[{"name":"a"}],"expr":{"context":"z","js":"true"}}')"
fi

# ═════════════════════════════════════════════════════════════════════════════
echo
echo "3. Saved checks: lv-headless-run.sh and lv-headless-replay.sh (a client's LVI-061)"
# A copy of the scripts whose eval runner is a stub that reports its arguments,
# so saving and replaying are tested without a browser.
SAVE_SD="$TEST_DIR/save-scripts"; cp -R "$SD" "$SAVE_SD"
cat > "$SAVE_SD/lv-headless-eval.sh" <<'STUB'
#!/usr/bin/env bash
echo "$1" >> "${STUB_LOG:?}"
case "$2" in true) echo "PASS true"; exit 0 ;; false) echo "FAIL false"; exit 1 ;; *) echo "ERROR selector #nope never appeared"; exit 2 ;; esac
STUB
export STUB_LOG="$TEST_DIR/stub.log"; : > "$STUB_LOG"
P="$TEST_DIR/proj"; mkdir -p "$P/plans/PLN-001-demo" "$P/.claude"
( cd "$P" && git init -qb develop && git config user.email t@t && git config user.name t
  echo "16.70.0" > .claude/workflow-version
  printf '# Plan Registry\n\n| ID | Slug | State | Priority | Branch | Updated | WF | Tags | Deps |\n|-|-|-|-|-|-|-|-|-|\n| PLN-001 | demo | testing | — | — | 2026-12-17 | 16.70.0 | — | — |\n' > plans/REGISTRY.md
  printf '## Verification Checklist\n\n### Human Test Criteria\n\n#### Chrome-Assisted\n- [ ] /round — the answer survives Back\n- [ ] /round — the draft survives a reload\n' > plans/PLN-001-demo/plan.md
  git add -A && git commit -qm init )
H="$P/plans/PLN-001-demo/headless"
out=$(cd "$P" && "$SAVE_SD/lv-headless-run.sh" PLN-001 1 --account t-c1@x eval "http://localhost:5001/round" true '[]' 2>/dev/null); rc=$?
assert_eq "run: the runner's exit and line come through" "0|PASS true" "$rc|$out"
assert_eq "and the check is saved as headless/c1.json" "true" "$([ -f "$H/c1.json" ] && echo true || echo false)"
has "with the criterion text from --live" "$(cat "$H/c1.json")" '"text": "/round — the answer survives Back"'
has "the exact arguments" "$(cat "$H/c1.json")" '"args": \["http://localhost:5001/round", "true", "\[\]"\]'
has "the account, build and verdict" "$(cat "$H/c1.json")" '"account": "t-c1@x"'
has "the build it ran on" "$(cat "$H/c1.json")" "\"build\": \"$(git -C "$P" rev-parse HEAD)\""
has "the verdict" "$(cat "$H/c1.json")" '"verdict": "PASS"'
(cd "$P" && "$SAVE_SD/lv-headless-run.sh" PLN-001 2 eval "http://localhost:5001/round" nope '[]' >/dev/null 2>&1); rc=$?
assert_eq "an ERROR keeps exit 2" "2" "$rc"
has "and is saved as ERROR with its line" "$(cat "$H/c2.json")" '"output": "ERROR selector #nope never appeared"'
(cd "$P" && "$SAVE_SD/lv-headless-run.sh" PLN-001 2 eval "http://localhost:5001/round" false '[]' >/dev/null 2>&1)
has "last run wins, one file per criterion" "$(cat "$H/c2.json")" '"verdict": "FAIL"'
(cd "$P" && "$SAVE_SD/lv-headless-run.sh" PLN-001 2 --judge PASS >/dev/null 2>&1); rc=$?
assert_eq "--judge is refused on a runner whose exit is its verdict" "64" "$rc"
: > "$STUB_LOG"
out=$(cd "$P" && FEATURE_PORT=6123 "$SAVE_SD/lv-headless-replay.sh" PLN-001 2>/dev/null); rc=$?
assert_eq "replay: any FAIL exits 1" "1" "$rc"
has "it prints one REPLAY line per criterion" "$out" '^REPLAY c1 PASS true'
has "…with the saved check's verdict line" "$out" '^REPLAY c2 FAIL false'
assert_eq "and points the saved URLs at FEATURE_PORT" "http://localhost:6123/round" "$(head -1 "$STUB_LOG")"
# A sign-in server on another local port is another app (a client's LVI-067).
SIGNIN='[{"type":"goto","url":"http://localhost:8084/dev/login"},{"type":"goto","url":"http://localhost:5001/round"}]'
for port in "" 5001; do
  (cd "$P" && FEATURE_PORT=$port "$SAVE_SD/lv-headless-run.sh" PLN-001 1 eval "http://localhost:5001/round" true "$SIGNIN" >/dev/null 2>&1)
  (cd "$P" && FEATURE_PORT=6123 "$SAVE_SD/lv-headless-replay.sh" PLN-001 1 >/dev/null 2>&1)
  has "replay leaves the sign-in server's port alone (saved with port '$port')" "$(cat "$H/c1.json")" 'localhost:8084/dev/login.*localhost:6123/round'
  hasnt "…and moves every one of the app's" "$(cat "$H/c1.json")" 'localhost:5001'
done
PW='[{"type":"fill","selector":"#Password","value":"hunter2 \"x"},{"type":"fill","selector":"#email","value":"a@x"}]'
(cd "$P" && "$SAVE_SD/lv-headless-run.sh" PLN-001 1 eval "http://localhost:5001/round" true "$PW" >/dev/null 2>&1)
hasnt "a typed password is not saved (a client's LVI-010)" "$(cat "$H/c1.json")" 'hunter2'
has "…its place is" "$(cat "$H/c1.json")" 'LV_TEST_PASSWORD'
has "…and the rest of the steps are" "$(cat "$H/c1.json")" 'a@x'
(cd "$P" && FEATURE_PORT=6123 "$SAVE_SD/lv-headless-run.sh" PLN-001 1 eval "http://localhost:6123/round" true "$SIGNIN" >/dev/null 2>&1)
has "the app's port is recorded" "$(cat "$H/c1.json")" '"appPort": "6123"'
(cd "$P" && "$SAVE_SD/lv-headless-replay.sh" PLN-001 >/dev/null 2>&1); rc=$?
assert_eq "replay with no FEATURE_PORT is usage" "64" "$rc"
out=$(cd "$P" && FEATURE_PORT=1 "$SAVE_SD/lv-headless-replay.sh" PLN-001 9 2>/dev/null); rc=$?
assert_eq "a criterion with nothing saved is an ERROR line, exit 2" "2|REPLAY c9 ERROR no saved check" "$rc|$(printf '%s' "$out" | cut -c1-30)"
printf 'console.log("PASS raw"); process.exit(0);\n' > "$TEST_DIR/gap.mjs"
(cd "$P" && "$SAVE_SD/lv-headless-run.sh" PLN-001 1 mjs "$TEST_DIR/gap.mjs" >/dev/null 2>&1); rc=$?
assert_eq "raw Playwright without --verb-gap is refused" "64" "$rc"
if [ -n "${LV_HEADLESS_CACHE:-}" ] && [ -f "$LV_HEADLESS_CACHE/.installed" ] && command -v node >/dev/null 2>&1 && [ -d "$LV_HEADLESS_CACHE/node_modules" ]; then
  out=$(cd "$P" && "$SAVE_SD/lv-headless-run.sh" PLN-001 1 --verb-gap "no verb reads the history length" mjs "$TEST_DIR/gap.mjs" 2>/dev/null); rc=$?
  assert_eq "raw Playwright runs from the browser cache" "0|PASS raw" "$rc|$out"
  assert_eq "and is saved beside the JSON as c1.mjs" "true" "$([ -f "$H/c1.mjs" ] && echo true || echo false)"
  has "the JSON names runner mjs and the gap" "$(cat "$H/c1.json")" '"verbGap": "no verb reads the history length"'
  out=$(cd "$P" && FEATURE_PORT=6123 "$SAVE_SD/lv-headless-replay.sh" PLN-001 1 2>/dev/null); rc=$?
  assert_eq "replay runs the saved sidecar" "0" "$rc"
else
  echo "  - mjs run skipped: no cached headless browser"
fi

# ═════════════════════════════════════════════════════════════════════════════
echo
echo "4. lv-headless-http.sh — status, header and body checks over curl (a client's LVI-078)"
cat > "$TEST_DIR/secapp.py" <<'PY'
import http.server, socketserver, sys, urllib.parse, itertools
hits = {"n": 0}; tok = itertools.count()
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def send(self, code, body=b"", hdrs=()):
        self.send_response(code)
        for k, v in hdrs: self.send_header(k, v)
        self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
    def do_GET(self):
        u = urllib.parse.urlparse(self.path); q = urllib.parse.parse_qs(u.query)
        ret = q.get("ReturnUrl", ["/"])[0]
        if u.path == "/bad-login": self.send(302, b"", [("Location", ret)])
        elif u.path == "/good-login": self.send(302, b"", [("Location", ret if ret.startswith("/") and not ret.startswith("//") else "/")])
        elif u.path == "/headers": self.send(200, b"ok", [("Content-Security-Policy", "default-src 'self'"), ("Set-Cookie", "sid=s3cr3tvalue; path=/; httponly; samesite=lax")])
        elif u.path == "/noheaders": self.send(200, b"ok", [("Set-Cookie", "sid=s3cr3tvalue; path=/")])
        elif u.path == "/host-echo": self.send(200, ("<a href=http://%s/reset>reset</a>" % self.headers.get("X-Forwarded-Host", "app")).encode())
        elif u.path == "/host-safe": self.send(200, b"<a href=http://app.example/reset>reset</a>")
        else: self.send(404, b"no")
    def do_POST(self):
        n = int(self.headers.get("Content-Length", 0)); body = urllib.parse.parse_qs(self.rfile.read(n).decode())
        u = urllib.parse.urlparse(self.path).path; email = body.get("Email", [""])[0]
        if u == "/rate":
            hits["n"] += 1; self.send(429 if hits["n"] > 5 else 200, b"try")
        elif u == "/reset-leaky":
            self.send(200, (b"no such account" if "unknown" in email else b"check your email"))
        elif u == "/reset-alike":
            self.send(200, ('<input name=__t value="%d"> If %s exists, check your email' % (next(tok), email)).encode())
        else: self.send(404, b"no")
class S(http.server.HTTPServer):
    # HTTPServer.server_bind does socket.getfqdn("127.0.0.1"), a reverse lookup
    # that stalled past 20s on the macOS runners before the port was printed.
    def server_bind(self):
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = "127.0.0.1", self.server_address[1]
srv = S(("127.0.0.1", 0), H)
print(srv.server_address[1], flush=True); srv.serve_forever()
PY
python3 -u "$TEST_DIR/secapp.py" > "$TEST_DIR/secapp.port" 2>"$TEST_DIR/secapp.err" &
SECAPP=$!
# Up to 20s: a busy CI runner's first python3 start took longer than 3s once,
# and an empty port then failed every check below as "port 80".
_w=0; while [ ! -s "$TEST_DIR/secapp.port" ] && [ $_w -lt 100 ]; do sleep 0.2; _w=$((_w + 1)); done
SP_=$(head -1 "$TEST_DIR/secapp.port"); B="http://127.0.0.1:$SP_"
[ -n "$SP_" ] || bad "the fixture server printed its port within 20s" \
  "secapp.port is empty; python3 is $(command -v python3) ($(python3 --version 2>&1)); its stderr: $(tail -15 "$TEST_DIR/secapp.err" 2>/dev/null)"
HT="$SD/lv-headless-http.sh"
out=$("$HT" "$B/rate" -X POST -d "Email=x" --repeat 6 --expect-status 429,423); rc=$?
assert_eq "--repeat judges the last answer: the 6th attempt is refused" "0" "$rc"
has "…with a PASS line naming the status" "$out" '^PASS status 429'
out=$("$HT" "$B/rate" -X POST -d "Email=x" --expect-status 200); rc=$?
assert_eq "a single request is judged on its own status" "1" "$rc"
has "…a FAIL names what was wanted" "$out" '^FAIL status 429, wanted 200'
out=$("$HT" "$B/bad-login?ReturnUrl=%2F%2Fevil.example%2F" --expect-local-redirect); rc=$?
assert_eq "an open redirect to //evil fails --expect-local-redirect" "1" "$rc"
has "…naming where it went" "$out" 'redirects off-site: //evil.example/'
assert_eq "a backslash return URL fails too" "1" "$("$HT" "$B/bad-login?ReturnUrl=%2F%5Cevil.example" --expect-local-redirect >/dev/null; echo $?)"
assert_eq "an absolute https return URL fails too" "1" "$("$HT" "$B/bad-login?ReturnUrl=https%3A%2F%2Fevil.example" --expect-local-redirect >/dev/null; echo $?)"
assert_eq "a redirect kept on the site passes" "0" "$("$HT" "$B/good-login?ReturnUrl=%2F%2Fevil.example%2F" --expect-local-redirect --never 'evil\.example' >/dev/null; echo $?)"
out=$("$HT" "$B/headers" --expect-header "Content-Security-Policy: ." --https-header "Strict-Transport-Security: max-age" --cookie-flags); rc=$?
assert_eq "CSP present, cookie HttpOnly + SameSite, HSTS skipped on http: PASS" "0" "$rc"
case "$out" in *s3cr3tvalue*) bad "the output never carries a cookie value" "$out" ;; *) ok "the output never carries a cookie value" ;; esac
out=$("$HT" "$B/noheaders" --expect-header "Content-Security-Policy: ." --cookie-flags); rc=$?
assert_eq "no CSP and a bare cookie: FAIL" "1" "$rc"
has "…naming both" "$out" 'no Content-Security-Policy header; cookie sid lacks HttpOnly SameSite'
case "$out" in *s3cr3tvalue*) bad "…still without the cookie's value" "$out" ;; *) ok "…still without the cookie's value" ;; esac
assert_eq "a forged X-Forwarded-Host echoed into a link fails --never" "1" "$("$HT" "$B/host-echo" -H "Host: evil.example" -H "X-Forwarded-Host: evil.example" --never 'evil\.example' >/dev/null; echo $?)"
assert_eq "…and a page that ignores it passes" "0" "$("$HT" "$B/host-safe" -H "X-Forwarded-Host: evil.example" --never 'evil\.example' >/dev/null; echo $?)"
out=$("$HT" "$B/reset-leaky" -d "Email=known%40example.test" --same-as-data "Email=unknown%40example.test"); rc=$?
assert_eq "a reset that tells known from unknown accounts fails --same-as-data" "1" "$rc"
has "…pages differ" "$out" 'pages differ'
out=$("$HT" "$B/reset-alike" -d "Email=known%40example.test" --same-as-data "Email=unknown%40example.test"); rc=$?
assert_eq "…one that answers alike passes, its echoed address and token aside" "0|PASS answers alike (200)" "$rc|$(printf '%s' "$out" | tail -1)"
assert_eq "no answer is ERROR (exit 2)" "2" "$("$HT" "http://127.0.0.1:9/x" --expect-status 200 >/dev/null 2>&1; echo $?)"
assert_eq "an unknown option is ERROR (exit 2)" "2" "$("$HT" "$B/rate" --bogus >/dev/null 2>&1; echo $?)"
# Saved and replayed like any runner (LVI-061): the http runner is lv-headless-run.sh's.
printf -- '- [ ] /headers [start: anonymous] — [security] SEC-HEADERS: headers\n' >> "$P/plans/PLN-001-demo/plan.md"
n3=$(cd "$P" && "$SD/lv-manual-lint.sh" PLN-001 --live 2>/dev/null | awk -F'\t' '/SEC-HEADERS/ { print $1; exit }')
out=$(cd "$P" && "$SD/lv-headless-run.sh" PLN-001 "${n3:-3}" http "$B/headers" --expect-header "Content-Security-Policy: ." 2>/dev/null); rc=$?
assert_eq "lv-headless-run.sh runs the http runner" "0" "$rc"
has "…and saves it with runner http" "$(cat "$H/c${n3:-3}.json" 2>/dev/null)" '"runner": "http"'
out=$(cd "$P" && FEATURE_PORT="$SP_" "$SD/lv-headless-replay.sh" PLN-001 "${n3:-3}" --no-save 2>/dev/null); rc=$?
assert_eq "…and replays it" "0" "$rc"
has "…with its verdict line" "$out" "^REPLAY c${n3:-3} PASS"
kill "$SECAPP" 2>/dev/null; wait "$SECAPP" 2>/dev/null

echo
echo "================"
echo "Passed: $PASS   Failed: $FAIL"
[ "$FAIL" -eq 0 ]
