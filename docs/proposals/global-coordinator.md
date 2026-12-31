# Proposal: one dispatcher per machine

**Status:** step 1 (shadow) built 2026-12-30 as `lv-dispatch.sh`; it starts nothing. Steps 2 and 3 each need the owner's yes. Written 2026-12-30 from a coordinator session (the coordinator's LVI-118).
**Release level:** minor. A project alone on a machine sees no change.
**Builds on:** the project order (LVI-117), follow-ups (LVI-120), and what runs cost (LVI-119).

## Why

Each project runs its own daemon, and each sees only its own work. Slots, `maxLoad`, the shared usage hold
and the project order were each added to stop the daemons colliding. The order now decides who gets the next
**test slot**. Nothing yet decides who gets the next **worker**: whichever daemon wakes first takes it, and
the owner stops daemons by hand to let another project go first.

## The idea

One loop, at the coordinator, that calls each project's own one-pass sweep in the owner's order.

```
every 60 s:
  usage limit held, or no worker slot free?  → say so, wait
  for each project that is on, in rank order (boosted plans first):
      run its own  lv-orchestrate.sh --sweep --max-spawns 1
      it started something?  → begin again from the top
```

`--sweep` exists today: one pass, every rule applied, then exit. The only new thing a project needs is
`--max-spawns 1`, so that one project cannot take every slot before the next is asked, and `--only <ID>` for a boost.

**The dispatcher never decides what is eligible.** Gates, holds, dependencies, attempt limits, autonomy grants
and release rules stay in the project's scripts, run from the project's folder, as now. It decides only whose
turn it is, from the owner's list, and never changes that list. It calls no model.

## Not starting work that would only wait

A worker about to need a full test run is skipped while the test queue already holds a run for every slot,
unless its project ranks above everything waiting. Stages that need no tests (spec, implement) carry on, so
the machine is not idle. Later, the estimates from LVI-119 replace this rule of thumb.

## The questions the ticket asked

| Question | Answer |
|-|-|
| It crashes | It holds no state worth losing. Workers are separate processes and carry on; slots and claims are already reclaimed by pid. A restart reads the order, the projects and the slots again |
| It is down | It writes a heartbeat, as the rack's collector does. The rack says "dispatcher: down since 14:02" at the top, in red, and `D` starts it. Follow-ups and running workers are unaffected |
| A project's scripts hang or fail | Each sweep gets 2 minutes and its own process. Three failures in a row set that project aside for 30 minutes, shown on its column, and the loop goes on to the next |
| Projects on different versions | It runs each project's own deployed scripts, so versions never mix. A project too old to know `--max-spawns` keeps its own daemon, and the rack says so |
| One login, one usage limit | One check before the round, in place of one per daemon |
| One project on its own | Keeps `lv-orchestrate.sh --daemon`, unchanged. The dispatcher is a coordinator feature |
| Two in charge at once | A project's daemon and the dispatcher take the same `daemon.pid` lock, so one refuses while the other holds it |

## What changes for the owner

- `d` on a project means on or off for that project, as it does now. Off is remembered.
- One "dispatcher" line replaces a daemon light in every column.
- **Surge goes.** Putting a project first in the order does the same job without a second mechanism.
- Every "why is nothing happening" has one answer in one place: whose turn it is, and what each project above it said.

## Rollout

1. **Shadow.** It runs beside the daemons and starts nothing. Each round it uses `--dry-run` and logs what it
   would have started. Compare for three days with what the daemons did. **Go on only if** nothing it would have
   started was ineligible, and every difference is explained by the order.
2. **Two projects**, one busy and one quiet, with their daemons off. One week.
3. **The rest**, then Surge and the per-project lights are removed.

Going back at any step is switching the dispatcher off and the daemons on. No project's files change.

## What it costs

- One more thing that can stop everything at once. The heartbeat, the red line and an unaffected set of running
  workers are the answer to that; today fifteen separate daemons hide the same failure better, not less.
- A low-ranked project can wait for a long time. That is what a strict order means. The rack shows the wait, and
  the owner moves it up. **The dispatcher does not age anything upward by itself.**

## For the owner to decide

1. **Strict order, or a guaranteed share?** Decided (owner, 2026-12-30): strict, with waits shown.
2. **May a lower project use a slot the top one cannot use right now?** Decided (owner, 2026-12-30): yes. An item
   waiting at a gate gives up its place, and the ones behind it get the spot. Answered, it returns to its rank.
3. **Does a live site's deploy go ahead of the order?** Decided (owner, 2026-12-30): yes, as in the test queue today.
