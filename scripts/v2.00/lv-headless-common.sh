# shellcheck shell=bash
# lv-headless-common.sh
# Shared setup for lv-headless-eval.sh and lv-headless-screenshot.sh. Not
# directly executable — sourced by both.
#
# wf_headless_ensure_ready():
#   - Verifies node/npm exist.
#   - Installs Playwright + Chromium once per machine, cached at
#     $LV_HEADLESS_CACHE (default ~/.cache/wf-headless-browser) and shared
#     across every client project — the download is ~90MB and paying for it
#     per-plan is wasteful.
#   - Writes actions.mjs into that cache dir: a shared action-runner module
#     (`runActions(page, actions)`) both scripts import, so the interaction
#     vocabulary (click, fill, press, keyboard, hover, focus, mouse,
#     mouseDown, mouseUp, drag, touchSwipe, selectOption, check/uncheck, waitForSelector, waitForURL,
#     waitForLoadState, wait, goto, reload, goBack, goForward, evaluate,
#     download, upload, clipboard,
#     clipboardWrite, emulateMedia, throttle, blockRequests, delayRequests,
#     unblockRequests, clearRequests, virtualAuthenticator) is defined in exactly one place. A click, press,
#     keyboard, check/uncheck or selectOption that starts a navigation waits
#     for the new page to load before the next step (LVI-043). It also
#     exports watchRequests(page), which a runner calls on each page before its
#     first navigation so the network log covers it; exprScope(page, consoleErrors):
#     what an expression can name — consoleErrors, downloads, clipboard, requests, passkeys —
#     exprFunction(js), which builds the function evaluated in the page,
#     and verdict(value), which prints PASS/FAIL for true/false and ERROR for anything else.
#   - Sets (unprefixed, in the caller's shell — this is sourced, not
#     subshelled) CACHE_DIR for the caller to build runner/output paths from.
#
# Returns 0 when ready. On failure prints "ERROR <reason>" to stdout (the
# same contract both callers use for their own exit-2 case) and returns 2 —
# the caller must check the return and exit, not just call this and continue.
#
# wf_headless_ensure_axe(): axe-core at a pinned version, for
# lv-headless-a11y.sh (a client's LVI-084). Sets AXE_JS.
#
# wf_headless_check_args <actions-json> <width> <height> <extra-count> [<output-path>]:
#   Refuses the shapes an unquoted or misplaced actions-json produces, before
#   anything touches the disk: actions that are not one JSON array, a width or
#   height that is not a number, positional arguments past the last one, and
#   an output path that is JSON or has no image extension. A shell splits an
#   unquoted '[{"type":"goto","url":"/a/b"}]' into several words, so a
#   fragment lands in a later slot, and the screenshot's mkdir -p of its
#   dirname made a fragment-named directory in the worktree, which then made
#   lv-suite-run --reuse refuse the tree (a client's LVI-026). Prints
#   "ERROR <reason>" and returns 2, like wf_headless_ensure_ready.

# wf_run_in_tmp: each run's node process gets its own temp dir (LVI-077).
# shellcheck source=lv-run-tmp.sh
source "$(dirname "${BASH_SOURCE[0]}")/lv-run-tmp.sh"

wf_headless_check_args() {
  local actions="$1" width="$2" height="$3" extra="$4" out="${5-}"
  if [ "$extra" -gt 0 ]; then
    echo "ERROR $extra argument(s) past the last one - pass actions-json as ONE single-quoted argument: '[{\"type\":...}]'"
    return 2
  fi
  case "$actions" in
    \[*\]) ;;
    *) echo "ERROR actions-json must be one single-quoted JSON array, got: ${actions:0:60}"; return 2 ;;
  esac
  case "$width$height" in
    ''|*[!0-9]*) echo "ERROR width and height must be numbers, got: ${width:0:30} ${height:0:30} - is actions-json quoted?"; return 2 ;;
  esac
  if [ $# -ge 5 ]; then
    case "$out" in
      \{*|\[*|*\"*) echo "ERROR output path looks like JSON: ${out:0:60} - pass <url> <output-path> [actions-json]"; return 2 ;;
      *.png|*.jpg|*.jpeg) ;;
      *) echo "ERROR output path must end in .png, .jpg or .jpeg, got: ${out:0:60}"; return 2 ;;
    esac
  fi
  return 0
}

# wf_headless_ensure_axe — axe-core for lv-headless-a11y.sh (a client's
# LVI-084), provisioned like Playwright: once per machine, at a pinned
# version, in its own directory under the cache ($CACHE_DIR/axe-<version>) so
# installing it never disturbs the Playwright install beside it. Call after
# wf_headless_ensure_ready. Sets AXE_JS. "ERROR <reason>" and 2 on failure.
LV_AXE_VERSION="4.14.1"
wf_headless_ensure_axe() {
  local dir="$CACHE_DIR/axe-$LV_AXE_VERSION"
  AXE_JS="$dir/node_modules/axe-core/axe.min.js"
  [ -f "$AXE_JS" ] && return 0
  mkdir -p "$dir"
  echo "Installing axe-core $LV_AXE_VERSION (first use on this machine, cached at $dir)..." >&2
  if ! npm install --prefix "$dir" "axe-core@$LV_AXE_VERSION" --no-save --no-audit --no-fund --loglevel=error > "$dir/.install.log" 2>&1 \
     || [ ! -f "$AXE_JS" ]; then
    echo "ERROR npm install axe-core@$LV_AXE_VERSION failed - $(tail -3 "$dir/.install.log" 2>/dev/null | tr '\n' ' ')"
    return 2
  fi
  return 0
}

wf_headless_ensure_ready() {
  CACHE_DIR="${LV_HEADLESS_CACHE:-$HOME/.cache/wf-headless-browser}"
  mkdir -p "$CACHE_DIR"
  MARKER="$CACHE_DIR/.installed"

  if ! command -v npm >/dev/null 2>&1 || ! command -v node >/dev/null 2>&1; then
    echo "ERROR no node/npm on this machine - headless evaluation unavailable"
    return 2
  fi

  if [ ! -f "$MARKER" ]; then
    echo "Installing headless browser (first use on this machine, cached at $CACHE_DIR)..." >&2
    if ! npm install --prefix "$CACHE_DIR" playwright@1 --no-save --no-audit --no-fund --loglevel=error > "$CACHE_DIR/.install.log" 2>&1; then
      echo "ERROR npm install playwright failed - $(tail -3 "$CACHE_DIR/.install.log" | tr '\n' ' ')"
      return 2
    fi
    if ! npx --prefix "$CACHE_DIR" playwright install chromium >> "$CACHE_DIR/.install.log" 2>&1; then
      echo "ERROR playwright chromium install failed - $(tail -3 "$CACHE_DIR/.install.log" | tr '\n' ' ')"
      return 2
    fi
    touch "$MARKER"
  fi

  # Is the page an audit is about to judge the one it was asked for? A sign-in
  # that ended on another app's page, or a route that answered with an error
  # page, was audited all the same and its problems recorded against the route
  # (the coordinator's LVI-109). A redirect the app itself makes on the first
  # load, "/" to "/home", is that route.
  cat > "$CACHE_DIR/page-check.mjs" <<'NODE'
const where = (u) => { const x = new URL(u); return `${x.protocol}//${x.host}${x.pathname.replace(/\/+$/, '')}`; };
export function watchPage(page) {
  const seen = { status: 0, landed: '' };
  page.on('response', (r) => {
    try { if (r.request().isNavigationRequest() && r.frame() === page.mainFrame()) seen.status = r.status(); } catch {}
  });
  return seen;
}
// '' when it is the right page, else the reason. LV_HEADLESS_ANY_PAGE=1 for
// actions that are meant to end on another page.
export function wrongPage(page, url, seen) {
  if (seen.status >= 500) return `the page answered ${seen.status}, so there is nothing to audit: ${page.url()}`;
  if (process.env.LV_HEADLESS_ANY_PAGE === '1') return '';
  const now = where(page.url());
  if (now === where(url)) return '';
  if (seen.landed && now === where(seen.landed) && new URL(now).host === new URL(url).host) return '';
  return `the actions ended on ${page.url()}, not on ${url} — end them with a goto back to it (LV_HEADLESS_ANY_PAGE=1 when that page is the one meant)`;
}
// " — on /home" when a redirect means the audited page is not the one named.
export function landedOn(page, url) {
  return where(page.url()) === where(url) ? '' : ` — on ${page.url()}`;
}
NODE

  cat > "$CACHE_DIR/actions.mjs" <<'NODE'
import { readFileSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { resolve as resolvePath } from 'node:path';

// What the actions learned that the page cannot see: a file the browser
// saved, what the clipboard held. Kept per page and handed to the expression
// through exprScope(). Downloads, uploads and the clipboard used to have no
// verb, so an unattended tester recorded every such criterion as "needs:
// device" and gated, and an attended session then passed all of them with a
// hand-written script against this same cached browser (LVI-036).
const STATE = new WeakMap();
function stateOf(page) {
  if (!STATE.has(page)) STATE.set(page, { downloads: [], clipboard: null, requests: [], watching: false, cdp: null, authenticatorId: null, passkeys: [] });
  return STATE.get(page);
}

// The page's network log, for a criterion that counts requests ("exactly one
// POST /api/strokes per stroke under Slow 3G"). Each entry is {method, url,
// path, resourceType, status, failure}; status fills in when the response
// arrives, failure when it does not. A runner calls this before the first
// goto; runActions calls it too, so a page nobody watched still logs from its
// first step. There was no request log and no throttle, so a client's tester
// could only record such a criterion as a devtools step nobody ran (a
// client's LVI-045, LVI-046).
export function watchRequests(page) {
  const st = stateOf(page);
  if (st.watching) return;
  st.watching = true;
  const byReq = new Map();
  page.on('request', (r) => {
    let path = r.url();
    try { const u = new URL(r.url()); path = u.pathname + u.search; } catch {}
    const e = { method: r.method(), url: r.url(), path, resourceType: r.resourceType(), status: null, failure: null };
    byReq.set(r, e);
    st.requests.push(e);
  });
  page.on('response', (res) => { const e = byReq.get(res.request()); if (e) e.status = res.status(); });
  page.on('requestfailed', (r) => { const e = byReq.get(r); if (e) e.failure = (r.failure() || {}).errorText || 'failed'; });
}

// DevTools' own presets (bytes per second, ms), so a criterion that says
// "Slow 3G" means what it meant in the network panel.
const THROTTLE = {
  'slow 3g': { latency: 2000, downloadThroughput: 50000, uploadThroughput: 50000 },
  'fast 3g': { latency: 562.5, downloadThroughput: 180000, uploadThroughput: 84375 },
  'fast 4g': { latency: 165, downloadThroughput: 1012500, uploadThroughput: 168750 },
};

export function exprScope(page, consoleErrors) {
  const st = stateOf(page);
  return { consoleErrors, downloads: st.downloads, clipboard: st.clipboard, requests: st.requests, passkeys: st.passkeys };
}

// `return (<js>)`, with every exprScope() name in scope. A promise is awaited,
// so `navigator.clipboard.readText().then(t => t === "x")` works as well.
export function exprFunction(js) {
  return new Function('__lv', `const { consoleErrors, downloads, clipboard, requests, passkeys } = __lv; return (${js});`);
}

// The verdict an expression's value is: only true and false are one. A string,
// a number, an object or undefined is a probe, not an assertion, and used to
// print PASS whenever it was truthy: a tester's expression that returned
// JSON.stringify({...}) for a look at the state got `PASS "{...}"` (a client's
// LVI-054). It is ERROR (exit 2), carrying the value, so the caller sees what
// came back and writes the comparison the criterion means.
export function verdict(value) {
  const shown = value === undefined ? 'undefined' : JSON.stringify(value);
  if (value === true) { console.log(`PASS ${shown}`); return 0; }
  if (value === false) { console.log(`FAIL ${shown}`); return 1; }
  const kind = value === null ? 'null' : Array.isArray(value) ? 'array' : typeof value;
  console.log(`ERROR expression returned ${kind}, not true or false: ${String(shown).slice(0, 300)}`);
  return 2;
}

// A file for setInputFiles: a path (relative to the cwd), or inline content
// {name, mimeType, text} / {name, mimeType, base64}.
function uploadFile(f) {
  if (typeof f === 'string') return resolvePath(f);
  const buffer = f.base64 != null ? Buffer.from(f.base64, 'base64') : Buffer.from(f.text ?? '', 'utf8');
  return { name: f.name || 'upload.txt', mimeType: f.mimeType || 'text/plain', buffer };
}

// A click, key or check that submits a form starts a navigation the action
// itself does not wait for: Playwright returns once the event is dispatched.
// The next step then ran on the page being left, and a `goto` aborted the POST
// in flight: a client's sign-in criterion (POST /signin -> 302 /signin/sent)
// recorded "the form submit did not navigate headlessly", and the same flow
// passed once a script waited for the URL (the coordinator's LVI-043). So an
// action that may navigate is watched: when a main-frame navigation starts
// within `navGrace` ms (default 250) of it, the step waits for that navigation
// to commit and the new page to reach 'load' before the next one runs. One
// that is aborted (a download, a 204) ends the wait. `"navGrace": 0` opts out.
const NAVIGATES = new Set(['click', 'press', 'keyboard', 'check', 'uncheck', 'selectOption']);

function watchNavigation(page) {
  const main = page.mainFrame();
  const st = { started: false, done: false };
  const onRequest = (r) => {
    if (r.isNavigationRequest() && r.frame() === main) { st.started = true; st.done = false; }
  };
  const onCommit = (f) => { if (f === main && st.started) st.done = true; };
  const onFailed = (r) => { if (r.isNavigationRequest() && r.frame() === main) st.done = true; };
  page.on('request', onRequest);
  page.on('framenavigated', onCommit);
  page.on('requestfailed', onFailed);
  st.stop = () => {
    page.off('request', onRequest);
    page.off('framenavigated', onCommit);
    page.off('requestfailed', onFailed);
  };
  return st;
}

async function settleNavigation(page, st, step) {
  try {
    const graceEnd = Date.now() + (step.navGrace ?? 250);
    while (!st.started && Date.now() < graceEnd) await page.waitForTimeout(25);
    if (!st.started) return;
    const timeout = step.navTimeout || 15000;
    const end = Date.now() + timeout;
    while (!st.done && Date.now() < end) await page.waitForTimeout(25);
    if (!st.done) throw new Error(`${step.type} started a navigation that did not finish within ${timeout}ms`);
    await page.waitForLoadState('load', { timeout });
  } finally {
    st.stop();
  }
}

// waitForURL's url: a "/regex/flags" string, else a Playwright glob or an
// exact URL ("**/signin/sent").
function urlMatcher(u) {
  const m = typeof u === 'string' && u.match(/^\/(.+)\/([a-z]*)$/);
  return m ? new RegExp(m[1], m[2]) : u;
}

// blockRequests' and delayRequests' url: "/api/home" is that path on any
// origin, query ignored; "/api/*" and anything else is a Playwright glob over
// the whole URL.
function routeMatcher(verb, u) {
  if (typeof u !== 'string' || u === '') throw new Error(`${verb} needs "url": a path ("/api/home") or a glob ("**/api/*")`);
  if (!u.startsWith('/')) return u;
  return u.includes('*') ? `**${u}` : (url) => url.pathname === u;
}

async function grantClipboard(page) {
  await page.context().grantPermissions(['clipboard-read', 'clipboard-write']);
  await page.bringToFront();
}

// A point a pointer step names: {x, y}, or {selector[, offsetX, offsetY]} —
// the element's centre in the viewport, moved by the offsets.
async function point(page, spec, timeout) {
  if (spec && spec.selector) {
    const el = await page.waitForSelector(spec.selector, { state: 'visible', timeout });
    const box = await el.boundingBox();
    if (!box) throw new Error(`${spec.selector} has no box to point at`);
    return { x: box.x + box.width / 2 + (spec.offsetX || 0), y: box.y + box.height / 2 + (spec.offsetY || 0) };
  }
  if (!spec || typeof spec.x !== 'number' || typeof spec.y !== 'number') {
    throw new Error('a point needs numeric x and y, or a selector');
  }
  return { x: spec.x, y: spec.y };
}

// drag/touchSwipe: "points" (an array of points), else "from" then "to".
async function dragPoints(page, step, timeout) {
  const specs = Array.isArray(step.points) ? step.points : [step.from, step.to].filter(Boolean);
  if (specs.length === 0) throw new Error(`${step.type} needs "from" (and "to") or "points"`);
  const pts = [];
  for (const s of specs) pts.push(await point(page, s, timeout));
  return pts;
}

export async function runActions(page, actions) {
  watchRequests(page);
  // Granted before the first step, not at the clipboard step: the page's own
  // "Copy" button calls writeText, and without the permission that write
  // fails silently and the read after it finds nothing.
  if ((actions || []).some((a) => a.type === 'clipboard' || a.type === 'clipboardWrite')) {
    await grantClipboard(page);
  }
  for (const step of actions || []) {
    const timeout = step.timeout || 5000;
    const nav = NAVIGATES.has(step.type) && step.navGrace !== 0 ? watchNavigation(page) : null;
    try {
      await runStep(page, step, timeout);
    } catch (e) {
      if (nav) nav.stop();
      throw e;
    }
    if (nav) await settleNavigation(page, nav, step);
  }
  await readPasskeys(page);
}

// What the virtual authenticator holds once the steps are done: `passkeys`,
// each {credentialId, rpId, userHandle, signCount, isResidentCredential}, so
// "enrolling adds a passkey" is `passkeys.length === 1` without trusting the
// page's own list. Empty when no virtualAuthenticator step ran.
async function readPasskeys(page) {
  const st = stateOf(page);
  if (!st.authenticatorId) return;
  const { credentials } = await st.cdp.send('WebAuthn.getCredentials', { authenticatorId: st.authenticatorId });
  st.passkeys.length = 0;
  for (const c of credentials) {
    st.passkeys.push({ credentialId: c.credentialId, rpId: c.rpId ?? null, userHandle: c.userHandle ?? null,
                       signCount: c.signCount, isResidentCredential: c.isResidentCredential });
  }
}

async function runStep(page, step, timeout) {
    switch (step.type) {
      case 'click':
        await page.click(step.selector, { timeout });
        break;
      case 'fill':
        // A saved check holds no password (a client's LVI-010).
        if (step.value === '$LV_TEST_PASSWORD' && !process.env.LV_TEST_PASSWORD) {
          throw new Error(`the saved check left out the password for ${step.selector}: export LV_TEST_PASSWORD (levain.yml test_account_note says how to get it) and run it again`);
        }
        await page.fill(step.selector, step.value === '$LV_TEST_PASSWORD' ? process.env.LV_TEST_PASSWORD : step.value ?? '', { timeout });
        break;
      case 'press':
        // No selector: the key goes to whatever has focus, the way a user's
        // Tab does. Needing a selector made Tab traversal unscriptable (LVI-029).
        if (step.selector) await page.press(step.selector, step.key, { timeout });
        else await page.keyboard.press(step.key);
        break;
      case 'keyboard':
        await page.keyboard.press(step.key);
        break;
      case 'hover':
        await page.hover(step.selector, { timeout });
        break;
      case 'focus':
        await page.focus(step.selector, { timeout });
        break;
      case 'mouse':
        await page.mouse.move(step.x, step.y);
        break;
      // A press, a held press and a drag. 'mouse' only ever moved the pointer,
      // so a hold-to-grow brush, a painted stroke or a drag across a picture
      // could not be reached and every such criterion went to a human (a
      // client's LVI-025, LVI-027, LVI-028, LVI-029). A point is {x, y} or
      // {selector[, offsetX, offsetY]} (the element's centre, offset in px).
      case 'mouseDown': {
        if (step.selector || step.x !== undefined) {
          const p = await point(page, step, timeout);
          await page.mouse.move(p.x, p.y);
        }
        await page.mouse.down({ button: step.button || 'left' });
        break;
      }
      case 'mouseUp': {
        if (step.selector || step.x !== undefined) {
          const p = await point(page, step, timeout);
          await page.mouse.move(p.x, p.y);
        }
        await page.mouse.up({ button: step.button || 'left' });
        break;
      }
      case 'drag': {
        // Press at the first point, hold holdMs, move through every point in
        // `steps` moves per leg (each leg lasting legMs, if given), release.
        // A press held without moving is a drag of one point.
        const pts = await dragPoints(page, step, timeout);
        const steps = Math.max(1, step.steps ?? 10);
        await page.mouse.move(pts[0].x, pts[0].y);
        await page.mouse.down({ button: step.button || 'left' });
        if (step.holdMs) await page.waitForTimeout(step.holdMs);
        for (let i = 1; i < pts.length; i++) {
          const a = pts[i - 1], b = pts[i];
          for (let k = 1; k <= steps; k++) {
            await page.mouse.move(a.x + (b.x - a.x) * k / steps, a.y + (b.y - a.y) * k / steps);
            if (step.legMs) await page.waitForTimeout(step.legMs / steps);
          }
        }
        await page.mouse.up({ button: step.button || 'left' });
        break;
      }
      case 'touchSwipe': {
        // A finger, not a mouse: touchstart/move/end (and pointerType
        // "touch") through CDP, which is what scroll-by-touch and swipe
        // handlers listen for. Same points as drag (a client's LVI-024).
        const pts = await dragPoints(page, step, timeout);
        const steps = Math.max(1, step.steps ?? 10);
        const cdp = await page.context().newCDPSession(page);
        try {
          await cdp.send('Emulation.setTouchEmulationEnabled', { enabled: true, maxTouchPoints: 1 });
          const touch = (type, p) => cdp.send('Input.dispatchTouchEvent', {
            type, touchPoints: type === 'touchEnd' ? [] : [{ x: p.x, y: p.y }],
          });
          await touch('touchStart', pts[0]);
          if (step.holdMs) await page.waitForTimeout(step.holdMs);
          for (let i = 1; i < pts.length; i++) {
            const a = pts[i - 1], b = pts[i];
            for (let k = 1; k <= steps; k++) {
              await touch('touchMove', { x: a.x + (b.x - a.x) * k / steps, y: a.y + (b.y - a.y) * k / steps });
              if (step.legMs) await page.waitForTimeout(step.legMs / steps);
            }
          }
          await touch('touchEnd', pts[pts.length - 1]);
        } finally {
          await cdp.detach().catch(() => {});
        }
        break;
      }
      case 'selectOption':
        await page.selectOption(step.selector, step.value, { timeout });
        break;
      case 'check':
        await page.check(step.selector, { timeout });
        break;
      case 'uncheck':
        await page.uncheck(step.selector, { timeout });
        break;
      case 'waitForSelector':
        await page.waitForSelector(step.selector, { state: step.state || 'visible', timeout });
        break;
      case 'wait':
        await page.waitForTimeout(step.ms || 300);
        break;
      case 'goto':
        await page.goto(step.url, { waitUntil: 'load', timeout: step.timeout || 15000 });
        break;
      case 'goBack':
      case 'goForward': {
        // Browser Back / Forward. A same-document entry (pushState, a hash)
        // resolves too. Going nowhere, or back past the page the run opened
        // (to about:blank), is an error here: a criterion about Back that left
        // the app did not test Back (a client's LVI-055: with no such verb, a
        // browser-Back criterion went to a human as "no verb").
        const opts = { waitUntil: 'load', timeout: step.timeout || 15000 };
        const before = page.url();
        const res = step.type === 'goBack' ? await page.goBack(opts) : await page.goForward(opts);
        if ((res === null && page.url() === before) || page.url() === 'about:blank') {
          throw new Error(`${step.type}: no history entry to go to from ${before}`);
        }
        break;
      }
      case 'evaluate': {
        // A mid-flow script in the page: {"js": "localStorage.setItem('k', 'v')"}.
        // An expression or an arrow function; a returned promise is awaited.
        // Storage, a global, a dispatched event — what no other verb reaches.
        // A throw is the step's error, so a bad script is ERROR, never FAIL.
        if (typeof step.js !== 'string' || step.js.trim() === '') throw new Error('evaluate needs "js": an expression run in the page');
        await page.evaluate(step.js);
        break;
      }
      case 'waitForURL':
        // Explicit: the page must arrive at this URL (a redirect chain's end).
        await page.waitForURL(urlMatcher(step.url), { waitUntil: 'load', timeout: step.timeout || 15000 });
        break;
      case 'waitForLoadState':
        await page.waitForLoadState(step.state || 'load', { timeout: step.timeout || 15000 });
        break;
      case 'reload':
        await page.reload({ waitUntil: 'load', timeout: step.timeout || 15000 });
        break;
      case 'download': {
        // Click what starts it and keep what arrives. The expression reads
        // downloads[i]: {name, filename, size, sha256, text, failure}. text is
        // the file as UTF-8, up to 1 MB; null past that.
        const [dl] = await Promise.all([
          page.waitForEvent('download', { timeout: step.timeout || 15000 }),
          page.click(step.selector, { timeout }),
        ]);
        const failure = await dl.failure();
        const entry = { name: step.name || dl.suggestedFilename(), filename: dl.suggestedFilename(),
                        url: dl.url(), size: 0, sha256: null, text: null, failure };
        if (!failure) {
          const buf = readFileSync(await dl.path());
          entry.size = buf.length;
          entry.sha256 = createHash('sha256').update(buf).digest('hex');
          entry.text = buf.length <= 1048576 ? buf.toString('utf8') : null;
        }
        stateOf(page).downloads.push(entry);
        break;
      }
      case 'upload': {
        // {"selector": "input[type=file]"} sets the input directly; {"click":
        // "#pick"} answers the file chooser a button opens instead.
        const files = (step.files || []).map(uploadFile);
        if (step.click) {
          const [chooser] = await Promise.all([
            page.waitForEvent('filechooser', { timeout }),
            page.click(step.click, { timeout }),
          ]);
          await chooser.setFiles(files);
        } else {
          await page.setInputFiles(step.selector, files, { timeout });
        }
        break;
      }
      case 'clipboard':
        // Read the clipboard into `clipboard` for the expression — after a
        // "Copy" click, say.
        await grantClipboard(page);
        stateOf(page).clipboard = await page.evaluate(() => navigator.clipboard.readText());
        break;
      case 'clipboardWrite':
        // Seed the clipboard, for a paste criterion. "image" seeds a picture
        // instead of text — a path, or inline {base64, mimeType} — so pasting
        // a screenshot is scriptable too: a client's tester recorded "paste a
        // real screenshot from the Mac clipboard" as needs: device, which the
        // gate rightly counts as an excuse for the clipboard, while this verb
        // could only seed text (a client's LVI-007). Chromium's async
        // clipboard takes image/png only.
        await grantClipboard(page);
        if (step.image != null) {
          const img = uploadFile(typeof step.image === 'string' ? step.image : { mimeType: 'image/png', ...step.image });
          const buf = typeof img === 'string' ? readFileSync(img) : img.buffer;
          const type = (typeof img === 'string' ? 'image/png' : img.mimeType) || 'image/png';
          if (type !== 'image/png') throw new Error(`clipboardWrite image must be image/png, got ${type}`);
          await page.evaluate(async (b64) => {
            const bytes = Uint8Array.from(atob(b64), (c) => c.charCodeAt(0));
            await navigator.clipboard.write([new ClipboardItem({ 'image/png': new Blob([bytes], { type: 'image/png' }) })]);
          }, buf.toString('base64'));
        } else {
          await page.evaluate((t) => navigator.clipboard.writeText(t), step.text ?? '');
        }
        break;
      case 'emulateMedia': {
        // Browser settings a criterion names: "with reduced motion on", "in
        // dark mode", "when printed". Any of colorScheme (light|dark|
        // no-preference), reducedMotion (reduce|no-preference), forcedColors
        // (active|none), contrast (more|no-preference), media (screen|print);
        // null resets one. CSS media queries and matchMedia listeners see it
        // at once; a page that read matchMedia only at load needs a "reload"
        // step after it. There was no verb, so every reduced-motion and dark
        // criterion was recorded ERROR or untestable and went to a human
        // (a client's LVI-014, LVI-016, LVI-021).
        const keys = ['colorScheme', 'reducedMotion', 'forcedColors', 'contrast', 'media'];
        const opts = {};
        for (const k of keys) if (k in step) opts[k] = step[k];
        if (Object.keys(opts).length === 0) throw new Error(`emulateMedia needs one of ${keys.join(', ')}`);
        await page.emulateMedia(opts);
        break;
      }
      case 'throttle': {
        // The network a criterion names: {"preset": "Slow 3G"} (also "Fast
        // 3G", "Fast 4G"), {"offline": true}, or custom {"latency": ms,
        // "download": bytes/s, "upload": bytes/s}; {"preset": "off"} lifts
        // it. Applies to every request after it, until lifted. The CDP
        // session is kept for the page's life: detaching it would lift the
        // throttle with it.
        const st = stateOf(page);
        const name = String(step.preset ?? '').toLowerCase();
        let cond;
        if (name === 'off' || name === 'none') {
          cond = { offline: false, latency: 0, downloadThroughput: -1, uploadThroughput: -1 };
        } else if (name) {
          if (!THROTTLE[name]) throw new Error(`throttle preset must be one of Slow 3G, Fast 3G, Fast 4G, off — got ${step.preset}`);
          cond = { offline: false, ...THROTTLE[name] };
        } else if (step.offline || step.latency !== undefined || step.download !== undefined || step.upload !== undefined) {
          cond = { offline: !!step.offline, latency: step.latency ?? 0,
                   downloadThroughput: step.download ?? -1, uploadThroughput: step.upload ?? -1 };
        } else {
          throw new Error('throttle needs "preset", "offline", or "latency"/"download"/"upload"');
        }
        if (!st.cdp) st.cdp = await page.context().newCDPSession(page);
        await st.cdp.send('Network.enable');
        await st.cdp.send('Network.emulateNetworkConditions', cond);
        break;
      }
      case 'blockRequests': {
        // "With /api/home blocked": every matching request from here on fails
        // as if the network dropped it, or is answered with "status" (and
        // "body") when the criterion is about a server error. The page has
        // loaded once before the first step, so follow it with a goto or
        // reload when the criterion is about loading that way. There was no
        // verb, so such a criterion was recorded ERROR and walked by hand (a
        // client's LVI-053).
        const matcher = routeMatcher('blockRequests', step.url);
        await page.route(matcher, (route) => step.status
          ? route.fulfill({ status: step.status, contentType: step.contentType || 'application/json', body: step.body ?? '' })
          : route.abort('failed'));
        break;
      }
      case 'delayRequests': {
        // "With /api/home delayed 2 s": every matching request from here on is
        // held for "ms" and then sent, and nothing else is slowed. throttle's
        // latency slows every request, so a criterion about one slow call
        // could not be set up with it and was recorded ERROR (a client's
        // LVI-054). After a blockRequests for the same url, the block's answer
        // is what arrives late.
        const matcher = routeMatcher('delayRequests', step.url);
        if (typeof step.ms !== 'number' || !(step.ms > 0)) throw new Error('delayRequests needs "ms": how long to hold each request, e.g. 2000');
        await page.route(matcher, async (route) => {
          // unref: a request still held when the run ends must not keep it open.
          await new Promise((r) => { setTimeout(r, step.ms).unref(); });
          await route.fallback().catch(() => {}); // the page may have gone meanwhile
        });
        break;
      }
      case 'unblockRequests':
        // The network is back: lifts every blockRequests and delayRequests on
        // this page.
        await page.unrouteAll({ behavior: 'ignoreErrors' });
        break;
      case 'virtualAuthenticator': {
        // A passkey criterion ("enrol a passkey, then sign in with it"): adds
        // a CDP virtual authenticator to this page, so navigator.credentials
        // .create() and .get() are answered in this browser run, with user
        // presence and verification simulated. Its credentials live only in
        // this run's memory and never reach the operator's real passkey store
        // or password manager. Put it before the click that enrols or signs
        // in; it lasts the page's life, across navigations. Options, all
        // optional: protocol ("ctap2" | "u2f", default ctap2), transport
        // ("internal" default, "usb", "nfc", "ble", "hybrid"), hasResidentKey,
        // hasUserVerification, isUserVerified (all default true; false on
        // isUserVerified is the "user cancels Touch ID" case). With no verb,
        // every passkey criterion was ERROR headless and the operator enrolled
        // a real passkey per acceptance run, each one left behind in their
        // own store (a client's LVI-058).
        const st = stateOf(page);
        if (st.authenticatorId) throw new Error('virtualAuthenticator: this page already has one - one per page');
        if (!st.cdp) st.cdp = await page.context().newCDPSession(page);
        await st.cdp.send('WebAuthn.enable', { enableUI: false });
        const { authenticatorId } = await st.cdp.send('WebAuthn.addVirtualAuthenticator', { options: {
          protocol: step.protocol ?? 'ctap2',
          transport: step.transport ?? 'internal',
          hasResidentKey: step.hasResidentKey ?? true,
          hasUserVerification: step.hasUserVerification ?? true,
          isUserVerified: step.isUserVerified ?? true,
          automaticPresenceSimulation: true,
        } });
        st.authenticatorId = authenticatorId;
        break;
      }
      case 'clearRequests':
        // Start the count here: what the page loaded before this step is
        // dropped from `requests`, so the expression counts only what the
        // criterion's own steps sent.
        stateOf(page).requests.length = 0;
        break;
      default:
        throw new Error(`unknown action type: ${step.type}`);
    }
}
NODE

  return 0
}
