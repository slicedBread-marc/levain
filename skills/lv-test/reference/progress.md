# lv-test reference — test-progress.md

Read from [../SKILL.md](../SKILL.md) order of work step 6 and every exit, before writing the file. `/lv-accept` writes it to the same rules.

### Saving test progress

Test progress is written **twice**: once at step 6 before the gate script is asked anything, and again at exit with whatever changed after it. In between, the LLM holds in-memory state. `/lv-accept` writes the same file to the same rules — the human's rows carry Notes `human (/lv-accept)`.

The step 6 write is not bookkeeping. `lv-manual-gate.sh` decides whether to stop for a human by reading this file and subtracting every criterion it finds recorded PASS against the build standing in the worktree — that subtraction is the only thing that tells it a Manual criterion has been judged, because a passed criterion's checkbox in `plan.md` stays empty (WFI-013). A gate asked before the file is written is asked about a session whose work it cannot see.

**Format** — `../../plans/PLN-NNN-<slug>/test-progress.md`:
```markdown
## Test Progress — PLN-NNN-slug

TREE feature-branches/PLN-NNN-slug @ feature/PLN-NNN-slug a1b2c3d (2026-08-17T15:14:51Z)

STARTUP_RESULT=pass
LAYOUT_RESULT /round=pass — PASS layout 390x844 1280x800: no overflow, targets >= 24px, radios and checkboxes on their label's line, no text overflow

| # | Criterion | Build | Result | Notes |
|-|-|-|-|-|
| 1 | criterion one text | Apr 07 09:15 (a1b2c3d) | PASS | |
| 2 | criterion two text | Apr 07 09:15 (a1b2c3d) | PASS | auto: EXISTS Handoff_SetsCookieAndRedirects |
| 3 | criterion three text | Apr 08 14:32 (f4e5d6c) | FAIL | |
| 4 | criterion four text | — | — | reason: setup-failed — headless/c4.json: ERROR playwright chromium install failed (no network) · levain: 16.70.0 |
| 5 | criterion five text | — | — | reason: disputed-fail — headless FAIL (scrollWidth 464 > innerWidth 390) vs prior human PASS on build a1b2c3d — disagreement, needs eyes |
| 6 | criterion six text | Apr 08 14:32 (f4e5d6c) | PASS | headless screenshot: mobile 390px layout matches, no overlap |

Last failure: #3 on build Apr 08 14:32 (f4e5d6c)
```

- The `TREE` line is the one `lv-test-tree.sh` printed, pasted. If you are writing this file without one in your tool output, you have no provenance for the results below it — re-run the command in the plan's worktree and paste what it prints.
- One row per criterion, always present. Result: `PASS`, `FAIL`, `SKIP`, or `—` (untested).
- One `STARTUP_RESULT=pass|warn|fail` line from step 3's startup sanity, measured on this build; a `=fail` refuses completion.
- One `LAYOUT_RESULT <route>=pass|fail|error — <verdict line>` per route step 3c audited, measured on the build in the `TREE` stamp; replace them on every run, never carry one from another build. A `=fail` line refuses completion (step 3c).
- **An untested Chrome-Assisted row's Notes must be one of five things, or the gate counts the criterion as never run** (`CHROME_EXCUSED`, LVI-030/033): the `ERROR …` line a headless script printed, citing its saved `headless/c<N>.json`; a headless reading that disagrees with a prior one (row 5 — the gate looks for the word `disagreement`, or `headless PASS|FAIL` with `prior`); a headless run you could not judge, as `headless screenshot <widths>: ambiguous — <what>` (the gate looks for `ambiguous` with `headless` or `screenshot`); `needs: oauth|device|extension|profile — <why>` for the four things Playwright cannot be; or `needs: data — <what is missing, and why you cannot make it>` when the criterion needs records the dev environment does not hold and nothing in the plan, a seeder, the UI or the project's own docs lets you create them (a client's LVI-047: a labels page over an empty database). Data you could make by clicking through the app is not missing — make it. Before writing `needs: data`, read `$TEST_ACCOUNT` in full and grep the project's `docs/` for the state you need (`grep -ril 'dev-login\|seed\|fixture\|test account' docs/`): a documented dev sign-in that creates an account already in that state — a two-factor or enrolment outcome on a throwaway address — is a recipe, not missing data. A client's LVI-054 sent two criteria as `needs: data` whose state the project's `docs/dev-login.md` created in one sign-in. "Needs browser mode", "requires user interaction" or "needs eyes" describe a criterion you did not try — hover, Tab order, iframes, shadow DOM, file downloads, file uploads, the clipboard, a network throttle, a blocked or delayed request, a restart with a setting changed and a request count are all scriptable, and a `needs:` note naming a download, an upload or the clipboard is counted as an excuse (LVI-036).
- **Every row you leave at `—` starts its Notes with `reason: <category>`**, one of four, so the operator can count why plans reach a person (a client's LVI-058; `lv-handoff-report.sh`, and the `handoffs (30d)` line in `/lv-tray`): `unreached-state` — the run could not get the page into the criterion's state (a selector that never appeared, a state no step reached, `needs: data`); `needs-human` — an ambiguous capture, an `eyes:` judgement, or `needs: oauth|device|extension|profile`; `setup-failed` — the environment failed, not the criterion (no browser, the app down, a sign-in that failed or was rate-limited, a timeout outside the page); `disputed-fail` — your reading disagrees with a prior recorded result. The rest of the note is unchanged: the `reason:` tag is the category, never the evidence. `lv-manual-gate.sh` reports them as `HANDOFF_REASONS`, and reads an untagged row's category from its other words.
- **Every row you write ends its Notes with `levain: <version>`** — the harness version you ran under, `cat ../../.claude/workflow-version`. Rows you carry forward unretested keep the stamp they had (or none). The evidence rule below is enforced by version, so the stamp is how a row says which rule it was written under (a client's LVI-087).
- **An `ERROR` row cites its evidence**: the saved check, as `headless/c<N>.json: <the ERROR line it printed>`, or a `needs: oauth|device|extension|profile` or `eyes:` tag. From 16.70.0 a stamped row without one keeps the plan in `testing` — step 3c, *Only a script writes `ERROR`* (a client's LVI-087). Rows written before that are reported only: quote `$EVIDENCE_NOTE` in your report when it is set. Every row ends `levain: <version>` as above, so the gate knows which rule a row was written under.
- **Unattended, write `PASS` on a `#### Manual` eyes criterion only from a headless run or screenshot you captured on this build, with Notes saying which, and never change a result you did not produce this run.** A human's FAIL, or any prior reading, that your run contradicts is a disagreement (row 5), not something to overwrite. The gate counts an unattended worker's Manual PASS only from the committed file, which is why step 6 commits before it asks (LVI-033, LVI-002).
- **Notes is where an untested (`—`) row's reason ends up at exit.** Held in session memory like every other result until then (see above), but write it here rather than dropping it: the auto-test agent's outcome (`EXISTS`/`PASS` name, or a `FAIL` reason) and step 3c's headless-eval outcome (why it couldn't run, or what it disagreed with) both belong in this column. A reason that never reaches the file does not survive a compaction or a different session resuming the plan — this file is the only thing either reads (WFI-070's own lesson, applied to the reason column, not just the verdict column).
- **A carried PASS keeps the build it was walked on** (a client's LVI-060). Each entry of `lv-manual-gate.sh`'s `MANUAL_CARRIED_LIST` (`<criterion> @ <build>`) is a PASS from an earlier build that nothing since — a develop merge included — touched in a file this plan's own commits changed. Leave its Build column and Result as they are, never restamp it with the current build, and end its Notes with `carried to <current short sha> — no file this plan changed moved since`. The Build column is what the next carry is measured from; a restamped row claims a walk that never happened.
- Only the most recent result per criterion is stored — overwrite on retest.
- **The Criterion column is matched against `plan.md` by the gate script**, so copy the criterion text rather than summarizing it. Matching survives a dropped route prefix or a trimmed trailing clause; a criterion rewritten in your own words matches nothing, and the gate counts it open and stops for a human who has already judged it.
- "Last failure" line records the resume point for the next session.
- **Start from the file that is already there, and never write `—` over a result you did not retest.** This file is the only record that a criterion was ever executed; a session that regenerates it from scratch erases whatever an earlier session — or a human sitting at the app right now — established. client-a lost a completed 15/15 run to a rewrite exactly like that (WFI-070). Carry forward every row you did not test yourself, build identifier included.

**On findings (failure exit):** write test-progress.md with current state. Include in the findings commit:
```bash
git add plans/PLN-NNN-<slug>/findings.md plans/PLN-NNN-<slug>/test-progress.md plans/PLN-NNN-<slug>/headless
# If the auto-test agent logged any outcomes this session:
git add plans/auto-test-log.md
```
Do **not** add `plans/deferred-criteria.md` here: `lv-defer-criterion.sh` commits that file itself, together with the `plan.md` checkoff that belongs with it, and a pathspec of yours can only pick up one of the two halves (WFI-144).

**On complete (all pass on current build):** delete the progress file as part of cleanup:
```bash
rm -f plans/PLN-NNN-<slug>/test-progress.md
git add plans/PLN-NNN-<slug>/test-progress.md
# If the auto-test agent logged any outcomes this session:
git add plans/auto-test-log.md
```
Again, no `plans/deferred-criteria.md` — its writer commits it.
(Include in the final completion commit.)

**On early abort** (the run is interrupted): save progress like findings exit so the next session can resume. If no criteria were tested this session, do not overwrite the file.
