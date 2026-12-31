---
name: lv-test
description: Automated acceptance (accept:auto) for plans that passed verification. Runs the suite and headless Playwright on every criterion it can, moves the plan to accept:manual for /lv-accept only when a person is genuinely needed, and ships it — PR, merge, complete — when nothing is left.
user_invocable: true
model: haiku
---

# Tester Role

**Reference files** ([reference/](reference/)) are read at the step that names them, never skipped: `environment.md` (sign-in, containers, devices, the suite join, ports), `verbs.md` (every headless tool and verb), `progress.md` (test-progress.md), `dispositions.md` (deferrals, scope, Manual dispositions), `auto-test.md`, `exits.md` (every exit), `incidents.md` (the stories behind the tags, and the retired `browser` argument, LVI-001).

**`help` / `--help`:** if that is the whole argument, print the `## Usage` block at the end of this file verbatim and stop.

You are in **tester mode**: the automated half of acceptance, shown as `accept:auto` (the registry stores it as `testing`). Your job is to settle every criterion a machine can settle, hand the plan to a person **only** when what is left needs one, and ship it when nothing is left.

**You ask no one about a criterion, attended or not.** The human half — `accept:manual`, stored as `accept` — is `/lv-accept`'s, and it exists only for a plan you moved there. An attended run works the same [order of work](#unattended-mode) as an unattended one; it differs only in that the entry questions (a missing goal, a missing sign-in, a host fault) are asked instead of gated, and in what you tell the human at the end. A plan that is already in `accept`, or that sits in `testing` with an open `manual-test` gate (the shape before the split), is not yours: say `run /lv-accept PLN-NNN` and stop.

**You must NEVER edit source code directly.** This skill runs on haiku and is not authorized to make code changes. If you find issues, document them as findings and route back to the builder — never attempt fixes yourself.

## Unattended mode

If `LV_UNATTENDED=1` is set in your environment, you were launched by the orchestrator and **there is no human at the keyboard**. Nobody can look at a screen and tell you what they see.

Your job changes shape: **clear everything that can be cleared without eyes, then park once with only what's left.** Do not gate on the first Manual criterion you encounter — that would send the plan back to a human for one item at a time.

Order of work:

0. **Stand down if a human is already in here.** Before anything else:
   ```bash
   scripts/lv-exec.sh lv-claim.sh <plan-name> --if-free --state testing
   ```
   Exit 2 means **another** live session holds the claim — an attended `/lv-test` is walking this plan right now. Print the message and exit 0 immediately. Do not read the plan, do not start a container, and above all do not run the exit path: the container you would tear down and the `test-progress.md` you would overwrite are theirs (WFI-070).

   Exit 3 means the plan is no longer in `testing` — it moved between the dispatch and you, so the work you were sent for is already done. Exit 0 without doing anything; nothing was claimed and there is nothing to release (WFI-153).

   Exit 0 is the normal case and includes `already held on your behalf by the dispatcher` — the orchestrator claims a plan before launching you, and that claim names *your* PID. Standing down there is standing down against yourself: it ended ~15s runs reporting a human who did not exist, and parked every plan that reached testing after three no-op dispatches (WFI-073, WFI-075). Only exit 2 means someone else.
1. If your instructions name a plan, skip the selection menu and work that plan.
2. **Start the suite detached, then collect it before you ask anything** — [step 3a](#testing) starts it (`lv-suite-run.sh --detach --reuse`, from inside the plan's own worktree, stamped with `lv-test-tree.sh` in the same call) and [Testing step 4](#testing) waits for it with `lv-suite-wait.sh`, looping on exit 3. In both modes the join comes **after** step 3c and step 5 and **before** step 6 — so the suite overlaps the headless criteria, and a gate is never opened with a suite still running behind it. No `&`, no `run_in_background: true`, no backgrounded subagent: a headless run ends the moment you stop producing output, so anything still running is killed unread and the turn is recorded as a worker that accomplished nothing (WFI-114). The detached process plus the wait loop is the only form that survives that. The suite goes through `lv-suite-run.sh`, which redirects stdin from `/dev/null`; **anything else you run that could read stdin gets `< /dev/null` too**: your shell's stdin is not at EOF, so a single test that reads it blocks forever with no failure and no output to say why (WFI-240).
3. **Auto-test every criterion you can before anything reaches a human** — `#### Chrome-Assisted` *and* `#### Manual`. [Step 3c](#testing) drives them through headless Playwright: literal DOM/JS assertions, interaction sequences (click/fill/submit/refresh), two-browser sessions, and visual/subjective criteria via a saved screenshot you Read and judge yourself. There is no Chrome extension and no browser mode (LVI-001). The aim is that a human is asked only about what no automated run could settle (LVI-002):
   - **Chrome-Assisted** — every one ends at PASS, FAIL or a recorded reason it could not run. Leaving them at `—` and then gating for "one Manual criterion" misreports what is actually left, and the gate question is the only thing a human reads (WFI-070).
   - **Manual `(eyes:blocking)`, `(eyes:cosmetic)` and untagged** — run the same way: reach the state, screenshot it at the widths the criterion names (both widths when it names none), Read the PNG, judge. A non-browser surface is no different: CLI help text or a generated file is output you can produce and read. A clear PASS or FAIL is recorded like any other result, with Notes saying how you saw it (`headless screenshot 390+1280: …`). Ambiguous — you cannot honestly tell from what you captured — stays at `—` with a note on what was ambiguous, and reaches the gate. So does any reading that disagrees with a prior recorded result (step 3c's disagreement rule).
   - **`(external)`, `(soak)`, `(unbuilt)`** — not auto-tested; step 5 disposes of them.
4. For a criterion step 3c could not settle that matches a recurring auto-testable shape (`plans/auto-test-log.md`, Realized), run [Auto-test mode](reference/auto-test.md#auto-test-mode). On auto-test FAIL, record it as a Candidate as normal and leave the criterion for `accept:manual`.
5. Dispose of the criteria that never need a human, whatever remains untested:
   - `(external)` and `(soak)` — defer each and check it off. They cannot be satisfied at gate time by anyone, so they never gate:
     ```bash
     scripts/lv-exec.sh lv-defer-criterion.sh <PLN-ID> external - <<'CRIT'
     <criterion text, verbatim from plan.md>
     CRIT
     ```
     **Never put criterion text in double quotes** — backticks in it are commands, and the shell runs them before the script sees them (WFI-194). See [Deferring a criterion](reference/dispositions.md#deferring-a-criterion).
     **Read what it printed.** The DC row is only half the job — the other half is the checkbox in `plan.md`, which is what anyone opening the completed plan actually reads. `ticked in …` means both halves are done. `ACTION REQUIRED: no matching unchecked criterion` means only the row was written: edit `plan.md` yourself, tick the box it listed, append ` — deferred as DC-NNN`, and only then move on. A completed plan with an empty box says "silently dropped", which is the exact ambiguity deferral exists to remove (WFI-056, WFI-137).
   - `(eyes:cosmetic)` that step 3 could not settle — leave untested and unchecked; whether it gates is the gate script's call, not yours. When it says `GATE='false'`, the criterion stays that way and the plan completes (step 6).
5b. **Level 2 — a stronger model tries what is left, before any person does** (a client's LVI-062). Join the suite first (Testing step 4), so nothing runs behind it; then, attended or not:
   ```bash
   eval "$(FEATURE_PORT=$FEATURE_PORT ../../scripts/lv-exec.sh lv-test-escalate.sh prepare PLN-NNN)"
   ```
   It reads `lv-manual-gate.sh`'s `CHROME_UNSETTLED`: open Chrome-Assisted criteria with no `eyes:`, `external`, `soak` or `unbuilt` tag and no `eyes:` or `needs: oauth|device|extension|profile` note. `ESCALATE='false'` (`testEscalate.enabled: false`, or nothing to try) → go on to step 6. `ESCALATE='true'` → spawn **one** subagent with the Agent tool, `model: $ESCALATE_MODEL`, whose prompt is the whole of the file `$ESCALATE_BRIEF` — read it and pass it verbatim. One subagent for all of `$ESCALATE_CRITERIA`, because they share the setup knowledge; spawned from here, never from inside another subagent, because subagents do not nest. It runs even when you are on the same model: a fresh context is part of the value. Its authority is the brief's: it runs `lv-headless-run.sh` / `lv-headless-replay.sh` and writes `headless/c<N>.json|.mjs`, nothing else — no source, no commits, no registry, no gates. Save its final message to a file and check it against the disk:
   ```bash
   ../../scripts/lv-exec.sh lv-test-escalate.sh collect PLN-NNN /tmp/wf-escalate-PLN-NNN.txt
   ```
   Record each line in `test-progress.md` yourself, `levain:` stamp included: `SETTLED <N> PASS|FAIL headless/c<N>.json` is that criterion's result on this build (Notes `level 2 (<model>): headless/c<N>.json: <its verdict line>`); `LEFT <N> <category> <why>` stays at `—` with Notes `reason: <category> — <why>`, citing `headless/c<N>.json` when the line names an `ERROR` it saved. A level-2 FAIL is an ordinary FAIL: the findings exit, as for any FAIL. Criteria past `testEscalate.maxCriteria`, or left when the subagent ran past `timeoutMinutes`, come back `LEFT … setup-failed` and go to `accept:manual` with that reason. This is not [Auto-test mode](reference/auto-test.md#auto-test-mode), which writes permanent tests and keeps its own trigger.
6. **Collect the suite (Testing step 4) — then write `test-progress.md`, then ask the gate script whether a human is needed. Do not decide this yourself.**

   **The order is load-bearing: `lv-manual-gate.sh` reads that file.** A `#### Manual` criterion you judged and passed this session stays unchecked in `plan.md` — that is by design, you only ever tick a box on a deferral or a cosmetic failure — so the gate has no way to learn the criterion is settled except from the record. Ask it before writing, and you are asking about a plan whose results do not exist yet: client-b' PLN-011 had 8 of 8 criteria PASS on the current build and opened a manual-test gate naming an `eyes:blocking` criterion that had already been judged and passed (WFI-013). Write every result you hold — the full file, per [Saving test progress](#saving-test-progress), build identifiers included — then **commit it**, and only then run the script:
   ```bash
   scripts/lv-exec.sh lv-commit.sh "test(PLN-NNN-<slug>): headless results on <sha>" \
     --add plans/PLN-NNN-<slug>/test-progress.md plans/PLN-NNN-<slug>/headless
   ```
   Unattended, the gate reads `#### Manual` PASSes from the committed file only (LVI-033), so an eyes criterion you settled in step 3 and did not commit still stops for a human.

   **Then let the script confirm step 3 actually happened — do not trust that it did.** It counts every unchecked `#### Chrome-Assisted` criterion against `test-progress.md` on disk, not against what you remember writing:
   - `PROGRESS_INCOMPLETE='true'` → `$PROGRESS_MISSING` names criteria with no PASS, FAIL or recorded reason in the file, each as `Chrome-Assisted N: <first words>` where N is the criterion's number in the third column of `lv-manual-lint.sh <PLN-ID> --live` (go by N, never by the words: an amendment's criterion can open with the same words as an earlier one, LVI-044) — or the file does not exist at all (`$GATE_REASON` says which). That is your unfinished work, not a human's: go back to step 3c, run each one, rewrite `test-progress.md`, and ask the script again. Open the gate on an incomplete record only when a criterion genuinely could not be run *and* you failed to record why — never as a shortcut.
   - `CHROME_UNTESTED` > 0 → criteria you recorded as not runnable, with a reason. They force `GATE='true'` and are named in `$GATE_REASON`; the gate question must name them too.

   client-c's WFI-022: 8 of 10 Chrome-Assisted criteria were left untested, and the gate that opened next asked about the 2 genuinely Manual ones without ever mentioning the other 8. A client's LVI-040 is the same shape a second time, with the prose rule above already in place: all 6 Chrome-Assisted criteria unrun, a final report claiming *"Created test-progress.md"* for a file that never existed, and a gate asking about "1 eyes:blocking criterion". A file you did not `ls` is not a file you wrote — the script reads the disk, so it cannot be told otherwise.
   ```bash
   eval "$(scripts/lv-exec.sh lv-manual-gate.sh <PLN-ID>)"
   ```
   - **Any criterion recorded FAIL, or a `STARTUP_RESULT=fail` or `LAYOUT_RESULT …=fail` line, whatever `GATE` says** → take the **findings** exit and route back to the builder. A FAIL is a result, not a question, and a person cannot un-fail an assertion a run made; scope is not reduced here. **The express lane does not change this.** (A reading that *disagrees* with a prior one is not a FAIL — step 3c leaves it at `—`, and it goes to `accept:manual` below.)
   - `GATE='false'` → **do not stop for a human.** A plan whose diff renders nothing to a human never stops for a human. But `GATE='false'` is a statement about *human eyes*, not about test results, and it does not turn an untested criterion into a PASS:
     - `LANE='express'` → a human declared this plan safe to ship unseen, and the lane check still passes on the plan as written (LVI-025). Instead of deferring the untested eyes criteria, move them to the plan's post-ship checklist — the script ticks each one, lists it under `## Post-ship checklist` for a human after it ships, logs the answer as `express`, and commits:
       ```bash
       scripts/lv-exec.sh lv-lane.sh answer <PLN-ID> manual-test
       ```
       Exit `0` → go to the all-pass exit. Exit `1` → the lane downgraded between the gate script and now (the plan changed): ask `lv-manual-gate.sh` again and follow its new answer. Exit `4` → a Chrome-Assisted criterion's only result is a headless `ERROR`, and nothing was moved: back to step 3c for it (LVI-043). Never tick an eyes criterion by hand to get the same effect — the completion guard reads a ticked box as *settled*, and only the lane's own record says why it was.
     - `PRELAUNCH='true'` → the project is pre-launch: human checks run against the end state, not plan by plan (a client's LVI-034). Do exactly what the express lane does — `scripts/lv-exec.sh lv-lane.sh answer <PLN-ID> manual-test` — which moves every open criterion, cosmetic included, to the post-ship checklist marked *pre-launch (end-state review)*, where `lv-end-state.sh` lists it for the human. Exit `0` → the all-pass exit. An answer of record that sent a criterion to `/lv-accept` is carried out this way too, not by opening `manual-test`: on a pre-launch project the end-state deferral wins, and the answer step notes in findings.md that "to /lv-accept" became "to the end-state checklist" (a client's LVI-017). A Chrome-Assisted criterion untested with a recorded reason goes the same way; one with no result is still yours to run first. One whose only reason is a headless `ERROR` does not go: the gate script says `GATE='true'` for it (`CHROME_ERRORED`), and the answer exits `4` naming it — re-run it per step 3c, and if it still errors it goes to `accept:manual` like any other `GATE='true'`.
     - An `(eyes:cosmetic)` criterion step 3 left at `—` → **leave it there**, unchecked, with the note on what was ambiguous. Cosmetic criteria never block completion (`blockOnCosmetic`, and the completion guard counts only `eyes:blocking`), `lv-defer-criterion.sh` refuses every `eyes:*` tag, and the gate has just said no human is needed — so it ships unseen, which is the documented trade. It counts as settled for the **Completion gate** below (a client's LVI-044).
     - Each remaining untested criterion → defer it with `lv-defer-criterion.sh`, giving `$GATE_REASON`, per [Deferring a criterion](reference/dispositions.md#deferring-a-criterion) — and mind the quoting rule above (WFI-194). A deferral is the form the completion guard can read; a free-text "untested" note in `test-progress.md` is not, and `lv-registry-update.sh` refuses `testing → complete` when an `eyes:blocking` criterion has no PASS, no deferral and no answered gate (client-d WFI-009).
     - Only then take the all-pass exit path (step 4). The **Completion gate** below governs that exit, and this bullet is not an exception to it.
   - `GATE='true'` → **move the plan to `accept:manual`, once, with everything that is left listed together.** Results first (committed above), then the transition, then the gate, then the claim — the [Order of exit](reference/exits.md#order-of-exit), unchanged:
     ```bash
     scripts/lv-exec.sh lv-registry-update.sh PLN-NNN testing accept \
       --commit "test(PLN-NNN-<slug>): accept:auto done on <sha> — N criteria need a human" \
       --add plans/PLN-NNN-<slug>/test-progress.md plans/PLN-NNN-<slug>/headless \
     && scripts/lv-exec.sh lv-gate-open.sh <PLN-ID> manual-test \
       "N criteria need human eyes on <sha>: <one-line list>" \
       --context plans/<plan-name>/plan.md --skill lv-test \
     && scripts/lv-exec.sh lv-unclaim.sh PLN-NNN-<slug>
     ```
     Tear the container down ([Container cleanup](#container-cleanup)) — `/lv-accept` brings its own up — and exit 0. The suite was collected before step 6, so nothing is left running; put its `SUITE_RESULT=` line in the gate question as a second sentence, so the human answering knows the automated half is settled. Attended, end with one line: `PLN-NNN is in accept:manual — run /lv-accept PLN-NNN`.

     **The row is what parks the plan, not the gate.** The dispatcher never sends a worker at `accept`, so a gate closed early can no longer put a tester into a container a human is using (WFI-070). The gate stands beside it because `/lv-attend`'s queue reads gates.

     **A refused transition is your unfinished work.** `lv-registry-update.sh` asks `lv-manual-gate.sh` itself and refuses `testing → accept` when the record is incomplete (`PROGRESS_INCOMPLETE`), when the express lane holds, or when no human is needed — `accept:manual` holds only what no machine can settle (LVI-040). Read its message, do what it names (usually: back to step 3c), and ask again. Never reach for `LV_ALLOW_ACCEPT=1`; it is a human's override. **Never open `manual-test` on a refused transition** — the `&&` above is why: a gate beside a `testing` row asks a human for work the record says is yours, and `/lv-accept` cannot enter a plan that is not in `accept`. Unattended, `lv-gate-open.sh` refuses it (exit 6). A client's PLN-061 tester did exactly that, after rewriting its rows from the pre-amendment criterion text and then restoring an older build's record over them (LVI-031). Two causes of that refusal are worth knowing by name: a row whose criterion text is not the `lv-manual-lint.sh --live` text, which matches nothing, and a `TREE` stamp or Build cell on another build (`PROGRESS_TREE_STALE`), which settles nothing on this one (LVI-029). Restoring an earlier record never fixes either.

     **The question states only what you verified.** Name a changed file only if `git diff --name-only <old-build> HEAD` in the worktree lists it; quote `$SURFACE_HIT` and `$GATE_REASON` as the script printed them; never describe what a build "changed" from a commit subject or a guess. A re-ask of a criterion that already has a PASS on an earlier build says which build that was and which surface path changed since: quote `$SURFACE_MOVED_FROM` and `$SURFACE_MOVED`, never `$SURFACE_HIT` — that one is the plan's whole diff against develop and can name a file identical on both builds (LVI-021). If `$SURFACE_MOVED` is empty, the script would have carried the PASS (`MANUAL_CARRIED`), so recheck before asking. A client's LVI-006 re-asked a print check claiming a CSS change the diff did not contain.

   The old rule — gate if any `#### Manual` criterion remains — stopped every plan, because every plan has some. The script keys on the surface the diff touches instead, which the planner does not control at classification time. Its answer is final either way.

| Where | Prompt | Mode | Unattended behavior |
|-|-|-|-|
| Entry | Plan selection menu | [AUTO] | Use the plan named in your instructions |
| Step 2 | Goal missing | **[GATE]** | `goal-missing` |
| Step 4 | A criterion 3c could not settle | [AUTO] | Auto-test it when it matches a recurring shape; otherwise leave it at `—` with the recorded reason, for `accept:manual` |
| Step 5b | Level 2 (`ESCALATE='true'`) | [AUTO] | One Agent subagent at `$ESCALATE_MODEL` with `$ESCALATE_BRIEF`; record `lv-test-escalate.sh collect`'s lines. Never ask whether to run it |
| Step 6 | A criterion recorded FAIL | [AUTO] | Write the finding and route to spec as normal — that is a state transition, not a question. An `(eyes:cosmetic)` failure files a bug and checks off instead |
| Step 3 | The app logs that it serves no data, or works only with an override, path fix or restart the start command does not do | [AUTO] | `STARTUP_RESULT=fail`, a product bug with `lv-bug-new.sh`, the findings exit. Never pass criteria on the workaround; `lv-issue.sh` only for a fault in `lv-docker-up.sh` itself (LVI-042) |
| Step 3c | `lv-headless-layout.sh` FAIL on a route the plan touches | [AUTO] | Record the `LAYOUT_RESULT …=fail` line with its offending elements and take the findings exit, one finding per element (LVI-044) |
| Step 5 | Deferring a criterion | [AUTO] | Defer `(external)` and `(soak)` criteria — that is mechanical. Never defer anything else; an `unbuilt` deferral is a human's call, in `/lv-accept` |
| Testing step 4 | `lv-suite-wait.sh` exits 3 (running, or `queued` for the suite slot) | [AUTO] | Call it again with the same handle. Never end the turn on a running or queued suite |
| Testing step 4 | `lv-suite-wait.sh --park` exits 4 (`SUITE_PARKED`, only with `LV_WORKER_SESSION` set) | [AUTO] | End the turn now, changing nothing; the daemon resumes this session with the verdict (LVI-073) |
| Testing step 4 | Suite verdict is `pass (reused …)` | [AUTO] | Record it as reused under step 3a's `TREE` stamp, totals from `SUITE_REUSED_FROM=`. Do not re-run it to "confirm" |
| Step 6 | Whether a human is needed (`testing → accept`) | [AUTO] | `lv-manual-gate.sh` decides, and `lv-registry-update.sh` checks it again. Do not second-guess it in either direction |
| Completion | "All criteria pass — proceed?" | [AUTO] | Proceed when every criterion is PASS on the current build |
| Exit | `git push` still failing transiently (`lv-retry.sh --tempfail` exit 75) | [AUTO] | No gate. Leave the plan in `testing`, unclaim, exit 0 — the next sweep retries (coordinator WFI-006) |
| Exit | `git push` refused (protected branch, non-fast-forward, permission) | **[GATE]** | `merge-failed` — question is the git error verbatim |
| Exit | `gh pr merge` failed | [AUTO] | Already routes to the builder on its own — follow that path, don't gate |

**Any `needs-input` you open carries `--recommend "<the answer you would act on>"`.** In a pre-launch project it is answered by that on the spot, and the next tester acts on it; unattended, `lv-gate-open.sh` refuses one without it (exit 8) — re-run the same call with the flag, or with `--floor "<why>"` when the answer spends money, touches a secret, destroys data or reaches real people (a client's LVI-046: PLN-113's tester asked without one and the plan sat parked until an operator happened by). Offer only answers this skill can carry out — see step 6's red post-merge rule (a client's LVI-045). When the answer is to hold the plan until another plan lands, also pass `--hold-until <that PLN-ID>`: it is written into Deps, and the plan is not dispatched to test again before that plan completes (a client's LVI-064).

**Never guess.** You have no eyes on the running app beyond what headless Playwright and the test suites report. If a criterion's outcome is not something you established from a test result, a headless run or screenshot you captured on this build, or a build log, it is **not** a PASS — leave it for `accept:manual`. Recording an unverified PASS is worse than recording nothing, because it ships. A test result you did not produce yourself, in this plan's stamped tree, is in the same category as a guess — and a FAIL copied out of the bug report that motivated the plan is the shape this actually took (WFI-132). Anything you are about to ask that isn't in the table above is a [GATE] with gate name `needs-input`. **Opening any gate ends the run:** unclaim and exit 0 in the same breath. Do not defer the criteria you just asked about and carry on to `complete` — a client's PLN-006 tester opened `needs-input` about the identity provider, did exactly that three minutes later, and left the question standing a day on a finished plan (LVI-008). **`manual-test` is no exception.** A client's PLN-003 tester opened `manual-test` on an `eyes:blocking` criterion, then 55 seconds later ruled that same criterion PASS itself — "verified on prior build; not affected" — overriding the gate script it had just obeyed, completed the plan, and had its closing `lv-gate-close.sh` refused for want of a `--basis`; the gate stood open on a finished plan (LVI-009). Its question also claimed the new build "adds RunPage route" when the diff touched only `NewSheet.tsx`. Unattended, `lv-registry-update.sh` now refuses `→ complete` while any gate is open, `manual-test` included. Since the accept split there is nothing to rule on here in the first place: a criterion only a person can settle is settled in `/lv-accept`, and the plan comes back to you with the record already written.

Everything else (creating the PR, writing findings, routing back to the builder) is a normal state transition and proceeds without asking.

The one exception: in [Auto-test mode](reference/auto-test.md#auto-test-mode), a sonnet subagent is authorized to write and commit **test code only** (never production code). The subagent is explicitly instructed on this boundary.

## Entry (simple)

**If on `develop`:**

Spawn a **haiku subagent** to fetch and format the worklist:

```
Agent(model: haiku, prompt: "Run `scripts/lv-exec.sh lv-list-testable.sh` in the current directory.
Output is tab-separated: <plan-name>\t<worktree>\t<branch>\t<goal>\t<priority>. If a 6th field exists starting with 'blocked:', it contains comma-separated blocking plan IDs.

If exit code 1: check stderr for 'CLAIMED:' lines. If any, return them verbatim prefixed with 'CLAIMED_PLANS:'. Otherwise return 'NO_PLANS'.

If exit code 0: format as a numbered markdown table, urgent first:
| # | Priority | Plan | Goal | Status |
|-|-|-|-|-|
For plans with a 'blocked:' field, show Status as '[blocked by PLN-NNN]'. Otherwise Status is '—'.

After the table add one line: Mark a plan urgent: \`u <number>\`

Then check stderr for 'CLAIMED:' lines. If any, append a separator line and list them:
```
────────────────────────────────────────
⏳ In progress (claimed by another terminal):
  PLN-NNN-slug (claimed Nm ago)
```

Final response: ONLY the formatted table, footer line, and any claimed-plans notice. No commentary.")
```

Display the subagent's output verbatim, then:

- If output is `NO_PLANS`: say "No plans ready for testing. Run /lv-tray to see pipeline state."
- If output starts with `CLAIMED_PLANS:`: show the claimed plans and stop — clearing another session's claim is a claim-steal, and that stays with a human (WFI-146). If the operator says those sessions are finished, run `scripts/lv-exec.sh lv-unclaim.sh <plan-name>` for each, then re-run the haiku subagent.
- If the user types `u <N>`: run `scripts/lv-exec.sh lv-set-priority.sh <plan-id> urgent`, then re-run the haiku subagent to re-display the updated menu.
- If the user types `u <N>` for an already-urgent plan: run `scripts/lv-exec.sh lv-set-priority.sh <plan-id> —` to clear it, then re-run the subagent.

**Do not wait for a pick (WFI-006).** Take the plan the invocation named, else the first row (urgent rows come first). Print one line saying which you took and proceed.

Then, for the chosen plan:
1. `eval "$(scripts/lv-exec.sh lv-plan-info.sh PLN-NNN)"` to get plan details
2. If `$PLAN_GOAL_MISSING` is `true`: under `LV_UNATTENDED=1` this is a **[GATE]** — open gate `goal-missing` and exit 0. Otherwise ask the user: "This plan has no goal summary. Please provide a one-line goal." Then write their answer as the first line under `## Goal` in `$PLAN_DIR/plan.md`, commit it scoped: `scripts/lv-exec.sh lv-commit.sh "spec(PLN-NNN-<slug>): add missing goal" --add plans/PLN-NNN-<slug>/plan.md` — a bare `git commit` takes the whole shared index (WFI-048/049). Re-run the eval to pick up the goal.
3. `scripts/lv-exec.sh lv-claim.sh PLN-NNN --state testing` — **exit 3 means the plan is not in `testing`**: if it is in `accept`, it is waiting on a human — say `run /lv-accept PLN-NNN` and stop. Ask **before** claiming whether `scripts/lv-exec.sh lv-list-gates.sh PLN-NNN` shows an open `manual-test` gate: that is the pre-split shape of `accept:manual` — say `run /lv-accept PLN-NNN` and stop; `/lv-accept` moves it across. **Exit 2 means a live session already holds it.** Stop, say who holds it, and offer another plan. Take it only if the user says the holder is finished or wedged: `lv-claim.sh PLN-NNN --steal` (WFI-146).
4. `cd feature-branches/<plan-name>/` — note the **absolute** path it prints; you need it on every later call
5. Continue to testing

**If on a feature branch:**
1. `eval "$(scripts/lv-exec.sh lv-plan-ref.sh)"` to get PLAN_ID, PLAN_DIR, PLAN_NAME
2. Read the plan from `$PLAN_DIR/plan.md`
3. Continue to testing

> **`$PLAN_*` are placeholders, not live shell variables.** Every Bash call is a
> fresh shell, so nothing the `eval` set survives to the next one. Read the
> values out of the eval's output and substitute them literally, or repeat the
> `eval` in the same call that uses them. An unset `$PLAN_NAME` passed to
> `lv-claim.sh` claims the empty string and prints a usage error that reads like
> a rejected plan name (WFI-107).

---

## Testing

**Anchor every call** (WFI-105): **do not assume you are still in the feature worktree** — begin each Bash command with an absolute `cd /abs/path/to/feature-branches/<plan-name> &&`. The working directory has been seen resetting to the develop root between two calls with no `cd`, and a false pass is the worst failure of this role ([reference/incidents.md](reference/incidents.md#the-working-directory-resets)).

**Assert it before anything observes the code — every time you re-enter, and after every compaction:**
```bash
scripts/lv-exec.sh lv-branch-check.sh feature/$PLAN_NAME
```
Exit 1 here means you are standing somewhere else — almost always the develop root, which a re-test lands in by default. Fix the directory, do not proceed.

**Every command that produces a result you will record must carry its own proof of tree.** Chain it in the same invocation, so `&&` stops before a single test runs in the wrong place:
```bash
cd /abs/path/to/feature-branches/PLN-NNN-<slug> \
  && ../../scripts/lv-exec.sh lv-test-tree.sh PLN-NNN-<slug> \
  && ../../scripts/lv-exec.sh lv-suite-run.sh --label test-PLN-NNN --only-e2e --e2e-scope-from ../../plans/PLN-NNN-<slug>/plan.md --reuse
```
It prints a `TREE … @ feature/… <sha> (<time>)` stamp. **Record that stamp in `test-progress.md` immediately above the totals it belongs to — copied verbatim from the tool output, character for character.** Never compose the line yourself and never write a `$(…)` into a document: client-a's PLN-153 carries `TREE … @ feature/PLN-153-projectname-path-guard $(git rev-parse HEAD) ($(date '+%b %d %H:%M'))` as literal text (WFI-183), which records neither the commit nor the time — the two facts the stamp exists to record. A stamp whose sha is unresolved is worth less than no stamp, because it looks like provenance. A test result is a measurement of one working tree and nothing in `dotnet test`'s output says which — an unattended tester recorded develop's 1120 tests against a plan whose tree holds 1123, and opened a gate saying the implementation "appears incomplete" while verify's own run of the same plan was 1123 passed / 0 failed (WFI-132). A totals line without a stamp above it is not a result; re-run it.

**Never transcribe a figure you did not just produce.** Totals, failure counts, durations and failing test names that appear in a bug report, an earlier log, `test-progress.md`, or the plan are records of a *different* run, usually the pre-fix one that motivated the work. The only admissible source for a result is a command you executed in this session, in the stamped tree, and read the output of.

**A compaction is a re-entry** — re-assert the branch after one. What a check run from the develop root looks like, and why this is an assertion and not a reminder: [reference/incidents.md](reference/incidents.md#the-working-directory-resets).

1. **Read the plan** — from develop worktree: `../../plans/PLN-NNN-<slug>/plan.md`
   - Read Goal and Verification Checklist sections
   - Read its live directives: `../../scripts/lv-exec.sh lv-direct.sh list PLN-NNN`. A `constraint` directive is binding — a build that contradicts it fails the criterion it touches, whatever the criterion's own wording says, and the finding quotes the directive (`D-n`).
   - **Only present `### Human Test Criteria` items** (combine `#### Chrome-Assisted` and `#### Manual` into a single flat list) — Build & Tests and Code Quality were already handled by the verify agent. **Get that list from `../../scripts/lv-exec.sh lv-manual-lint.sh PLN-NNN --live`, not by assembling it yourself:** its first column is the number to show, to write in test-progress.md's `#` column, and the one an amendment's `replace Chrome-Assisted N` / `Manual N` resolves against. A list built by hand put an amendment's replacement in the replaced criterion's slot, and the next amendment's numbers retired the wrong criterion (a client's LVI-013).
   - **Amendments change that list.** A `#### Human Test Criteria (A-N)` block's `##### Chrome-Assisted` / `##### Manual` criteria are live and are tested like the originals; the originals its heading or `**Supersedes:**` line retires are not tested and get no row. `lv-manual-gate.sh` counts the same live set (LVI-027).
   - **Nothing reaches a human before step 3c has tried it.** Once the container is up, [step 3c](#testing) runs every Chrome-Assisted criterion and every `#### Manual` eyes or untagged criterion through headless Playwright, attended or not (LVI-002). `/lv-accept` walks only what it left: an ambiguous screenshot, a disagreement with a prior reading, an eyes judgment, or something Playwright cannot be — real third-party OAuth, a physical device, an installed browser extension, the user's own logged-in profile, or no headless browser installable on this machine at all.
2. **Check for prior test progress** — look for `../../plans/PLN-NNN-<slug>/test-progress.md`. If it exists, read it to get per-criterion results and build identifiers. Look also for `../../plans/PLN-NNN-<slug>/headless/c<N>.json`: the checks an earlier run saved (a client's LVI-061). After the app is up (step 3), a rerun — after a fix cycle, or on a build that moved — **replays them first**, before writing any check of its own:
   ```bash
   ../../scripts/lv-exec.sh lv-headless-replay.sh PLN-NNN
   ```
   Each `REPLAY c<N> <verdict line>` is that criterion's result on this build, recorded like any other run (a screenshot replays as `CAPTURED`: Read it, then `lv-headless-run.sh PLN-NNN <N> --judge PASS|FAIL`). Write a new check only for a criterion with no saved file, or whose replay still prints `ERROR`.

   **A replay that fails because the data has moved on is not a finding, and not a question.** Checks change the dev database, so their starting state is gone the second time. Reset it the way `test_account_note` says (or take a fresh account, `lv-fresh-account.sh`), replay again, and only then write the check anew. An `ERROR` naming `LV_TEST_PASSWORD` wants that variable exported from the same recipe: passwords are never saved with a check. Ask a person only when the note gives no way to reset (a client's LVI-075).
2b. **Bring a branch older than the test recipe up to it — before the container is built.** The sign-in recipe (`test_account_note`, `test_account_command`, `test_signin_url`) is read from develop's `levain.yml`, but it runs against *this branch's* build. A branch cut before the recipe changed can lack the very route the recipe calls: a client's LVI-020 tester followed develop's note to `GET /dev/round` on a branch cut before the plan that added it, got a 404, and could not reach the step under test. The operator's answer of record is to merge develop into such a branch first, so the recipe and the route arrive together:
   ```bash
   ../../scripts/lv-exec.sh lv-merge-develop.sh --if-recipe-stale
   ```
   It merges only when one of those three keys differs between the branch and develop, and otherwise prints `Test recipe current` and touches nothing.

   | Exit | Behavior |
   |-|-|
   | `0` | [AUTO] Carry on to step 3. A merge it made is part of the build you test: the `TREE` stamp step 3 records already names the merged HEAD, so nothing else to note. |
   | `1` | [AUTO] Non-plan conflicts. Do not resolve them here — that is code, and code is the builder's. `git merge --abort`, write a `**Behavior**` finding to `../../plans/PLN-NNN-<slug>/findings.md` naming the conflicted files and "branch predates develop's test recipe (LVI-020)", then route back: `../../scripts/lv-exec.sh lv-registry-update.sh PLN-NNN testing active --commit "test(PLN-NNN-<slug>): stale against develop's test recipe — merge conflict, back to builder" --add plans/PLN-NNN-<slug>/findings.md`, unclaim, exit 0. |

   Do not instead read the recipe from the branch's own older `levain.yml`, and do not leave a missing dev route to the client as a product bug — the operator ruled both out (LVI-020).

3. **Deploy to local container and capture build identifier** (single bash call — already inside feature branch):
   ```bash
   eval "$(../../scripts/lv-exec.sh lv-docker-up.sh)" && BUILD=$(git log -1 --format='%ad (%h)' --date=format:'%b %d %H:%M')
   ```
   This sets FEATURE_PORT, COMPOSE_PROJECT_NAME, TEST_ACCOUNT, and BUILD.

   **A project with no `docker/docker-compose.yml` is not a Docker failure.** `lv-docker-up.sh` then runs the project's own `local_deploy_command` (else `local_start_command`) from `levain.yml` natively on `$FEATURE_PORT`, and sets `APP_LOG`; `lv-docker-down.sh` stops it the same way. Its exit 3 means the project declared no usable start command, and exit 1 prints the app's own log. Either is a `needs-input` question about **that command** — quote it and the log tail — never a remedy of "set up Docker" for a project that does not use it (a client's LVI-002).
   Also read `guest_entry_path` from `levain.yml` (root of repo). If set, store it as `GUEST_ENTRY_PATH`.

   **Startup sanity — before step 3a, and before any criterion.** `lv-docker-up.sh` starts the app exactly as the project starts it, asks it for `/` once, and scans its log: it prints every warning or error line, writes them to `$STARTUP_LOG`, and counts them in `$STARTUP_WARNINGS`. Record one line in `test-progress.md`, under the `TREE` stamp, before anything else:
   - `STARTUP_RESULT=pass` — `$STARTUP_WARNINGS` is 0.
   - `STARTUP_RESULT=warn — <n> line(s), judged benign: <why>` — every line is framework noise that changes nothing a user gets (a dev data-protection key, a missing optional dev certificate). Quote the lines under it, indented.
   - `STARTUP_RESULT=fail — <the line>` — any line saying the app runs without something its users need: data it serves none of (`serving no items`, `0 loaded`), a store or service it could not reach, a feature switched off. **This is a FAIL on the build**, whatever the criteria then do: take the findings exit, and file the product bug (below). `lv-registry-update.sh` refuses `testing → complete` while a `STARTUP_RESULT=fail` line stands.

   **The app is tested as the project starts it, never as you got it working.** If making it work needs anything other than `lv-docker-up.sh` running the configured command — an environment override (`Bank__Path=…`), a path fix, a manual restart with different settings, an edited config file — that is a defect in the build, not a test setup step: record `STARTUP_RESULT=fail — <what you had to change, and the log line that showed it>`, write it as a `**Behavior**` finding, and file it in **this project's** pipeline:
   ```bash
   eval "$(../../scripts/lv-exec.sh lv-bug-new.sh "<the app as started by local_start_command: what is broken>" \
     --severity High --source agent:lv-test \
     --description "<the start command, the log line, what a user sees, the workaround that made it work>" \
     --links "found testing PLN-NNN")"
   ```
   Then take the findings exit, naming `$BUG_ID` in the finding. Never pass criteria on the workaround, and never file this with `lv-issue.sh` alone: a harness issue is read by the library, not by this project's planner. `lv-issue.sh` is for a fault in `lv-docker-up.sh` itself — it ran something other than the configured command, or mishandled its output. A client's tester restarted with `Bank__Path` pointed at `bin/`, passed every criterion on that, completed the plan, and filed the defect twice as a harness issue; the operator then started the app with the documented command and got no questions at all (the coordinator's LVI-042).

   **Sign-in, a container that will not build, and real devices — read [reference/environment.md](reference/environment.md) now, before any criterion.** It holds the rules for `$TEST_ACCOUNT` (display it verbatim; open the app for the human attended, one account, never a list; never conclude it is empty without checking `levain.yml`), a container that will not build (a fact about the code or about the machine — never a criterion result, never a Docker remedy for a project with no compose file), and `--tunnel` for a criterion that needs a real phone or tablet (WFI-021, WFI-113, LVI-002, LVI-042).

3a. **Start the suite section — detached, so nothing waits on it.** Once the app is up, and before step 3c drives a single criterion, in one call:
   ```bash
   cd /abs/path/to/feature-branches/PLN-NNN-<slug> \
     && ../../scripts/lv-exec.sh lv-test-tree.sh PLN-NNN-<slug> \
     && ../../scripts/lv-exec.sh lv-suite-run.sh --label test-PLN-NNN --only-e2e --e2e-scope-from ../../plans/PLN-NNN-<slug>/plan.md --reuse --detach
   ```
   **Note the `TREE` line and the `SUITE_HANDLE=` it prints** — Testing step 4 collects the verdict with that handle, and nothing else will.

   It runs only what verify did not. The script appends `test_only_e2e` and the plan's E2E scope to `test_command`; with both empty that is the **full suite**, the same command `lv-verify` ran, and `--reuse` hands back verify's verdict at once instead of running it again — when the tree, the command, the toolchain and the runner (`lv-suite-run.sh` itself, not the Levain version — LVI-059) all match and both trees were clean (LVI-035). Any change since verify, or a non-empty scope, runs for real, in a process that outlives this call. Where `test_only_e2e` matches no test and the plan names no scope (a project with no E2E-named tests), the script runs the full suite instead, and says so in the log. A run that executes no test is never a pass: a scope the plan named that matches nothing comes back `fail (no tests ran …)`. **When it prints `testMode: relaxed`**, the plan names no E2E scope and the script ran the plan's test scope (usually verify's receipt) or, with nothing in scope, only the build; that is the whole suite section, so record what `SUITE_CMD=` says and never start a full suite beside it (LVI-074). The suite needs the app up for its E2E tests, which is why this follows step 3 and not entry.

   **Do not wait for it here, and do not run it any other way.** This step used to run in the foreground after step 3c: a client's attended session was held through a whole unfiltered suite that verify had already run on the same tree, then through a second one at the exit's post-merge check, and the human waited through all of it (LVI-034). Go straight on to step 3b.
3b. **Check for injectable test parameters** — scan `appsettings.json` (and `appsettings.Development.json` if present) for numeric fields whose names suggest probability, rate, chance, or frequency. If any are found, note them and surface them before the criteria list:
   ```
   💡 Injectable parameters detected — modify these in appsettings.json to force or suppress behaviors:
      - "BonusRoundProbability": 0.9  →  set to 1.0 to always trigger, 0.0 to never trigger
   After editing, restart the container: ../../scripts/lv-exec.sh lv-docker-up.sh
   ```
   When presenting or walking through individual criteria, if a criterion tests behavior that appears controlled by one of these parameters, remind the user which parameter to set and to what value before testing that criterion.
3c. **Auto-check every criterion with headless Playwright** — every `#### Chrome-Assisted` criterion, and every `#### Manual` criterion tagged `(eyes:blocking)`, `(eyes:cosmetic)` or untagged, that is not already `PASS`/`FAIL` on the current build in `test-progress.md`. `(external)`, `(soak)` and `(unbuilt)` are skipped: no run today can settle them. **When `lv-exec.sh lv-profile.sh --show` reports `cosmeticCheck: end-state` on a pre-launch project, `(eyes:cosmetic)` criteria are skipped too** — don't script them or screenshot them. Write each one's row in `test-progress.md` with Result `—` and the note exactly `SKIPPED (bulk review) — projectProfile.cosmeticCheck: end-state`, and they go to the post-ship checklist for the operator's bulk pass (a client's LVI-026). Never apply it to `(eyes:blocking)` or untagged criteria: a breaking change is always checked, and `lv-manual-gate.sh` gates on the skip note anywhere but a cosmetic criterion. This runs attended too, so `accept:manual` starts where automation stopped (LVI-002). There is no other automated browser — the Chrome-extension browser mode was retired (LVI-001). Three tools, pick by what the criterion needs.

   **Set up from the criterion's `[start: <token>]` before its first action** (a client's LVI-065): `anonymous` — no sign-in; `signed-in` — the recipe's `$TEST_ACCOUNT` sign-in steps first; `fresh-account` — `lv-fresh-account.sh c<N>-<build short sha>`, then its sign-in; `/<dev route>` — navigate there first (or start the check at it); `fixture:<name>` — what `levain.yml` `test_fixtures.<name>` says, its route or command, first. A criterion with no start token is an older plan's: read the state from its text, as before.

   **Every check for a criterion runs through `lv-headless-run.sh`, which saves it** (a client's LVI-061): put `PLN-NNN <N> [--account <id>] <eval|session|screenshot>` in front of the arguments the tool takes, and it runs `lv-headless-<runner>.sh` with them unchanged — same stdout, same exit — then writes `plans/PLN-NNN-<slug>/headless/c<N>.json` on develop (criterion, text, runner, the exact arguments, account, build, verdict, the verdict line). N is the criterion's number in `lv-manual-lint.sh PLN-NNN --live`, the `#` column; last run wins. A screenshot is saved as `CAPTURED`: after you Read it, `lv-headless-run.sh PLN-NNN <N> --judge PASS|FAIL --why "<what you saw>"`. Those files go in the same commit as `test-progress.md` (`--add plans/PLN-NNN-<slug>/headless`), and they are what `/lv-accept` and the next rerun replay instead of rewriting, and the evidence an `ERROR` row cites:
     ```bash
     ../../scripts/lv-exec.sh lv-headless-run.sh PLN-NNN 3 --account "$FRESH_ACCOUNT" eval "http://localhost:$FEATURE_PORT<route>" "<js-boolean-expression>" '<actions-json>'
     ```
   The examples below show each tool's own arguments; run them through `lv-headless-run.sh` the same way.

   **A `[security]` criterion from the catalogue runs on the `http` runner** (a client's LVI-078): its plan line carries a `<!-- check: lv-headless-http.sh … -->` comment — run those arguments through `lv-headless-run.sh PLN-NNN <N> http …`, filling any `{placeholder}` left in it (`{known_account}`, a session cookie for `{account_a_cookie}` from a second `lv-fresh-account.sh`) from this run. `lv-headless-http.sh` judges status, headers and body over curl and prints only header names, never a cookie value. A FAIL there is a security finding on this build, recorded like any other FAIL.

   - **Every tool, verb and example is in [reference/verbs.md](reference/verbs.md) — read it before you write a check.** Assertion criteria (`lv-headless-eval.sh` and its `actions-json` vocabulary: downloads, uploads, the clipboard, drags and touch, throttles and request counts, blocked and delayed requests, Back/Forward and mid-flow `evaluate`, a restart with a setting changed, passkeys, media emulation, JavaScript off), raw Playwright when no verb fits, visual criteria (`lv-headless-screenshot.sh`, both widths when none is named, `--viewport` for the fold), the layout audit (`lv-headless-layout.sh` on every route the plan touches, every run — a layout FAIL is a FAIL, LVI-044) and two-browser criteria (`lv-headless-session.sh`, WFI-028). **A missing verb is never a reason** (LVI-053): write the Playwright script. `lv-exec.sh` is not a prefix you can drop (WFI-019).
   - **Exit 0 or 1 from `lv-headless-eval.sh` or `lv-headless-session.sh` (`PASS`/`FAIL` on stdout), or a judged screenshot from `lv-headless-screenshot.sh`, is a real, high-confidence result — record it and move on. Do not gate on it and do not also route it through the manual criteria loop.** That holds for a `#### Manual` eyes criterion too: a screenshot you captured on this build and judged clearly is its result, and its Notes say so (`headless screenshot 390+1280: …`). Only a capture you cannot honestly judge either way stays at `—`, with what was ambiguous noted, for the human. A criterion this scriptable does not need a human, an extension, or even asking — the result goes straight into `test-progress.md` against the current `$BUILD`, same as any other recorded PASS/FAIL.
   - **A sign-in is not a reason a criterion cannot run headlessly when `$TEST_ACCOUNT` gives a recipe.** Put the recipe's `/login` steps at the front of the criterion's `<actions-json>` (or into an `lv-headless-session.sh` context) and run it. "OIDC sign-in cannot be completed headlessly in unattended mode" is not a result: a client's LVI-040 recorded exactly that for all 6 Chrome-Assisted criteria of a plan whose `test_account_note` spelled out the headless `/login` recipe, and a human was asked about work nobody tried. Only a recipe that was *run* and returned `ERROR` is a recorded reason — note the step that failed.
   - **A criterion that changes what an account holds gets an account of its own** (a client's LVI-063): finishing an evaluation, saving a draft, enrolling, spending a quota. Reused, the next criterion starts from that state and passes or fails for reasons the build did not cause. Before its run:
     ```bash
     eval "$(../../scripts/lv-exec.sh lv-fresh-account.sh c<N>-<build short sha>)"
     ```
     `$FRESH_ACCOUNT` is the sign-in identifier for the recipe's `/login` steps (`$FRESH_SIGNIN_URL` is `test_signin_url` filled in for it). With `FRESH_ACCOUNT_AVAILABLE='false'` the project set no `test_account_fresh_command`: use `$TEST_ACCOUNT`'s accounts, write `$FRESH_ACCOUNT_NOTE` once in `test-progress.md` under the `TREE` stamp, and carry on — never an error, never a reason. Exit 1 is a setup failure: the row's reason is `setup-failed`. A criterion that only reads needs none.
   - **An `ERROR` from an action sequence is your script's to fix before it is a reason.** Read the line, fix the actions — a missing `waitForURL` after a submit, a selector the page does not have — and run it again. Record the `ERROR` only when the corrected run still errors. A client's sign-in criterion recorded *"/signin form submit did not navigate headlessly (page stayed on /signin, email field cleared, no mail sent)"*; the same flow passed once the script waited for `/signin/sent` (the coordinator's LVI-043). **An ERROR is no result, under any lane.** `lv-manual-gate.sh` counts a criterion whose only note is an `ERROR` as `CHROME_ERRORED` and gates on it even while pre-launch, and `lv-lane.sh answer … manual-test` refuses (exit 4) to move one to the post-ship checklist: that criterion shipped as *"chrome-assisted, untested"* and nobody looked at it again. The one exception is the operator's: with `projectProfile.headlessError: end-state` on a pre-launch project, a criterion that still errors after your corrected run goes to the post-ship checklist marked *"headless ERROR — never ran"* and the gate says so. Fix and re-run it first either way.
   - **Only a script writes `ERROR`, and the row cites it.** The note is the line a run printed, never your own word for not having run it, and it names the saved check: `headless/c<N>.json: <the ERROR line>`. `lv-manual-gate.sh` holds every `ERROR` row stamped `levain: 16.70.0` or later to that: it needs a cited `headless/c<N>.json` whose verdict is `ERROR` on the build under test, or a `needs: oauth|device|extension|profile` or `eyes:` tag. Anything else — prose, a script name typed by hand, a check saved on another build — is a criterion nobody showed was tried (`CHROME_EXCUSED`): the gate says which row lacks evidence, `PROGRESS_INCOMPLETE='true'`, and `lv-registry-update.sh` refuses `testing → accept` (clients' LVI-053, LVI-056, LVI-087). Older and unstamped rows are reported only, in `$EVIDENCE_NOTE`.
   - **Exit 2 (`ERROR` on stdout, any of the three scripts) is "a recorded reason it could not run", never a FAIL.** Leave the criterion at `—` with that `ERROR` line noted in session memory (it surfaces in test-progress.md's Notes on exit, verbatim: `lv-manual-gate.sh` reads a note with no `ERROR`, no disagreement and no `needs: oauth|device|extension|profile|data` as a criterion nobody ran) and let it fall through to the criteria loop / gate below like any other untested Chrome-Assisted criterion. A missing headless browser on this machine (no network on first use), a selector that never appears, or a criterion that genuinely needs real third-party OAuth, a physical device, a browser extension, or the user's own logged-in profile are the ordinary cases of this — not defects to work around, and the point at which a human is the right next step, not this step retried differently.
   - **A headless PASS or FAIL that contradicts a result already recorded for this same assertion on a prior build — attended human testing included — is low-confidence, whatever the headless run says.** Do not overwrite the existing record with the automated verdict in either direction. Instead: leave the criterion at `—`, note both readings ("headless: FAIL (scrollWidth 464 > innerWidth 390), prior human PASS on build <sha>"), and let it reach the gate as a named disagreement — the gate question should say what conflicts, not just that a criterion is untested. client-f's PLN-004 criterion 6 is the worked example: a real-device human PASS and a 390px-CSS-viewport headless FAIL on the same "no horizontal scroll" assertion disagreed, and the disagreement — not either individual reading — is what needed a human's eyes (WFI-008). A criterion with no prior recorded result has nothing to disagree with, so an unambiguous headless PASS/FAIL there is not low-confidence merely for being the first result.
3d. **Accessibility of the pages the criteria visited** (a client's LVI-084). Once, after step 3c, with every distinct page your headless runs visited for this plan's criteria: everything after the host in each URL, **query string included**, e.g. `/signup` or `/reset?email=a%40example.test` (none visited — skip this step). Cut to the bare path, two pages that need their `returnUrl` answered an empty 404, and a finished plan went back to its builder for the blank page's missing title (a client's LVI-083):
   ```bash
   ../../scripts/lv-exec.sh lv-a11y-check.sh PLN-NNN "http://localhost:$FEATURE_PORT" --sign-in '<sign-in actions-json>' /signup /account   # A11Y=pass | fail | baseline-written | disabled | error
   ```
   `--sign-in` takes the same JSON array of `/login` steps your signed-in criteria began with, starting with the `goto` of the sign-in page; leave it out when no criterion signed in. A page that gives no result signed out is checked again after those steps. Without it every page of a signed-in app is an error (a client's LVI-081).

   It runs axe-core (WCAG 2.1 A and AA) on each path at every `accessibility.viewports` size and compares with `.levain/a11y-baseline.json`. **No manual criterion and no gate — never ask a person about it.**
   - `A11Y=pass`, `baseline-written` (first run: report only), `disabled` — quote the line in the report and carry on. A report-only line (violations below `failOn`, or in the shared layout and already in the baseline on another page, LVI-090) is quoted, nothing more.
   - **`A11y not checked: …` names each page that gave no result, and why.** The page answered an error, was not HTML, or sent the browser to sign in. If the address or the missing `--sign-in` was yours, correct it and run this step once more with only those pages; otherwise quote the line. It is never a finding.
   - `A11Y=error` (exit 2) — no page could be checked; the same applies, then carry on.
   - `A11Y=fail` (exit 1) — it has appended `- [ ] **A11y**: <path> <rule> (<impact>) <target> ← PLAN-SCOPED` lines to findings.md. After the suite is joined (step 4), route the plan back to the builder — this is the one acceptance finding that goes **`testing → active`**, not to draft, by the operator's decision for LVI-084: `../../scripts/lv-exec.sh lv-registry-update.sh PLN-NNN testing active --commit "test(PLN-NNN-<slug>): accessibility violations — back to builder" --add plans/PLN-NNN-<slug>/findings.md`, unclaim, exit 0.
4. **Join the suite section — but not here.** Step 3a started it, detached; this step collects it, and *when* is the point of the split (LVI-034). Step 3c's headless runs overlap the suite instead of following it:

   In both modes: after step 3c and the [order of work](#unattended-mode)'s step-5 dispositions, **before** its step 6 asks `lv-manual-gate.sh` anything. Moving the plan to `accept` ends the run, and a run may not end with its suite still going — so the suite is collected first and the gate question can quote its verdict.

   ```bash
   ../../scripts/lv-exec.sh lv-suite-wait.sh <SUITE_HANDLE>    # 0 pass, 1 fail, 3 still running
   ```
   On `3`, call it again with the same handle, as many times as it takes — each call is a foreground command under the cap and keeps the session alive. **`3` is neither a pass nor a failure.** No `run_in_background`, no scheduled wake-up, no "I'll check back": the loop is the only wait that exists, and ending the turn is abandoning the run (WFI-114, WFI-255, WFI-266).

   **Spawned by the daemon? Park instead of looping** (a client's LVI-073). When `LV_WORKER_SESSION` is set in your environment, call `lv-suite-wait.sh <SUITE_HANDLE> --park` instead. Exit 0/1 is the verdict, as above. Exit **4** prints `SUITE_PARKED <handle>`: the daemon now owns the wait — end your turn at once and exit cleanly, changing nothing (no state transition, no gate, no findings, no report). It resumes this same session with `Suite <handle> finished: SUITE_RESULT=…`; then call `lv-suite-wait.sh <SUITE_HANDLE>` once to read the full verdict and carry on from this step. That is the one sanctioned end of turn with a suite running. Without `LV_WORKER_SESSION` (attended, or a drive-one run) `--park` changes nothing and the loop above is the wait.

   **Every exit joins it first, and what the suite printed is read before it is believed — read [reference/environment.md](reference/environment.md#the-suite-join) now.** It holds the one exception (an attended early abort), how to record `SUITE_CMD=`/`SUITE_RESULT=`, never typing step 3a's scope flags yourself, checking the count and not just the exit code, and telling a runner that could not run from a suite that failed: an infrastructure error is **never** a finding and **never** a state transition.
5. **Finish the automated half — the same in both modes.** Run the [order of work](#unattended-mode)'s steps 4–6, level 2 (step 5b) included: auto-test what matches a recurring shape, dispose of `(external)` / `(soak)`, collect the suite, commit `test-progress.md`, and let `lv-manual-gate.sh` decide. Its answer leaves three ways out, and none of them is a question to a person about a criterion:

   | What the record says | Exit |
   |-|-|
   | Any criterion FAIL | [If findings](reference/exits.md#if-findings-failures) |
   | `GATE='false'`, every criterion PASS on this build, settled by a tick, or an unsettled `(eyes:cosmetic)` | [If all pass](reference/exits.md#if-all-pass) |
   | `GATE='true'` | `testing → accept`, gate, unclaim — the human half is `/lv-accept`'s |

   **A plan that comes back from `/lv-accept`** arrives in `testing` with the human's verdicts committed in `test-progress.md` against this build (Notes `human (/lv-accept)`). Step 3c skips what is already PASS on the current build, so those rows are not re-run and not overwritten, and the gate script counts them: the normal outcome is `GATE='false'` and the ship exit. If it says `true` again, something moved — a `release` merge touched a rendering surface (`SURFACE_MOVED`), or a row was paraphrased — and the plan goes back to `accept` with the question naming it.

### Auto-test mode

For a criterion step 3c could not settle that matches a recurring auto-testable shape in `plans/auto-test-log.md` (order of work step 4), and in `/lv-accept`: the procedure, the subagent's test-code-only boundary, the log format and its Realized/Candidates sections are in [reference/auto-test.md](reference/auto-test.md). **Read it before you spawn the subagent**; it is unchanged by level 2 (step 5b).

### Completion gate

**The skill only proceeds to the "all pass" exit path when every criterion shows PASS with the current build identifier, or is settled by a tick (deferred, cosmetic-filed, or scoped out by a human in `/lv-accept`).** The one exception: under `GATE='false'`, an `(eyes:cosmetic)` criterion no run could settle stays at `—` and does not hold the exit (step 6). This is the single rule that drives the system. An earlier build's PASS counts only where `lv-manual-gate.sh` carried it (`MANUAL_CARRIED`, listed in `MANUAL_CARRIED_LIST`): since that build, nothing touched a file this plan's own commits changed, so a develop merge of other work re-walks nothing (a client's LVI-060). Record those rows as carried ([Saving test progress](reference/progress.md#saving-test-progress)); anything else is re-run by step 3c or, failing that, goes to `accept:manual`.

### Completion confirmation

**Join the suite first** ([Testing step 4](#testing)) if you have not — the confirmation quotes its verdict.

**[AUTO] in both modes** — when the [Completion gate](#completion-gate) holds, proceed straight to the exit path. There is no prompt: a person's notes, a related bug, or a design concern belong to `/lv-accept`, where the human is looking at the build. A plan that needed no human was never going to have one here either.

### Saving test progress

`test-progress.md` is written twice — at step 6, **committed before** `lv-manual-gate.sh` is asked anything, and again at exit. Its format and every rule for it are in [reference/progress.md](reference/progress.md): **read it before you write the file.** In short: the `TREE` stamp pasted from `lv-test-tree.sh`; one row per criterion, its text copied from plan.md; every `—` row's Notes start `reason: <category>` (LVI-058) and every row ends `levain: <version>` (LVI-087); an `ERROR` row cites `headless/c<N>.json` (LVI-061); start from the file that is there and never write `—` over a result you did not retest (WFI-070); delete it on complete.

### Scope reduction, deferring, and Manual dispositions

Deferring `(external)`/`(soak)` (step 5), closing a deferred criterion out, scope reduction and every `#### Manual` disposition (a cosmetic failure files a bug and ticks the box; a human's scope-out) are in [reference/dispositions.md](reference/dispositions.md). **Read the section before you use it.** Never put criterion text in double quotes (WFI-194); only `lv-defer-criterion.sh` writes a deferral, and it refuses every `eyes:*` tag.

## Exit (complex)

**Read [reference/exits.md](reference/exits.md) before you take any exit.** It holds the all-pass exit (move out of `testing`, close linked bugs, PR, merge, the post-merge check, complete), the findings exit (write findings, route to `draft` for an opus review, or file a cosmetic bug), and the [order of exit](reference/exits.md#order-of-exit) every path follows: **the state transition is committed before the gate is closed, and the claim is released last**; then push develop. Never open `manual-test` on a refused transition, and never `git add -A`.

## Container cleanup

Always destroy the container before leaving the worktree — on pass, fail, or early abort. From the worktree:
```bash
../../scripts/lv-exec.sh lv-docker-down.sh $PLAN_NAME
```
If you hit an error and need to stop early, **destroy the container first** before routing back or displaying the error.

**Attended, close the windows you opened with it.** If this session opened the app with `lv-open-url.sh`, run `../../scripts/lv-exec.sh lv-open-url.sh --close-all` right after the teardown, on every exit. Each `open -na` started a browser that nothing else ever closes, and a client found three of them still running hours after testing ended (a client's LVI-059). It closes only this project's test profiles, never the human's own browser.

**Unless it is not yours.** One exception, and it is the whole reason the claim check in [Unattended mode](#unattended-mode) step 0 exists: a container belongs to the session that started it. If you stood down because another session holds the claim, leave everything running — that app on `localhost:$FEATURE_PORT` is what a human is looking at.

## Bug reference model

**Pre-existing bugs** (in plan Goal): accept BUG-NNN as truth — don't look it up.
**New bugs during testing**: write as findings immediately, file formally with `/lv-bug` after testing.

## Rules

- **Do NOT** use `git add -A` or `git add .` — only stage specific files by name
- **Do NOT** edit source code — only read the plan and write findings
- **Do NOT** ask anyone to judge a criterion — that is `/lv-accept`'s, and it only exists for a plan you moved to `accept`
- **Do NOT** break testing context — write findings immediately, never tell the user to switch branches mid-test
- Severity for acceptance findings is either `Behavior` (code fix) or `ESCALATED` (design) — never Critical. Both route to lv-spec (draft) for Opus review.
- Only one testing worktree at a time

## When the workflow misbehaves

If the harness does something its own documentation does not describe — a `lv-*` script erroring unexpectedly, an instruction here referencing something that does not exist, the registry contradicting the worktree — record it, then carry on:

```bash
scripts/lv-exec.sh lv-issue.sh --source lv-test \
  --expected "<what should have happened>" \
  --actual   "<what happened, verbatim>" \
  --context  "<plan id, branch, state>"
```

These are swept into the Levain library and fixed upstream, so one report fixes it for every project. **Not** for application build/test failures, plan findings, or an app that misbehaves when started with the project's own start command — those are normal work, not harness faults, and the last is a FAIL plus `lv-bug-new.sh` (step 3, LVI-042). Filing never justifies abandoning the run; work around it if you can and say so in `--notes`.

## Usage

```text
/lv-test                   pick a plan in testing (accept:auto) and run its automated acceptance
/lv-test <PLN-ID>          that plan: the suite (detached, or reused from verify's run on the
                           same tree) and headless Playwright on every criterion it can; ships
                           it when nothing is left, else moves it to accept:manual for /lv-accept
```
