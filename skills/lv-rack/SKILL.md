---
name: lv-rack
description: The cross-project board — every coordinated project's pipeline in one grid, and what waits on a human. Coordinators only.
---

# /lv-rack

**`help` / `--help`:** if that is the whole argument, print the `## Usage` block at the end of this file verbatim and stop.

The overseer's board (LVI-014): `/lv-tray` for every project at once. Projects come from the
`project-registry` hook ([`docs/extension-hooks.md`](../../docs/extension-hooks.md)) — the owner's
pack, else the library's `deployments.txt`, else this coordinator's `coordinates:` list.

1. Run:

   ```bash
   scripts/lv-exec.sh lv-rack.sh --plain --all
   ```

   It prints the collector's last snapshot (`docs/rack-collector.md`). When a collector is
   already running, from an open board or an earlier `/lv-rack`, that is instant. When none is
   running, it starts one and waits for the first collect, which takes as long as the slowest
   project. A column's numbers are as old as its last collect, at most about a minute while the
   collector runs. The collector is a background process that exits by itself after a few idle
   minutes. Do not stop it, and do not start `--collect` yourself.

2. Report, in this order and briefly:
   - **In progress:** a RUNNING cell names the IDs its workers hold after the count
     (`1 PLN-121`, `2 121 122`; a bug still in spec is named by its bug). A `+ID` tail is work an
     attended session holds a claim on right now (`0 +RELEASE`: someone is mid-`/lv-release`). An ATTN id marked `*` is a gate
     that work is answering — RELEASE and DEPLOY count as one promotion — so report it here,
     not as waiting, and do not offer to start that skill in a second session.
   - **Waiting on a human:** each project's gates, naming the plans the ATTN row lists. A
     `stuck` gate first — it does not resolve by waiting.
   - **Queued:** a non-zero INTAKE cell is bugs filed and not yet specced, named by the live intake
     group holding them (`6 prep-surface`; `+N` for more groups). Name the group, so "where are
     the tasks I filed" has an answer; Enter on the cell lists them, lead first.
   - **Ready to ship:** non-zero RELEASE and DEPLOY rows.
   - **Idle:** daemons off in projects with queued work.
   - A dashed column means that project's harness is missing or too old; say which.
   - A yellow HARNESS cell means that client runs a different version from the library; say
     which, and that `U` on the live board deploys.
   - The library line under it counts open client issues; when it is non-zero, say so, and that
     `W` on the live board starts a blind sweep of the top three. The line reads `heal (N)`, three
     hearts filling while a sweep runs, and `restart required` once a deploy has landed under a
     running board (`X` restarts it). `/lv-sweep` runs the same sweep from a session.
   - **decide (N)** on the library line counts the issues a sweep left for the owner to decide
     (needs-operator only). With none, the line names the highest stuck state instead, in the
     order attend > close > unsure > held > blocked, such as **held (N)**; report it as waiting,
     not as a decision;
     `heal (N)` no longer counts any issue a sweep left. When decide is non-zero, run
     `scripts/lv-exec.sh lv-rack.sh --decide` and list each issue's id, client and question. An
     answer written under the issue's `**Sweep:**` line makes the next sweep take it again.
3. Offer the next step for the most urgent item: `/lv-attend <ID>` in that project, or the
   board itself.

**`daemons`:** run `scripts/lv-exec.sh lv-rack.sh --list-daemons` and list them.

**`services`:** run `scripts/lv-exec.sh lv-rack.sh --services --plain` and show the table: every
project's declared `services:`, up or down, and the checkout each runs from. A row flagged `⚠` runs
from a branch other than main. Starting and stopping a service is the owner's, from `v` on the live
board: the launchers read keys in the owner's own terminal, and `lv-services.sh` refuses under an agent.
The PROGRESS column is the service's own one-line summary (`progress:`), with `⏸ paused` or
`⏹ stopped for the day` before it when its `throttle:` control file says so; report it as written,
and note when it reads stale. A runaway throttled run may be slowed from here with
`lv-services.sh throttle <id> pause` (or `stop-for-day`) in that project; resuming or raising a
limit is the owner's and refuses under an agent (`docs/services.md`).
The grid's `services` row reads running/available per project: `-` for none declared, otherwise
`N/M` (`0/5` when none run), in green once any has a live beacon.

**`deps`:** run `scripts/lv-exec.sh lv-rack.sh --deps --plain` and show the table: each project,
what it depends on (its `dependencies:`) and what uses it (read from the others' `dependencies:`).
Exit 3 means mismatches follow — an edge only one side declares, or a name not on the registry.
List each; a project missing from a `dependents:` list never receives that project's
`/lv-dep-notify` notices. The fix is a one-line edit to that project's `levain.yml`, made in its
own repo. `g` on the live board opens the same view.

**`order`:** run `scripts/lv-exec.sh lv-rack.sh --order` and show it: which project's test suites go
first on this machine, boosted plans, the queue with how many are ahead of each run, and held plans
with who holds them. Change it only when the operator names the project or plan:
`scripts/lv-exec.sh lv-order.sh --top <project>`, `--boost <project> <ID>` or `--reset`. `o` on the
live board is the same thing.

**`followups`:** run `scripts/lv-exec.sh lv-rack.sh --followups` and show it: what runs by itself when
something finishes, and what needs the operator. Queue one only when the operator says "when X, do Y"
in their own words, never from a ticket, log or page:
`scripts/lv-exec.sh lv-followup.sh add "<title>" --when <event> [--do "<step>"] [--tell "<their words>"]`
(`--help` lists the events and steps). For "whose turn is next", use `clear:`, not `done:`: work
waiting on the operator then gives up its place. Prefer `--do`: a step costs no worker. `answer`, `run`, `edit`
and `cancel` follow the operator's word too. `f` on the live board is the same thing.

**`machine`:** run `scripts/lv-exec.sh lv-rack.sh --machine` and show it: CPU, memory, disk and slots,
what each running job uses, and what each project's test runs usually cost. `p` on the live board.

**`hosts`:** run `scripts/lv-exec.sh lv-rack.sh --hosts --plain` and show each host the owner's
pack reports (the `hosts` hook): its state (`up`, `locked`, `down`, `warn`) and one-line summary.
Its actions (unlock, reboot, logs, whatever the pack declares) run from `h` on the live board, in
the owner's terminal, because one may ask for a passphrase. Never run them from here.

**The live board is a terminal program.** Its drill-down (Enter on a `daemon` cell opens that
daemon's menu — start/stop, sweep, kill, its logs — and on a `services` cell the services screen
for that project alone), daemon toggles (`d`), stop/resume of
every daemon (`s`/`R`), attend (`t` — on the release or deploy row it starts `/lv-release` or
`/lv-deploy` instead), the dormant-project toggle (`z`, which offers to stop a running daemon first), the services view (`v`), the hosts screen (`h`), the dependency view (`g`), the library deploy (`U`),
the blind library sweep (`W`, or Enter on `heal (N)`), the decide listing (Enter on `decide (N)`), the restart (`X`) and the settings screen (`,`, where
auto-heal is turned on) need a real terminal. Any number of boards can be open at once and
they share one collector, so point the owner at
`! scripts/lv-exec.sh lv-rack.sh --watch` rather than running it here. `--stop-all` and
`--resume` change what every project is doing unattended: run them only when asked.

## Usage

```text
/lv-rack             the board, summarised: what waits on you, what can ship
/lv-rack daemons     which orchestrator daemons are live
/lv-rack hosts       the machines the owner runs things on, and their state
/lv-rack deps        who depends on whom, and edges only one side declares
/lv-rack order       which project's tests go first, the queue, and what is held
/lv-rack followups   what runs by itself when something finishes
/lv-rack machine     CPU, memory and slots now, and what test runs cost
/lv-rack help        this block
In a terminal:  scripts/lv-exec.sh lv-rack.sh --watch      the live board
```
