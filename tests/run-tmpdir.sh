#!/usr/bin/env bash
# run-tmpdir.sh — every suite, headless and staging run gets its own temp dir
# (a client's LVI-077).
#
# A client's $TMPDIR held ~7 GB in 171k entries from test runs, and macOS
# clears it only on reboot. lv-suite-run.sh now points TMPDIR, TMP and TEMP at
# a fresh $TMPDIR/lv-run-<stage>-<id>/ for the run: removed after a pass, kept
# two days after a fail. The daily tick sweeps what is older. A stub suite
# writes to its temp path; these tests check where it landed and what is left.
#
# Usage: ./tests/run-tmpdir.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PASS=0
FAIL=0
TEST_DIR=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$TEST_DIR"' EXIT
export XDG_CACHE_HOME="$TEST_DIR/xdg-cache" LV_HOUSEKEEP=0

ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want [$2], got [$3]"; fi; }
has() { if grep -qE -- "$3" <<< "$2"; then ok "$1"; else bad "$1" "no /$3/ in: $2"; fi; }
hasnt() { if grep -qE -- "$3" <<< "$2"; then bad "$1" "unexpected /$3/ in: $2"; else ok "$1"; fi; }
section() { echo ""; echo "── $1"; }

SD="$TEST_DIR/scripts"
cp -R "${LV_TEST_SCRIPT_DIR:-$REPO_ROOT/scripts/v2.00}" "$SD"
RUN="$SD/lv-suite-run.sh"

T="$TEST_DIR/tmp"            # the machine's $TMPDIR, as far as these runs know
mkdir -p "$T"
export TMPDIR="$T/"
SEEN="$TEST_DIR/seen"
FAILFLAG="$TEST_DIR/fail"

R="$TEST_DIR/repo"
git init -q "$R"
cd "$R" || exit 1
git config user.email t@t.com; git config user.name T
printf '.claude/\n' > .gitignore
mkdir -p .claude; echo "16.0.0" > .claude/workflow-version
cat > levain.yml <<EOF
test_command: "echo \"\$TMPDIR|\$TMP|\$TEMP\" > $SEEN; mkdir -p \"\$TMPDIR/seed-dir\"; echo x > \"\$TMPDIR/seed-dir/f\"; [ -n \"\${LEAK:-}\" ] && mkdir -p $T/leaked-by-tests; [ ! -f $FAILFLAG ] && echo 5 total"
suiteToolchain:
  - "echo tc"
EOF
git add -A && git commit -q -m base

runs_left() { ls -d "$T"/lv-run-* 2>/dev/null | wc -l | tr -d ' '; }

# ═══════════════════════════════════════════════════════════════════════
section "A pass runs in its own temp dir, and leaves nothing"

out=$("$RUN" --label release --no-reuse 2>&1); rc=$?; [ "$rc" = 0 ] || echo "$out" >&2
seen=$(cat "$SEEN")
assert_eq "it passes" "0" "$rc"
has "TMPDIR is a fresh lv-run-<stage>-<id> dir under the machine's" "$seen" "^$T/lv-run-release-[A-Za-z0-9]+/?\|"
assert_eq "TMP and TEMP point at the same dir" "${seen%%|*}" "$(cut -d'|' -f2 <<< "$seen")/"
assert_eq "and it is gone after the pass" "0" "$(runs_left)"
hasnt "a pass names no kept dir" "$out" "SUITE_TMP_KEPT"

# ═══════════════════════════════════════════════════════════════════════
section "A fail keeps its temp dir, and says where"

touch "$FAILFLAG"
out=$("$RUN" --label deploy --no-reuse 2>&1); rc=$?
rm -f "$FAILFLAG"
assert_eq "it fails" "1" "$rc"
kept=$(sed -n 's/^SUITE_TMP_KEPT=//p' <<< "$out" | tail -1)
has "the receipt names the kept dir" "$kept" "^$T/lv-run-deploy-"
assert_eq "which still holds what the suite wrote" "x" "$(cat "$kept/seed-dir/f" 2>/dev/null)"
log=$(sed -n 's/^SUITE_LOG=//p' <<< "$out" | tail -1)
has "and so does the status file" "$(cat "$log.status")" "^SUITE_TMP_KEPT=$kept$"

# ═══════════════════════════════════════════════════════════════════════
section "What tests leave outside the run dir is reported, never removed"

out=$(LEAK=1 "$RUN" --label test-PLN-1 --no-reuse 2>&1)
has "the receipt names it" "$out" "^SUITE_TMP_LEAKS=leaked-by-tests$"
assert_eq "and it is left alone" "yes" "$([ -d "$T/leaked-by-tests" ] && echo yes)"

# ═══════════════════════════════════════════════════════════════════════
section "The daily tick sweeps old run litter, and nothing else"

old() { touch -t 202601010000 "$@"; }
mkdir -p "$T/lv-run-old-abc/sub" "$T/wf-scratch" "$T/lv-thing" "$T/dotnet-diagnostic-1-2-socket" \
         "$T/lv-run-fresh-xyz" "$T/lv-apps-501" "$T/someone-elses" "$T/lv-run-stirred"
echo f > "$T/lv-run-old-abc/sub/file"; echo f > "$T/lv-run-stirred/new"
old "$T/lv-run-old-abc/sub/file" "$T/lv-run-old-abc/sub" "$T/lv-run-old-abc" "$T/wf-scratch" "$T/lv-thing" \
    "$T/dotnet-diagnostic-1-2-socket" "$T/lv-apps-501" "$T/someone-elses" "$T/lv-run-stirred"
mkdir -p "$TEST_DIR/elsewhere" && echo keep > "$TEST_DIR/elsewhere/precious"
ln -s "$TEST_DIR/elsewhere" "$T/lv-link"; old -h "$T/lv-link" 2>/dev/null || true
out=$(LV_TMP_SWEEP_DIRS="$T" "$SD/lv-housekeep.sh" --tmp 2>&1)
left=$(cd "$T" && ls -A | sort | tr '\n' ' ')
for gone in lv-run-old-abc wf-scratch lv-thing dotnet-diagnostic-1-2-socket; do
  hasnt "removes $gone (older than 2 days)" "$left" "(^| )$gone( |$)"
done
has "keeps a run dir younger than 2 days" "$left" "lv-run-fresh-xyz"
has "keeps a dir whose contents were touched lately" "$left" "lv-run-stirred"
has "never the harness's app pid dir" "$left" "lv-apps-501"
has "never someone else's names" "$left" "someone-elses"
assert_eq "never follows a symlink" "keep" "$(cat "$TEST_DIR/elsewhere/precious")"
has "says what it removed, in files and bytes" "$out" "^tmp: removed [0-9]+ entr(y|ies), [0-9.]+[kMG]?B"

echo ""
echo "run-tmpdir: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
