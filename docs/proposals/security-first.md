# Proposal: security that is checked, not asked for

**Status:** decided 2026-12-17, filed as a client's LVI-068 to LVI-080. Every open question is
answered below, so each issue can be built by a blind sweep without asking.
**Release level:** minor for each issue. None changes when an existing gate opens for work that
was already passing it. LVI-071's release refusal is new behaviour, behind a config key that
defaults on.

## Why

Security in the harness is prose handed to the cheapest model. Nothing deterministic backs it up,
and the findings it does produce can be lost on the way.

- **Escapes are found by accident.** On 2026-12-15 one whole-product review of a client's live
  identity provider filed nine security bugs, all in code that had passed verify and test:
  - no attempt limits on password, magic-link and social sign-in
  - 6-character passwords
  - a required second factor that was not enforced
  - no HSTS
  - PKCE accepting `plain`
  - a session-handoff endpoint left live
  - runtime details on a health endpoint

  Across four other clients, security bugs were found in verify of an *unrelated* plan, or by the
  operator looking at a live site.
- **The same classes recur in client after client.** Missing attempt limits, account enumeration,
  open redirect after sign-in (two clients), missing CSRF tokens, trusted Host headers (reset
  links an attacker controls), and data leaking between accounts. Each project rediscovers them,
  because the library writes none of them down.
- **No tools.** One client runs `npm audit` in CI, and one turns on NuGet audit. None scans for
  secrets, runs SAST or checks headers. The identity provider has nothing.
- **Verify's security reviewer is haiku** (`skills/lv-verify/SKILL.md`, the security
  `Agent(model: haiku, …)`). It is asked to "run the project's package audit command if
  applicable", and nothing runs one.

### Paths where a security finding is lost

1. `lv-findings-route.sh` only warns on an unchecked `← BROAD-SCOPE` line. Filing the bug is
   prose and nothing checks a bug exists, so the plan ships with the finding unticked and unread.
2. An untagged `**Security**` finding routes to `active`. The implementer ticks it, the router
   counts only `- [ ]` lines, and the next verify has no rule to re-check `[x]` lines. The worker
   that wrote the code closes its own security finding.
3. The implementer may retag a finding `← BROAD-SCOPE` on its own judgement, which turns it into
   case 1.
4. An indented checkbox is invisible to the router.
5. `--lane trusted` on a pre-launch project waives every disqualifier, auth, secrets and the
   `security` tag included (`lv-lane.sh`, `LANE_WAIVED`).
6. Lane eligibility reads plan text only. A plan described as a UI tweak that edits an
   authorization attribute stays express.

## Principle

**Pre-launch projects still don't stop for questions** (Levain 15.17.0). Nothing here adds a human
gate to a pre-launch project. Where the analysis suggested one, the decision instead makes sure
that the *automated* security path is never skipped and never self-cleared:

- the plan takes the normal lane;
- a stronger model reviews it;
- a script checks the result.

Live (`governed`) projects keep their existing gates, and LVI-071 adds release refusals.

## Batches and order

The sweep takes issues oldest first, so the filing order is the build order.

| Batch | Issues | What |
|-|-|-|
| A. Close the leaks | 068, 069, 070 | Router, tick provenance, lane |
| B. Deterministic floor | 071, 072 | `lv-security-scan.sh`, secret scan at commit |
| E. Model tier | 073 | Verify's security reviewer configurable, sonnet by default |
| Gap 1. Measure | 074, 075 | Transition events, `--regresses`, `lv-quality.sh` |
| Gap 2. After deploy | 076 | Post-deploy check and `deploy-health` gate |
| D. Spec | 077 | `## Security` section in the plan template |
| C. Catalogue | 078 | Library catalogue of recurring security tests (needs 061, 063, 065, 066, 077) |
| F. After ship | 079, 080 | Daily scan on main, periodic whole-product review |

## Decisions

### LVI-068 `lv-findings-route.sh`: no lost security findings

- A security finding is any line matching `- [ ]` or `- [x]` then `**Security**:`, at **any
  indentation**. The router reads indented ones as top-level.
- Verify records a clean pass as plain text, `Security: no findings (<model>)`, never as a
  checkbox.
- Every unchecked `← BROAD-SCOPE` line, security or not, must name `BUG-NNN` on the same line, and
  `bugs/{open,triaged,closed}/BUG-NNN-*` must exist. Otherwise the router answers `active` and
  prints `BROAD-SCOPE finding without a filed bug: <line>` on stderr. The implementer already has
  the instruction to file and name the bug, so the loop terminates.
- Plans in flight with old unnamed BROAD-SCOPE lines take that path once. There is no migration.
- Tests: extend the existing router coverage, or add `tests/findings-route.sh`.

### LVI-069 Only verify may clear a security finding

- The implementer never ticks a `**Security**` line and never adds or changes its scope tag.
  - **After fixing:** it appends ` — fixed in <sha>` and leaves the box unchecked.
  - **If it believes the finding is out of scope:** it appends
    ` — implementer: out of scope because <reason>` and leaves the line unchecked. The next
    verify decides.
- Verify's next round re-checks every `fixed in` line. It ticks the line or writes a new finding.
- Enforcement is a new `lv-findings-guard.sh <plan-dir>`, run by `lv-findings-route.sh` before it
  routes. For every `[x]` security line, and for every security line carrying a scope tag, the
  guard checks that the commit that introduced that state is a `verify(` commit
  (`git log -S` on findings.md). A `verify(` subject is what lv-verify's commits carry today. If
  the commit is not a `verify(` commit:
  - the guard restores the line to unchecked and untagged;
  - writes ` — reopened: ticked outside verify` on the line;
  - logs `findings-guard` to events.log;
  - continues.
- Update lv-implement step 5 and the BROAD-SCOPE paragraph to say so.

### LVI-070 `lv-lane.sh`: security reasons can't be waived or hidden

- **Under `--lane trusted` on a pre-launch project:** the `auth`/route-policy, `secrets` and
  `security`-tag reasons are never waived. They stay open, so the plan takes the normal lane. The
  build surface, migrations, size and new dependency stay waivable, as today.
- **Diff check:** new `lv-lane.sh --diff PLN-NNN` runs the same `match_globs` and `match_text`
  over `git diff --name-only develop...HEAD` and the diff's added lines. lv-verify runs it first,
  and lv-release runs it before push-covered.
- **A hit on an express plan:**
  - downgrades the plan to normal;
  - writes the reason in `## Lane` as `downgraded at <stage>: <reason>`;
  - logs `lane-downgrade`.
  - The plan continues on the normal path from where it is, and is not sent back to spec.
- Tests: `tests/express-lane.sh`.

### LVI-071 `lv-security-scan.sh`: a receipt, like the suite's

- **Config** in levain.yml, documented in config.example.yml:

  ```yaml
  security:
    audit_command: ""   # empty = detected: *.sln/*.slnx → dotnet list <sln> package --vulnerable --include-transitive;
                        # package.json → npm audit --omit=dev --audit-level=<failOn>; both when both
    secret_scan: auto   # auto: gitleaks if installed, else the built-in patterns; off
    sast_command: ""    # optional, e.g. semgrep --config p/default --error
    failOn: high        # critical | high | moderate
    allowlist: .levain/security-allow.txt  # <advisory-or-fingerprint> <expires YYYY-MM-DD> <reason>
  ```

- **Built-in secret patterns:**
  - private-key headers
  - `AKIA[0-9A-Z]{16}`
  - `ghp_`/`github_pat_`
  - `sk_live_`
  - `re_` plus 20 or more characters
  - `xox[bpa]-`
  - `-----BEGIN` … `PRIVATE KEY`

  Output is `file:line rule` only. **A value is never printed.**
- **Modes:**
  - `--diff <base>` scans the feature diff, used by verify.
  - `--tree` scans the whole tracked tree, used by release, deploy and the daily scan.
  - `--secrets --staged` is used by LVI-072.
- **Receipt:**
  `SECSCAN_AUDIT= / SECSCAN_SECRETS= / SECSCAN_SAST=` each `pass | fail (<n> critical, <n> high) | skipped (<why>)`,
  plus `SECSCAN_LOG=` and `SECSCAN_TREE=<sha>`.
  A run on the same tree sha with the same config hash is reused, the way `lv-suite-run.sh` reuses
  a suite run.
- **Allowlist:** an entry with no expiry, or more than 90 days out, is invalid. An expired entry
  stops suppressing.
- **Verify:** runs it and quotes the receipt in findings.
  - A failure introduced by the diff becomes `**Security**: … ← PLAN-SCOPED`.
  - A pre-existing failure becomes `← BROAD-SCOPE BUG-NNN`, and verify files the bug.
- **lv-release and lv-deploy:** refuse on `fail`, like a red suite, at every tier.
- **`skipped` because a tool is missing:** a warning while pre-launch, a refusal when live. Missing
  gitleaks falls back to the built-in patterns, which is not a skip.
- The library does not install tools. The receipt names the missing tool, and lv-tray shows it.
- Tests: `tests/security-scan.sh` with stub audit commands and a planted fake key. The fake key
  must not match the publish denylist; generate it in the test.

### LVI-072 Secret scan at commit

- `lv-commit.sh` runs `lv-security-scan.sh --secrets --staged` on the paths it commits, and refuses
  on a hit, printing only `file:line rule`.
- install.sh adds `templates/hooks/pre-commit`, which calls the same scan. A client that already
  has a non-Levain `pre-commit` keeps it: install moves it to `pre-commit.local` and the Levain hook
  calls it first.
- Bypass is `LV_SECRET_SCAN=skip`, logged to events.log with the user. lv-spawn.sh unsets it for
  unattended workers.
- Tests: `tests/hooks.sh`.

### LVI-073 Verify's security reviewer: configurable, sonnet by default

- New key `orchestrator.models.securityReview`, default `sonnet`, with `opus` allowed. install.sh
  renders it into lv-verify's security `Agent(model: …)` the way LVI-057 renders frontmatter,
  using a marker comment on that line.
- The reviewer receives the full diff (`git diff develop...HEAD`), the plan's Goal, Steps and
  `## Security` section (LVI-077, when present), and the LVI-071 receipt.
- A new `lv-route-inventory.sh` lists the endpoints and routes declared or changed in the diff:
  ASP.NET `Map*`/`[Http*]`/`[Route]`/`[Authorize]`/`[AllowAnonymous]`, Express-style
  `app.|router.<verb>(`, and file-based app routes. It is a documented heuristic.
- For every new or changed entry point, the reviewer must answer:
  - authentication?
  - authorization rule?
  - attempt or rate limit?
  - input validation?
  - redirect targets?
  - Host or forwarded-header use?
  - which account's data it returns?
- Its checklist names the recurring classes from **Why**.
- Tests: `tests/install-models.sh`.

### LVI-074 Transition events

- `lv-registry-update.sh` appends `transition <ID> <from>→<to> <worker-or-human>` through
  lv-event.sh after its commit succeeds.
- Nothing else changes. events.log stays local, and LVI-075 rolls it up.

### LVI-075 Escaped defects and `lv-quality.sh`

- `lv-bug-new.sh --regresses PLN-NNN|pre-existing|unknown` writes `**Regresses:**` in bug.md.
- **When a person files:** lv-bug proposes the plan from `git log` on the files named.
- **When a worker files:** it sets the field when one completed plan clearly touched the code, and
  `unknown` otherwise.
- Verify's BROAD-SCOPE bugs say `pre-existing`, or the completed plan they name.
- `lv-quality.sh [--days 30]` reports:
  - escape rate: bugs regressing a plan, over plans completed in the window;
  - security escape rate: bugs whose title starts `security:`;
  - fix cycles per plan, counted as `active` entries after the first verify;
  - median time in each state;
  - verify's clean-pass rate.
- `--roll` writes a tracked `plans/metrics/YYYY-MM.md`. The daemon rolls on the 1st, and lv-tray
  shows one summary line.
- No backfill: the counts start when this ships.

### LVI-076 Post-deploy check

After lv-deploy pushes `main`:

1. If the project deploys through GitHub Actions (a `.github/workflows/*` with a push trigger on
   `main`, or `deploy.workflow` in levain.yml), it runs `gh run watch` on the run for the pushed
   sha, with a 20-minute timeout.
2. If `production_url` is set, it runs `lv-wait-healthy.sh` against
   `production_url` + `health_path` (default `/health`) for 5 minutes.
3. If `post_deploy_smoke` is set, it runs it with `PRODUCTION_URL` exported.

- A red result opens a new `deploy-health` gate, never self-answerable. The gate lists the batch's
  plans and their Rollback sections, and logs the event. **There is no automatic rollback.**
- With nothing configured, the deploy report says `post-deploy: not configured`, and this is not
  an error.
- An optional `post-deploy-check` pack hook gets the same verdict.
- Tests: `tests/production-deploy.sh`.

### LVI-077 Plan template: `## Security`

- The section sits after Design Decisions and has these sub-heads:
  - **Assets**
  - **Entry points** (each with who may call it)
  - **Trust boundaries**
  - **Abuse cases** (each: attacker, action, expected refusal)
  - **Security events logged**

  `Not applicable: <reason>` is allowed when nothing below fires.
- **Required** with every sub-head filled when lv-lane's detection fires on the plan text: auth or
  route policy, secrets, a new endpoint or form, user input stored or echoed, or persistent user
  data. A new `lv-plan-lint.sh` enforces this, and the spec review gate runs it.
- Each abuse case must have a Tests row tagged `[security]` that is automated. `#### Manual` is
  allowed only with `(external)`.
- When detection fires, the spec reviewer for that plan runs on `orchestrator.models.securityReview`.
- **Pre-launch:** spec-approval may self-answer such a plan only when the review's Security verdict
  is Approved. Otherwise the plan returns to draft. **No human gate is added.**
- The rule applies to plans drafted or amended at or after the shipping version. Older plans are
  not retroactive.

### LVI-078 Security test catalogue

- A library catalogue at `catalogue/security/web.md`, installed with the skills. Each entry has an
  id, an applies-when, criterion text, and a headless or HTTP check template:

  | Id | Check |
  |-|-|
  | SEC-RATE | The N+1th sign-in, code, magic-link or reset attempt is refused (429 or lockout) |
  | SEC-ENUM | Register, reset and sign-in answer alike for existing and unknown accounts |
  | SEC-REDIRECT | An external, `//`, `\` or control-character return URL is refused |
  | SEC-CSRF | A state-changing POST without its token is refused |
  | SEC-HOST | A forged `Host` or `X-Forwarded-Host` never appears in emailed or rendered links |
  | SEC-XACCT | Account A cannot read B's resource (403/404), using LVI-063 fresh accounts |
  | SEC-ROLE | A lower role cannot reach admin routes (403) |
  | SEC-HEADERS | HSTS on https, a CSP present, session cookies `Secure; HttpOnly; SameSite` |
  | SEC-PASSWORD | The password policy meets `security.minPasswordLength` (default 12) |

- **lv-spec:** when Entry points (LVI-077) match an applies-when, it adds the entry as a
  `[security]` criterion with a `[start: …]` token (LVI-065).
- **New runner:** `lv-headless-http.sh`, curl-based, for status and header checks with custom
  headers. Saved scripts follow LVI-061.
- **Baseline:** `security.baseline: [SEC-HEADERS, SEC-REDIRECT, …]` in levain.yml runs on the
  release tip through `lv-regress.sh` (LVI-066). It reports, like LVI-066.
- Built after LVI-061, 063, 065, 066 and 077.

### LVI-079 Daily scan on `main`

- The daemon runs `lv-security-scan.sh --tree` on `main` once a day, at `security.scanHour`
  (default 06).
- A new high or critical finding files `security: <package> <advisory>` with severity High and
  `--source agent:security-scan`, if:
  - it is not on the allowlist, and
  - no open bug names the same advisory id.
- Projects without the daemon: lv-tray shows the age of the last scan.

### LVI-080 Periodic whole-product security review

- New daemon role `security-audit`, on `orchestrator.models.securityAudit` (default `opus`).
- **Triggers:**
  - every `security.auditEveryDays` (default 30);
  - once in the 14 days before `live_from`, if no audit since;
  - by hand with `lv-orchestrate.sh --security-audit`.
- **Scope:**
  - the source;
  - the route inventory (LVI-073);
  - the catalogue (LVI-078);
  - headless and HTTP checks against a local or stage build.
- **Production:** only passive GETs, such as headers and health.
- **What it may write:**
  - bugs through `lv-bug-new.sh --source agent:security-review`, after grepping `bugs/` for an
    existing match;
  - one report, `plans/security-audits/YYYY-MM-DD.md`, committed through lv-commit.sh.

  It makes no source edits.
- **Budget:** one run per project per window, under the existing spawn budget.

## Measure

`lv-quality.sh` (LVI-075) shows the security escape rate before and after batches A, B and E. The
2026-12-15 whole-product review is the baseline LVI-080 repeats. The target is that its next run
files only what the per-plan path could not have seen.

## Considered and set aside

- **A human gate on security plans before launch.** Contradicts the pre-launch policy. The
  normal lane plus a stronger reviewer plus script checks covers the risk without a stop.
- **Automatic rollback on a red post-deploy check.** A rollback chosen by a script can lose data
  after a migration. The gate puts the Rollback sections in front of a human instead.
- **Installing scanners from install.sh.** System tools belong to the operator. The receipt and
  lv-tray name what is missing.
