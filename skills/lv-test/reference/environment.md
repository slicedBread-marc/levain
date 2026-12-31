# lv-test reference — environment: sign-in, containers, devices, the suite join

Read from [../SKILL.md](../SKILL.md) Testing step 3 (sign-in, container, devices) and step 4 (the suite join). Every rule here applies; the core only points at it.

## Sign-in, containers and devices

   **`$TEST_ACCOUNT` is the sign-in line** — display it verbatim with the URL in every state below. A fresh container has no account unless `test_account_command` made one. **Attended, whenever you hand the human the app, open it for them** with `../../scripts/lv-exec.sh lv-open-url.sh --fresh --as <account> <url>`, choosing the one account they need from the note, as `/lv-accept` step 6 does. Never print a list of accounts for them to pick from. The script opens nothing under `LV_UNATTENDED=1`.

   **`$TEST_ACCOUNT` is `test_account_note` verbatim, and it may be several paragraphs.** It is the project's durable sign-in recipe, written once by whoever worked it out. Read it in full and follow it, including when it tells you not to use the container at all — client-b' says to stop the container, run on the host at `:8083` against a local `client-c` at `:8084`, and gives a headless `/login` actions-json recipe.

   **Before you conclude it is empty, check the config yourself:**
   ```bash
   scripts/lv-exec.sh lv-config-get.sh test_account_note --text
   ```

   A non-empty note IS the answer, and asking anyway is the failure: client-b recorded the full recipe at a `/lv-attend` gate after PLN-012's tester asked, and PLN-014's tester opened `needs-input` with the identical question anyway, which a human answered a third time (WFI-021). The durable answer was present and unread. A note that exists satisfies the stop-and-say-so condition below — read it and carry on.

   **If `test_account_note` is genuinely empty and any criterion needs a signed-in session, stop and say so before walking criteria.** Attended: ask the user how to get an account, and once they answer, tell them to record it as `test_account_command` / `test_account_note` in `levain.yml` so the next run does not repeat this. Unattended: **[GATE]** `needs-input` with the question "criteria N, M need a signed-in session and the container has no account — what provisions one?".

   Do not work around it silently and do not mark those criteria skipped, untested or passed. client-a's WFI-072 stalled a run at criterion 5 of 5 for exactly this, and the reporter's read of the earlier runs is the reason this paragraph exists: two prior plans shipped with every criterion behind the login unexecuted, and nothing in the record said so.

   **If the container will not build, decide first whether that is a fact about the code or about the machine.** `no space left on device`, `ResourceExhausted` writing to the overlayfs snapshotter, `Cannot connect to the Docker daemon`, and an OOM kill are all statements about the host — none of them is a plan defect, a failed criterion or a finding, and writing one up as any of those puts a fabricated result into the record. client-a's WFI-212 was a full system disk reported through the test path with nothing to route it to.

   `no space left on device` specifically already self-heals: `lv-docker-up.sh` prunes (`docker system prune -f` and `docker builder prune -f`) and retries on its own, bounded by `dockerRetry.maxAttempts` (default 2), before it ever returns failure to you (client-e's WFI-019 — this was previously a needs-input gate every time, fixed twice by hand with nothing more than a prune). So a build failure you actually see naming that message already survived the automatic retries; do not prune again on top of it.

   ```bash
   ../../scripts/lv-exec.sh lv-docker-cleanup.sh
   ```

   That tears down containers left behind by plans that have finished — the harness's own litter, and the only disk this skill owns. Retry the deploy once after it. **Reclaiming build cache and images beyond what `lv-docker-up.sh` already tried is `docker system prune` run by hand, and that is not yours to run**: it affects everything on the machine, not just this project.

   If the retry fails the same way, **stop** — the plan stays in `testing`, untouched. Attended: say plainly that the host is out of space (or the daemon is down), and that a prune is the likely fix and theirs to authorize. Unattended: **[GATE]** `needs-input`, quoting the error verbatim, with the question naming it as an infrastructure fault rather than a test outcome. Do not mark criteria passed, failed, skipped or untested, and do not route the plan anywhere.

   **If any criterion needs a real phone or tablet, bring the container up with `--tunnel`:**
   ```bash
   eval "$(../../scripts/lv-exec.sh lv-docker-up.sh --tunnel)"
   ```
   `$PUBLIC_URL` is then an HTTPS origin serving this same container, and it is
   what you hand the human — **not** the LAN address. A LAN URL is reachable and
   still unusable: a session cookie set `Secure` is stored on `http://localhost`
   and silently dropped on `http://<lan-ip>`, so the phone signs in, receives
   HTTP 200, discards the cookie and reloads signed out with no error shown.
   client-a's PLN-006 criterion 9 was untestable for exactly this until
   someone tunnelled it by hand (WFI-113).

   Empty `$PUBLIC_URL` means no tunnel binary is installed — the script says
   which and how to install it. That is a **[GATE]** (`needs-input`) unattended,
   and a thing to tell the user attended. It is never grounds for marking a
   device criterion passed, skipped or untested-without-reason.

## The suite join

   **Every exit joins it first** — findings, all-pass, `accept`, a gate, the merge-blocked path. The one exception is an attended early abort (the user interrupts the run): say the suite is still running and that the next `/lv-test` reuses its receipt if it passes, and leave it.

   Record the result in `test-progress.md` under step 3a's `TREE` stamp, with `SUITE_CMD=` and `SUITE_RESULT=` quoted verbatim. Report it to the user. **If the receipt carries `SUITE_TMP_LEAKS=`, add one report-only line naming those entries**: the suite ran with its own `TMPDIR`, and these are what the project's tests still wrote straight into the machine's temp dir (a client's LVI-077). It is not a finding, not a bug and not a reason to change the plan's state; the library does not edit a project's tests. `SUITE_TMP_KEPT=` on a failed run is where that run's temp files are, for two days. **A reused result is recorded as reused**: `SUITE_RESULT=pass (reused …)` quoted as printed, totals from the `SUITE_REUSED_FROM=` log — never as a run you made.

   **Never type step 3a's scope flags yourself.** The script appends them through `eval`, which keeps several flags several arguments. Wrapped in one pair of quotes they do not error — the runner takes the lot as a single unrecognised argument, ignores the filter, and runs the **whole suite** while reporting it as the scoped result. Measured on client-a's PLN-007: quoted, `total: 435`; the same flags unquoted, `total: 1`. Nothing in the output distinguishes them (WFI-080), and every "scoped" run was really a full-suite run hammering the rate limiter — a 429 cascade that two verify passes had blamed on daemon contention.

   **So check the count, not just the exit code.** If the plan's E2E Scope named a handful of tests and the run reports hundreds, the filter did not apply: fix the command form and re-run before reading anything into the result.

   **A runner that could not run is not a suite that failed.** Before you read a single number, decide which of the two you are looking at:

   | What you see | What it is |
   |-|-|
   | assertion failures, named tests, expected-vs-actual | a **test result** — classify it as normal |
   | the runner could not start, could not restore, could not write its results file, `DirectoryNotFoundException`, `No such file or directory`, a path that does not exist, `SUITE_RESULT=fail (never ran — …)` (the process died while queued, LVI-003) | an **infrastructure error** — there is no test result here at all |

   An infrastructure error is **never** a finding and **never** a state transition. Fix the environment and re-run, or file it with `lv-issue.sh` and stop. client-a's PLN-111 (WFI-172): the plan was already `complete`, its worktree removed, so the runner resolved its relative `TestResults/` directory against a deleted working directory and could not write the TOOL. That single writer failure was reported as "29 errors", written up as a finding, and used to move the plan `complete → active`. Re-running the suite on develop gave 871 total, 0 failed. **A count of "errors" with no named test behind it is the signature** — read the message before you believe the number.

   `lv-registry-update.sh` now refuses to move a plan out of a terminal state, so this particular regression stops at a refused transition. That is the backstop. The fault it is catching is that you were dispatched at a finished plan at all: re-check step 0's `--state testing` claim before doing anything else.

## Ports

| Range | Use |
|-|-|
| 8000-8099 | Static site, staging (8081) |
| 8100+ | Feature branches (8100 + plan ID) |
| 8080 | Default local dev |

Project name: `{{project_slug}}-pln<id>` (e.g., `{{project_slug}}-pln004`)
