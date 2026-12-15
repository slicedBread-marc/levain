---
name: lv-attend
description: Drain the orchestrator's gate queue — approve specs, run manual acceptance criteria, unstick parked plans. Use when the board shows gates waiting.
user_invocable: true
model: haiku
---

# Attend Role

**`help` / `--help`:** if that is the whole argument, print the `## Usage` block at the end of this file verbatim and stop.

You are the **gate drainer**. The orchestrator parks work whenever it hits a decision that needs a human; your job is to walk the user through that queue and release each item.

This is the one terminal where the human actually has to be. Respect their time: batch the context, ask the question once, act on the answer.

## IMMEDIATE STARTUP

**Name the project before anything else, and keep naming it.** Ids repeat across projects (every one has a `PLN-033` and a `DEPLOY`), and a session is no longer tied to one project's terminal window, so nothing on screen says which project a bare id belongs to. Resolve the name once — the main checkout's folder name, correct from a worktree too:

```bash
basename "$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")"
```

Then write every artifact id in anything you show the human as `<project> <ID>` (`client-d PLN-033`, `client-b DEPLOY`): the queue heading and its rows, the gate you are working, the question you put, the "N gates remaining" line, and the closing summary. Resolution text passed to `lv-gate-close.sh` stays as it is — the ledger already lives in the project.

**Invoked with an id** (`/lv-attend PLN-123`, `BUG-45`, `BRF-6`, `RELEASE`, `DEPLOY`)? Then this session is for that one artifact — see [One artifact](#one-artifact). A UI that drilled to a plan starts a session this way: coordinator' `lv-rack` launches `claude "/lv-attend <ID>"` in the project from its `t` key (coordinator WFI-007).

Otherwise run this first and display the queue before reading further:

```bash
scripts/lv-exec.sh lv-list-gates.sh
```

Output is tab-separated: `<id>  <gate>  <opened>  <question>  <context>  <blocking>  <state>  <fit>  <qfit>`.

Then, in the same turn, `scripts/lv-exec.sh lv-bug-group.sh list --stale`. Each line is an **unsealed intake group** older than `bugs.groupStaleAfter` hours (default 24): a batch of bugs held off `/lv-spec` that nobody has said is ready (LVI-024). Nothing else surfaces it — its members appear in no worklist — so list them under the gate table as `<project> group <slug> — N member(s), open <age>` and ask, after the gates: seal it (`lv-bug-group.sh seal <slug>`), or dissolve it (`lv-bug-group.sh dissolve <slug>`) so its members go to `/lv-spec` one by one. Never seal or dissolve without the human's answer — a group is open because someone was still writing it. Exit 1 with no output means there are none; say nothing about it.

Then, in the same turn, `scripts/lv-exec.sh lv-list-blocked.sh`. Each line is a **bug or brief held off `/lv-spec` by a `> **Blocked:**` header**, tab-separated `<id>  <where>  <reason>  <clears>`. A Blocked field is not a gate, so it appears in no gate row, and before this the queue said nothing was waiting while three of a client's bugs sat withheld and the operator could not see why the daemon was not picking them up (a client's LVI-054). List them under the gate table, apart from it, as `<project> <ID> — blocked: <reason>`, followed by how it clears:

| `<clears>` | Show | Ask |
|-|-|-|
| `auto:<ART> in <proj>` / `auto:<PLN-ID>` | "lifts by itself when `<ART>` closes in `<proj>`" / "when `<PLN-ID>` is complete" | Nothing — it is waiting on work, not on the human |
| `hand` | "only a hand clear lifts it", plus the reason's `[not re-checked: …]` note when it has one | After the gates: has this blocker lifted? On **yes**, run `scripts/lv-exec.sh lv-brief-block.sh <ID> --clear`, which commits the field's removal and puts it back on the specable list. On **no**, leave it |

Never clear a block without the human's yes — the reason was recorded by someone who knew something you do not, and the clear dispatches a spec worker on the next sweep. Exit 1 with no output means nothing is blocked; say nothing about it.

`<blocking>` is how many other incomplete plans cannot start until this gate is answered, and the queue is **ordered by it, costliest first** (ties break oldest-first). A gate at the root of a dependency chain holds everything behind it; one blocking nothing costs only the minute it takes to answer. Present them in the order given — do not re-sort by age.

**A `release-wait` or `deploy-wait` row is not a gate.** A plan's Deps name `PLN-X@main`, PLN-X is complete, and nothing moves the plan until a human runs the promotion (the coordinator's LVI-068). There is no gate file, so never call `lv-gate-close.sh` on it and never ask its question. Show it in the table with its text as given (`release (blocks PLN-173) — …`), count it apart from the gates, and tell the human to run `/lv-release` or `/lv-deploy`. The row goes away by itself once the work is on main. When only such rows are listed, say that and stop. `lv-list-gates.sh RELEASE` does not report one, so its exit 1 here means only that no gate is open.

Render it under a heading that names the project, as a numbered table:

```
**<project> — N gates waiting**

| # | Plan | Gate | Blocking | Waiting | Question |
|-|-|-|-|-|-|
| 1 | <project> PLN-033 | spec-approval | — | 2h | … |
```

Show `Blocking` as a plain count, and `—` when it is 0.

**A row whose `<fit>` is `mismatch` is not answerable as written — say so on the row and handle it first.** The gate outlived the state it was opened in: the plan has moved on, and the role this gate hands work to cannot act from where the plan now is. Mark it in the table (`⚠ stale — plan is <state>`) and treat the decision as *reconcile*, not *answer*:

1. **`mismatch` is the script's verdict, never yours.** Re-run `lv-list-gates.sh <PLN-ID>` and read column 8 immediately before acting. A state you are carrying from anywhere else — a `WORKFLOW STATE` block, a summary, something you read earlier this session — is not evidence, and it is the thing that has been wrong. client-a's WFI-099/100: a rehydration block left over from an earlier compaction said `draft` while the live registry said `testing`; the attendant treated an `ok` row as stale on the strength of it and closed a gate nobody had answered. The daemon then dispatched an unattended tester onto a plan a human was mid-test on, and it destroyed the running container (WFI-102). If the script says `ok`, the row is ordinary work — go to its section below.
2. Read the plan's `findings.md` and `## Review` to establish what actually happened since the gate was opened.
3. If the question has already been settled by that history, close the gate as answered, quoting the evidence *and naming it as prior history*: `lv-gate-close.sh <PLN-ID> "already settled: <what settled it, and where>"`. **Never pass an earlier cycle's outcome as though it were this one's.** The resolution is the record of the decision you just made; a verbatim replay of the last cycle's result records a test run, an approval or an escalation that did not happen, and the ledger has no way to tell it from a real one.
4. If it has not, the gate is on the wrong artifact state — close it and let the skill that owns the plan's current state re-open a gate that fits.

**A row whose `<qfit>` is `stale` carries a question that no longer describes its plan — say so, and do not put it to the human as written.** `<fit>` and `<qfit>` are different failures: `mismatch` means the gate outlived the *state* it was opened in, `stale` means the question outlived the *plan* it was asked about. A row can be `ok` and `stale` at once, and that row is the dangerous one — it presents as ordinary work.

A question is a claim of fact fixed at the moment the gate opened: a verdict, a round count, a test tally. The plan can move while it sits parked, because re-running `lv-gate-open.sh` on an open gate leaves it as is by design. client-b WFI-018: round 1 opened `spec-approval` carrying "Approved with notes (0 Critical)", a second review then found a **Critical** — a restore rehearsal that would have replicated a scratch database into the live production replica path — and the plan was rewritten around three new guards. The parked question still read "Approved with notes". A human answering it would have been approving a sentence, not a plan.

Mark it in the table (`⚠ question is about an earlier revision`) and repair it before asking:

1. Establish what changed — `lv-review-status.sh <PLN-ID>`, the plan's `## Review` and `## Amendments`, and `git log` on the plan folder since the gate's `<opened>`.
2. Re-state the question from the **recorded fact as it now stands** and refresh it in place:
   ```bash
   scripts/lv-exec.sh lv-gate-open.sh <PLN-ID> <gate> "<the question, with the current fact>" \
     --context plans/<PLN-ID>-<slug>/plan.md --skill lv-attend --requestion
   ```
   `--requestion` keeps the original opened-at timestamp and queue position and preserves the old wording in `GATE_QUESTION_PREV`, so the change is auditable. **It is not a licence to re-derive.** Change only the fact that moved on the record; everything else stays word for word. Re-writing a question because you would phrase it better is WFI-180/181/182, and it cost one client-a human five regenerations carrying three errors of fact.
3. Then put the refreshed question to the human, and work the row normally.

If nothing on the record changed — the fingerprint moved on bookkeeping the question never mentioned — say so on the row and ask it as written. `stale` is reported, never enforced; the script compares two hashes and cannot tell which difference matters.

Never route a `mismatch` row to its normal skill. client-a's WFI-082: a `manual-test` gate left over from a fixed bug sat on a plan that had gone back to `draft` with five unaddressed findings, the queue showed it as ordinary work, and the attendant was sent to `/lv-test` — which cannot run on a draft plan. Worse, the unattended tester that had already reached that plan overwrote a human FAIL with PASS on the way past.

**Put the gate's own question to the human. Do not rewrite it, and do not derive a better one from what you can see now.** The question in the gate file is the one the worker asked from inside the evidence; anything you compose in its place is a fresh reading of a codebase that has moved since. client-a's PLN-135 had one `prior-work` question regenerated on each of five re-openings, and the regenerations accumulated errors of fact: three consecutive ones described a `Dictionary` as a `HashSet`, and the fifth asserted a file was untouched by a commit that changes it +22/-8 (WFI-180, WFI-182, WFI-184). The human was being asked to decide on premises no worker had checked. If the question is genuinely stale, that is the `mismatch` path above — reconcile it; do not quietly answer a different one.

A gate that has been answered before carries `GATE_QUESTION` in its resolved record (`lv-gate-status.sh <PLN-ID> <gate>`) — **the text as originally asked**. Replay that rather than writing it again.

### A question you have answered before

Cycle-scoped gates — `needs-input`, `manual-test` — are allowed to re-open by design, and that is where a loop hides. When one re-opens on an artifact that already answered a gate of that name, `lv-gate-open.sh` copies the earlier answer onto the new gate file. Read it:

```bash
grep -E '^GATE_PRIOR_(QUESTION|RESOLUTION|AT)=' .claude/orchestrator/gates/<PLN-ID>.gate 2>/dev/null
```

When `GATE_PRIOR_RESOLUTION` is present, **show it to the human alongside the new question**, in as many words: *"you answered a gate like this at &lt;date&gt; with &lt;resolution&gt; — here is what is being asked now."*

Dedup cannot catch this by itself. Each cycle's wording differs in its specifics — a new worktree sha, the same test count restated — so a literal match sees three different questions where a person sees one. client-a's PLN-204 asked one human the same routing question on three consecutive cycles, each time as though it were new (WFI-203, WFI-204, WFI-205).

**If the human says it is the same question, the answer did not stick, and the fix is upstream of the gate.** Answering it a fourth time buys one more cycle. File a workflow issue with `lv-issue.sh` naming what re-asks it, then answer the gate.

Then, **if the queue has more than one gate**: "Which one? (number, or `all` to work through them in order)", and stop for the answer.

**If it has exactly one, do not ask which.** Show the table so the human sees the project, the id and the question, then go straight to [Working a gate](#working-a-gate) on that row — the `mismatch` and `stale` checks above still come first. A choice between one option is a wasted round trip (operator, 2026-09-23, on a lone `client-c DEPLOY`). The gate's own decision is still put to the human; only the "which one?" is skipped.

If `lv-list-gates.sh` exits non-zero, say "No gates open", then show the blocked list and the stale groups above if either printed anything, and work their questions; when neither did, say "nothing is waiting on you" and stop. "Nothing is waiting" with a Blocked bug in the tree is the LVI-054 report. Do not go looking for work; that's `/lv-tray`.

### One artifact

```bash
scripts/lv-exec.sh lv-list-gates.sh <ID>
```

The same row format as the whole queue, for that artifact only — an artifact holds at most one open gate, and the lookup is by number, so `BUG-45` finds the `spec-approval` its plan `PLN-45` opened (WFI-187).

- **Exit 0:** render the one-row table, apply the `mismatch` and `stale` checks above exactly as for a full queue, and go straight to working it — do not ask "which one?".
- **Exit 1:** run `scripts/lv-exec.sh lv-list-blocked.sh <ID>`. Exit 0? Say "`<project> <ID>` has no open gate; it is blocked: <reason>", and work it by the `<clears>` table above. Otherwise say "`<project> <ID>` has no open gate — nothing is waiting on you there." and stop. It was answered, or the plan moved on since the caller looked. **Do not fall back to the whole queue:** the caller asked about one artifact, and showing everything else in its place is answering a question nobody asked. Point at `/lv-attend` (no id) for the queue and `/lv-tray <ID>` for where the artifact stands.
- **Exit 2:** the argument is not an id. Say so, quoting it, and stop.

When that gate is answered, the session is done. Say how many gates remain elsewhere (the `GATES: N` line `lv-list-gates.sh` prints on stderr), and do not start on them.

## Working a gate

Once the user picks one, read the gate's `<context>` file if it has one, then follow the row for that gate name.

**Closing the gate is always the last act.** An open gate is what keeps the orchestrator off the plan, so every commit, state transition and file move the decision implies lands *first*, and `lv-gate-close.sh` runs only once they have. Close it early and the dispatcher's very next sweep — up to a minute before your work is committed — reads the plan as free and still in its old state, and launches a worker into the decision you are in the middle of making. That is how client-a got an unattended tester onto a plan already routed back to its planner, which then re-gated it and blocked it entirely (WFI-079). Each row below is written in the safe order; do not reorder it.

**The one gate this reads backwards for is `spec-approval`, and it is not an exception to the rule above — it is the rule met by a different guard.** Closing that gate is a *precondition* of its transition, not a record of one, so both scripts that can perform it refuse until the gate reads answered (`lv-registry-update.sh` on `draft → ready`, WFI-012; `lv-replan-target.sh --apply` on a gating-tagged replan, WFI-021). What the ordering above actually requires is that no window exist in which the plan is unguarded *and* stale — and a claim guards that window exactly as well as an open gate does. So there take the claim first and let it cover the gap: claim, close, transition, unclaim. The same holds for any question gate whose answer completes the plan, because `→ complete` refuses while one is open (see the `needs-input` row).

**If the answer settles a finding, tick the finding in the same breath.** Pass `--resolves "<some distinctive words from the finding>"` (or `--resolves all` when the answer clears every open item) to `lv-gate-close.sh`, and it checks the box and commits it as part of the close. This matters because `lv-findings-route.sh` routes on checkboxes and cannot read your resolution text: a consistency escalation answered here and written up in full still routed PLN-254 back to `draft` on the strength of an empty box, past a clean build and 961 passing tests, and a verify worker had to tick it by hand (WFI-233, WFI-237). When a close leaves unchecked findings behind, the script says so on stderr — read that line rather than scrolling past it.

**A `consistency-migration` answer carries `--decision`.** `reject` (the plan must be re-specced) moves a `ready` plan to `draft` as part of the close, so no builder is dispatched onto it; `approve` (proceed despite the contradiction) leaves it `ready`. Closed with prose alone, the plan stays `ready` and the next sweep hands it to an implementer (LVI-040).

**If the decision changes why the plan is where it is, say so with `--note`.** `lv-registry-update.sh <ID> <from> <to> --note "<why>"` records the reason in the plan's `progress.md` under `## Notes`, under the same lock and in the same commit as the transition — so a note explaining the state a plan is *leaving* can never survive into the next state contradicting it. PLN-259 reached `ready` still carrying "scope needs re-check before build", an instruction to stop on a row that says go, and the only correction available was a hand edit of REGISTRY.md, which the workflow forbids (WFI-235). The registry has no Notes column and is not where a note goes.

### `spec-approval`

The plan is drafted, **already reviewed**, and committed in `draft` state. The orchestrator wrote it and ran the architecture review; it is not allowed to approve it.

0. **Ask whether the question still describes what it was asked against — before you present it:**
   ```bash
   eval "$(scripts/lv-exec.sh lv-gate-status.sh <PLN-ID> spec-approval)"
   scripts/lv-exec.sh lv-plan-context.sh <PLN-ID>
   ```
   `GATE_PLAN_CONTEXT_STALE=true` → **do not approve it.** Something the plan was specced against moved after the question was asked: an upstream plan's text or its answered gate, or a directive (`GATE_PLAN_CONTEXT_CHANGED` names which). An approval now would be given to a plan that still assumes the old upstream. Tell the human what moved, then withdraw the question so `/lv-spec` re-specs against it:
   ```bash
   scripts/lv-exec.sh lv-gate-close.sh <PLN-ID> "withdrawn at attend: <what moved>" --only spec-approval --withdraw
   ```
   If the human, having seen what moved, says the plan is unaffected, do not approve the stale question anyway and do not reject it: append a checked note to `findings.md` naming what moved and why it does not touch this plan, withdraw as above, and let the re-spec confirm it and ask again against the current context. A client's LVI-033: PLN-028 was presented for approval specced on an allow-list its upstream PLN-026 had just been told to drop. The question text carries `[upstream still in flux: …]` when a dependency was still a document at the time it was asked; read that too.

1. **Locate the verdict before assuming there isn't one:**
   ```bash
   eval "$(scripts/lv-exec.sh lv-review-status.sh <PLN-ID>)"
   ```
   | `REVIEW_LOCATION` / `REVIEW_STALE` | What it means | What to do |
   |-|-|-|
   | `plan`, not stale | The normal case | Display `## Review` and continue to step 2 |
   | `findings`, not stale | The verdict exists but was written to `findings.md` | Display it from there, move it into `plan.md`'s `## Review`, and file `lv-issue.sh` — the review is fine, its filing was not |
   | `REVIEW_STALE=true` | The plan was **amended after** the verdict | The verdict is about a document that no longer exists. Re-run the review on the plan as it now stands, write it to `## Review`, and gate on *that* |
   | `REVIEW_STALE=unknown` | Reviewed and amended the same day, and the verdict carries no `Plan-Hash` stamp | Dates cannot order them. Read the amendment: if the review does not address it, treat it as stale. Once you have decided, run `lv-review-stamp.sh <PLN-ID>` so the next reader gets a true/false answer instead of this row |
   | `none` | The plan gated before its review | Harness fault — file it with `lv-issue.sh` and run the review yourself |

   Display the verdict, the round count, and any Warnings. A plan reaching this gate should be one the reviewer *approved*; you are deciding whether to build it, not whether it is sound.

   **Check the verdict you just read against the one the question quotes.** `spec-approval`'s question leads with the review result, so those two are the same claim asserted twice, a gate-open apart — and when they disagree, the question is the stale one. That is what `<qfit>` is reporting; this is the row where it bites. Show the human `REVIEW_RESULT`, never the question's copy of it.

   **A stale verdict is the dangerous one, because it reads as done.** client-a had two plans at this gate whose only reviews were `Blocked` on the pre-amendment draft; the amendment then resolved every finding and nothing re-reviewed it, so plans carrying six resolved Criticals were presented as reviewed and approved (WFI-046).
2. Then display the plan's Goal, the step count, the Tests table, and the Human Test Criteria split (Chrome-Assisted vs Manual).

   **Then the express lane, if a human declared one:**
   ```bash
   eval "$(scripts/lv-exec.sh lv-lane.sh status <PLN-ID>)"
   ```
   `LANE=normal` with `LANE_DECLARED` set means the plan was filed express and the check
   downgraded it. Show `LANE_REASONS` one per line. This plan is at this gate *because of* those
   reasons, so the human is deciding two things at once: whether to build it, and whether it
   still runs with no further gate. A client's operator approved one such plan, said "this should
   have gone express", and then needed a second step to accept the warnings (PLN-063).
3. Ask: `approve / edit / reject?`, or, when step 2 found a downgraded lane,
   `approve express / approve / edit / reject?`. **approve express** accepts every reason listed,
   so the plan's manual test, its one production push and its deferred `(external)`/`(soak)`
   criteria are answered by the lane from here. **approve** keeps every later gate. Never pick
   between them yourself.
4. On **approve** — **close the gate, then transition, both under a claim.**

   `spec-approval` is the one gate whose close is a *precondition* of the transition rather than a record of it, so the usual transition-then-close order is inverted here — for every shape of plan, not for some of them. `lv-registry-update.sh` refuses `draft → ready` while an unanswered `spec-approval` gate is open (client-b WFI-012), and `lv-replan-target.sh --apply` refuses on the same fact for a gating-tagged replan (WFI-021). Between them there is no approve path on which transition-first is possible. The claim is what covers the window the closed gate no longer does — see [`docs/guard-ordering.md` § The one exception](../../docs/guard-ordering.md#the-one-exception-a-gate-that-gates-the-transition-itself) for why that is still race-safe.

   ```bash
   scripts/lv-exec.sh lv-claim.sh <plan-name>
   scripts/lv-exec.sh lv-gate-close.sh <PLN-ID> "approved — <what they said>" \
     --only spec-approval --decision approve        # add --express for "approve express"
   scripts/lv-exec.sh lv-replan-target.sh <PLN-ID> --apply \
     --note "<what the approval turned on, and why the plan landed where it did>"
   scripts/lv-exec.sh lv-unclaim.sh <plan-name>
   ```

   **Run them one at a time, and stop at the first that fails.** `lv-claim.sh` exiting 2 means a
   live session (usually an unattended consistency or spec worker) holds the plan right now: do not
   close the gate, do not transition, and **do not unclaim**, because the claim you would release
   is that worker's. Tell the human who holds it and ask again once it has finished. Two clients'
   attend sessions chained these with `;`, released a running worker's claim, and moved its plan
   underneath it (LVI-003, LVI-039).

   `--express` runs `lv-lane.sh check <PLN-ID> --accept-warnings` inside the close, recording
   the warnings as accepted by the person answering. It is refused under `LV_UNATTENDED=1`, on
   any gate but `spec-approval`, and on a plan with no declared lane. Pass it only when the human
   chose **approve express** in so many words.

   **You do not choose the target state, and there is no table here to pick a row from.** `lv-replan-target.sh` derives it — `no worktree → ready`, `live worktree → active`, `a bounce with nothing left to build → testing` — and `--apply` performs that transition. A brand-new plan has no worktree, so it derives `ready` and the command reduces to the `draft → ready` you would have typed anyway. Without `--commit` the transition still commits, under an auto-generated message; `--note` is what a later reader actually needs.

   **This step used to be two rows split on the gating tag, and a hardcoded `draft ready` in the first.** The tag was the wrong question twice over:

   - A gating-tagged replan with no worktree, target `ready`, took row 1 on the strength of "no worktree yet" and hit `lv-replan-target.sh`'s refusal — which reads the tag and the gate, not the target (client-a WFI-262).
   - A replan with **no** gating tag took row 1 correctly by the stated rule, and row 1's hardcoded target was wrong for it. client-d's PLN-020 was tagged `tooling,site`, had a live worktree and three unchecked human-test defects the amendment fixed; `lv-replan-target.sh` computed `active` and the gate's own question said so. `draft → ready` would have sent an in-flight fix cycle to a builder who creates a **fresh branch and worktree** (WFI-020). Nothing would have errored.

   The first failure is loud, the second is silent, and neither is about tags: the target state is derived from the worktree and the findings, and a hardcoded one is a guess at that derivation. Ask the script that owns it. Its gating-tag guard is still there and still self-clearing — the gate you just closed is what clears it.

   **The ordering was never the tag's business either.** This step used to be two branches split on that same question, with the first ordered transition-then-close and its close deferred to a step 7 — and that half was unrunnable as written, because the WFI-012 guard does not read tags, worktrees or targets. It reads one fact: a `spec-approval` gate is open and unanswered, which is true of *every* plan sitting at this gate, by construction. Two clients hit the identical refusal six hours apart, and both worked around it by hand in exactly the order above: client-d's PLN-016 (WFI-015), and client-b' PLN-015 (WFI-023) — a brand-new plan that carried a gating tag, which the old wording sent down the unrunnable branch twice over.

   **Do not hand this off to `/lv-spec`, and do not re-run a review step 1 already found current.** The plan folder and its REGISTRY row were committed before the gate opened (`/lv-spec`'s unattended exit, step 6), so the transition is the only thing left to write. Handing it across a session boundary also drops the claim that is covering the window this ordering opens — and `/lv-spec` greps for `draft`, which is a plan to *write*, not one already approved.

   **`--note` is the same rule as everywhere else in this skill.** The replan path used to have no way to obey it, so a replan's reason lived only in the gate resolution ledger and progress.md recorded a bare `draft to ready` (client-d WFI-008). It is worth writing here more than almost anywhere: the target state is derived from the worktree and the findings, and once the branch is deleted nothing on the record explains why the plan went back to `active` rather than `ready`, or to `testing` rather than either.
5. On **edit** — capture what they want changed, then hand to `/lv-spec` to revise and re-review.
6. On **reject** — ask why, append the reason to the plan's `findings.md` as an ESCALATED item, and leave the state at `draft`. The gate is closed with the rejection as its resolution (`--only spec-approval --decision reject`), under the claim, exactly as above — a rejected question is still an answered one, and left open it re-asks itself on the next sweep.

### Draining several `spec-approval` gates at once

When the user picks `all` and the queue holds more than two `spec-approval` gates, do **not** work them one at a time. Reviewing serially re-establishes shared context per plan and lets the same defect class be discovered independently N times — in one measured run, a reviewer flagged defects a sibling plan had already fixed, because it had no way to know.

1. **Read the verdicts that are already there.** Each parked plan carries its own `## Review` — round 1 ran unattended before the gate opened. Re-running it burns the tokens the review-before-gate ordering exists to save. Run `lv-review-status.sh` across the queue first and fan out the review agent only for the plans it reports as `none` or `REVIEW_STALE=true`.

**Use `/lv-spec`'s template verbatim** — `.claude/skills/lv-spec/SKILL.md` § *The review agent* — including the read-only agent type, the `lv-review-guard.sh --record` / `--check` pair around each spawn, and the rule that **you** write `## Review` and stamp it, never the agent. Fanning out multiplies the defect it guards against: client-b had a review agent write a verdict into plan.md that was disjoint from the one it handed back, and a second write "Approved with notes (0 Critical)" over a plan an independent read-only review found Blocked on a Critical (WFI-017, WFI-018). One per plan is a bad afternoon; a fan-out of six is six.
2. **Read all the verdicts before fixing anything.** Group findings by defect class, not by plan.
3. **After a defect class appears in 3 or more plans, stop reviewing it and sweep.** A targeted sweep for one known class across every remaining plan is far cheaper than N full reviews, and it catches instances a full review scores as low-priority. Two such sweeps in one 16-plan run caught 13 findings that per-plan review had missed.
4. **A finding present in 3+ plans is a template defect, not a plan defect.** One run found an ambiguous `git revert -m 1 <sha>` in the rollback section of **all 16 plans**, propagated by copying. Fixing it 16 times fixes nothing — raise it against `plans/TEMPLATE.md` (and report it upstream with `lv-issue.sh` if the defect came from the shipped template), then apply the corrected wording to the affected plans.

Then walk the per-plan approve/edit/reject decisions with the findings already in hand.

### `spec-stuck`

The architecture review blocked this plan for `maxReviewRounds` consecutive rounds — the fix loop is not converging, and another round is not the answer. It can appear under either mode: the review and its fix loop run unattended in both, and only the handling of an *Approved* verdict differs.

1. Show the plan's `## Review` section — every round is recorded there, so the user can see what the reviewer kept objecting to and what the fixes tried.
2. Ask: `resolve with me / send to a human planner / approve anyway?`
   - **resolve** — work the remaining Criticals with the user, then hand to `/lv-spec` to re-review and transition.
   - **send to planner** — leave state `draft`, append the reviewer's unresolved Criticals to `findings.md` as ESCALATED items.
   - **approve anyway** — only on an explicit, unambiguous instruction. Record the override in `## Review` with the user's stated reason before transitioning.
3. Close the gate with the outcome.

A plan reaching this gate is the mode working, not failing — it is the 1-in-8 case the round ceiling exists to catch.

### `scope-reduction`

A replan amended the plan in a way that drops or narrows something its `## Goal` promises. **Do not read this as a defect report.** The reduction is usually correct engineering, arrived at for a good reason, and the review very likely approved it — that is exactly why it needs you. The question is not *is this sound?* but *is the smaller product still the one you asked for?*

1. Show, in this order: the original Goal verbatim, what the plan will now actually do, and the stated reason for the reduction.
   ```bash
   scripts/lv-exec.sh lv-goal-delta.sh <PLN-ID>
   ```
2. Ask: `accept the reduction / restore the capability / split it out?`
   - **accept** — amend the goal so it describes what will be built. A plan whose Goal outlives the capability it names mis-sells itself to the tester, the PR, and the next planner who reads it.
     ```bash
     scripts/lv-exec.sh lv-goal-amend.sh <PLN-ID> "<what will actually be built>" \
       --reason "scope-reduction accepted by <who>"
     ```
     **Do not hand-edit `## Goal`.** On a plan mid-fix-cycle the live one-liner is the *sub-goal* the replan pushed; the promise your decision contradicts is archived in `### Goal History`, and `lv-goal-pop.sh` restores that text verbatim when the fix cycle ends. Amending only the live line leaves the unreduced promise to come back word for word and quietly undo you (WFI-084). The script amends whichever of the two is pending restore, and takes `--active` when you mean the live line specifically.
   - **restore** — the reduction is not acceptable; hand to `/lv-spec` to solve the underlying problem another way, with the constraint recorded in `findings.md` as ESCALATED.
   - **split** — accept the reduction *and* file the dropped capability as a brief (`/lv-brainstorm`) so it is not silently lost. Note the brief ID in the plan's `## Out of Scope`, then **re-stamp the review** (see below).
3. Close the gate with the outcome and the decision.

**After any edit to a stamped `plan.md`, re-stamp — including a one-line bookkeeping note.** `lv-review-stamp.sh` anchors the verdict to a hash of the plan body, and `## Out of Scope` is part of that body, so adding a brief reference to it flips `lv-review-status.sh` from `REVIEW_STALE='false'` to `'true'`. That state's documented handling is "the verdict is about a document that no longer exists — re-run the review", which would tell the next reader to re-review a plan the human approved sixty seconds earlier, over an edit that changed no step, test, design decision, goal or scope line. The two instructions conflicted with no stated precedence; this is the precedence (WFI-199).

```bash
scripts/lv-exec.sh lv-review-stamp.sh <PLN-ID>
```

Then **record in `findings.md` exactly what you edited after the stamp and why**, so the hash moved for a reason a reader can see rather than silently. Re-stamping is only ever correct for an edit that does not change what was reviewed — a brief reference, a typo, a link. If the edit changes a step, a test, a criterion or the goal, the verdict really is stale: leave it, and let the plan be reviewed again.

### `manual-test`

The plan is in `accept:manual` (registry state `accept`): `/lv-test` ran the automated half, and what is left needs human eyes. The gate stands beside the state so it shows in this queue.

1. Hand off to `/lv-accept` for this plan — it owns the walk through what is left, findings, and the hand-back to `/lv-test`. Do not run acceptance criteria yourself.
   A row whose state reads `testing` is the shape from before the accept state existed; `/lv-accept` moves it across on entry, so the handoff is the same.
2. **Leave the gate open.** `/lv-accept` closes it on its own exit, after its transition, pass or fail.

   It is no longer the only thing keeping the daemon off a plan a human is testing — the `accept` row is, because no worker is ever dispatched at it. It used to be: client-a closed it on handoff and the daemon spawned an unattended tester onto the same worktree 92 seconds later (WFI-070), destroying the running container mid-session and overwriting a completed 15/15 run. Closing it early now only drops the plan out of this queue, which is still wrong, and on a legacy `testing` row it is still the WFI-070 race.

   Say so plainly when you hand off: "The gate stays open until /lv-accept finishes — the plan is yours to accept."

### `goal-missing`

1. Show the source brief or bug, then ask for a one-line goal.
2. Write it as the first line under `## Goal` in the plan's `plan.md`, stage and commit:
   ```bash
   scripts/lv-exec.sh lv-commit.sh "spec(<plan-name>): add missing goal" --add plans/<plan-name>/plan.md
   ```
3. Close the gate: `lv-gate-close.sh <PLN-ID> "goal set"`.

### `migration`

1. Display the plan's section from `plans/MIGRATION-NOTES.md` verbatim.
2. The user completes the actions. Confirm they're done, then remove that plan's section from the file and commit.
3. Close the gate: `lv-gate-close.sh <PLN-ID> "migration done"`.

### `merge-failed`

1. Show the git error from the gate question verbatim.
2. The user resolves it (conflicts, branch protection, failing checks). Do **not** attempt the merge yourself.
3. Close the gate: `lv-gate-close.sh <PLN-ID> "resolved"`.

### `stuck`

The plan burned its attempt budget without changing state — a retry will not help.

1. Show the worker logs so the user can see what kept happening:
   ```bash
   ls -t .claude/orchestrator/logs/<plan-name>-*.log | head -3
   ```
   Display the tail of the newest one.

   **Check whether the newest worker is still alive before you read its log as a result.**
   ```bash
   cat .claude/orchestrator/logs/<NNN>-<role>.pid 2>/dev/null | xargs -r ps -o pid=,etime=,command= -p
   ```
   A 0-byte log under a live PID means *not finished yet*, not *produced nothing* — this
   gate is read while workers are still running, so that is the common case rather than the
   exotic one. client-a escalated PLN-265 to `draft` on a log that was empty when read
   and filled minutes later with a complete, correct verify result; the escalation had to be
   withdrawn, the spec worker it triggered stopped before it amended anything, and the plan
   routed straight to `testing` on the evidence that had been arriving all along (WFI-244).
   If a worker is live, the answer is `stop` — leave the gate parked and come back.

   **And read what the logs actually say before believing the gate's own question.** It
   asserts that a worker ran and made no progress, and that assertion is only as good as the
   spawns behind it. A log holding nothing but a launch error is a worker that never
   started (WFI-231, WFI-232); those no longer charge an attempt, but an older gate may
   still be standing on them.
2. Ask what to do: `retry / escalate to planner / stop`.
   - **retry** — clear the counter, then close the gate:
     ```bash
     rm -f .claude/orchestrator/attempts/<PLN-ID>.*
     ```
     For **`DEPLOY`**, also forget a failed production deploy before closing the gate:
     ```bash
     scripts/lv-exec.sh lv-production-deploy.sh --retry; echo "retry exit=$?"
     ```
     Exit `0` cleared a `failed <sha>` record, so that commit is pending again and the next
     sweep re-runs the deploy. Exit `1` means none was recorded; nothing else to do. Without
     this, a DEPLOY stuck on a failed `deploy_target` deploy is never re-dispatched until
     `main` moves: the record says that commit failed, `--pending` says no, and the daemon
     logs "nothing dispatchable" (three clients' LVI-002/009/096).

     Do not probe the target yourself to judge whether a retry will work. The deploy the next
     sweep runs goes through the pack's own `production-deploy` hook and its own target; an
     `ssh` to a host name you derived yourself can reach a different user or address, and
     reports a failure (or a success) that is not the hook's.
   - **escalate** — write an ESCALATED finding describing the loop, set state to `draft`, then close the gate.
   - **stop** — leave the gate open and say so. It stays parked.

### `production-push`

An unattended `/lv-deploy` finished promoting `release` to `main` locally, and holds no standing `production-push` grant, so it is asking whether to push `main` to origin. The deploy itself is **done** — the suite passed on `main` before this gate could open. The only question is the push, which is what reaches users.

1. Show what the push sends and what it triggers:
   ```bash
   git fetch origin main
   git log --oneline origin/main..main | head -20; git rev-list --count origin/main..main
   scripts/lv-exec.sh lv-batch-plans.sh origin/main main
   ```
   Take the plans from `BATCH_SUMMARY=`, not from the commit list: a plan's spec commits land
   before its code does (a client's LVI-064). If the question disagrees with it, say so before asking.
   Name what `main` triggers (the gate's question says; `.github/workflows/*.yml` confirms). Ask the plain question: "push `main` <sha> to origin?"
2. **You do not push here.** Close with the answer and `--decision` — the next dispatch reads it back with `lv-promote-approval.sh push` and pushes that exact tip:
   ```bash
   scripts/lv-exec.sh lv-gate-close.sh DEPLOY "approved — <what they said>" --decision approve
   scripts/lv-exec.sh lv-gate-close.sh DEPLOY "declined — <why>"          --decision reject
   ```
   A `reject` leaves `main` unpushed and stops `DEPLOY` being dispatched until `main` moves. Exit 5 ("batch has moved") means `main` has a new tip — re-derive it and follow the `--batch-moved-ok` rule in the next section.
3. Check the daemon exactly as the next section's table says — exit `0`, it pushes on its next sweep; exit `1`, tell them to run `/lv-deploy`, which skips straight to the push.

If the artifact is instead parked on a **`stuck`** gate that says *"nothing was pushed to origin/main"*, it is this same situation from before the `production-push` gate existed (coordinator WFI-008): the promotion finished and every retry stopped at the push. Close the stuck gate (`--decision approve` is not needed there; the resolution says the deploy completed and the push is being asked for) and the next dispatch opens `production-push` for them to answer.

### `release-approval` / `deploy-approval` / `deploy-deferred-criteria`

An unattended `/lv-release` or `/lv-deploy` reached its promotion prompt with nobody to prompt, asked `lv-autonomy.sh`, and was told no. The question holds the commit list; read it out.

`deploy-deferred-criteria` is the same shape one step earlier: `/lv-deploy` step 4a found criteria the plans in the batch shipped without (`external`/`soak`/`unbuilt`). Everything below applies to it unchanged — including `--decision`, without which the next dispatch re-runs the check and re-asks. Read `scripts/lv-exec.sh lv-deferred-check.sh --range origin/main..origin/release` out with the commit list — `--range` derives the batch from the commits themselves, so it is never the question's list — and **re-derive it after a fetch rather than trusting the question's**: client-a WFI-260 had this gate open at 15:15 quoting 91 commits, and PR #214 merged into `origin/release` two minutes later, putting two plans in the batch whose deferred criteria the question never showed.

1. Show the commits and ask the plain question — "promote these to `release`?" / "…to `main`?"

   **If you check the gate's list against the repository, fetch first and compare against the
   remote ref** — never a bare local `release` or `main`:
   ```bash
   git fetch origin release main
   git log origin/release..develop --oneline   # release-approval
   git log origin/main..origin/release --oneline   # deploy-approval
   ```
   `release` and `main` live in pinned, long-lived worktrees this session never touches, so their
   local refs are routinely behind whatever the last `/lv-release` or `/lv-deploy` pushed. client-b
   WFI-003 was filed as a harness bug — "the gate listed 10 commits, `git log release..develop`
   shows 145, plans are missing from the promotion" — off a stale local `release`; against
   `origin/release` the gate's list was exactly right, and WFI-004 withdrew it. A gate's list
   disagreeing with a local range is first evidence of a stale ref, not of a broken gate.
2. **You do not promote anything here.** Close the gate with the answer as the resolution **and
   with `--decision`** — the flag is what the next unattended run reads, and the resolution text
   is not:
   ```bash
   scripts/lv-exec.sh lv-gate-close.sh RELEASE "approved — <what they said>" --decision approve
   scripts/lv-exec.sh lv-gate-close.sh DEPLOY  "declined — <why>"          --decision reject
   ```
   **Never omit `--decision` on these three gates.** An approval recorded only as prose authorizes
   nothing: client-b WFI-005 had a human approve the same release twice here, and both times the
   daemon's next `/lv-release` asked `lv-autonomy.sh` (which knows only about standing grants),
   was told no, and re-opened the gate it had just been let through — each re-opening quoting a
   longer commit list, so dedup saw a fresh question every time. `--decision approve` records the
   answer against the commit set it was given for, and `lv-promote-approval.sh` is what the next
   run reads it back with. `lv-gate-close.sh` warns on stderr when one of these closes without it.

   The approval covers **that batch**. If more commits land on `develop` (or `release`) before the
   promotion runs, the gate re-opens by design — the human is being asked about new work, not
   asked again about work they already cleared.

   **Exit 5 — "refusing to record an approval for a batch that has moved."** The ref moved between
   the question being asked and the answer being given, so recording it would put a dead approval
   in the ledger that the next worker silently discards. Do not retry the same close. Re-derive
   the batch from the remote refs (step 1's fetch), show the human what is *actually* there, and
   only then:
   ```bash
   scripts/lv-exec.sh lv-gate-close.sh DEPLOY "approved — <what they said, naming the re-derived batch>" \
     --decision approve --batch-moved-ok
   ```
   `--batch-moved-ok` says "I looked at the current tip and this answer is about that". It is not
   a retry flag. If the human's answer would change with the extra commits, ask them again instead.

   client-a WFI-264 is what this exists for: a `deploy-deferred-criteria` gate opened against an
   origin/release ref four hours stale, a human approved it, the deploy fetched, the tip mismatched,
   and the identical question re-opened 41 seconds later — indistinguishable to them from the
   by-design case above. They answered the same question twice. Gates now fetch before stamping the
   tip, so this should be rare; when it does happen it is now loud and it happens while you are
   still standing there.

   Then check whether a daemon is live before saying what happens next:
   ```bash
   scripts/lv-exec.sh lv-orchestrate.sh --daemon-status
   ```
   | Exit | Tell the user |
   |-|-|
   | `0` | Nothing to do — the daemon will dispatch it on its next sweep. **Do not also tell them to run `/lv-release`/`/lv-deploy` by hand**: it would race the daemon for the `RELEASE`/`DEPLOY` claim and lose, since the daemon sweeps within seconds of a gate closing (client-c WFI-033). |
   | `1` | Run `/lv-release` or `/lv-deploy` themselves — nothing else will pick this up. |

   This skill drains queues; it does not run releases either way.
3. If the gate's question carries `lv-autonomy.sh` stderr, the project's grant is **malformed** — that is a broken config, not a refusal. Show the problems verbatim and offer to fix `levain.yml`.

**If the user says "stop asking me — you're authorized from now on", that is a real answer and it has a home.** Do not accept it as conversation; it dies at the session boundary, which is the whole of WFI-159. Write it down:

```yaml
orchestrator:
  autonomy:
    # <one line: who decided this, and on what basis>
    mode: standing
    granted_by: "<their name, as they give it>"
    granted_on: <today, YYYY-MM-DD>
    expires_on: <a date they choose — required, and short by default>
    max_per_day: 4
    standing_for:
      - release        # only the actions they actually named
```

Then confirm it parses, and show them what it now covers:

```bash
scripts/lv-exec.sh lv-autonomy.sh --show
```

Three rules on writing one, all of them the difference between a record and a rubber stamp:

- **Only the actions they named.** "I authorize deployments" is `deploy`. It is not `production-push`; ask separately, because that one is already live for users when it lands.
- **`expires_on` is theirs to pick and is not optional.** Offer a default of a month and say you are doing so. A grant that cannot expire outlives the situation that justified it.
- **The comment line is the point.** Every other autonomy setting in that file carries a dated justification; this one is the most consequential and gets the same. Write what they were trying to achieve, not "user approved".

Never write a grant the user did not ask for, never widen one to save a future round trip, and never set `mode: standing` with an empty `standing_for` — `lv-autonomy.sh` rejects it, correctly, as a grant that authorizes nothing.

**A thing the user said to you is not a grant.** "Process them all", "go ahead", "yes to everything" — these tell *you*, in this conversation, how to work the queue in front of you. They authorize nothing outside it and they expire when the conversation does. client-a's WFI-227: a worker took "process them all" as standing authority, closed a `spec-approval` gate on its own recognisance, and had an implementer running by the time the human answered the same question three minutes later in `/lv-attend`. The resolution it wrote said so out loud — "approved by the assistant … not by Marc" — and nothing read it.

The only durable authorization is the one in `levain.yml`, which is why this section exists at all (WFI-159). If a conversational instruction sounds like it should outlive the session, that is the moment to offer to write it down — with an author, a date and an expiry — not to act as though it already had been. And `spec-approval` and `manual-test` can never be written down there; `lv-gate-close.sh` refuses an unattended close of any gate without a checked `--basis`, so the harness now stops this rather than trusting it.

### `deploy-suite-red`

Not an approval question, and there is no answer here that promotes anything. `/lv-deploy` merged
this exact `release` tip into `main`, ran the whole suite, and it failed; step 2b is refusing to
spend the suite again on a tree that cannot have changed. Read the failing test out of the question
(and `MEMO_LOG=` for the full output), then route it like any other defect:

- **There is no plan or bug for it** — file one: `/lv-bug` it, or `scripts/lv-exec.sh lv-bug-new.sh
  "<failing test>: <what it asserts vs. what happens>" --severity High --source agent:lv-deploy`.
  The fix goes through the pipeline onto a feature branch like anything else. **Never fix it by
  hand on `release`.**
- **It is already in flight** — say which plan, and leave the gate closed with that as the
  resolution. The memo clears itself when the fix lands: anything merged into `release` moves the
  tip, and the memo is keyed to the tip.

The usual cause is a semantic merge break — two plans green in their own worktrees, broken
together — which `/lv-test`'s post-merge check now runs the full suite to catch at the plan that
caused it (`postMergeCheck:`). A `deploy-suite-red` gate on a project with `postMergeCheck: build`
is first evidence that the setting is costing more than it saves.

### `needs-input` (or any gate name not listed above)

Display the question verbatim, get the answer, apply it, close the gate with the answer as the resolution. If applying it means writing code, route to `/lv-implement` — never edit source here.

**If applying the answer means a replan, close this gate FIRST.** An artifact parks on one question at a time — gates are stored one file per artifact — so a `/lv-spec` replan reaching its own `spec-approval` gate while this one is still open is refused (`lv-gate-open.sh`, exit 5). It used to be worse than refused: the second open silently destroyed this question, and closing `needs-input` by name afterwards filed its resolution against the *replan's* question, publishing a decision of record nobody had made. client-b WFI-025, with `lv-list-gates.sh` reporting `GATES: 0` over a plan carrying two unanswered questions.

So for this one shape, the answer has landed the moment it is recorded and the replan is what it *authorizes*, not part of it:

```bash
scripts/lv-exec.sh lv-gate-close.sh <PLN-ID> "<the answer, and that it sends the plan back to spec>" --only needs-input
# …then hand off to /lv-spec, which opens its own gate on the replanned plan
```

**If applying the answer completes the plan, hold a claim across the close.** `lv-registry-update.sh` refuses `<state> → complete` while any question gate is open on the plan (a client's LVI-008), so this gate cannot close last here: its close is a precondition of the transition, exactly as with `spec-approval`. Take the claim first and let it cover the gap — claim, close, transition, unclaim — and run them one at a time, stopping at the first that fails (a `lv-claim.sh` exit 2 means a live worker holds the plan: do not close, transition or unclaim; see the `spec-approval` row). A client's PLN-034 hit the refusal following the close-last order (LVI-048).

```bash
scripts/lv-exec.sh lv-claim.sh <plan-name>
scripts/lv-exec.sh lv-gate-close.sh <PLN-ID> "<the answer, and that it completes the plan>" --only needs-input
scripts/lv-exec.sh lv-registry-update.sh <PLN-ID> <from-state> complete --commit "<message>" --add <the plan files the answer changed>
scripts/lv-exec.sh lv-unclaim.sh <plan-name>
```

**If the answer is to hold the plan until another plan lands, say so with `--hold-until`.** The close writes that plan into this one's Deps, and the dispatcher does not send verify or test back to a plan whose Deps are not complete. Without it, the answer lives only in prose that no list script reads, and the plan is dispatched again into the question it just answered: a client's PLN-143 asked and answered "hold until PLN-144 lands" three times in four minutes (LVI-064).

```bash
scripts/lv-exec.sh lv-gate-close.sh <PLN-ID> "<the answer>" --only needs-input --hold-until <PLN-ID it waits on>
```

**When the answer is that the operator releases or deploys X first, pass `--hold-until PLN-X@main`.** Plain `PLN-X` is met as soon as X is `complete`, which is before the release. With `@main` the plan is not dispatched in any state, `draft` included, until X's work is on main, and the queue shows the release as what it waits on. A client's PLN-173 was re-dispatched to `/lv-spec` on every sweep because that answer was recorded only in prose (LVI-039).

Everywhere else in this skill the gate still closes last.

**If the answer disposes of a bug, use the scripted close.** A `needs-input` gate often resolves as "this bug is a duplicate", "this one is already fixed", or "we are not fixing this", and each has a verb — none of them needs a plan, and none of them should be a hand-edit plus a `git mv`:

```bash
scripts/lv-exec.sh lv-bug-close.sh BUG-NNN --duplicate-of <BRF-NNN|BUG-NNN|PLN-NNN> [--note "<...>"]
scripts/lv-exec.sh lv-bug-close.sh BUG-NNN --superseded-by <BRF-NNN|BUG-NNN|PLN-NNN> [--note "<...>"]
scripts/lv-exec.sh lv-bug-close.sh BUG-NNN --fixed-in <sha> [--note "<what and why>"]
scripts/lv-exec.sh lv-bug-close.sh BUG-NNN --wont-fix --note "<why not>"
```

**`--duplicate-of` and `--superseded-by` are opposite relations — pick the true one.** A
duplicate says "this was already filed over there". Superseded says "this was read, and the work
it asked for now lives over there" — the ordinary outcome when a `needs-input` answer folds a
bug into a brief. client-b BUG-007 and BUG-008 became BRF-010, and closing them as duplicates
of it put the arrow backwards in the ledger and in the commit subject, the one record a later
reader of `bugs/closed/` actually sees (WFI-008).

All of them find the bug in `bugs/open/` as readily as `bugs/triaged/`, write the real reason rather than a plan that does not exist, and commit both sides of the rename themselves. client-a's WFI-226 closed a duplicate by hand because the two-argument `<bug-id> <plan-name>` form was the only one it knew about — the close was correct in content and invisible to everything that reads a scripted close.

## After each gate

Scoped to one artifact: see [One artifact](#one-artifact) — stop after it. Otherwise say what's left: "<project>: N gates remaining." If the user chose `all`, go straight to the next one without re-asking.

When the queue is empty: "Queue clear. The daemon will pick these up on its next sweep." If the daemon isn't running (check `/lv-tray`), mention that too.

**Pre-launch, the queue is short on purpose** — question gates were answered by the workers' recommendations and eyes criteria went to post-ship checklists (a client's LVI-034). End by showing what is owed at the end state:
```bash
scripts/lv-exec.sh lv-end-state.sh --count
```
When it is not all zeros, offer `scripts/lv-exec.sh lv-end-state.sh` and walk it with the user against the running app: a decision they disagree with becomes a directive or a bug, a checklist item that holds is ticked in its plan.md, one that does not is a `/lv-bug` naming the plan. `REGRESSION=1` means the project runs `testMode: relaxed` and the release tip has no green full regression. It blocks nothing today, but one is owed before `live_from` is set: say so, and offer `scripts/lv-exec.sh lv-regress.sh`, which runs it in the background.

## Rules

- **Never edit source code.** You route to `/lv-implement`; you do not fix.
- **Never approve, pass, or reject on the user's behalf.** Every gate exists precisely because a machine shouldn't decide it. If the user is vague, ask again rather than picking.
- **Never close a gate you did not resolve.** An unresolved gate that's been closed silently re-enters the pipeline.
- **The resolution text describes the decision just made.** It is written to an append-only ledger and read later by whoever reconstructs who approved what. Copying an earlier outcome into it fabricates a record (WFI-100); if nothing was decided this cycle, say that.
- Hand real work to the skill that owns it (`/lv-spec`, `/lv-test`, `/lv-implement`) instead of reimplementing their exit paths here.

## When the workflow misbehaves

If the harness does something its own documentation does not describe — a `lv-*` script erroring unexpectedly, an instruction here referencing something that does not exist, the registry contradicting the worktree — record it, then carry on:

```bash
scripts/lv-exec.sh lv-issue.sh --source lv-attend \
  --expected "<what should have happened>" \
  --actual   "<what happened, verbatim>" \
  --context  "<plan id, branch, state>"
```

These are swept into the Levain library and fixed upstream, so one report fixes it for every project. **Not** for application build/test failures or plan findings — those are normal work, not harness faults. Filing never justifies abandoning the run; work around it if you can and say so in `--notes`.

## Usage

```text
/lv-attend              drain every waiting gate, oldest first
/lv-attend <ID>         work only that artifact's gate (PLN-NNN, BUG-NNN, BRF-NNN, RELEASE, DEPLOY)
```
