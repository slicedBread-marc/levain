# lv-test reference — auto-test mode

Read from [../SKILL.md](../SKILL.md) order of work step 4, and from `/lv-accept` step 7.

### Auto-test mode

Entered from the [order of work](../SKILL.md#unattended-mode)'s step 4, and from `/lv-accept` when the human picks `[a]`. Active only when `autoTestGrowth.enabled: true` in `levain.yml`.

**Why this exists:** instead of walking a person through a manual check, spawn a sonnet subagent that writes (or locates) a real automated test, runs it, and commits it on pass. The test ships with the PR and runs in every subsequent verify — that's how the automated base grows. If a future plan's change makes the assertion wrong, verify fails naturally and the user learns of it without ceremony.

**Read config** (first `[a]` only — cache afterward):

```bash
CFG="$DEVELOP_ROOT/levain.yml"
AUTO_TEST_MODEL=$(awk '/^  agentModel:/{print $2; exit}' "$CFG")
AUTO_TEST_LOG_CANDIDATES=$(awk '/^  logCandidatesOnFail:/{print $2; exit}' "$CFG")
AUTO_TEST_LOG=$(awk '/^  logFile:/{print $2; exit}' "$CFG")
TEST_CMD=$(awk '/^test_command:/{sub(/^test_command: */,""); gsub(/^"|"$/,""); print; exit}' "$CFG")
TEST_FILTER=$(awk '/^test_filter_flag:/{sub(/^test_filter_flag: */,""); gsub(/^"|"$/,""); print; exit}' "$CFG")
NAMESPACE=$(awk '/^namespace_convention:/{sub(/^namespace_convention: */,""); gsub(/^"|"$/,""); print; exit}' "$CFG")
```

**Build context and spawn the agent** (per criterion):

```bash
CHANGED_FILES=$(git diff --name-only develop...HEAD | head -50)
PLAN_GOAL_BLOCK=$(awk '/^## Goal/{f=1;next} /^## /{f=0} f' "$DEVELOP_ROOT/plans/$PLAN_NAME/plan.md")
```

```
Agent(model: $AUTO_TEST_MODEL, prompt: "
Write or locate an automated test for this acceptance criterion.

Criterion:
  <criterion text>

Plan goal:
  $PLAN_GOAL_BLOCK

Files changed on this branch (diff vs develop):
  $CHANGED_FILES

Project conventions:
  - Test command: $TEST_CMD
  - Single-test filter flag: $TEST_FILTER
  - Namespace: $NAMESPACE

Procedure:
  1. Grep existing tests for something matching the criterion's intent. If one exists, run it via '$TEST_CMD $TEST_FILTER <name>'. On a clean pass, output: EXISTS:<test name>|<test file path>
     - If the existing test fails when run, DO NOT output EXISTS. Treat the run as the failing attempt and continue to step 2 (write a fresh test) OR if you're confident the existing test is authoritative and its failure reflects a real bug, skip to step 3.
  2. Otherwise write a new test in the test file that sits next to the production code that changed. Follow the project's existing test style and namespace convention. Run it. On pass, git add + commit with message 'test($PLAN_NAME): auto-test — <short criterion>'. Output: PASS:<test name>|<test file path>
  3. After one honest fix attempt, if it still fails, leave the working tree clean (git restore anything you added) and output: FAIL:<short English sentence under 200 chars — e.g. "assertion on status code failed: got 500 expected 400">
     - Do NOT output a bare test name or file path as a FAIL reason. The reason is a human-readable explanation of *why* auto-testing did not produce a green test.

Output contract (exactly one line):
  EXISTS:<test name>|<file path>
  PASS:<test name>|<file path>
  FAIL:<reason>

Do NOT modify production code. Tests only. Final response under 800 characters — one of EXISTS:/PASS:/FAIL: following the contract above.")
```

**Handle the agent's response:**

Parse the line against the contract: prefix is `EXISTS:`, `PASS:`, or `FAIL:`. For EXISTS/PASS, split the payload on `|` into `<test name>` and `<file path>`. For FAIL, the payload is a single reason string — if it happens to look like a test identifier or contains `|`, reject it and treat the criterion as unsettled (do NOT log it as a Candidate).

- **`EXISTS:<name>|<file>`** or **`PASS:<name>|<file>`** — mark the criterion PASS on the current build. Append a row to the **Realized** section of `$DEVELOP_ROOT/$AUTO_TEST_LOG` (create file with headers if absent — see format below) using 5 columns: Plan, Criterion, Test, File, Date. Note the test name alongside the criterion in session memory (it surfaces in the test-progress.md "Notes" column on exit). Continue to the next criterion.
- **`FAIL:<reason>`** —
  - If `AUTO_TEST_LOG_CANDIDATES=true`: append a row to the **Candidates** section of `$DEVELOP_ROOT/$AUTO_TEST_LOG` using **exactly 4 columns**: Plan, Criterion, Reason, Date. Do NOT copy the 5-column Realized format. If the reason contains a `|` character, replace it with `/` before writing to preserve the column count. Say: "Auto-test couldn't produce a passing test: `<reason>`." Then treat the criterion as unsettled (below).
  - Else: treat the criterion as unsettled, silently.

  Unsettled means: here, leave it at `—` with the reason for `accept:manual`; in `/lv-accept`, carry on with the human's walk.

Always sanity-check the tree after the agent exits: `git status --short` should be clean except for a possible new committed test. If it's dirty, the agent left junk — `git restore .` and treat as FAIL.

### Log format

Path: `$AUTO_TEST_LOG` (default `plans/auto-test-log.md`), resolved relative to the develop worktree root.

**Realized entries prove what shape of criterion can be auto-tested** — lv-spec reads them during planning and lv-implement reads them for test-style reference. Every Realized entry is direct feedback that a future plan with a similar criterion should classify it as automated up front.

**Candidate entries** are the agent-failed cases, reviewed by a human later.

Header (create file only if absent — write both section headers at creation time so each always exists):

```markdown
# Auto-test log

Every `[a]` flag hit in `/lv-test` is appended here. `### Realized` entries are
proofs — criteria that a past plan classified as manual but were successfully
automated at test time. Treat each as a signal that a similar criterion in a
future plan should be classified automated from the start.

## Realized

| Plan | Criterion | Test | File | Date |
|-|-|-|-|-|

## Candidates

Agent couldn't produce a passing test. Review during spec work — convert
manually if feasible, or keep as human-tested.

| Plan | Criterion | Reason | Date |
|-|-|-|-|
```

Rows to append (column count is load-bearing — do not cross-paste):

```
# Realized — 5 columns (PASS or EXISTS)
| PLN-NNN | <criterion text> | <test name> | <test file path> | YYYY-MM-DD |

# Candidates — 4 columns (FAIL)
| PLN-NNN | <criterion text> | <reason (short English sentence, no pipes, no bare test names)> | YYYY-MM-DD |
```

Concrete example rows:

```
# Realized
| PLN-081 | Reset link → clean address bar | Handoff_SetsCookieAndRedirects | tests/App.Core.Tests/PasswordResetHandoffTests.cs | 2026-04-18 |

# Candidates
| PLN-035 | Mobile viewport: arcade game never appears | Agent wrote BonusRound_TryPick_ReturnNull_WhenMobile but viewport detection is server-side and the test returned null-or-service-missing; unable to assert client-side auto-skip. | 2026-04-18 |
```

Validation before committing: the Candidates section must have exactly 4 pipe-separated fields per row (plus the leading/trailing pipes). If you just wrote a 5-column row into Candidates, stop and fix it before the exit commit.

Commit the log update as part of the normal test-exit commit (findings or completion path) — no separate commit.
