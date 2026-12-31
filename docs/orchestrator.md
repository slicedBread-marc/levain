# Orchestrator

The pipeline had a complete state machine and no dispatcher. Every transition
needed a human to notice it and trigger the next skill — four terminals, constant
attention, and the whole board held in your head.

The orchestrator is the dispatcher. It watches `plans/REGISTRY.md` and launches
unattended workers by state, so the only thing left for a human is the set of
decisions a machine shouldn't make.

## Design

```
                    ┌─ lv-orchestrate.sh ─┐
   post-commit ────▶│  --sweep  (one pass)│──▶ lv-spawn.sh <role> <artifact>
   (low-latency     │  --daemon (loop)    │      └─ claude -p --model <tier>
    nudge)          │  <ID>     (drive-1) │         LV_UNATTENDED=1
                    └──────────┬──────────┘
                               │ reads                 writes
              lv-list-*.sh ────┘                 .claude/orchestrator/
              gates, claims, deps                  gates/  logs/  events.log
```

Three properties worth stating, because they're the reason it's cheap and safe:

1. **Routing is pure bash.** State → role is a table lookup. The orchestrator
   never calls a model; only workers cost tokens, each on its cheapest
   sufficient tier.
2. **Eligibility is not reimplemented.** The existing `lv-list-*.sh` scripts
   (spec'd in [eligibility.md](eligibility.md)) remain the single source of truth
   for what's actionable. The dispatcher parses them and adds skip rules.
3. **One spawn path.** The post-commit hook and the daemon both call
   `lv-spawn.sh`, so the pidfile guard lives in one place and they cannot
   double-launch a plan.

## Roles and tiers

| State | Role | Default model | Why |
|-|-|-|-|
| `draft`, open bugs, decided briefs | spec | opus | Planning is where judgment lives |
| `ready` with unchecked `Deps` | consistency | sonnet | Nothing else reads across plans |
| `ready`, `active` | implement | sonnet | Bulk of the work |
| `verify` | verify | sonnet | Already autonomous before this existed |
| `testing` | test | haiku | `accept:auto` — the suite and the headless criteria; asks no one |
| `accept` | — (blocked-on-human) | — | `accept:manual` — never dispatched; the operator runs `/lv-accept` |
| — (`release` has commits `main` doesn't) | release | haiku | Merge/E2E, no judgment once authorized |
| — (`main` has commits `release` doesn't) | deploy | haiku | Promotion, no judgment once authorized |
| — (an audit is due: every `security.auditEveryDays`, default 30; once in the 14 days before `live_from`; or `lv-orchestrate.sh --security-audit`) | security-audit | opus (`securityAudit`) | A whole-project review per-plan review cannot do. Writes only bugs (`--source agent:security-review`, after grepping `bugs/` for a match) and `plans/security-audits/YYYY-MM-DD.md`; never source. Production gets passive GETs only. One run per window, under the spawn budget; daemon only (a client's LVI-080) |
| — (a bug filed with `--regresses PLN-NNN` has no `escape.md`) | escape-review | sonnet (`escapeReview`) | Which stage — spec, verify, test, catalogue or none-foreseeable — should have caught the escaped bug, and the change that would have. Writes only `escape.md`; `lv-escape.sh --file` files an lv-issue (or names the open one that covers it). Beside the bug's fix, never blocking it; concurrency 1; daemon only (a client's LVI-082) |

Sweep order is **release → deploy → verify → test → consistency → implement →
spec → security-audit → escape-review**: drain the furthest-along work first so WIP doesn't pile up behind
freshly specced plans, and release/deploy are logically past `complete` — a
plan can finish and be promoted within the same sweep. `consistency` sits
immediately ahead of `implement`, and a plan still owing a pass is filtered out
of the implement candidates — a cross-plan contradiction caught while both
plans are still documents is an amendment; caught after one is built, it is a
migration.

`release` and `deploy` aren't plans — there is no REGISTRY row keyed by
number, just a singleton fixed id (`RELEASE`/`DEPLOY`, capped at 1 in flight
each) whose eligibility comes from `lv-list-release.sh`/`lv-list-deploy.sh`
diffing branches directly (see [`eligibility.md`](eligibility.md)). Dispatch
is unconditional the moment there's something to promote — **authorization is
not**: the spawned `/lv-release`/`/lv-deploy` worker still checks
`lv-autonomy.sh` itself and opens a `release-approval`/`deploy-approval` gate
if nothing covers it (see [`autonomy.md`](autonomy.md)). The dispatcher never
consults a grant; it only decides "is there a diff to look at."

`progress_sig()` (the attempt-budget loop breaker, below) needs a real case
for these two ids rather than its normal registry-row read, which doesn't
exist for them: it reads the relevant branch's tip instead, so the signature
only changes on an actual successful promotion. Skipping this case would mean
the signature never changes between dispatches, and three lifetime release
attempts — successes included — would permanently trip `stuck`.

**The ref it reads is the PUSHED one** — `origin/release` / `origin/main`,
falling back to the local ref only where no remote-tracking ref exists at all.
The local ref is not a promotion signal: `/lv-release` fast-forwards local
`release` onto develop at step 6 and only finds out at step 7 that the suite
failed, and when the rollback then refuses (refs diverged, worktree dirty) the
local ref stays ahead for a run that promoted nothing. client-a's WFI-254:
two runs each reported *"Critical: … Do NOT deploy. The local release branch is
now ahead with untested commits"*, each was logged here as forward progress,
and each reset the budget and spawned the next release worker — three in total,
spending 3 of a 4/day standing grant on the exact repetition the budget exists
to stop. Only `git push` moves a remote-tracking ref, and both skills push only
after their tests pass, so `origin/<branch>` means *this promotion happened*.
Reading it can only under-report progress (an unfetched push by someone else),
and under-reporting parks a `stuck` gate for a human — the safe direction.

### The consistency pass

Every review in the pipeline is scoped to one plan, so two plans can each be
correct alone and contradict each other. One program specified a forward-paging
list API in PLN-003 while PLN-007 needed to page backward; both reviews passed on
the point, and it surfaced only because an attending human happened to hold both
plans at once. The same missing-provisioning-path defect appeared independently
in 7 of 16 plans — a pattern no per-plan reviewer is scoped to see.

`lv-consistency` reads a plan plus its full dependency closure and checks only
inter-plan claims: consumed APIs exist with the assumed shape, required entities
have a provisioning path somewhere, no two plans define the same artifact
incompatibly, and no dependency's prohibition has outlived its purpose to the
point of making a downstream plan unbuildable. Findings against an **unbuilt** dependency become amendments to it;
findings against a **built** one open a `consistency-migration` gate.

It writes `## Consistency` into the plan, which is the done-marker
`lv-list-consistency.sh` reads — so it runs once per plan, not once per sweep.
Turn it off with `orchestrator.consistency_pass: false`, but read the note under
`specApproval` first: it is the compensating control for verdict-mode spec
approval.

## Skip rules

An artifact is not dispatched when any of these hold:

| Condition | Detected by |
|-|-|
| A gate is open on it | `lv-list-gates.sh <ID>` |
| Another session holds its claim | `claims/<NNN>/.wf-claim` (via the list scripts) |
| Its deps are not `complete` | `PLAN_BLOCKED` / list-script `blocked` rows |
| Its Deps name `PLN-X@main` and PLN-X's work is not on main (every role but consistency) | `wf_main_holds`; the missing release is listed by `lv-list-gates.sh` as `release-wait` / `deploy-wait` |
| Its role is at `max_concurrent` | live pidfiles under `.claude/orchestrator/logs/` |
| It's over `max_attempts_per_plan` | `.claude/orchestrator/attempts/<ID>.<role>` (a launch that never reached a session is refunded there — see *A launch is not a run*) |
| The hourly spawn budget is spent | `.claude/orchestrator/spawns-<YYYYMMDDHH>` |
| It still owes a consistency pass (implement only) | `lv-list-consistency.sh` |

And nothing at all is dispatched when the whole sweep is disqualified:

| Condition | Detected by |
|-|-|
| The main worktree is not on `develop` | `checkout_available()` in `lv-orchestrate.sh` |

### The registry is a file, and only develop's copy is the state machine

`plans/REGISTRY.md` is tracked on `develop`. Every other branch carries its own
older copy — whatever it last merged. So when the shared main worktree is
checked out anywhere else, the dispatcher is not reading the state machine; it
is reading a snapshot of it.

client-a's WFI-135 is what that costs. An interactive `/lv-release` checked
out `release`, where PLN-051 still read `active` while develop had it
`complete`. Within three minutes the daemon dispatched two unattended
`lv-implement` workers at a finished plan. Nothing raced — the registry was
moved out from under the dispatcher by a documented step of another skill, and
every plan whose state had advanced since the last release sync was exposed the
same way, for as long as the checkout stayed off develop.

`release` and `main` used to be on the allow-list, on the reasoning that a
release or a deploy legitimately parks the root there. It does — and that is
precisely when the registry is wrong. So the rule is now "is this develop?",
with one exception: before `develop` exists there is no other copy to be stale
against, so a greenfield client dispatches from whatever branch it has.

**As of the release/deploy worktree pin, neither skill parks the shared
checkout here at all anymore** — `/lv-release` and `/lv-deploy` each pin their
branch to its own persistent worktree (`release-branches/release`,
`release-branches/main`) instead of borrowing this one. See
[`docs/release-worktrees.md`](release-worktrees.md). This skip rule stays as a
guard against whatever it was originally built for beyond those two skills — a
human parking the shared worktree on `release`/`main`/some other branch by
hand — but a release or a deploy no longer trips it, and the pause it causes
is no longer a documented, expected cost of either.

The pause is latched, self-clearing and loud: the sweep prints which branch it
is standing on and why, and the next sweep after the checkout returns to
develop dispatches normally.

### Claims name the worker, and the worker knows it

The dispatcher claims an artifact *before* launching the worker, stamping the
worker's PID on `.wf-claim` — the claim belongs to whoever hands out the work,
or two workers start inside the window between "the dispatcher decided this was
free" and "the worker said so" (WFI-067).

That makes "another session holds the claim" ambiguous from inside the worker,
and the ambiguity was expensive: a dispatched `lv-test` read the claim taken out
*for it*, reported a human who did not exist, and exited in 15 seconds. Every
plan reaching `testing` under the daemon parked as `stuck` after three such
no-op dispatches (WFI-073, WFI-075), and the same confusion told an explicitly
dispatched implementer its own plan was `processing` (WFI-076).

So ownership is now answerable. `lv-spawn.sh` exports `LV_CLAIM_PID` into the
worker's environment, and `wf_claim_mine` also accepts a claim whose PID is an
ancestor of the asking process, or one naming the asking session directly —
which covers the foreground spawn path, a caller that lost the environment, and
a caller whose ancestry chain is broken by a sandbox wrapper. `lv-claim.sh
--if-free` refreshes a claim it recognises as its own and exits 0; exit 2 now
means, and only means, somebody else. An attended session's claim names that
session, which is never an ancestor of a different one, so a human mid-test is
still protected.

**Both forms respect a live claim, as of v6.6.** `--if-free` used to be the flag
that stood down and the bare form the one that ignored a claim — and the skills
present the bare form as the *attended* default, which is backwards: the
attended caller is the one whose sessions the unattended workers are meant to
stay out of. An attended `/lv-spec` overwrote the dispatcher's claim for a live
`lv-test` worker mid-run and printed "Claimed PLN-059" (WFI-146). Now both forms
exit 2 against another live session, and taking a claim on purpose is
`--steal` — which says whose it was and writes a `claim-steal` event. Prefer it
over `lv-unclaim.sh` + `lv-claim.sh`: unclaiming is also a *trigger*, and flushes
any spawn the daemon deferred behind that claim.

**The claim also carries the state precondition, as of v6.15.** A dispatch is a
statement about the registry at the moment it was read, and the worker acts on
it some time later; nothing re-checked in between. A `lv-verify` worker was
handed PLN-078 whose verify, human test, PR merge and bug close were all already
committed — it stood down by judgement, but a verify that runs to completion
routes on its findings, and routing a `complete` plan sends it back to `testing`
(WFI-153). So every dispatched role now claims with the states it can actually
work — `--state verify`, `--state testing`, `--state ready,active`, `--state
ready` — and `lv-claim.sh` exits **3**, claiming nothing, when the plan has moved
on. The check is skipped when no `PLN` row exists for that number, so a spec
worker claiming `BUG-096` before the plan exists is unaffected.

### Which PID a claim records

A claim is only worth what its PID outlives. `wf_session_pid` records, in order:
`$LV_SESSION_PID` if a caller set it, then `$CLAUDE_PID` — the agent session's
own process — and only then falls back to walking up the process tree to the
first non-shell ancestor.

The walk is last because it is a guess, and it guesses wrong wherever something
that is not a shell sits between the script and the session. A sandboxed tool
call inserts exactly that, so the walk stopped on a wrapper that died with the
call and **every attended claim read as stale**. client-a's WFI-102: the
daemon dispatched an unattended `lv-test` onto a plan a human was mid-test on,
and that worker's container cleanup destroyed the container the attended session
was testing in and blanked `test-progress.md`. `$CLAUDE_PID` lives exactly as
long as the session that took the claim, which is the lifetime a claim means.

### A claim keys on the number, not on the folder

Claims live at `.claude/orchestrator/claims/<NNN>/.wf-claim`, keyed on the
artifact **number** — the same identity `lv-spawn.sh`'s already-running pidfile
guard uses, and the only one the work actually keeps: the counter is global and
one piece of work carries two names through spec (`BUG-022 → PLN-022`,
`BRF-002 → PLN-002`).

They used to live at `plans/<PLN-NNN-slug>/.wf-claim`, which ties the claim to a
folder the work does not have yet. A spec worker dispatched onto a brief creates
that folder — so `lv-spawn.sh` skipped the claim entirely and `lv-claim.sh
BRF-002 --if-free` exited 1 with "plan directory not found". Every brief- and
bug-sourced spec run was unclaimed from spawn until it happened to `mkdir`, and
two workers inside that window both pass `--if-free` (client-c WFI-004).
`lv-list-specable.sh` now filters bugs and briefs on the claim too; before, it
offered them unconditionally because there was no folder to check.

A pre-v5.6 claim left in a plan folder is still honoured (`wf_claim_held`) and
adopted into the new location on the next `lv-claim.sh`, so an upgrade mid-flight
does not read a live worker's claim as absent.

### A claim is enforced at the write, not only at the dispatch

`lv-guard-write.sh` runs as a `PreToolUse` hook on `Edit|Write|NotebookEdit`. It
maps the target path to an artifact — any `PLN-NNN` / `BUG-NNN` / `BRF-NNN` in
the path, which covers `plans/`, `bugs/`, `briefs/` and `feature-branches/`
alike — and exits **2** when a *different* live session holds that artifact's
claim, naming `lv-claim.sh <id> --steal` as the one way through.

Until v6.9 the claim was read only at dispatch, by `lv-spawn.sh` and three list
scripts. That answers "should I launch a worker onto this?" and never "may I
write this file?", so it stopped a second worker being *started* and guarded
nothing already *running*. The two sessions that collide most are the daemon's
worker and an attended session that never claimed at all — and no amount of
skill instruction reaches the second one, because the session that most needs
the rule is the one that did not read it. The machine about to write the file is
the only thing positioned to check.

**It is not a lock, and `lv-lock.sh` cannot be one here.** That library is a real
mutex, but its lifetime is one process: it ends with `trap wf_lock_release_all
EXIT`, and its re-entrancy rides on an exported `LV_LOCK_HELD_<NAME>`. Every
agent Bash call is a fresh shell, so a session cannot hold one across two tool
calls. It protects a script's critical section — a REGISTRY row rewrite — and
nothing longer. The claim is the only primitive with a session's lifetime, which
is why enforcement was built on it rather than beside it.

**The guard fails open, deliberately.** It runs before every `Edit` and `Write`
in the repo, and one that failed closed on its own bugs would brick the editor
for the whole project — a far worse outcome than the collision it prevents. Only
a positively identified foreign live claim exits 2. No artifact in the path
(`plans/REGISTRY.md` among them, which is shared by design and has the
`registry` lock instead), no claim, an expired or dead-owner claim, an
unreadable payload, no `python3`, not a repo: every one of those allows the
write silently. Ownership uses `wf_claim_mine`, the same test `lv-claim.sh` and
`lv-spawn.sh` use — reading a claim taken out on the worker's own behalf as
somebody else's is what parked every plan that reached testing (WFI-073/075),
and in the guard it would block a session's own edits.

The installed hook deliberately does **not** carry the `2>/dev/null || true`
suffix the rehydration hooks wear. `|| true` rewrites every exit to 0, and exit
2 is the entire mechanism; a guard wearing it would report the collision and
permit the write anyway, which is worse than no guard because it reads as
protection. A missing harness is tolerated by testing for `lv-exec.sh` up front
instead, which leaves the exit status alone.

The attempt budget is the loop breaker. A plan bouncing `active ⇄ verify`
forever burns tokens silently; after N implement spawns it parks as a `stuck`
gate instead of retrying.

### Resume is not retry

The budget counts worker **launches**, which for a while made it useless: a clean
resume of an 11-step plan spent the same budget as a genuine `active ⇄ verify`
thrash, so long plans parked as `stuck` with nothing wrong and the only
workaround was raising the cap until the loop breaker no longer broke loops.
Nothing recorded forward progress — `lv-implement` kept `progress.md`'s Log
current but never ticked its Steps checklist, which read *1 of 11* while the
branch sat at step 9.

Both halves are fixed together:

- `lv-progress-tick.sh` ticks the checklist and writes the Log line in one call,
  and `lv-implement` calls it on every step commit.
- The dispatcher records a progress signature per plan —
  `<state>:<ticked>/<total>:<consistency-pending>` — and **resets the attempt
  budget whenever it changes.**

So `max_attempts_per_plan: 3` now means what it claims: three launches with *no
forward progress*. If a plan still parks mid-build, the implementer is not
calling `lv-progress-tick.sh`; raising the cap hides that rather than fixing it.

### A launch is not a run

The budget is charged at spawn, which is right for what it measures — but a
charge at spawn assumes the worker it launched got a session. Two ways it does
not, and each is handled at the only point that can see it:

| It died | Who notices | How |
|-|-|-|
| before `bash -c` ran | `lv-spawn.sh`, at launch | a started-marker the wrapper writes as its first act. Absent → exit 3, no attempt, `launch-fails` bumped (WFI-231, WFI-232) |
| after `bash -c`, before a session | `lv-attempt-refund.sh`, in the worker's exit clause | the marker exists, so the launch looked healthy. The log is what tells: a transient transport failure and nothing else in it → the attempt is given back |

The second is client-d's WFI-016. Three consistency launches for PLN-016, a
minute apart, each produced a 161-byte log holding one line — `API Error: 500
Internal server error` — and each was charged. `attempts/PLN-016.consistency`
reached 3 and a `stuck` gate opened asserting consistency had run three times
with no forward progress. It had not run once.

The refund is deliberately narrow, because a worker that ran and failed
*legitimately* must keep its attempt — that is the budget working. It requires
a non-zero exit **and** a log small enough to prove no session happened **and**
a transient transport error in it. A model's own refusal, a bad prompt, a usage
error: all real runs with real answers, all charged.

Two more endings are refunded, and they also hold the whole daemon, because the
next worker on any artifact would end the same way. An expired login holds
dispatch until somebody signs in (`auth-hold`). The account's usage limit holds
it for 20 minutes, then the next sweep tries again (`limit-hold`; a client's
LVI-048). The reset time claude prints is not used: the limit can be lifted
sooner. The usage hold is machine-wide too, because every daemon on a machine
runs under the same login: the same line goes to `~/.cache/levain/limit-hold`,
and each daemon copies it into its own on its next sweep (the coordinator's
LVI-106). To resume at once, delete that file and each project's
`.claude/orchestrator/limit-hold`. The board shows `LOGIN` or `LIMIT`.

## Machine-wide worker slots

`max_concurrent` caps one project's workers. Each worker also holds one of the
machine's worker slots (the coordinator's LVI-106), shared by every project on
the machine like the suite slots, so fifteen daemons cannot start a hundred
sessions between them. `lv-spawn.sh` takes the slot and the worker holds it by
its pid until it ends.

| Setting | Where | Default |
|-|-|-|
| `orchestrator.machineWorkers` | the operator's `~/.config/levain/config.yml` | max(4, cores / 2) |
| `orchestrator.maxLoad` | the operator's `~/.config/levain/config.yml` | none: past this 1-minute load, no worker or suite starts beside another |
| `LV_MACHINE_WORKERS` | one shell | — |

A spawn never waits for a slot. With none free, `lv-spawn.sh` exits 4, the
sweep logs it once and dispatches nothing more, and the next sweep tries
again. No attempt is charged. A deploy or release that finds the machine full
leaves a waiting mark, and for five minutes no other project's lower-priority
spawn takes a freed slot ahead of it. A person's `--foreground` run goes ahead
without a slot, with a warning. `/lv-tray` lists the slots held under MACHINE.

## The project order

Every project on a machine shares its full-suite slots. By default they are served deploy first, then
release, then in the order asked. A person can rank the projects instead (the coordinator's LVI-117): `o` on
the rack, or `lv-order.sh`.

| | |
|-|-|
| `lv-order.sh --top <project>` | that project becomes number 1; every project that was above it moves down one |
| `lv-order.sh --reset` | back to the owner's ranking (the `project-ranking` hook), else the registry's order |
| `lv-order.sh --boost <project> <ID>` | one plan or bug, with the unfinished work it depends on, ahead of every project until it is complete or abandoned; `--unboost` ends it early |
| `lv-order.sh --show`, `--queue` | the order, the boosts, what is waiting and what is held |
| `lv-order.sh --off` | no order: the default above |

- The order lives in `~/.config/levain/project-order` and boosts in `boosts` beside it. Only a person changes
  them; an unattended worker is refused. Until somebody picks, the order follows the owner's ranking.
- Runs already waiting follow a new order at once. A running suite is never stopped.
- Only a live project's deploy or release goes ahead of the order. A pre-launch project's follows it.
- While higher-ranked work is under way, everything ranked below it holds at most one full-suite slot between
  it. With one slot (`suite.slots: 1`) nothing is kept back.
- A run that has waited `suite.maxWaitHours` (4) goes to the front once.
- Specs and coding are not ranked. `max_concurrent`, the machine worker slots and `maxLoad` bound those.
- **Queued** clears by itself; **held** (`lv-direct.sh`) waits for somebody to release it. The rack shows them
  as separate rows.

## Follow-ups

"When this finishes, do that", queued at the coordinator (the coordinator's LVI-120): `f` on the rack, or
`lv-followup.sh`.

```bash
lv-followup.sh add "next project" --when group:shop:checkout --do "start-daemon billing"
lv-followup.sh add "why so slow"  --when deploy:shop --tell "Find out why the shop suite takes 20 minutes, and file what you find."
```

- **Events** are checked by script: `done:` plans or bugs, `clear:` the same but passing over any that wait for a
  person (at a gate, held, or behind one that is), so the next in line gets the spot, `group:`, `issue:`, `deploy:`, `after:` another
  follow-up, `at:` a time. Several `--when` must all hold.
- **Steps** (`--do`) are the overseer's own commands, run by script with no model: start or stop a daemon,
  release a hold, seal an intake group, boost a plan.
- **An instruction** (`--tell`) costs one unattended worker at the coordinator, under the permission baseline
  and a machine worker slot. It may look, start or stop a daemon and file tickets. Anything needing the owner's
  yes stops as "needs you" on the rack. `orchestrator.models.followup` picks its model (default opus).
- Only a person queues one; an unattended worker is refused.
- Each fires once. A failure is shown and waits for `run`. An event that can no longer happen asks.
- Its watcher needs no board open and ends when nothing is waiting. After a reboot, opening the rack restarts it.
- `deploy:` means the project's main branch moved, which comes just before the new version is serving.

## One dispatcher, watch-only

`lv-dispatch.sh trial` watches for 72 hours and **starts nothing** (the coordinator's LVI-118, step 1 of
[the proposal](proposals/global-coordinator.md)). Every minute it goes down the project order, asks each project whose
daemon is on what it would start (`--sweep --dry-run`), and writes down the first answer. The hours begin when two
projects are on. `lv-dispatch.sh report` sets its picks beside what the daemons really started: whose turn it was, who
took a slot ahead of a higher-ranked project, and any pick its own project never started, which must be explained
before a dispatcher starts anything. `status`, `once` and `stop` do what they say. Only a person starts or stops it.

## What runs cost

`p` on the rack, or `lv-resources.sh`: the machine now (CPU, load, memory, swap, disk, slots), what each
running job uses, and what each project's test runs have cost (the coordinator's LVI-119). Every finished
test run adds `SUITE_RAN`, `SUITE_CPU`, `SUITE_CPU_PEAK` and `SUITE_MEM_PEAK` to its receipt and a line to
`~/.cache/levain/usage.tsv`. `lv-resources.sh estimate <project> <scope>` is the 90th percentile of the last
20. Nothing is admitted on it yet: the slots and `maxLoad` still decide. CPU reads a little low and memory a
little high; the script's header says why.

## Gates

A gate is how an unattended worker says *"a human has to decide this"* without
hanging. Instead of asking a question it writes
`.claude/orchestrator/gates/<ID>.gate` and exits 0. The dispatcher skips gated
artifacts; `/lv-attend` drains the queue.

| Gate | Opened when |
|-|-|
| `spec-approval` | A spec is drafted **and reviewed**, under `specApproval.mode: gate` — writing and reviewing a spec unattended is fine, approving one is not. Also opened in `verdict` mode for plans tagged in `specApproval.gateTags`. The review always runs before the gate opens, in every mode: gating first meant a tagged plan got *less* automated scrutiny than an untagged one, and a human was spent obtaining a review a machine could have run immediately |
| `spec-stuck` | The review blocked the plan for `maxReviewRounds` rounds running. Any mode — the fix loop is the same everywhere |
| `scope-reduction` | A replan's amendment drops or qualifies a capability the plan's `## Goal` promises. Fires whatever the review verdict says: a reviewer judges whether a plan is sound, and a narrowing is very often sound engineering, but whether a capability the user asked for may be dropped is a product decision no verdict answers |
| `consistency-migration` | A plan contradicts an **already-built** dependency — an amendment can't fix it. Closing it with `--decision reject` moves a `ready` plan to `draft` for `/lv-spec` (LVI-040); `approve` leaves it `ready` |
| `manual-test` | `lv-manual-gate.sh` says a human is needed: the diff touches a rendering surface **and** unresolved `(eyes:*)` criteria remain. Opened beside `testing → accept`; answered by `/lv-accept`, which hands the plan back to `testing` to ship |
| `goal-missing` | No concrete goal line; it's quoted in PRs and by the tester, so it isn't invented |
| `migration` | Pending `MIGRATION-NOTES.md` actions for the plan |
| `merge-failed` | `git push` was rejected |
| `stuck` | Attempt budget exhausted |
| `needs-input` | Catch-all — anything a skill would otherwise have asked |

One file per artifact rather than a shared `GATES.md`: concurrent workers would
race on appends, and "is this parked?" becomes a single `test -f`. Values are
single-quoted (`wf_emit`) so a question containing an apostrophe survives `eval`
— the lesson from BUG-094. The queue is ordered by **blocked-closure size**,
costliest first: a gate at the root of a dependency chain holds everything
behind it, and that cost is invisible from the gate itself. Ties break
oldest-first, and re-opening an existing gate keeps its original timestamp, so
nothing starves.

Gates live under the **develop root**, not the current worktree — a worker inside
`feature/PLN-097-foo` must open a gate that `/lv-attend` on develop can see.

### Closing one: a slot readers look up, a ledger that remembers

`lv-gate-close.sh` writes two things:

| Path | Shape | Read by |
|-|-|-|
| `gates/resolved/<id>.<gate>` | latest resolution, `wf_emit` key/values | `lv-gate-status.sh`, by exact path |
| `gates/resolved/<id>.<gate>.log` | append-only, one tab-separated line per close | humans, after the fact |

The slot is a *single* file per plan per gate name, and some gates are opened and
answered once per cycle — `manual-test` once per test run. Each cycle therefore
overwrote the record of the one before it, and a resolution carrying an earlier
cycle's outcome verbatim was indistinguishable from a real one. client-a's
WFI-100: a `manual-test` gate resolved with "criterion 8 FAIL ← ESCALATED to
spec" for a run that never happened, against a row still reading `testing`. The
ledger is what makes "who approved what, when, and from which state" answerable
later; `GATE_RESOLVED_STATE` in the slot is what makes a resolution that
contradicts its own registry row visible at all.

The resolution text is the record of the decision **just made**. Restating an
earlier outcome fabricates a run.

## Unattended mode

Skills are written for a human. Under `claude -p` every prompt is either a hang
or an improvisation. Each of `lv-spec`, `lv-implement` and `lv-test` carries an
`## Unattended mode` section: a table tagging every existing prompt `[AUTO]`
(resolve to a documented default) or `[GATE]` (park, never guess), plus inline
markers at the gates themselves.

Judgment calls encoded there worth knowing:

- **lv-spec** flips auto-test promotion to `[AUTO] yes`, overriding step 7c's
  "never auto-promote". Maximizing automation is the standing direction.
- **lv-spec**'s review gate is `[GATE]` or `[AUTO]` depending on
  `specApproval.mode` — see below.
- **lv-test** does *not* gate on the first Manual criterion, and does not decide
  the question at all: `lv-manual-gate.sh` does, and its answer is final in both
  directions.
- **lv-test** treats an unverified criterion as *not* a PASS. A false PASS ships.
- **lv-consistency** may amend an unbuilt dependency unattended; against a built
  one it must gate, because that is a migration.

### Which gates are actually worth a human

Two of them were measured and found empty, and both were removed on evidence
rather than taste.

**Spec approval** (`specApproval.mode`). In a 16-plan program, 15 plans parked as
`spec-approval`. The architecture review found Critical findings in 8 of 8 gates
drained with a human present — not one plan was approvable as drafted — so the
human's decision was never *"is this good?"* but *"proceed with the fix loop the
reviewer just specified."* Total human input across those 8: the word "approve",
then the word "all". Under `mode: verdict` the review runs unattended and its
verdict is the gate; every plan in that run converged in 2 rounds, and a plan
still Blocked after `maxReviewRounds` parks as `spec-stuck`. Ships as `gate` —
switching is a deliberate grant, and it should not be switched without the
consistency pass running.

The **review runs before the gate opens in every mode**, which is a separate
decision from what the verdict may do. It used to run after: a tag-gated plan
parked untouched and waited for a human to commission the review, so carrying a
`gateTags` tag bought a plan *less* automated scrutiny than not carrying one.
One plan sat gated 3h20m unreviewed, and in the same drain two of four gates
were consumed only to end at `draft` with findings — where an unattended
Blocked verdict routes them anyway. Only an Approved verdict is worth
interrupting a human for; a Blocked one is work, and the fix loop is identical
in both modes.

`gateTags` is the escape hatch and remains non-overridable, but choose the tag
by what a wrong approval costs, not by what the plan is about. A tag carried by
7 of 16 plans describes the project rather than its risky subset, and a gate
list that admits everything gates nothing. The sharper discriminator is
`scope-reduction`, which fires on the decision itself and catches plans no tag
list would have.

**Manual test** (`manualTestGate`). The old rule stopped on any `#### Manual`
criterion, and every plan has some. Sorted by surface, CLI-only plans had 14 of
15 "manual" criteria that were plain shell assertions; browser-UI plans had 12 of
14 that genuinely needed eyes. The gate now keys on whether the diff touches a
configured rendering surface — something the planner does not control when
classifying criteria — so a plan that renders nothing to a human never stops for
one. `(external)` and `(soak)` criteria never gate under any condition: they
cannot be satisfied at gate time either, so gating on them buys a stop and
nothing else.

### Standing authorization for the promotions after `complete` (v6.18)

The pipeline ends at `complete`. `/lv-release`, `/lv-deploy` and the production
push sit outside it, and until v6.18 there was nowhere to record that a person
had authorized them anyway. A user who
said "go ahead and release overnight" was heard by one agent and forgotten at the
next session boundary (client-a WFI-159).

`lv-autonomy.sh` is that home. It reads `orchestrator.autonomy` from
`levain.yml` and answers one question — *is this action authorized right
now?* — for exactly three actions: `release`, `deploy`, `production-push`. It
performs none of them; `/lv-release` and `/lv-deploy` call it at the point where
they would otherwise prompt, and park a `release-approval` / `deploy-approval`
gate on a no.

A grant is not the only authorization. A human who answered the
`release-approval` / `deploy-approval` gate at `/lv-attend` authorized that
batch, and `lv-gate-close.sh --decision approve` is where that answer is
recorded — scoped to the source branch's tip, so it lapses the moment new work
lands. `lv-promote-approval.sh` reads it back, and both the dispatcher and the
skills ask it **before** the grant. Without it the approval could not reach the
merge at all: client-b WFI-005 had two approvals produce two more gates, each
worker asking `lv-autonomy.sh`, being told no, and re-opening the gate it had
just been let through. See [`autonomy.md`](autonomy.md).

The dispatcher asks the grant question first, through `--check`, which answers
identically and records nothing — so a promotion nothing covers is skipped
rather than spawned only to refuse itself. `--check` and not the recording form
because the daily ceiling counts `autonomy-use` lines: a recording probe would
spend the budget the worker it clears the way for then needs.

Absent config is `mode: attended`, which since coordinator WFI-006 stops only
`production-push`: `release` and `deploy` run unattended by default, up to
`max_unattended_per_day`, unless the project lists them under `attended_for`.
So enabling the orchestrator on a project with no autonomy block does dispatch
promotions — list them under `attended_for` to keep them for a human. The vocabulary is closed, `--show` names any `standing_for`
entry that nothing reads, and every grant must carry an author, a date and an
expiry. Judgment gates are untouched — `spec-approval` has `specApproval.mode`
and `manual-test` has `manualTestGate`, and neither is reachable from here.

Read [`autonomy.md`](autonomy.md) before writing a grant.

## Concurrency

Running workers in parallel makes every read-modify-write of `REGISTRY.md` a
race — previously avoided only because humans are slow. `lv-lock.sh` provides
named, repo-scoped advisory locks (`mkdir` as the atomic primitive; macOS ships
no `flock`). The mutators are **self-locking**, so no SKILL.md call site changed:

| Lock | Held by |
|-|-|
| `registry` | `lv-registry-update.sh`, `lv-set-tags.sh`, `lv-set-deps.sh`, `lv-set-priority.sh`, `lv-counter-next.sh` |
| `plan-<ID>` | `lv-goal-push.sh`, `lv-goal-pop.sh` |

`lv-counter-next.sh` was the sharpest edge: two concurrent specs were handed the
same artifact ID.

Acquiring exports `LV_LOCK_HELD_<NAME>`, so a child process taking the same lock
is a no-op rather than a deadlock. Stale locks are reclaimed when the owning PID
is dead or after `LV_LOCK_TTL` seconds.

### Surge: more throughput for a while (the coordinator's LVI-080)

A burst of filings, such as a vision session filing into several projects at
once, drains one spec at a time at the default caps and parks on
`selfAnswerMaxPerDay`. A **surge** doubles every role's `max_concurrent` (spec
1→2, implement 2→4, and so on) and `projectProfile.selfAnswerMaxPerDay` (3→6)
for a fixed time, then **lapses by itself**. An unattended pipeline is never
left running hot because nobody turned it off.

| Started by | For |
|-|-|
| `lv-surge.sh [--for 36h]` in the project | 24h by default |
| `lv-rack.sh --surge <name\|all> [--for …]`, or `u` on the board | 24h by default |
| Five filings from one batch (the same intake group, or else the same `--source`) within an hour, seen by `lv-bug-new.sh` | 12h |

The hard maximum is 72h: a longer `--for` is refused, and a hand-edited state
file is clamped to it. Starting a surge never shortens the one in force.
`lv-surge.sh --off` ends it, and `--show` reports it. `/lv-tray` prints a
`SURGE` line with the end time, its `--fields` carry `surge=<epoch>`, and the
rack's daemon cell reads `cooking x2`. Every start and end is a line in
`events.log`.

The daemon reads the state on every sweep, so it needs no restart. Nothing
else loosens. The release and deploy singletons, the hourly spawn budget, the
circuit breakers (`stuck`, `spec-stuck`), floor gates, the permission baseline
and the promotion gates all read none of this. The self-answer cap is a loop
detector, so it is raised and never lifted: a real loop still parks.

## Driving one item

The hook for an agent in another repo. Accepts a bug, brief, or plan — the shared
counter makes `BUG-094 → PLN-094` predictable.

```bash
scripts/lv-exec.sh lv-orchestrate.sh BUG-094 --json
```

| Exit | Meaning |
|-|-|
| 0 | Reached the target state |
| 20 | Blocked on a human. **Normal outcome — never auto-retry** |
| 30 | Worker ran, state unchanged |
| 40 | Plan is abandoned — terminal, not successful |
| 41 | A worker for that role is already running; not a fault |
| 1 | Error (bad ID, or orchestrator disabled) |

40 and 41 both exist to keep 30 meaningful. 30 says *something is wrong with the plan or
the skill*, and both of these used to land on it: a dropped plan was an unknown state that
hard-failed, and a plan whose implementer had just spawned its own verify agent looked
identical to a stalled one — the orchestrator was turned away by the already-running guard,
saw no state change, and reported a stall while the real worker ran healthily beside it
(client-c WFI-002). A caller obeying the contract would have retried, burning one of
`max_attempts_per_plan` for a non-fault.

### Known limitation: a soak-gated tail step blocks the whole plan

`drive` treats a plan as one unit through `active → verify → testing [→ accept → testing] → complete`.
A `(soak)`-tagged *acceptance criterion* has a way out — `lv-defer-criterion.sh`
lets the plan complete and release with the criterion tracked separately in
`plans/deferred-criteria.md`. But a plan can also have a soak-gated
**implementation step** — real work that cannot run until real calendar time has
passed (e.g. "wait 72h of production traffic, then destroy the old
app"). That is not a criterion to defer; it is a step the plan is not done
without. `drive` correctly refuses to fast-forward it, but then has no way to
release the already-implemented, tested steps that precede it — the plan sits at
`active` with no progress until the clock runs out (client-e WFI-027).

There is no orchestrator mechanism for this today. Work around it by hand: build
and test the feature branch as usual, open the PR straight to `release`, merge,
run the release/main suites, promote and back-merge — without transitioning the
plan's registry row. Leave it `active`; it completes for real once the soak step
runs. This has come up once; revisit only if it recurs.

## Safety

Everything below is configurable in `levain.yml → orchestrator`:

- `enabled: false` by default. Workers run with
  `--dangerously-skip-permissions`; turning this on is a deliberate human grant,
  and `/lv-orchestrate` is explicitly forbidden from flipping it for you.
- `--dry-run` on `--sweep` reports what would be spawned and spawns nothing. It
  is a pure read: no workers, no gates opened, and nothing written to
  `events.log` — a preview that left entries behind would be indistinguishable
  from a real dispatch when the log is read back later.
- The daemon logs a sweep only when it dispatched something. A sweep that
  spawns nothing while no worker is live is a **stall**: it emits one `stalled`
  event naming the gates responsible and their blocked-closure sizes, then
  stays quiet until that situation changes. Total stall is the one condition
  worth notifying on — unambiguous, never self-correcting, and every minute in
  it is wasted wall-clock.
- Skip lines are **latched, not logged**. Every skip reason is a standing
  condition — a gate stays open, a role stays at cap, a spent budget stays
  spent — so one line per candidate per sweep records the same fact forever:
  1,583 identical `skip PLN-002 spec: gate open` lines in 26 hours in one
  measured run. A skip is written when the reason for a (role, artifact) pair
  first appears or changes, and the latch clears the moment that pair
  dispatches, so a plan gated → freed → gated again is reported both times.
- `lv-list-gates.sh` ranks the queue by **blocked-closure size**, not by age.
  A gate's cost is the time until someone looks times the number of plans
  behind it, and the second term is invisible from the gate itself. Column 6 is
  that count; ties break oldest-first so nothing starves.
- Config is read **once, at startup**. Changing `sweep_interval`,
  `max_attempts_per_plan` or any other `orchestrator.*` key needs a daemon
  restart to take effect.
- Under `projectProfile.testMode: relaxed`, each sweep also starts the full
  regression on the release tip when it is due (`lv-regress.sh`; "Test mode" in
  `docs/project-profile.md`). It is a suite, not a worker, so no cap or budget
  counts it.
- Per-role `max_concurrent` caps.
- `max_attempts_per_plan` parks thrashing plans.
- `max_spawns_per_hour` is the hard ceiling on a runaway pipeline.
- `max_launch_failures` stands the daemon down (exit 4) when launches keep
  dying before their worker starts. That failure is a property of the daemon
  process, not of any artifact — it fails every dispatch identically until the
  daemon is replaced — so it costs no attempt and parks no plan.
- `--stop` ends the daemon; `--kill-all` also terminates live workers.
- `events.log` is the audit trail: every spawn, exit, gate, skip and sweep.

### A refused release/deploy is enforced, not just instructed

`lv-release`'s and `lv-deploy`'s unattended paths tell a worker refused by
`lv-autonomy.sh` to stop at the gate it just opened — in as many words, "STOP.
Do not merge, push, or run step 6 or anything after it." That sentence has
been ignored three times by three different runs, each of which opened its
`release-approval`/`deploy-approval` gate and then merged and pushed anyway
(client-c WFI-032, client-d WFI-004, WFI-005 — the last of those in
*attended* mode, refused, and still pushed).

`lv-guard-promote.sh` is the mechanical backstop: a `PreToolUse` hook on
`Bash`, wired alongside `lv-guard-write.sh`, that refuses `git push origin
release` while `RELEASE.gate` exists and `git push origin main` while
`DEPLOY.gate` exists — regardless of what the model believes it is authorized
to do. It never touches `develop`; that branch is pushed constantly by
unrelated, legitimate pipeline traffic (`/lv-verify`, `/lv-test`, step 6 of
`/lv-release` itself), and gating it on either promotion gate would stall
every plan in flight for as long as a human takes to answer one question.

The invariant it relies on: no legitimate path pushes `release` or `main`
while its own approval gate is open. Unattended-and-authorized never opens the
gate at all. Attended closes any stale gate of its own name — left behind by
an earlier refused unattended run — right after the human's own "yes",
*before* continuing to the push (`lv-release`/`lv-deploy` SKILL.md, step 5).
Only a refused run, which is supposed to stop, reaches a push with the gate
still open. Changing either skill's gate-close ordering breaks that invariant
and turns this guard against a real release — read it before touching either
skill's step 5 or step 6+.

## Testing

`tests/orchestrator.sh` puts a **stub `claude` first on `PATH`** that records its
argv and simulates the state transition a real worker would make. The entire
dispatch path — selection, caps, gates, attempt budgets, exit codes — is covered
for zero tokens.

Run it with `LV_TEST_SCRIPT_DIR=<path>` to point the suite at an alternate copy
of the scripts; that's how the locking and prefix-collision assertions were
proven to fail against pre-fix code.
