# Changelog

What changed in Levain for the people who use it, newest first. Each version's entry is written
in the commit that makes it. Versions before the first one listed here are described only by their
commits.

## Unreleased

## 16.124.0 — 2026-12-31

- **Accessibility checks no longer judge a page that was not served.** A page that answers an error, is not HTML, or
  sends the browser to sign in is listed as not checked, with the reason. It used to be reported for the blank
  page's missing title, which sent finished plans back to the builder. The refresh after a deploy drops such
  entries from the baseline, and keeps what it knew of pages it could not open (the coordinator's LVI-126).
- **Pages are checked at the address the criteria used**, query string included (a client's LVI-083).
- **Pages behind a sign-in can be checked:** `lv-a11y-check.sh --sign-in '<actions-json>'` (a client's LVI-081).

## 16.123.0 — 2026-12-31

- **New skill: `/lv-prototype`.** For something that works but feels wrong. You and Claude change a throwaway local
  mock-up together, today's screen beside the proposed one, and no product code changes. It ends with a brief, a
  contract for whatever the mock-up faked, and one held group of tickets that nothing builds until you say so. The
  saved mock-up is checked for personal data first. `/lv-spec` reads it, and `/lv-accept` opens it beside the build.
  Works in a project and in a coordinator (the coordinator's LVI-114).

## 16.122.0 — 2026-12-31

- **Production pushes can be spaced out instead of counted.** With `orchestrator.autonomy.push_gap_minutes` set,
  the daemon waits that long between two pushes, asks nobody, and ships whatever finished meanwhile in the same
  push. It starts no deploy after one that left production unhealthy until a person has answered. `/lv-tray` and the
  rack show the time a waiting push may go. `max_pushes_per_day` gives pushes a daily ceiling of their own (the
  coordinator's LVI-128).

## 16.121.0 — 2026-12-30

- **Locks hold on Ubuntu 26.04.** Its new `mkdir` can tell two programs they both made the same folder, and every
  lock is a folder, so two workers could still take one job there. Making one now goes through `lv_mkdir_new`,
  which only one of them can win. macOS and Ubuntu 24.04 never had the fault.
- **One dispatcher for the whole machine, watch-only.** `lv-dispatch.sh trial` watches for 72 hours, starts nothing,
  and writes down which job it would have started each minute, in your project order. `lv-dispatch.sh report` sets
  that beside what the daemons did. It is step 1 of `docs/proposals/global-coordinator.md`.
- **A dry-run sweep changes nothing.** It could reset a plan's attempts and hide its progress from the daemon.

## 16.120.1 — 2026-12-30

- **An unattended worker can file a bug that quotes a forbidden command.** The permission guard refused the filing
  itself when it was run the way the skills say to. Only the two bug-filing scripts are let through, and running
  such a command is refused as before.

## 16.120.0 — 2026-12-30

- **A lock can no longer be held by two programs at once.** When its owner had died, every program waiting for
  it removed it, and the second one deleted the lock the first had just taken. That could start two workers on
  one plan.
- **Accessibility checks work on pages with a strict content security policy.** They used to fail before
  checking anything, so those pages went unaudited.
- **Layout and accessibility checks refuse to judge the wrong page.** Actions that end on another page, or a page
  that answers with a server error, are an error rather than a verdict. Text inside a closed `<details>` is no
  longer measured.
- **"None" in a plan's E2E Scope means none**, however it is worded. `lv-suite-run.sh --e2e-scope-from <plan.md>`
  reads the section, and `/lv-test` uses it.
- **The dependency audit tries again when a tool fails without a word**, up to three times, and logs which tool
  ran. It is still a failure if the silence continues, and an unreadable audit is never reused.
- **Replaying saved browser checks moves only the app's own address**, not a sign-in server's on another port.
- **Starting a plan's app from the main folder starts the plan's version**, not develop's, and a saved browser
  check records the commit it ran on. Informational log lines no longer count as startup warnings.
- **A library sweep groups issues by cause.** It takes the oldest issue's cause first, then the causes that close
  the most issues, instead of the three oldest reports.
- **A test run waiting in the queue is not treated as hung.** The three-hour limit on a parked worker counts from
  when its tests start.
- **Passwords typed by a browser check are not saved with it.** Replaying one needs `LV_TEST_PASSWORD`.
- **Fewer plans sent round again for nothing.** A finding tracked as its own bug no longer sends a finished plan
  back to the builder; a built plan whose worktree was removed gets it back; deferring a criterion no longer
  withdraws the approvals of the plans built on it.
- **Specs and reviews ask for more:** a test for every sign-in claim a page shows, a fault test before the only
  copy of data is deleted, and no test that measures the whole process while others run.
- **A bug handed from one worker to another is not started a third time.** The first worker's exit used to delete
  the second one's claim.
- **Smaller fixes:** a date quoted in a review finding is not the review's date; "Not found at the sources" is
  not a new version; bugs filed into an open group do not start a surge; an answer an agent gives to a gate is
  recorded as an agent's.

## 16.119.0 — 2026-12-30

- **The rack draws correctly in a small window.** Rows wider or longer than the window used to wrap and push the
  board down, so parts of it were drawn twice. Long lines now break where they should, blank rows give way first,
  a resize redraws from clean, and a window that is too short says so.
- **The machine line is short and coloured**: `cpu 30% · load 8.0/12 · mem 6/96G · disk 2.6T free · tests 1/2`.
  Green is fine, yellow is busy, red is in trouble.
- **The services list (`v`) fits the window and says what each service is.** Under the list, the selected service
  shows its label, its address and what must be running first.

## 16.118.0 — 2026-12-30

- **Work waiting for you gives up its place in line.** A follow-up can wait with `clear:<project>:<IDs>`: a plan
  that has sat at a gate for five minutes, is held, or needs one that is, no longer holds up what comes after it.
  `done:` still means done.
- The rack no longer prints `wf_file_mtime: command not found` over the board (broken in 16.117.0).

## 16.117.0 — 2026-12-30

- **See what the machine is doing, and what test runs cost** (the coordinator's LVI-119, first stage). The rack
  shows a machine line: CPU, load, memory, disk and slots in use. Press `p` for what each running job uses and
  what each project's test runs usually take. Every test run now records its running time, processor time and
  peak memory. Nothing starts or waits on these numbers yet.
- **Proposal: one dispatcher per machine** (the coordinator's LVI-118), in `docs/proposals/global-coordinator.md`.
  Nothing is built.

## 16.116.0 — 2026-12-30

- **Follow-ups: "when this finishes, do that"** (the coordinator's LVI-120). Press `f` on the rack, or use
  `lv-followup.sh`, to queue what should happen once a plan, an intake group, a deploy, a harness issue or
  another follow-up is done, or at a set time. Routine steps (start or stop a daemon, release a hold, seal a
  group, boost a plan) run as plain script. An instruction in your own words costs one unattended worker under
  the permission baseline, and anything that needs your yes waits on the rack as "needs you". It works with no
  rack open.

## 16.115.0 — 2026-12-30

- **One project order for the whole machine** (the coordinator's LVI-117). Press `o` on the rack, pick a
  project, and its full test suites go first; every project that was above it moves down one. A run
  already waiting follows the new order at once, and a running suite is never stopped. While a
  higher-ranked project has work under way, everything below it shares one suite slot. A run that has
  waited four hours (`suite: maxWaitHours:`) goes to the front once. With no order set, nothing changes.
- **Boost one plan or bug** ahead of every project (`b` on the same screen, or `lv-order.sh --boost`). The
  unfinished work it depends on comes with it, and the boost ends by itself when the plan is complete.
- With an order set, only a live project's deploys and releases still go ahead of it.
- The rack shows each project's rank, its queued suites (`3 ahead 40m`) and its held plans (the
  coordinator's LVI-113). `lv-order.sh` and `lv-rack.sh --order` print the same.
- New hook `project-ranking`: the owner's own ranking, which the order starts from and follows until a
  person picks.

## 16.114.5 — 2026-12-28

- `orchestrator: maxLoad:` in `~/.config/levain/config.yml` (or `LV_MACHINE_MAX_LOAD`) holds new work
  on a busy machine (the coordinator's LVI-112). Past that 1-minute load, no worker, and no test suite,
  starts beside another in any project. The first of each always starts, and nothing running is
  stopped. Unset, nothing changes.

## 16.114.4 — 2026-12-28

- A filtered test run that selects every test now queues as a full suite (the coordinator's LVI-111).
  With `testScopes: unit: <Project>.Tests` and one test project, each verify ran the whole suite from
  the filtered pool, so up to four whole suites ran at once on a 12-core machine. Under `dotnet test`,
  a filter naming every test project now takes the full-suite slot. Which tests run does not change.
- `suite: cores:` in `~/.config/levain/config.yml` (or `LV_SUITE_CORES`) caps the cores one suite run
  spreads over. .NET reads it as `DOTNET_PROCESSOR_COUNT`; other runners can use `LV_SUITE_CORES` in
  their own command. Unset, nothing changes.
- Filings no longer start a surge on an overloaded machine: when the 5-minute load is past twice the
  cores, the filer is told and `lv-surge.sh` still starts one by hand.

## 16.114.3 — 2026-12-23

- A registry update no longer leaves a plan's findings behind when another worker's merge has the
  working tree stashed (a client's LVI-004). `lv-commit.sh` committed `REGISTRY.md` alone and exited
  0 while `findings.md` sat in the other worker's stash. It now waits for the stash to be restored and
  commits the rest, or exits 1 naming what is missing.

## 16.114.2 — 2026-12-23

- The accessibility check no longer charges a plan for a violation in the shared layout that is already
  known on another page (a client's LVI-090). The baseline knew a header button only on the one page a
  plan had visited, so the same button on every other page read as new and sent plans back to the
  builder. An element in the header, nav or footer whose rule and target are in the baseline for any
  page is now one report-only line. A page's own content is judged per page, as before.

## 16.114.1 — 2026-12-23

- A suite that dies while still waiting for a suite slot now says it never ran, instead of reading as
  a failed suite (a client's LVI-003). A reboot had ended about twenty queued suites at once, and each
  was reported as red. The verdict is `SUITE_RESULT=fail (never ran — …)`, marked inconclusive so no
  deploy or regression records it as a failure, and the skills run it again. A suite killed without
  leaving any verdict no longer reads as queued or running for ever: `lv-suite-wait.sh` sees that its
  process is gone and reports it.

## 16.114.0 — 2026-12-22

- The monthly dependency check no longer files upgrades a project cannot take or has already
  declined (the coordinator's LVI-108). A NuGet major with builds only for a newer .NET than the
  project targets is skipped, and so is a major closed as won't-fix, until the next major. In both
  cases the newest usable release is offered instead, so patches on the line you stay on are no
  longer hidden behind the newer major.
- New setting `deps.hold_runtime` (for example `dotnet:10`) postpones a runtime upgrade with no
  expiry, in a project's `levain.yml` or in the operator's `~/.config/levain/config.yml` for every
  project on that runtime. Vulnerability findings are never held.

## 16.113.0 — 2026-12-19

- The rack's daemon menu has a new line, "run the feedback sweep now (f)", in a project that declares
  `intake:`. It runs one tester-feedback sweep (`lv-intake.sh --run`) at once and shows its status, so a
  tester's report no longer waits up to `intake.everyMinutes` for the daemon's next tick.

## 16.112.1 — 2026-12-19

- Five shellcheck warnings that failed the public CI after 16.112.0 are fixed: two pipefail races on
  `grep -q`/`grep -m1` in a pipe (the intake triage, the staging reviewer), a misquoted plan glob,
  and two unused test variables. No behaviour changes.

## 16.112.0 — 2026-12-19

- On a project that declares staging, a separate worker now reviews the batch before it reaches
  production. Once the full regression is green on the release tip, the sweep starts
  `lv-staging-review.sh`: a fresh model on `orchestrator.models.securityReview`, with no tools,
  handed the whole `main..release` diff as data. It writes the report, files a security bug for
  each finding of a REJECT, and records the verdict. The deploy worker no longer reviews its own
  batch, `--record-review` refuses any other unattended caller, and deploys wait for the review. A
  diff over `stagingReview.maxDiffBytes` is left to a person (the coordinator's LVI-107).
- The promote guard now fails closed on a staging project: a promotion check that crashed, is
  missing or errored refuses the merge into `main` and its push, where before only a refusal did.
- The staging promotion's post-ship checklist now finds the batch's plans from the registry and the
  tree as well as from commit subjects, so a plan whose commits do not name it can no longer slip
  past with unticked items (the coordinator's LVI-107).

## 16.111.0 — 2026-12-19

- Workers are capped across the whole machine, not only per project. Each worker holds one of the
  machine's worker slots, set by `orchestrator.machineWorkers` in the operator's
  `~/.config/levain/config.yml` (default max(4, cores / 2)). With none free, a spawn is skipped
  without charging an attempt and the next sweep tries again, deploys and releases first.
- A usage limit now holds every daemon on the machine, not only the one whose worker hit it:
  they share one login. Before, each daemon kept starting workers until one of its own hit the
  limit. (The coordinator's LVI-106.)

## 16.110.2 — 2026-12-18

- `lv-intake.sh` runs Python through `lv_python`, as the rest of the library does, so feedback
  intake works where Python 3 is `python` or `py -3` (Windows), not only `python3`.

## 16.110.1 — 2026-12-18

- The public release job takes the previous Release to be the highest one below the new minor, by
  version, not the most recently created: Releases backfilled for older versions (the
  coordinator's LVI-088) would otherwise have made the next minor's notes reach back to 1.0.

## 16.110.0 — 2026-12-18

- **Testers' feedback is consumed by a script** (the coordinator's LVI-077). A new `feedback-source` extension hook (a pack implements it; the default is no source) lists, fetches, sets the status of and replies to entries. `lv-intake.sh`, run by `/lv-intake` or by the daemon when `intake.enabled: true`, triages each new entry with one tool-less, schema-checked model call into BUG (normal lane), BRIEF (at Exploring, with questions for the requester) or ESCALATE (a bug held by a floored gate for a person). The script, not the model, makes the final call, using the express limits and `lv-lane.sh scope` (new). It files only the rewrite, with links stripped. Each entry is filed once, capped per run and per day, and the status and reply go back to the source. It refuses unless `intake.audience: testers`, so a live site's support messages are never swept. See `docs/intake.md`.

## 16.109.0 — 2026-12-18

- **A live project can declare staging and keep the pre-launch posture up to it** (the coordinator's LVI-076). `projectProfile.staging` (`deploy_target`, `set_by`, `set_on`; opt-in, live projects only) keeps self-answered question gates, eyes criteria to the post-ship checklist and `testMode: relaxed` for everything up to release and the staging deploy (`lv-staging-deploy.sh`, the new `staging-deploy` hook, run by `/lv-release` step 8a). The promotion to main stays strict: `lv-staging-promote.sh --check` refuses it until the full regression is green on the exact release tip, a security review of the whole main..release diff is recorded as approved (`--record-review`, `/lv-deploy` step 2d), and every post-ship item in the batch is ticked. `lv-guard-promote.sh` enforces it on the merge and the push, and the dispatcher withholds DEPLOY and schedules the regression meanwhile. Lanes, `production-push`, the permission baseline and the never-bypassed list do not loosen. `lv-profile.sh --show` names each environment's posture; `--check` reports an incomplete declaration. A project without one behaves exactly as before.

## 16.108.0 — 2026-12-18

- Contributor-sourced work is the operator's to approve. A filing marked `--contributor <ref>` (`lv-bug-new.sh`, `lv-dep-notify.sh`; every `lv-inbox.sh accept`) records a `**Contributor:**` field and a `contributor-source` event, and either one marks the work and every plan specced from it. Its spec-approval parks for the operator even pre-launch and with `--recommend`. Every unattended close of it is refused. `lv-registry-update.sh` refuses `draft -> ready` without the operator's own approve for that revision. `lv-lane.sh` gives it no express or trusted lane, `lane.default` included. Inbox `spec` issues are now filed, carrying the contributor's draft for `/lv-spec` to adopt, and the brief template gains a `Checked against` line (the coordinator's LVI-084).

## 16.107.1 — 2026-12-18

- `lv-bug-close.sh` run from a feature worktree now closes the bug on develop. Before, it moved the bug only inside the worktree; `lv-commit.sh` found nothing to commit on develop, and the script still printed "→ closed". It now also refuses to report a close whose move was not committed (a client's LVI-089).

## 16.107.0 — 2026-12-18

- When a gate answer abandons or supersedes another plan ("abandon PLN-026", or `--disposes PLN-026`), closing the gate now puts a `disposed` gate on that plan. The dispatcher skips it, and `lv-registry-update.sh` refuses every transition except to `abandoned`. `lv-abandon.sh` withdraws the gate when the decision is carried out, or when the plan that decided is abandoned instead. Before, the decision was written only into the deciding plan's findings, and the other plan's running worker approved it and started building a minute later (a client's LVI-014).

## 16.106.3 — 2026-12-18

- `lv-bug-consume.sh` refuses (exit 2) to link a bug that is already triaged into a different plan. It used to print `linked to` the new plan and overwrite the bug's `Plan:` field, so two concurrent spec runs each folded the same four bugs and two draft plans claimed them. `--force` still relinks, for an operator's repair, and `/lv-spec` tells the worker to leave such a bug with the plan that has it (a client's LVI-013).

## 16.106.2 — 2026-12-18

- An unattended `/lv-spec` no longer recommends grouping bugs in a `needs-input` gate. Grouping is the overseer's verb and refuses a worker, so a pre-launch self-answer that prescribed `lv-bug-group.sh open … seal` left the next worker an order it could not run. Step 1c says how a worker specs related ungrouped bugs together: claim each one, then fold it or leave it, and leave any bug another worker holds or another plan already took. The refusal now names those moves (a client's LVI-012).

## 16.106.1 — 2026-12-18

- Pre-launch `spec-approval` reads a markdown-bold `**Security verdict:** Approved` as Approved. The parser left a leading space behind, so a plan with three approving security reviews was self-answered `reject` and sat in draft with nothing to fix (a client's LVI-079).

## 16.106.0 — 2026-12-18

- Filtered and smoke suite runs now take a slot from a second machine-wide pool (`suite-slots-scoped`, `max(2, cores/4)` by default; `LV_SUITE_SCOPED_SLOTS` or `suite: scopedSlots:`). They never wait behind a full suite, but they no longer run without limit: one morning, 28 suite processes across six projects ran at once, most of them scoped runs, each doing its own build. A run started by hand waits at most 10 minutes (`LV_SUITE_ATTENDED_MAX_WAIT`), then runs anyway with a warning (a client's LVI-081).

## 16.105.0 — 2026-12-18

- `deploy-all.sh --publish-only` runs only the library-publish hook. With no flag, when every path changed since the last full deploy is under `tests/`, `.github/` or `docs/`, or is `CHANGELOG.md` or `VERSION`, it says so and publishes without touching any client, so a test-only or CI-only fix no longer writes a harness sync commit into every client. `--force` now means "deploy to every client anyway". The last deploy is recorded in a gitignored `.last-deployed`. Also fixed: a publisher that printed nothing made `deploy-all.sh` exit 1 after a good publish (a client's LVI-080).

## 16.104.9 — 2026-12-18

- The daemon no longer dispatches a release when `develop` is ahead of `release` only by `deploy-all.sh`'s harness sync commits. Each library deploy used to make a release due in every client, running the full suite for a version stamp; the sync now ships with the next real release, and a manual `/lv-release` still releases it (a client's LVI-079).

## 16.104.8 — 2026-12-18

- `tests/headless.sh`'s fixture server no longer does a reverse DNS lookup of 127.0.0.1 before it reports
  its port (`HTTPServer.server_bind` calls `socket.getfqdn`), which stalled past 20s on the macOS
  runners.

## 16.104.7 — 2026-12-18

- `tests/ci/suite.sh` prints the indented detail a test writes under each failed check, not only the ✗
  line, so a public CI failure shows its expected and actual values.
- `tests/orchestrator.sh` reports each concurrent `lv-counter-next.sh` call's exit status, ID and stderr
  when the two collide.

## 16.104.6 — 2026-12-18

- `lv-issue.sh`: three reports filed at once into a missing `WORKFLOW-ISSUES.md` no longer lose one. The
  file is created whole, by hard-linking a finished header into place; with noclobber alone, a second
  filer could append into the still-empty file before the first wrote its header over that entry.
- `tests/headless.sh` prints python3's stderr when its fixture server never reports a port.

## 16.104.5 — 2026-12-18

- Native Windows Git Bash: plan-body fingerprints work. `lv-portable.sh` stands in for `shasum`, a Perl
  script Git for Windows does not put on PATH, with `sha<N>sum` (same output), so `lv-review-stamp.sh`
  no longer fails with "could not fingerprint".
- Tests that hung or flaked on the public macOS runners: the fake keys in `tests/hooks.sh` and
  `tests/security-scan.sh` come from `$RANDOM`, not an unbounded `/dev/urandom` pipeline; the PyYAML
  frontmatter check is skipped where python3 has no `yaml`; `tests/headless.sh` waits up to 20s for its
  fixture server; `tests/orchestrator.sh` waits for the changed-stall event, not a fixed 3s.

## 16.104.4 — 2026-12-18

- `tests/core-loop.sh` prints `lv-review-stamp.sh`'s own output when it fails, to diagnose its failure on
  the Git Bash leg.

## 16.104.3 — 2026-12-18

- The orchestrator reads a release tip's commit time as epoch seconds. With git 2.45 or later a UTC
  `%cI` ends in `Z`, which BSD `date` cannot parse, so on macOS a red-suite question whose tip had
  since moved was never withdrawn.
- `tests/ci/suite.sh` writes each test's output to a file instead of capturing it, and kills a file
  still running after `LV_CI_TEST_TIMEOUT` seconds (default 1200), reported as TIMEOUT: a capture
  waited on any child a test left holding the pipe, and the public macOS suite ran into its job
  timeout.

## 16.104.2 — 2026-12-17

- `lv-issue.sh` creates WORKFLOW-ISSUES.md with an exclusive create, so concurrent reports into a
  missing file no longer let one overwrite another's fresh entry with a bare header.

## 16.104.1 — 2026-12-17

- `tests/core-loop.sh` and `tests/portable.sh` pass `check-shellcheck.sh`: empty assignments are
  written `''`, and the closed-bug check globs instead of `ls | grep`.

## 16.104.0 — 2026-12-17

- `tests/windows-portability.sh`, a static check in the local suite and a blocking job on public CI
  (ubuntu-latest): it fails on a tracked `*.sh` holding a CR, a missing `.gitattributes`, `ps -o`
  or a bare `python3` call in shipped shell outside `lv-portable.sh` (comment lines excluded, as in
  the `sed -i ''` guard), a tracked path holding `: * ? " < > | \` or a Windows-reserved name, and
  two tracked paths that differ only in case. Each rule is shown to fire against a fixture.
- `tests/core-loop.sh`: the core pipeline scripts in an installed project through `lv-exec.sh`, and
  `install.sh`'s atomic replace while a bash process holds installed scripts open.
  `tests/portable.sh` covers `lv-portable.sh` and the WSL2-only refusals on any host, through
  `LV_TEST_UNAME` (tests only) and a stub MSYS `ps`. `tests/windows/native-claude.sh` asserts the
  orchestrator's refusal under Git Bash instead of driving it.
- Public CI on Windows: the Git Bash install smoke clones with `core.autocrlf true`, as a default
  Git for Windows user does; a Git Bash core-loop job runs `tests/core-loop.sh`; the full suite runs
  under Git Bash weekly only (continue-on-error, 300 minutes); the WSL smoke clones onto the
  Windows drive with the same default. The Git Bash smoke and core-loop jobs start as
  continue-on-error and flip to blocking, and join the badge, after three green public runs.
- `tests/workflows.sh` accepts a job whose guard is narrowed further (`<guard> && <condition>`), as the
  weekly Git Bash suite's is.

## 16.103.0 — 2026-12-17

- Levain states a Windows support tier and enforces it (the coordinator's LVI-105). WSL2 is
  supported like Linux. Native Windows Git Bash runs `install.sh`, `lv-doctor.sh` and the core
  pipeline: the registry, bugs, counters, claims, plan info, `lv-issue.sh` and `lv-exec.sh`. The
  background services are WSL2-only there and, under Git Bash, exit 3 with `needs WSL2 on native
  Windows, see README#windows` before they start anything: every `lv-orchestrate.sh` mode (drive-one
  too: its workers are the same detached trees), `lv-services.sh` start, stop, log, console,
  redeploy and beacon, `lv-runner-stop.sh`, `lv-suite-run.sh --detach` and `lv-docker-up.sh`. The
  README has a Windows section, and `lv-doctor.sh` prints the tier it detected as its first line.
- `scripts/v2.00/lv-portable.sh`, sourced by every script that needs it: `lv_python` runs Python 3
  as `python3`, then `python`, then `py -3`, taking a candidate only if `--version` says Python 3
  (never the Store stub), and caches the choice; `lv_strip_cr` strips the CR native tools print,
  as a filter or as a wrapper that keeps the command's exit status; `lv_ps_comm`, `lv_ps_ppid`,
  `lv_ps_pgid`, `lv_ps_start`, `lv_ps_command` and `lv_ps_stat` are exactly the `ps -o` calls they
  replace on macOS, Linux and WSL, and read `ps -p` columns on MSYS, empty where MSYS has nothing.
  Every python3 call and `ps -o` call in `scripts/v2.00` and `install.sh` goes through them, and
  every captured python or jq output is CR-stripped. On macOS and Linux nothing changes:
  `python3` is still the interpreter. The frozen `scripts/v1.x` generation is left as it is.
- `install.sh` writes every generated file with LF whatever the library checkout's line endings,
  retiring an old build no longer fails the install when a file in it cannot be removed, and
  `settings-merge.py` writes `settings.json` with LF under a native Windows Python.
- `.gitattributes` names `*.sh *.py *.md *.yml *.yaml *.json *.tmpl` (and `*.js *.txt`) `text eol=lf`
  and marks images, archives and `*.pyc` binary.

## 16.102.7 — 2026-12-17

- `tests/suite-rerun.sh` starts its fixture repository on `develop`: a bare `git init` named it `master`
  on Ubuntu, where the flaky-bump commit is refused, and the public Ubuntu suite failed on it.

## 16.102.6 — 2026-12-17

- A `.gitattributes` checks every text file out with LF line endings, so a Windows clone under
  `core.autocrlf=true` no longer hands bash a CR: `lv-exec.sh` read the generation from a CRLF
  `scripts/version-map.txt` as `v2.00\r` and found no directory for it.

## 16.102.5 — 2026-12-17

- The public release job finishes on a later push what a failed run started: a minor's Release is
  due until it exists, whichever patch is pushed, and a minor whose X.Y.0 commit carries other
  workflow files than the pushed one gets its Release on the pushed commit, since the workflow
  token may not tag the older one.

## 16.102.4 — 2026-12-17

- `tests/error-signatures.sh` builds its fake live-key fixture from two strings, so the source holds no
  key-shaped literal and a public push is no longer refused by push protection.

## 16.102.3 — 2026-12-17

- `check-shellcheck.sh` passes its own check: a comment that began with the word `shellcheck` was
  read as a malformed directive (SC1072/SC1073) once the script was tracked.

## 16.102.2 — 2026-12-17

- The public `shellcheck` job asserts there is no real `claude` on the runner first, like every
  other job, so `tests/workflows.sh` holds for it.

## 16.102.1 — 2026-12-17

- `tests/client-reports.sh` gives the same result on every run, on Linux too, and gates the public
  suite again (the coordinator's LVI-098). Its run-to-run variation was the `grep -q` pipefail
  race fixed in 16.101.2; what was left was deterministic: two `lv-commit.sh` fixtures ran a bare
  `git init`, which names the branch `main` under macOS's Command Line Tools git and `master` on
  Ubuntu, and `lv-commit.sh` rightly refuses plan content on `master`. They now start on
  `develop`. The non-blocking Linux quarantine of the file in `suite.yml` is gone.

## 16.102.0 — 2026-12-17

- `./check-shellcheck.sh` runs shellcheck `-S warning` over every tracked shell script and fails
  only on findings not in the committed `shellcheck-baseline.txt` (the coordinator's LVI-099).
  The baseline keys each accepted finding by file, code and the flagged line's text, so moving a
  line does not make it new; it records the shellcheck version it was built with (0.12.0) and
  warns, without failing, when the local one differs. `--update` rewrites it. 333 findings are
  baselined, 244 of them unused variables; the 611 real faults it started from are fixed in
  16.101.1 and 16.101.2. Public CI runs it as a `shellcheck` job with the v0.12.0 release binary,
  checked against its SHA-256.

## 16.101.2 — 2026-12-17

- The library's tests no longer fail at random under `set -o pipefail` (the coordinator's LVI-099):
  their 454 `producer | grep -q` checks drop `-q` and send grep's output to `/dev/null`, so
  a matching check can no longer report a miss because the producer took SIGPIPE.
  `tests/rack/collector.test.sh` tests for a reader record with `compgen -G` instead of `-f` on a
  glob, and the stderr-only captures in `intake-groups.sh` and `brief-folds.sh` say so.

## 16.101.1 — 2026-12-17

- Scripts no longer misread a match as a miss under `set -o pipefail` (the coordinator's LVI-099).
  A `producer | grep -q` pipeline could fail although the text matched: `grep -q` exits at the
  first match, the producer takes SIGPIPE, and pipefail reports the producer's 141. Every such
  site in `scripts/` and `install.sh` now drops `-q` and sends grep's output to `/dev/null`, so
  grep reads to the end; the three `grep -m1` sites read a here-string. Also: unguarded
  `rm -rf "$var/..."` in `install.sh`, `lv-prune-versions.sh` and `lv-lock.sh` now refuses an
  empty root, `lv-test-scope-test.sh` states its stderr-only capture as `{ cmd >/dev/null; } 2>&1`,
  `lv-headless-common.sh` declares its shell, and `$VAR[` inside regexes is braced.

## 16.101.0 — 2026-12-17

- Public Levain shows its supply-chain hygiene (the coordinator's LVI-102): an OpenSSF Scorecard
  workflow, weekly and on every push, with its README badge; Dependabot keeping the workflows'
  actions current; every action pinned by full SHA; and each new Release carries a source tarball
  with a build-provenance attestation, so `gh attestation verify` works on it.

## 16.100.0 — 2026-12-17

- A pull request on the public repository is checked automatically (the coordinator's LVI-100):
  `.github/workflows/pr.yml` runs the suite, `check-denylist.sh --outbound` over the patch (with
  generic machine-path patterns, as a throwaway user), and the mechanical prompt-contract checks
  on each changed `SKILL.md` (`.github/scripts/skills-check.sh`). It never merges or closes
  anything; pull requests are still applied privately as patches.

## 16.99.1 — 2026-12-17

- A `SECURITY.md` says how to report a vulnerability in Levain privately, through GitHub's
  private vulnerability reporting, which versions get fixes (the latest only), and what to leave
  out of a report. `CONTRIBUTING.md` points to it (the coordinator's LVI-101).

## 16.99.0 — 2026-12-17

- The public repository runs its own checks (the coordinator's LVI-090, which also settles its
  LVI-097). `.github/workflows/ci.yml` runs the whole suite on every push to `main`, weekly, and
  on demand, on macOS, on Ubuntu and on macOS under the stock `/bin/bash` 3.2, and installs
  Levain into a fresh project on Ubuntu, macOS and Windows (Git Bash and WSL, not yet blocking),
  with a README badge. Every job is guarded to the public repository, uses no secrets and pins
  its actions by SHA. New `lv-doctor.sh` (`scripts/lv-exec.sh lv-doctor.sh`) checks an installed
  project: the tools Levain calls, that the install resolves, and that every skill's frontmatter
  parses.
- `lv-orchestrate.sh --kill-all` now stops the claude session under each worker too. It killed
  only the worker's shell, so the session kept running and kept its plan.

## 16.98.0 — 2026-12-17

- Every green `deploy-all.sh` now publishes (the coordinator's LVI-087): it runs the
  `library-publish` hook once every client is deployed, so the public copy always equals what
  clients run, and a library session that deploys by hand no longer leaves it behind. No
  publisher (exit 3) stays silent; a failed publish is reported and never fails the deploy; a
  deploy that failed anywhere, or reached no client, publishes nothing. The public repository
  gains `.github/workflows/release.yml`: each pushed version is tagged `vX.Y.Z`, and each new minor
  gets a GitHub Release `vX.Y.0` whose notes are this file's sections since the previous Release.

## 16.97.0 — 2026-12-17

- A coordinator can triage a contributors' GitHub Issues inbox (the coordinator's LVI-093). Set
  `inbox: <owner/repo>` in its `levain.yml` and run `/lv-inbox`: `lv-inbox.sh list` classifies
  open issues by their project, kind and source labels; `show` prints one with its body as data;
  `accept` files it into the labelled project through `lv-dep-notify.sh` (or an `lv-levain`
  issue into the library through `lv-issue.sh`), answers the issue with the new id and closes it;
  `decline` closes it with a reason. Issue text is untrusted: nothing is filed unless it was shown
  first and has not changed since, an unattended worker is refused, and the body is only quoted.
  Contributor `spec` issues are not filed yet; they wait for the contributor spec gate.

## 16.96.0 — 2026-12-17

- Closing a rack's terminal now ends that board (the coordinator's LVI-103). Six boards from
  closed windows had kept polling every project on old library code for days. A `--watch` board
  exits on HUP and TERM and when its terminal goes; each keeps a pidfile under
  `.claude/orchestrator/rack/boards/`, and a starting board stops the orphans it finds and says
  so. The footer counts other open boards, and a board on a newer library version than the
  running collector restarts the collector.

## 16.95.0 — 2026-12-17

- The operator answers a sweep-left issue with a command, never by editing `WORKFLOW-ISSUES.md`
  (the coordinator's LVI-104). `sweep-issues.sh --answer LVI-NNN --client <project> "<text>"`, and
  `lv-issue.sh --answer LVI-NNN "<text>"` inside a client, write `**Answer:** Decided by the
  operator <date> — <text>` directly under the entry's last `**Sweep:** left` note and commit it
  as `chore(workflow): LVI-NNN answered`. They refuse an entry that is not waiting (exit 5), not
  open (4) or missing (3). The rack's decide screen prints the exact `--answer` command under
  each decision and a `--resolve` command under each not-library entry; its `a` session runs
  those commands instead of hand-editing, and walks through not-library entries too. A blind
  sweep is told an `**Answer:**` line overrides anything written earlier in the entry.

## 16.94.0 — 2026-12-17

- A develop merge that moves a plan's build no longer has a person re-walk its criteria unless
  it touched the plan's own files (a client's LVI-060, the operator's "replay only" decision).
  `lv-manual-gate.sh` now carries a PASS from an earlier build when the diff since touches no file
  the plan's own (non-merge) commits changed — and, with `renderingSurfaces` configured, no such
  file that is a surface. Before, any surface path moved by a merge of other work re-asked every
  criterion, and a plan was accepted whole four times. It works without `renderingSurfaces` too.
  New `MANUAL_CARRIED_LIST` names each carried criterion with the build it was walked on;
  `/lv-test` records those rows as carried, keeping that build, and `/lv-accept` does not ask
  them again. `SURFACE_MOVED` now names the plan's own file that blocked a carry. Saved headless
  checks are still replayed (`lv-headless-replay.sh`).

## 16.93.0 — 2026-12-17

- Dependencies and runtimes are kept current on a schedule (a client's LVI-086). New
  `lv-deps-outdated.sh`, run by the daily scan of main once a month (the 1st, or the first scan
  after it) in its worktree of main: `deps.outdated_command`, or detected `dotnet list <sln>
  package --outdated` / `npm outdated --json`, direct dependencies only. Patch and minor updates
  go into ONE grouped Low bug, `deps: monthly update YYYY-MM` (`agent:deps`), listing package,
  from and to — skipped, with an event, while last month's is still open; it alone may take the
  operator's standing trusted lane (`lv-bug-new.sh` now allows that for it). Each major is its own
  Medium bug, `deps: <pkg> <from>→<to> major`, deduped by title, normal lane. The runtime
  (TargetFramework, `engines.node`, a dotnet or node Dockerfile `FROM` tag) counts as a major, filed
  only when at least one major behind the newest GA release still in support. Ignores live in
  `.levain/deps-ignore.txt`, in the security allowlist's format with its 90-day limit. Nothing is
  auto-merged.

## 16.92.0 — 2026-12-17

- A plan that renames or removes something documented also fixes the docs (a client's LVI-085).
  New `lv-docs-drift.sh <base>` collects what the diff removed or renamed and that no tracked
  non-markdown file still names — deleted or moved paths and their basenames (scripts included),
  config keys removed from `appsettings*.json`, `levain.yml` and `.env.example`, environment
  variable names, route templates (new `lv-route-inventory.sh --removed`) and public type names —
  and greps tracked `*.md` outside `plans/`, `bugs/`, `CHANGELOG.md`, `decisions/`,
  `docs/archive/` and the new `docs.drift.exclude` globs. Each hit is `**Docs**: <file>:<line>
  still mentions <identifier>, removed in this plan ← PLAN-SCOPED` (20 at most, then one summary
  line). `lv-verify` runs it on every plan, every lane, express included, and those findings — and
  `/lv-test`'s `**A11y**` findings — route the plan to `active`, not draft
  (`lv-findings-route.sh`): fixing docs is in scope for any plan without an amendment. `--tree`
  checks the whole repo's backticked paths by hand; it is never scheduled.

## 16.91.0 — 2026-12-17

- Pages a plan changes are checked for accessibility, with no human (a client's LVI-084). New
  `lv-headless-a11y.sh <url> [actions-json] [width] [height]` loads a page and runs actions as
  `lv-headless-eval.sh` does, then axe-core with the WCAG 2.1 A and AA rules, printing
  `[{rule, impact, target, count}]`; axe-core is pinned (4.14.1) and provisioned by
  `lv-headless-common.sh` once per machine, in its own directory beside Playwright. New
  `lv-a11y-check.sh`: `/lv-test` (new step 3d) runs it once on every distinct path its criteria
  visited, at every `accessibility.viewports` size, against the tracked
  `.levain/a11y-baseline.json` (path + rule + target). A violation at or above
  `accessibility.failOn` (default serious) and not in the baseline becomes an unchecked
  `**A11y**: <path> <rule> (<impact>) <target> ← PLAN-SCOPED` finding and the plan goes back to
  active; below it, one report-only line. The first run on a project writes the baseline (report
  only); `/lv-deploy` refreshes it against production after a green deploy (`--refresh`, committed
  on develop). `accessibility.enabled: false` turns it off. No manual criterion, no gate.

## 16.90.0 — 2026-12-17

- New production errors after a deploy are noticed by the pipeline (a client's LVI-083). New
  `post_deploy_logs_command` in levain.yml prints recent production log lines (reads
  `LV_SINCE=<minutes>`); empty, the deploy report says `post-deploy logs: not configured`. New
  `lv-error-signatures.sh` turns log lines into signatures — .NET unhandled exceptions and
  `fail:` entries as type + first frame in `namespace_convention`, Node stacks likewise, 5xx
  lines as status + route template, other `Error:`/`Exception` lines as 80 normalised characters
  (numbers, GUIDs, hex, emails, timestamps, token-like strings) — sha1 of each; raw log text is
  never stored or filed. New `lv-post-deploy-logs.sh`: `/lv-deploy` takes a 60-minute
  `--baseline` just before pushing `main`; `lv-post-deploy.sh`, unless red, starts a detached
  10-minute `--watch` that files one bug per signature absent from the baseline and from
  `.claude/orchestrator/state/error-signatures` (agent:post-deploy; High for a 5xx or ≥5
  occurrences, else Medium; `--regresses` the single plan of the release, else unknown with the
  plans listed; production_logs_url attached) and opens the `deploy-health` gate at 20
  occurrences. No rollback. The daily scan tick (`security.scanHour`) reads 24 hours and files
  new signatures the same way, deduped against open bugs.

## 16.89.0 — 2026-12-17

- Every bug that escaped a shipped plan is reviewed for which stage should have caught it (a
  client's LVI-082). A new `escape-review` daemon role, on `orchestrator.models.escapeReview`
  (default sonnet, rendered by install.sh), is dispatched for each bug filed with
  `--regresses PLN-NNN` that has no `escape.md`; concurrency 1, daemon only, beside the bug's own
  fix (its own claim; the bug's claim, gates and holds do not stop it, and it never blocks the
  fix). The new `lv-escape-review` skill reads the bug, the plan, findings, progress and receipts
  and writes `escape.md` (`Missed by: spec | verify | test | catalogue | none-foreseeable`, Why,
  Change that would have caught it). New `lv-escape.sh --file` then files an lv-issue against
  that skill (catalogue: against lv-test, proposing an entry; none-foreseeable: nothing), unless
  an open issue with the same source and class exists — then `**Covered by:** LVI-NNN` — and
  commits `escape.md` as `escape(BUG-NNN)`. It never edits code, plans or findings; no gate at any
  tier. `lv-quality.sh` reports escapes by the stage that missed them.

## 16.88.0 — 2026-12-17

- A worker the daemon spawned no longer holds a model session open while a long suite runs (a
  client's LVI-073). `lv-suite-wait.sh --park`, under a background worker (`LV_WORKER_SESSION`,
  exported by `lv-spawn.sh`), returns a verdict that is already in and otherwise writes
  `.claude/orchestrator/parked/<num>-<role>.park`, prints `SUITE_PARKED <handle>` and exits 4;
  the worker ends its turn with the item as it was. Each sweep checks every parked handle with
  `--timeout 0` (no model) and, on a verdict, resumes the same session (`lv-spawn.sh --resume`,
  `claude -p --resume <session-id>`) with `Suite <handle> finished: <SUITE_RESULT line>`; a
  failed resume starts a fresh worker of the role with the handle and receipt. Nothing else is
  spawned for a parked item; one parked over 3 hours files an lv-issue and is freed. `/lv-tray`
  lists parked workers with their wait. `lv-release`, `lv-deploy`, `lv-test` and `lv-implement`
  park when spawned by the daemon; attended sessions and drive-one runs still wait in slices.
  `lv-usage.sh` counts each message once ever, so a resumed session is charged only for what it
  adds.

## 16.87.0 — 2026-12-17

- Every unattended worker's cost is recorded (a client's LVI-081, part A). `lv-spawn.sh` starts
  each worker as `claude -p --session-id <uuid>` and keeps the uuid in
  `logs/<num>-<role>.session`; after the worker exits, new `lv-usage.sh` sums its CLI transcript
  and subagent transcripts per model (input, output, cache-write, cache-read tokens, one count
  per message) and writes `usage <ID> <role> <model> in=… out=… cw=… cr=… usd=…`, or `… unknown`
  when there is no transcript — never failing the worker. Prices are Anthropic's published
  per-model table as of 2026-12-17, overridable per model in `orchestrator.prices.<model>`; every
  dollar figure is labelled est. `lv-quality.sh` reports est. cost per plan, stage and model
  (and the monthly roll includes them), and `/lv-tray`'s quality line adds month-to-date est.
  spend. Interactive sessions are not counted. No backfill.
- Plans say how anyone will know they worked (part B). The plan template gains `## Success
  Signal` after `## Goal` (`- <outcome> — check: auto <command|URL|headless> | eyes — after: Nd`,
  default 14d); `/lv-spec` writes it for plans from a brief, and `lv-plan-lint.sh` warns
  (`LINT-WARN:`, never a failure) when a brief's plan has none — plans before 16.87.0 are left
  alone. New `lv-outcome-check.sh`, run by the daily housekeeping tick, records the day a
  complete plan is first seen on main, runs each `auto` check N days later and appends `##
  Outcome — YYYY-MM-DD` (met / not met, with evidence) to findings.md on develop; not met files a
  Low `outcome: PLN-NNN signal not met` bug (agent:outcome-check) and never reopens the plan.
  `eyes` signals go onto the post-ship checklist with their due date. `lv-quality.sh` reports
  the signal-met rate.

## 16.86.1 — 2026-12-17

- The security audit no longer starts the moment a daemon first sees a never-audited project: its
  clock starts then (`audit.first-seen`), and the first periodic audit follows
  `security.auditEveryDays` later, so an upgrade does not launch an opus audit in every project
  at once (`lv-orchestrate.sh --security-audit` still runs one now). The `lv-security-audit`
  skill gains help/usage, its empty case and a decision table.

## 16.86.0 — 2026-12-17

- A `security-audit` daemon role (a client's LVI-080): a whole-project security review by an
  unattended worker on `orchestrator.models.securityAudit` (default opus), following the new
  `lv-security-audit` skill. Due every `security.auditEveryDays` (new key, default 30; a project
  never audited is due), once in the 14 days before `projectProfile.live_from`, or by hand with
  `lv-orchestrate.sh --security-audit`. One run per window (`lv-security-audit.sh`), spent at
  launch, under the spawn budget; only the daemon's sweep starts a calendar audit. It reads the
  source, `lv-route-inventory.sh`, the catalogue and runs checks against a local or stage build —
  production gets passive GETs only — and writes only bugs (`--source agent:security-review`,
  after grepping `bugs/` for a match) and `plans/security-audits/YYYY-MM-DD.md`. Documented in
  `docs/orchestrator.md`'s roles table.

## 16.85.0 — 2026-12-17

- The daemon scans `main` once a day (a client's LVI-079). New `lv-security-daily.sh` runs
  `lv-security-scan.sh --tree` in a detached worktree of `main` at or after `security.scanHour`
  (new key, default 06, local), once a local day, and files each new high or critical advisory
  that is not allowlisted and that no open bug names as `security: <package> <advisory>` (High,
  `--source agent:security-scan`, `--regresses pre-existing`). Only the daemon's sweep starts it,
  never a one-off `--sweep`. `/lv-tray` shows the last scan's age, so a project without the
  daemon sees how stale it is (`lv-security-daily.sh --now` runs one by hand).

## 16.84.0 — 2026-12-17

- A security catalogue (a client's LVI-078): `catalogue/security/web.md`, installed with the
  skills under `.claude/docs/catalogue/`, writes down once the weaknesses that recurred across
  projects — SEC-RATE, SEC-ENUM, SEC-REDIRECT, SEC-CSRF, SEC-HOST, SEC-XACCT, SEC-ROLE,
  SEC-HEADERS, SEC-PASSWORD — each with applies-when, criterion text and a check template.
  New `lv-security-catalogue.sh --match PLN-NNN` proposes the entries whose applies-when
  matches the plan's `### Entry points`, as `[security]` Chrome-Assisted criteria with `[start:]`
  tokens; `/lv-spec` adds them. New `lv-headless-http.sh` (curl: status, headers, body, local
  redirects, cookie flags, `--same-as-data` for enumeration; never prints a cookie value) is
  `lv-headless-run.sh`'s new `http` runner, so the checks are saved and replayed. New
  `security.baseline: [SEC-…]` runs the listed checks on the release tip through `lv-regress.sh`,
  report only (`REGRESS_SECURITY_FAIL` / `_STALE`, and a line in `/lv-tray`). New keys
  `security.minPasswordLength` (12), `security.attemptLimit` (5), `security.returnParam` and
  `security.paths.*` fill the checks.

## 16.83.0 — 2026-12-17

- Plans carry a `## Security` section, and a plan that touches auth or route policy, secrets, a
  new endpoint or form, user input stored or echoed, or persistent user data must fill it (a
  client's LVI-077): Assets, Entry points (each saying who may call it), Trust boundaries, Abuse
  cases (`AC<n>`, attacker, action, expected refusal) and Security events logged. Every abuse case
  needs an automated `## Tests` row tagged `[security]`; a Manual criterion is allowed only when
  marked `(external)`. New `lv-plan-lint.sh` checks it; detection is the new
  `lv-lane.sh security-detect`; `/lv-spec` lints before the review and treats a fail as Critical.
  Such a plan's spec review runs on `orchestrator.models.securityReview` with a threat-model
  checklist and ends in a `Security verdict:`. Pre-launch, `spec-approval` is self-answered
  `approve` only when that verdict is Approved, `reject` (back to draft) otherwise, with no human
  gate added. Not retroactive: plans whose WF version predates 16.83.0 are exempt.

## 16.82.0 — 2026-12-17

- After /lv-deploy pushes `main`, the harness confirms the deploy ran and production is healthy (a
  client's LVI-076). New `lv-post-deploy.sh` watches the GitHub Actions run for the pushed commit
  (`gh run watch`, 20 minutes) when the project deploys through Actions (`deploy.workflow`, or a
  workflow with a push trigger on `main`), waits for `production_url` + `health_path` (new key,
  default `/health`) to answer for 5 minutes (`lv-wait-healthy.sh --url`), and runs
  `post_deploy_smoke` (new key) with `PRODUCTION_URL` exported. A red result opens a new
  `deploy-health` gate, never self-answered, listing the batch's plans and their Rollback
  sections, and logs the event; there is no automatic rollback. Nothing configured reports
  `post-deploy: not configured`, not an error. An optional `post-deploy-check` pack hook gets the
  verdict.

## 16.81.0 — 2026-12-17

- Each bug can say which shipped plan it escaped from, and the pipeline reports its own quality (a
  client's LVI-075). `lv-bug-new.sh --regresses PLN-NNN|pre-existing|unknown` writes
  `**Regresses:**` in bug.md; /lv-bug proposes the plan from `git log` on the files named, workers
  name one only when a completed plan clearly owns the code, and verify's BROAD-SCOPE bugs say
  `pre-existing`. New `lv-quality.sh [--days 30]` reports escape rate, security escape rate
  (`security:` titles), fix cycles per plan, median time in each state and verify's clean-pass
  rate, from `transition` events and bug headers; `--summary` is one line, shown by /lv-tray;
  `--roll` writes and commits a tracked `plans/metrics/YYYY-MM.md`, which the daemon's daily
  housekeeping does on the first run of each month. No backfill.

## 16.80.0 — 2026-12-17

- Each committed state change is in events.log (a client's LVI-074). After its commit succeeds,
  `lv-registry-update.sh` appends `transition <ID> <from>→<to> <who>` through lv-event.sh, `<who>`
  being `worker:<role>` for an unattended worker and `human:<git user>` otherwise. A failed commit
  writes none, and neither does `--no-commit`. events.log stays local; `lv-quality.sh` reads it.

## 16.79.0 — 2026-12-17

- lv-verify's security reviewer runs on a model able to judge authorization, limits and data flow,
  and sees every entry point the plan changed (a client's LVI-073). New key
  `orchestrator.models.securityReview` (default sonnet, opus allowed); install.sh renders it into
  the reviewer's `Agent(model: …)` line, found by its `<!-- lv:model securityReview -->` marker.
  The reviewer gets the full `git diff develop...HEAD`, the plan's Goal, Steps and `## Security`
  section, the `lv-security-scan.sh` receipt, and the output of the new `lv-route-inventory.sh`
  (a documented heuristic listing ASP.NET `Map*`/`[Http*]`/`[Route]`/`[Authorize]`/
  `[AllowAnonymous]`, Express-style `app.|router.<verb>(` and file-based routes in a diff, or the
  whole tree with `--tree`). For every new or changed entry point it must answer authentication,
  authorization rule, attempt limit, input validation, redirect targets, Host-header use and whose
  data it returns, and its checklist names attempt limits, enumeration, open redirect, CSRF,
  Host-header trust, cross-account access, cookie flags and security headers.

## 16.78.0 — 2026-12-17

- A credential is refused before it is committed, by harness and human commits alike (a client's
  LVI-072). `lv-commit.sh` runs `lv-security-scan.sh --secrets --staged` on the paths it commits
  and refuses on a hit, printing only `file:line rule`. install.sh now installs a `pre-commit` git
  hook running the same scan; a project's own non-Levain `pre-commit` is moved to
  `pre-commit.local` and run first, and a re-install is idempotent. `LV_SECRET_SCAN=skip` bypasses
  it, logged to events.log with the user; `lv-spawn.sh` unsets it, so unattended workers never
  have it.

## 16.77.0 — 2026-12-17

- New `lv-security-scan.sh`: dependency audit, secret scan and an optional SAST command, run
  deterministically with a receipt, like the suite's (a client's LVI-071). Modes `--diff <base>`
  (verify), `--tree` (release, deploy, the daily scan) and `--secrets --staged` (commit time).
  The audit is detected (`dotnet list <sln> package --vulnerable --include-transitive`,
  `npm audit --omit=dev --audit-level=<failOn>`) or set in `security.audit_command`; secrets use
  gitleaks when installed, else built-in patterns, and are reported as `file:line rule`, never a
  value. Receipt: `SECSCAN_AUDIT=` / `SECSCAN_SECRETS=` / `SECSCAN_SAST=` (`pass`,
  `fail (<n> critical, <n> high)`, `skipped (<why>)`), `SECSCAN_LOG=`, `SECSCAN_TREE=`, reused for
  the same tree and config for 24 hours. An allowlist (`.levain/security-allow.txt`) needs an
  expiry at most 90 days out. lv-verify runs `--diff` and files diff-introduced findings
  `← PLAN-SCOPED`, pre-existing ones `← BROAD-SCOPE BUG-NNN`; **/lv-release and /lv-deploy now run
  `--tree` and refuse on a fail at every tier** (`security.release_gate: off` turns the refusal
  off). A part skipped for a missing tool warns while pre-launch and refuses once live; the
  library installs nothing, and /lv-tray names the missing tool. Keys in `config.example.yml`.

## 16.76.0 — 2026-12-17

- A change touching auth, secrets or a security-tagged plan always takes the full path (a client's
  LVI-070). Under a trusted express declaration on a pre-launch project, the auth or route-policy,
  secrets and gating-tag reasons (`security` and `specApproval.gateTags`) are no longer waived: they
  stay open and the plan takes the normal lane. Size, build surface, migrations and a new
  dependency stay waivable. New `lv-lane.sh --diff PLN-NNN [--stage <name>]` runs the same checks
  over what the code changed (`develop...feature/<plan>`, or the plan's commits on `release` once
  the branch is gone) and the diff's added lines; a hit downgrades an express plan to normal,
  writes `downgraded at <stage>: <reason>` in `## Lane`, logs `lane-downgrade`, and every later
  verdict reads it. lv-verify runs it first, lv-release before its push, and `push-covered` on
  each plan it would cover. The plan continues where it is; no human gate is added.

## 16.75.0 — 2026-12-17

- A security finding can no longer leave the pipeline unread (a client's LVI-068, LVI-069).
  `lv-findings-route.sh` reads a `**Security**:` checkbox at any indentation as a top-level
  finding, and answers `active` on any unchecked `← BROAD-SCOPE` line, security or not, that does
  not name a bug existing under `bugs/{open,triaged,closed}/` (it prints `BROAD-SCOPE finding
  without a filed bug: <line>`). The tag may carry the bug after it, `← BROAD-SCOPE BUG-NNN`.
  lv-verify files the bug before routing and records a clean security pass as plain text,
  `Security: no findings (<model>)`. Only verify may clear a security finding: the implementer
  appends ` — fixed in <sha>` or ` — implementer: out of scope because <reason>` and leaves the
  line unchecked and untagged, and a new `lv-findings-guard.sh`, run by the router before it
  routes, reopens any security tick or scope tag introduced by a commit that is not a `verify(`
  commit (appending ` — reopened: ticked outside verify`, logging `findings-guard`). In-flight
  plans with an unnamed BROAD-SCOPE line take one extra round through `active`.

## 16.74.1 — 2026-12-17

- `lv-test`'s skill is split, with no change in behaviour. `SKILL.md` keeps the core procedure in
  400 lines (it was 1,320, about 35k tokens): role, modes, the order of work, decision tables, the
  steps and every rule's short form with its incident tag. Detail moved verbatim to
  `skills/lv-test/reference/`: `verbs.md` (headless tools and verbs), `exits.md` (every exit path),
  `incidents.md` (the stories behind the tags), plus `environment.md`, `progress.md`,
  `dispositions.md` and `auto-test.md`, each linked from the step that needs it. All 119 sentences
  carrying MUST/NEVER/never/always/Do not are in the core or a linked reference. `install.sh` now
  installs a skill's `reference/` files beside its `SKILL.md`, templatized the same way, and removes
  ones the library no longer ships. A haiku tester broke a rule the 1,320-line skill stated plainly
  (a client's LVI-067).

## 16.74.0 — 2026-12-17

- Opt-in `regression.headlessReplay: true` makes each `lv-regress.sh` run bring the app up on the
  release tip and replay the saved headless PASS checks of every complete plan, so one-off checks
  keep protecting the build in projects with no E2E tests. Report only: a FAIL shows as
  `headless regression PLN-NNN #N` in `lv-regress.sh --status` (`REGRESS_HEADLESS_FAIL`) and in
  `/lv-tray`, an ERROR is reported as stale (`REGRESS_HEADLESS_STALE`), and `--gate` ignores both.
  Replays never rewrite the saved files (`lv-headless-replay.sh --no-save`). A check is retired by
  deleting it, which `lv-implement` now does when a step changes the behaviour it asserts
  (a client's LVI-066).

## 16.73.0 — 2026-12-17

- Every Chrome-Assisted criterion names its start state after the route:
  `- [ ] /round [start: fixture:chapter-part-answered] — …`, where the token is `anonymous`,
  `signed-in`, `fresh-account`, a dev route beginning `/`, or `fixture:<name>` for a key of the new
  optional `levain.yml` `test_fixtures:`. `lv-spec` writes it (and adds a step building the dev route
  or fixture when none exists), `lv-test` and level 2 set up from it, and `lv-manual-lint.sh` fails
  a missing or unknown start (`no-start`, `unknown-start`) on plans whose registry WF column is
  16.73.0 or later; older plans are warned only. "Could not reach state" was the largest reason a
  criterion reached a person (a client's LVI-065).

## 16.72.0 — 2026-12-17

- `/lv-accept` now shows why each criterion reached the human on the evidence as it stands after its
  own replays and reruns, not the first pass's `$GATE_REASON`. The new `lv-accept-why.sh <PLN> <N>…`
  prints, per criterion, the typed reason category, the saved check's last verdict line and build,
  and the account, or `no headless attempt on record`. The tester's Notes prose is never shown as
  the reason. The operator reported walkthroughs showing invalid data and missing context
  (a client's LVI-064).

## 16.71.0 — 2026-12-17

- Level 2 of acceptance. Before `lv-test` moves a plan to `accept:manual`, attended or not, it now
  spawns one subagent at `testEscalate.model` (default sonnet, opus allowed) for every
  Chrome-Assisted criterion still unsettled, excluding `eyes:`, `external`, `soak`, `unbuilt` and
  `needs: oauth|device|extension|profile`. The new `lv-test-escalate.sh prepare` writes its brief
  (criterion text, saved check and its line, sign-in recipe, port, goal, authority, output
  contract); `collect` checks each `SETTLED <N> PASS|FAIL` against the saved `headless/c<N>.json` and
  turns anything unbacked, unanswered or past `maxCriteria` into `LEFT <N> setup-failed`. The
  subagent writes only saved checks; `lv-test` records and commits. New config
  `testEscalate: {enabled: true, model: sonnet, maxCriteria: 8, timeoutMinutes: 20}`;
  `lv-manual-gate.sh` emits `CHROME_UNSETTLED`. Auto-test mode is unchanged. A client's plan
  waited 37 hours in accept for three criteria a sonnet session then scripted in two minutes
  (a client's LVI-062).

## 16.70.0 — 2026-12-17

- Headless checks are saved. The new `lv-headless-run.sh <PLN> <N> [--account <id>] <eval|session|screenshot|mjs> <args…>`
  runs the tool with its arguments unchanged and writes `plans/PLN-NNN-<slug>/headless/c<N>.json`
  (criterion, text, runner, exact arguments, account, build, verdict, verdict line), last run wins;
  `--judge PASS|FAIL` records a screenshot's verdict. Raw Playwright runs only as `mjs` with
  `--verb-gap "<what was missing>"`, saved beside it as `c<N>.mjs`. The new
  `lv-headless-replay.sh <PLN> [N…]` replays saved checks against `$FEATURE_PORT` and updates them.
  `lv-test` and `/lv-accept` run every check through it, commit `headless/` with
  `test-progress.md`, and replay first on a rerun, writing new checks only where nothing is saved or
  the replay still errors. A client's `/lv-accept` rewrote from scratch three checks `lv-test` had
  attempted two days earlier (a client's LVI-061).
- **The ERROR evidence rule is enforced** (a client's LVI-087, step 2). An `ERROR` row stamped
  `levain: 16.70.0` or later needs a cited `headless/c<N>.json` whose verdict is `ERROR` on the build
  under test, or a `needs: oauth|device|extension|profile` or `eyes:` tag. Without one the gate
  names the row, `PROGRESS_INCOMPLETE='true'`, and `testing → accept` is refused. Naming an
  `lv-headless-*.sh` no longer counts, and `untried()`'s phrase list (`no verb`, `not run`, …) is
  removed. Unstamped and older rows are grandfathered: reported in `EVIDENCE_NOTE` only.

## 16.69.0 — 2026-12-17

- Fresh accounts per criterion. The new optional `test_account_fresh_command` in `levain.yml` is
  run by the new `lv-fresh-account.sh <suffix>` with `FEATURE_PORT` and `ACCOUNT_SUFFIX` exported,
  and prints one sign-in identifier (`FRESH_ACCOUNT`, plus `FRESH_SIGNIN_URL` from
  `test_signin_url`). `lv-test` and `/lv-accept` call it, suffix `c<N>-<build sha>`, for each
  criterion that changes what an account holds. Unset, they use `test_account_note`'s accounts and
  record `fresh accounts unavailable` once; it is never an error. `lv-merge-develop.sh
  --if-recipe-stale` counts the new key as part of the recipe. A client's accepting session made a
  fresh account by hand after a reused one had finished its evaluation (a client's LVI-063).

## 16.68.0 — 2026-12-17

- `lv-test` now stamps every `test-progress.md` row it writes with `levain: <version>`, and cites
  the evidence behind an `ERROR` row. `lv-manual-gate.sh` checks every `ERROR` row for a saved
  script (`headless/c<N>.json`), an `lv-headless-*.sh` named with the `ERROR` line it printed, or a
  `needs: oauth|device|extension|profile` or `eyes:` tag. A row with none is reported as
  `EVIDENCE_MISSING` / `EVIDENCE_NOTE` and logged once per build as an `evidence-missing` event.
  This release only reports it: nothing is sent back, and `untried()`'s phrase check is unchanged.
  `/lv-tray` and `lv-handoff-report.sh` show `ERRORs without evidence (30d): N` (a client's
  LVI-087, step 1).

## 16.67.0 — 2026-12-17

- Every criterion that reaches a person now carries a typed reason: `unreached-state`,
  `needs-human`, `setup-failed` or `disputed-fail`. `lv-test` starts each `—` row's Notes with
  `reason: <category>`; `lv-manual-gate.sh` reports `HANDOFF_REASONS` and `HANDOFF_LIST` (an
  untagged row's category is read from its words); `testing → accept` logs a `handoff` event; and
  the new `lv-handoff-report.sh [--days N]` counts them, shown in `/lv-tray` as
  `handoffs (30d): …`. Before this the reasons were prose that could only be grepped
  (a client's LVI-058).

## 16.66.1 — 2026-12-17

- `lv-suite-run.sh --reuse` no longer keys a receipt on the Levain version. It keys on a hash of
  `lv-suite-run.sh` and `lv-run-tmp.sh` instead (`SUITE_RUNNER=` in the `.meta`; `SUITE_LEVAIN=`
  is still written, for the reader). A library release that leaves the runner alone now reuses
  the pass on an identical tree. A client reran a 13-minute suite on an unchanged tree only
  because the library moved 16.51.3 → 16.55.2 (a client's LVI-059).

## 16.66.0 — 2026-12-17

- The rack's `decide (N)` counts only issues that need a decision. Everything else a sweep leaves
  is a stuck state, ranked attend > close > unsure > held > blocked: `needs-attended` (decided,
  build it in an attended session), `not-library`, `unsure`, `held` (waits on a trigger the
  operator named) and `blocked` (`blocked: LVI-087, LVI-089 — why`, swept again by itself once
  every id it names is resolved). With nothing to decide the library line names the highest stuck
  state, such as `held (2)`, and Enter opens the decide screen, which now counts every state and
  says what moves each. Entries whose Status was set to held by hand show there as held instead of
  vanishing. Blind sweeps may now leave an issue as `needs-attended`, `held` or `blocked`. On
  2026-12-17 two of the four decisions on a board were holds whose own note said no reply was
  needed (the coordinator's LVI-094).

## 16.65.0 — 2026-12-17

- The daemon now batches releases. It dispatches `RELEASE` once the oldest complete-but-unreleased
  plan has waited `release.batchWindowMinutes` (default 120) or `release.batchMax` (default 4)
  are waiting, whichever comes first. A plan fixing a High or Critical bug, an unfinished release
  (local `release` ahead of `origin/release`), an explicit `/lv-release` or
  `lv-orchestrate.sh RELEASE`, and `batchWindowMinutes: 0` all go at once. `/lv-tray` shows
  `next release in Nm (K waiting)` beside the release count. How a release is built is
  unchanged, and a governed project keeps its deploy gate. One client promoted about six times in
  36 hours, one plan each, each paying for three full suites (a client's LVI-074).

## 16.64.0 — 2026-12-17

- Finished plans' worktrees are now removed. The new `lv-worktree-reap.sh [--dry-run] [ID...]`
  removes each `feature-branches/*` worktree whose plan or bug is complete or abandoned: it runs
  `lv-worktree-preserve.sh` first, `git worktree remove` (forced only when all that is left is
  gitignored output), then `git branch -d`, never `-D`. It keeps, and says why, a worktree with
  uncommitted tracked changes, untracked files that are not ignored, git-ignored sources, or a
  line in `.levain/worktree-keep.txt` (`<path or ID> # reason`). `release-branches/`, detached
  worktrees and ones naming no plan are only reported. `/lv-test` runs it for the plan it ships,
  `/lv-deploy` for the plans it completes, and the daily tick for every finished plan 24 hours
  after its state changed. The first run in a project is a dry run. `/lv-tray` counts the
  reclaimable worktrees. One machine held ~50 GB in worktrees of complete plans (a client's
  LVI-075).

## 16.63.0 — 2026-12-17

- Orchestrator logs are now kept for a bounded time. The daemon's daily tick
  (`lv-housekeep.sh --logs`) removes files in `.claude/orchestrator/logs` and `spawns-*` older
  than `orchestrator.logRetentionDays` (default 14), keeping whatever their age the newest suite
  receipt of each stage, receipts an open plan's findings or progress cite, logs of items not
  complete or abandoned, and every pidfile. Nothing else under the orchestrator directory is
  touched. It prints one line: files and bytes removed. One client held 2,278 logs back three
  months (a client's LVI-078).

## 16.62.0 — 2026-12-17

- Every suite, headless and staging run now gets its own temp dir. `lv-suite-run.sh`, the
  `lv-headless-*` scripts and `lv-stage-start.sh` run their child with `TMPDIR`, `TMP` and
  `TEMP` at a fresh `$TMPDIR/lv-run-<stage>-<id>/`: removed after a pass, kept after a fail
  and named in the receipt as `SUITE_TMP_KEPT=`. What a project's tests still write straight to
  the machine's temp dir is named as `SUITE_TMP_LEAKS=`, which `/lv-test` reports as one
  report-only line. The daily tick (`lv-housekeep.sh --tmp`) removes `lv-*`, `wf-*` and
  `dotnet-diagnostic-*` entries in `$TMPDIR` and `/tmp` that the user owns and nothing inside
  has touched for two days, never following a symlink. One client's `$TMPDIR` held ~7 GB in
  171k entries from test runs (a client's LVI-077).

## 16.61.0 — 2026-12-17

- Finished plans' Docker images and surplus build cache are now given back.
  `lv-docker-cleanup.sh` and `lv-stage-stop.sh` take compose projects down with
  `down -v --rmi local`, and the new `lv-docker-cleanup.sh --images` removes images built by a
  finished plan's compose project (never one a container uses, never one no plan built), dangling
  images, and build cache beyond `docker.buildCacheKeepGB` (default 5) in the operator's
  `~/.config/levain/config.yml`. It prints `Docker: reclaimed <size>` and is silent with no
  Docker running. `/lv-deploy` runs it after a deploy, `/lv-test` on its ship path, and the daemon
  once a day through the new `lv-housekeep.sh` (`LV_HOUSEKEEP=0` turns that off). `/lv-tray`
  shows what Docker still calls reclaimable. One client measured 22.5 GB of images and 20.2 GB of
  build cache with nothing in use (a client's LVI-076).

## 16.60.0 — 2026-12-17

- A full suite that fails on 1 to 20 tests now reruns only those, once, before it is called red.
  All passing gives `SUITE_RESULT=pass (flaky: N)` with `SUITE_FLAKY=` naming them, a pass for
  release and deploy, and one Low `flaky: <test>` bug each (`agent:suite`; a test already filed
  gets a dated line on its bug instead). Any still failing is a fail listing only those in
  `SUITE_FAILED=`, with no automatic full rerun. Over 20 failures is a plain fail. `dotnet test`
  needs nothing (VSTest results are written beside the log); jest, vitest and playwright need
  `test_results_format: junit|json` and `test_results_path`. `LV_SUITE_RERUN=0` turns it off. A
  client's deploy had failed after an hour on host-start timeouts that pass alone, and its whole
  rerun took 40 minutes more (a client's LVI-072).

## 16.59.0 — 2026-12-17

- `suiteReuse:` now defaults to `deploy`. A deploy whose merged `main` is the exact tree release
  just passed reuses that pass instead of running the same suite again; the key is unchanged
  (tree, commands, toolchain, Levain version, `suiteKeyEnv`), so any difference still runs it.
  `lv-suite-run.sh --reuse-stage deploy` prints `Deploy: tree matches release pass <log>` or why
  not, and `/lv-deploy` step 7 now reports whether the promote merge left `main`'s tree equal to
  `release`'s, naming the paths that differ. `release` and `none` remain as opt-downs. One client
  had logged 61 deploy suites, each repeating a release pass on the same content (a client's
  LVI-071).

## 16.58.0 — 2026-12-17

- Full test suites now take turns on the machine. `lv-suite-run.sh` waits for a machine-wide
  slot (`~/.cache/levain/suite-slots`, shared by every project) before an unfiltered suite's
  build: one at a time by default, deploy first, then release, then everything else, first come
  first served within each. Raise it with `suite: slots:` in `~/.config/levain/config.yml` or
  `LV_SUITE_SLOTS`. A waiting run prints `SUITE_QUEUED behind <project> <stage> since <time>`
  every minute and records `SUITE_QUEUED=<seconds>` in its receipt; a detached one reads as
  `SUITE_RESULT=queued` from `lv-suite-wait.sh` (still exit 3). A slot whose process died is
  reclaimed. Filtered feature-branch runs do not queue. `/lv-tray` shows the holder and the
  queue. Several suites at once had taken a 7-minute suite to 30-60 minutes and failed runs on
  host-start timeouts (a client's LVI-070).

## 16.57.0 — 2026-12-17

- `orchestrator.models` in `levain.yml` now decides the model of attended runs too: `install.sh`
  writes each role's key into the matching skill's `model:` line (`lv-spec`, `lv-implement`,
  `lv-verify`, `lv-test`, `lv-consistency`, `lv-release`, `lv-deploy`, and a new `accept` key for
  `lv-accept`). Any role may name opus. A change applies at the next `deploy-all.sh`. With no key,
  `/lv-spec` now runs on opus and `/lv-implement` on sonnet, the tiers the daemon already used;
  they ran attended on haiku, and `lv-test` and `lv-accept` could not be configured at all
  (a client's LVI-057).

## 16.56.0 — 2026-12-17

- The headless runner has three new steps: `goBack` and `goForward` (the browser's own buttons,
  client-side routes included) and `evaluate`, which runs a script in the page between steps — edit
  or clear storage, set a global, dispatch an event. `lv-test` documents them in step 3c. A
  browser-Back criterion and an edited-stored-value criterion used to go to a human as "no verb",
  and the accepting session then scripted both in two minutes (a client's LVI-055).

## 16.55.2 — 2026-12-16

- When a project's E2E filter matches no test and the full suite runs in its place, the log and the
  receipt now say so. The log's header used to read "not a full-suite run" above a complete pass,
  and the receipt was filed as filtered, so a later step that needed a full run on the same tree ran
  the whole suite again instead of reusing it (a client's LVI-069).

## 16.55.1 — 2026-12-15

- The consistency pass now says where to record a corrected reference document when the plan that
  owns the subject is already built: in the checked plan's `## Consistency` entry. Its instructions
  used to ask for an amendment on the owning plan and forbid amending a built one, so a worker had
  to pick a plan to amend and re-stamp its review (a client's LVI-068).

## 16.55.0 — 2026-12-15

- Headless checks can hold one request back (`delayRequests`, with a path and `ms`) while every
  other request runs at full speed. A criterion such as "with `/api/home` delayed 2 s" used to be
  recorded as an error and handed to you, because the only way to slow anything was to slow the
  whole network (a client's LVI-054).

## 16.54.0 — 2026-12-15

- A criterion a script can check no longer reaches you because the tester didn't script it. A note
  such as "ERROR: not run this session" or "no verb for this" now counts as a criterion nobody
  tried, so the plan stays with the tester instead of moving to `accept`. `/lv-accept` also runs
  what it can with headless Playwright before it shows you a list (a client's LVI-053).
- Headless checks can block a request or answer it with an error (`blockRequests`,
  `unblockRequests`), and `lv-docker-up.sh --env KEY=VALUE` restarts the app with a setting a
  criterion names (a client's LVI-053).

## 16.53.0 — 2026-12-15

- `non_shipping_paths` in `levain.yml` lists what your production build never reads, such as `docs/`
  and `tests/`. A batch that changes only those paths and the harness's own files is no longer
  promoted or pushed unattended, even with a standing `production-push` grant, and opens no gate. It
  waits for the next batch that changes anything else. `/lv-deploy --push` sends it on demand. The
  list is empty by default, so nothing changes until you set it (a client's LVI-067).

## 16.52.0 — 2026-12-15

- The question that asks you to push `main` to production now names the plans whose code the push
  carries, read from the commits by the new `lv-batch-plans.sh`. The deploy worker used to write
  that line itself, and once named a plan that had only its draft spec on `main` while leaving out
  the three that were shipping. A question naming a plan the push has no code for is now refused
  (a client's LVI-064).

## 16.51.3 — 2026-12-15

- The tray, the drill-down, the board and the suite receipts work on Linux. They asked `stat` for a
  file's age in the macOS form first, which GNU `stat` answers with a block of text, so the tray
  stopped with "File: unbound variable" as soon as a worker was running. The library's own test
  suite now passes on Ubuntu 24.04 as well as macOS (the coordinator's LVI-097).

## 16.51.2 — 2026-12-15

- Under `dotnet test`, a plan's `## E2E Scope` can name a directory, a glob or a `.csproj`: the run
  filters to the test classes declared under it. It used to reach MSBuild as a second project and
  fail with MSB1008 as a red suite. A path that matches no C# file now fails with a message naming
  the scope (a client's LVI-010).

## 16.51.1 — 2026-12-15

- `lv-dep-bug.sh` now says whether the other project's `develop` was pushed, read from that
  project's refs. It used to end with "Not pushed" even when the filing had just been pushed. With
  `--amends`, the link added to the corrected report is pushed too (a client's LVI-052).

## 16.51.0 — 2026-12-14

- `lv-production-deploy.sh --retry` forgets a failed `deploy_target` deploy so the same commit is pending again, and `/lv-attend`'s stuck-gate retry runs it for DEPLOY. Clearing the attempt counter alone never re-dispatched a failed production deploy: the daemon said "nothing dispatchable" until `main` moved. `/lv-attend` also no longer probes the target with an `ssh` to a host name it guessed (three clients' LVI-002, LVI-009, LVI-096).

## 16.50.1 — 2026-12-14

- `lv-production-deploy.sh` pins `release-branches/main` itself when no worktree holds `main`.
  `/lv-deploy` step 4 runs it for a `main` an earlier run pushed but never deployed, before step 6
  has pinned anything, so that deploy was refused and a worker had to pin the worktree by hand
  (a client's LVI-001).

## 16.50.0 — 2026-12-14

- Levain has a secrets tool, `lv-secrets.sh`. It creates keys, archives them, sets them where they
  are used and records where each one went, and Claude can run all of it without ever seeing a
  value. Only `value` prints a secret, and it refuses in an agent's session. The archive is yours,
  at `~/.config/levain/secrets` (or `LV_SECRETS_DIR`), and the default guard denies its key files
  to every agent. Providers plug in through a new `secrets-provider` hook, and `secrets-deploy`
  now runs this tool unless a pack answers it (the coordinator's LVI-092, `docs/secrets.md`).

## 16.49.1 — 2026-12-14

- `sweep-issues.sh --note` commits a hold you write by hand as "held by the operator". Only a blind
  sweep's own notes (`--by sweep`) say "left by a blind sweep", so history no longer credits a
  sweep with issues it never looked at (the coordinator's LVI-091).

## 16.49.0 — 2026-12-14

- Levain keeps a changelog. Every commit that bumps `VERSION` now carries an entry here, and the
  `pre-commit` hook refuses one without it (`LV_CHANGELOG=skip` for docs or tests only), so you can
  see what an upgrade brings without reading commits (the coordinator's LVI-089).
