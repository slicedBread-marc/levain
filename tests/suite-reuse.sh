#!/usr/bin/env bash
# suite-reuse.sh — lv-suite-run.sh's receipts and --reuse (LVI-035).
#
# A client with no testScopes ran its whole suite about six times per plan,
# three of them on the same commit. Every run now leaves a receipt keyed on the
# tree, the commands, the toolchain and the Levain version, and --reuse accepts
# a PASS receipt for exactly that key instead of running again. These tests
# count real runs through a counter file the test command appends to.
#
# Usage: ./tests/suite-reuse.sh

set -uo pipefail
export LV_OPERATOR_CONFIG=/dev/null   # this machine's own suite: settings add lines to the logs read here

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PASS=0
FAIL=0
TEST_DIR=$(mktemp -d)
# Suite slots are machine-wide (LVI-070); a test must never queue behind, or
# hold up, a real suite on this machine.
export XDG_CACHE_HOME="$TEST_DIR/xdg-cache"
trap 'rm -rf "$TEST_DIR"' EXIT

ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want [$2], got [$3]"; fi; }
# No pipe: grep -q leaves at the first match, and under pipefail the printf it
# cut off (a whole SKILL.md) turned a match into a miss.
has() { if grep -qE -- "$3" <<< "$2"; then ok "$1"; else bad "$1" "no /$3/ in: $2"; fi; }
hasnt() { if grep -qE -- "$3" <<< "$2"; then bad "$1" "unexpected /$3/ in: $2"; else ok "$1"; fi; }
section() { echo ""; echo "── $1"; }

SD="$TEST_DIR/scripts"
cp -R "${LV_TEST_SCRIPT_DIR:-$REPO_ROOT/scripts/v2.00}" "$SD"
RUN="$SD/lv-suite-run.sh"

R="$TEST_DIR/repo"
COUNT="$TEST_DIR/count"
TC="$TEST_DIR/toolchain"
FAILFLAG="$TEST_DIR/fail"
echo "sdk 10.0.100" > "$TC"
: > "$COUNT"

git init -q "$R"
cd "$R" || exit 1
git config user.email t@t.com; git config user.name T
printf '.claude/\n' > .gitignore
mkdir -p .claude; echo "14.40.0" > .claude/workflow-version

write_cfg() {
  cat > levain.yml <<EOF
build_command: "echo building"
test_command: "echo run >> $COUNT; [ ! -f $FAILFLAG ] && echo 5 total"
test_exclude_e2e: "${1:-}"
test_only_e2e: ""
suiteToolchain:
  - "cat $TC"
suiteKeyEnv:
  - SUITE_SECRET
${2:-}
EOF
}
write_cfg
echo "code v1" > app.txt
git add -A && git commit -q -m base

runs() { wc -l < "$COUNT" | tr -d ' '; }
result_of() { printf '%s' "$1" | sed -n 's/^SUITE_RESULT=//p' | tail -1; }
export SUITE_SECRET="hunter2-value"

# ═══════════════════════════════════════════════════════════════════════
section "A pass is reused for the identical tree, command and toolchain"

out=$("$RUN" --label implement --build --exclude-e2e 2>&1); rc=$?
assert_eq "the first run runs" "0:1" "$rc:$(runs)"
log=$(printf '%s' "$out" | sed -n 's/^SUITE_LOG=//p' | tail -1)
assert_eq "an inline run leaves a receipt" "true" "$([ -f "$log.meta" ] && [ -f "$log.status" ] && echo true || echo false)"
has "keyed on the tree" "$(cat "$log.meta")" "^SUITE_TREE=$(git rev-parse 'HEAD^{tree}')$"
has "with the toolchain it ran under" "$(cat "$log.meta")" "^SUITE_TOOLCHAIN=.*sdk 10.0.100"
has "and is a full-suite run when test_exclude_e2e is empty" "$(cat "$log.meta")" "^SUITE_SCOPE=full$"
hasnt "a suiteKeyEnv value never reaches the receipt" "$(cat "$log.meta" "$log.status" "$log")" "hunter2"

out=$("$RUN" --label verify --build --exclude-e2e --reuse 2>&1); rc=$?
assert_eq "verify on the same tree reuses it and runs nothing" "0:1" "$rc:$(runs)"
has "and says it was reused, naming the original log" "$(result_of "$out")" "^pass \(reused .*suite-implement-"
has "with the original log beside it" "$out" "^SUITE_REUSED_FROM=.*suite-implement-"

out=$("$RUN" --label test --reuse 2>&1); rc=$?
assert_eq "a build+suite pass also vouches for the suite alone" "0:1" "$rc:$(runs)"

out=$("$RUN" --label nobuild 2>&1)
git commit -q --allow-empty -m "a merge that changes no file"
out=$("$RUN" --label post-merge --build --reuse 2>&1); rc=$?
assert_eq "a new commit with an identical tree still reuses" "0:2" "$rc:$(runs)"

out=$("$RUN" --label again --build --reuse 2>&1)
assert_eq "a reused receipt is never itself reused (the original is)" "2" "$(runs)"
has "it still points at the run that measured the code" "$out" "^SUITE_REUSED_FROM=.*suite-implement-"

# ═══════════════════════════════════════════════════════════════════════
section "Anything outside the key forces a real run"

echo "code v2" > app.txt
out=$("$RUN" --label t --build --reuse 2>&1)
assert_eq "an uncommitted edit runs the suite" "3" "$(runs)"
has "and says why" "$out" "uncommitted or untracked"
git checkout -q app.txt

echo scratch > untracked.txt
out=$("$RUN" --label t --build --reuse 2>&1)
assert_eq "an untracked file runs the suite (it is outside the tree hash)" "4" "$(runs)"
rm -f untracked.txt

echo "code v2" > app.txt; git commit -qam v2
out=$("$RUN" --label t --build --reuse 2>&1)
assert_eq "a changed tree runs the suite" "5" "$(runs)"
"$RUN" --label t --build --reuse >/dev/null 2>&1
assert_eq "and then is reusable itself" "5" "$(runs)"

echo "sdk 10.0.200" > "$TC"
"$RUN" --label t --build --reuse >/dev/null 2>&1
assert_eq "an SDK upgrade with no code change runs the suite" "6" "$(runs)"

SUITE_SECRET="rotated" "$RUN" --label t --build --reuse >/dev/null 2>&1
assert_eq "a changed suiteKeyEnv value runs the suite" "7" "$(runs)"
"$RUN" --label t --build --reuse >/dev/null 2>&1
assert_eq "(and the original value's receipt is still good)" "7" "$(runs)"

echo "14.41.0" > .claude/workflow-version
"$RUN" --label t --build --reuse >/dev/null 2>&1
assert_eq "a different Levain version alone reuses the pass (LVI-059)" "7" "$(runs)"
echo "# runner changed" >> "$SD/lv-suite-run.sh"
"$RUN" --label t --build --reuse >/dev/null 2>&1
assert_eq "a changed lv-suite-run.sh runs the suite" "8" "$(runs)"

"$RUN" --label t --build --reuse --no-reuse >/dev/null 2>&1
assert_eq "--no-reuse runs the suite" "9" "$(runs)"
LV_SUITE_REUSE=0 "$RUN" --label t --build --reuse >/dev/null 2>&1
assert_eq "LV_SUITE_REUSE=0 runs the suite" "10" "$(runs)"

"$RUN" --label t --reuse --extra-args "--filter X" >/dev/null 2>&1
assert_eq "a filtered request does not reuse a full pass" "11" "$(runs)"

# A filtered run is never a full-suite receipt.
write_cfg "--exclude E2E"; git commit -qam "exclude e2e"
"$RUN" --label verify --build --exclude-e2e >/dev/null 2>&1
assert_eq "(a filtered verify run)" "12" "$(runs)"
out=$("$RUN" --label post-merge --build --reuse 2>&1)
assert_eq "does not stand in for the full suite" "13" "$(runs)"
"$RUN" --label verify --build --exclude-e2e --reuse >/dev/null 2>&1
assert_eq "but does for the same filtered request" "13" "$(runs)"

# ═══════════════════════════════════════════════════════════════════════
section "Only a clean pass is reusable"

echo "code v3" > app.txt; git commit -qam v3
touch "$FAILFLAG"
out=$("$RUN" --label t --build 2>&1); rc=$?
assert_eq "(a failing run)" "1:14" "$rc:$(runs)"
rm -f "$FAILFLAG"
out=$("$RUN" --label t --build --reuse 2>&1); rc=$?
assert_eq "a fail is never reused — the suite runs again" "0:15" "$rc:$(runs)"

# A suite that writes un-ignored output leaves a receipt nobody can reuse.
write_cfg "" ""
sed -i.bak 's|^test_command: .*|test_command: "echo run >> '"$COUNT"'; echo out > TestResults.txt"|' levain.yml && rm -f levain.yml.bak
git commit -qam "dirtying suite"
out=$("$RUN" --label t --build 2>&1)
has "a run that dirties its tree says its receipt is not reusable" "$out" "not reusable.*tree changed"
has "naming what it wrote" "$out" "TestResults.txt"
rm -f TestResults.txt
"$RUN" --label t --build --reuse >/dev/null 2>&1
assert_eq "and it is not reused" "17" "$(runs)"
rm -f TestResults.txt
write_cfg; git commit -qam "back"

# ═══════════════════════════════════════════════════════════════════════
section "Release and deploy reuse only what suiteReuse allows"

"$RUN" --label release --build >/dev/null 2>&1      # 18
"$RUN" --label release --build --reuse-stage release >/dev/null 2>&1
assert_eq "release reuses by default" "18" "$(runs)"
out=$("$RUN" --label deploy --build --reuse-stage deploy 2>&1)
assert_eq "so does deploy, on the tree release passed (LVI-071)" "18" "$(runs)"
has "and says the tree matches that release pass" "$out" "Deploy: tree matches release pass .*suite-release-"
echo "main only" > main-only.txt; git add main-only.txt; git commit -qm "main differs"
out=$("$RUN" --label deploy --build --reuse-stage deploy 2>&1)
assert_eq "a deploy on a differing tree runs the suite" "19" "$(runs)"
has "and says why it could not reuse" "$out" "Deploy: tree does not match release pass .*main's tree"
git rm -q main-only.txt; git commit -qm "back to release's tree"

write_cfg "" "suiteReuse: release"; git commit -qam release-reuse
"$RUN" --label t --build >/dev/null 2>&1            # 20
out=$("$RUN" --label deploy --build --reuse-stage deploy 2>&1)
assert_eq "suiteReuse: release opts deploy out" "21" "$(runs)"
has "and says so" "$out" "Deploy: suiteReuse: release"

write_cfg "" "suiteReuse: deploy"; git commit -qam deploy-reuse
"$RUN" --label t --build >/dev/null 2>&1            # 22
"$RUN" --label deploy --build --reuse-stage deploy >/dev/null 2>&1
assert_eq "suiteReuse: deploy lets deploy reuse" "22" "$(runs)"

write_cfg "" "suiteReuse: none"; git commit -qam none-reuse
"$RUN" --label t --build >/dev/null 2>&1            # 23
"$RUN" --label release --build --reuse-stage release >/dev/null 2>&1
assert_eq "suiteReuse: none makes release run" "24" "$(runs)"

# ═══════════════════════════════════════════════════════════════════════
section "Detached runs leave the same receipt, and a detached reuse is waited for"

write_cfg; git commit -qam detached
out=$("$RUN" --label release --build --detach 2>&1)
h=$(printf '%s' "$out" | sed -n 's/^SUITE_HANDLE=//p')
"$SD/lv-suite-wait.sh" "$h" --timeout 30 >/dev/null 2>&1
assert_eq "(the detached run passed)" "0:25" "$?:$(runs)"
out=$("$RUN" --label deploy --build --detach --reuse 2>&1)
h=$(printf '%s' "$out" | sed -n 's/^SUITE_HANDLE=//p')
w=$("$SD/lv-suite-wait.sh" "$h" --timeout 30 2>&1); rc=$?
assert_eq "a detached reuse is collected by lv-suite-wait.sh as a pass" "0:25" "$rc:$(runs)"
has "labelled as reused" "$w" "^SUITE_RESULT=pass \(reused "

ab=$("$SD/lv-suite-receipts.sh" --abandoned --min-age 0 2>/dev/null || true)
hasnt "an inline run is never listed as abandoned" "$ab" "suite-(implement|verify|t)-"

# ═══════════════════════════════════════════════════════════════════════
section "lv-suite-wait.sh bounds a call by wall clock, not sleep count (LVI-043)"
# A client's Mac idle-slept mid-wait; sleep does not advance while the host is
# asleep, so a --timeout 200 call counting 5s iterations ran past the 600s cap.
# Here the clock jumps 300s per read, as it would across a sleep, and sleep is
# a no-op that counts itself. A wall-clock slice ends after a pass or two.
FB="$TEST_DIR/fakebin"; mkdir -p "$FB"; CLK="$TEST_DIR/clock"; SLEEPS="$TEST_DIR/sleeps"
echo 1000000 > "$CLK"; : > "$SLEEPS"
REAL_DATE=$(command -v date)
cat > "$FB/date" <<FAKE
#!/usr/bin/env bash
if [ "\$*" = "+%s" ]; then n=\$(cat "$CLK"); echo \$((n + 300)) > "$CLK"; echo "\$n"; else exec "$REAL_DATE" "\$@"; fi
FAKE
printf '#!/usr/bin/env bash\necho s >> "%s"\n' "$SLEEPS" > "$FB/sleep"
chmod +x "$FB/date" "$FB/sleep"
pending="$TEST_DIR/pending.log"; echo "running" > "$pending"
w=$(PATH="$FB:$PATH" LV_SUITE_WAIT_NO_CAFFEINATE=1 "$SD/lv-suite-wait.sh" "$pending" --timeout 540 2>&1); rc=$?
assert_eq "an unfinished suite still exits 3" "3" "$rc"
n=$(wc -l < "$SLEEPS" | tr -d ' ')
if [ "$n" -le 2 ]; then ok "the slice ends on the clock ($n sleeps), not after 108 counted iterations"; else bad "the slice ends on the clock" "slept $n times"; fi
has "…and reports wall-clock seconds waited" "$w" "SUITE_RESULT=running \(600s waited"

# ═══════════════════════════════════════════════════════════════════════
section "A run that executes no test is never a pass (eleven client LVIs)"

R2="$TEST_DIR/repo2"
git init -q "$R2"
cd "$R2" || exit 1
git config user.email t@t.com; git config user.name T
printf '.claude/\n' > .gitignore
mkdir -p .claude; echo "14.40.0" > .claude/workflow-version
cat > t.sh <<'SH'
#!/bin/sh
case "$*" in
  *E2E*|*Nope*) echo "No test matches the given testcase filter $*"; exit 0 ;;
  *banner*) echo "A total of 1 test files matched the specified pattern."; exit 0 ;;
  *cutshort*) echo "A total of 1 test files matched the specified pattern."
              echo "[xUnit.net 00:05:00.01]     T.A.One [FAIL]"
              echo "[xUnit.net 00:05:00.02]     T.A.Two [FAIL]"
              echo "  Failed T.A.One [5 m]"; exit 0 ;;
  *redsum*) echo "  Failed T.B.One [12 ms]"; echo "Failed!  - Failed: 1, Passed: 4"; exit 1 ;;
esac
echo "Passed!  - Failed: 0, Passed: 5"
SH
chmod +x t.sh
printf 'test_command: "./t.sh"\ntest_only_e2e: "--filter E2E"\n' > levain.yml
git add -A && git commit -q -m base

out=$("$RUN" --label t --only-e2e --extra-args "" --no-reuse 2>&1); rc=$?
assert_eq "an empty plan scope on a project with no E2E tests passes" 0 "$rc"
has "…on the full suite it ran instead" "$out" "^SUITE_CMD=\./t\.sh$"
# "None" in the plan's section is no scope, however it is written (a client's
# LVI-054, LVI-065).
i=0
for body in "None. No page or flow changes except the footer's text." "None: T603 runs the panel" "_Optional. List e2e paths._" "- N/A"; do
  i=$((i + 1)); printf '# P\n\n## E2E Scope\n%s\n\n## Next\nx\n' "$body" > "$TEST_DIR/plan$i.md"
  has "no scope: $body" "$("$RUN" --label t --only-e2e --e2e-scope-from "$TEST_DIR/plan$i.md" --no-reuse 2>&1)" "^SUITE_CMD=\./t\.sh$"
done
has "…nor when passed as text" "$("$RUN" --label t --only-e2e --extra-args "None. In the unit project." --no-reuse 2>&1)" "^SUITE_CMD=\./t\.sh$"
printf '## E2E Scope\n  tests/None/a.spec.ts\ntests/b.spec.ts\n## Next\n' > "$TEST_DIR/plan.md"
has "a real scope is passed on" "$("$RUN" --label t --only-e2e --e2e-scope-from "$TEST_DIR/plan.md" --no-reuse 2>&1)" "^SUITE_CMD=\./t\.sh .*tests/None/a\.spec\.ts tests/b\.spec\.ts"
"$RUN" --label t --only-e2e --e2e-scope-from "$TEST_DIR/nope.md" >/dev/null 2>&1; assert_eq "a plan that is not there is an error" 2 "$?"
log=$(printf '%s' "$out" | sed -n 's/^SUITE_LOG=//p' | tail -1)
has "…and the log says why" "$(cat "$log")" "running the full suite instead"
has "…with real results" "$(cat "$log")" "Passed: 5"

# LVI-069: the log's head said "not a full-suite run" over 974 passed tests,
# and the receipt said filtered, so nothing downstream could use the pass.
has "…whose header says the full suite may follow" "$(head -6 "$log")" "scope: +FILTERED — if this matches no test, the full suite runs"
hasnt "…and never that this is not a full-suite run" "$(cat "$log")" "not a full-suite run"
has "…and whose second run states its own scope" "$(cat "$log")" "scope: +FULL"
assert_eq "…with a receipt that says full, once" "SUITE_SCOPE=full" "$(grep '^SUITE_SCOPE=' "$log.meta")"
"$SD/lv-suite-receipts.sh" --for HEAD >/dev/null 2>&1; rc=$?
assert_eq "…which lv-suite-receipts.sh --for finds" 0 "$rc"
out=$("$RUN" --label t --reuse 2>&1)
has "…a later full-suite request reuses" "$(result_of "$out")" "^pass \(reused "
out=$("$RUN" --label t --only-e2e --reuse 2>&1)
has "…and so does the same request again" "$(result_of "$out")" "^pass \(reused "
log=$(printf '%s' "$out" | sed -n 's/^SUITE_LOG=//p' | tail -1)
assert_eq "…recorded as the full run it reuses" "full" "$(sed -n 's/^SUITE_SCOPE=//p' "$log.meta")"
git commit -q --allow-empty -m detached; echo x > d.txt; git add d.txt; git commit -qm "new tree"
h=$("$RUN" --label t --only-e2e --extra-args "" --detach 2>/dev/null | sed -n 's/^SUITE_HANDLE=//p')
LV_SUITE_WAIT_NO_CAFFEINATE=1 "$SD/lv-suite-wait.sh" "$h" --timeout 60 >/dev/null 2>&1; rc=$?
assert_eq "a detached run's receipt says full too" "0:full" "$rc:$(sed -n 's/^SUITE_SCOPE=//p' "$h.meta")"
out=$("$RUN" --label t --reuse 2>&1)
has "…and is reused by a full-suite request" "$(result_of "$out")" "^pass \(reused "

out=$("$RUN" --label t --only-e2e --extra-args "Nope" --no-reuse 2>&1); rc=$?
assert_eq "a plan scope that matches nothing fails" 1 "$rc"
has "…and says no test ran" "$(result_of "$out")" "^fail \(no tests ran"
log=$(printf '%s' "$out" | sed -n 's/^SUITE_LOG=//p' | tail -1)
has "…under a header that promises no full suite" "$(cat "$log")" "scope: +FILTERED — not a full-suite run"
assert_eq "…and its receipt stays filtered" "SUITE_SCOPE=filtered" "$(grep '^SUITE_SCOPE=' "$log.meta")"
hasnt "…which is a verdict, not inconclusive" "$(cat "$log.status")" "SUITE_INCONCLUSIVE"

printf 'test_command: "./t.sh banner"\n' > levain.yml && git commit -qam banner
out=$("$RUN" --label t --no-reuse 2>&1); rc=$?
assert_eq "a test banner with no result summary is not a pass" 1 "$rc"
has "…it is an inconclusive fail, not 'no tests ran' (LVI-010)" "$(result_of "$out")" "^fail \(inconclusive"
log=$(printf '%s' "$out" | sed -n 's/^SUITE_LOG=//p' | tail -1)
has "…and its status says so" "$(cat "$log.status")" "^SUITE_INCONCLUSIVE=1$"
git branch -q release 2>/dev/null || true
"$SD/lv-deploy-suite-memo.sh" --fail "no result" --log "$log" >/dev/null 2>&1; rc=$?
assert_eq "…which the deploy memo refuses to record as red" "3:no" \
  "$rc:$([ -f .claude/orchestrator/deploy-suite-failed ] && echo yes || echo no)"

printf 'test_command: "./t.sh cutshort"\n' > levain.yml && git commit -qam cutshort
out=$("$RUN" --label t --no-reuse 2>&1); rc=$?
assert_eq "failed tests in a run cut short before its summary fail (LVI-045/047)" 1 "$rc"
has "…with their count, not 'no tests ran'" "$(result_of "$out")" "^fail \(2 failed test\(s\) — exit 0"

printf 'test_command: "./t.sh redsum"\n' > levain.yml && git commit -qam redsum
out=$("$RUN" --label t --no-reuse 2>&1); rc=$?
assert_eq "a red run with a summary fails" 1 "$rc"
has "…and carries the count" "$(result_of "$out")" "^fail \(1 failed test\(s\), exit 1\)"
log=$(printf '%s' "$out" | sed -n 's/^SUITE_LOG=//p' | tail -1)
"$SD/lv-deploy-suite-memo.sh" --fail "T.B.One, 1 of 5" --log "$log" >/dev/null 2>&1; rc=$?
assert_eq "…and a real red run is recorded by the deploy memo" 0 "$rc"

# ═══════════════════════════════════════════════════════════════════════
section "A filter over a solution may match nothing in some of its projects"

cat > t.sh <<'SH'
#!/bin/sh
case "$*" in
  *mixed*) echo "No test matches the given testcase filter in B.dll"; echo "Passed!  - Failed: 0, Passed: 3" ;;
  *mtpzero*) echo "Test run summary: Zero tests ran"; echo "  total: 0" ;;
esac
SH
printf 'test_command: "./t.sh"\n' > levain.yml; git add -A; git commit -qm mixed
"$RUN" --label t --extra-args mixed >/dev/null 2>&1
assert_eq "one project with no match beside one that ran tests is a pass" 0 "$?"
"$RUN" --label t --extra-args mtpzero >/dev/null 2>&1
assert_eq "MTP's 'Zero tests ran' with exit 8 ignored is not" 1 "$?"

# ═══════════════════════════════════════════════════════════════════════
section "dotnet test: an E2E Scope of .cs paths runs as their classes (a client's LVI-006, LVI-008)"

# A stand-in dotnet that answers as MSBuild does to a second positional.
mkdir -p fakebin
cat > fakebin/dotnet <<'SH'
#!/bin/sh
shift   # test
for a in "$@"; do case "$a" in *.cs|*/) echo "MSBUILD : error MSB1008: Only one project can be specified."; exit 1 ;; esac; done
echo "ARGS: $*"
case "$*" in *FeedbackScreenTests*) echo "Passed!  - Failed: 0, Passed: 2" ;; *) echo "No test matches the given testcase filter" ;; esac
SH
chmod +x fakebin/dotnet
printf 'test_command: "dotnet test S.slnx"
test_filter_flag: "--filter"
test_only_e2e: ""
' > levain.yml; git add -A; git commit -qm dotnet
dn() { PATH="$PWD/fakebin:$PATH" "$RUN" --label t --only-e2e --extra-args "$1" --no-reuse 2>&1; }
out=$(dn "tests/App.Tests/Browser/FeedbackScreenTests.cs"); rc=$?
assert_eq "a .cs path is not handed to MSBuild as a second project" 0 "$rc"
has "…it runs as a filter on the class the file is named for" "$out" "^SUITE_CMD=dotnet test S\.slnx --filter 'FullyQualifiedName~FeedbackScreenTests'$"
has "…and passes on the tests that ran" "$(result_of "$out")" "^pass"
out=$(dn "tests/A/FeedbackScreenTests.cs tests/B/OtherTests.cs")
has "two files are one filter, ORed" "$out" "FullyQualifiedName~FeedbackScreenTests\|FullyQualifiedName~OtherTests'$"
out=$(dn "tests/A/Missing.cs"); rc=$?
assert_eq "a file whose class matches nothing fails" 1 "$rc"
has "…as no tests ran, not as MSBuild's error" "$(result_of "$out")" "^fail \(no tests ran"
out=$(dn "--filter FullyQualifiedName~FeedbackScreenTests")
has "a scope that is already a filter is left as written" "$out" "^SUITE_CMD=dotnet test S\.slnx --filter FullyQualifiedName~FeedbackScreenTests$"
# A directory, a glob and a .csproj are paths to MSBuild too (a client's LVI-010).
mkdir -p tests/App.Tests/Browser/Deep tests/App.Tests/Empty
printf 'namespace A;\npublic sealed class FeedbackScreenTests : Base\n{\n}\n' > tests/App.Tests/Browser/Screens.cs
printf 'namespace A;\npublic partial class MapTests { }\n' > tests/App.Tests/Browser/Deep/MapTests.One.cs
printf 'namespace A;\npublic partial class MapTests { }\n' > tests/App.Tests/Browser/Deep/MapTests.Two.cs
echo x > tests/App.Tests/Empty/readme.txt; echo '<Project/>' > tests/App.Tests/App.Tests.csproj
git add -A; git commit -qm browser
both="^SUITE_CMD=dotnet test S\.slnx --filter 'FullyQualifiedName~MapTests\|FullyQualifiedName~FeedbackScreenTests'$"
out=$(dn "tests/App.Tests/Browser/"); rc=$?
assert_eq "a directory scope runs" 0 "$rc"
has "…as the classes declared under it, each once" "$out" "$both"
out=$(dn "tests/App.Tests/Browser"); has "…with or without the slash" "$out" "$both"
out=$(dn "tests/**/*.cs"); has "a glob runs the classes it matches" "$out" "$both"
out=$(dn "tests/App.Tests/App.Tests.csproj"); has "a .csproj runs its project's classes" "$out" "$both"
out=$(dn "tests/App.Tests/Empty/"); rc=$?
assert_eq "a path with no C# file fails" 1 "$rc"
has "…naming the scope" "$(result_of "$out")" "^fail \(E2E Scope 'tests/App\.Tests/Empty/' matches no C# file"
hasnt "…without handing it to dotnet" "$out" "^ARGS:|MSB1008"
h=$(PATH="$PWD/fakebin:$PATH" "$RUN" --label t --only-e2e --extra-args "tests/App.Tests/Empty/" --detach 2>/dev/null | sed -n 's/^SUITE_HANDLE=//p')
for _ in $(seq 1 50); do [ -f "$h.status" ] && break; sleep 0.2; done
has "…and the same from a detached run" "$(cat "$h.status" 2>/dev/null)" "^SUITE_RESULT=fail \(E2E Scope 'tests/App"
printf 'test_command: "dotnet test S.slnx"
testFilterStyle: mtp
' > levain.yml; git commit -qam mtp
out=$(dn "tests/A/FeedbackScreenTests.cs")
has "testFilterStyle mtp: --filter-class, with exit 8 ignored" "$out" "^SUITE_CMD=dotnet test S\.slnx --filter-class '\*FeedbackScreenTests\*' --ignore-exit-code 8$"
printf 'test_command: "./t.sh"
test_only_e2e: ""
' > levain.yml; git commit -qam notdotnet
cat > t.sh <<'SH'
#!/bin/sh
echo "Passed!  - Failed: 0, Passed: 1"
SH
out=$("$RUN" --label t --only-e2e --extra-args "tests/A/Foo.cs" --no-reuse 2>&1)
has "a runner that is not dotnet test gets the path as written" "$out" "^SUITE_CMD=\./t\.sh tests/A/Foo\.cs$"

section "node --test: a name pattern that matches nothing reports each file as a pass (a client's LVI-069, LVI-073)"

# Node's own output, recorded: spec (a pipe's default since 23) and tap (before).
cat > t.sh <<'SH'
#!/bin/sh
sum() { printf "$1 tests $2\n$1 suites 0\n$1 pass $2\n$1 fail 0\n$1 skipped ${3:-0}\n$1 todo 0\n"; }
case "$*" in
  *files*)   printf '✔ tests/a.test.ts (284.1ms)\n✔ tests/b.test.ts (213.7ms)\n'; sum ℹ 2 ;;
  *single*)  printf '✔ tests/family-race.test.ts (102.186042ms)\n'; sum ℹ 1 ;;   # LVI-073, recorded
  *partly*)  printf '✔ tests/a.test.ts (68.3ms)\n✔ E2E b (0.3ms)\n'; sum ℹ 2 ;;
  *nested*)  printf '▶ group\n  ✔ E2E x (0.4ms)\n✔ group (0.9ms)\n✔ a.test.ts (3ms)\n'; sum ℹ 1 ;;
  *named*)   printf '✔ E2E loads app.js (0.3ms)\n'; sum ℹ 1 ;;
  *tapzero*) printf 'TAP version 13\n1..0\n# Subtest: a.test.ts\nok 1 - a.test.ts\n1..1\n'; sum '#' 1 ;;
  *tapone*)  printf 'TAP version 13\n# Subtest: E2E b\nok 1 - E2E b\n1..1\n'; sum '#' 1 ;;
  *skipped*) printf 'ok 1 - T1 # SKIP test name does not match pattern\n'; sum '#' 1 1 ;;
  *)         printf '✔ tests/a.test.ts (9ms)\n'; sum ℹ 1 ;;
esac
SH
printf 'test_command: "./t.sh"\ntest_only_e2e: "--test-name-pattern E2E"\n' > levain.yml; git add -A; git commit -qm node
node_run() { result_of "$("$RUN" --label t --only-e2e --extra-args "$1" --no-reuse 2>&1)"; }
for c in files single tapzero skipped; do has "$c: no test ran" "$(node_run "$c")" "^fail \(no tests ran"; done
for c in partly nested named tapone; do has "$c: a test ran" "$(node_run "$c")" "^pass"; done
out=$("$RUN" --label t --only-e2e --no-reuse 2>&1)
has "no plan scope: the full suite runs instead, where a plain script file is a pass" "$out" "^SUITE_CMD=\./t\.sh$"
has "…and it passes" "$(result_of "$out")" "^pass"

# ═══════════════════════════════════════════════════════════════════════
section "node --test: a cancelled test is not a pass, even at exit 0 (a client's LVI-071)"

# The tail of the client's log, recorded: a file whose promise never settled.
cat > t.sh <<'SH'
#!/bin/sh
p=ℹ; case "$*" in *tap*) p='#' ;; esac
printf '✔ T398: the strip is drag-resizable (0.27ms)\n'
printf "$p tests 942\n$p suites 1\n$p pass 941\n$p fail 0\n$p cancelled 1\n$p skipped 0\n$p todo 0\n"
printf '\n✖ failing tests:\n\ntest at tests/family-race.test.ts:1:1\n✖ tests/family-race.test.ts (1815174.6ms)\n'
printf "  'Promise resolution is still pending but the event loop has already resolved'\n"
SH
printf 'test_command: "./t.sh"\n' > levain.yml; git add -A; git commit -qm cancelled
out=$("$RUN" --label t --no-reuse 2>&1); rc=$?
assert_eq "one cancelled test, exit 0: the run fails" 1 "$rc"
has "…and says the runner's summary counted it" "$(result_of "$out")" "^fail \(1 failed or cancelled test\(s\)"
out=$("$RUN" --label t --reuse 2>&1)
hasnt "…and --reuse never hands it back as a pass" "$out" "SUITE_RESULT=pass"
out=$("$RUN" --label t --no-reuse --extra-args tap 2>&1); rc=$?
assert_eq "the TAP reporter's '# cancelled 1' fails the same way" 1 "$rc"

# ═══════════════════════════════════════════════════════════════════════
section "testMode: relaxed runs the plan's scope, never the full suite (LVI-074, phase 2)"

if command -v yq >/dev/null 2>&1; then
  R3="$TEST_DIR/repo3"; W="$R3/feature-branches/PLN-007-scoped"
  git init -q -b develop "$R3"; cd "$R3" || exit 1
  git config user.email t@t.com; git config user.name T
  printf '.claude/\nscripts/\nfeature-branches/\n' > .gitignore
  mkdir -p .claude plans/PLN-007-scoped src/web src/core docs
  cp -R "$SD" scripts
  RUN3="$R3/scripts/lv-suite-run.sh"; RUNS3="$TEST_DIR/runs3"; BUILDS3="$TEST_DIR/builds3"
  cfg3() {   # cfg3 <tier> <testMode> [extra yaml]
    cat > "$R3/levain.yml" <<YML
build_command: "echo b >> $BUILDS3"
test_command: "echo 'Passed: 5' ; echo >> $RUNS3"
test_exclude_e2e: ""
test_only_e2e: ""
postMergeCheck: full
testFilterStyle: vstest
testScopes:
  web:
    - App.Web
  core:
    - App.Core
testMappings:
  - glob: "src/web/**"
    scopes: [web]
  - glob: "src/core/**"
    scopes: [core]
testScopeFullSuiteGlobs:
  - "src/web/Shared*"
suiteToolchain:
  - "echo fixed"
projectProfile:
  tier: $1
  testMode: $2
${3:-}
YML
  }
  cfg3 pre-launch relaxed
  printf '| ID | Slug | State | Priority | Branch | Updated | WF | Tags | Deps |\n|-|-|-|-|-|-|-|-|-|\n| PLN-007 | scoped | active | — | — | 2026-12-08 | 2.00 | — | — |\n' > plans/REGISTRY.md
  printf '## Goal\nx\n\n## Test Scope\n\n## E2E Scope\n' > plans/PLN-007-scoped/plan.md
  git add -A; git commit -qm base
  git worktree add -q -b feature/PLN-007-scoped "$W"
  cd "$W" || exit 1
  mkdir -p docs; echo PLN-007 > .plan-ref; echo 1 > docs/note.md
  git add -A; git commit -qm "docs only"
  cmd_of() { printf '%s\n' "$1" | sed -n 's/^SUITE_CMD=//p' | tail -1; }
  n3() { cat "$1" 2>/dev/null | wc -l | tr -d ' '; }

  out=$("$RUN3" --label i --build --exclude-e2e 2>&1); rc=$?
  assert_eq "nothing in scope: the build runs and no test does" "0:1:0" "$rc:$(n3 "$BUILDS3"):$(n3 "$RUNS3")"
  has "…and the receipt says so" "$(cmd_of "$out")" "build only \(testMode: relaxed\)"
  h=$("$RUN3" --label v --only-e2e --extra-args "" --detach 2>/dev/null | sed -n 's/^SUITE_HANDLE=//p')
  w=$("$SD/lv-suite-wait.sh" "$h" --timeout 30 2>&1); rc=$?
  assert_eq "…detached too, building even when not asked to" "0:2:0" "$rc:$(n3 "$BUILDS3"):$(n3 "$RUNS3")"

  mkdir -p src/web; echo 1 > src/web/SharedFixture.cs
  git add -A; git commit -qm web
  out=$("$RUN3" --label i --build --exclude-e2e 2>&1); rc=$?
  assert_eq "no declared scope: the diff's own mapping is the scope, full-suite globs ignored" \
    "0:--filter 'FullyQualifiedName~App.Web'" "$rc:$(cmd_of "$out" | grep -o -- "--filter.*")"
  (cd "$R3" && mkdir -p src/core && echo 1 > src/core/a.cs && git add -A && git commit -qm "develop moves")
  before=$(n3 "$RUNS3")
  out=$("$RUN3" --label t --only-e2e --extra-args "" --reuse 2>&1); rc=$?
  assert_eq "test reuses that receipt, whatever develop did since" "0:$before" "$rc:$(n3 "$RUNS3")"
  has "…as a reuse" "$(result_of "$out")" "^pass \(reused "
  h=$("$RUN3" --label d --build --exclude-e2e --detach 2>/dev/null | sed -n 's/^SUITE_HANDLE=//p')
  w=$("$SD/lv-suite-wait.sh" "$h" --timeout 30 2>&1)
  has "a detached run carries the same scope" "$(cmd_of "$w")" "App\.Web"
  out=$("$RUN3" --label t --only-e2e --extra-args "--filter Mine" 2>&1)
  has "a plan's own E2E scope runs as written" "$(cmd_of "$out")" "--filter Mine$"
  out=$("$RUN3" --label release --build 2>&1)
  hasnt "a run with neither flag is never narrowed" "$(cmd_of "$out")" "filter|build only"

  before=$(n3 "$RUNS3")
  out=$("$R3/scripts/lv-post-merge-check.sh" 2>&1); rc=$?
  assert_eq "the post-merge check is a build, over postMergeCheck: full" "0:$before" "$rc:$(n3 "$RUNS3")"
  has "…and says which key decided" "$out" "testMode: relaxed"

  for off in "pre-launch strict" "governed relaxed"; do
    # shellcheck disable=SC2086
    cfg3 $off
    out=$("$RUN3" --label i --build --exclude-e2e 2>&1)
    hasnt "$off: implement runs the full suite" "$(cmd_of "$out")" "filter|build only"
    before=$(n3 "$RUNS3"); "$R3/scripts/lv-post-merge-check.sh" --no-reuse >/dev/null 2>&1
    assert_eq "$off: so does the post-merge check" "$((before + 1))" "$(n3 "$RUNS3")"
  done
else
  echo "  — yq not installed, skipping the relaxed-mode checks"
fi

section "Unattended implement and verify wait for a long suite instead of one capped call (LVI-035)"
# A client's PLN-160: lv-implement step 18 said to run the suite in ONE
# foreground call; under load it ran past the Bash tool's 600s ceiling, was
# backgrounded and stopped, and left no receipt. Verify hit the same ceiling.
IMPL="$REPO_ROOT/skills/lv-implement/SKILL.md"
VER="$REPO_ROOT/skills/lv-verify/SKILL.md"
step18=$(awk '/^18\. \*\*Run build and tests/,/^19\. /' "$IMPL")
has "implement step 18 starts the suite detached when unattended" "$step18" 'add `--detach` to the command above'
has "…and collects it with the lv-suite-wait.sh loop" "$step18" 'lv-suite-wait\.sh <SUITE_HANDLE>'
hasnt "…no longer says to run it in one foreground call" "$step18" 'run it yourself, in the foreground, and read the'
has "verify's full-suite fallback is detached too" "$(cat "$VER")" 'verify-PLN-NNN --build --exclude-e2e --reuse --detach'
has "…and waited on until it is not 3" "$(cat "$VER")" 'Exit 3 means STILL RUNNING'
# A client's LVI-056: a scope naming one whole assembly (764 tests, 19 min) ran
# as a single foreground eval, hit the 600s ceiling, and could not be split.
has "verify's scoped run is detached too (LVI-056)" "$(cat "$VER")" 'verify-PLN-NNN --build --extra-args "\$\(\.\./\.\./scripts/lv-exec\.sh lv-test-scope\.sh PLN-NNN-<slug> --args 2>/dev/null\)" --reuse --detach'
hasnt "…the agent no longer runs the scope as one foreground eval" "$(cat "$VER")" 'If TEST_ARGS is non-empty: `eval'

echo ""
echo "suite-reuse: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
