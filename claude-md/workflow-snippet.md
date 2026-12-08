> **`WORKFLOW.md` in the project root is the entry-point contract** — how work
> enters the pipeline, which git hooks fire automatically, and the
> `lv-orchestrate.sh` exit codes an external process needs to drive a plan.
> Read it before automating anything against this repo.

## When the workflow itself misbehaves — file it

**This applies in every workflow session, attended or unattended.**

If the harness does something its own documentation does not describe, record it
before moving on:

```bash
scripts/lv-exec.sh lv-issue.sh --source <skill-or-script> \
  --expected "<what the docs say should happen>" \
  --actual   "<what happened, verbatim>" \
  --context  "<plan id, branch, state>"
```

It appends to `WORKFLOW-ISSUES.md` at the project root. These are swept into the
Levain library periodically and fixed **upstream**, so one report
becomes a fix for every project using the workflow. A problem you work around
silently is one everybody keeps hitting.

**File it when:**

- A `lv-*` script exits non-zero with an error that isn't a documented outcome
- A skill instruction references a file, command, state, or column that doesn't exist
- The registry contradicts reality — state says one thing, the worktree or branch says another
- A plan loops, or a gate opens that shouldn't have
- Documented behavior and observed behavior disagree

**Do not file:**

- Application build or test failures — that's the plan's work, not a harness fault
- Legitimate verify or test findings — those belong in the plan's `findings.md`
- Application bugs — use `/lv-bug`
- The user changing their mind, or you misreading an instruction that was correct

**Then carry on.** Filing is a side note, never a reason to abandon the run. Work
around the problem if you can and say what you did in the report's `--notes`. If
you genuinely cannot proceed, file the issue *first*, then escalate normally.

Never edit `WORKFLOW-ISSUES.md` by hand, and never "fix" a workflow script inside
a client project — the fix belongs in the library, or the next deploy overwrites it.

## Running the pipeline from one terminal

The orchestrator dispatches unattended workers by REGISTRY state, so the four
terminal roles below become optional rather than mandatory:

```bash
scripts/lv-exec.sh lv-orchestrate.sh --sweep --dry-run   # preview — always do this first
scripts/lv-exec.sh lv-orchestrate.sh --daemon            # continuous dispatch
scripts/lv-exec.sh lv-orchestrate.sh BUG-094             # drive one item end to end
```

`/lv-tray` shows what's in flight. `/lv-attend` drains the queue of decisions
the orchestrator refused to make on its own (spec approval, manual acceptance
criteria, deploys). It ships **disabled** — workers run with
`--dangerously-skip-permissions`, so enabling it is a deliberate human decision
made in `levain.yml`.

## Workflow Setup

If `levain.yml` exists in the project root but has blank values, detect them from the project before using any workflow skill:

1. Scan for build/test commands — check `package.json` scripts, `*.csproj`/`*.slnx`, `Makefile`, `pytest.ini`, `go.mod`, etc.
2. Identify source directories from the project structure
3. Detect namespace/module conventions from existing source files
4. Present the detected values to the user and confirm before writing

Do this once. After `levain.yml` is filled in, the workflow skills will use those values automatically.

## Multi-Session Workflow (Brainstorm → Plan → Implement → Verify → Test → Release)

### Branch Strategy

| Branch | Role | Terminals | Purpose |
|-|-|-|-|
| `develop` | Planning & coordination | T1 (Intake), T2 (Planner) | All plan content lives here |
| `feature/*` | Implementation | T3 (Builder), T4 (Tester) | Code + `.plan-ref` only |
| `release` | Staging integration | Release manager | Pre-production testing |
| `main` | Production | — | Historical record |

### Directory Structure
```
plans/
  REGISTRY.md                  # SINGLE SOURCE OF TRUTH for plan state
  PLN-001-user-auth/           # immovable plan folder (never moves)
    plan.md                    #   spec: goal, steps, tests, design decisions
    findings.md                #   append-only: verify agent + human test results
    progress.md                #   implementer log
  PLN-002-login-fix/
    plan.md
    findings.md
    progress.md
  briefs/                      # /brainstorm — ideas and exploration
    INDEX.md
    TEMPLATE.md
  TEMPLATE.md                  # plan template

bugs/
  open/    triaged/    closed/

feature-branches/              # git worktrees
  PLN-003-payment-hook/
    .plan-ref                  # contains "PLN-003" — one line, links to plans/ on develop
                               # gitignored: per-worktree state, never committed
    src/                       # code only, no plan content
```

**Plans never move.** State is a column value in `REGISTRY.md`, not a folder location.
**Feature branches have no plan content** — only a `.plan-ref` file with the plan ID, and that
file is gitignored, so the branch carries nothing but code. A committed `.plan-ref` rides every
merge out of the worktree it describes and ends up tracked on develop, release and main.

### State Machine

```
draft → ready → active → verify ──[agent]──→ testing → complete
                  ↑          |
                  |          ├→ active  (fix cycle)
                  |          └→ draft   (escalation)
                  └→ draft  (implementer escalation)
```

| State | Meaning | Who acts next |
|-|-|-|
| `draft` | Being written or needs replanning | T2 (lv-spec) |
| `ready` | Spec approved, waiting for builder | T3 (lv-implement) |
| `active` | Being implemented or in fix cycle | T3 |
| `verify` | Verify agent running automated checks | (automatic) |
| `testing` | Passed automated checks, needs human test | T4 (lv-test) |
| `complete` | Done | — |
| `abandoned` | Dropped on purpose — terminal, but not successful | — |

### Model & Agent Strategy

| Skill | Model | Role | Agents |
|-|-|-|-|
| `/lv-tray` | haiku | T1 Orchestrator | none |
| `/lv-brainstorm` | sonnet | T1 Intake | none |
| `/lv-spec` | opus | T2 Planner | codebase exploration (haiku) |
| `/lv-implement` | sonnet | T3 Builder | build/test verification (haiku) |
| `lv-verify` | sonnet | Verify Agent (auto) | parallel checks (haiku) |
| `/lv-test` | haiku | T4 Tester | none |
| `/lv-release` | haiku | Release — merge PRs, E2E | none |
| `/lv-deploy` | haiku | Deploy — promote to main | none |

### Orchestrator (`/lv-tray`) — haiku
Reads REGISTRY.md, reports pipeline state, recommends next action.

### Brainstorm Role (`/lv-brainstorm`)
- Write to `plans/briefs/<name>.md`, explore options, track status (Idea → Exploring → Decided)
- A brief at **Decided** is input for `/lv-spec`

### Planner Role (`/lv-spec`)
- **Entry:** `grep "| draft |" REGISTRY.md` → show available work
- Creates immovable plan folder at `plans/PLN-NNN-<slug>/`
- Runs review gate; on pass, updates REGISTRY `draft→ready`
- For replanning: reads ESCALATED findings, writes Amendment, updates `draft→ready`

### Implementer Role (`/lv-implement`)
- **Entry:** `grep "| ready |" REGISTRY.md` or `grep "| active |"` for fix cycles
- Creates feature branch + worktree, writes `.plan-ref`
- Reads plan from develop worktree (`../../plans/PLN-NNN-<slug>/plan.md`)
- **Exit:** Updates REGISTRY `active→verify` — triggers verify agent automatically

### Verify Agent (`lv-verify`) — autonomous
- **Triggered by:** REGISTRY state change to `verify` (hook)
- Checks code (build/test), spec completeness, design soundness
- **Auto-routes:** clean→`testing`, findings→`active`, escalated→`draft`
- Writes flat checklist findings to `findings.md` on develop

#### Tiered Test Gating (BRF-080)
Feature-branch verify runs a **scoped** test suite, not the full suite. The scope is the union of:
- `## Test Scope` bullets in the plan (planner-declared)
- Auto-detected categories from `git diff develop..HEAD` via `testMappings`
- Mandatory categories (`testScopeMandatory`) — always included

Category names and filter substrings live in `levain.yml → testScopes`. `lv-release` and `lv-deploy` run the full suite with no filter — the aggregation guarantee that every test skipped on a feature branch runs before production. Missing/empty `## Test Scope` → full-suite fallback, except under `projectProfile.testMode: relaxed` (pre-launch only), where nothing on a feature branch falls back to the full suite, release and deploy run the build and `smoke_command`, and `lv-regress.sh` runs the full suite on the release tip.

Both run it through `lv-suite-run.sh`, which executes `test_command` from `levain.yml` verbatim and prints the receipt those skills quote (`SUITE_CMD=` / `SUITE_LOG=` / `SUITE_RESULT=`). The guarantee is enforced there rather than requested of the worker: a run that narrows the suite and reports a count cannot be told from a full one, and one that did exactly that pushed `release` on a single assembly (WFI-252).

### Tester Role (`/lv-test`)
- **Entry:** `grep "| testing |" REGISTRY.md`
- Human acceptance testing in the feature worktree
- **Exit (pass):** Creates PR to release, updates REGISTRY `testing→complete`
- **Exit (fail):** Writes findings, routes to `active` or `draft`

### Release (`/lv-release`)
- Merges approved PRs to release branch, runs E2E tests
- Validates staging before anything touches main

### Deploy (`/lv-deploy`)
- Promotes validated release → main
- Updates REGISTRY to `complete`, closes bugs, back-merges to develop

### Findings Format (flat checklist)
```markdown
## Verify — 2026-04-06

- [ ] **Code**: Login endpoint returns 500 on empty password (src/auth.ts:42)
- [ ] **Spec**: Rollback section has TBD placeholder
- [ ] **Design**: Auth model incompatible ← ESCALATED
```

Routing: ESCALATED → `draft`, unchecked → `active`, all checked → advances.

### Conflict Avoidance
- Plans live only on develop — feature branches have no plan content to conflict
- REGISTRY.md is row-based — concurrent edits to different rows **auto-merge across branches**
- Each terminal writes its own REGISTRY rows (T2: draft/ready, T3: active/verify, T4: testing/complete)

**That is a statement about `git merge`, not about concurrency.** Two workers in
the *same* working directory share one git index, and `git add <paths> &&
git commit` commits the whole index — not the paths just added. So a commit can
carry off work another worker staged seconds earlier, in either direction:
yours swallowing theirs, or theirs swallowing yours (WFI-048/049).

Under the orchestrator this is routine, not exotic: `spec`, `consistency` and
`test` all run on develop, and the per-role concurrency caps do not prevent it
because the race is *across* roles.

**Commit through `lv-commit.sh`, which scopes the commit to a pathspec:**

```bash
scripts/lv-exec.sh lv-commit.sh "<message>" --add <path>...
```

Name every path the commit should carry, including `plans/REGISTRY.md` when a
state transition belongs with it. Anything another worker has staged stays
staged, and your own message stays attached to your own change — which is what
makes an unattended approval auditable afterwards.

## Local Dev Environment

If `local_start_command`, `local_deploy_command`, and `local_stop_command` are configured in `levain.yml`, a local dev environment script is installed at `.claude/on-implement-commit.sh`. It starts automatically on every `implement(` commit and shuts down after 60 minutes of inactivity.

**Runs on feature branch worktrees** — T3/T4 work in their isolated worktree directory.

| Command | Effect |
|-|-|
| `.claude/on-implement-commit.sh start` | Start environment, begin 60-min timer |
| `.claude/on-implement-commit.sh deploy` | Start + rebuild, reset timer |
| `.claude/on-implement-commit.sh stop` | Stop environment, cancel timer |
| `.claude/on-implement-commit.sh status` | Running state + minutes remaining |
