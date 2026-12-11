# Contributors and Tasks

Levain keeps a piece of work on track: a bug, a plan, a release. A **Task** keeps a *person's*
work on track. It is one assignment to one contributor: a title, a link, a few lines of
direction, and the pipeline items it wraps, which may sit in several projects.

```bash
scripts/lv-exec.sh lv-task.sh new --assignee c1 --title "Check the audio fixes" \
  --link https://… --direction-file - \
  --item "client-f PLN-212 /listen — audio resumes after the lock screen" \
  --item "client-f BUG-171"
scripts/lv-exec.sh lv-task.sh list
scripts/lv-exec.sh lv-task.sh show TSK-004 --json
```

`/lv-task "<one line>"` proposes one for you to accept.

## What Levain holds, and what it does not

Levain holds the **idea**: who may be given work, what a Task wraps, and when it closes. It
holds **no personal records**: no names, emails, hours, punches or notes about a person. A
contributor is an opaque id in `levain.yml`:

```yaml
contributors:
  c1:
    roles: tester
    projects: client-f client-c
```

Whatever shows Tasks to the person (a portal) maps the id to them, and keeps the person's own
records. The library never reads those records.

## Where a Task lives

A Task lives in `tasks/TSK-NNN.md` in the project that writes it, committed there. A Task that
spans projects is written by the **coordinator**, which already sits above them. A client can hold
Tasks that wrap only its own items.

**The contributor never needs access to that repo, and nothing is migrated.** The file is the
record of the assignment, as a REGISTRY row is the record of a plan. The `task-sink` hook hands a
copy of each change to the portal. The contributor, and the contributor's own agent, read it there.

## Items, and when each is done

| Kind | Written as | Done when | How |
|-|-|-|-|
| `checklist` | `<project> <PLN-ID> <whole item text>` | **ticked** | `pass`, which ticks it through that project's own `lv-checklist.sh`, so the commit is the project's |
| `bug` | `<project> <BUG-ID>` | **done**: the bug is closed | read by `close-check`, never set from here |
| `plan` | `<project> <PLN-ID>` | **done**: the plan is complete | the same |

A checklist item is named by its **whole text**, never its position. A later amendment can add or
reorder items, and a position would then tick the wrong one. A text that matches two items is
refused.

**A fail is handed back.** `handback <TSK> <n> --issue <url> [--brief <url>]` records the
contributor's fail, optionally with a brief that specs a fix. Both go to the operator's triage, and
contributor-sourced work always stops at the spec-approval gate. Once triage has filed it,
`handback <TSK> <n> --id <ID>` closes the item as **handed-back**. The item does not wait for the
fix to ship: re-checking it is a new item on a later Task.

**A Task closes** when every item is ticked, done or handed back. `close-check` does this, and the
rack runs it. `withdraw` ends a Task by hand.

## Live projects

An item from a project past pre-launch is refused until that project declares a staging
environment (LVI-076). There, a contributor tests staging, and a pass ticks the staging checklist.
**A contributor's pass never authorizes a production push.**

## Results come home: pulled, not pushed

The portal runs somewhere else, and the operator's machine opens no route in. So results are
**pulled**: the rack's background refresh runs `lv-task.sh pull` and `close-check` every five
minutes (`LV_TASKS_EVERY`).

- `pull` asks the `task-results` hook for results the portal has not yet handed over. It applies
  each one, a pass ticking and a fail waiting on triage, then `consume`s it at the source.
  Applying a result twice changes nothing, so a failed `consume` is harmless.
- **Only ids and urls cross.** The contributor's note stays in the portal, and every field is
  checked against a strict pattern before it is used. A line that does not match is skipped. That
  text is untrusted, and a script on the operator's machine never interprets it.
- Fails also arrive in the operator's triage queue, from the inbox the contributor files into.
  Triage is the only step that files work.

Passes therefore land while the rack runs. Without a rack, run `lv-task.sh pull` by hand.

## The contract: JSON, schema 1

`list --json`, `show --json` and the `task-sink` file all carry this shape. A portal depends on it,
not on the Markdown file.

```json
{
  "schema": 1,
  "id": "TSK-004",
  "assignee": "c1",
  "state": "open",
  "created": "2026-12-11",
  "closed": null,
  "title": "Check the audio fixes",
  "link": "https://…",
  "direction": "A few lines.\nMore than one.",
  "items": [
    {"n": 1, "project": "client-f", "kind": "checklist", "id": "PLN-212", "status": "ticked", "text": "/listen — …"},
    {"n": 2, "project": "client-f", "kind": "bug", "id": "BUG-171", "status": "open", "text": null}
  ]
}
```

- `state` is `open`, `closed` or `withdrawn`.
- An item's `status` is `open`, `failed` (waiting on triage), `ticked`, `done` or `handed-back`.
- A change to this shape that a consumer must react to raises `schema`.

## Who may write

The operator, an operator's session, and the rack. A pipeline worker (`LV_UNATTENDED=1`) is refused
every write: assigning a person work is the operator's act.

## Hooks

| Hook | Kind | Contract |
|-|-|-|
| `task-sink` | observe | `<TSK-ID> <json-file>` after every write; the file is removed after the call |
| `task-results` | decide | `list` → `<ref> <TSK-ID> <n> pass\|fail <evidence-url> <issue-url> <brief-url>` per line, tab-separated; `consume <ref>...` |

Both are no-ops by default: Tasks stay in the repo, and no results arrive. See
[extension-hooks.md](extension-hooks.md).
