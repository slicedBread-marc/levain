# Secrets: keys an agent can work with and never see

`lv-secrets.sh` creates keys, archives them, records where each one is deployed, and sets them
there. Claude can run all of that. It cannot read a value.

```bash
scripts/lv-exec.sh lv-secrets.sh new shop-mailer-api-key --expires 2027-06-01
scripts/lv-exec.sh lv-secrets.sh deploy 3f9c0a1b2c3d4e5f shop:MAILER_KEY
scripts/lv-exec.sh lv-secrets.sh verify --deployed
scripts/lv-exec.sh lv-secrets.sh --help      # every command
```

## The rules

1. **`value` is the only command that prints a secret**, and it refuses in an agent's session
   (`CLAUDECODE`, or `LV_UNATTENDED=1`). Run it in your own terminal.
2. **A value never reaches argv, stdout or stderr.** It goes to the provider adapter on stdin, and
   anything the adapter prints has the value redacted.
3. **The key files are denied to every agent.** The default `secrets-deny-patterns` hook names the
   archive's `keys/`, so the next install denies `Read` on it in every session, and the worker
   guard refuses it too.
4. **Nothing is overwritten or deleted.** Rotating a key (`new --rotate`) adds one and marks the old
   one superseded.

To bring in a key someone gave you, save it to a file **yourself** and run `import <purpose> <file>`.
It moves the file into the archive. Don't paste a key into a session.

## The archive is yours

It lives at `~/.config/levain/secrets` on this machine, or wherever `LV_SECRETS_DIR` points. Levain
never publishes it, copies it or shares it, so **backing it up is up to you**. Inside a git work tree
the tool refuses to run unless the archive is ignored.

| | |
|-|-|
| `keys/<id>.key` | the value, mode 0400. `<id>` is the first 16 hex characters of the file's SHA-256 |
| `REGISTRY.tsv` | id, created, purpose, status, expires, file, supersedes, used_by, digest, note, adopted. No values |

## A provider adapter

A **location** is `<target>:<SECRET_NAME>`. Levain names no hosting provider, so what a target is,
and how a secret gets there, comes from the `secrets-provider` hook in your pack
([extension-hooks.md](extension-hooks.md)). Until a pack answers it, the archive works and `deploy`
refuses.

| Call | Contract |
|-|-|
| `check <location>...` | Can these be set? Exit non-zero, with the reason on stderr. Changes nothing |
| `digest <location>` | One line: `unset`, `set`, `opaque <digest>` or `sha256 <16 hex>`. Exit non-zero if the provider cannot be asked |
| `set [--stage] <target>` | `NAME=VALUE` lines on stdin. Set them in one go. `--stage` means without restarting the app |
| `unset [--stage] <target> <NAME>...` | Remove them |

The answer to `digest` decides how much `verify --deployed` and `drop` can know:

- **`sha256`**: the first 16 hex characters of the value's SHA-256, without a trailing newline. It is
  compared with the archive, so this is the strongest.
- **`opaque`**: the provider's own digest. It is recorded at the first deploy and compared with that.
  If the value is changed outside the tool, `adopt` records what is live now.
- **`set`**: the provider shows no digest. Only "still set" can be checked. `drop` leaves the secret
  alone when another active key records the same location.

An adapter over a made-up `acmectl`:

```bash
#!/usr/bin/env bash
set -euo pipefail
verb="$1"; shift
case "$verb" in
  check)  command -v acmectl >/dev/null || { echo "acmectl is not installed" >&2; exit 1; } ;;
  digest) names=$(acmectl secrets list --app "${1%:*}" --names)      # fails when it cannot be asked
          if grep -qxF "${1##*:}" <<< "$names"; then echo set; else echo unset; fi ;;
  set)    if [ "$1" = --stage ]; then shift; acmectl secrets import --app "$1" --no-restart
          else acmectl secrets import --app "$1"; fi ;;               # reads stdin
  unset)  [ "$1" != --stage ] || shift
          app="$1"; shift; acmectl secrets unset --app "$app" "$@" ;;
  *)      exit 64 ;;
esac
```

## A wrapper

If your scripts already call a secrets tool by another name, keep the name. Set `LV_SECRETS_DIR` to
its archive and `LV_SECRETS_NAME` to what messages should call it, then run `lv-secrets.sh "$@"`.
