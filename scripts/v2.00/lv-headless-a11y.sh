#!/usr/bin/env bash
# lv-headless-a11y.sh <url> [actions-json] [width] [height]
#
# Accessibility of one page, checked headless (a client's LVI-084). Loads the
# page and runs actions-json exactly as lv-headless-eval.sh does (same
# vocabulary, same default 390x844 viewport), then runs axe-core — pinned and
# provisioned by lv-headless-common.sh like Playwright — with the WCAG 2.1 A
# and AA rules (wcag2a, wcag2aa, wcag21a, wcag21aa).
#
# Output (stdout), one JSON array, one entry per violating element:
#   [{"rule":"label","impact":"critical","target":"#email","count":1}, …]
# count is how many times that rule hit that target. Sorted by impact, worst
# first. An element in the page's frame — inside header, nav or footer (or
# their roles) and outside main — also carries "shared":true, so
# lv-a11y-check.sh can tell a layout's violation from the page's own (a
# client's LVI-090).
#
# A page that was not served is no result (the coordinator's LVI-126): a status
# of 400 or more, an answer that is not HTML, or a redirect to a sign-in page
# that carries the asked-for path as its return address. axe reported a
# missing title and lang on the browser's blank document for an empty 404, and
# a finished plan went back to its builder with nothing to fix.
# LV_A11Y_EXACT_PAGE=1 refuses any other redirect too.
#
# Exit 0 no violations · 1 violations (the JSON says which) · 2 no result:
# stdout "ERROR <reason>" (no node, install failed, navigation or an action
# failed) — never a pass.

set -uo pipefail

URL="${1:-}"
ACTIONS="${2:-[]}"
WIDTH="${3:-390}"
HEIGHT="${4:-844}"

if [ -z "$URL" ]; then
  echo "ERROR usage: lv-headless-a11y.sh <url> [actions-json] [width] [height]"
  exit 2
fi

# shellcheck source=lv-headless-common.sh
source "$(dirname "$0")/lv-headless-common.sh"
wf_headless_check_args "$ACTIONS" "$WIDTH" "$HEIGHT" $(( $# > 4 ? $# - 4 : 0 )) || exit 2
wf_headless_ensure_ready || exit 2
wf_headless_ensure_axe || exit 2

RUNNER="$CACHE_DIR/run-a11y.mjs"
cat > "$RUNNER" <<'NODE'
import { chromium } from 'playwright';
import { readFileSync } from 'node:fs';
import { runActions, watchRequests } from './actions.mjs';
import { watchPage, wrongPage } from './page-check.mjs';

const [, , url, actionsJson, width, height, axeJs] = process.argv;
const ORDER = { critical: 0, serious: 1, moderate: 2, minor: 3 };
let browser;
try {
  browser = await chromium.launch();
  const page = await browser.newPage({ viewport: { width: Number(width), height: Number(height) } });
  watchRequests(page);
  const seen = watchPage(page);
  await page.goto(url, { waitUntil: 'load', timeout: 15000 });
  seen.landed = page.url();
  await page.waitForTimeout(300);
  await runActions(page, JSON.parse(actionsJson || '[]'));
  if (seen.status >= 400) throw new Error(`the page answered ${seen.status}, so there is nothing to audit: ${page.url()}`);
  const asked = new URL(url), at = new URL(page.url());
  if (at.host !== asked.host || at.pathname !== asked.pathname) {
    // "/account" sent to "/signin?returnUrl=%2Faccount" is the sign-in page.
    const back = [...at.searchParams.values()].some((v) => {
      try { const u = new URL(v, asked); return u.host === asked.host && u.pathname === asked.pathname && /^(\/|https?:)/.test(v); } catch { return false; }
    });
    if (back) throw new Error(`the page sent the browser to sign in, so it was not audited: ${page.url()}`);
    if (process.env.LV_A11Y_EXACT_PAGE === '1') throw new Error(`the page redirected to ${page.url()}`);
  }
  const wrong = wrongPage(page, url, seen);
  if (wrong) throw new Error(wrong);
  const type = await page.evaluate(() => document.contentType);
  if (!/html/.test(type)) throw new Error(`the page answered ${type}, not HTML, so there is nothing to audit: ${page.url()}`);
  // Evaluated over the browser's own protocol, not added as a <script>: a page
  // whose Content-Security-Policy forbids inline script refused the tag, so an
  // app with a strict policy could never be checked at all (a client's
  // LVI-055). The page keeps its policy.
  await page.evaluate(readFileSync(axeJs, 'utf8') + '\n;void 0;');
  const result = await page.evaluate(async () => {
    // eslint-disable-next-line no-undef
    const r = await axe.run(document, { runOnly: { type: 'tag', values: ['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa'] }, elementRef: true });
    const FRAME = 'header,nav,footer,[role=banner],[role=navigation],[role=contentinfo]';
    // No element for a node inside an iframe: not shared.
    const shared = el => !!(el && el.closest(FRAME) && !el.closest('main,[role=main]'));
    return r.violations.map(v => ({ rule: v.id, impact: v.impact || 'minor', targets: v.nodes.map(n => ({ target: n.target.join(' '), shared: shared(n.element) })) }));
  });
  await browser.close();
  const rows = new Map();
  for (const v of result) for (const { target: t, shared } of v.targets) {
    const k = v.rule + '\u0000' + t;
    const row = rows.get(k) || { rule: v.rule, impact: v.impact, target: t, count: 0 };
    if (shared) row.shared = true;
    row.count++; rows.set(k, row);
  }
  const out = [...rows.values()].sort((a, b) => (ORDER[a.impact] ?? 9) - (ORDER[b.impact] ?? 9) || a.rule.localeCompare(b.rule) || a.target.localeCompare(b.target));
  console.log(JSON.stringify(out));
  process.exit(out.length ? 1 : 0);
} catch (err) {
  if (browser) { try { await browser.close(); } catch {} }
  console.log(`ERROR ${String((err && err.message) || err).split('\n')[0]}`);
  process.exit(2);
}
NODE

wf_run_in_tmp headless-a11y node "$RUNNER" "$URL" "$ACTIONS" "$WIDTH" "$HEIGHT" "$AXE_JS"
exit $?
