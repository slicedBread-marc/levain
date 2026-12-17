# Proposal: acceptance that tries before it hands off

**Status:** proposed 2026-12-17. Nothing built. A trial runs meanwhile: the client's daemon tester
moved from haiku to sonnet (`orchestrator.models.test: sonnet`) for a week, to compare handoff
rates against the 30 days below.
**Decided so far:** the operator wants a smarter model to close the gaps the first pass leaves.
That should happen before a human is involved, with every model tier configurable (opus
included) for attended and daemon runs alike.
**Release level:** minor for slices 1 and 2. Slice 3 changes `lv-spec`'s criterion contract and
`lv-manual-lint.sh`, so it may be major.

## Why

A client's plan (PLN-237, chapter rounds keep their answers) shows the whole problem:

1. `lv-test` on haiku (2026-12-15, `8cc8b830`) settled 5 of 8 criteria and handed 3 to a human,
   with these reasons: "no history-back verb", "no verb changes localStorage" and, for #8, "not
   reached". It admitted the setup was wrong, because it probed signed out.
2. The plan waited **37 hours** in `accept`.
3. `/lv-accept` on sonnet (2026-12-17, `66bea167`) scripted all three in Playwright in about 2
   minutes, and all three passed. Nobody was walked through anything.

Neither tester's reasoning was the fault. The harness sent work to the human that a model it
already runs could do, and it let the weaker reading stand as the reason.

### The evidence, that client, last 30 days

| Measure | Value |
|-|-|
| Plans handed `testing → accept` | 45. They waited a median 1.3 h, p75 4.3 h, ~357 h in total |
| Unsettled-row notes in `test-progress.md` history | 383. About 98 "could not reach state", 72 eyes/ambiguous, 40 "no verb", 25 external (grep-based, so the categories overlap) |
| Human `/lv-accept` PASS rows | 52. At least 20 name a prior headless failure, and at least 10 are states a human reached that `lv-test` said it could not |
| Full-suite reruns on an unchanged tree | PLN-237: 5. One 13-min rerun happened only because `SUITE_LEVAIN` changed 16.51.3 → 16.55.2, with tree `2b5251e` identical |
| False FAILs this month | 1 (PLN-212, `59e85015`). It bounced back from draft in ~2 min |

### What the code shows (verified 2026-12-17 against 16.55.2)

- **The handoff guard matches phrases, not evidence.** `lv-manual-gate.sh` `untried()` rejects a
  note containing the literal phrase `no verb`. The PLN-237 notes "no history-back verb", "no
  headless verb edits…" and "not reached headlessly" all pass the guard as legitimate ERRORs.
- **The existing sonnet escalation never fires in this client.** Auto-test mode (`lv-test`
  SKILL.md, *Auto-test mode*, `autoTestGrowth.agentModel: sonnet`) runs only for a criterion that
  matches a recurring shape in `plans/auto-test-log.md`. That client has no such file, so it has
  never run, and it cannot run to create one. The two steps wait on each other.
- **`lv-accept` step 6 already does what level 2 should do**, which is to rerun every ERROR with
  Playwright, but only once a human has opened it. Its "Why you: `$GATE_REASON`" is computed
  *before* those reruns, so the human is shown the first pass's stale reasons. This is the
  likeliest source of the "invalid data, missing context" the operator reports from walkthroughs.
- **The headless verb set has no `goBack` / `goForward`, and no mid-flow `evaluate`.**
  `lv-headless-common.sh` uses `page.evaluate` only inside clipboard verbs. Those two gaps are
  exactly PLN-237 #1 and #6. Verbs have been added one incident at a time (LVI-014, 016, 021, 029,
  045, 046, 053, 054, 058).
- **The model is fixed in each skill file, so attended runs ignore the configured tiers.** Every
  skill's `model:` is static. `lv-spec` and `lv-implement` are `model: haiku`, while the daemon
  runs them on opus and sonnet (`lv-spawn.sh` `default_model`, `orchestrator.models.*`). An
  attended `/lv-spec` or `/lv-implement` therefore runs on haiku. This is inferred from the
  skill files; no session was checked for it. `install.sh` copies skills verbatim, so
  `levain.yml` cannot reach the `model:` line today.
- **`lv-test/SKILL.md` is 1,282 lines (~138 KB, ~35k tokens).** It cites 41 LVIs and 55 WFIs and
  had 19 commits this month. Haiku broke a rule it states plainly ("A missing verb is never a
  reason"). That the length is the cause is an inference, not proven.

## Shape

Three slices, in order. Each one stands alone.

### Slice 1: cheap fixes

1. **Generic headless verbs.** Add `goBack`, `goForward` and `{"type":"evaluate","js":…}` (a
   mid-flow page script, including storage reads and writes). One generic verb ends the
   incident-by-incident pattern for anything a page script can reach.
2. **No handoff without evidence.** Replace the phrase list in `untried()` with a positive
   requirement. An ERROR row must cite the saved script (slice 2) and the exit-2 line it printed,
   or one of the four things Playwright cannot do (`needs: oauth|device|extension|profile`), or an
   `eyes:` tag. Anything else is "did not try", and the plan stays in `testing`.
3. **Configurable models for attended runs too.** Add one key per role in `levain.yml` (extend
   `orchestrator.models` with `accept` and the role of every skill that has a daemon role).
   `install.sh` writes each skill's `model:` line from it, so attended and daemon runs read the
   same value and cannot drift apart. Opus is allowed for any role. Defaults stay as now, except
   that `lv-spec` and `lv-implement` render opus and sonnet, the tiers the daemon already uses.
   A config change applies at the next `deploy-all.sh`, and the docs must say so.
4. **Handoff reason categories.** Every criterion that reaches `accept` carries one of
   `unreached-state`, `needs-human` (eyes, device, oauth, extension, profile), `setup-failed` or
   `disputed-fail`. `lv-tray` or a small report counts them per project, so the next decision
   about tiers rests on data.

### Slice 2: level 2, run inside `lv-test`

1. **Run `lv-accept`'s step 6 inside `lv-test`, unattended, without the recurring-shape
   condition.** Before `lv-test` moves a plan to `accept`, it spawns one subagent at
   `testEscalate.model` (default sonnet, opus allowed) for the criteria still unsettled. It runs
   while the app, the provisioned accounts and the suite receipt are still live, before *Container
   cleanup*. This reuses the existing procedure instead of adding a third mechanism. The
   shape-gated auto-test mode either keeps its narrower job (writing permanent tests) or is
   folded into this.
2. **Hand down attempts, not notes.** The subagent receives each criterion's failed script and the
   lines it printed, not only the first pass's prose.
3. **Fresh accounts per criterion.** Sonnet hit this on PLN-237 ("the learner account finished
   its evaluation on my last run"). Reused account state can make a criterion pass or fail for
   reasons that have nothing to do with the build.
4. **Saved scripts.** Each headless check is written to
   `plans/PLN-NNN-<slug>/headless/<criterion>.json` (or the verb format's equivalent). `lv-accept`
   and reruns after a fix cycle replay these files instead of writing new ones. Slice 1's
   evidence rule points at them. **Containers are not kept alive across sessions.** Their
   ownership is tied to the claim (WFI-070), stray apps and browsers have bitten before
   (LVI-059), and the gap between `lv-test` and `lv-accept` is often hours or days.
5. **`lv-accept` works out each criterion's context again.** It computes "Why you" after its own
   reruns, from the criterion and the saved script's output, and never echoes the first pass's
   Notes as the reason.
6. **Nesting.** Claude Code subagents are understood not to spawn subagents (unconfirmed here).
   Every escalation is therefore launched from `lv-test`'s top level, never from inside the
   level-2 subagent.

### Slice 3: fix it at the source

1. **Each criterion names its start state.** `lv-spec` gives every Chrome-Assisted criterion a
   start state that names a dev route or fixture, and `lv-manual-lint.sh` checks for it (today it
   lints only `#### Manual` tags). "Could not reach state" is the largest bucket, and some
   failures cascade ("depends on row 1"). Two sign-in 429s in the client are a fixture problem
   too: its `test_account_note` is 1.2 KB with 3 dev routes.
2. **Split `lv-test/SKILL.md`.** Keep a core procedure of about 300 lines, and move the verb
   catalogue, incident history and exit-path detail to reference files that are read on demand.
3. **Saved scripts become regression tests.** For a project with no E2E tests
   (`test_only_e2e: ""`, as in that client), `lv-regress.sh` replays the saved pack on the release
   tip, so each one-off check keeps protecting the build.

### Smaller, independent

- **Suite reuse keyed on what the tests depend on.** Replace `SUITE_LEVAIN` (the library
  `VERSION`) in the reuse key with a hash of `lv-suite-run.sh` and the test inputs it controls.
  This saves about 13 min per plan after every library release.
- **Re-walk only what moved.** After a develop merge moves the build, re-walk only the criteria
  whose surface changed. `SURFACE_MOVED` already exists. PLN-062 was accepted 4 times
  (`9d38eda9`, `66139867`).

## Considered and set aside

| Idea | Why not now |
|-|-|
| A general level 3 (opus over sonnet) | After level 2, most of what remains needs a person whatever the model. Make `testEscalate.model` accept opus and let the slice-1 reason counts decide |
| An opus check on every FAIL before it routes back | Findings already route to `draft` for an opus spec review (`lv-test` SKILL.md, *If findings*). The one false FAIL this month cost about 2 min. Revisit if `disputed-fail` grows |
| Keeping containers alive between `lv-test` and `lv-accept` | See slice 2.4. The saved scripts carry over what is worth keeping |
| Making `lv-test` sonnet everywhere | It could be enough on its own. The client trial measures that, and slice 1.3 makes it a config choice instead of a library decision |

## Measure

Compare against the client's 30-day baseline above:
- handoff rate `testing → accept`
- median time in `accept`
- the share of human `/lv-accept` rows that a script could have settled
- full-suite reruns per plan on an unchanged tree

## Decisions (2026-12-17)

The operator settled slices 2 and 3 so they can be built without coming back. Each issue below
carries the full decision in its Notes; this is the index.

| Issue | Decided |
|-|-|
| LVI-061 | Saved headless scripts: `plans/PLN-NNN-<slug>/headless/c<N>.json` per criterion, last run wins; raw Playwright only as a `c<N>.mjs` sidecar with a `verb-gap:` note; `lv-headless-replay.sh` replays them, and lv-accept and fix-cycle reruns replay first |
| LVI-062 | Level 2 inside `lv-test`, after the headless pass and before the manual gate: one subagent for all unsettled criteria, `testEscalate: {enabled, model: sonnet, maxCriteria: 8, timeoutMinutes: 20}`, opus allowed; it writes only scripts and returns `SETTLED`/`LEFT` lines |
| LVI-063 | Optional `test_account_fresh_command` behind `lv-fresh-account.sh`; unset falls back to `test_account_note` and is never an error |
| LVI-064 | lv-accept shows the typed reason, the saved script's last verdict and build, and the account, never the tester's prose |
| LVI-065 | lv-spec writes `[start: <token>]` on every Chrome-Assisted criterion; missing or unknown starts fail lint for new plans, warn for older ones |
| LVI-066 | Opt-in `regression.headlessReplay` replays PASS scripts on the release tip; report only, never blocks the gate |
| LVI-067 | `lv-test` SKILL.md is cut to a core of about 400 lines, with `reference/` files for verbs, exits and incidents; no behaviour change |

Still open: LVI-056 (whether the ERROR evidence rule ships before slice 2, and which citation
counts). The sweep left it for the operator because it sends back plans whose existing ERROR
notes cite no script.
