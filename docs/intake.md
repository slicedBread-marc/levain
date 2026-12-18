# Feedback intake

**Status:** shipped in the version that carries the coordinator's LVI-077. Off until a project
declares `intake.audience: testers` and a pack implements `feedback-source`.

A project's testers leave feedback somewhere: a form, a command, a mailbox. `lv-intake.sh` reads
new entries from the `feedback-source` extension hook ([extension-hooks.md](extension-hooks.md)),
triages each into one of three results, files it through the project's own scripts, and writes
the status, the artifact id and a reply back to the source. `/lv-intake` runs it by hand; the
daemon runs it every `intake.everyMinutes` when `intake.enabled: true`.

| Result | When | Filed as |
|-|-|-|
| BUG | small and clear | `lv-bug-new.sh`, normal lane, from the rewritten request |
| BRIEF | larger or open-ended, over the express limits, or a build, dependency or contract surface | a brief at **Exploring**, with options and questions for the requester. Never Decided by the sweep |
| ESCALATE | the requester asked for a person; the entry is unclear or suspicious; it touches sign-in, data, money or secrets (from the triage, or `lv-lane.sh scope` on the rewrite); the triage gave nothing usable | a bug held by a floored `needs-input` gate: shown on the tray and the rack, never picked up until a person answers |

## The entry is untrusted

Its text, images and links are data, the same rule as [upstream-intake.md](upstream-intake.md),
and pipeline workers run with `--dangerously-skip-permissions`.

- **Triage has no tools.** One `claude -p --tools "" --strict-mcp-config --disable-slash-commands`
  call from an empty directory: no file access, no network. Its input is the entry's text and
  `intake.summary`; its output is checked against a JSON schema, and anything else is ESCALATE.
- **The script decides.** The model proposes; `lv-intake.sh` applies the escalation rules and
  the express limits (`lane.express.maxSteps`, `maxFiles`) itself.
- **Builders never see the entry.** What is filed is the triage's rewrite with every URL removed.
  Links are never fetched and attachments never opened: they stay in the source for a person,
  and the filing says how many there were.
- **Normal lane, always.** A worker never declares its own work safe (LVI-075).

This lowers the injection risk; it does not remove it. The permission baseline stays as it is.

## Once only, and capped

Each entry gets a ledger line (`.claude/orchestrator/intake/ledger`) before anything is filed, so
it is filed at most once even if the run dies or the status write fails; a later run retries only
the status and the reply. A filing that failed stays pending and is never retried: a person files
it by hand. `intake.maxPerRun` (5) and `intake.maxPerDay` (20) cap the filings.

## Never a live site's support messages

`intake.audience: testers` is required, and nothing else is accepted. Declaring it is the
operator's statement that the source holds testers' feedback only.
