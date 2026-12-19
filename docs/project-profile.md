# Project profile

**Status:** ships with no default tier. `lv-profile.sh --show` refuses until one
is declared.

Answers a pattern that showed up tuning five clients by hand in one session:
`specApproval.mode`, `manualTestGate`, and `orchestrator.autonomy` each get
decided project-by-project, from scratch, in conversation — and the reasoning
("this one has no real users yet") lives only in that conversation and evaporates
at the next session boundary, same shape as the gap `lv-autonomy.sh` closed for
standing release/deploy authorization.

---

## The one rule

`projectProfile` is a **recorded stance, not a runtime switch** — with two
exceptions, below. Nothing else in the pipeline reads `projectProfile.tier` to
change gate behavior — every other gate still runs on `specApproval.mode`,
`manualTestGate`, and `orchestrator.autonomy` exactly as it always has, read
directly, with their own explicit values.

**The exception (LVI-036): a pre-launch project pushes to production
unattended until it goes live.** `lv-autonomy.sh production-push` answers 0
by default while `tier: pre-launch` and `live_from` is unset or still in the
future, bounded by `max_unattended_per_day` like the release and deploy
defaults. From `live_from` on, the project behaves as governed: the push needs
a standing grant, the express lane, or a person at the `production-push` gate.
See [Going live](#going-live-live_from) for why this reverses the original
design.

**The second exception (a client's LVI-034): a pre-launch project does not stop
for questions.** While `wf_prelaunch` holds:

- `needs-input`, `spec-approval`, `scope-reduction` and `prior-work` are
  answered by the worker's own recommendation (`lv-gate-open.sh --recommend`),
  closed with `--basis pre-launch`, which `lv-gate-close.sh` verifies. A worker
  passes `--floor "<why>"` when a human must decide anyway: money, secrets,
  destroyed data, real people. More than `selfAnswerMaxPerDay` (default 3) on
  one artifact and gate in a day parks for a human, because that is a loop.
  A surge (`lv-surge.sh`, docs/orchestrator.md) doubles the cap until it lapses.
- `manual-test` does not gate: `lv-manual-gate.sh` answers `GATE=false` with
  `PRELAUNCH=true`, and `/lv-test` moves the open eyes criteria to the plan's
  post-ship checklist (`lv-lane.sh answer <PLN> manual-test`). A
  Chrome-Assisted criterion whose only record is a headless `ERROR` still gates,
  because an ERROR is no result (the coordinator's LVI-043), unless the operator
  sets `headlessError: end-state`. Then it goes to the checklist marked
  *headless ERROR — never ran*, for the end-state walkthrough (a client's LVI-023).
- With `cosmeticCheck: end-state`, `/lv-test` does not drive `(eyes:cosmetic)`
  criteria headless at all. It records each as *SKIPPED (bulk review)* and they
  go to the checklist, so small UI tweaks are checked in one bulk pass rather
  than one flow at a time (a client's LVI-026). It never covers breaking
  changes: `(eyes:blocking)` and untagged criteria are still run, and
  `lv-manual-gate.sh` reads the skip note on one of them as no result and gates.
- `deploy-deferred-criteria` does not gate on `(external)` or `(soak)` rows:
  `lv-lane.sh deferred-covered` covers them for any plan, lane or none, and they
  stay open in `plans/deferred-criteria.md`. An `(unbuilt)` row still gates
  (a client's LVI-042).
- None of these is dropped. `lv-end-state.sh` lists every self-answered decision and
  every unticked post-ship item, for a human to check **against the end state**
  — at the goal's milestone, and before `live_from` is set.

Circuit breakers (`stuck`, `spec-stuck`) and promotion gates are unchanged.
`governed` behaves exactly as before. The operator's reason, 2026-10-27: work
under development should reach its end state as fast as possible, and a
recommended answer is acceptable far more often than a parked question is
worth; only a live project keeps per-plan gates.

```yaml
projectProfile:
  tier: pre-launch
  selfAnswerMaxPerDay: 3      # optional
  headlessError: gate         # optional: gate (default) | end-state
  cosmeticCheck: run          # optional: run (default) | end-state — skip (eyes:cosmetic) only
```

What the tier gives you is:

1. **A place to write down *why* a project is configured the way it is**, so
   the next session (human or agent) doesn't have to re-derive it from five
   scattered yaml values.
2. **A recommendation table** for what those values should be at each tier.
3. **A drift check** (`lv-profile.sh --check`) that flags when the actual
   values no longer match what the declared tier recommends — because someone
   tightened one knob without updating the others, or the project's real-world
   stakes changed and the config didn't follow.

It does **not** write `levain.yml` for you. Applying a tier is a
deliberate edit — ask Claude to "apply the `governed` profile" and it edits
`specApproval.mode` etc. by hand, the same way a human would, preserving the
rationale comments already there. A script that silently rewrote those blocks
would orphan exactly the kind of hand-written "why" comment every other gate in
this project carries, and a stale rationale sitting next to a value it no
longer explains is worse than no rationale at all.

---

## Test mode

`projectProfile.testMode` is `strict` (the default) or `relaxed` (the
coordinator's LVI-074). It is being built in phases, one per library sweep.
**All six phases have shipped**, the last turning it on in the pilot client;
every other client stays `strict`.

| Phase | What | Shipped |
|-|-|-|
| 1 | The key, `wf_test_mode`, and the `lv-profile.sh --check` drift lines | yes |
| 2 | Under relaxed: scoped tests in implement, verify and test; a build-only post-merge check | yes |
| 3 | `lv-regress.sh`, one full suite on the release tip: nightly, overdue or on demand | yes |
| 4 | Release and deploy gated on that result; red blocks the deploy and files a bug | yes |
| 5 | Strict again at go-live, with a green regression required by `lv-end-state.sh` | yes |
| 6 | Turned on in the pilot client, only after 1–5 | yes |

A stage asks `wf_test_mode`, never the key: it answers `relaxed` only while the
project is pre-launch with `live_from` unset or ahead. `lv-profile.sh --show`
prints the mode in force. `--check` reports `relaxed` left on a governed or live
project, and any other value, as drift.

What `relaxed` does today:

- **implement, verify and test** run the plan's own scope: its `## Test Scope`,
  plus what `testMappings` adds from the branch's own diff, plus
  `testScopeMandatory`. `lv-suite-run.sh` works it out from the worktree's
  `.plan-ref`, so all three run one command and the later ones reuse the first's
  receipt. `/lv-test` runs the plan's `## E2E Scope` instead when it names one.
- **Nothing falls back to the full suite**, `testScopeFullSuiteGlobs` included.
  A plan with nothing in scope is built and not tested, and `SUITE_CMD=` says so.
  With `testScopes` empty or `testFilterStyle: none`, that is every plan. The one
  exception is a scope that cannot be computed (no `yq`): the strict command runs.
- **The post-merge check is a build**, whatever `postMergeCheck` says.

- **One full regression on the release tip** replaces that coverage.
  `lv-regress.sh` runs `build_command` and the whole `test_command` in its own
  worktree, `release-branches/regress`. The daemon starts it when no other suite
  is running in the project:

```yaml
regression:          # optional; these are the defaults
  at: "02:00"        # nightly, in display.timezone, if release moved since green
  maxAge: 24h        # or sooner, once the last green run is this old (m, h, d)
  onRed: block-deploy  # or file-only
```

  A slot missed because the daemon was off or the host was asleep is taken late.
  A tip that went red is not run again until something lands on release. A run
  with no verdict is retried at the next slot.

  `lv-regress.sh` starts one by hand, in any test mode, or queues it behind a
  running suite; on the rack it is `g` in the project or daemon menu.
  `lv-regress.sh --status` exits 0 for a green release tip, 1 for red, 2 for no
  verdict. Its receipt is an ordinary one, so a later suite on the same tree
  reuses it.

- **`/lv-release` and `/lv-deploy` run `build_command`, then `smoke_command`**, a
  short check of your own, or the build alone when that key is unset. So a break
  between two plans can reach the pre-launch target before the next regression
  finds it. That is the accepted cost.
- **A red regression files a High bug** with the failing tests and the commits
  since the last green run. A test already named by a bug still being worked is
  not filed again.
- **And it blocks deploys until a run is green** (`onRed: block-deploy`). A new
  commit on release does not lift the block. It does make a run due at once when
  the last green is older than `maxAge`. For a flake, run `lv-regress.sh` by hand:
  a red tip always runs again for real. No verdict yet is not red, and does not
  block. `lv-regress.sh --gate` answers for a script; `REGRESS_BLOCKS_DEPLOY=` in
  `--status` says why. Nobody is asked at a gate.
- **A prerequisite that is down is no verdict.** `e2ePrereqs` is checked before
  the run and again after a red one.

**Going live.** From `live_from`, or under `tier: governed`, the mode in force is
strict with no edit: the next post-merge check, release and deploy run the full
suite, and no smoke receipt stands in for one. What had already shipped never
ran it, so get a green regression on the release tip **before** setting
`live_from`:

```bash
scripts/lv-exec.sh lv-end-state.sh --ready   # exit 0 green, 1 red or no verdict
```

`--count` carries the same answer as `REGRESSION=1` while one is owed, and
`lv-profile.sh --check` reports a `live_from` set without one as drift. It is
asked for while `testMode: relaxed` is written down, so remove that key after
the green run, not before. Nothing refuses the edit itself.

The saving is only as good as the scopes. A category naming the whole test
assembly, and mandatory, makes every scoped run a full one. Split it first.

## The two tiers

| Tier | Meaning | `specApproval.mode` | `manualTestGate.blockOnCosmetic` | `orchestrator.autonomy` |
|-|-|-|-|-|
| `pre-launch` | No real users yet, or negligible ones. A bad unattended call costs a redeploy or a rollback, not an incident. | `verdict` | `false` | none needed — `production-push` is unattended by default until `live_from` |
| `governed` | Real users depend on this. A bad unattended call is user-visible. | `gate` | `true` | scoped to `release`/`deploy` at most — `production-push` stays attended |

Two tiers, not a spectrum — the same reasoning `specApproval.mode` itself
uses: a third "mostly launched" tier would be a judgment call wearing a config
key's clothes. If a project sits ambiguously between them, that ambiguity is
itself the signal to pick `governed` and loosen specific knobs deliberately,
rather than inventing a tier that quietly means "governed, except when it's
inconvenient."

## The config

```yaml
projectProfile:
  tier: pre-launch
  reason: "No real users yet except client-j.example, which stays governed."
  set_by: "Marc Blais"
  set_on: 2026-09-10
  live_from: null          # YYYY-MM-DD the day real users arrive; null while there are none
```

`reason` is required in spirit, not enforced in code — `lv-profile.sh --show`
prints `(none recorded)` rather than refusing, because a missing reason is a
smaller problem than a missing tier and shouldn't block reading what tier is
declared. But a tier with no reason is a decision nobody can re-derive later,
so write one.

No `expires_on` on the tier itself. That's a deliberate difference from `orchestrator.autonomy`:
an autonomy grant authorizes a specific unattended *action* and is inherently
time-boxed by design — "a record of something a person said on a particular
day" that "should stop being true." A profile tier describes a project's
*current real-world stakes*, which stay true until the facts change, and the
facts — real users start depending on the thing — are what should trigger you
back here, not a calendar date. An expiring tier would either lapse on
schedule back to some default (which default, and is that actually safer?) or
get rubber-stamp-renewed the way a genuinely load-bearing date shouldn't be.

## Going live: `live_from`

`live_from` is not an expiry. It is the go-live fact, written down — the date
real users start depending on the project — and it is the only date the
profile carries.

**Why this reverses the original design.** This page used to argue that the
tier should gate nothing and carry no date, and that a pre-launch project
wanting unattended pushes should hold a standing grant. In practice that put
the date back in, in the wrong place: a grant *must* expire, so a pre-launch
project's pushes depended on a calendar date unrelated to whether users had
arrived. One client's grant lapsed on 2026-10-01 while its stated reason (no
users, nothing wired to main) was still true, and its pushes started parking on
`production-push` gates. Meanwhile the one portfolio site with real users was
declared pre-launch with a grant to December — the live site was the one
shipping to users unattended. The date that matters is go-live, so that is the
date that now gates.

The rules:

- **`null` or absent** — no real users. A `pre-launch` project pushes unattended.
- **A future date** — a go-live announced in advance. Pushes stay unattended
  until that day, then stop on their own.
- **Today or past** — live. `production-push` is attended whatever the tier
  says, and `lv-profile.sh --check` reports a `pre-launch` tier with a past
  `live_from` as drift: set `tier: governed` and apply its knobs.
- **Not a date** — malformed. `lv-autonomy.sh` refuses every action (exit 2)
  until it is fixed.

**Under `testMode: relaxed`, run `lv-end-state.sh --ready` first** (see
[Test mode](#test-mode)).

**Setting it only tightens, so an agent may set it** — `/lv-spec` writing a
go-live-prep plan, say, or any session that learns real users have arrived.
**Clearing it, or moving it later, loosens, and needs a human**, recorded with
`set_by` / `set_on` and a line in `reason`. Nothing enforces that in code; it
is the same kind of rule as applying a tier by hand.

`production-push` listed under `orchestrator.autonomy.attended_for` opts a
pre-launch project out of the default. It stays coherent after go-live, so
going live never turns a project's config malformed.

Irreversible external acts — creating buckets, setting secrets, data
migrations — stay behind their own controls regardless of tier. The default
covers pushing `main`, nothing else.

**The cost.** A live project still reading `pre-launch` with no `live_from`
now ships to users unattended. That was already true of a pre-launch project
holding a standing grant, and the express lane still refuses to trust the tier
for exactly this reason; the drift check and `./check-profiles.sh` are how it
gets caught.

---

## A live project with staging: posture by environment

The posture used to be one value per project, so going live ended
self-answered gates, eyes deferral and `testMode: relaxed` everywhere — and a
live site with its own staging paid live gates for work that only reached
staging (the coordinator's LVI-076). A live project may now declare staging:

```yaml
projectProfile:
  staging:
    deploy_target: my-app-staging   # the staging-deploy hook's target; never deploy_target
    set_by: operator
    set_on: 2026-12-18
```

All three keys, or nothing loosens. With them:

| Environment | Posture | What runs |
|-|-|-|
| develop, release, the staging deploy | pre-launch | question gates self-answered (`wf_self_answers`), eyes criteria to the post-ship checklist, `testMode: relaxed` honoured |
| release → main, the production push | strict | `lv-staging-promote.sh --check`, plus every promotion gate as before |

**The promotion is the control.** Staging and production run the same code, so
`lv-staging-promote.sh --check` refuses the release-to-main promotion until:

1. the full regression is green on **exactly** the release tip (`lv-regress.sh`;
   it is scheduled nightly on a staging project whatever the test mode);
2. a security review of the **whole** `main..release` diff is recorded as
   approved for exactly that range (`--record-review`), not plan by plan;
3. no plan in the batch has an unticked post-ship checklist item — eyes
   criteria deferred under the staging posture are checked on staging. A plan
   is in the batch when its `plans/REGISTRY.md` row or its `plans/<plan>/`
   folder changed in the range, its registered branch (or `feature/<plan>`) is
   in it, or a commit subject names it — not from subjects alone.

`/lv-deploy` asks it at its staging step, and `lv-guard-promote.sh` asks it again
on the merge of release into main and on the push of main, so a run that skips
the step is still refused. The guard **fails closed**: anything but a pass,
a check that crashed or could not be found included, refuses.

**A separate worker reviews the batch.** Once the regression is green on the
tip, the sweep starts `lv-staging-review.sh`: a fresh headless model on
`orchestrator.models.securityReview`, with no tools and no session, handed the
commits, the stat and the whole diff as data. It writes
`.claude/orchestrator/staging/review-<tip>.md`, files a security bug for each
finding of a `REJECT`, and records the verdict as `staging-review/<model>`. It
takes a machine worker slot like any worker. `--record-review` refuses any
other unattended caller (exit 6), so the deploy worker that wants to ship
never judges its own batch. A diff over `stagingReview.maxDiffBytes` (default
400000) and an unreadable answer are not retried for the same range: a person
reviews the batch and records it attended with `--by <name>`, or runs
`lv-staging-review.sh --now`. `--status` shows the reviewer's last state.

**What does not loosen on staging:** the permission baseline and the
never-bypassed list (they protect the machine, not the site); lanes — express
and trusted stay pre-launch only, so no lane is earned under the staging
posture and none can cover a production push; the `production-push` default;
deferred criteria at deploy; the security scan's refusal on a missing tool.

`/lv-release` deploys the pushed release to staging with
`lv-staging-deploy.sh`, through the `staging-deploy` hook (a pack implements
it, as with `production-deploy`). A target equal to `deploy_target` is refused.

**Declaring it is the operator's act**, after reviewing the guard diff, recorded
with `set_by` / `set_on`. `lv-profile.sh --show` names each environment's
posture; `--check` reports an incomplete declaration, one on a pre-launch
project (it does nothing there), and one with no staging target.

---

## Reading it

```bash
scripts/lv-exec.sh lv-profile.sh --show     # tier, reason, who, when
scripts/lv-exec.sh lv-profile.sh --check    # drift against the recommendation table
```

`--check` exits 0 clean, 1 on drift, 2 if no tier is declared or the declared
tier isn't in the closed vocabulary above.

**A `pre-launch` project is no longer checked for a standing grant.** Until
LVI-036, `--check` wanted one covering `release`, `deploy` and
`production-push` whenever `production_url` was set; the pre-launch default
made that grant unnecessary. What it checks instead is the date: a `pre-launch`
tier whose `live_from` is today or past is drift, and so is a `live_from` that
is not `YYYY-MM-DD`. A `governed` tier still holding a `production-push` grant
is still flagged.

Across every client:

```bash
./check-profiles.sh              # tier + drift per client, deployments.txt order
./check-profiles.sh --count      # one line per client
```

mirrors `sweep-issues.sh`'s shape on purpose — same walk over `deployments.txt`,
same reason to run it periodically rather than only when something already
hurts.

---

## What this does *not* do

- **It grants exactly one thing.** The pre-launch `production-push` default
  above. Every other grant in `orchestrator.autonomy` still requires its own
  `granted_by` / `granted_on` / `expires_on`.
- **It does not gate anything else.** There is no `profile-mismatch` gate.
  Drift is reported, not enforced — the same restraint `lv-autonomy.sh --show`
  uses for an unread `standing_for` entry.
- **It is not retroactive.** Declaring `governed` today doesn't undo whatever
  ran unattended yesterday under `pre-launch`.
