---
name: lv-escape-review
description: Escape review of a bug that regressed a shipped plan — which stage (spec, verify, test, catalogue) should have caught it, and the change that would have. Run unattended by the orchestrator's escape-review role; writes escape.md only. NOT user-invocable.
user_invocable: false
model: sonnet
---

# Escape Review

**`help` / `--help`:** if that is the whole argument, print the `## Usage` block at the end of this file verbatim and stop.

A bug filed with `--regresses PLN-NNN` escaped a plan that went through spec, verify and test
(a client's LVI-082). Your job is one judgement: **which stage should have caught it, and what
one change to that stage would have.** The lesson goes to the library as a workflow issue, so it
reaches every project — not only this one. The orchestrator's `escape-review` role runs you on
`orchestrator.models.escapeReview` (default sonnet), alongside the bug's own fix. You never block
or touch that fix.

## Done when

`escape.md` is in the bug's folder and `scripts/lv-exec.sh lv-escape.sh --file BUG-NNN` has
printed `ESCAPE_ACTION=…`. That script files or dedupes the issue and commits `escape.md` — you
never call `lv-issue.sh` or `lv-commit.sh` yourself.

## What you may write — and nothing else

`bugs/<state>/BUG-NNN-*/escape.md`. No code, no plan, no findings, no progress, no registry, no
gates, no bugs. The bug may move between `open`, `triaged` and `closed` while you work: find its
folder with `ls -d bugs/*/BUG-NNN-*` just before you write.

## Read, in this order

1. The bug: `bug.md` (and any attachment). Its `**Regresses:**` line names the plan.
2. The plan: `plans/PLN-NNN-*/plan.md` — Goal, Steps, `## Tests`, `## Security`, `#### Manual`.
3. `plans/PLN-NNN-*/findings.md` — what verify and test found and accepted.
4. `plans/PLN-NNN-*/progress.md` — what the implementer said it did.
5. The receipts those cite: suite (`SUITE_CMD=`/`SUITE_RESULT=` lines), security scan
   (`SECSCAN_RESULT=`), headless saves (`headless/c<N>.json`).

## Decide

| The defect… | Missed by |
|-|-|
| was outside what the plan said it would do, or the plan asked for the wrong thing, or a criterion that would have caught it was never written | `spec` |
| was in the diff, and the code, spec-completeness or design review should have seen it | `verify` |
| was a stated criterion that the acceptance run passed, skipped, deferred or walked wrongly | `test` |
| belongs to a known class (security, accessibility, a recurring web weakness) that no catalogue entry covers, so no plan would have asked for it | `catalogue` |
| depended on something no stage could reasonably know then (an upstream change, a production-only condition, a later plan) | `none-foreseeable` |

Pick one. When two fit, pick the **earliest** stage that could have caught it cheaply. A bug
whose plan never touched the code it is in was mis-linked: write `none-foreseeable` and say so
in **Why**.

## escape.md

```markdown
# Escape review — BUG-NNN

**Bug:** BUG-NNN — <title>
**Plan:** PLN-NNN
**Missed by:** spec | verify | test | catalogue | none-foreseeable
**Why:** <three sentences at most, citing the plan line, finding or receipt>
**Change that would have caught it:** <one change to that stage, stated as the behaviour the
skill or script should have — "lv-verify checks …", "lv-spec adds a criterion when …">
```

Each label on one line. The change is a change to the **pipeline**, not to this project's code.
Then:

```bash
scripts/lv-exec.sh lv-escape.sh --file BUG-NNN
```

It files an lv-issue against the skill for `spec`/`verify`/`test`, against `lv-test` proposing a
catalogue entry for `catalogue`, and nothing for `none-foreseeable`. If an open issue with the
same source and class exists it writes `**Covered by:** LVI-NNN` instead.

| You see | Do |
|-|-|
| `lv-escape.sh` exits 1 (a label missing or malformed) | Fix escape.md and run it again |
| The plan folder is gone or unreadable | `none-foreseeable`, **Why:** "plan not readable"; run the script |
| The bug was already fixed and closed | Review it all the same — the lesson is the point |
| Anything else you cannot judge from what you read | `none-foreseeable` with the reason in **Why** |

## Unattended mode

This skill only runs unattended. Ask nothing; a judgement you cannot make is `none-foreseeable`
with the reason. Never edit code, plans or findings. Exit 0 once `lv-escape.sh --file` has
printed `ESCAPE_ACTION=`.

## Usage

```text
(not typed: the orchestrator's escape-review role runs it for each bug filed with --regresses PLN-NNN)
scripts/lv-exec.sh lv-escape.sh --candidates     bugs awaiting an escape review
scripts/lv-exec.sh lv-escape.sh --summary        escapes by the stage that missed them
```
