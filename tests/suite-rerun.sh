#!/usr/bin/env bash
# suite-rerun.sh — lv-suite-run.sh reruns only the tests a full suite failed
# (a client's LVI-072).
#
# Under contention a client's full suites failed on host-start timeouts that
# passed alone, and workers reran the whole suite: a deploy failed after an
# hour and its rerun took 40 minutes more. Now a full-suite fail with 1..20
# failed tests reruns just those, once. These tests drive a stubbed `dotnet`
# (and a stubbed `jest`) that fail once and then pass, or fail twice.
#
# Usage: ./tests/suite-rerun.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PASS=0
FAIL=0
TEST_DIR=$(mktemp -d)
trap 'rm -rf "$TEST_DIR"' EXIT
export XDG_CACHE_HOME="$TEST_DIR/xdg-cache"   # suite slots are machine-wide (LVI-070)

ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want [$2], got [$3]"; fi; }
has() { if grep -qE -- "$3" <<< "$2"; then ok "$1"; else bad "$1" "no /$3/ in: $2"; fi; }
hasnt() { if grep -qE -- "$3" <<< "$2"; then bad "$1" "unexpected /$3/ in: $2"; else ok "$1"; fi; }
section() { echo ""; echo "── $1"; }

SD="$TEST_DIR/scripts"
cp -R "${LV_TEST_SCRIPT_DIR:-$REPO_ROOT/scripts/v2.00}" "$SD"
RUN="$SD/lv-suite-run.sh"
CALLS="$TEST_DIR/calls"
FILED="$TEST_DIR/filed"
: > "$CALLS"; : > "$FILED"

# lv-bug-new.sh stub: records what would be filed.
cat > "$SD/lv-bug-new.sh" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$FILED"
echo "BUG_ID='BUG-099'"
EOF
chmod +x "$SD/lv-bug-new.sh"

# A stub dotnet. FAILING names the tests a full run fails; RERUN=pass|fail
# says whether a filtered run passes them. It writes VSTest results where told to.
mkdir -p "$TEST_DIR/bin"
cat > "$TEST_DIR/bin/dotnet" <<'EOF'
#!/usr/bin/env bash
dir=""; filter=""
while [ $# -gt 0 ]; do
  case "$1" in
    --logger) [ "$2" = "logger://Microsoft/TestPlatform/TrxLogger/v1" ] || { echo "bad logger $2" >&2; exit 9; }; shift 2 ;;
    --results-directory) dir="$2"; shift 2 ;;
    --filter) filter="$2"; shift 2 ;;
    *) shift ;;
  esac
done
echo "dotnet ${filter:-FULL}" >> "$CALLS"
if [ -n "$filter" ]; then
  if [ "$RERUN" = "pass" ]; then fail=""; else fail="${FAILING%% *}"; fi
  total=$(echo "$filter" | tr '|' '\n' | grep -c .)
else
  fail="$FAILING"; total=50
fi
nf=0; results=""; defs=""; i=0
for t in $fail; do
  i=$((i + 1)); nf=$((nf + 1))
  echo "  Failed $t [12 ms]"
  results="$results<UnitTestResult testId=\"id$i\" testName=\"$t\" outcome=\"Failed\" />"
  defs="$defs<UnitTest name=\"$t\" id=\"id$i\">
  <TestMethod codeBase=\"x.dll\" className=\"${t%.*}\" name=\"${t##*.}\" />
</UnitTest>"
done
if [ -n "$dir" ]; then
  mkdir -p "$dir"
  printf '<TestRun>\n<Results>%s</Results>\n<TestDefinitions>%s</TestDefinitions>\n</TestRun>\n' "$results" "$defs" > "$dir/run.xml"
fi
echo "Total tests: $total"
echo "     Passed: $((total - nf))"
echo "     Failed: $nf"
[ "$nf" -eq 0 ]
EOF
chmod +x "$TEST_DIR/bin/dotnet"
sed -i.bak "s|\$CALLS|$CALLS|" "$TEST_DIR/bin/dotnet" && rm -f "$TEST_DIR/bin/dotnet.bak"
export PATH="$TEST_DIR/bin:$PATH"

R="$TEST_DIR/repo"
git init -q -b develop "$R"
cd "$R" || exit 1
git config user.email t@t.com; git config user.name T
printf '.claude/\n' > .gitignore
mkdir -p .claude; echo "16.0.0" > .claude/workflow-version
cat > levain.yml <<'EOF'
test_command: "dotnet test App.slnx"
testFilterStyle: vstest
suiteToolchain:
  - "echo tc"
EOF
git add -A && git commit -q -m base

result_of() { sed -n 's/^SUITE_RESULT=//p' <<< "$1" | tail -1; }

# ═══════════════════════════════════════════════════════════════════════
section "Fails once, passes alone: a flaky pass"

: > "$CALLS"
out=$(FAILING="App.Tests.HostTests.Boots App.Tests.Db.Migrates" RERUN=pass "$RUN" --label deploy --no-reuse 2>&1); rc=$?
assert_eq "exit 0" "0" "$rc"
assert_eq "the verdict says flaky, and how many" "pass (flaky: 2)" "$(result_of "$out")"
has "the receipt lists them" "$out" "^SUITE_FLAKY=App.Tests.Db.Migrates;App.Tests.HostTests.Boots$"
assert_eq "one full run, then only those two by name" \
  "dotnet FULL|dotnet FullyQualifiedName=App.Tests.Db.Migrates|FullyQualifiedName=App.Tests.HostTests.Boots" \
  "$(paste -sd '|' "$CALLS")"
has "each flaky test files a Low bug by agent:suite" "$(cat "$FILED")" "^flaky: App.Tests.HostTests.Boots .*--severity Low --source agent:suite"
assert_eq "one bug per test" "2" "$(grep -c '^flaky: ' "$FILED")"
log=$(sed -n 's/^SUITE_LOG=//p' <<< "$out" | tail -1)
has "the status file carries the flaky list" "$(cat "$log.status")" "^SUITE_FLAKY="
assert_eq "a pass's results file is not kept" "no" "$([ -d "${log%.log}.results" ] && echo yes || echo no)"

section "A flaky pass counts: lv-suite-wait.sh and --reuse take it as a pass"
: > "$CALLS"
out=$("$RUN" --label deploy --reuse 2>&1); rc=$?
assert_eq "reused, nothing ran" "0:" "$rc:$(cat "$CALLS")"
has "as a reuse of the flaky run" "$out" "^SUITE_RESULT=pass \(reused "

# ═══════════════════════════════════════════════════════════════════════
section "A flaky test already filed is bumped, not filed again"

mkdir -p bugs/open/BUG-001-flaky-boots
printf '# flaky: App.Tests.HostTests.Boots\n\n> **Severity:** Low\n' > bugs/open/BUG-001-flaky-boots/bug.md
git add bugs && git commit -q -m "bug 1"
: > "$FILED"
echo "v2" > app.txt; git add app.txt; git commit -q -m v2
out=$(FAILING="App.Tests.HostTests.Boots App.Tests.Db.Migrates" RERUN=pass "$RUN" --label release --no-reuse 2>&1)
assert_eq "still a flaky pass" "pass (flaky: 2)" "$(result_of "$out")"
assert_eq "only the new one is filed" "1:0" "$(grep -c 'Db.Migrates' "$FILED"):$(grep -c 'HostTests.Boots' "$FILED")"
has "the known one is bumped in its bug" "$(cat bugs/open/BUG-001-flaky-boots/bug.md)" "^- Flaky again [0-9-]+: failed in a full suite, passed alone"
assert_eq "and the bump is committed" "" "$(git status --porcelain bugs)"

# ═══════════════════════════════════════════════════════════════════════
section "Fails twice: a fail naming only what still fails"

: > "$CALLS"; : > "$FILED"
out=$(FAILING="App.Tests.HostTests.Boots App.Tests.Db.Migrates" RERUN=fail "$RUN" --label release --no-reuse 2>&1); rc=$?
assert_eq "exit 1" "1" "$rc"
has "the verdict says how many still fail" "$out" "^SUITE_RESULT=fail \(1 test\(s\) still failing after rerunning the 2 that failed; no full rerun\)$"
has "and lists only those" "$out" "^SUITE_FAILED=App.Tests.HostTests.Boots$"
assert_eq "one full run, one rerun, no second full run" "2:1" "$(grep -c . "$CALLS"):$(grep -c FULL "$CALLS")"
assert_eq "nothing is filed as flaky" "" "$(cat "$FILED")"
log=$(sed -n 's/^SUITE_LOG=//p' <<< "$out" | tail -1)
assert_eq "a fail's results file is kept beside its log" "yes" "$([ -d "${log%.log}.results" ] && echo yes || echo no)"

# ═══════════════════════════════════════════════════════════════════════
section "More than 20 failures, or LV_SUITE_RERUN=0: a plain fail, no rerun"

many=$(for i in $(seq 1 21); do printf 'App.T.C.M%s ' "$i"; done)
: > "$CALLS"
out=$(FAILING="$many" RERUN=pass "$RUN" --label release --no-reuse 2>&1); rc=$?
assert_eq "21 failures: no rerun" "1:1" "$rc:$(grep -c . "$CALLS")"
has "and it says why" "$out" "21 tests failed — more than 20, so no rerun"
: > "$CALLS"
out=$(LV_SUITE_RERUN=0 FAILING="App.T.C.M1" RERUN=pass "$RUN" --label release --no-reuse 2>&1); rc=$?
assert_eq "LV_SUITE_RERUN=0: no rerun" "1:1" "$rc:$(grep -c . "$CALLS")"
hasnt "and says nothing of a rerun" "$out" "Rerunning only those"

section "A filtered run is never rerun"
: > "$CALLS"
out=$(FAILING="App.T.C.M1" RERUN=fail "$RUN" --label verify --extra-args "--filter X" --no-reuse 2>&1); rc=$?
assert_eq "one call, a fail" "1:1" "$rc:$(grep -c . "$CALLS")"

# ═══════════════════════════════════════════════════════════════════════
section "jest with test_results_format: junit"

cat > "$TEST_DIR/bin/jest" <<EOF
#!/usr/bin/env bash
pat=""; [ "\${1:-}" = "-t" ] && pat="\$2"
echo "jest \${pat:-FULL}" >> "$CALLS"
mkdir -p reports
if [ -z "\$pat" ]; then
  printf '<testsuites><testsuite><testcase classname="a" name="cart adds (1+1)"><failure>boom</failure></testcase><testcase name="cart empties"/></testsuite></testsuites>\n' > reports/junit.xml
  echo "Tests: 1 failed, 1 passed, 2 total"; exit 1
fi
printf '<testsuites><testsuite><testcase name="cart adds (1+1)"/></testsuite></testsuites>\n' > reports/junit.xml
echo "Tests: 1 passed, 1 total"; exit 0
EOF
chmod +x "$TEST_DIR/bin/jest"
cat > levain.yml <<'EOF'
test_command: "jest"
test_results_format: junit
test_results_path: reports/junit.xml
suiteToolchain:
  - "echo tc"
EOF
printf '.claude/\nreports/\n' > .gitignore
git add -A && git commit -q -m jest
: > "$CALLS"; : > "$FILED"
out=$(LV_SUITE_RERUN=1 "$RUN" --label release --no-reuse 2>&1); rc=$?
assert_eq "a flaky pass" "0:pass (flaky: 1)" "$rc:$(result_of "$out")"
assert_eq "rerun with -t and the escaped, anchored name" 'jest FULL|jest ^(cart adds \(1\+1\))$' "$(paste -sd '|' "$CALLS")"

echo ""
echo "suite-rerun: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
