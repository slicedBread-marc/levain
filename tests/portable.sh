#!/usr/bin/env bash
# portable.sh — scripts/v2.00/lv-portable.sh, and the native-Windows tier it
# enforces (the coordinator's LVI-105, points 1 and 3). Runs anywhere: the
# native-Windows paths are reached through LV_TEST_UNAME and a stub ps.
#
#   1. lv_platform names the tier from uname -s / -r.
#   2. lv_python takes python3, then python, then `py -3`, each only if
#      `--version` says Python 3 (so never the Store stub); 127 with none.
#   3. lv_strip_cr strips CR as a filter and as a wrapper, and the wrapper
#      keeps the command's exit status.
#   4. The ps helpers are exactly `ps -o <col>= -p` here; on MSYS they read
#      `ps -p` columns, never pass -o, and print nothing for what MSYS lacks.
#   5. Under native Windows every WSL-only entry point exits 3 with the README
#      pointer before it starts anything; the core ones do not refuse.
#   6. lv-doctor prints the tier it detected.
#
# Usage: ./tests/portable.sh     Exit 0 if all pass, 1 on any failure.
set -uo pipefail
LIB_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$LIB_ROOT/scripts/v2.00"
PASS=0; FAIL=0
T=$(cd "$(mktemp -d)" && pwd -P); SLEEPER=""
export XDG_CACHE_HOME="$T/xdg-cache"   # machine worker slots and the usage hold (LVI-106)
trap '[ -n "$SLEEPER" ] && kill "$SLEEPER" 2>/dev/null; rm -rf "$T"' EXIT
ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1" "no [$3] in: $2" ;; esac; }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "expected [$3], got [$2]"; fi; }
export LV_PACKS='' GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
unset LV_TEST_UNAME LV_TEST_UNAME_R
BASH_BIN="$BASH"
P() { "$BASH_BIN" -c 'source "$1"; shift; "$@"' _ "$S/lv-portable.sh" "$@"; }

echo "── 1. the tier ──"
assert_eq "Darwin is macOS" "$(LV_TEST_UNAME=Darwin P lv_platform)" "macos"
assert_eq "Linux is Linux" "$(LV_TEST_UNAME=Linux LV_TEST_UNAME_R=6.8.0-generic P lv_platform)" "linux"
assert_eq "a Microsoft kernel is WSL2" "$(LV_TEST_UNAME=Linux LV_TEST_UNAME_R=5.15.167.4-microsoft-standard-WSL2 P lv_platform)" "wsl2"
for u in MINGW64_NT-10.0-26100 MSYS_NT-10.0 CYGWIN_NT-10.0; do
  assert_eq "$u is native Windows" "$(LV_TEST_UNAME=$u P lv_platform)" "windows-gitbash"
done
assert_eq "WSL2 is not native Windows" "$(LV_TEST_UNAME=Linux P lv_native_windows; echo $?)" "1"
real=$(uname -s); case "$real" in Darwin) want=macos ;; Linux) want="linux wsl2" ;; *) want=$(P lv_platform) ;; esac
case " $want " in *" $(P lv_platform) "*) ok "this host reads as $(P lv_platform)" ;; *) bad "this host's tier" "$(P lv_platform) for $real" ;; esac

echo "── 2. lv_python ──"
REAL_PY=$(command -v python3)
mkdir -p "$T/base"
for t in tr uname; do ln -s "$(command -v $t)" "$T/base/$t"; done
stub() {  # stub <dir> <name> <body>
  mkdir -p "$1"; printf '#!/bin/sh\n%s\n' "$3" > "$1/$2"; chmod +x "$1/$2"
}
# This host: python3, as before.
assert_eq "python3 when it is Python 3" "$(P lv_python_cmd)" "python3"
assert_eq "and it runs" "$(P lv_python -c 'print(6*7)')" "42"
# The Store stub as python3, a real python.
stub "$T/a" python3 'exit 9009'
stub "$T/a" python "exec \"$REAL_PY\" \"\$@\""
assert_eq "a python3 Store stub is passed over for python" "$(PATH="$T/a:$T/base" P lv_python_cmd)" "python"
assert_eq "which runs" "$(PATH="$T/a:$T/base" P lv_python -c 'print(1)')" "1"
# Python 2 as python, py -3 the only Python 3.
stub "$T/b" python 'echo "Python 2.7.18" >&2'
stub "$T/b" py "echo \"\$*\" >> \"$T/py.args\"; [ \"\$1\" = -3 ] && shift; exec \"$REAL_PY\" \"\$@\""
assert_eq "Python 2 is passed over for py -3" "$(PATH="$T/b:$T/base" P lv_python_cmd)" "py -3"
assert_eq "py runs with -3 first" "$(PATH="$T/b:$T/base" P lv_python -c 'print(2)')" "2"
has "py got -3" "$(cat "$T/py.args")" "-3 -c print(2)"
# A stub that prints Python 3 only after reading stdin must not eat a heredoc.
assert_eq "stdin reaches the script, not the version probe" \
  "$(printf 'print(5)\n' | PATH="$T/a:$T/base" P lv_python -)" "5"
# None.
stub "$T/c" python3 'exit 9009'
rc=0; out=$(PATH="$T/c:$T/base" P lv_python -c 'print(1)' 2>&1) || rc=$?
assert_eq "no Python 3: 127" "$rc" "127"
has "and it says what it tried" "$out" "tried python3, python, py -3"
assert_eq "lv_has_python is false" "$(PATH="$T/c:$T/base" P lv_has_python; echo $?)" "1"
# The choice is cached: one probe per process.
stub "$T/d" python3 "echo probe >> \"$T/probes\"; exec \"$REAL_PY\" \"\$@\""
PATH="$T/d:$T/base" "$BASH_BIN" -c 'source "$1"; lv_python -c 1; lv_python -c 1; lv_has_python' _ "$S/lv-portable.sh"
assert_eq "resolved once per process" "$(grep -c probe "$T/probes")" "3"

echo "── 3. lv_strip_cr ──"
assert_eq "filter" "$(printf 'a\r\nb\r\n' | P lv_strip_cr | od -An -tx1 | tr -d ' \n')" "610a620a"
assert_eq "wrapper" "$(P lv_strip_cr printf 'x\r\ny\r\n' | od -An -tx1 | tr -d ' \n')" "780a790a"
assert_eq "LF output is unchanged" "$(P lv_strip_cr printf 'x\ny\n' | od -An -tx1 | tr -d ' \n')" "780a790a"
assert_eq "the wrapper keeps the exit status" "$(P lv_strip_cr sh -c 'printf "o\r\n"; exit 4' >/dev/null; echo $?)" "4"
assert_eq "without pipefail too" "$("$BASH_BIN" -c 'set +o pipefail; source "$1"; v=$(lv_strip_cr sh -c "exit 5"); echo $?' _ "$S/lv-portable.sh")" "5"
assert_eq "stdin reaches the command" "$(printf 'in\r\n' | P lv_strip_cr cat)" "in"

echo "── 4. the ps helpers ──"
sleep 60 & SLEEPER=$!
for col in comm ppid pgid lstart command stat; do
  fn=$col; [ $col = lstart ] && fn=start
  a=$(P "lv_ps_$fn" "$SLEEPER"; echo "rc=$?")
  b=$(ps -o "$col=" -p "$SLEEPER" 2>/dev/null; echo "rc=$?")
  assert_eq "lv_ps_$fn is ps -o $col=" "$a" "$b"
done
kill "$SLEEPER" 2>/dev/null; wait "$SLEEPER" 2>/dev/null
a=$(P lv_ps_comm "$SLEEPER"; echo "rc=$?"); b=$(ps -o comm= -p "$SLEEPER" 2>/dev/null; echo "rc=$?")
assert_eq "a gone pid: the same output and status" "$a" "$b"
# MSYS: no -o, columns PID PPID PGID WINPID TTY UID STIME COMMAND, an
# optional status flag before the PID, and STIME as "Mon dd" before today.
mkdir -p "$T/msys"
{ echo '#!/bin/sh'; cat <<'SH'
case "$*" in *-o*) echo "ps: unknown option -- o" >&2; exit 1 ;; esac
[ "$1" = -p ] || exit 2
echo "      PID    PPID    PGID     WINPID   TTY         UID    STIME COMMAND"
case "$2" in
  4242) echo "     4242    4100    4242      12572  pty0      197609 10:23:45 /usr/bin/bash" ;;
  4300) echo "I    4300    4242    4300      13000  pty0      197609   Dec 16 /c/Program Files/nodejs/node" ;;
  *) exit 1 ;;
esac
SH
} > "$T/msys/ps"; chmod +x "$T/msys/ps"
W() { LV_TEST_UNAME=MINGW64_NT-10.0 PATH="$T/msys:$PATH" P "$@"; }
assert_eq "MSYS comm" "$(W lv_ps_comm 4242)" "/usr/bin/bash"
assert_eq "MSYS ppid" "$(W lv_ps_ppid 4242)" "4100"
assert_eq "MSYS pgid" "$(W lv_ps_pgid 4242)" "4242"
assert_eq "MSYS ppid past a status flag" "$(W lv_ps_ppid 4300)" "4242"
assert_eq "MSYS command, an older STIME, a space in the path" "$(W lv_ps_command 4300)" "/c/Program Files/nodejs/node"
assert_eq "MSYS start: empty, and 0 for a live pid" "$(W lv_ps_start 4242; echo "rc=$?")" "rc=0"
assert_eq "MSYS stat: empty" "$(W lv_ps_stat 4300; echo "rc=$?")" "rc=0"
assert_eq "MSYS gone pid: empty, non-zero" "$(W lv_ps_comm 9999; echo "rc=$?")" "rc=1"
assert_eq "MSYS gone pid start: non-zero" "$(W lv_ps_start 9999; echo "rc=$?")" "rc=1"
# The claim's session walk stops on an MSYS bash's parent like everywhere else.
assert_eq "wf_session_pid walks MSYS bash to its parent" \
  "$(cd "$T" && LV_TEST_UNAME=MINGW64_NT-10.0 PATH="$T/msys:$PATH" CLAUDE_PID='' LV_SESSION_PID='' \
     "$BASH_BIN" -c 'source "$1"; wf_session_pid 4242' _ "$S/lv-orch-lib.sh" 2>/dev/null)" "4100"

echo "── 5. the WSL-only tier ──"
Pj="$T/proj"; mkdir -p "$Pj/plans" "$Pj/.claude"
( cd "$Pj" && git init -q -b develop && printf 'project_slug: "port"\nservices:\n  web:\n    start: "true"\n' > levain.yml \
  && printf '# Plan Registry\n\n| ID | Slug | State | Priority | Branch | Updated | WF | Tags | Deps |\n|-|-|-|-|-|-|-|-|-|\n\n<!-- Counter: 1 -->\n' > plans/REGISTRY.md \
  && cp "$LIB_ROOT/VERSION" .claude/workflow-version && git add -A && git commit -qm seed )
refuses() {  # refuses <name> <script> [args...]
  local name="$1" out rc=0; shift
  out=$(cd "$Pj" && LV_TEST_UNAME=MINGW64_NT-10.0 LV_SERVICES_DIR="$T/svc" "$@" 2>&1 </dev/null) || rc=$?
  if [ "$rc" = 3 ] && case "$out" in *"needs WSL2 on native Windows, see README#windows"*) true ;; *) false ;; esac; then
    ok "$name: exit 3, needs WSL2"
  else
    bad "$name: exit 3, needs WSL2" "rc=$rc: $out"
  fi
}
refuses "orchestrator --daemon" "$S/lv-orchestrate.sh" --daemon
refuses "orchestrator --sweep" "$S/lv-orchestrate.sh" --sweep
refuses "orchestrator drive-one" "$S/lv-orchestrate.sh" PLN-001
refuses "services start" "$S/lv-services.sh" start web
refuses "services stop" "$S/lv-services.sh" stop web
refuses "services beacon" "$S/lv-services.sh" beacon up web --detached
refuses "services redeploy" "$S/lv-services.sh" redeploy
refuses "the runner" "$S/lv-runner-stop.sh" vitest --dir "$Pj"
refuses "lv-suite-run --detach" "$S/lv-suite-run.sh" --detach
refuses "lv-docker-up" "$S/lv-docker-up.sh" PLN-001
assert_eq "nothing was started: no orchestrator state" "$(ls -A "$Pj/.claude/orchestrator" 2>/dev/null)" ""
assert_eq "no services state" "$(ls -A "$T/svc" 2>/dev/null)" ""
out=$(cd "$Pj" && LV_TEST_UNAME=MINGW64_NT-10.0 "$S/lv-orchestrate.sh" --help 2>&1); rc=$?
assert_eq "--help still works there" "$rc" "0"
out=$(cd "$Pj" && LV_TEST_UNAME=MINGW64_NT-10.0 LV_SERVICES_DIR="$T/svc" "$S/lv-services.sh" list 2>&1); rc=$?
assert_eq "services list (read-only) does not refuse" "$rc:${out//*needs WSL2*/REFUSED}" "0:${out//*needs WSL2*/REFUSED}"
has "and lists the service" "$out" "web"
out=$(cd "$Pj" && LV_TEST_UNAME=MINGW64_NT-10.0 "$S/lv-suite-run.sh" 2>&1); rc=$?
assert_eq "lv-suite-run in the foreground does not refuse (no test_command: 2)" "$rc" "2"
out=$(cd "$Pj" && LV_TEST_UNAME=MINGW64_NT-10.0 "$S/lv-counter-next.sh" 2>&1); rc=$?
case "$out" in *"needs WSL2"*) bad "the core scripts do not refuse" "$out" ;; *) ok "the core scripts do not refuse (lv-counter-next rc=$rc)" ;; esac
out=$(cd "$Pj" && LV_TEST_UNAME=Linux LV_TEST_UNAME_R=5.15-microsoft-standard-WSL2 "$S/lv-orchestrate.sh" --daemon-status 2>&1); rc=$?
assert_eq "WSL2 is not refused (--daemon-status: no daemon, 1)" "$rc" "1"

echo "── 5b. shasum where there is none ──"
if command -v sha1sum >/dev/null 2>&1 && command -v shasum >/dev/null 2>&1; then
  want=$(printf 'plan body\n' | shasum)
  # A PATH holding sha1sum and sha256sum but no shasum, as under Git for Windows.
  nosha=$(mktemp -d); for t in sha1sum sha256sum awk; do ln -s "$(command -v $t)" "$nosha/$t"; done
  out=$(PATH="$nosha" /bin/bash -c 'source "$1"; command -v shasum >/dev/null && printf "plan body\n" | shasum' _ "$S/lv-portable.sh" 2>&1)
  assert_eq "without shasum on PATH, the stand-in gives shasum's SHA-1 line" "$out" "$want"
  want=$(printf 'x' | shasum -a 256)
  out=$(PATH="$nosha" /bin/bash -c 'source "$1"; printf x | shasum -a 256' _ "$S/lv-portable.sh" 2>&1)
  assert_eq "and -a 256 maps to sha256sum" "$out" "$want"
  out=$(bash -c 'source "$1"; type -t shasum' _ "$S/lv-portable.sh")
  assert_eq "where shasum exists it is left alone" "$out" "file"
  rm -rf "$nosha"
else
  ok "shasum stand-in: skipped (needs both shasum and sha1sum to compare)"
fi

echo "── 6. lv-doctor names the tier ──"
out=$(cd "$Pj" && LV_TEST_UNAME=MINGW64_NT-10.0 bash "$S/lv-doctor.sh" 2>&1 | head -1)
has "native Windows" "$out" "ok    tier: native Windows Git Bash (core pipeline only"
has "and points at the README" "$out" "README#windows"
out=$(cd "$Pj" && LV_TEST_UNAME=Linux LV_TEST_UNAME_R=5.15-microsoft-standard-WSL2 bash "$S/lv-doctor.sh" 2>&1 | head -1)
assert_eq "WSL2" "$out" "ok    tier: WSL2 (supported like Linux)"
out=$(cd "$Pj" && LV_TEST_UNAME=Darwin bash "$S/lv-doctor.sh" 2>&1 | head -1)
assert_eq "macOS" "$out" "ok    tier: macOS (supported)"

echo
echo "Passed: $PASS   Failed: $FAIL"
[ "$FAIL" -eq 0 ]
