# lv-test reference — exits

Read from [../SKILL.md](../SKILL.md) before taking any exit.

## Exit (complex)

### If all pass

All steps below run from the **worktree** (`feature-branches/PLN-NNN-<slug>/`) unless noted.

1. Push feature branch and create PR to release:
   ```bash
   CURRENT_BRANCH=$(git branch --show-current)
   PLAN_NAME=$(echo "$CURRENT_BRANCH" | sed 's|feature/||')
   PLAN_GOAL=$(grep -A 1 "^## Goal" ../../plans/$PLAN_NAME/plan.md | tail -1)
   ```
   **Commit any dirty files before merging** (workflow infra may have been updated by deploy):
   ```bash
   git add -A -- ':(exclude)plans/' ':(exclude)bugs/' ':(exclude)briefs/' 2>/dev/null; git diff --cached --quiet || git commit -m "test($PLAN_NAME): wip before release merge"
   ```
   **Merge release into feature branch** to ensure it's up-to-date (auto-resolves `.plan-ref` and `plans/` conflicts):
   ```bash
   ../../scripts/lv-exec.sh lv-merge-release.sh
   ```
   If this fails with non-trivial conflicts, route back to builder (same as merge-blocked path below).

   **Post-merge validation** — catch semantically broken merges that git auto-resolved without conflict markers. **This runs the full suite by default, not a build.** Do not type a test command here; run the script:
   ```bash
   ../../scripts/lv-exec.sh lv-post-merge-check.sh --label "post-merge-$PLAN_NAME"
   ```
   It reads `postMergeCheck:` from `levain.yml` — `full` (default: `build_command` then `test_command`, whole and unfiltered) or `build` (build only, the pre-9.8 behavior). Under `testMode: relaxed` it is always `build`. A build-only check runs inline even with `--detach` and prints no `SUITE_HANDLE=`: its exit code is the verdict, with nothing to wait for. **Exit 0 good, 1 the merged tree is broken, 2 nothing is configured to check it with** — 2 is a gap to report, never a pass.

   **When `origin/release` had nothing new, the merge leaves the tree verify already measured**, and the check answers from that receipt in seconds — `SUITE_RESULT=pass (reused …)` (LVI-035). Any change the merge brought in runs the suite for real; that is the case this check exists for.

   **The suite may outlast a foreground Bash call** (the cap is 10 minutes). Detach and wait in slices, exactly as `/lv-release` step 7 does — never `run_in_background`:
   ```bash
   ../../scripts/lv-exec.sh lv-post-merge-check.sh --label "post-merge-$PLAN_NAME" --detach   # prints SUITE_HANDLE=
   ../../scripts/lv-exec.sh lv-suite-wait.sh <SUITE_HANDLE>                                   # 0 pass, 1 fail, 3 still running
   ```
   On `3`, call it again with the same handle, as many times as it takes.

   **Why the suite and not just a build.** The tree this creates is the tree that reaches `release` sixty seconds later, and the only other thing that ever runs a suite on it is `/lv-deploy` — after the plan is complete, its worktree destroyed, and a human already asked to approve the promotion. client-a, 2026-09-18: PLN-283 and PLN-284 were each green alone and together broke one CLI test (`CaptureTimingTests.SendNote_WithATicket…` — PLN-283 moved what the ticket folder holds, PLN-284's path asserted the old shape). Both compiled, so the build check passed both. Three deploys found it, one 20-minute suite each, and DEPLOY parked `stuck` with fifteen completed plans behind it. A semantic merge break is what the merging side is best placed to fix and worst placed to notice.

   On failure (exit 1):
   ```bash
     echo "POST-MERGE CHECK FAILED after merging release. The merge combined incompatible code."
     echo "Routing back to builder to resolve."
   ```
   - Write findings to `plans/$PLAN_NAME/findings.md`, **quoting `SUITE_RESULT=` and the failing test name verbatim** — the builder's whole starting point is which assertion broke:
     ```markdown
     ## Broken After Release Merge — YYYY-MM-DD
     
     - [ ] **Behavior**: <build failed | suite failed: N of M, `<failing test>`> after merging origin/release into the feature branch. Git auto-resolved the merge without conflict markers; the result is broken anyway. Review the merge commit and fix it here — this must not reach release.
     ```
   - Route back to active:
     ```bash
     scripts/lv-exec.sh lv-registry-update.sh $PLAN_NAME testing active --commit "test($PLAN_NAME): broken after release merge — back to builder" --add plans/$PLAN_NAME/findings.md
     ```
   - Destroy container: `../../scripts/lv-exec.sh lv-docker-down.sh $PLAN_NAME`
   - Display: "Post-merge check failed after merging release. Routed back to builder (testing → active). Findings written."
   - **Stop here — do not continue with remaining steps.** Nothing below this point may run: the push and the PR merge are what put the broken tree on `release`.

   **A red post-merge check has no ship-anyway exit, and no wait-for-it exit either.** Nothing in this skill accepts named failing tests, and nothing parks a plan until another one merges, so never offer "ship accepting the N failures" or "hold in testing until PLN-NNN lands" as a gate option or a `--recommend` — the answer cannot be carried out, the next tester fails the same way and asks again (a client's LVI-045), and a hold just re-dispatches you until the stuck breaker trips (a client's LVI-043). Route to the builder as above, every time.

   **When the failing tests are ones another in-flight plan fixes**, say so in the finding: name that plan and its branch, and tell the builder to merge it into this branch (`git merge origin/<its-branch>`) and re-run. Two plans each red only on what the other fixes otherwise wait on each other forever; merging one into the other is what broke the cycle by hand (a client's LVI-044: PLN-110 and PLN-112, 842/842 green once combined). Find the owner with `grep -l '<failing test or file>' ../../plans/*/plan.md` and the registry's `active`/`verify`/`testing` rows.

   Push to remote. **Wrap every call that talks to GitHub in `lv-retry.sh`** — it retries only transient failures (timeouts, 5xx, resets, rate limits) and returns a real refusal immediately:
   ```bash
   ../../scripts/lv-exec.sh lv-retry.sh --tempfail --label "git push" -- git push -u origin "$CURRENT_BRANCH"
   ```
   **Exit 75 means GitHub was still down after every retry — not a question for a person** (coordinator WFI-006). Leave the plan in `testing`, open no gate, and stop: `scripts/lv-exec.sh lv-unclaim.sh $PLAN_NAME`, then exit 0. The next sweep re-dispatches the tester, which is the retry; a plan relaunched too many times without progress still reaches the loop breaker's `stuck` gate, so a long outage does get to a human. Attended, say that GitHub is still failing and to re-run `/lv-test` later.

   **Any other non-zero exit is a refusal** (a protected branch, a rejected non-fast-forward, a permission denial). Display the error and **stop** — ask the user to resolve manually. Under `LV_UNATTENDED=1` this is a **[GATE]** — open gate `merge-failed` with the error verbatim as the question, then exit 0.

   client-a's PLN-157 (WFI-186) finished 1734 of 1734 tests green and then lost its exit path to GitHub: `git push` timed out after 2m, `gh` answered HTTP 503, the release fetch timed out. Each of those parked the plan on a gate whose only correct answer was "try again" — a person doing a computer's retry. **A weather report about github.com is not a fact about the plan.** What must NOT be retried is the other half: a protected branch, a rejected non-fast-forward, a permission denial. Those are answers, and `lv-retry.sh` passes them straight back so the gate question still describes what actually happened.
   Then check whether this branch is **already on release**, before creating a PR:
   ```bash
   RELEASE_REF=origin/release
   git rev-parse --verify --quiet "$RELEASE_REF" >/dev/null || RELEASE_REF=release
   if ! git rev-parse --verify --quiet "$RELEASE_REF" >/dev/null; then
     echo "ERROR: neither origin/release nor release resolves — cannot tell whether $CURRENT_BRANCH is merged."
     echo "Stopping. Do NOT continue: the steps below would complete a plan whose work is nowhere."
     exit 1
   fi
   if ! git merge-base --is-ancestor "$CURRENT_BRANCH" "$RELEASE_REF"; then
   ```

   **Ask "is it merged?", never "is the log empty?".** This was `git log release.."$CURRENT_BRANCH"`, and in a project whose checkout has never had a local `release` branch that ref does not resolve: `git log` fails, prints nothing to stdout, and the emptiness reads identically to "no new commits". client-a's WFI-165 took the `else` below — *"branch already merged or fast-forward"* — for `feature/PLN-103-…`, which was merged nowhere at all. No PR was opened, the plan reached `complete`, its bug was closed, and a full release/deploy cycle shipped to production green on 1490 tests without the fix the plan and the bug both claimed. It surfaced only because a human spot-checked `main` by hand.

   `merge-base --is-ancestor` cannot fail that way: a broken ref makes it exit non-zero, which routes to the PR — the safe direction. `lv-registry-update.sh` refuses `testing → complete` for an unmerged branch as the backstop, so this now stops at a refused transition rather than a green deploy.
   Create PR (skip if one already exists for this branch):
   ```bash
     OPEN_PR=$(gh pr list --head "$CURRENT_BRANCH" --state open \
                 --json url -q '.[0].url' 2>/dev/null || echo "")
     # Claim a human test only when one happened: a row a human recorded in
     # /lv-accept. An unattended pass, or criteria sent to the post-ship
     # checklist, had none (WFI-229; a client's LVI-051 had to reword this by hand).
     # /lv-accept writes two spellings, `human (/lv-accept)` for a walked row and
     # `human: [all] (/lv-accept)` for [all]; match both, never one literal
     # (a client's LVI-009/LVI-010 read a human-accepted build as untested).
     if grep -qE 'human[^|]*\(/lv-accept' "../../plans/$PLAN_NAME/test-progress.md" 2>/dev/null; then
       TEST_LINE="All acceptance criteria passed — automated, and by a human where one was needed"
     else
       TEST_LINE="All automated acceptance criteria passed. No human tested this build; any eyes criteria are on the plan's post-ship checklist"
     fi
     if [ -z "$OPEN_PR" ]; then
       ../../scripts/lv-exec.sh lv-retry.sh --label "gh pr create" -- gh pr create \
         --base release \
         --head "$CURRENT_BRANCH" \
         --title "feat: $PLAN_NAME" \
         --body "## Feature
   $PLAN_GOAL
   
   ## Test Results
   $TEST_LINE
   
   **Plan:** plans/$PLAN_NAME/
   
   Ready for staging validation."
       OPEN_PR=$(gh pr list --head "$CURRENT_BRANCH" --state open \
                   --json url -q '.[0].url')
     fi
   ```
   **"A PR exists" is not the test — "an OPEN PR exists" is.** `gh pr view <branch>` answers with that branch's most recent PR *in any state*, so a branch whose earlier PR was **merged** and which has since gained more commits reads as "already has a PR". client-d WFI-022: PR #17 was merged before Amendment A1 was written, the branch carried 9 further commits and was not an ancestor of `origin/release`, and following this step literally skipped `gh pr create` and then ran `gh pr merge` against an already-merged PR — which fails, and routes a **passing** plan back to the builder. `gh pr list --state open` returns `[]` there, which is the truth. Merge by URL, too: a bare `gh pr merge` re-resolves the branch through the same `gh pr view` semantics and lands back on the merged one.
   **Merge the PR.** Exit 75 is GitHub still down, the same as the push above: `scripts/lv-exec.sh lv-unclaim.sh $PLAN_NAME`, exit 0, and let the next sweep retry — routing a passing plan back to its builder over a 503 costs a whole build cycle (coordinator WFI-006). Any other failure (conflicts, branch protection, required checks) **stops and routes to builder:**
   ```bash
     ../../scripts/lv-exec.sh lv-retry.sh --tempfail --label "gh pr merge" -- gh pr merge "$OPEN_PR" --merge 2>/tmp/wf-pr-merge-err
     MERGE_RC=$?
     if [ "$MERGE_RC" -eq 75 ]; then
       echo "GitHub still failing after retries — leaving $PLAN_NAME in testing for the next sweep."
       # unclaim and exit 0: no gate, no route back (coordinator WFI-006)
     elif [ "$MERGE_RC" -ne 0 ]; then
       PR_URL="$OPEN_PR"
       echo "MERGE FAILED: PR $PR_URL — see error above."
       echo "Routing back to builder."
   ```
   - Destroy container: `../../scripts/lv-exec.sh lv-docker-down.sh $PLAN_NAME`
   - Switch to project root
   - Write findings to `plans/$PLAN_NAME/findings.md`:
     ```markdown
     ## Merge Blocked — YYYY-MM-DD
     
     - [ ] **Merge blocked**: PR cannot merge into release. Likely cause: merge conflicts. Rebase feature branch onto release, resolve conflicts, then re-trigger verify.
     ```
   - Route back to active:
     ```bash
     scripts/lv-exec.sh lv-registry-update.sh $PLAN_NAME testing active --commit "test($PLAN_NAME): merge blocked — back to builder" --add plans/$PLAN_NAME/findings.md
     ```
   - Display: "PR merge failed. Routed back to builder (testing → active). Findings written."
   - **Stop here — do not continue with remaining steps.**

   ```bash
     fi
   else
     echo "$CURRENT_BRANCH is already an ancestor of $RELEASE_REF — skipping PR"
   fi
   ```
2. Destroy container:
   ```bash
   ../../scripts/lv-exec.sh lv-docker-down.sh $PLAN_NAME
   ```

Steps below run from **project root** — use absolute path `cd /absolute/path/to/project`:

3. Switch to develop and merge feature branch:
   ```bash
   cd /absolute/path/to/project
   git checkout develop
   scripts/lv-exec.sh lv-infra-reset.sh
   scripts/lv-exec.sh lv-stash.sh push merge
   ```
   **Use `lv-stash.sh`, never a bare `git stash` / `git stash pop`.** On a clean
   tree `git stash` saves nothing and still exits 0, so a positional `pop`
   restores the previous session's entry instead — an interrupted lv-test run
   leaves exactly that, and the step below then commits whatever it restored.
   `lv-stash.sh` pops the commit *this* run recorded or nothing at all.
   ```bash
   if ! git merge "$CURRENT_BRANCH" --no-edit; then
     git merge --abort
     scripts/lv-exec.sh lv-stash.sh pop merge
     echo "ERROR: Feature branch has conflicts with develop. Routing back to builder."
   ```
   - Write findings to `plans/$PLAN_NAME/findings.md` about the develop merge conflict
   - Route back: `scripts/lv-exec.sh lv-registry-update.sh $PLAN_NAME testing active --commit "test($PLAN_NAME): develop merge conflict — back to builder" --add plans/$PLAN_NAME/findings.md`
   - Display: "Develop merge conflict. PR was merged to release but develop merge failed. Routed back to builder."
   - **Stop here.**

   On success:
   ```bash
   fi
   eval "$(scripts/lv-exec.sh lv-stash.sh pop merge)"
   # Auto-resolve infra conflicts from the restore (infra files always match develop)
   scripts/lv-exec.sh lv-infra-reset.sh
   # Commit YOUR OWN plan folder, if the restore brought it back dirty.
   # Guarded on LV_RESTORED: with an unconditional pop this committed whatever a
   # previous session had left in the stack, which is how a superseded workflow
   # deploy nearly got committed over a current one (WFI-036).
   if [ "${LV_RESTORED:-false}" = "true" ]; then
     scripts/lv-exec.sh lv-commit.sh "test(PLN-NNN-<slug>): pending plan changes restored after merge" \
       --add plans/PLN-NNN-<slug>/
   fi
   ```

   **Scoped to your plan's folder, never to `plans/`.** The stash took the whole
   shared working tree, so what the pop restores includes every *other* live
   worker's in-flight files; a `plans/`-wide add then commits them under this
   plan's message. client-a saw it twice inside four minutes: one commit
   carried a live lv-spec worker's 207-line PLN-030 amendment plus PLN-010 and
   PLN-012 edits belonging to two more sessions, filed as "plans: commit pending
   changes (restored from stash)" (WFI-109, WFI-110). Nothing was lost and
   nothing was findable. Anything the pop restored that is not yours is restored
   *for its owner* — leave it dirty; that is where they left it.
4. Move the plan out of `testing` **first**, then drop the guards:
   ```bash
   scripts/lv-exec.sh lv-registry-update.sh PLN-NNN testing complete - \
     --commit "test(PLN-NNN-<slug>): human test passed — complete"
   scripts/lv-exec.sh lv-gate-close.sh PLN-NNN "manual test passed" --only manual-test
   scripts/lv-exec.sh lv-unclaim.sh PLN-NNN-<slug>
   ```

   **If `lv-registry-update.sh` exits non-zero here, stop — do not run the two lines
   below it.** They are the guards, and dropping them on a plan the registry still
   reads as `testing` is the race `docs/guard-ordering.md` exists to prevent. A
   refusal naming an OPEN gate means a question is still waiting on a human
   (LVI-008; unattended that includes `manual-test`, LVI-009): unattended, unclaim and exit 0 — the gate holds
   dispatch; attended, put its question to the human and close it with their answer
   via `lv-gate-close.sh PLN-NNN "<answer>" --only <gate>`, then retry. Otherwise the
   refusal you will see here is the `eyes:blocking` completion guard: a Manual
   criterion has no PASS, no deferral and no answered gate, and by this point the
   PR is already merged to `release`, so the work is shipped and only the bookkeeping
   is wrong. Resolve what it names — `lv-manual-lint.sh PLN-NNN --open` lists the open
   criteria and, where `test-progress.md` holds a row that nearly matches one, says
   so. The bare `lv-manual-lint.sh PLN-NNN` grades criterion *wording* and exits 0
   with a criterion still open, which is a contradiction that has cost a diagnosis
   (client-b WFI-033) — **the most likely cause of this refusal is a
   `test-progress.md` Criterion column holding a paraphrase rather than `plan.md`'s
   exact text.** Then re-run this step. If you cannot resolve it, **[GATE]**
   `needs-input` naming the refusal verbatim and exit still holding the claim; a
   claimed plan a human is brought to beats an unguarded one in a state nobody owns.

   **Say what actually happened in that message.** "human test passed" is the
   attended wording and it is a claim about a person. An unattended run that
   reached `complete` because every Manual criterion was legitimately deferred
   did not have a human test — PLN-191 went `testing → complete` in three
   minutes with `GATES: 0`, deferred four `(external)` criteria, and then
   committed a human acceptance test that never occurred, on a plan whose own
   design rationale was "attended, no bypass" (WFI-229). The deferral path
   itself is sanctioned; asserting a test into git history is not. In both
   modes, use the wording that matches the route taken:

   | What happened | Commit message |
   |-|-|
   | A human accepted criteria in `/lv-accept` (rows whose Notes carry `human (/lv-accept)` or `human: [all] (/lv-accept)`) | `test(PLN-NNN-<slug>): accepted by a human, automated half passed — complete` |
   | Every Manual criterion deferred `(external)` / `(soak)` | `test(PLN-NNN-<slug>): criteria automated or deferred, no human test — complete` |
   | Automated + Chrome-assisted only, no Manual criteria at all | `test(PLN-NNN-<slug>): automated criteria passed, none required a human — complete` |

   Whichever line you write, the plan's `## Steps`-level record of *which*
   criteria ran, deferred or were skipped goes into `progress.md` before step 7
   deletes `test-progress.md`. A completed plan with no such record leaves the
   next reader unable to tell an automated pass from an unworked one.
   The `lv-gate-close.sh` line is normally a no-op: a plan that went through `accept:manual` had its gate closed by `/lv-accept` on the hand-back. It stays because a pre-split plan can still reach here with one open, and it is safe to run when no gate is open.

   **The order of these three lines is the contract — see [Order of exit](../SKILL.md#order-of-exit).**
5. Close linked bugs (if plan Goal has `**Bug:** BUG-NNN`):
   ```bash
   scripts/lv-exec.sh lv-bug-close.sh BUG-NNN PLN-NNN-<slug>
   ```
   It commits the rename itself, both sides. Do not add the bug folder to any commit of your own — the destination path alone leaves the deletion staged for whoever commits next, which is how six bugs ended up tracked at `triaged/` **and** `closed/` in the same HEAD (WFI-136).
6. Clean up feature branch and worktree:

   **Nothing of yours may still be running in that directory.** Removing a
   worktree out from under a live test runner does not stop the runner — it
   keeps going against a path that no longer exists, and every remaining test
   fails on `DirectoryNotFoundException`. PLN-260 produced 446 such failures
   from a plan that had already reached `complete`, and the wreckage reads
   exactly like a broken implementation (WFI-239). The runner was backgrounded,
   which unattended rule 2 already forbids; this check is the second line of
   defence, and it costs one command:
   ```bash
   pgrep -fl "feature-branches/PLN-NNN-<slug>" || true
   ```
   Anything listed is yours to wait for or kill **before** the removal. If you
   cannot account for a process, stop and report it rather than removing.

   **Then carry out what git will not.** `--force` deletes untracked and
   ignored files with the directory, and some projects keep real deliverables
   out of git on purpose — generated renders, media, anything too large to
   track. A project names those paths under `preserveIgnored:` in
   `levain.yml`; this copies them to the develop root, and is a no-op when
   nothing is named. PLN-027's 24 renders, the whole content of the gallery it
   built, were deleted here at completion (WFI-023, WFI-024).
   ```bash
   scripts/lv-exec.sh lv-worktree-preserve.sh feature-branches/PLN-NNN-<slug>; echo "preserve exit=$?"
   ```
   Exit `0` — go on. Exit `2` — **do not remove the worktree**: the files it
   names exist nowhere else, or a service the operator started from this
   worktree is still running there (it names the service and pid). Report
   them, leave the worktree and branch in place, and finish the rest of the
   exit; the plan is still complete. Never stop the operator's service
   yourself.

   **And check for source files git never saw.** `lv-registry-update.sh`
   refuses `active → verify` while one exists, but a fix cycle or a hand edit
   can add one later. The worktree holds the only copy, and the branch you just
   merged does not build without it (a client's BUG-065):
   ```bash
   scripts/lv-exec.sh lv-ignored-sources.sh PLN-NNN; echo "ignored exit=$?"
   ```
   Exit `1` — **do not remove the worktree or delete the branch.** File the
   paths it lists as a bug, so a clean checkout builds again:
   ```bash
   scripts/lv-exec.sh lv-bug-new.sh "PLN-NNN sources are git-ignored — a clean checkout does not build" \
     --source agent:lv-test \
     --description "<the lines lv-ignored-sources.sh printed>; the copies are in feature-branches/PLN-NNN-<slug>, which was kept"
   ```
   Then finish the rest of the exit, and say in the summary that the worktree
   was kept and why. A listed path the build or start command writes on every
   run is not a lost source: file no bug for it, keep the worktree all the
   same, and name it in the summary as one to declare under `levain.yml`
   `ignoredSources.derived:` — a human's edit, never yours (a client's
   LVI-057). Exit `0` or `3` — go on.
   ```bash
   git worktree remove feature-branches/PLN-NNN-<slug> --force 2>/dev/null || true
   git branch -d "$CURRENT_BRANCH" 2>/dev/null || true
   scripts/lv-exec.sh lv-docker-cleanup.sh --images || true
   scripts/lv-exec.sh lv-worktree-reap.sh PLN-NNN || true
   ```
   `lv-worktree-reap.sh PLN-NNN` finishes what the two lines before it could not: a worktree the removal left behind, and nothing of any other plan's. It keeps, and says why, anything with uncommitted tracked changes, untracked files that are not gitignored, git-ignored sources, or a line in `.levain/worktree-keep.txt`, and never deletes an unmerged branch (a client's LVI-075). Its first run in a project only prints what it would remove.
   The last line gives back the images this plan's compose project built (about 570 MB each), dangling images and surplus build cache. It touches nothing a container uses and nothing no plan built, and is silent with no Docker running; its exit never changes the outcome (a client's LVI-076).
7. Clean up test progress and commit REGISTRY/bug changes:

   **Write the summary into `progress.md` before deleting the file it came
   from.** `test-progress.md` is working state and goes; the one-line-per-
   criterion record of what ran, what deferred and why is the plan's evidence
   that it was tested at all, and PLN-191 completed leaving none of it (WFI-229).
   If the file is already gone, the `→ complete` transition took it: it moves
   `test-progress.md` into `progress.md` under `## Test record` whenever it
   completes a plan, so a plan completed any other way does not leave it
   tracked (a client's LVI-043). Write the summary from that section.
   Append a `## Testing — YYYY-MM-DD` section to `plans/PLN-NNN-<slug>/progress.md`
   listing each criterion and its outcome (PASS / FAIL-then-fixed / deferred
   `(external)` / deferred `(soak)`), then:
   ```bash
   rm -f plans/PLN-NNN-<slug>/test-progress.md
   scripts/lv-exec.sh lv-commit.sh "test(PLN-NNN-<slug>): complete — merged to develop" --allow-empty \
     --add plans/PLN-NNN-<slug>/test-progress.md plans/PLN-NNN-<slug>/headless plans/PLN-NNN-<slug>/progress.md plans/auto-test-log.md \
     --branch develop
   ```
   **Never a bare `git add … ; git commit --allow-empty` here.** That was this
   line until v6.3.1 and it is the widest index-sweep left in the pipeline: the
   `git add` is atomic, so one absent path (`deferred-criteria.md` in a project
   that has never deferred a criterion) staged nothing at all, and the bare
   commit that followed took *the entire shared develop index* — every other
   live worker's staged work, filed under this plan's completion message.
   client-a saw one such commit carry an interactive session's unreviewed
   test edits to develop (WFI-123) and another swallow a concurrent spec run's
   reviewed `plan.md` (WFI-122). `lv-commit.sh` builds the commit from the
   pathspec, skips paths that do not exist, and — as of v6.3.1 — refuses
   outright if the checkout has been moved off develop under you.

   No `bugs/` path belongs in this pathspec at all — step 5 already committed
   the rename, both sides. Never `bugs/` wholesale either; that is as wide as
   the index sweep this replaced. `plans/deferred-criteria.md` is gone from it
   for the same reason: `lv-defer-criterion.sh` now commits that file together
   with the `plan.md` checkoff that belongs to it, and this pathspec could only
   ever carry one of the two (WFI-144).
8. Display:
   ```
   Acceptance passed
   PR created: [PR URL]  (or "No PR needed — already on release")
   Feature merged to develop
   Plan moved to complete
   
   Next: Run /lv-release to merge to staging, then /lv-deploy to promote to main.
   ```
   Then run `scripts/lv-exec.sh lv-check-reboot-flag.sh` and append any output to the message above.

### If findings (failures)

1. Write findings to `plans/PLN-NNN-<slug>/findings.md` on develop (from worktree, path is `../../plans/PLN-NNN-<slug>/findings.md`):
   ```markdown
   ## Acceptance — YYYY-MM-DD
   
   - [ ] **Behavior**: Button doesn't respond on mobile
   - [ ] **Design**: Users expect different flow ← ESCALATED
   ```
2. Destroy container (from worktree):
   ```bash
   ../../scripts/lv-exec.sh lv-docker-down.sh $PLAN_NAME
   ```
   **Keep the worktree and the branch.** Only the all-pass exit removes them; the fix is built there (a client's LVI-008).

Steps below run from **project root** — use absolute path `cd /absolute/path/to/project`:

3. Switch to develop:
   ```bash
   cd /absolute/path/to/project
   scripts/lv-exec.sh lv-infra-reset.sh
   scripts/lv-exec.sh lv-stash.sh push checkout
   git checkout develop
   eval "$(scripts/lv-exec.sh lv-stash.sh pop checkout)"
   # Auto-resolve infra conflicts from the restore (infra files always match develop)
   scripts/lv-exec.sh lv-infra-reset.sh
   # Same guard as the all-pass path, and the same scope: this plan's folder
   # only. A `plans/`-wide add here commits other live workers' in-flight files
   # under your message (WFI-109, WFI-110).
   if [ "${LV_RESTORED:-false}" = "true" ]; then
     scripts/lv-exec.sh lv-commit.sh "test(PLN-NNN-<slug>): pending plan changes restored after checkout" \
       --add plans/PLN-NNN-<slug>/
   fi
   ```
4. Determine the route, move the plan out of `testing` **first**, then drop the guards:
   ```bash
   route=$(scripts/lv-exec.sh lv-findings-route.sh plans/PLN-NNN-<slug>)
   case "$route" in
     escalated) MSG="test(PLN-NNN-<slug>): escalated findings — needs replanning" ;;
     *)         MSG="test(PLN-NNN-<slug>): N findings from acceptance — routing to spec" ;;
   esac
   ```
   **The target state is `draft` whatever `$route` says. `$route` picks the commit message and the display line, never the state.** `escalated` means the findings need design decisions; `active` means they are code fixes, and they still go to `draft` because Opus reviews every acceptance finding before the builder sees it. The router's word `active` is the name of the state verify sends a plan to, and that is exactly the trap: a client's tester read it as the transition and moved PLN-141 `testing → active`, past the planner (a client's LVI-062). `testing → active` belongs only to the post-merge-check, merge-blocked and develop-conflict paths of [If all pass](../SKILL.md#if-all-pass), where the build itself is broken and no plan review is owed — and to step 3d's `A11Y=fail` (LVI-084), whose findings are mechanical axe violations the builder fixes without a plan review.
   - **`escalated`**: display "N escalated findings require design decisions. Run /lv-spec."
   - otherwise: display "N findings written. Run /lv-spec to review and route to builder."

   ```bash
   scripts/lv-exec.sh lv-registry-update.sh PLN-NNN testing draft \
     --commit "$MSG" \
     --add plans/PLN-NNN-<slug>/findings.md plans/PLN-NNN-<slug>/test-progress.md \
           plans/auto-test-log.md
   scripts/lv-exec.sh lv-gate-close.sh PLN-NNN "acceptance found N issue(s)" --only manual-test
   scripts/lv-exec.sh lv-unclaim.sh PLN-NNN-<slug>
   ```
   Close the gate on this path too. A findings exit sends the plan to `draft`, and a `manual-test` gate left open there parks it in front of a planner who has nothing to answer.

   **`--only manual-test` is not optional, on either exit path.** The only gate this skill opens is `manual-test`, and without the flag the script closes whatever is open — which on a busy plan is somebody else's question. client-b' PLN-010 had an unattended worker open a `needs-input` gate asking about a test account while an attended `/lv-test` held the claim; the tester's exit closed that gate and recorded "manual test found 1 issue(s)" as the answer to it (WFI-010). With the flag, a different gate open is exit 5 and nothing is touched: go answer it deliberately, then retry. No gate open at all is a silent no-op, as before.

   **The order of these three lines is the contract — see [Order of exit](../SKILL.md#order-of-exit).**

### Order of exit

Every exit path from this skill drops the plan's two dispatch guards — its gate and its claim. **The state transition is committed before either of them is released, and the claim is released last.**

```
lv-registry-update.sh …  ← the plan leaves `testing`, committed, in one locked step
lv-gate-close.sh …       ← first guard down
lv-unclaim.sh …          ← last guard down
```

The reverse order is a check-then-act race, and client-a ran it: an attended session closed PLN-006's `manual-test` gate at 15:32:33Z and committed `testing → draft` five seconds later. The daemon swept at 15:32:35Z — inside that window the plan was ungated, unclaimed and still reading `testing` — and spawned an unattended tester onto a plan that was already on its way back to the planner. That worker re-ran the whole e2e scope and opened a *fresh* `manual-test` gate on a plan that had sat in `draft` with five unaddressed findings for four minutes, which then blocked the plan from reaching `/lv-spec` at all (WFI-079).

While the transition is uncommitted it does not exist to any other session; while the gate or claim is up, no worker can be dispatched regardless of what the registry says. Committing first means there is never an instant where the plan is both unguarded and stale.

**One case needs the gate answered before the transition: the human's answer *is* the evidence.** It is rare since the accept split — a human's ruling on a criterion is normally made and recorded in `/lv-accept` (a scope-out ticks the box and files a bug) — but a pre-split plan, or an operator completing one by hand, can still reach it. `testing → complete` refuses while an `eyes:blocking` criterion is unchecked, has no PASS in `test-progress.md`, and its `manual-test` gate is unanswered. When the operator rules the plan complete *over* a FAIL — a spike whose failed criterion is the answer it was run to find — none of the first two can be written honestly; the gate's answer is the only record. Then, and only then, the order is:

```
(claim still held)
lv-gate-close.sh PLN-NNN "<the operator's ruling, in their words>" --only manual-test
lv-registry-update.sh PLN-NNN testing complete …
lv-unclaim.sh PLN-NNN
```

The claim is what makes this safe: the race above needs the plan unguarded, and a held claim is a guard. Do not tick the criterion or write a PASS row to get past the refusal — that records a test result nobody saw — and do not reach for `LV_ALLOW_UNTESTED=1`, which leaves no answer behind at all. Never release the claim between the two steps (WFI-025).

`lv-spawn.sh` re-reads the registry immediately before it launches and stands down on a state it cannot act on, so a worker is not dispatched into a window this small. That is a backstop, not the fix — it narrows the window to milliseconds rather than closing it.

**After the guards are down, push develop.** Neither exit path above does otherwise — both routes commit locally and nothing pushes, and this is an unattended agent with no session boundary to force it. client-c's WFI-012: `origin/develop` sat 38 commits behind local develop across a session's worth of automated verify/test cycles. Best-effort, never a routing failure — the transition above already committed and is the outcome that matters:
```bash
scripts/lv-exec.sh lv-retry.sh --label "push develop" -- git push origin develop \
  || echo "lv-test: push to origin/develop failed after retries — local commits are ahead; push by hand" >&2
```

---
