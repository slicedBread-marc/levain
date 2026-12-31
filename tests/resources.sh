#!/usr/bin/env bash
# resources.sh — lv-resources.sh and what lv-suite-run.sh records with it (the
# coordinator's LVI-119): the machine's line, a run's processor time and peak
# memory over its whole process tree, the history, and the estimate from it.
#
# Usage: ./tests/resources.sh
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PASS=0; FAIL=0
T=$(cd "$(mktemp -d)" && pwd -P); trap 'rm -rf "${T:?}"' EXIT
ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; echo "      $2"; FAIL=$((FAIL + 1)); }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want [$2], got [$3]"; fi; }
has() { if grep -qE -- "$3" <<< "$2"; then ok "$1"; else bad "$1" "no /$3/ in: $2"; fi; }
hasnt() { if grep -qE -- "$3" <<< "$2"; then bad "$1" "unexpected /$3/ in: $2"; else ok "$1"; fi; }
between() { if awk -v v="${2:-x}" -v a="$3" -v b="$4" 'BEGIN { exit !(v ~ /^[0-9.]+$/ && v + 0 >= a && v + 0 <= b) }'; then ok "$1"; else bad "$1" "want $3 to $4, got [$2]"; fi; }
section() { echo ""; echo "── $1"; }

SD="$T/scripts"; cp -R "${LV_TEST_SCRIPT_DIR:-$REPO_ROOT/scripts/v2.00}" "$SD"
RES="$SD/lv-resources.sh"
export HOME="$T/home" XDG_CACHE_HOME="$T/cache" LV_OPERATOR_CONFIG="$T/operator.yml" LV_RESOURCES_SECS=0.3 LV_SUITE_SLOT_POLL=0.2
unset LV_UNATTENDED LV_MACHINE_MAX_LOAD LV_SUITE_SLOTS LV_SUITE_SCOPED_SLOTS LV_DEPLOYMENTS
mkdir -p "$HOME" "$T/r/.claude"; cd "$T/r" && git init -q . || exit 1
git config user.email t@t.com; git config user.name T
printf '.claude/\n' > .gitignore; echo 16.0.0 > .claude/workflow-version
# A child of a child, so only a reading of the whole tree sees it.
cat > "$T/burn.py" <<'EOF'
import sys, time
x = bytearray(b"x" * (int(sys.argv[2]) << 20)); t = time.process_time()
while time.process_time() - t < float(sys.argv[1]): pass
time.sleep(0.7)
EOF
printf 'project_slug: fixture\ntest_command: "bash -c '\''python3 %s 2 150; echo 5 total'\''"\n' "$T/burn.py" > levain.yml
git add -A && git commit -q -m base
U="$XDG_CACHE_HOME/levain/usage.tsv"

section "the machine"
l=$("$RES" line)
has "one line, with all of it" "$l" '^cpu [0-9]+% · load [0-9.]+/[0-9]+ · mem .*disk [0-9.]+[GT] free · tests 0/1 · quick 0/[0-9]+ · workers 0/[0-9]+$'
"$RES" save; eq "saved where the rack reads it, each part with how bad it is" 0 "$(grep -cvE $'^[a-z]+\t[^\t]+\t(ok|warn|bad|idle)$' "$XDG_CACHE_HOME/levain/resources")"
has "no history says so" "$("$RES")" "no test run has been measured yet"

section "a test run"
out=$("$SD/lv-suite-run.sh" --label verify-PLN-1 --no-reuse 2>&1); log=$(sed -n 's/^SUITE_LOG=//p' <<< "$out" | tail -1)
st=$(cat "$log.status"); f() { sed -n "s/^$1=//p" <<< "$st"; }
has "it passed" "$st" "SUITE_RESULT=pass"
between "running time" "$(f SUITE_RAN)" 2 20
between "a grandchild's processor time is counted" "$(f SUITE_CPU)" 1 4
between "and its peak, in cores" "$(f SUITE_CPU_PEAK)" 0.3 2.5
between "and its memory" "$(f SUITE_MEM_PEAK)" 150 400
eq "one line of history" 1 "$(wc -l < "$U" | tr -d ' ')"
has "for this project, stage and scope" "$(cat "$U")" $'\tfixture\tverify-PLN-1\tfull\tpass\t'
out=$("$SD/lv-suite-run.sh" --label verify-PLN-1 --reuse 2>&1)
# It ran again on GitHub's Macs, which show only this line of a failure, so it
# names the parts of the two keys that differ and whether each tree was clean.
n=$(wc -l < "$U" | tr -d ' '); why=""
[ "$n" = 1 ] || why=" lines; $(cat .claude/orchestrator/logs/*.meta | grep -E '^SUITE_(KEY|TOOLCHAIN|TREE|CLEAN|RESULT)' | sort | uniq -u | tr '\n' ' ')$(cat .claude/orchestrator/logs/*.meta | grep '^SUITE_CLEAN' | tr '\n' ' ')$(git status --porcelain | tr '\n' ' ')"
eq "a reused verdict adds none" 1 "$n$why"

section "waiting is not running"
mkdir -p "$XDG_CACHE_HOME/levain/suite-slots/slot-0"; sleep 4 & h=$!
printf 'pid=%s\nproject=other\nstage=x\nstarted=%s\n' "$h" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$XDG_CACHE_HOME/levain/suite-slots/slot-0/info"
has "a running job is listed" "$("$RES")" 'other +tests \(full\) +x '
printf 'project_slug: fixture\ntest_command: "echo 5 total"\n' > levain.yml; git commit -qam quick
out=$("$SD/lv-suite-run.sh" --label verify-PLN-2 --no-reuse 2>&1); log=$(sed -n 's/^SUITE_LOG=//p' <<< "$out" | tail -1); st=$(cat "$log.status")
between "it waited" "$(f SUITE_QUEUED)" 1 20; between "and its running time leaves that out" "$(f SUITE_RAN)" 0 1

section "a measurement never touches the verdict"
mv "$RES" "$RES.off"; out=$("$SD/lv-suite-run.sh" --label verify-PLN-3 --no-reuse 2>&1); eq "no recorder" 0 "$?"
has "still a pass" "$out" "SUITE_RESULT=pass"
printf '#!/bin/sh\nexit 1\n' > "$RES"; chmod +x "$RES"; "$SD/lv-suite-run.sh" --label verify-PLN-4 --no-reuse >/dev/null 2>&1; eq "a broken one" 0 "$?"
mv "$RES.off" "$RES"

section "the estimate"
: > "$U"; "$RES" estimate shop full >/dev/null; eq "none without history" 1 "$?"
for i in 1 2 3 4 5 6 7 8 9 10; do printf 'd\tshop\tverify\tfull\tpass\t%s\t%s\t2.0\t%s\n' $((i * 60)) $((i * 60)) $((i * 100)) >> "$U"; done
eq "the high end, not the middle" "10 600 1.0 1000" "$("$RES" estimate shop full)"
"$RES" estimate shop filtered >/dev/null; eq "by scope" 1 "$?"
echo "torn li" >> "$U"; has "a torn line is passed over" "$("$RES" history shop)" 'shop +full +10 +6 min +10 min +1.0'
printf 'pid=%s\nproject=shop\nstage=verify\nstarted=2020-01-01T00:00:00Z\n' "$$" > "$T/info"
mkdir -p "$XDG_CACHE_HOME/levain/suite-slots/slot-0"; cp "$T/info" "$XDG_CACHE_HOME/levain/suite-slots/slot-0/info"
has "a job far past it is flagged" "$("$RES")" "usually up to 10 min — far over"

section "the watch ends with its run"
rm -rf "${XDG_CACHE_HOME:?}/levain/suite-slots"; sleep 1.5 & r=$!
"$RES" _watch "$r" "$T/w" & w=$!; wait "$r"; sleep 0.8
if kill -0 "$w" 2>/dev/null; then bad "it is gone" "still running"; else ok "it is gone"; fi
hasnt "leaving no half-written file" "$(ls "$T")" 'w\.tmp'

echo ""; echo "resources: $PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]
