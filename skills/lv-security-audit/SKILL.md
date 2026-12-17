---
name: lv-security-audit
description: Whole-project security audit, run unattended by the orchestrator's security-audit role every security.auditEveryDays, before launch, or on `lv-orchestrate.sh --security-audit`. Files bugs and one report; never edits source. NOT user-invocable.
user_invocable: false
model: opus
---

# Security Audit

**`help` / `--help`:** if that is the whole argument, print the `## Usage` block at the end of this file verbatim and stop.

A whole-project review for what per-plan review cannot see: weaknesses that sit between plans,
in code no recent plan touched, or in how the shipped pieces fit together (a client's LVI-080).
The orchestrator's `security-audit` role runs it on `orchestrator.models.securityAudit` (default
opus), one run per window (`scripts/lv-exec.sh lv-security-audit.sh --status`).

## What you may write — and nothing else

- **Bugs**, through `scripts/lv-exec.sh lv-bug-new.sh` only.
- **One report**, `plans/security-audits/YYYY-MM-DD.md` (today's date), committed with
  `scripts/lv-exec.sh lv-commit.sh`.

No source edits, no plan edits, no registry transitions, no gates, no branches. A fix is a bug's
job, specced and reviewed like any other.

## Scope

1. **The routes.** `scripts/lv-exec.sh lv-route-inventory.sh --tree` lists every entry point. For
   each: who may call it, and does the code enforce exactly that?
2. **The source.** Authentication and session handling, authorization on every entry point,
   input that is stored or echoed, redirects, outbound email links, file uploads, secrets in
   config, logging of sensitive values, dependency pinning.
3. **The catalogue.** `scripts/lv-exec.sh lv-security-catalogue.sh --list`, and
   `.claude/docs/catalogue/security/web.md`: check each entry against every entry point it applies
   to, not just the plans that named it.
4. **Live checks against a local or stage build only.** Bring the app up the way `/lv-test` does
   (`scripts/lv-exec.sh lv-docker-up.sh` or `/lv-stage`), then run headless and HTTP checks
   (`lv-headless-http.sh`, `lv-headless-eval.sh`, the catalogue's `--check` commands) against it.
   **Against production, only passive GETs** — response headers and the health endpoint
   (`production_url` in `levain.yml`). Never a POST, a sign-in attempt, a forged header or a
   repeated request against production.
5. **The last scans.** `.claude/orchestrator/security/last-tree.receipt` and the daily scan's
   state (`scripts/lv-exec.sh lv-security-daily.sh --status`).

## Filing

For each finding, **first grep `bugs/` for an existing match** — the route, the advisory id, the
weakness (`grep -ril "<route or id>" bugs/open bugs/triaged`). A match gets a line in the report
naming that bug, not a second bug. Otherwise:

```bash
scripts/lv-exec.sh lv-bug-new.sh "security: <what, where>" --severity <Critical|High|Medium|Low> \
  --source agent:security-review --regresses <PLN-NNN|pre-existing|unknown> \
  --description "<the weakness, the entry point, how it is reached>" \
  --steps "<the request or check that shows it, never a secret value>" \
  --expected "<the refusal that should happen>" --actual "<what happens>"
```

`--regresses` names a completed plan only when one clearly introduced the code; otherwise
`pre-existing`. Never put a secret, a token or a cookie value in a bug or the report.

## The report

`plans/security-audits/YYYY-MM-DD.md`:

```markdown
# Security audit — YYYY-MM-DD

**Model:** <model> · **Trigger:** <periodic | pre-launch | requested> · **Build:** <sha, local or stage>

## Coverage
<entry points reviewed (n of n from lv-route-inventory.sh), catalogue entries checked, live checks run>

## Findings
| # | Severity | Entry point | Finding | Bug |
|-|-|-|-|-|

## Already filed
<findings that matched an existing bug, with its id>

## Not checked
<what could not be reached, and why>
```

Commit it with the bugs already committed by `lv-bug-new.sh`:

```bash
scripts/lv-exec.sh lv-commit.sh "security-audit: YYYY-MM-DD — <n> finding(s), <m> bug(s) filed" \
  --add plans/security-audits/YYYY-MM-DD.md
```

**Nothing found is a result, not a skip.** Write the report anyway, with `## Coverage` filled
and `## Findings` reading `None.` — the report is how the next audit, and a person, know this
window was covered.

| You see | Do |
|-|-|
| The app will not come up locally or on stage | Skip step 4; list it under `## Not checked` with the error's first line |
| A finding already has an open or triaged bug | No new bug; list it under `## Already filed` |
| A finding is in code a plan in flight is changing | File it anyway, linking the plan in `--links` |
| A check would need a write, a sign-in or a forged header against production | Do not run it; `## Not checked` |
| A secret is in the source | File Critical, naming `file:line` and the kind of secret, never its value |

## Unattended mode

This skill only runs unattended. There is no artifact to claim beyond `SECAUDIT`, which the
dispatcher holds for you. Ask nothing: a question you cannot answer from the code is a line under
`## Not checked`. Stop the app you started before you exit
(`scripts/lv-exec.sh lv-docker-down.sh`). Exit 0 once the report is committed.

## Usage

```text
(not typed: the orchestrator's security-audit role runs it)
scripts/lv-exec.sh lv-orchestrate.sh --security-audit    start one now, in the background
scripts/lv-exec.sh lv-security-audit.sh --status         when the last one started
```
