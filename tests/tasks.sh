#!/usr/bin/env bash
# tasks.sh — contributors and Tasks (the coordinator's LVI-081), tested.
#
#   1. lv-checklist.sh: list, state, tick by whole text, an ambiguous text, a
#      second tick changes nothing, a pipeline worker is refused.
#   2. lv-task.sh new, from a coordinator: the assignee must be a contributor
#      who works on the project; a live project and a missing item are refused;
#      TSK-001 is written and committed.
#   3. list and show as JSON (schema 1) that parses.
#   4. pass ticks the checklist item in the target project, committed there;
#      a pass on a bug item is refused.
#   5. handback --issue waits on triage; --id hands the item back.
#   6. attach adds an item; close-check marks a closed bug done and closes the
#      Task once every item reached its target.
#   7. pull: results from the task-results hook are applied and consumed; a
#      malformed line is skipped; task-sink receives the Task as a JSON file.
#   8. withdraw; a pipeline worker is refused every write.
#   9. The ID map renames the task prefix.
#
# Usage: ./tests/tasks.sh     Exit 0 if all pass, 1 on any failure.

set -uo pipefail

LIB_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT_FOLDER=$(awk '{sub(/#.*/, "")} NF >= 2 {folder = $2} END {print folder}' "$LIB_ROOT/scripts/version-map.txt")
S="${LV_TEST_SCRIPT_DIR:-$LIB_ROOT/scripts/$SCRIPT_FOLDER}"
PASS=0
FAIL=0
TEST_DIR=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$TEST_DIR"' EXIT

ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "expected [$3], got [$2]"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1" "no [$3] in: $2" ;; esac; }
section() { echo "── $1 ──"; }

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
unset LV_UNATTENDED LV_PACKS
export LV_PACKS="$TEST_DIR/nopack"
export HOME="$TEST_DIR/home"; mkdir -p "$HOME"

# make_project <dir> <slug> <tier> — a client with one plan carrying a post-ship
# checklist, one open and one closed bug.
make_project() {
  local P="$1"
  mkdir -p "$P/plans/PLN-012-audio" "$P/scripts" "$P/bugs/open/BUG-044-glitch" "$P/bugs/closed/BUG-040-old"
  ( cd "$P" && git init -q -b develop )
  printf 'project_slug: "%s"\nprojectProfile:\n  tier: %s\n' "$2" "$3" > "$P/levain.yml"
  printf '#!/usr/bin/env bash\nn="$1"; shift; exec "%s/$n" "$@"\n' "$S" > "$P/scripts/lv-exec.sh"
  chmod +x "$P/scripts/lv-exec.sh"
  cat > "$P/plans/REGISTRY.md" <<'SEED'
# Plan Registry

| ID | Slug | State | Priority | Branch | Updated | WF | Tags | Deps |
|-|-|-|-|-|-|-|-|-|
| PLN-012 | audio | complete | — | — | 2026-12-01 | 2.00 | — | — |

<!-- Counter: 45 -->
SEED
  cat > "$P/plans/PLN-012-audio/plan.md" <<'PLAN'
# Audio

## Steps

- [ ] not a checklist item

## Post-ship checklist
> Check them after it ships.

- [ ] /listen — audio resumes after the lock screen _(eyes:cosmetic; shipped without eyes)_
- [ ] /listen — the bar sits below the banner
- [ ] /listen — the volume holds
- [ ] dup
- [ ] dup
PLAN
  printf '# bug\n' > "$P/bugs/open/BUG-044-glitch/bug.md"
  printf '# bug\n' > "$P/bugs/closed/BUG-040-old/bug.md"
  ( cd "$P" && git add -A && git commit -qm seed )
}

A="$TEST_DIR/app"; make_project "$A" app pre-launch
L="$TEST_DIR/live"; make_project "$L" live governed
C="$TEST_DIR/coord"
mkdir -p "$C"; ( cd "$C" && git init -q -b main )
cat > "$C/levain.yml" <<YML
project_slug: "overseer"
role: coordinator
coordinates:
  - "app:$A"
  - "live:$L"
contributors:
  c1:
    roles: tester
    projects: app live
  c2:
    roles: tester
    projects: [other]
YML
( cd "$C" && git add -A && git commit -qm seed )

ITEM1="/listen — audio resumes after the lock screen _(eyes:cosmetic; shipped without eyes)_"
ITEM2="/listen — the bar sits below the banner"
CK() { (cd "$A" && "$S/lv-checklist.sh" "$@"); }
T()  { (cd "$C" && "$S/lv-task.sh" "$@"); }

section "1. lv-checklist.sh"
out=$(CK list PLN-012 --open)
assert_eq "five open items, the Steps box left out" "$(printf '%s\n' "$out" | grep -c .)" "5"
out=$(CK list PLN-012 --json)
assert_eq "list --json parses" "$(printf '%s' "$out" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(len(d), d[0]["plan"])')" "5 PLN-012"
assert_eq "state of an open item" "$(CK state PLN-012 "$ITEM2")" "open"
assert_eq "state of a missing item" "$(CK state PLN-012 "nope")" "missing"
CK state PLN-012 dup >/dev/null 2>&1; assert_eq "an ambiguous text exits 2" "$?" "2"
LV_UNATTENDED=1 CK tick PLN-012 "$ITEM2" --evidence https://x.test/1 --by c1 >/dev/null 2>&1
assert_eq "a pipeline worker may not tick" "$?" "6"
CK tick PLN-012 "$ITEM2" --evidence https://x.test/1 --by c1 >/dev/null 2>&1
assert_eq "tick by whole text" "$?" "0"
assert_eq "now ticked" "$(CK state PLN-012 "$ITEM2")" "ticked"
has "the tick names who and the evidence" "$(cat "$A/plans/PLN-012-audio/plan.md")" "- [x] $ITEM2 _(ticked by c1, "
has "committed in the project" "$(git -C "$A" log -1 --format=%s)" "checklist(PLN-012): ticked by c1"
n=$(git -C "$A" rev-list --count HEAD)
assert_eq "a second tick says so" "$(CK tick PLN-012 "$ITEM2" --evidence https://x.test/1 --by c1)" "already ticked: $ITEM2"
assert_eq "and commits nothing" "$(git -C "$A" rev-list --count HEAD)" "$n"
(cd "$C" && "$S/lv-checklist.sh" list >/dev/null 2>&1); assert_eq "a coordinator has no checklist" "$?" "1"

section "2. new"
SINK="$TEST_DIR/sink"; mkdir -p "$SINK"
PACK="$TEST_DIR/pack"; mkdir -p "$PACK/hooks"
cat > "$PACK/hooks/task-sink" <<EOF
#!/usr/bin/env bash
cp "\$2" "$SINK/\$1.json"
EOF
chmod +x "$PACK/hooks/task-sink"
export LV_PACKS="$PACK"

T new --assignee c9 --title t --link https://x.test --item "app PLN-012 $ITEM1" >/dev/null 2>&1
assert_eq "an assignee not in contributors: is refused" "$?" "2"
T new --assignee c2 --title t --link https://x.test --item "app PLN-012 $ITEM1" >/dev/null 2>&1
assert_eq "a project the contributor does not work on is refused" "$?" "2"
T new --assignee c1 --title t --link https://x.test --item "live BUG-044" >/dev/null 2>&1
assert_eq "a live project with no staging is refused" "$?" "3"
T new --assignee c1 --title t --link https://x.test --item "app PLN-012 nope" >/dev/null 2>&1
assert_eq "a checklist item the plan lacks is refused" "$?" "3"
T new --assignee c1 --title t --link https://x.test --item "app PLN-012 dup" >/dev/null 2>&1
assert_eq "an ambiguous checklist text is refused" "$?" "2"
T new --assignee c1 --title t --link https://x.test --item "app BUG-999" >/dev/null 2>&1
assert_eq "an id the project lacks is refused" "$?" "3"
T new --assignee c1 --title t --link javascript:x --item "app BUG-044" >/dev/null 2>&1
assert_eq "a link that is not http(s) is refused" "$?" "2"
id=$(T new --assignee c1 --title "Check the audio fixes" --link https://x.test/brief \
  --direction $'Two lines\nof direction.' --item "app PLN-012 $ITEM1" --item "app BUG-044" --item "app PLN-012")
assert_eq "new prints the id" "$id" "TSK-001"
f="$C/tasks/TSK-001.md"
has "the file names the assignee and state" "$(cat "$f")" "**Assignee:** c1 · **State:** open"
has "a checklist item" "$(cat "$f")" "- 1 | app | checklist | PLN-012 | open | $ITEM1"
has "a bug item" "$(cat "$f")" "- 2 | app | bug | BUG-044 | open |"
has "a plan item" "$(cat "$f")" "- 3 | app | plan | PLN-012 | open |"
has "committed in the coordinator" "$(git -C "$C" log -1 --format=%s)" "task(TSK-001): new, for c1"
[ -f "$SINK/TSK-001.json" ] && ok "task-sink got the task" || bad "task-sink got the task"

section "3. list and show"
assert_eq "list" "$(T list | cut -f1-4)" "TSK-001	c1	open	0/3"
out=$(T show TSK-001 --json)
assert_eq "show --json, schema 1" "$(printf '%s' "$out" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d["schema"], d["id"], d["state"], len(d["items"]), d["items"][0]["kind"], d["items"][1]["text"], d["closed"])')" "1 TSK-001 open 3 checklist None None"
assert_eq "direction keeps its lines" "$(printf '%s' "$out" | python3 -c 'import json,sys; print(json.load(sys.stdin)["direction"])')" $'Two lines\nof direction.'
assert_eq "list --json parses" "$(T list --json | python3 -c 'import json,sys; print(len(json.load(sys.stdin)))')" "1"
assert_eq "list --assignee filters" "$(T list --assignee c2 | grep -c .)" "0"

section "4. pass"
T pass TSK-001 2 --evidence https://x.test/s.png >/dev/null 2>&1
assert_eq "a pass on a bug item is refused" "$?" "2"
T pass TSK-001 1 --evidence https://x.test/s.png >/dev/null 2>&1
assert_eq "a pass on a checklist item" "$?" "0"
assert_eq "ticked in the target" "$(CK state PLN-012 "$ITEM1")" "ticked"
has "the target's commit names the task" "$(git -C "$A" log -1 --format=%s)" "checklist(PLN-012): ticked by c1 via TSK-001"
has "item 1 ticked on the task" "$(cat "$f")" "- 1 | app | checklist | PLN-012 | ticked |"

section "5. handback"
T handback TSK-001 2 --issue https://github.com/x/inbox/issues/7 --brief https://github.com/x/inbox/issues/8 >/dev/null
has "a fail waits on triage" "$(cat "$f")" "- 2 | app | bug | BUG-044 | failed |"
has "logged with its urls" "$(cat "$f")" "item 2 fail issue=https://github.com/x/inbox/issues/7 brief=https://github.com/x/inbox/issues/8"
T handback TSK-001 2 --id BUG-046 >/dev/null
has "triage filed it: handed back" "$(cat "$f")" "- 2 | app | bug | BUG-044 | handed-back |"

section "6. attach and close-check"
T attach TSK-001 --item "app BUG-040" >/dev/null
has "attached as item 4" "$(cat "$f")" "- 4 | app | bug | BUG-040 | open |"
assert_eq "items stay contiguous" "$(awk '/^## Items/{f=1;next} /^## /{f=0} f && /^- [0-9]/' "$f" | grep -c .)" "4"
T attach TSK-001 --item "app BUG-040" >/dev/null
assert_eq "attaching twice adds nothing" "$(grep -c '^- [0-9]* | ' "$f")" "4"
out=$(T close-check)
has "the closed bug is done" "$(cat "$f")" "- 4 | app | bug | BUG-040 | done |"
has "the complete plan is done" "$(cat "$f")" "- 3 | app | plan | PLN-012 | done |"
assert_eq "every item reached its target: closed" "$out" "closed: TSK-001"
has "state closed" "$(cat "$f")" "**State:** closed"
T pass TSK-001 1 --evidence https://x.test/s.png >/dev/null 2>&1
assert_eq "a closed task takes no more results" "$?" "2"

section "7. pull"
id=$(T new --assignee c1 --title "Second" --link https://x.test --item "app PLN-012 /listen — the volume holds")
f2="$C/tasks/$id.md"
cat > "$PACK/hooks/task-results" <<EOF
#!/usr/bin/env bash
case "\$1" in
  list) printf 'r1\t$id\t1\tfail\t\thttps://github.com/x/inbox/issues/9\t\n'
        printf 'bad ref!\t$id\t1\tpass\thttps://x.test\t\t\n' ;;
  consume) shift; printf '%s\n' "\$@" >> "$TEST_DIR/consumed" ;;
esac
EOF
chmod +x "$PACK/hooks/task-results"
out=$(T pull 2>&1)
has "one applied, one skipped" "$out" "pulled: 1 applied, 1 skipped"
has "the fail landed" "$(cat "$f2")" "- 1 | app | checklist | PLN-012 | failed |"
assert_eq "consumed at the source" "$(cat "$TEST_DIR/consumed")" "r1"
out=$(T pull 2>&1)
has "pulling again changes nothing" "$out" "1 applied"
rm "$PACK/hooks/task-results"
assert_eq "no source: pull is quiet" "$(T pull 2>&1)" ""

section "8. withdraw, workers"
LV_UNATTENDED=1 T new --assignee c1 --title t --link https://x.test --item "app BUG-044" >/dev/null 2>&1
assert_eq "a pipeline worker may not write a task" "$?" "6"
LV_UNATTENDED=1 T close-check >/dev/null 2>&1
assert_eq "nor run close-check" "$?" "6"
T withdraw "$id" --note "not needed" >/dev/null
has "withdrawn" "$(cat "$f2")" "**State:** withdrawn"
assert_eq "open list is empty" "$(T list | grep -c .)" "0"
assert_eq "all lists both" "$(T list --state all | grep -c .)" "2"
assert_eq "contributors" "$(T contributors)" $'c1\ttester\tapp live\nc2\ttester\tother'

section "9. ID map"
printf 'ids:\n  task: JOB\n' >> "$C/levain.yml"
id=$(T new --assignee c1 --title t --link https://x.test --item "app BUG-044")
assert_eq "a renamed prefix issues next, counting the old prefix's files" "$id" "JOB-003"

echo
echo "tasks: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
