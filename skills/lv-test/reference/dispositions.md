# lv-test reference — deferrals, scope reduction, Manual dispositions

Read from [../SKILL.md](../SKILL.md) order of work step 5 and from `/lv-accept`.

### Scope reduction

**`/lv-test` never reduces scope.** Only a human may, by saying so, and that happens in `/lv-accept` — which files the edge case as a bug and ticks the criterion, so the record says who scoped it out and why. A criterion that has failed across several fix cycles is a failure, not grounds to ship: take the findings exit. You are a haiku model holding `gh pr merge` over `release`, and every guard in `/lv-deploy` rests on `release` containing only validated work.

---

### Deferring a criterion

Never write `plans/deferred-criteria.md` by hand — one script owns it, so IDs stay unique and `/lv-spec` step 1a can read it back:

```bash
../../scripts/lv-exec.sh lv-defer-criterion.sh PLN-NNN <tag> - [--prereq <plan-id|first-real-use|next-cycle|date>] [--note '<what is not built yet>'] <<'CRIT'
<criterion text, copied verbatim from plan.md>
CRIT
```

**Pass the criterion on stdin with `-`, exactly as above. Never inside double quotes.** Plan criteria contain backticked commands — that is normal, and it is why this matters: in a double-quoted argument the shell **runs** those commands before this script sees anything, and substitutes the output into the row. client-a's WFI-194 is that: an unattended tester deferring a PLN-179 criterion executed a real `drive-sync` pull against a mounted physical volume as a side effect of recording a deferral, and DC-119 was written holding 2.5KB of rsync output with the backticked paths blanked out. **Any command a planner puts in backticks inside a criterion runs, unreviewed, with your privileges.** The heredoc is quoted (`<<'CRIT'`) so nothing in it expands. Single quotes are the minimum acceptable alternative; the script refuses text that arrives multi-line or over 500 characters, which is what a substituted criterion looks like.

| Tag | Use when |
|-|-|
| `external` | The criterion is tagged `(external)` — needs a real third-party system, real credentials, or a physical act |
| `soak` | The criterion is tagged `(soak)` — needs real elapsed calendar time |
| `unbuilt` | `/lv-accept` only: the human skipped it because the prerequisite feature does not exist yet. Ask "Is this related to a specific plan? (e.g. PLN-022, or leave blank)" and pass it as `--prereq`; put what they said is missing in `--note` |

`external` and `soak` criteria are deferred **automatically at exit** (see [Manual criterion dispositions](../SKILL.md#manual-criterion-dispositions)) — nobody walks a human through them. The `unbuilt` path is the one that needs a human's confirmation first, which is why only `/lv-accept` takes it.

**The script commits what it wrote, both sides — do not name either path in a commit of your own.** A deferral is one state change with two halves: the DC row, and the `[x] … — deferred as DC-NNN` checkoff in `plan.md`. It used to write both and commit neither, and the exit pathspec below names `deferred-criteria.md` and never the plan's own `plan.md`, so across one 16-plan sweep six checkoffs stayed uncommitted on plans that had already reached `complete` — read from git those plans show the criterion as `[ ]`, which is the "silently dropped" reading the checkoff exists to remove (WFI-144).

### Closing a deferred criterion out

A DC row is `open` until one of two things ends it. Both are one call, and both commit the file themselves:

```bash
../../scripts/lv-exec.sh lv-defer-criterion.sh --consume DC-NNN PLN-NNN            # a later plan adopted it
../../scripts/lv-exec.sh lv-defer-criterion.sh --satisfy DC-NNN --evidence "<proof>"  # the real use happened
```

**A criterion's wording is not final either.** When you learn something the row
should have said — a precondition, a qualification, a criterion that turns out
to be incomplete — amend it. Do not fold it into `--evidence`, which files the
words under the outcome where someone who has not yet run the criterion never
sees them, and do not satisfy-and-re-defer, which breaks every reference to the
old ID (WFI-158):

```bash
../../scripts/lv-exec.sh lv-defer-criterion.sh --amend DC-NNN --criterion - <<'CRIT'
<corrected text>
CRIT
```

`--prereq` and `--note` amend the same way. The ID and the status are kept. `--criterion` carries criterion text, so it takes `-`-on-stdin for the same reason the add form does — see the warning above.

**`--satisfy` is the ordinary ending for an `external` criterion.** External means *satisfiable only at first real use*, so most of them come true when that use happens, with no plan involved — a deploy runs green, the third-party account is finally provisioned, someone plugs the device in. Say so, with the evidence: a run URL, a date, a commit, what was observed.

Do not reach for `--consume` to clear a row that was simply satisfied. `consumed by PLN-NNN` means that plan owes the check, so pointing it at a completed plan records future work nobody will do. client-a's DC-040 was satisfied by a green production run and had no verb for it, which is how all 40 of that project's DC rows stayed `open` including the ones long since true (WFI-148).

### Manual criterion dispositions

Every `#### Manual` criterion in a schema v6 plan carries a tag saying why a machine cannot check it. The tag decides what a **failure** costs — they are not all merge-blocking, and treating them as if they were is what put *"the board is usable one-handed on a phone"* and *"a `change.package` is refused on both ends"* on the same footing.

| Tag | On PASS | On FAIL |
|-|-|-|
| `(eyes:blocking)` | Record the PASS in `test-progress.md` | Write a finding, route the plan back as normal — current behavior |
| `(eyes:cosmetic)` | Record the PASS in `test-progress.md` | **File a bug, tick the box in `plan.md`, let the plan complete** |
| `(external)` | — | — |
| `(soak)` | — | — |

**On PASS you record; you do not tick.** This column used to read *"Check it off"*, which contradicts [Saving test progress](../SKILL.md#saving-test-progress) — *"a `#### Manual` criterion you judged and passed this session stays unchecked in `plan.md` … you only ever tick a box on a deferral or a cosmetic failure"* — flatly, with no stated precedence, and `lv-manual-lint.sh` exits 0 either way so nothing disambiguated it (client-b WFI-032). **The absolute statement wins, and it is the one the machinery is built on:** `lv-manual-gate.sh` decides whether to stop for a human by subtracting the criteria recorded PASS in `test-progress.md` against the build in the worktree, and an empty checkbox is what makes that subtraction the only signal (WFI-013). Tick on PASS and the record the gate reads is the one you skipped writing.

Ticking on a **cosmetic failure** is not an exception to that — it is the opposite move for the opposite reason. There is no PASS to record, and the box is what tells `lv-registry-update.sh`'s `testing → complete` guard the criterion is settled. A deferral works the same way.

**Cosmetic failures fail soft.** When an `eyes:cosmetic` criterion fails, do not write a finding and do not block the plan. Instead file it as a normal bug and move on:

```bash
eval "$(../../scripts/lv-exec.sh lv-bug-new.sh "<what you saw>" \
  --severity Low --source agent:lv-test \
  --description "<what the criterion asked for and what rendered instead>" \
  --links "cosmetic criterion from PLN-NNN")"
# → $BUG_ID, $BUG_DIR. It allocates through the counter and commits.
```

Then check the criterion off in `test-progress.md` with `— COSMETIC (filed $BUG_ID)`. A papercut that should be fixed next week does not hold a merge.

**`external` and `soak` never gate and never fail.** They cannot be satisfied at gate time by anyone, so gating on them buys nothing and costs a stop. At exit, defer each one and check it off:

```bash
../../scripts/lv-exec.sh lv-defer-criterion.sh PLN-NNN external "<criterion text>"
../../scripts/lv-exec.sh lv-defer-criterion.sh PLN-NNN soak "<criterion text>"
```

The criterion travels to whichever future plan touches that surface — which is exactly what `/lv-spec` step 1a exists to consume.

Pre-v6 plans have untagged manual criteria. Treat every one of them as `eyes:blocking` — the v5 meaning.

---
