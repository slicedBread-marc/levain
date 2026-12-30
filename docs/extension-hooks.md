# Extension hooks

The library is general. Your secrets tool, your hosting provider, your activity log and the list
of projects you deploy to are yours, and the library never names them. Wherever it needs one, it
calls a **hook** named for the job, not the tool (LVI-013):

```bash
scripts/lv-exec.sh lv-hook.sh <hook> [args]
scripts/lv-exec.sh lv-hook.sh --list            # every hook, its kind, who answers it
scripts/lv-exec.sh lv-hook.sh --which <hook>    # every layer, in lookup order
```

## Where a hook is found

`lv-hook.sh` resolves each call at run time, in this order:

1. **Project-local:** `.lv-local/hooks/<hook>` in the project. For one machine and one project;
   add `.lv-local/` to the project's `.gitignore`.
2. **Packs:** `<pack>/hooks/<hook>`, for each pack in the project's `levain.yml`
   `packs:` list, then each in `$LV_PACKS` (colon-separated). When `LV_PACKS` is unset, each
   line of `~/.config/levain/packs` is read instead (a `~/` path and `#` comments are fine).
3. **Default:** `hooks.default/<hook>` in the library. It is a neutral implementation or a
   no-op, and its header declares the hook's kind.

A **pack** is a directory, usually its own private repo, holding `hooks/<name>` executables. It
is read where it is and never copied into a client, so a deploy cannot overwrite it and a library
contributor never sees it.

## Kinds

| Kind | Behaviour |
|-|-|
| `decide` | The first layer that has the hook runs, with the args and stdin. Its stdout and exit code are the hook's |
| `observe` | Every layer runs, default last, with the args. A failure is reported on stderr and never reaches the caller |
| `add-deny` | Every layer runs, and the output is the union. A pack can add rules to the permission baseline and never remove the library's. **Fails closed:** a listed pack that has gone, or a layer that fails or is not executable, exits 3 and the caller refuses |

## The hooks

| Hook | Kind | Called by | Contract | Default |
|-|-|-|-|-|
| `secrets-deny-patterns` | add-deny | `lv-guard-baseline.sh`, `settings-merge.py` | stdout: `path<TAB><path>` for a secret file or directory, or `command<TAB><rule-id><TAB><regex><TAB><why>` for a command a worker must not run | `lv-secrets.sh`'s archive, and its `value` command |
| `provider-deny` | add-deny | `lv-guard-baseline.sh` | same format; your host's secret-setting, shell and destroy commands, usually under ids `provider-secrets`, `provider-shell`, `provider-destroy` | nothing (GitHub's rules are built in) |
| `secrets-deploy` | decide | you, a skill, a deploy step | `<id> <location> [...]`: set archived secrets on a deployed app. Nothing secret may reach stdout, stderr or argv | the library's own `lv-secrets.sh deploy` ([secrets.md](secrets.md)) |
| `secrets-provider` | decide | `lv-secrets.sh` | `check <location>...`, `digest <location>`, `set [--stage] <target>` with `NAME=VALUE` lines on stdin, `unset [--stage] <target> <NAME>...`: how secrets reach your host ([secrets.md](secrets.md#a-provider-adapter)). Never print a value or put one in argv | refuses (exit 3): no provider |
| `activity-log` | observe | you, a skill | `"<what changed and why>" [--ref <commit/plan/file>]` | keeps no log |
| `project-registry` | decide | `deploy-all.sh`, `sweep-issues.sh`, `check-profiles.sh`, `lv-rack.sh` | stdout: one absolute project path per line | `$LV_DEPLOYMENTS`, else `deployments.txt` in the library root, else a coordinator's `coordinates:` |
| `publish-denylist` | add-deny | `check-denylist.sh` | stdout: one Perl regex per line, a name that must never reach a public copy of a repository (a client, a private project, a personal path). The list lives only in a pack | nothing |
| `project-ranking` | decide | `lv-order.sh`, `lv-rack.sh` (`o`) | stdout: one project directory name per line, most important first; `last<TAB><name>` puts one after every project the ranking does not mention. Exit 3 for none | exit 3: the order starts as the registry's, on the first pick |
| `overseer-vision` | decide | `/lv-vision` | stdout: the absolute path of a `SKILL.md` meeting [vision-spec.md](vision-spec.md) | `.claude/skills/vision/SKILL.md` in the project, else exit 3 |
| `dev-port` | decide | `lv-plan-port.sh` (and so every step that sets `FEATURE_PORT`) | `<project_slug> <plan-folder> <worktree-path>` → stdout: one port. Must be idempotent per project and plan. Exit 3 means no allocator; any other non-zero exit is a refusal, and `lv-plan-port.sh` fails rather than fall back | exit 3: `8100 + N` |
| `dev-port-release` | observe | `lv-registry-update.sh` at a terminal state, `lv-bug-close.sh` | `<project_slug> <plan-folder>`: the plan or bug is finished, so free the port `dev-port` gave it. Needed by any allocator whose leases outlive their worktree, as a lease taken from the develop root does | nothing to release |
| `post-deploy-check` | observe | `lv-post-deploy.sh` after /lv-deploy pushes `main` | `<verdict> <sha> <project_slug>`, the `POSTDEPLOY_*` receipt on stdin: `green`, `red` or `not-configured` (a client's LVI-076) | nothing |
| `library-publish` | decide | `deploy-all.sh` after a green deploy (unless `LV_DEPLOY_NO_PUBLISH=1`), `lv-library-sweep.sh` after a sweep deploys, the rack's `U` after a deploy | `<library-dir>`: publish the library somewhere public (a scrubbed copy, a mirror). Exit 0 published, 3 no publisher; any other exit is reported and never undoes the deploy | exit 3: publishes nothing |
| `hosts` | decide | `lv-rack.sh` (`h`, `--hosts`) | `list` → `<id><TAB><state><TAB><summary>` (state `up`, `locked`, `down` or `warn`); `detail <id>` → short lines; `actions <id>` → `<key><TAB><label><TAB><run\|confirm>`; `run <id> <key>` runs it in the rack's own terminal, so it may prompt | exit 3: no hosts |
| `task-sink` | observe | `lv-task.sh` after every write | `<TSK-ID> <json-file>`: a Task changed; the file holds it as JSON, schema 1 ([tasks.md](tasks.md)), and is removed after the call | shows Tasks nowhere |
| `task-results` | decide | `lv-task.sh pull` (the rack, every 5 minutes) | `list` → one result per line, tab-separated: `<ref> <TSK-ID> <n> pass\|fail <evidence-url> <issue-url> <brief-url>`; `consume <ref>...` marks them applied. Ids and urls only, never a note | exit 3: no source |
| `staging-deploy` | decide | `lv-staging-deploy.sh` (`/lv-release` step 8a) on a project that declares `projectProfile.staging` | `<target> <worktree>`: deploy the pushed `release` to staging, its own deploy with its own data and secrets (the coordinator's LVI-076). Exit 0 deployed | exit 64: nothing deploys it |
| `feedback-source` | decide | `lv-intake.sh` | `list` → new entry ids; `fetch <id>` → the entry as JSON (`text`, `requester`, `attachments`, `links`, `asks_for_person`); `status <id> filed\|escalated <artifact>`; `reply <id>` with the text on stdin. Testers' feedback only, never a live site's support messages ([intake.md](intake.md), the coordinator's LVI-077) | exit 3: no source |

The format of every add-deny rule is in `hooks.default/secrets-deny-patterns`. The permission
baseline is described in [autonomy.md](autonomy.md#permission-baseline-what-an-unattended-worker-may-never-do). A rule-id from a
pack is lifted the same way as a built-in one, under `permissionBaseline` in the project's
config.

`LV_DEPLOYMENTS` still names a client list file directly, and wins over any registry hook. It
is the test suite's seam, so a test never walks your real projects.

## Writing a pack

```
my-pack/
  hooks/
    secrets-deny-patterns   # executable; prints path/command lines
    provider-deny
    project-registry
  README.md
```

List it in `~/.config/levain/packs`, then check it with `lv-hook.sh --list`. Redeploy after
changing `secrets-deny-patterns`, because the `Read` deny rules for every session are written at
install time. The worker guard reads the hooks on every call, so its rules take effect at once.

Never put a secret value in a pack. A hook calls your secrets tool by key id or purpose.
