#!/usr/bin/env bash
# secrets.sh — lv-secrets.sh, the secrets tool (the coordinator's LVI-092), against
# a fake provider that keeps its secrets in files. Every value here is made up.
#
#   1. The archive: new, import, rotate, list; modes; the registry's shape.
#   2. A value is printed by `value` alone, and never in an agent's session.
#   3. deploy: stdin only, one call per target, recorded; refusals set nothing.
#   4. Each kind of digest: use, verify --deployed, adopt.
#   5. drop, revoke and expiry.
#   6. An archive git could commit is refused; an older archive still reads.
#   7. The tool names no provider, and a coordinator install carries it.
#
# Usage: ./tests/secrets.sh        Exit 0 if all pass, 1 on any failure.

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPTS="${LV_TEST_SCRIPT_DIR:-$REPO_ROOT/scripts/v2.00}"
PASS=0
FAIL=0
T=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "${T:?}"' EXIT

ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "expected [$3], got [$2]"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1" "no [$3] in: $2" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1" "[$3] is in the output" ;; *) ok "$1" ;; esac; }
section() { echo "── $1 ──"; }

REAL_HOME="$HOME"  # where the owner's packs are listed, for the denylist check in 7
unset CLAUDECODE LV_UNATTENDED LV_SECRETS_NAME LV_SECRETS_DIR
export HOME="$T/home"; mkdir -p "$HOME" "$T/pack/hooks" "$T/live" "$T/proj"
export LV_PACKS="$T/pack" CLAUDE_PROJECT_DIR="$T/proj" LIVE="$T/live" CALLS="$T/calls"
: > "$CALLS"
S="$HOME/.config/levain/secrets"
REG="$S/REGISTRY.tsv"
run() { OUT=$("$SCRIPTS/lv-secrets.sh" "$@" 2>&1 </dev/null); RC=$?; }
col() { awk -F'\t' -v id="$1" -v c="$2" '$1 == id { print $c }' "$REG"; }

# The fake: targets hash-* answer sha256, blind-* only `set`, down-* cannot be
# asked, the rest a digest of its own. Each secret is a file live/<target>__<NAME>.
cat > "$T/pack/hooks/secrets-provider" <<'H'
#!/usr/bin/env bash
set -euo pipefail
echo "$*" >> "$CALLS"
verb="$1"; shift
sum() { if command -v shasum >/dev/null; then shasum -a 256; else sha256sum; fi | cut -c1-16; }
file() { local t="${1%:*}"; echo "${LIVE:?}/${t//\//_}__${1##*:}"; }
case "$verb" in
  check) for l in "$@"; do case "$l" in nope*) echo "unknown target $l" >&2; exit 1 ;; esac; done ;;
  digest)
    f=$(file "$1")
    case "$1" in down-*) exit 1 ;; leaky-*) echo "oops $(cat "$f")"; exit 0 ;; esac
    [ -f "$f" ] || { echo unset; exit 0; }
    case "$1" in
      hash-*) echo "sha256 $(sum < "$f")" ;;
      blind-*) echo set ;;
      *) echo "opaque $( (echo salt; cat "$f") | sum)" ;;
    esac ;;
  set)
    [ "$1" = --stage ] && shift
    while IFS= read -r line; do
      case "$1" in chatty-*) echo "set $line" ;; esac
      printf '%s' "${line#*=}" > "$(file "$1:${line%%=*}")"
    done
    case "$1" in broken-*) exit 7 ;; esac ;;
  unset)
    [ "$1" = --stage ] && shift
    t="$1"; shift
    for n in "$@"; do unlink "$(file "$t:$n")"; done ;;
esac
H
chmod +x "$T/pack/hooks/secrets-provider"
printf '#!/usr/bin/env bash\necho "$*" >> "%s"\n' "$T/log" > "$T/pack/hooks/activity-log"
chmod +x "$T/pack/hooks/activity-log"

section "1. the archive"
run new shop-mailer-api-key; has "new needs an expiry on the record" "$RC $OUT" "1 lv-secrets: --expires is required"
A=$("$SCRIPTS/lv-secrets.sh" new shop-mailer-api-key --expires never --note 'a\tb' 2>"$T/err" </dev/null)
[[ "$A" =~ ^[0-9a-f]{16}$ ]] && ok "new prints the id, and only that, on stdout" || bad "new prints an id" "$A"
VA=$(cat "$S/keys/$A.key")
hasnt "and no value on stderr" "$(cat "$T/err")" "$VA"
eq "the registry has 11 columns" "$(awk -F'\t' '{ print NF }' "$REG" | sort -u)" "11"
eq "a key file is read-only to its owner" "$(ls -l "$S/keys/$A.key" | cut -c1-10)" "-r--------"
eq "the archive is closed to others" "$(ls -ld "$S" | cut -c1-10)" "drwx------"
run new shop-mailer-api-key --expires never; has "a second active key for one purpose is refused" "$RC $OUT" "pass --rotate"
run new "Bad Purpose" --expires never; eq "a purpose is a slug" "$RC" "1"
run new x --expires; has "a flag with no value says so" "$RC $OUT" "1 lv-secrets: --expires takes a value"
printf 'imported-value-1\n' > "$T/given"
run import shop-pay-key "$T/given" --expires 2020-01-01; P="$OUT"
eq "import archives the file" "$(cat "$S/keys/$P.key")" "imported-value-1"
[ ! -e "$T/given" ] && ok "and moves it: no second copy is left" || bad "import moves its source"
printf 'imported-value-1\n' > "$T/given"
run import other "$T/given" --expires never; has "the same value twice is refused" "$OUT" "already archived as key $P"
[ -e "$T/given" ] && ok "and then the file is left alone" || bad "a refused import keeps the file"
run list; has "list shows the purpose" "$OUT" "shop-mailer-api-key"; has "and an expired key" "$OUT" "EXPIRED"
hasnt "list never shows a value" "$OUT" "$VA"
run verify; has "verify names the expired key" "$RC $OUT" "EXPIRED   $P"

section "2. value, in your own terminal only"
run value "$A"; eq "value prints it" "$OUT" "$VA"
OUT=$(CLAUDECODE=1 "$SCRIPTS/lv-secrets.sh" value "$A" 2>&1); RC=$?
has "refused under CLAUDECODE" "$RC $OUT" "1 lv-secrets: refusing"; hasnt "with nothing printed" "$OUT" "$VA"
OUT=$(LV_UNATTENDED=1 "$SCRIPTS/lv-secrets.sh" value "$A" 2>&1); has "refused for a worker" "$OUT" "refusing"

section "3. deploy"
: > "$CALLS"
export CLAUDECODE=1
run deploy "$A" shop:ONE "$P" shop:TWO "$A" ci:me/shop:THREE
eq "an agent can deploy" "$RC" "0"
eq "each value arrived whole" "$(cat "$LIVE/shop__ONE")|$(cat "$LIVE/shop__TWO")" "$VA|imported-value-1"
eq "one set per target" "$(grep -c '^set ' "$CALLS")" "2"
hasnt "no value in the output" "$OUT" "$VA"; hasnt "nor in any argv" "$(cat "$CALLS")" "$VA"
hasnt "nor in the activity log" "$(cat "$T/log")" "$VA"
has "the activity log has the deploy" "$(cat "$T/log")" "recorded as deployed to shop:ONE"
eq "the locations are recorded" "$(col "$A" 8)" "shop:ONE,ci:me/shop:THREE"
run deploy "$A" chatty-app:KEY
has "an adapter that prints a value is redacted" "$OUT" "set KEY=[redacted]"; hasnt "so it never reaches the transcript" "$OUT" "$VA"
: > "$CALLS"
run deploy "$A" shop:NEW "$A" nope:X; eq "a target the adapter refuses fails" "$RC" "1"
eq "before anything is set" "$(grep -c '^set ' "$CALLS")" "0"
run deploy "$A" shop:NEW "$P" shop:NEW; has "one location twice is refused" "$OUT" "named twice"
run deploy "$A" broken-app:X; has "a failed set is an error" "$RC $OUT" "1 "
hasnt "and is not recorded" "$(col "$A" 8)" "broken-app"
printf 'two\nlines\n' > "$T/given"; run import multi "$T/given" --expires never; M="$OUT"
run deploy "$M" shop:M; has "a multi-line value is refused" "$OUT" "multi-line"
OUT=$(LV_PACKS= "$SCRIPTS/lv-secrets.sh" deploy "$A" shop:ONE 2>&1); has "with no pack it says what is missing" "$OUT" "no provider is configured"
unset CLAUDECODE

section "4. digests"
run new d-key --expires never; D=$(awk -F'\t' '$3 == "d-key" { print $1 }' "$REG")
run deploy "$D" hash-a:K "$D" blind-a:K "$D" app:K
eq "only an opaque digest is stored" "$(col "$D" 9 | grep -cE '^[0-9a-f]{16}$')" "1"
run verify --deployed; hasnt "verify --deployed is clean for it" "$OUT" "$D"
printf 'other' > "$LIVE/hash-a__K"; printf 'other' > "$LIVE/app__K"; unlink "$LIVE/blind-a__K"
run verify --deployed
eq "each changed or missing secret is drift" "$(printf '%s\n' "$OUT" | grep -c "^DRIFT     $D")" "3"
run use "$D" hash-a:K; has "use refuses a location holding another value" "$RC $OUT" "1 lv-secrets: hash-a:K holds a different value"
run adopt "$D" hash-a:K; has "adopt is for an opaque digest only" "$OUT" "nothing to adopt"
run adopt "$D" app:K --note "set by the host"; eq "adopt records what is live" "$RC" "0"
run verify --deployed; has "and verify then says the archive is not what is deployed" "$OUT" "ADOPTED   $D"
hasnt "without calling it drift" "$OUT" "app:K is"
run use "$D" down-a:K; has "a provider that cannot be asked is a warning on use" "$RC $OUT" "could not be asked"
run verify --deployed; has "and a problem, not 'not set', on verify" "$OUT" "UNKNOWN   $D"
printf '%s' "$VA" > "$LIVE/leaky-a__K"
run use "$A" leaky-a:K; has "an answer that is no digest is ignored" "$OUT" "not a digest"; hasnt "and not echoed" "$OUT" "$VA"

section "5. drop, revoke, expiry"
run drop "$D" down-a:K; has "drop refuses when it cannot look" "$RC $OUT" "--record-only"
run drop "$D" down-a:K --record-only; eq "--record-only changes the record" "$RC" "0"
run drop "$D" hash-a:K; eq "a location holding a successor is not unset" "$(cat "$LIVE/hash-a__K")" "other"
hasnt "and leaves this key's record" "$(col "$D" 8)" "hash-a:K"
run new shop-mailer-api-key --expires never --rotate
B=$(awk -F'\t' '$3 == "shop-mailer-api-key" && $4 == "active" { print $1 }' "$REG")
eq "rotating supersedes the old key" "$(col "$A" 4)" "superseded"; eq "and says which" "$(col "$B" 7)" "$A"
run deploy "$A" shop:ONE; has "a superseded key is not deployed" "$OUT" "is superseded"
run verify --deployed; has "but still being live is reported" "$OUT" "STALE     $A"
run deploy "$B" blind-b:K; run use "$P" blind-b:K
run drop "$P" blind-b:K; [ -e "$LIVE/blind-b__K" ] && ok "with no digest, another active key's record protects it" || bad "drop unset a successor"
run drop "$P"; [ ! -e "$LIVE/shop__TWO" ] && ok "dropping every location unsets what is ours" || bad "drop left shop:TWO set" "$OUT"
eq "and retires the key" "$(col "$P" 4)|$(col "$P" 8)" "dropped|-"
[ -f "$S/keys/$P.key" ] && ok "the archived value stays" || bad "drop deleted the archive copy"
run revoke "$B" --note leaked; eq "revoke" "$(col "$B" 4)" "revoked"
run set-expiry "$D" 2031-01-01; eq "set-expiry" "$(col "$D" 5)" "2031-01-01"
[ ! -d "$S/.registry.lock" ] && ok "no command leaves the lock behind" || bad "a lock was left"
chmod 600 "$S/keys/$D.key"; echo tampered > "$S/keys/$D.key"
run verify; has "a changed key file is found" "$OUT" "CORRUPT   $D"

section "6. where an archive may live"
git -C "$T/proj" init -q
export LV_SECRETS_DIR="$T/proj/secrets"
run new p --expires never; has "refused inside a repo that does not ignore it" "$RC $OUT" "not ignored"
eq "with no key written" "$(ls "$T/proj/secrets/keys" 2>/dev/null | wc -l | tr -d ' ')" "0"
printf 'secrets/*\n!secrets/README.md\n' > "$T/proj/.gitignore"
run new p --expires never; eq "accepted once ignored" "$RC" "0"
export LV_SECRETS_DIR="$T/old"; mkdir -p "$T/old/keys"
OLDHDR=$'id\tcreated\tpurpose\tstatus\texpires\tfile\tsupersedes\tused_by\tother_digest\tnote'
printf '%s\n%s\n' "$OLDHDR" $'00112233445566aa\tx\told-key\trevoked\tnever\tkeys/x.key\t-\t-\t-\t-' > "$T/old/REGISTRY.tsv"
run list --all; eq "a ten-column archive is padded, its own header kept" "$(head -1 "$T/old/REGISTRY.tsv")" "$OLDHDR"$'\tadopted'
OUT=$(LV_SECRETS_NAME=mykeys "$SCRIPTS/lv-secrets.sh" verify 2>&1); has "a wrapper's name is used in messages" "$OUT" "mykeys: 1 problem"
unset LV_SECRETS_DIR

section "7. what ships"
names=$(grep -nwiE 'fly|flyctl|aws|azure|gcloud|heroku|vercel|gh' "$SCRIPTS/lv-secrets.sh" "$SCRIPTS/hooks.default/secrets-provider")
eq "the tool names no provider" "$names" ""
# The publish scrub: nothing on the owner's denylist (a purpose, an id, an
# account, their own tool's name) in what ships. Skipped where no list exists.
for f in lv-secrets.sh hooks.default/secrets-provider hooks.default/secrets-deny-patterns hooks.default/secrets-deploy; do
  (cd "$REPO_ROOT" && env -u LV_PACKS HOME="$REAL_HOME" ./check-denylist.sh --require-list --text "$SCRIPTS/$f") >"$T/deny.out" 2>&1; rc=$?
  case "$rc" in
    0) ok "$f passes the publish denylist" ;;
    2) ok "$f: no publish denylist on this machine, nothing to check" ;;
    *) bad "$f names something on the publish denylist" "$(cat "$T/deny.out")" ;;
  esac
done
for f in docs/secrets.md tests/secrets.sh; do
  (cd "$REPO_ROOT" && env -u LV_PACKS HOME="$REAL_HOME" ./check-denylist.sh --require-list --text "$f") >/dev/null 2>&1
  [ $? -ne 1 ] && ok "$f passes the publish denylist" || bad "$f names something on the publish denylist"
done
C="$T/coord"; mkdir -p "$C"; git -C "$C" init -q; printf 'project_slug: coord\nrole: coordinator\n' > "$C/levain.yml"
(cd "$REPO_ROOT" && LV_PACKS= bash install.sh "$C") >"$T/install.log" 2>&1
OUT=$(cd "$C" && CLAUDE_PROJECT_DIR="$C" scripts/lv-exec.sh lv-secrets.sh --help 2>&1); has "a coordinator install runs it" "$OUT" "TRANSCRIPT RULE"

echo ""
echo "Passed: $PASS   Failed: $FAIL"
[ "$FAIL" -eq 0 ]
