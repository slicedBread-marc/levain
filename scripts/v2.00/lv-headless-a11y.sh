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
# first.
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
import { runActions, watchRequests } from './actions.mjs';

const [, , url, actionsJson, width, height, axeJs] = process.argv;
const ORDER = { critical: 0, serious: 1, moderate: 2, minor: 3 };
let browser;
try {
  browser = await chromium.launch();
  const page = await browser.newPage({ viewport: { width: Number(width), height: Number(height) } });
  watchRequests(page);
  await page.goto(url, { waitUntil: 'load', timeout: 15000 });
  await page.waitForTimeout(300);
  await runActions(page, JSON.parse(actionsJson || '[]'));
  await page.addScriptTag({ path: axeJs });
  const result = await page.evaluate(async () => {
    // eslint-disable-next-line no-undef
    const r = await axe.run(document, { runOnly: { type: 'tag', values: ['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa'] } });
    return r.violations.map(v => ({ rule: v.id, impact: v.impact || 'minor', targets: v.nodes.map(n => n.target.join(' ')) }));
  });
  await browser.close();
  const rows = new Map();
  for (const v of result) for (const t of v.targets) {
    const k = v.rule + '\u0000' + t;
    const row = rows.get(k) || { rule: v.rule, impact: v.impact, target: t, count: 0 };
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
