# lv-test reference — headless verbs and tools

Read from [../SKILL.md](../SKILL.md) Testing step 3c before writing any check. Every check still runs through `lv-headless-run.sh` (step 3c), which takes the arguments shown below after `PLN-NNN <N> <eval|session|screenshot|http>` (`http` is `lv-headless-http.sh <url> [options]`: status, header and body checks over curl, for the catalogue's `[security]` criteria — `--help` lists its options).

   - **Assertion criteria** (element geometry, computed style, cookie attributes, meta tags, console errors, a redirect's resulting URL, text/element presence, state that must survive a refresh) — formulate the JS boolean expression yourself from the criterion text, and the interaction that leads to it (if any) as an `actions-json` array (`click`/`fill`/`press`/`keyboard`/`hover`/`focus`/`mouse`/`mouseDown`/`mouseUp`/`drag`/`touchSwipe`/`selectOption`/`check`/`uncheck`/`waitForSelector`/`waitForURL`/`waitForLoadState`/`wait`/`goto`/`reload`/`goBack`/`goForward`/`evaluate`/`download`/`upload`/`clipboard`/`clipboardWrite`/`emulateMedia`/`throttle`/`blockRequests`/`unblockRequests`/`clearRequests`/`virtualAuthenticator` — see the script's header comment for the full vocabulary; `press` with no selector is a page-level key such as `Tab`, and CSS selectors pierce open shadow DOM; a click or key that submits a form waits for the page it lands on, and `{"type":"waitForURL","url":"**/signin/sent"}` names that page when the criterion is about it), then run:
     ```bash
     ../../scripts/lv-exec.sh lv-headless-eval.sh "http://localhost:$FEATURE_PORT<route>" "<js-boolean-expression>" '<actions-json>'
     ```
     `actions-json` is optional (defaults to `[]`) — a plain "navigate then assert" criterion needs only the URL and expression. `consoleErrors` (an array of strings, collected across navigation and every action) is in scope for "no console errors" style criteria.

     **A file download, a file upload and the clipboard are scriptable.** `download` clicks and keeps the file, and the expression reads `downloads[i]` (`filename`, `size`, `text`, `sha256`). `upload` fills a file input or answers the file chooser a button opens, from a path or inline content. `clipboard` reads the clipboard into `clipboard` after a Copy click. `clipboardWrite` seeds it for a paste: `text`, or `image` (a PNG path or inline `{"base64":…}`) followed by `{"type":"keyboard","key":"ControlOrMeta+V"}`, so a criterion about pasting a screenshot runs headless — the OS screenshot shortcut that made the image is not what the plan built (a client's LVI-007 recorded it as `needs: device`). A client's LVI-036: an unattended tester recorded all 7 of a plan's Chrome-Assisted criteria as `needs: device — file download requires real browser` and opened a gate, and an attended session then passed all 7 against the same cached browser. The gate now counts a `needs:` note that names a download, an upload or the clipboard as an excuse.

     **A held press, a drag and a touch swipe are scriptable.** `{"type":"drag","from":{"selector":"#picture"},"to":{"x":600,"y":300},"steps":20,"holdMs":1500}` presses, holds, moves and releases; `mouseDown`, `wait`, `mouseUp` is a press held in place; `touchSwipe` takes the same points and sends touch events. A point is `{x,y}` or `{selector}` (its centre, with optional `offsetX`/`offsetY`). A client's LVI-024, LVI-025, LVI-027, LVI-028 and LVI-029: with only a pointer move, every hold-to-grow, painted-stroke and swipe criterion was recorded `ERROR` and sent to a human.

     **A network throttle and a request count are scriptable.** `{"type":"throttle","preset":"Slow 3G"}` applies DevTools' own preset (also `"Fast 3G"`, `"Fast 4G"`, `"off"`, `{"offline":true}`) to every request after it, and the expression reads `requests` — each `{method, path, url, status, failure}` the page sent — so "one POST per stroke in the network panel" is `requests.filter(r => r.method === 'POST' && r.path === '/api/strokes').length === 1`. Put `{"type":"clearRequests"}` before the steps whose requests the criterion counts. A client's LVI-045 and LVI-046: with no such verb, a throttled request-count criterion was recorded as a devtools step nobody ran and went to a human.

     **A blocked or failing request is scriptable.** `{"type":"blockRequests","url":"/api/home"}` makes every later request to that path fail, and `"status":500` answers it with an error instead. The page has already loaded once by then, so add `{"type":"reload"}` (or a `goto`) when the criterion is about loading that way, and put `requests.some(r => r.path === '/api/home' && (r.failure || r.status >= 400))` in the expression: it proves the block was hit, and without it a page that never asked would pass.

     **One slow request is scriptable.** `{"type":"delayRequests","url":"/api/home","ms":2000}` holds every later request to that path for 2 s and slows nothing else; do not approximate it with `throttle`, which slows every request. Add `{"type":"reload"}` as above. To check what the page shows while it waits, put `requests.some(r => r.path === '/api/home' && r.status === null && !r.failure)` in the expression: it proves the request was still held when you looked. To check what it shows afterwards, add a `waitForSelector` with a `timeout` longer than the delay. A client's LVI-054: with no such verb, two criteria naming `/api/home` delayed 2 s were recorded `ERROR` and went to a human.

     **Browser Back and a mid-flow storage edit are scriptable.** `{"type":"goBack"}` and `{"type":"goForward"}` are the browser's own buttons, and a client-side route (`pushState`, a hash) counts. `{"type":"evaluate","js":"localStorage.setItem('prep.round.draft.v1', '…')"}` runs a script in the page between steps — edit or clear storage, set a global, dispatch an event — and a throw in it is `ERROR`, not `FAIL`; add `{"type":"reload"}` after a storage edit when the page reads storage only at load. A client's LVI-055: with neither verb, a browser-Back criterion and an edited-stored-value criterion went to a human as "no verb", and the accepting session scripted both in two minutes.

     **A restart with a setting changed is scriptable.** A criterion that names one ("restarted with `Canvas__Enabled=false`") runs against the same app restarted on the same port:
     ```bash
     eval "$(../../scripts/lv-exec.sh lv-docker-up.sh --env Canvas__Enabled=false)"
     ```
     Run those criteria last, then run `lv-docker-up.sh` with no `--env` to bring the project's own start back before anything else is tested or handed to a human. `STARTUP_RESULT` always comes from the start without `--env`. Use it only for a setting the criterion itself names: one the app needs in order to work is a defect ([step 3](../SKILL.md#testing), the coordinator's LVI-042).

     **No verb for what a criterion needs? Write the Playwright script.** A missing verb is never a reason. After any `lv-headless-*.sh` has run once, the cached browser's directory holds Playwright and the shared action runner, so a script saved there can import both:
     ```bash
     C="${LV_HEADLESS_CACHE:-$HOME/.cache/wf-headless-browser}"
     cat > "$C/<plan>-<n>.mjs" <<'JS'
     import { chromium } from 'playwright';
     import { runActions, verdict } from './actions.mjs';
     const browser = await chromium.launch();
     const page = await browser.newPage({ viewport: { width: 390, height: 844 } });
     await page.goto(process.argv[2]);
     await runActions(page, [ /* the same steps as actions-json */ ]);
     const ok = await page.evaluate(() => /* the criterion, true or false */ false);
     await browser.close();
     process.exit(verdict(ok));
     JS
     ../../scripts/lv-exec.sh lv-headless-run.sh PLN-NNN <n> --verb-gap "<what no verb could do>" \
       mjs "$C/<plan>-<n>.mjs" "http://localhost:$FEATURE_PORT<route>"; rm -f "$C/<plan>-<n>.mjs"
     ```
     `lv-headless-run.sh` saves the script beside the JSON as `headless/c<n>.mjs` and runs that copy from the browser cache, so a replay runs exactly what you ran. It refuses to run one without `--verb-gap`, and the row's Notes say `verb-gap: <what was missing>` too: a raw script is the sign of a missing verb, and the vocabulary grows from those notes (a client's LVI-061).
     Its `PASS`/`FAIL` line is a result like any other. A long flow (signed out, an evaluation, then a chapter) is more steps, not a different kind of criterion. A client's LVI-053: four criteria were recorded `ERROR — no verb to block /api/home; not run`, `not run this session`, `not scripted here` and `needs restart with Canvas__Enabled=false`, and the operator walked all four by hand though Playwright could run every one.

     **A passkey is scriptable.** Put `{"type":"virtualAuthenticator"}` first in `actions-json`, then the clicks that enrol or sign in: a virtual authenticator in this headless run answers the page's passkey prompt, user verification included, and the expression reads `passkeys` (each `{credentialId, rpId, signCount}` it holds). `"isUserVerified": false` is the user declining. Its passkeys exist only in that run, so nothing reaches the operator's real store. A client's LVI-058: with no such verb, every passkey criterion was `ERROR` headless, and each `/lv-accept` had the operator enrol a real passkey that stayed behind in their own store.

     **Reduced motion, dark mode and print are scriptable too.** Start `actions-json` with `{"type":"emulateMedia","reducedMotion":"reduce"}` (or `"colorScheme":"dark"`, `"media":"print"`), then `{"type":"reload"}` if the page reads `matchMedia` only when it loads. A client's LVI-014, LVI-016 and LVI-021: with no such verb, every dark-only and reduced-motion criterion was recorded `ERROR` or untestable and sent to a human.

     **JavaScript off is scriptable.** A "works with JavaScript disabled" criterion runs through `lv-headless-session.sh` with one context carrying `"javaScriptEnabled": false`: the page's own scripts never run, while your actions and `expr` still do. A client's LVI-054 sent exactly that criterion to the operator as `ERROR`, who ran it with Playwright in seconds.

     **`lv-exec.sh` is not a prefix you can drop.** These scripts live in the build it resolves — `scripts/gen/<version>-<stamp>/v2.00/` — so `scripts/lv-headless-eval.sh` does not exist, `ls scripts/` shows no headless anything, and reading the file directly to learn its interface fails. client-d's WFI-019 concluded from exactly those two checks that the harness had shipped without them and rebuilt a Playwright driver by hand; both scripts were installed and working. The header comment is the manual, and the dispatcher serves it for every script whether or not that script parses the flag:
     ```bash
     ../../scripts/lv-exec.sh lv-headless-eval.sh --help
     ```
   - **Visual/subjective criteria** ("looks right", "layout correct on mobile", "feels natural") — run the same kind of `actions-json` to reach the state in question, then capture and judge it yourself instead of leaving it for a human:
     ```bash
     ../../scripts/lv-exec.sh lv-headless-screenshot.sh "http://localhost:$FEATURE_PORT<route>" "/tmp/wf-shots/<plan>-<n>.png" '<actions-json>'
     ```
     On exit 0, **Read the saved PNG and judge it against the criterion as a careful human looking at that screen would** — record PASS/FAIL with a one-line description of what you saw, same as any other result. Pass `width height` (5th/6th args) to check a specific breakpoint the criterion names; default is 390×844 mobile.

     **A criterion about the fold needs `--viewport`.** The default capture is `fullPage` — the whole scrollable document stitched into one tall image, so content the user would have to scroll to reach appears in the PNG exactly as if it were on screen. Any criterion phrased "without scrolling", "above the fold", "visible on landing" or "first thing you see" is unjudgeable from that image in either direction, and client-b read a 390×1196 full-page PNG as satisfying one (WFI-011). Add the flag, and the image stops where the viewport does:
     ```bash
     ../../scripts/lv-exec.sh lv-headless-screenshot.sh "http://localhost:$FEATURE_PORT<route>" "/tmp/wf-shots/<plan>-<n>.png" '<actions-json>' 390 844 --viewport
     ```
     Prefer `lv-headless-eval.sh` with a geometry expression when the criterion can be stated as one (`el.getBoundingClientRect().bottom <= window.innerHeight`) — an assertion beats a judged image. Use `--viewport` when the criterion is genuinely visual *and* about the fold.

     **A criterion that names NO viewport is not a mobile criterion — capture both.** The default is 390×844 because `lv-headless-eval.sh` shares it, not because an unqualified visual claim is about phones. Judging one at the default alone records a verdict about the one width the criterion did not ask about:
     ```bash
     ../../scripts/lv-exec.sh lv-headless-screenshot.sh "http://localhost:$FEATURE_PORT<route>" "/tmp/wf-shots/<plan>-<n>-390.png"  '<actions-json>'  390  844
     ../../scripts/lv-exec.sh lv-headless-screenshot.sh "http://localhost:$FEATURE_PORT<route>" "/tmp/wf-shots/<plan>-<n>-1280.png" '<actions-json>' 1280  800
     ```
     Read both. **PASS only if the claim holds at both widths**; if it holds at one and fails at the other, that is a FAIL, and the note says which width failed and by how much. client-b WFI-034: *"the composition reads as one full-screen warm background"* was judged from the 390px default and recorded PASS. The plate is 324px wide — near-full-bleed at 390, a narrow centred column with flat background either side at 1280. All 7 criteria went down as PASS on a build whose Goal (*"the warm grained plate fills the viewport below the appbar"*) was unmet, and only a human arriving at the manual-test gate caught it.

     Where a width genuinely cannot be reached, that is [a recorded reason it could not be run](../SKILL.md#testing), not a PASS — the same rule as any other criterion this step cannot settle. "I measured it somewhere" is not "I measured it where the claim lives".
   - **The layout audit — every route the plan touches, every run, whatever the criteria say.** The routes are the ones its criteria name (the `/route —` they start with) plus any page whose source the plan's diff changes. For each, with the actions that reach the state the plan changed (a round in progress, the results view):
     ```bash
     ../../scripts/lv-exec.sh lv-headless-layout.sh "http://localhost:$FEATURE_PORT<route>" '<actions-json>'
     ```
     It asserts at 390×844 and 1280×800: no horizontal page scroll; every visible button, link, input, select and radio/checkbox label at least 24px tall (a link inside running text is exempt); each radio and checkbox on the same line as its label's text; no element whose text overflows its box. Exit 0 `PASS`, 1 `FAIL` with one line per offending element above the verdict, 2 `ERROR`. Record one line per route in `test-progress.md`, under the `TREE` stamp, with the verdict line verbatim, and on a FAIL the offending lines under it, indented:
     ```
     LAYOUT_RESULT /round=fail — FAIL layout 390x844 1280x800: 2 problem(s) — target 1, align 1
       - 390x844 target: a.guide "Guide" — 18px tall (< 24px)
       - 390x844 align: label "A long answer…" — label text starts at y=212px, the radio spans y=190px–203px: not on the same line
     ```
     (`=pass` and `=error` likewise.) **A layout FAIL is a FAIL on this build** — the findings exit, one `**Behavior**` finding per offending element, exactly like a failed criterion; `lv-registry-update.sh` refuses `testing → complete` while a `LAYOUT_RESULT …=fail` line stands. It is not a judgement to soften: a client's tester judged 390px screenshots "ambiguous" and passed them, and a script then found a radio alone on a line above its inline-block label and 18px guide links under every result on the same build (the coordinator's LVI-044). An `ERROR` gets the same treatment as any other headless ERROR: fix the actions and re-run.
   - **Criteria needing TWO OR MORE concurrent browsers** ("the same account on two devices", "reload-rejoin while a peer is still connected", "the second tab does not get the session cookie") — `lv-headless-session.sh`. Each named context is a separate browser context with its own cookies and storage, which is what makes it a *device*; `steps` interleave across them, and one `expr` in one named context is the verdict:
     ```bash
     ../../scripts/lv-exec.sh lv-headless-session.sh '{
       "contexts": [ {"name":"phone",  "url":"http://localhost:'"$FEATURE_PORT"'<route>"},
                     {"name":"laptop", "url":"http://localhost:'"$FEATURE_PORT"'<route>"} ],
       "steps":    [ {"context":"phone",  "actions":[{"type":"click","selector":"#join"}]},
                     {"context":"laptop", "actions":[{"type":"reload"}]},
                     {"context":"laptop", "wait":500} ],
       "expr":     {"context":"laptop", "js":"document.querySelectorAll(\".peer\").length === 2"}
     }'
     ```
     Same exit contract as `lv-headless-eval.sh` — 0 `PASS`, 1 `FAIL`, 2 `ERROR` — and `--help` is the header. Pass a long session as `@/path/to/session.json` rather than fighting the quoting.

     **A criterion that needs two browsers is scriptable, not human-only.** client-b WFI-028: PLN-014's criteria 8 and 9 each needed two concurrent contexts, step 3c had no verb for it, and the unattended tester recorded both as untestable — *"no interactive browser window can be opened"* — and opened a manual-test gate. An attended session then wrote a two-context driver by hand against this same cached browser and both passed. The capability was always there; only the vocabulary was missing, and a criterion that is scriptable but has no verb reaches a human exactly as if it were not scriptable at all.
