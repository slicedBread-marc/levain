#!/usr/bin/env bash
# lv-secrets.sh — create, archive, deploy and locate secrets without showing one.
#
#   lv-secrets.sh new <purpose> --expires <YYYY-MM-DD|never> [--note TEXT] [--bytes N] [--rotate]
#   lv-secrets.sh import <purpose> <file> --expires <YYYY-MM-DD|never> [--note TEXT] [--created ISO] [--rotate]
#   lv-secrets.sh deploy [--stage] <id> <location> [<id> <location> ...]
#                                             set keys where they are used, without printing them, and record it
#   lv-secrets.sh use <id> <location> [...]   record where a key is deployed already
#   lv-secrets.sh adopt <id> <location> [...] [--note TEXT]
#                                             record the live digest of a value set outside this tool
#   lv-secrets.sh set-expiry <id> <YYYY-MM-DD|never>
#   lv-secrets.sh revoke <id> [--note TEXT]
#   lv-secrets.sh drop <id> [<location> ...] [--stage] [--record-only] [--note TEXT]
#                                             unset a key where it is deployed and stop recording it;
#                                             naming no location drops them all and retires the key
#   lv-secrets.sh list [--all]                the registry: metadata only, never values
#   lv-secrets.sh verify [--deployed]         archive integrity; --deployed also asks the provider
#   lv-secrets.sh value <id>                  print a value. YOUR OWN TERMINAL ONLY
#
# THE TRANSCRIPT RULE. `value` is the only command that prints a secret, and it
# refuses under CLAUDECODE or LV_UNATTENDED, so an agent may run every other
# command, `deploy` included. A value never reaches argv: it goes to the
# provider adapter on stdin, and whatever the adapter prints is redacted.
#
# THE ARCHIVE is this machine's own: $LV_SECRETS_DIR, else
# ~/.config/levain/secrets. Each value is keys/<id>.key, where <id> is the first
# 16 hex characters of the file's SHA-256. REGISTRY.tsv maps an id to its
# purpose, dates, status, expiry, locations and digest. Nothing is overwritten
# or deleted: rotating adds a key and marks the old one superseded, and `import`
# moves its source file in. Inside a git work tree every command refuses unless
# the archive is ignored.
#
# A LOCATION is <target>:<SECRET_NAME>. What a target is belongs to your
# provider adapter, the secrets-provider hook (docs/secrets.md). The library
# ships none, so without a pack the archive works and `deploy` refuses.
#
# LV_SECRETS_NAME is the name used in messages, for a wrapper that calls this.
#
# Exit 0 on success, 1 on error, a refusal, or problems found by verify.

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lv-portable.sh
source "$HERE/lv-portable.sh"
NAME="${LV_SECRETS_NAME:-lv-secrets}"
SECRETS_DIR="${LV_SECRETS_DIR:-$HOME/.config/levain/secrets}"
KEYS_DIR="$SECRETS_DIR/keys"
REGISTRY="$SECRETS_DIR/REGISTRY.tsv"
LOCK_DIR="$SECRETS_DIR/.registry.lock"
HEADER=$'id\tcreated\tpurpose\tstatus\texpires\tfile\tsupersedes\tused_by\tdigest\tnote\tadopted'
# Columns are read by position, so an archive whose header names one of them
# differently keeps its header. An empty field is "-".
#   1 id, 2 created, 3 purpose, 4 status, 5 expires, 6 file, 7 supersedes,
#   8 used_by, 9 digest (a provider's opaque one), 10 note, 11 adopted
# `adopted` is the date the digest was taken from the live secret rather than
# from a value deployed here: the archived value is NOT what that location holds.

HELD_LOCK=0
TMP_FILE=""
STORED_ID=""

cleanup() {
  [[ -n "$TMP_FILE" ]] && rm -f "$TMP_FILE"
  [[ "$HELD_LOCK" -eq 1 ]] && lv_rmdir_new "$LOCK_DIR"
  return 0
}
trap cleanup EXIT

usage() {
  awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "${BASH_SOURCE[0]}"
  exit "${1:-1}"
}

die() { echo "$NAME: $*" >&2; exit 1; }
warn() { echo "$NAME: warning — $*" >&2; }
now() { date -u '+%Y-%m-%dT%H:%M:%SZ'; }
today() { date -u '+%Y-%m-%d'; }
sha16() { if command -v shasum >/dev/null; then shasum -a 256; else sha256sum; fi | cut -c1-16; }
hash_file() { sha16 < "$1"; }
key_value() { cat "$KEYS_DIR/$1.key"; }  # callers take it through $(...), which drops the final newline
value_digest() { printf '%s' "$(key_value "$1")" | sha16; }
provider() { "$HERE/lv-hook.sh" secrets-provider "$@"; }
log() {
  (cd "$SECRETS_DIR/.." && "$HERE/lv-hook.sh" activity-log "$NAME: $1" --ref "$REGISTRY") >/dev/null 2>&1 || true
}

check_purpose() {
  [[ "$1" =~ ^[a-z0-9][a-z0-9._-]*$ ]] ||
    die "purpose must be a lowercase slug, <issuing-project>-<subject>-<kind> (e.g. shop-mailer-api-key) — got '$1'"
}
check_expiry() {
  [[ "$1" == never || "$1" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || die "expiry is YYYY-MM-DD or 'never' — got '$1'"
}
check_id() { [[ "$1" =~ ^[0-9a-f]{16}$ ]] || die "an id is 16 hex characters — got '$1'"; }
check_location() {
  [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9_.:/-]*:[A-Za-z0-9_]+$ ]] ||
    die "a location is <target>:<SECRET_NAME> — got '$1'"
}
clean_note() { printf '%s' "$1" | tr '\t\n' '  '; }
target_of() { printf '%s' "${1%:*}"; }
name_of() { printf '%s' "${1##*:}"; }

init_store() {
  mkdir -p "$KEYS_DIR"
  chmod 700 "$SECRETS_DIR" "$KEYS_DIR"
  # An archive git could commit is one push from being published.
  if git -C "$SECRETS_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    git -C "$SECRETS_DIR" check-ignore -q "$KEYS_DIR/probe.key" &&
      git -C "$SECRETS_DIR" check-ignore -q "$REGISTRY" ||
      die "$SECRETS_DIR is inside a git work tree and not ignored — add it to that repository's .gitignore, or set LV_SECRETS_DIR elsewhere"
  fi
  [[ -f "$REGISTRY" ]] || (umask 077; printf '%s\n' "$HEADER" > "$REGISTRY")
  chmod 600 "$REGISTRY"
  migrate_registry
}

# The 11th column came with `adopt`. A registry written before it is padded in place.
migrate_registry() {
  [[ "$(head -n 1 "$REGISTRY" | awk -F'\t' '{ print NF }')" -lt 11 ]] || return 0
  lock
  local tmp="$REGISTRY.tmp"
  awk -F'\t' -v OFS='\t' 'NF < 11 { $11 = (NR == 1 ? "adopted" : "-") } { print }' "$REGISTRY" > "$tmp"
  chmod 600 "$tmp"
  mv "$tmp" "$REGISTRY"
  unlock
}

lock() {
  local tries=0
  until lv_mkdir_new "$LOCK_DIR"; do
    tries=$((tries + 1))
    [[ "$tries" -le 50 ]] || die "registry is locked ($LOCK_DIR) — remove it if no $NAME is running"
    sleep 0.1
  done
  HELD_LOCK=1
}

unlock() {
  [[ "$HELD_LOCK" -eq 1 ]] && lv_rmdir_new "$LOCK_DIR"
  HELD_LOCK=0
}

# --- registry access ---------------------------------------------------------

field() {  # <id> <column> — fails when the id is not registered
  awk -F'\t' -v id="$1" -v col="$2" 'NR > 1 && $1 == id { print $col; found = 1 } END { exit !found }' "$REGISTRY"
}

set_field() {  # <id> <column> <value> — the value through the environment: awk -v reads backslashes
  local tmp="$REGISTRY.tmp"
  VAL="$3" awk -F'\t' -v OFS='\t' -v id="$1" -v col="$2" 'NR > 1 && $1 == id { $col = ENVIRON["VAL"] } { print }' \
    "$REGISTRY" > "$tmp"
  chmod 600 "$tmp"
  mv "$tmp" "$REGISTRY"
}

add_note() {  # <id> <text>
  local existing; existing="$(field "$1" 10)"
  if [[ "$existing" == - ]]; then set_field "$1" 10 "$2"; else set_field "$1" 10 "$existing; $2"; fi
}

require_key() { field "$1" 1 >/dev/null || die "no key $1 in the registry"; }

active_ids_for() {  # <purpose> — comma-separated
  awk -F'\t' -v p="$1" 'NR > 1 && $3 == p && $4 == "active" { print $1 }' "$REGISTRY" | paste -sd, -
}

# --- the provider ------------------------------------------------------------

# live <location> — what the provider holds there: LIVE_KIND and LIVE_DIGEST.
#   unset    nothing is set there
#   set      set, and the provider shows no digest
#   opaque   the provider's own digest, comparable only with itself
#   sha256   first 16 hex of the value's SHA-256, comparable with the archive
#   unknown  the provider could not be asked
LIVE_KIND="" LIVE_DIGEST=""
live() {
  local out
  LIVE_KIND=unknown LIVE_DIGEST=""
  out="$(provider digest "$1" </dev/null)" || return 0
  if [[ "$out" == unset || "$out" == set ]]; then
    LIVE_KIND="$out"
  elif [[ "$out" =~ ^opaque\ ([A-Za-z0-9+/=_.:-]+)$ ]]; then
    LIVE_KIND=opaque LIVE_DIGEST="${BASH_REMATCH[1]}"
  elif [[ "$out" =~ ^sha256\ ([0-9a-f]{16})$ ]]; then
    LIVE_KIND=sha256 LIVE_DIGEST="${BASH_REMATCH[1]}"
  else
    # Not echoed: an adapter that answers wrongly may have answered with a value.
    warn "the secrets-provider hook gave an answer for $1 that is not a digest — ignored"
  fi
}

# holds <id> — whether what live() found is this key's value: 0 yes, 1 no, 2 cannot tell
holds() {
  case "$LIVE_KIND" in
    sha256) [[ "$LIVE_DIGEST" == "$(value_digest "$1")" ]] ;;
    opaque) [[ "$LIVE_DIGEST" == "$(field "$1" 9)" ]] ;;
    unset)  return 1 ;;
    *)      return 2 ;;
  esac
}

# --- commands ----------------------------------------------------------------

# Archive <src> and register it. Caller holds nothing; this takes the lock.
store() {  # <purpose> <expires> <created> <rotate> <note> <src>
  local purpose="$1" expires="$2" created="$3" rotate="$4" note="$5" src="$6"
  local id file previous old

  id="$(hash_file "$src")"
  file="keys/$id.key"

  lock
  field "$id" 1 >/dev/null && die "this value is already archived as key $id"
  [[ ! -e "$SECRETS_DIR/$file" ]] || die "$file exists but is not registered — run '$NAME verify'"

  previous="$(active_ids_for "$purpose")"
  if [[ -n "$previous" && "$rotate" -ne 1 ]]; then
    die "purpose '$purpose' already has an active key ($previous) — pass --rotate to supersede it"
  fi

  (umask 077; cp "$src" "$SECRETS_DIR/$file")
  chmod 400 "$SECRETS_DIR/$file"

  for old in ${previous//,/ }; do set_field "$old" 4 superseded; done
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$id" "$created" "$purpose" active "$expires" "$file" "${previous:--}" - - "${note:--}" - >> "$REGISTRY"
  unlock

  STORED_ID="$id"
}

cmd_new() {
  [[ $# -ge 1 && "$1" != -* ]] || usage 1
  local purpose="$1"; shift
  local bytes=32 expires="" rotate=0 note=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --bytes)   bytes="${2:-}"; shift 2 || die "--bytes takes a value" ;;
      --expires) expires="${2:-}"; shift 2 || die "--expires takes a value" ;;
      --note)    note="$(clean_note "${2:-}")"; shift 2 || die "--note takes a value" ;;
      --rotate)  rotate=1; shift ;;
      *) die "unknown argument '$1'" ;;
    esac
  done
  check_purpose "$purpose"
  [[ -n "$expires" ]] || die "--expires is required — a date, or 'never' to say so on the record"
  check_expiry "$expires"
  [[ "$bytes" =~ ^[1-9][0-9]*$ ]] || die "--bytes takes a positive number"

  init_store
  TMP_FILE="$(mktemp "$KEYS_DIR/.new.XXXXXX")"
  openssl rand "$bytes" | base64 | tr -d '\n' > "$TMP_FILE"
  echo >> "$TMP_FILE"
  store "$purpose" "$expires" "$(now)" "$rotate" "$note" "$TMP_FILE"

  log "generated key $STORED_ID for $purpose (expires $expires)$([[ $rotate -eq 1 ]] && echo ', rotating the previous key')"
  echo "$STORED_ID"
  cat >&2 <<NEXT
$NAME: archived as key $STORED_ID. Next, deploy it — this sets and records it, printing no value:
  $NAME deploy $STORED_ID <target>:<SECRET_NAME> [$STORED_ID <target>:<OTHER_NAME> ...]
NEXT
}

cmd_import() {
  [[ $# -ge 2 && "$1" != -* && "$2" != -* ]] || usage 1
  local purpose="$1" src="$2"; shift 2
  local expires="" created="" rotate=0 note=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --expires) expires="${2:-}"; shift 2 || die "--expires takes a value" ;;
      --created) created="${2:-}"; shift 2 || die "--created takes a value" ;;
      --note)    note="$(clean_note "${2:-}")"; shift 2 || die "--note takes a value" ;;
      --rotate)  rotate=1; shift ;;
      *) die "unknown argument '$1'" ;;
    esac
  done
  check_purpose "$purpose"
  [[ -n "$expires" ]] || die "--expires is required — a date, or 'never' to say so on the record"
  check_expiry "$expires"
  [[ -f "$src" && -s "$src" ]] || die "'$src' is not a non-empty file"
  created="${created:-$(now)}"
  [[ "$created" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] ||
    die "--created is a UTC timestamp, YYYY-MM-DDTHH:MM:SSZ — got '$created'"

  init_store
  store "$purpose" "$expires" "$created" "$rotate" "$note" "$src"
  rm -f "$src"  # the archive copy is now the only one

  log "imported an existing value as key $STORED_ID for $purpose (expires $expires)"
  echo "$STORED_ID"
}

cmd_use() {
  [[ $# -ge 2 ]] || usage 1
  local id="$1" loc; shift
  check_id "$id"
  for loc in "$@"; do check_location "$loc"; done
  init_store
  lock
  require_key "$id"

  local used digest before
  used="$(field "$id" 8)"
  digest="$(field "$id" 9)"
  before="$used $digest"
  for loc in "$@"; do
    live "$loc"
    case "$LIVE_KIND" in
      unset)   warn "$loc is not set — recorded without checking its digest" ;;
      unknown) warn "the provider could not be asked about $loc — recorded without checking its digest" ;;
      set)     ;;  # no digest to compare: the location is the record
      sha256)  # computable from the archive, so it is compared and never stored
        holds "$id" || die "$loc holds a different value than key $id (digest $LIVE_DIGEST)" ;;
      opaque)
        if [[ "$digest" == - ]]; then
          digest="$LIVE_DIGEST"  # trust on first use: record right after setting
        elif [[ "$LIVE_DIGEST" != "$digest" ]]; then
          die "$loc has digest $LIVE_DIGEST, but key $id is recorded as $digest — that location holds a different value. If it was set outside $NAME, '$NAME adopt $id $loc' records what is live instead."
        fi ;;
    esac
    case ",$used," in
      *",$loc,"*) ;;
      ",-,") used="$loc" ;;
      *) used="$used,$loc" ;;
    esac
  done
  if [[ "$used $digest" != "$before" ]]; then
    set_field "$id" 8 "$used"
    set_field "$id" 9 "$digest"
    log "key $id ($(field "$id" 3)) recorded as deployed to $*"
  fi
  unlock
  echo "$id -> $used (digest $digest)"
}

# Values are read into this shell and written only to the adapter's stdin —
# printf is a builtin, so no value appears in any process's argv.
cmd_deploy() {
  local arg
  local -a pairs=() stage=()
  for arg in "$@"; do
    case "$arg" in
      --stage) stage=(--stage) ;;
      -*) die "unknown argument '$arg'" ;;
      *) pairs+=("$arg") ;;
    esac
  done
  local n=${#pairs[@]}
  [[ "$n" -ge 2 && $((n % 2)) -eq 0 ]] || usage 1

  # Validate every pair before anything is set, so a typo in the last changes nothing.
  local i j id loc status value target out rc
  local -a targets=() locs=()
  for ((i = 0; i < n; i += 2)); do check_id "${pairs[i]}"; check_location "${pairs[i+1]}"; done
  init_store
  for ((i = 0; i < n; i += 2)); do
    id="${pairs[i]}"; loc="${pairs[i+1]}"
    require_key "$id"
    status="$(field "$id" 4)"
    [[ "$status" == active ]] || die "key $id is $status — deploy the active key for $(field "$id" 3)"
    for ((j = i + 2; j < n; j += 2)); do
      [[ "${pairs[j+1]}" != "$loc" ]] || die "$loc is named twice"
    done
    [[ "$(hash_file "$KEYS_DIR/$id.key")" == "$id" ]] || die "key $id is missing or no longer hashes to its id — run '$NAME verify'"
    value="$(key_value "$id")"
    [[ -n "$value" ]] || die "key $id is empty"
    [[ "$value" != *$'\n'* ]] || die "key $id holds a multi-line value, which deploy does not support"
    locs+=("$loc")
    target="$(target_of "$loc")"
    case $'\n'"$(printf '%s\n' ${targets[@]+"${targets[@]}"})"$'\n' in
      *$'\n'"$target"$'\n'*) ;;
      *) targets+=("$target") ;;
    esac
  done
  value=""
  provider check "${locs[@]}" </dev/null >&2 || die "the secrets-provider hook refused — nothing was set"

  # One call per target, so an app restarts once, and recorded as soon as it
  # lands, so a later failure leaves the record true.
  for target in "${targets[@]}"; do
    rc=0
    out="$(for ((i = 0; i < n; i += 2)); do
      [[ "$(target_of "${pairs[i+1]}")" == "$target" ]] || continue
      printf '%s=%s\n' "$(name_of "${pairs[i+1]}")" "$(key_value "${pairs[i]}")"
    done | provider set ${stage[@]+"${stage[@]}"} "$target" 2>&1)" || rc=$?
    for ((i = 0; i < n; i += 2)); do  # no adapter may print a value; one that does is not passed on
      value="$(key_value "${pairs[i]}")"
      out="${out//"$value"/[redacted]}"
    done
    value=""
    [[ -z "$out" ]] || printf '%s\n' "$out" >&2
    [[ "$rc" -eq 0 ]] || die "setting secrets on $target failed (exit $rc) — nothing recorded for it"
    for ((i = 0; i < n; i += 2)); do
      [[ "$(target_of "${pairs[i+1]}")" == "$target" ]] || continue
      cmd_use "${pairs[i]}" "${pairs[i+1]}"
    done
  done
}

# Record what a location actually holds when its value was set outside this
# tool, such as by a provider's own extension. It writes no secret and changes
# no app: it makes the record true, and marks the archive as no longer being
# the deployed value.
cmd_adopt() {
  [[ $# -ge 2 ]] || usage 1
  local id="$1"; shift
  check_id "$id"
  local note="" loc
  local -a locs=()
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --note) note="$(clean_note "${2:-}")"; shift 2 || die "--note takes a value" ;;
      -*) die "unknown argument '$1'" ;;
      *) check_location "$1"; locs+=("$1"); shift ;;
    esac
  done
  [[ "${#locs[@]}" -ge 1 ]] || usage 1

  init_store
  lock
  require_key "$id"
  local status; status="$(field "$id" 4)"
  [[ "$status" == active ]] || die "key $id is $status — adopt applies to the active key for $(field "$id" 3)"

  local used digest new="" marker
  used="$(field "$id" 8)"
  digest="$(field "$id" 9)"
  for loc in "${locs[@]}"; do
    case ",$used," in
      *",$loc,"*) ;;
      *) die "$loc is not recorded for key $id — '$NAME use' records a new location; adopt only reconciles one already recorded" ;;
    esac
    live "$loc"
    case "$LIVE_KIND" in
      opaque) ;;
      unset)  die "$loc is not set — nothing to adopt" ;;
      set)    die "$loc has no readable digest — there is nothing to adopt" ;;
      sha256) die "$loc is checked against the archive itself — there is nothing to adopt; deploy the right key over it" ;;
      *)      die "the provider could not be asked about $loc — nothing to adopt" ;;
    esac
    if [[ -z "$new" ]]; then
      new="$LIVE_DIGEST"
    elif [[ "$LIVE_DIGEST" != "$new" ]]; then
      die "$loc holds $LIVE_DIGEST but another location named here holds $new — one key records one digest, so adopt them separately"
    fi
  done

  if [[ "$new" == "$digest" ]]; then
    unlock
    echo "$id already records $new — nothing to adopt"
    return 0
  fi

  marker="adopted $(today): set outside $NAME, so the archived value is not what is deployed"
  add_note "$id" "$marker${note:+ — $note}"
  set_field "$id" 9 "$new"
  set_field "$id" 11 "$(today)"
  log "key $id ($(field "$id" 3)) adopted the live digest $new at ${locs[*]} — the value there was set outside $NAME, so the archive no longer holds what is deployed"
  unlock
  echo "$id -> ${locs[*]} (digest $new, adopted)"
}

cmd_set_expiry() {
  [[ $# -eq 2 ]] || usage 1
  check_id "$1"
  check_expiry "$2"
  init_store
  lock
  require_key "$1"
  set_field "$1" 5 "$2"
  unlock
  log "key $1 ($(field "$1" 3)) expiry set to $2"
}

cmd_revoke() {
  [[ $# -ge 1 ]] || usage 1
  local id="$1" note=""; shift
  check_id "$id"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --note) note="$(clean_note "${2:-}")"; shift 2 || die "--note takes a value" ;;
      *) die "unknown argument '$1'" ;;
    esac
  done
  init_store
  lock
  require_key "$id"
  set_field "$id" 4 revoked
  [[ -z "$note" ]] || add_note "$id" "revoked: $note"
  unlock
  log "key $id ($(field "$id" 3)) revoked${note:+ — $note}"
}

# Take a key out of service at some or all of its recorded locations. A location
# that still holds this key's value is unset; one that now holds something else,
# such as a successor, is only removed from this key's record, because unsetting
# it would take the successor down too. Naming no location drops them all and
# marks the key `dropped`: no longer needed, but not compromised (that is
# `revoke`). The archived value stays. --record-only touches no app, for one
# that is already gone.
cmd_drop() {
  [[ $# -ge 1 && "$1" != -* ]] || usage 1
  local id="$1"; shift
  check_id "$id"
  local record_only=0 note="" loc
  local -a locs=() stage=()
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --stage)       stage=(--stage); shift ;;
      --record-only) record_only=1; shift ;;
      --note)        note="$(clean_note "${2:-}")"; shift 2 || die "--note takes a value" ;;
      -*) die "unknown argument '$1'" ;;
      *) check_location "$1"; locs+=("$1"); shift ;;
    esac
  done

  init_store
  lock
  require_key "$id"
  local used status all=0
  used="$(field "$id" 8)"; status="$(field "$id" 4)"
  if [[ "${#locs[@]}" -eq 0 ]]; then
    all=1
    [[ "$used" == - ]] || IFS=, read -r -a locs <<< "$used"
  fi
  [[ "${#locs[@]}" -gt 0 || "$status" == active ]] || { unlock; echo "$id is $status with no recorded location — nothing to drop"; return 0; }

  # Decide every location before changing anything, so a failure part-way
  # through the checks leaves both the apps and the record untouched.
  local other target
  local -a unset_locs=() record_locs=() targets=() names=()
  for loc in ${locs[@]+"${locs[@]}"}; do
    case ",$used," in *",$loc,"*) ;; *) die "$loc is not recorded for key $id" ;; esac
    case " ${unset_locs[*]:-} ${record_locs[*]:-} " in *" $loc "*) continue ;; esac
    if [[ "$record_only" -eq 1 ]]; then record_locs+=("$loc"); continue; fi
    live "$loc"
    case "$LIVE_KIND" in
      unknown) die "the provider could not be asked about $loc — if the app is gone, pass --record-only" ;;
      unset)   record_locs+=("$loc"); continue ;;
      set)
        # No digest: the only sign of a successor is another active key recording it.
        other="$(awk -F'\t' -v id="$id" -v loc="$loc" \
          'NR > 1 && $1 != id && $4 == "active" && index("," $8 ",", "," loc ",") { print $1 }' "$REGISTRY" | paste -sd' ' -)"
        if [[ -n "$other" ]]; then
          echo "$loc now belongs to key $other — removing it from $id's record only" >&2
          record_locs+=("$loc"); continue
        fi ;;
      *)
        if ! holds "$id"; then
          echo "$loc holds another value (digest $LIVE_DIGEST) — removing it from $id's record only" >&2
          record_locs+=("$loc"); continue
        fi ;;
    esac
    unset_locs+=("$loc")
    target="$(target_of "$loc")"
    case " ${targets[*]:-} " in *" $target "*) ;; *) targets+=("$target") ;; esac
  done

  local done_locs=""
  forget() {  # <loc> — drop it from used_by now, so a later failure leaves the record true
    used="$(tr ',' '\n' <<< "$used" | { grep -vxF "$1" || true; } | paste -sd, -)"
    set_field "$id" 8 "${used:--}"
    done_locs="${done_locs:+$done_locs,}$1"
  }

  for loc in ${record_locs[@]+"${record_locs[@]}"}; do forget "$loc"; done

  # One unset per target, so an app restarts once.
  for target in ${targets[@]+"${targets[@]}"}; do
    names=()
    for loc in "${unset_locs[@]}"; do
      [[ "$(target_of "$loc")" != "$target" ]] || names+=("$(name_of "$loc")")
    done
    provider unset ${stage[@]+"${stage[@]}"} "$target" "${names[@]}" </dev/null >&2 ||
      die "unsetting secrets on $target failed — its locations are still recorded"
    for loc in "${unset_locs[@]}"; do
      [[ "$(target_of "$loc")" != "$target" ]] || forget "$loc"
    done
  done

  add_note "$id" "dropped $(today)${done_locs:+ from $done_locs}${note:+ — $note}"
  if [[ "$all" -eq 1 && "$status" == active ]]; then set_field "$id" 4 dropped; fi
  unlock
  log "key $id ($(field "$id" 3)) dropped${done_locs:+ from $done_locs}$([[ ${#unset_locs[@]} -gt 0 ]] && echo " (unset at ${unset_locs[*]})")$([[ $all -eq 1 && $status == active ]] && echo ', and retired')${note:+ — $note}"
  echo "$id -> ${used:--} ($(field "$id" 4))"
}

cmd_list() {
  local all=0
  case "${1:-}" in --all) all=1 ;; "") ;; *) die "unknown argument '$1'" ;; esac
  init_store
  awk -F'\t' -v OFS='\t' -v all="$all" -v today="$(today)" '
    NR == 1 { print; next }
    all || $4 == "active" {
      if ($4 == "active" && $5 != "never" && $5 <= today) $4 = "EXPIRED"
      print
    }' "$REGISTRY" | { if command -v column >/dev/null; then column -t -s $'\t'; else cat; fi; }
}

cmd_verify() {
  local deployed=0
  case "${1:-}" in --deployed) deployed=1 ;; "") ;; *) die "unknown argument '$1'" ;; esac
  init_store

  local problems=0 id purpose status expires file used adopted loc f rc
  while IFS=$'\t' read -r id _ purpose status expires file _ used _ _ adopted; do
    if [[ ! -f "$SECRETS_DIR/$file" ]]; then
      echo "MISSING   $id $purpose — $file is gone"; problems=$((problems + 1)); continue
    fi
    if [[ "$(hash_file "$SECRETS_DIR/$file")" != "$id" ]]; then
      echo "CORRUPT   $id $purpose — contents no longer hash to the id"; problems=$((problems + 1))
    fi
    if [[ "$status" == active && "$expires" != never && ! "$expires" > "$(today)" ]]; then
      echo "EXPIRED   $id $purpose — expired $expires, rotate it"; problems=$((problems + 1))
    fi
    if [[ "$status" == active && "$used" == - ]]; then
      echo "UNUSED    $id $purpose — no deployed location recorded"
    fi
    # Not a problem: the record is true. But this key cannot restore that
    # location, which is worth seeing on every run.
    if [[ -n "${adopted:-}" && "$adopted" != - ]]; then
      echo "ADOPTED   $id $purpose — digest taken from the live secret on $adopted; the archived value is not what is deployed"
    fi
    [[ "$deployed" -eq 1 && "$used" != - ]] || continue
    for loc in ${used//,/ }; do
      live "$loc"
      rc=0; holds "$id" || rc=$?
      if [[ "$LIVE_KIND" == unknown ]]; then
        echo "UNKNOWN   $id $purpose — the provider could not be asked about $loc"; problems=$((problems + 1))
      elif [[ "$status" == active && "$rc" -eq 1 ]]; then
        echo "DRIFT     $id $purpose — $loc is ${LIVE_DIGEST:-not set}, not this key's value"; problems=$((problems + 1))
      elif [[ "$status" != active && "$rc" -eq 0 ]]; then
        echo "STALE     $id $purpose — $status but still deployed at $loc"; problems=$((problems + 1))
      fi
    done
  done < <(tail -n +2 "$REGISTRY")

  for f in "$KEYS_DIR"/*.key; do
    [[ -e "$f" ]] || continue
    id="$(basename "$f" .key)"
    field "$id" 1 >/dev/null || { echo "ORPHAN    $id — archived but not in the registry"; problems=$((problems + 1)); }
  done

  if [[ "$problems" -eq 0 ]]; then echo "$NAME: registry and archive agree"; else echo "$NAME: $problems problem(s)"; exit 1; fi
}

cmd_value() {
  [[ $# -eq 1 ]] || usage 1
  check_id "$1"
  [[ -z "${CLAUDECODE:-}" && "${LV_UNATTENDED:-}" != 1 ]] ||
    die "refusing — this is an agent's session, so the value would land in its transcript. Run this in your own terminal, not through an agent or '!'."
  init_store
  require_key "$1"
  local status; status="$(field "$1" 4)"
  [[ "$status" == active ]] || warn "key $1 is $status"
  key_value "$1"
}

# --- dispatch ----------------------------------------------------------------

[[ $# -ge 1 ]] || usage 1
cmd="$1"; shift
case "$cmd" in
  new|import|deploy|use|adopt|revoke|drop|list|verify|value) "cmd_$cmd" "$@" ;;
  set-expiry) cmd_set_expiry "$@" ;;
  -h|--help|help) usage 0 ;;
  *) die "unknown command '$cmd' — see '$NAME --help'" ;;
esac
