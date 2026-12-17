# lv-test reference — incidents

The stories behind rules the core skill ([../SKILL.md](../SKILL.md)) states as short tags. Read when a rule's reason matters to the case in hand.

## The `browser` argument (retired)

`/lv-test <ID> browser` (or `--browser`) used to drive criteria through the Claude in Chrome extension. It never worked reliably and is gone (LVI-001): headless Playwright ([step 3c](../SKILL.md#testing)) is the only automated browser. If you are given the argument, say once "`browser` mode was retired — step 3c drives criteria with headless Playwright" and run as normal. What Playwright genuinely cannot be — real third-party OAuth, a physical device, an installed browser extension, the user's own logged-in profile — goes to the human through `accept:manual` (`/lv-accept`), with its `needs:` reason.

## The working directory resets

**CWD note:** Every command in this section must run from inside the feature
worktree — but **do not assume you are still there.** The working directory has
been observed resetting to the main worktree between two consecutive Bash calls
with no `cd` issued in between, twice in one session; one occurrence built
develop's copy of the solution instead of the branch's and reported "Build
succeeded" for code that was not there (WFI-105). A false pass is the worst
possible failure of this role.

So **anchor every call**: begin each Bash command with an absolute
`cd /abs/path/to/feature-branches/<plan-name> &&`. It is one clause, it is
idempotent, and it is the only thing standing between a re-anchored session and
a green build of the wrong tree.

**A compaction is a re-entry.** This skill used to say the working directory "persists", and it does — right up until the conversation is summarised, which resets it to the develop root with nothing in the transcript saying so. client-a's WFI-098: after a mid-session compaction a relative read of a file that exists only on the feature branch returned "No such file or directory" and a grep for the feature came back empty — the WFI-094 shape again, one step from being written up as a broken feature. The post-compaction `WORKFLOW STATE` block restates the worktree path absolute for exactly this reason; re-run the assertion above the moment you see one.

**Why this is an assertion and not a reminder.** A verification command run from the develop root reads develop's tree, where the branch's work has not merged, and it fails *correctly* — which is indistinguishable from the feature being broken. client-a's WFI-094 wrote up exactly that as a behavior finding claiming a fix "was not implemented", and bounced a fully-built, verify-clean plan back through spec. Two shapes to watch, both from the same root cause:

- **Relative paths.** `grep X src/…` from the develop root greps develop. Any path a criterion names is relative to the worktree.
- **The container** (when the project has a compose file). `docker compose -f docker/docker-compose.yml up --build` resolves `build.context: ..` against the compose file, so from the develop root it builds *develop's* source — while `lv-plan-port.sh` hands out the same port either way. The URL looks right and the build is wrong, with nothing in the output to tell them apart. Always bring the container up with `lv-docker-up.sh` from the worktree, and if a criterion fails on served content, confirm the served build matches the branch tip (`git rev-parse HEAD`, then curl the page and compare against the worktree's own file) **before** writing a behavior finding.
