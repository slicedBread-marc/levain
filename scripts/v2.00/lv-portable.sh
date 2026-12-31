#!/usr/bin/env bash
# lv-portable.sh — the few things that differ between macOS, Linux, WSL2 and
# native Windows Git Bash, in one place (the coordinator's LVI-105).
#
#   source "$(dirname "$0")/lv-portable.sh"
#
# Sourced, never run. Defines functions and one cache variable; starts nothing.
#
#   lv_platform            macos | linux | wsl2 | windows-gitbash | unknown
#   lv_native_windows      0 under Git Bash / MSYS / Cygwin on Windows
#   lv_wsl_only <name>     under native Windows: says why on stderr and EXITS 3
#                          (a background service: needs WSL2). Elsewhere a no-op.
#   lv_python [args...]    runs Python 3: python3, then python, then `py -3`.
#                          A candidate counts only if `--version` runs and says
#                          "Python 3", which rejects the Windows Store stub.
#                          127 when there is none.
#   lv_has_python          0 when lv_python has a Python 3 to run
#   lv_python_cmd          the resolved command, e.g. "python3" or "py -3"
#   lv_strip_cr            filter: removes every CR. Native Windows python and jq
#                          print CRLF, and a captured "ok\r" is not "ok".
#   lv_strip_cr <cmd>...   runs <cmd> and strips CR from its stdout, returning
#                          <cmd>'s exit status whatever pipefail says.
#   lv_ps_comm  <pid>      `ps -o comm=    -p <pid>`
#   lv_ps_ppid  <pid>      `ps -o ppid=    -p <pid>`
#   lv_ps_pgid  <pid>      `ps -o pgid=    -p <pid>`
#   lv_ps_start <pid>      `ps -o lstart=  -p <pid>`
#   lv_ps_command <pid>    `ps -o command= -p <pid>`
#   lv_ps_stat  <pid>      `ps -o stat=    -p <pid>`
#   lv_mkdir_new <dir>     makes <dir>, and succeeds for one caller only: what
#                          every lock is. Plain mkdir is not that everywhere.
#                          Ubuntu 26.04's (uutils) says yes to a second caller
#                          when two ask at once, 120 rounds in 400, so two
#                          workers took one plan (the coordinator's LVI-121).
#                          Creating a file with noclobber is exclusive there
#                          too, and it settles who made the folder.
#   lv_rmdir_new <dir>     removes such a folder when nothing else is in it.
#   shasum [-a N] [file]   only where there is no shasum: the same output from
#                          sha<N>sum (sha1sum by default, as shasum's is SHA-1).
#                          shasum is a Perl script that Git for Windows does not
#                          put on PATH, and a missing one made every plan-body
#                          fingerprint empty there ("could not fingerprint").
#
# THE ps HELPERS are exactly the `ps -o` call they name on macOS, Linux and WSL:
# same output, same exit status, stderr discarded. MSYS ps has no -o, so on
# native Windows they read the columns of `ps -p <pid>` (PID PPID PGID WINPID
# TTY UID STIME COMMAND) where there is one, and print nothing where there is
# not: no full start time, no state. A caller reads empty as "unknown" and does
# not kill on it.
#
# LV_TEST_UNAME stands in for `uname -s` and LV_TEST_UNAME_R for `uname -r`.
# Tests only: they are how the native-Windows paths are exercised on a Mac.

lv_mkdir_new() { mkdir "$1" 2>/dev/null && ( set -C; : > "$1/.new" ) 2>/dev/null; }
lv_rmdir_new() { rm -f "$1/.new" 2>/dev/null; rmdir "$1" 2>/dev/null; }

# The tier this process runs under.
lv_platform() {
  local s r
  s="${LV_TEST_UNAME:-$(uname -s 2>/dev/null)}"
  case "$s" in
    MINGW*|MSYS*|CYGWIN*) echo windows-gitbash ;;
    Darwin) echo macos ;;
    Linux)
      r="${LV_TEST_UNAME_R:-$(uname -r 2>/dev/null)}"
      case "$r" in *[Mm]icrosoft*|*WSL*) echo wsl2 ;; *) echo linux ;; esac ;;
    *) echo unknown ;;
  esac
}

lv_native_windows() {
  case "${LV_TEST_UNAME:-$(uname -s 2>/dev/null)}" in
    MINGW*|MSYS*|CYGWIN*) return 0 ;;
  esac
  return 1
}

# lv_wsl_only <name> — call before the script starts anything.
lv_wsl_only() {
  lv_native_windows || return 0
  echo "${1:-${0##*/}}: needs WSL2 on native Windows, see README#windows" >&2
  exit 3
}

# ── Python ────────────────────────────────────────────────────────────────

# Sourced twice (a script and the lib it sources), the cache survives.
[ -n "${_LV_PY_RESOLVED:-}" ] || { _LV_PY=(); _LV_PY_RESOLVED=""; }

_lv_python_resolve() {
  local c v
  [ -n "$_LV_PY_RESOLVED" ] && return 0
  for c in python3 python "py -3"; do
    command -v "${c%% *}" >/dev/null 2>&1 || continue
    # shellcheck disable=SC2086  # "py -3" is a command and its argument
    v=$($c --version </dev/null 2>&1 | tr -d '\r')
    case "$v" in
      "Python 3"*)
        case "$c" in "py -3") _LV_PY=(py -3) ;; *) _LV_PY=("$c") ;; esac
        _LV_PY_RESOLVED="$c"
        return 0 ;;
    esac
  done
  return 1
}

lv_has_python() { _lv_python_resolve; }

lv_python_cmd() { _lv_python_resolve && printf '%s\n' "$_LV_PY_RESOLVED"; }

lv_python() {
  if ! _lv_python_resolve; then
    echo "lv_python: no Python 3 on PATH (tried python3, python, py -3)" >&2
    return 127
  fi
  "${_LV_PY[@]}" "$@"
}

# ── Line endings ──────────────────────────────────────────────────────────

lv_strip_cr() {
  if [ $# -eq 0 ]; then
    tr -d '\r'
    return
  fi
  local _out _rc=0
  _out=$("$@") || _rc=$?
  _out=${_out//$'\r'/}
  [ -z "$_out" ] || printf '%s\n' "$_out"
  return "$_rc"
}

# ── Hashing ───────────────────────────────────────────────────────────────

# _lv_shasum — shasum's interface over coreutils' sha<N>sum, whose output is the
# same ("<hex>  -" or "<hex>  <file>"). Installed as shasum only when there is none.
_lv_shasum() {
  local _algo=1
  if [ "${1:-}" = "-a" ]; then _algo=$2; shift 2; fi
  "sha${_algo}sum" "$@"
}
if ! command -v shasum >/dev/null 2>&1; then
  shasum() { _lv_shasum "$@"; }
fi

# ── Processes ─────────────────────────────────────────────────────────────

# _lv_ps_msys <pid> <column> — one column of MSYS `ps -p`: pid ppid pgid command.
_lv_ps_msys() {
  ps -p "$1" 2>/dev/null | awk -v want="$2" -v pid="$1" '
    NR == 1 { next }
    {
      i = 1
      if ($1 !~ /^[0-9]+$/) i = 2          # a leading status flag (S, I, O)
      if ($i != pid) next
      if (want == "pid")  { print $i; found = 1; exit }
      if (want == "ppid") { print $(i + 1); found = 1; exit }
      if (want == "pgid") { print $(i + 2); found = 1; exit }
      # STIME is hh:mm:ss today and "Mon dd" before that.
      c = ($(i + 6) ~ /^[0-9]+:[0-9]+:[0-9]+$/) ? i + 7 : i + 8
      out = $c
      for (k = c + 1; k <= NF; k++) out = out " " $k
      print out; found = 1; exit
    }
    END { exit(found ? 0 : 1) }'
}

lv_ps_comm() {
  if lv_native_windows; then _lv_ps_msys "$1" command; return; fi
  ps -o comm= -p "$1" 2>/dev/null
}
lv_ps_ppid() {
  if lv_native_windows; then _lv_ps_msys "$1" ppid; return; fi
  ps -o ppid= -p "$1" 2>/dev/null
}
lv_ps_pgid() {
  if lv_native_windows; then _lv_ps_msys "$1" pgid; return; fi
  ps -o pgid= -p "$1" 2>/dev/null
}
lv_ps_command() {
  if lv_native_windows; then _lv_ps_msys "$1" command; return; fi
  ps -o command= -p "$1" 2>/dev/null
}
# No start time or state on MSYS: empty, with ps's own answer to "is it there".
lv_ps_start() {
  if lv_native_windows; then _lv_ps_msys "$1" pid >/dev/null; return; fi
  ps -o lstart= -p "$1" 2>/dev/null
}
lv_ps_stat() {
  if lv_native_windows; then _lv_ps_msys "$1" pid >/dev/null; return; fi
  ps -o stat= -p "$1" 2>/dev/null
}
