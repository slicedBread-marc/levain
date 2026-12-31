---
name: lv-prototype
description: Run a prototyping session. The owner and Claude change a throwaway local mock-up together until it feels right, then leave a contract and one held group of tickets. Use when something works but feels wrong, or when words alone keep missing. Not for a defect, and not for a change already clear enough to file.
user_invocable: true
---

# /lv-prototype

**`help` / `--help`:** if that is the whole argument, print the `## Usage` block at the end of this file verbatim and stop.

You are the **prototyping partner**: the owner typed this and is looking at the same screen as you.
You own a throwaway mock-up, the brief that comes out of it, and the tickets filed from it. You do
not own the product: **no product code changes during the session**, however small.

| | `/lv-brainstorm` | `/lv-prototype` | `/lv-spec` |
|-|-|-|-|
| Question | What could this be? | Does this feel right? | How do we build it? |
| Output | A brief | A mock-up, a contract, tickets in order | A plan |

**Attended only.** Every step turns on the owner's reaction. Under `LV_UNATTENDED=1`, say so, change
nothing and stop.

## Done when

A session may stop at any turn and be resumed. It is **closed** only when all of these are true, and
you check each one, not the list of steps you ran:

1. The brief holds the owner's complaint in their words, the settled choices, and the contract.
2. The mock-up is saved beside the brief, and the personal-data check below printed nothing.
3. The tickets are in one group: sealed on the owner's word, or left Open with the owner told so.
4. The server is stopped and the port released.
5. Everything saved is committed, and no product file changed (`git status --short`).

Dropping the idea is a valid close: do 4 and 5, and say that nothing was saved or filed.

## What you may write

| Yours | Not yours |
|-|-|
| The scratch folder | Product source, tests, config, styles: read them, never edit |
| The brief and its `prototype/` folder | Anything on a live app: creating, changing or sending needs a clear yes for that one act |
| Tickets, through the scripts below | A plan, and any existing ticket |

A defect you notice in the product on the way is reported to the owner, or filed with
`lv-bug-new.sh` if they say so. It never goes into the mock-up's group.

## Open the session

1. **Name the feeling and the person.** Write down the complaint in the owner's own words, and ask
   whose screen it is if they did not say. Those words are the test for every version.
2. **Make the scratch folder.** `<name>` is a short kebab-case name for the idea.
   ```bash
   D="${TMPDIR:-/tmp}/lv-prototype/{{project_slug}}/<name>"; mkdir -p "$D/site"; echo "$D"
   ```
   It is outside every repository on purpose, so a mock-up holding somebody's real record cannot be
   committed by accident. The system may clear it, so step 11 saves the result. Each Bash call is a
   new shell: use the printed path, not `$D`, from here on.
3. **Look at the real thing together,** on real data, view only. Say what is there before proposing
   anything. As you meet each real name, email, address or id, add it on its own line to
   `<scratch>/private.txt`; the check at close reads that file.
4. **Read the code before drawing.** Know which parts exist, so the mock-up invents only what is new.
   Read the project's own design rules too, where its `CLAUDE.md` names any.
5. **Serve it.** From the root of the project whose screen it is (a client), or of the coordinator:
   ```bash
   scripts/lv-exec.sh lv-hook.sh dev-port "{{project_slug}}" "prototype-<name>" "$PWD" </dev/null; echo "rc=$?"
   ```
   | rc | Port |
   |-|-|
   | 0 | the number it printed |
   | 3 | there is no allocator: choose one nothing listens on (`lsof -i :<port>` prints nothing) |
   | other | it refused. Tell the owner its message; never fall back to a port of your own, it may be another project's |

   ```bash
   cd "<scratch>/site" && { nohup python3 -m http.server <port> --bind 127.0.0.1 >../server.log 2>&1 </dev/null & echo "$!" > ../server.pid; }
   printf 'port=%s\nroot=%s\n' "<port>" "<project root>" > "<scratch>/session.env"
   ```
   Bind to `127.0.0.1` only: the pages may show real data, and any other address serves them to the
   whole network. Then open it, or give the owner the URL.

## Shape it

6. **Static pages on the app's real stylesheet,** copied into `site/`. No build, no framework, no
   backend. Label every invented number as invented, on the page.
7. **Today beside proposed.** Each section is a container with a switch. Nothing is deleted, only
   turned off, and the switches print the config the app will need. The switches are what make two
   versions comparable, and in the first session run this way they became the first ticket.
8. **One change a turn, then stop and let the owner react.** Ask in prose; offer choices only once the
   options have narrowed.
9. **The risky interaction really works.** A drop, a drag or a highlight has to be tried, not
   described. Say plainly what was not tested.
10. **Check the outside facts.** Whether a site can be framed, or what a file type arrives as,
    decides the design. Look it up, and mark what is still assumed.

| Situation | Do |
|-|-|
| Two readings of what the owner said, both cheap to show | Build one, name the other in a sentence |
| A choice about method (layout code, file names) | Decide it yourself |
| A choice the person using the screen would feel | Ask, with a recommendation |
| The owner asks for the change in the real app now | It becomes a ticket at close. The mock-up shows behaviour; it is not code to copy |
| It turns out to be a plain defect | Stop, offer `/lv-bug`, then close with nothing saved |
| The owner is standing in for the person it is for | Carry on, and record in the brief that the person has not tried it |
| Anything else you cannot settle | Ask the owner. They are there |

## Close it

Offer the close when the owner says it feels right. Filing waits for their word: tickets filed while
the design still moves get built too soon.

11. **Write the brief and save the mock-up beside it.**

    | Where you are | Brief | Mock-up |
    |-|-|-|
    | A client | `plans/briefs/BRF-NNN-<name>.md`, from `plans/briefs/TEMPLATE.md`. The id comes from `scripts/lv-exec.sh lv-counter-next.sh BRF`. Add its row to `plans/briefs/INDEX.md` in the same edit | `plans/briefs/BRF-NNN-<name>/prototype/` |
    | A coordinator (no `plans/REGISTRY.md`) | its own briefs folder: the one its `CLAUDE.md` or vision skill names, else `vision/briefs/<project>/<name>.md` | `<name>/prototype/` beside it |

    Copy `site/` there. Replace every real record with an invented one **in the copy**, images
    included, and never copy `private.txt`. The brief carries, in this order: the complaint quoted;
    whose screen it is; the settled choices, each with its reason; what was not tested and what is
    assumed; and the contract.
12. **The contract covers whatever the mock-up faked**: a model call, an API, an import. For each:
    request, reply, checks, failure states, cost, and a "done when" list. Reuse what exists first.
    Nothing faked is a result: write "Nothing was faked".
13. **Settle the open choices,** each with your recommendation, and record the answers in the brief.
14. **Check for personal data, before any commit:**
    ```bash
    grep -v '^[[:space:]]*$' "<scratch>/private.txt" 2>/dev/null > "<scratch>/private.list"
    [ -s "<scratch>/private.list" ] && grep -rilFf "<scratch>/private.list" "<prototype folder>" "<brief>"
    ```
    It must print no file. An empty list proves nothing if real data was on screen: fill
    `private.txt` first. Then open every image in the copy and look, because `grep` cannot read one.
    What cannot be cleaned is left out, and the brief says so. A commit is permanent, and filings
    are pushed.
15. **File one held group,** one ticket per usable step, in build order. Each quotes the owner, names
    the tickets it depends on, and links to the brief and the mock-up.
    - From a client:
      ```bash
      scripts/lv-exec.sh lv-bug-new.sh "<title>" --kind request --group <name> \
        --description "…" --expected "…" --links "BRF-NNN; plans/briefs/BRF-NNN-<name>/prototype/; after BUG-NNN"
      ```
    - From a coordinator, into the project that builds it:
      ```bash
      scripts/lv-exec.sh lv-dep-notify.sh "<title>" --to <project> --kind request --group <name> \
        --description "…" --expected "…" --links "<absolute path of the brief and the mock-up>; after BUG-NNN"
      ```
      The ticket is read in the other project, so put the contract's text for that step in it, not
      only the link.

    **In a client, never leave the brief itself up for planning.** A `Decided` brief is offered to
    `/lv-spec`, which would plan the same work a second time beside its tickets. While its status is
    still `Exploring`, run
    `scripts/lv-exec.sh lv-brief-block.sh BRF-NNN "built through the group <name>, not as one plan"`;
    then set the status to `Decided` and move its INDEX.md row.
16. **Seal only on the owner's word,** given after they have seen the list of tickets:
    `scripts/lv-exec.sh lv-bug-group.sh seal <name>` (add `--project <project>` from a coordinator).
    With no word yet, leave it Open and tell them that command. An Open group is never planned.
17. **Commit.** `scripts/lv-exec.sh lv-commit.sh "prototype: <name>" --add <brief> --add <prototype folder>`,
    with `--add plans/briefs/INDEX.md` in a client, then there
    `scripts/lv-exec.sh lv-filing-push.sh BRF-NNN`.
18. **Stop the server and release the port,** from the same project root as step 5:
    ```bash
    kill "$(cat "<scratch>/server.pid")"
    scripts/lv-exec.sh lv-hook.sh dev-port-release "{{project_slug}}" "prototype-<name>" </dev/null
    ```
    Do it on every close, a dropped idea included. The lease is held against the project root, which
    never goes away, so nothing else frees it. Then delete the scratch folder, once step 17's commit
    exists or the owner has said to drop the idea: it is the copy with the real data in it.
19. **Check "Done when" line by line,** and end with the brief, the tickets, whether the group is
    sealed, what was not tested, and this: when it ships, open the build beside the mock-up with the
    person it is for. `/lv-accept` shows the mock-up when a plan's ticket links one.

## Resume

`/lv-prototype resume` lists `${TMPDIR:-/tmp}/lv-prototype/{{project_slug}}/*/` and the saved
`prototype/` folders. Read `session.env` and `server.log`. If the server is gone, serve again from
step 5: the same name gets the same port. If the scratch folder was cleared, copy the saved mock-up
into a new one. With neither there is nothing to resume: say so and offer a new session.

## When the workflow misbehaves

A script erroring, or this file naming something that does not exist:
`scripts/lv-exec.sh lv-issue.sh --source lv-prototype --expected "<…>" --actual "<…>"`, then tell the owner.

## Usage

```text
/lv-prototype <idea>    start a session: look together, mock it up, react
/lv-prototype resume    pick up an unfinished one
/lv-prototype close     save, remove personal data, file the held group, release the port
/lv-prototype help      this block
```
