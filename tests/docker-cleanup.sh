#!/usr/bin/env bash
# docker-cleanup.sh — lv-docker-cleanup.sh --images and the teardowns that
# drop built images (a client's LVI-076).
#
# `down -v` keeps images and nothing removed them: a client measured 22.5 GB
# of images and 20.2 GB of build cache with nothing in use. A STUB docker
# records every call, so these tests assert the exact commands — never a real
# prune.
#
# Usage: ./tests/docker-cleanup.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PASS=0
FAIL=0
TEST_DIR=$(mktemp -d)
trap 'rm -rf "$TEST_DIR"' EXIT
export LV_OPERATOR_CONFIG="$TEST_DIR/operator.yml" LV_HOUSEKEEP=0

ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want [$2], got [$3]"; fi; }
has() { if grep -qE -- "$3" <<< "$2"; then ok "$1"; else bad "$1" "no /$3/ in: $2"; fi; }
hasnt() { if grep -qE -- "$3" <<< "$2"; then bad "$1" "unexpected /$3/ in: $2"; else ok "$1"; fi; }
section() { echo ""; echo "── $1"; }

SD="$TEST_DIR/scripts"
cp -R "${LV_TEST_SCRIPT_DIR:-$REPO_ROOT/scripts/v2.00}" "$SD"
for f in "$SD"/*.sh; do sed -i.bak 's/{{project_slug}}/demo/g' "$f" && rm -f "$f.bak"; done

mkdir -p "$TEST_DIR/bin"
export DOCKER_LOG="$TEST_DIR/docker.log"
cat > "$TEST_DIR/bin/docker" <<'STUB'
#!/usr/bin/env bash
echo "docker $*" >> "$DOCKER_LOG"
[ -n "${DOCKER_DOWN:-}" ] && [ "$1" = info ] && exit 1
case "$1 ${2:-}" in
  "info "*) exit 0 ;;
  "compose ls") echo '[{"Name":"demo-pln008"},{"Name":"demo-pln010"}]' ;;
  "images "*)
    printf 'demo-pln008-web:latest\tsha8\t570MB\n'
    printf 'demo-pln008-worker:latest\tsha8w\t100MB\n'
    printf 'demo-pln010-web:latest\tsha10\t570MB\n'
    printf 'demo-pln009-web:latest\tsha9\t570MB\n'
    printf 'demo-staging-web:latest\tshast\t1GB\n'
    printf 'demo-plnx:latest\tshax\t1MB\n' ;;
  "ps "*) case "$*" in *ancestor=sha9*) echo c9 ;; esac ;;   # PLN-009's image is in use
  "image prune") echo "Total reclaimed space: 1.5GB" ;;
  "builder prune")
    if [ "${3:-}" = --help ]; then
      [ -n "${OLD_DOCKER:-}" ] && echo "      --keep-storage bytes" || echo "      --reserved-space bytes"
      exit 0
    fi
    echo "Total:	2GB" ;;
  "system df") printf 'Images=1.2GB_(40%%)\nBuild_Cache=0B\n' ;;
esac
exit 0
STUB
chmod +x "$TEST_DIR/bin/docker"
export PATH="$TEST_DIR/bin:$PATH"

P="$TEST_DIR/proj"
mkdir -p "$P/plans" && cd "$P" || exit 1
git init -q -b develop . && git config user.email t@t && git config user.name T
printf 'project_slug: demo\n' > levain.yml
cat > plans/REGISTRY.md <<'REG'
| ID | Slug | State |
|-|-|-|
| PLN-008 | eight | complete |
| PLN-009 | nine | abandoned |
| PLN-010 | ten | testing |

<!-- Counter: 11 -->
REG
git add -A && git commit -qm init

# ═══════════════════════════════════════════════════════════════════════
section "A finished plan's compose project goes down with its images"

: > "$DOCKER_LOG"
out=$("$SD/lv-docker-cleanup.sh" 2>&1); rc=$?
assert_eq "exits 0" "0" "$rc"
has "down -v --rmi local on the finished plan" "$(cat "$DOCKER_LOG")" "^docker compose -p demo-pln008 down --remove-orphans -v --rmi local$"
hasnt "never the plan in testing" "$(cat "$DOCKER_LOG")" "demo-pln010 down"
hasnt "and no image work without --images" "$(cat "$DOCKER_LOG")" "image|builder"

# ═══════════════════════════════════════════════════════════════════════
section "--images: finished plans' images, dangling images, build cache"

: > "$DOCKER_LOG"
out=$("$SD/lv-docker-cleanup.sh" --images 2>&1); rc=$?
log=$(cat "$DOCKER_LOG")
assert_eq "exits 0" "0" "$rc"
has "removes the finished plan's images by name" "$log" "^docker image rm demo-pln008-web:latest$"
has "every one of them" "$log" "^docker image rm demo-pln008-worker:latest$"
hasnt "keeps the image of a plan still in testing" "$log" "image rm demo-pln010"
hasnt "keeps an image a container still uses" "$log" "image rm demo-pln009"
hasnt "never an image no plan built" "$log" "image rm demo-(staging|plnx)"
has "prunes only dangling images" "$log" "^docker image prune -f$"
hasnt "never everything unused" "$log" "prune -a|prune -f -a|system prune"
has "build cache above 5 GB, with --reserved-space where Docker has it" "$log" "^docker builder prune -f --reserved-space 5gb$"
has "prints what it reclaimed" "$out" "^Docker: reclaimed 4\.2GB$"
has "and records what is still reclaimable for /lv-tray" "$(cat .claude/orchestrator/docker-reclaimable)" "^Images=1.2GB_\(40%\)$"

section "Older Docker, and the operator's docker.buildCacheKeepGB"
printf 'docker:\n  buildCacheKeepGB: 12\n' > "$LV_OPERATOR_CONFIG"
: > "$DOCKER_LOG"
OLD_DOCKER=1 "$SD/lv-docker-cleanup.sh" --images >/dev/null 2>&1
has "--keep-storage, at the operator's floor" "$(cat "$DOCKER_LOG")" "^docker builder prune -f --keep-storage 12gb$"
rm -f "$LV_OPERATOR_CONFIG"

section "No Docker running: a silent no-op"
: > "$DOCKER_LOG"
out=$(DOCKER_DOWN=1 "$SD/lv-docker-cleanup.sh" --images 2>&1); rc=$?
assert_eq "exit 0, says nothing about images" "0" "$rc"
hasnt "and prunes nothing" "$(cat "$DOCKER_LOG")" "prune|image rm"
hasnt "and prints no reclaim line" "$out" "reclaimed"

# ═══════════════════════════════════════════════════════════════════════
section "lv-stage-stop.sh drops the staging images too"
mkdir -p docker && printf 'services:\n  web:\n    image: x\n' > docker/docker-compose.yml
cat > "$TEST_DIR/bin/docker" <<'STUB'
#!/usr/bin/env bash
echo "docker $*" >> "$DOCKER_LOG"
case "$*" in *" ps -q"*) echo c1 ;; esac
exit 0
STUB
: > "$DOCKER_LOG"
"$SD/lv-stage-stop.sh" >/dev/null 2>&1
has "down -v --rmi local" "$(cat "$DOCKER_LOG")" "-p demo-staging down -v --rmi local$"

# ═══════════════════════════════════════════════════════════════════════
section "The daily tick runs it once a day, detached"
: > "$DOCKER_LOG"
LV_HOUSEKEEP=1 "$SD/lv-housekeep.sh" --tick
for _ in $(seq 1 50); do grep -q "builder prune -f" "$DOCKER_LOG" 2>/dev/null && break; sleep 0.1; done
has "the first tick starts a run" "$(cat "$DOCKER_LOG")" "builder prune -f"
"$SD/lv-housekeep.sh" --due; assert_eq "and the next is not due for a day" "1" "$?"
: > "$DOCKER_LOG"
LV_HOUSEKEEP=1 "$SD/lv-housekeep.sh" --tick; sleep 0.5
assert_eq "so a second tick runs nothing" "" "$(cat "$DOCKER_LOG")"
LV_HOUSEKEEP=0 LV_HOUSEKEEP_EVERY=0 "$SD/lv-housekeep.sh" --tick; sleep 0.5
assert_eq "LV_HOUSEKEEP=0 turns it off" "" "$(cat "$DOCKER_LOG")"

echo ""
echo "docker-cleanup: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
