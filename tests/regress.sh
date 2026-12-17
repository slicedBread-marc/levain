#!/usr/bin/env bash
# regress.sh — lv-regress.sh, the one full suite on the release tip that
# testMode: relaxed moves the stages' coverage into (the coordinator's LVI-074,
# phase 3): when it is due, that it runs alone and in its own worktree, and
# that the daemon's sweep starts it. Phase 4: release and deploy run a smoke
# test, and a red regression files a bug and blocks deploys until one is green.
# Phase 5: going live is strict again, and a green regression is owed first.
#
# Usage: ./tests/regress.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PASS=0
FAIL=0
TEST_DIR=$(cd "$(mktemp -d)" && pwd -P)
# Suite slots are machine-wide (LVI-070); a test must never queue behind, or
# hold up, a real suite on this machine.
export XDG_CACHE_HOME="$TEST_DIR/xdg-cache"
trap 'rm -rf "$TEST_DIR"' EXIT

ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want [$2], got [$3]"; fi; }
has() { if printf '%s\n' "$2" | grep -E -- "$3" >/dev/null; then ok "$1"; else bad "$1" "no /$3/ in: $2"; fi; }
section() { echo ""; echo "── $1"; }

SD="$TEST_DIR/scripts"
cp -R "${LV_TEST_SCRIPT_DIR:-$REPO_ROOT/scripts/v2.00}" "$SD"
REG="$SD/lv-regress.sh"
export LV_TZ=UTC LV_SUITE_WAIT_NO_CAFFEINATE=1
unset LV_REGRESS_NOW
# The sweeps below find work to dispatch. Nothing here may start a real worker.
mkdir -p "$TEST_DIR/bin"; printf '#!/bin/sh\necho "$@" >> "%s"\n' "$TEST_DIR/claude-calls" > "$TEST_DIR/bin/claude"
chmod +x "$TEST_DIR/bin/claude"; export PATH="$TEST_DIR/bin:$PATH"

RUNS="$TEST_DIR/runs"; : > "$RUNS"
FAILFLAG="$TEST_DIR/fail"; HANG="$TEST_DIR/hang"; QUIET="$TEST_DIR/quiet"

git init -q --bare "$TEST_DIR/origin.git"
R="$TEST_DIR/repo"
git init -q -b develop "$R"; cd "$R" || exit 1
git config user.email t@t.com; git config user.name T
git remote add origin "$TEST_DIR/origin.git"
printf '.claude/\nrelease-branches/\n' > .gitignore
mkdir -p .claude plans
printf '| ID | Slug | State | Priority | Branch | Updated | WF | Tags | Deps |\n|-|-|-|-|-|-|-|-|-|\n\n<!-- Counter: 1 -->\n' > plans/REGISTRY.md

cat > "$TEST_DIR/suite.sh" <<SUITE
pwd -P >> "$RUNS"
while [ -f "$HANG" ]; do sleep 0.2; done
[ -f "$QUIET" ] && { echo "1 test files matched the specified pattern"; exit 0; }
[ -f "$FAILFLAG" ] && { cat "$FAILFLAG"; echo "Failed: 1"; exit 1; }
echo "Passed: 5"
SUITE
cfg() {   # cfg <tier> <testMode> [regression yaml]
  cat > "$R/levain.yml" <<YML
build_command: "true"
test_command: "bash $TEST_DIR/suite.sh"
test_exclude_e2e: ""
suiteToolchain:
  - "echo fixed"
orchestrator:
  enabled: true
projectProfile:
  tier: $1
  testMode: $2
${3:-}
YML
}
cfg pre-launch relaxed
git add -A; git commit -qm base

ship() {   # a commit that reaches origin/release
  echo "$1" > app.txt; git add -A; git commit -qm "$1"
  git push -q origin develop:release; git fetch -q origin
}
runs() { wc -l < "$RUNS" | tr -d ' '; }
ST="$R/.claude/orchestrator/regression"
field() { "$REG" --status | sed -n "s/^REGRESS_$1=//p"; }
settle() {   # wait for a started run to finish
  local n=0
  sleep 0.3
  while [ "$n" -lt 150 ] && { [ -d "$ST/lock" ] || [ "$(field LAST_RESULT)" = running ]; }; do sleep 0.2; n=$((n + 1)); done
}
hang() { touch "$HANG"; }
wait_runs() { local n=0; while [ "$(runs)" -lt "$1" ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n + 1)); done; }
at() { date -j -u -f '%Y-%m-%d %H:%M:%S' "$1:00" +%s 2>/dev/null || date -u -d "$1:00" +%s; }
due_at() { LV_REGRESS_NOW=$(at "$1") "$REG" --due || echo no; }
tick_at() { LV_REGRESS_NOW=$(at "$1") "$REG" --tick; settle; }

# ═══════════════════════════════════════════════════════════════════════
section "No release branch: nothing to run"
"$REG" >/dev/null 2>&1; assert_eq "on demand says so" 2 "$?"
assert_eq "and nothing is due" no "$("$REG" --due || echo no)"

section "The schedule"
ship one
"$REG" --status >/dev/null; assert_eq "an untested tip has no verdict" 2 "$?"
assert_eq "--due starts nothing" "nightly:0" "$(due_at '2026-12-08 09:00'):$(runs)"
tick_at '2026-12-08 09:00' >/dev/null
assert_eq "a due tick runs the suite once, in its own worktree" "$R/release-branches/regress" "$(cat "$RUNS")"
"$REG" --status >/dev/null; assert_eq "the tip is green" 0 "$?"
assert_eq "the worktree is detached at the release tip" ":$(git rev-parse origin/release)" \
  "$(git -C release-branches/regress branch --show-current):$(git -C release-branches/regress rev-parse HEAD)"
tick_at '2026-12-09 02:01' >/dev/null
assert_eq "a slot with nothing new to test runs nothing" 1 "$(runs)"
ship two
assert_eq "a commit after that slot waits for the next one" no "$(due_at '2026-12-09 08:59')"
has "unless the last green run is older than maxAge" "$(due_at '2026-12-09 09:30')" '^overdue: last green run 1d ago'
assert_eq "the next slot is due at its hour" "no:nightly" \
  "$(cfg pre-launch relaxed 'regression:
  maxAge: 3d'; due_at '2026-12-10 01:59'):$(due_at '2026-12-10 02:00')"
cfg pre-launch relaxed 'regression:
  at: "23:30"
  maxAge: 90m'
has "maxAge takes minutes" "$(due_at '2026-12-08 10:31')" '^overdue'
assert_eq "at moves the slot" "nightly" "$(due_at '2026-12-09 23:30')"
cfg pre-launch relaxed

section "Red is remembered; no verdict is retried at the next slot"
touch "$FAILFLAG"
tick_at '2026-12-10 02:00' >/dev/null
"$REG" --status >/dev/null; assert_eq "the tip is red" "1:red" "$?:$(field LAST_RESULT)"
assert_eq "a red tip is not run again by the daemon" no "$(due_at '2026-12-14 12:00')"
rm -f "$FAILFLAG"; ship three
has "a fix landing on release is, at once when green is old" "$(due_at '2026-12-10 12:00')" '^overdue'
touch "$QUIET"
tick_at '2026-12-10 12:00' >/dev/null
"$REG" --status >/dev/null; assert_eq "an inconclusive run is no verdict" "2:inconclusive" "$?:$(field LAST_RESULT)"
assert_eq "not retried on the next tick, but at the next slot" "no:nightly" \
  "$(due_at '2026-12-10 12:01'):$(due_at '2026-12-11 02:00')"
rm -f "$QUIET"

section "One suite at a time"
before=$(runs); hang
h=$("$SD/lv-suite-run.sh" --label other --no-reuse --detach 2>/dev/null | sed -n 's/^SUITE_HANDLE=//p')
wait_runs $((before + 1))
tick_at '2026-12-11 02:00' >/dev/null
assert_eq "a tick while another suite runs starts nothing" $((before + 1)) "$(runs)"
assert_eq "and the slot is not spent" nightly "$(due_at '2026-12-11 02:01')"
out=$("$REG" --no-reuse 2>&1); rc=$?
assert_eq "on demand is queued" "3:requested" "$rc:$("$REG" --due)"
has "and names the suite in the way" "$out" 'Another suite is running \(other\)'
rm -f "$HANG"; "$SD/lv-suite-wait.sh" "$h" --timeout 30 >/dev/null 2>&1
"$REG" --tick >/dev/null; settle
assert_eq "the next tick takes the request, --no-reuse and all" "$((before + 2)):green:no" \
  "$(runs):$(field LAST_RESULT):$([ -f "$ST/requested" ] && echo yes || echo no)"

printf 'SUITE_LABEL=ghost\nSUITE_PID=%s\n' "$$" > .claude/orchestrator/logs/suite-ghost-1.log.meta
out=$("$REG" 2>&1); rc=$?; settle
assert_eq "a killed suite's leftover receipt is not a running one" 0 "$rc"
assert_eq "a tree already measured reuses its receipt" $((before + 2)) "$(runs)"

hang; "$REG" --no-reuse >/dev/null; wait_runs $((before + 3))
out=$("$REG" --no-reuse 2>&1); rc=$?
assert_eq "a second regression is not started beside the first" "0:$((before + 3))" "$rc:$(runs)"
has "and says so" "$out" "already running"
kill -9 "$(cat "$ST/lock/pid")"; rm -f "$HANG"; sleep 1
assert_eq "a killed run reads as died, and does not hold the lock" "died:no" "$(field LAST_RESULT):$(field RUNNING)"
"$REG" >/dev/null; n=0; while [ "$(field LAST_RESULT)" != green ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n+1)); done
assert_eq "and the next one runs" green "$(field LAST_RESULT)"
settle

section "The worktree is this script's own or it is left alone"
ship four
git -C release-branches/regress checkout -q -b by-hand; echo mine > release-branches/regress/mine.txt
"$REG" >/dev/null 2>&1; settle
assert_eq "one somebody put on a branch is not touched" "error:mine" \
  "$(field LAST_RESULT):$(cat release-branches/regress/mine.txt)"
git worktree remove --force release-branches/regress; git branch -qD by-hand
mkdir -p release-branches/regress; echo dirty >> app.txt
"$REG" >/dev/null 2>&1; settle
assert_eq "a plain directory there never resets the develop checkout" "error:dirty" "$(field LAST_RESULT):$(tail -1 app.txt)"
git checkout -q -- app.txt; rmdir release-branches/regress

section "Red blocks deploys and files a bug; only green lifts it"
git worktree prune; cfg pre-launch relaxed; git add -A; git commit -qm cfg
"$REG" --no-reuse >/dev/null; settle
git branch -f main HEAD; green=$(git rev-parse origin/release)
LD() { "$SD/lv-list-deploy.sh" 2>/dev/null || echo none; }
bugs() { ls -d bugs/open/*regression-red* 2>/dev/null | wc -l | tr -d ' '; }
redbug() { cut -f4 "$ST/red"; }
ship five; git branch -f release origin/release
assert_eq "a tip with no verdict yet can deploy" "0:DEPLOY" "$("$REG" --gate >/dev/null; echo $?):$(LD)"
b0=$(bugs)
printf '[xUnit.net 00:00:01.20]     App.Tests.One(x: 1) [FAIL]\n  Failed App.Tests.One(x: 1) [12 ms]\n  Failed App.Tests.Two [3 ms]\n' > "$FAILFLAG"
"$REG" --no-reuse >/dev/null; settle
B1=$(redbug); md=$(cat bugs/open/"$B1"-*/bug.md)
assert_eq "red files one bug and withholds DEPLOY" "$((b0 + 1)):none" "$(bugs):$(LD)"
has "it names each failing test once" "$(printf '%s\n' "$md" | grep -A3 '^## Actual' | tr '\n' '|')" '2 failing:\|- App.Tests.One\(x: 1\)\|- App.Tests.Two\|'
has "and the commits since the last green run" "$md" "^${green:0:9}\.\.$(git rev-parse --short=9 origin/release) "
has "naming them" "$md" '^- [0-9a-f]+ five$'
assert_eq "committed on develop" "" "$(git status --porcelain bugs)"
has "--gate says why" "$("$REG" --gate)" "went red on release .*$B1"
has "a sweep puts the wait on the record" "$("$SD/lv-orchestrate.sh" --sweep >/dev/null 2>&1; cat .claude/orchestrator/events.log)" "deploys wait: .*$B1"
"$REG" >/dev/null; settle
assert_eq "a re-run with the bug still open files no second one" "$((b0 + 1)):$B1" "$(bugs):$(redbug)"
ship six; git branch -f release origin/release
assert_eq "a new commit on release does not lift the block" none "$(LD)"
echo '  Failed App.Tests.Three [3 ms]' >> "$FAILFLAG"
"$REG" >/dev/null; settle; B2=$(redbug)
assert_eq "a newly failing test is filed, alone" "$((b0 + 2)):1" "$(bugs):$(grep -c '^- App.Tests' bugs/open/"$B2"-*/bug.md)"
mkdir -p bugs/closed; git mv bugs/open/"$B1"-* bugs/closed/; git commit -qm "close $B1"
"$REG" >/dev/null; settle
assert_eq "a test still red after its bug closed is filed again" "2 failing:" "$(grep 'failing:' bugs/open/"$(redbug)"-*/bug.md)"
cfg pre-launch relaxed 'regression:
  onRed: file-only'
assert_eq "file-only lets deploys go on" DEPLOY "$(LD)"
cfg governed relaxed
assert_eq "so does going live, where deploy runs the suite itself" DEPLOY "$(LD)"
cfg pre-launch relaxed 'e2ePrereqs:
  - "issuer:false"'
n=$(runs); b=$(bugs); "$REG" >/dev/null; settle
assert_eq "a prerequisite that is down runs nothing, files nothing and keeps the block" "$n:$b:error:none" "$(runs):$(bugs):$(field LAST_RESULT):$(LD)"
cfg pre-launch relaxed "e2ePrereqs:
  - \"issuer:[ \$(wc -l < $RUNS) -le $n ]\""
"$REG" >/dev/null; settle
assert_eq "one that goes down mid-run makes a red inconclusive" "$((n + 1)):$b:inconclusive" "$(runs):$(bugs):$(field LAST_RESULT)"
cfg pre-launch relaxed; rm -f "$FAILFLAG"; n=$(runs)
"$REG" >/dev/null; settle
assert_eq "green lifts it" "$((n + 1)):green:DEPLOY:no" "$(runs):$(field LAST_RESULT):$(LD):$(field BLOCKS_DEPLOY)"
touch "$FAILFLAG"; "$REG" --no-reuse >/dev/null; settle; rm -f "$FAILFLAG"; n=$(runs)
assert_eq "a red with no test named still files a bug" yes "$([ -n "$(redbug)" ] && echo yes)"
"$REG" >/dev/null; settle
assert_eq "a red tip is really run again, not passed on its older receipt" "$((n + 1)):green" "$(runs):$(field LAST_RESULT)"

section "Release and deploy run a smoke test under relaxed"
stage() { "$SD/lv-suite-run.sh" --label "$1" --build --reuse-stage "$1" ${2:-} 2>/dev/null; }
git add -A; git commit -qm smoke -q --allow-empty; n=$(runs)
out=$(stage release)
assert_eq "no smoke_command: the build alone" "$n:1" "$(runs):$(printf '%s' "$out" | grep -c '^SUITE_CMD=true # no smoke_command')"
cfg pre-launch relaxed "smoke_command: \"echo smoked >> $TEST_DIR/smoke\""; git add -A; git commit -qm smoke2
h=$(stage deploy --detach | sed -n 's/^SUITE_HANDLE=//p')
"$SD/lv-suite-wait.sh" "$h" --timeout 30 >/dev/null 2>&1; rc=$?
assert_eq "smoke_command runs, detached too, and no suite does" "0:smoked:$n:smoke" "$rc:$(cat "$TEST_DIR/smoke"):$(runs):$(sed -n 's/^SUITE_SCOPE=//p' "$h.meta")"
"$SD/lv-suite-receipts.sh" --for HEAD >/dev/null 2>&1; assert_eq "its receipt answers for the tip" 0 "$?"
cfg pre-launch strict
"$SD/lv-suite-receipts.sh" --for HEAD >/dev/null 2>&1; assert_eq "but not once the project is strict" 2 "$?"
stage deploy >/dev/null; assert_eq "where the stage runs the suite" $((n + 1)) "$(runs)"
cfg pre-launch relaxed

section "Going live: strict again, and a green regression owed first"
ready() { "$SD/lv-end-state.sh" --ready >/dev/null 2>&1; echo $?; }
owed() { "$SD/lv-end-state.sh" --count | sed -n 's/.*REGRESSION=//p'; }
drift() { "$SD/lv-profile.sh" --check | grep -c 'live_from: 2999-01-01 is set with testMode: relaxed'; }
ship seven
assert_eq "a tip with no verdict is not ready" "1:1" "$(ready):$(owed)"
has "and the review says what to run" "$("$SD/lv-end-state.sh")" '^4\. Full regression: OWED .*lv-regress\.sh'
assert_eq "with no live_from that is not drift" 0 "$(drift)"
cfg pre-launch relaxed '  live_from: 2999-01-01'
assert_eq "a live_from set without one is" 1 "$(drift)"
touch "$FAILFLAG"; "$REG" --no-reuse >/dev/null; settle; rm -f "$FAILFLAG"
assert_eq "a red tip is not ready" "1:1:1" "$(ready):$(owed):$(drift)"
has "and says so" "$("$SD/lv-end-state.sh" --ready)" 'RED on release'
"$REG" >/dev/null; settle
assert_eq "a green one is" "0:0:0" "$(ready):$(owed):$(drift)"
cfg pre-launch relaxed '  live_from: 2020-01-01'; git add -A; git commit -qm live; n=$(runs)
stage deploy >/dev/null
assert_eq "live_from reached: deploy runs the suite, the key still relaxed" $((n + 1)) "$(runs)"
ship eight
assert_eq "and what shipped under relaxed is still owed a run" 1 "$(ready)"
cfg governed strict
assert_eq "a strict project owes none" "0:0" "$(ready):$(owed)"
cfg pre-launch relaxed

section "The daemon's sweep starts it"
rm -rf "$ST"; before=$(runs)
out=$("$SD/lv-orchestrate.sh" --sweep --dry-run 2>&1)
has "a dry run says so" "$out" "would start the regression \(nightly\)"
assert_eq "and leaves no trace" "$before:no" "$(runs):$([ -e "$ST/slot" ] && echo yes || echo no)"
out=$("$SD/lv-orchestrate.sh" --sweep 2>&1); settle
has "a sweep starts it" "$out" "regression started \(nightly\)"
assert_eq "and it goes green" green "$(field LAST_RESULT)"
has "on the record" "$(cat .claude/orchestrator/events.log)" "regression.*green"
for off in "pre-launch strict" "governed relaxed"; do
  # shellcheck disable=SC2086
  cfg $off
  rm -rf "$ST"; before=$(runs)
  out=$("$SD/lv-orchestrate.sh" --sweep 2>&1); sleep 0.3
  assert_eq "$off: no schedule" "$before:0" "$(runs):$(printf '%s' "$out" | grep -c regression)"
done
"$REG" --no-reuse >/dev/null; settle
assert_eq "on demand works under strict" "$((before + 1)):green" "$(runs):$(field LAST_RESULT)"

section "Saved headless checks replay on the release tip (a client's LVI-066)"
cfg pre-launch relaxed "regression:
  headlessReplay: true"
cat > "$SD/lv-docker-up.sh" <<'STUB'
#!/usr/bin/env bash
echo "export FEATURE_PORT=7777"
STUB
printf '#!/usr/bin/env bash\nexit 0\n' > "$SD/lv-docker-down.sh"
cat > "$SD/lv-headless-eval.sh" <<'STUB'
#!/usr/bin/env bash
case "$1" in *:7777/*) ;; *) echo "ERROR wrong port: $1"; exit 2 ;; esac
case "$2" in true) echo "PASS true"; exit 0 ;; false) echo "FAIL false"; exit 1 ;; *) echo "ERROR selector gone"; exit 2 ;; esac
STUB
chmod +x "$SD/lv-docker-up.sh" "$SD/lv-docker-down.sh" "$SD/lv-headless-eval.sh"
mkdir -p plans/PLN-009-shipped/headless plans/PLN-010-open/headless
awk '/^<!-- Counter/ { print "| PLN-009 | shipped | complete | — | — | 2026-12-17 | 16.74.0 | — | — |"; print "| PLN-010 | open | testing | — | — | 2026-12-17 | 16.74.0 | — | — |" } { print }' plans/REGISTRY.md > plans/REGISTRY.md.new && mv plans/REGISTRY.md.new plans/REGISTRY.md
saved() {  # saved <plan-dir> <N> <expr> <verdict>
  printf '{\n  "criterion": %s,\n  "runner": "eval",\n  "args": ["http://localhost:5001/x", "%s", "[]"],\n  "account": "",\n  "build": "abc",\n  "verdict": "%s",\n  "output": "x"\n}\n' "$2" "$3" "$4" > "plans/$1/headless/c$2.json"
}
saved PLN-009-shipped 1 true PASS
saved PLN-009-shipped 2 false PASS
saved PLN-009-shipped 3 gone PASS
saved PLN-009-shipped 4 false FAIL
saved PLN-010-open 1 false PASS
cp plans/PLN-009-shipped/headless/c2.json "$TEST_DIR/c2.before"
git add -A; git commit -qm "headless checks"; ship nine
"$REG" --no-reuse >/dev/null; settle
st=$("$REG" --status)
has "a PASS check that now fails is a headless regression" "$st" "^REGRESS_HEADLESS_FAIL=headless regression PLN-009 #2$"
has "an ERROR on replay is stale, not a regression" "$st" "^REGRESS_HEADLESS_STALE=PLN-009 #3$"
has "only complete plans, only saved PASSes" "$st" "^REGRESS_HEADLESS_FAIL=[^;]*$"
"$REG" --gate >/dev/null; assert_eq "report only: it never blocks the gate" 0 "$?"
assert_eq "and the saved checks are not rewritten" "" "$(diff "$TEST_DIR/c2.before" plans/PLN-009-shipped/headless/c2.json)"
has "on the record" "$(cat .claude/orchestrator/events.log)" "headless replay: 1 pass, 1 fail, 1 stale"
cfg pre-launch relaxed

section "security.baseline runs the catalogue's checks on the release tip (a client's LVI-078)"
cfg pre-launch relaxed "security:
  baseline: [SEC-HEADERS, SEC-RATE, SEC-NOPE]"
cat > "$SD/lv-headless-http.sh" <<'STUB'
#!/usr/bin/env bash
case "$1" in http://localhost:7777/) ;; *) echo "ERROR wrong base: $1"; exit 2 ;; esac
echo "FAIL no Content-Security-Policy header"; exit 1
STUB
chmod +x "$SD/lv-headless-http.sh"
export LV_SECURITY_CATALOGUE="$REPO_ROOT/catalogue/security/web.md"
"$REG" --no-reuse >/dev/null; settle
st=$("$REG" --status)
has "a failing baseline check is reported" "$st" "^REGRESS_SECURITY_FAIL=security baseline SEC-HEADERS: no Content-Security-Policy header$"
has "a check with no configured path is stale, not failed" "$st" "^REGRESS_SECURITY_STALE=SEC-RATE not configured: \\{signin_path\\}; SEC-NOPE no such catalogue entry$"
"$REG" --gate >/dev/null; assert_eq "report only: it never blocks the gate" 0 "$?"
has "on the record" "$(cat .claude/orchestrator/events.log)" "security baseline: 0 pass, 1 fail, 2 stale"
unset LV_SECURITY_CATALOGUE
cfg pre-launch relaxed

echo ""
echo "regress: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
