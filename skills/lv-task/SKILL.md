---
name: lv-task
description: Write a Task for a contributor from a one-line ask — propose the items it wraps (post-ship checklist items, bugs, plans) from the projects that contributor works on, the operator edits and accepts, then lv-task.sh writes it. Also lists, shows and closes Tasks. Use when the operator says "give <contributor> …", "task it out", or asks what a contributor is working on.
---

# /lv-task

**`help` / `--help`:** if that is the whole argument, print the `## Usage` block at the end of this file verbatim and stop.

A Task is one assignment to one contributor: a title, a link, a few lines of direction, and the
pipeline items it wraps, which may sit in several projects ([`docs/tasks.md`](../../docs/tasks.md)).
The operator decides what a person is given. **You propose, the operator accepts, and only then do
you write.**

## A one-line ask: propose, then write

1. **Who:** run `scripts/lv-exec.sh lv-task.sh contributors`. The output has one line per contributor:
   `<id> TAB <roles> TAB <projects>`. Match the ask to one id. If the ask names nobody and there is
   one contributor, use that one. If there are several, ask which. Never write a person's name or
   email into a Task: use the id.
2. **What is open in their projects:** for each project on their line, read what a contributor
   could take, without changing anything:
   - unticked post-ship checklist items: `scripts/lv-exec.sh lv-end-state.sh` in that project, or
     `lv-checklist.sh list --open`;
   - bugs and plans that the ask names.
   A coordinator reaches a project's scripts through that project's path in `coordinates:`.
3. **Propose.** Show the Task as it would be written:
   - the title;
   - the link (a brief, a page or a preview);
   - the direction, in two to five lines;
   - the items, one per line, as `<project> <ID> [whole checklist text]`.

   Keep it to what one sitting can finish. **With more than one contributor**, suggest splitting the
   ask into one Task per person, by role and project. Skip anything from a project past
   pre-launch: `lv-task.sh` refuses it until that project declares staging.
4. **Wait for the operator** to accept or edit it. A pre-launch question gate does not apply here:
   this is assigning a person work, so never answer it yourself.
5. **Write it:**
   ```bash
   printf '%s\n' "<direction>" | scripts/lv-exec.sh lv-task.sh new --assignee <id> \
     --title "<title>" --link "<url>" --direction-file - \
     --item "<project> <ID> <whole checklist text>" --item "<project> <ID>"
   ```
   It prints the id and commits `tasks/<id>.md`. The `task-sink` hook hands it to the portal.
6. **Log it** through the `activity-log` hook with the id.

## Other asks

| Ask | Run |
|-|-|
| what is open, or for one person | `lv-task.sh list [--assignee <id>] [--state all]` |
| one Task | `lv-task.sh show <TSK-ID>` |
| triage filed a contributor's fail | `lv-task.sh handback <TSK-ID> <n> --id <filed ID>` |
| add a filing their work produced | `lv-task.sh attach <TSK-ID> --item "<project> <ID>"` |
| results now, not at the rack's next refresh | `lv-task.sh pull`, then `lv-task.sh close-check` |
| end one | `lv-task.sh withdraw <TSK-ID> --note "<why>"` |

A contributor's **pass** arrives through `pull`, or by hand as
`lv-task.sh pass <TSK-ID> <n> --evidence <url>`. A **fail** is never filed from here: it goes to the
operator's triage with the contributor's issue, and any brief.

## Usage

```text
/lv-task "<one-line ask>"   propose a Task, write it once accepted
/lv-task list               open Tasks
/lv-task help               this block
```
