#!/usr/bin/env bash
# lv-runner-stop.sh <runner-pattern> [--dir <worktree>] [--dry-run]
#
# Stops a leaked test runner — THIS worktree's, and nobody else's.
#
# WHY THIS EXISTS
#
# /lv-verify's timeout recovery said `pkill -f '<test runner>'`. Under
# concurrent dispatch every worktree runs the same runner with the same
# argv, so the pattern matched all of them: a client's PLN-188 verify cleaned
# up after its own timeout and killed PLN-187's verify suite, running at the
# same moment in another worktree, which then had to start again (LVI-042).
#
# A process is this worktree's when it, or any process it descends from, has
# its working directory inside the worktree or names the worktree in its argv.
# A runner started by another worker descends from that worker's shell, in
# that worker's worktree, and is left alone. The caller's own ancestors (the
# shell, the agent session) are never touched, even when their argv happens
# to contain the pattern.
#
#   <runner-pattern>  what `pkill -f` used to get: a substring of the runner's
#                     argv (an extended regex, as pgrep reads it)
#   --dir <path>      the worktree (default: the git top level of the cwd)
#   --dry-run         list what would be stopped and stop nothing
#
# Each matched process and its descendants get TERM, then KILL after 5s.
#
# Output, last lines:
#   STOPPED=<n>       processes of this worktree that were signalled
#   LEFT_ALONE=<n>    matching processes that belong to another worktree —
#                     another worker's run; never kill those by hand
#   SURVIVORS=<n>     still alive after KILL (exit 1)
#
# Exit 0 nothing of this worktree's is left running, 1 something survived,
# 2 usage, 3 native Windows (Git Bash): it needs WSL2 there (LVI-105).

set -uo pipefail
# shellcheck source=lv-portable.sh
source "$(dirname "$0")/lv-portable.sh"

pattern=""; dir=""; dry=0
while [ $# -gt 0 ]; do
  case "$1" in
    --dir) dir="${2:-}"; shift 2 ;;
    --dry-run) dry=1; shift ;;
    -h|--help) sed -n '2,35p' "$0"; exit 0 ;;
    -*) echo "lv-runner-stop: unknown flag $1" >&2; exit 2 ;;
    *) [ -z "$pattern" ] || { echo "lv-runner-stop: one pattern only" >&2; exit 2; }
       pattern="$1"; shift ;;
  esac
done
lv_wsl_only lv-runner-stop.sh
[ -n "$pattern" ] || { echo "Usage: $0 <runner-pattern> [--dir <worktree>] [--dry-run]" >&2; exit 2; }
[ -n "$dir" ] || dir=$(git rev-parse --show-toplevel 2>/dev/null) || true
[ -n "$dir" ] && [ -d "$dir" ] || { echo "lv-runner-stop: no worktree (pass --dir)" >&2; exit 2; }
dir_l=$(cd "$dir" && pwd -L); dir_p=$(cd "$dir" && pwd -P)

# One snapshot of the process table: pid ppid args. Bash 3.2 (macOS) has no
# associative arrays, so every lookup is an awk over this snapshot.
SNAP=$(ps -Ao pid=,ppid=,args= 2>/dev/null)
chain() {   # chain <pid>: the pid and every ancestor, one per line, up to init
  printf '%s\n' "$SNAP" | awk -v p="$1" '
    { pp[$1] = $2 }
    END { n = 0; while (p != "" && p != 0 && n < 64) { print p; if (!(p in pp)) break; p = pp[p]; n++ } }'
}
args_of() { printf '%s\n' "$SNAP" | awk -v p="$1" '$1 == p { $1 = ""; $2 = ""; sub(/^ +/, ""); print; exit }'; }
cwd_of() {
  if [ -e "/proc/$1/cwd" ]; then readlink "/proc/$1/cwd" 2>/dev/null
  else lsof -a -p "$1" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p' | head -1
  fi
}
inside() {   # inside <path>
  case "$1" in
    "$dir_l"|"$dir_l"/*|"$dir_p"|"$dir_p"/*) return 0 ;;
  esac
  return 1
}

# The caller's own chain is never a target.
MINE=" $(chain $$ | tr '\n' ' ') "
YES=" "; NO=" "
ours() {   # ours <pid>: it or an ancestor is in the worktree
  local q a
  for q in $(chain "$1"); do
    [ "$q" = 1 ] && break
    case "$YES" in *" $q "*) return 0 ;; esac
    case "$NO" in *" $q "*) return 1 ;; esac
    a=$(args_of "$q")
    case "$a" in *"$dir_l"*|*"$dir_p"*) YES="$YES$q "; return 0 ;; esac
    if inside "$(cwd_of "$q")"; then YES="$YES$q "; return 0; fi
  done
  NO="$NO$1 "
  return 1
}

targets=""; left=0
for pid in $(pgrep -f -- "$pattern" 2>/dev/null); do
  case "$MINE" in *" $pid "*) continue ;; esac
  [ -n "$(args_of "$pid")" ] || continue   # gone since the snapshot
  if ours "$pid"; then targets="$targets $pid"; else left=$((left + 1)); fi
done

# And everything below them (a testhost under `dotnet test`), never the caller.
all=""
if [ -n "$targets" ]; then
  all=$(printf '%s\n' "$SNAP" | awk -v t="$targets" -v mine="$MINE" '
    { pp[$1] = $2; ids[++n] = $1 }
    END {
      m = split(t, a, " "); for (i = 1; i <= m; i++) T[a[i]] = 1
      m = split(mine, b, " "); for (i = 1; i <= m; i++) M[b[i]] = 1
      do { grew = 0
        for (i = 1; i <= n; i++) { p = ids[i]; if (!(p in T) && !(p in M) && (pp[p] in T)) { T[p] = 1; grew = 1 } }
      } while (grew)
      for (p in T) print p
    }' | tr '\n' ' ')
fi

count=0
for pid in $all; do
  count=$((count + 1))
  if [ $dry = 1 ]; then echo "would-stop $pid $(args_of "$pid")"; else echo "stop $pid $(args_of "$pid")"; fi
done
survivors=0
if [ $dry = 0 ] && [ $count -gt 0 ]; then
  kill -TERM $all 2>/dev/null
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    alive=0; for pid in $all; do kill -0 "$pid" 2>/dev/null && alive=1; done
    [ $alive = 0 ] && break; sleep 0.5
  done
  for pid in $all; do kill -0 "$pid" 2>/dev/null && kill -KILL "$pid" 2>/dev/null; done
  sleep 0.2
  for pid in $all; do
    if kill -0 "$pid" 2>/dev/null && [ "$(lv_ps_stat "$pid" | cut -c1)" != Z ]; then
      echo "survived $pid $(args_of "$pid")"; survivors=$((survivors + 1))
    fi
  done
fi
echo "STOPPED=$([ $dry = 1 ] && echo 0 || echo $count)"
echo "LEFT_ALONE=$left"
echo "SURVIVORS=$survivors"
[ $survivors = 0 ]
