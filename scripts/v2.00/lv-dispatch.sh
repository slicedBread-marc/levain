#!/usr/bin/env bash
# lv-dispatch.sh — one dispatcher per machine, WATCH-ONLY (the coordinator's
# LVI-118, step 1 of docs/proposals/global-coordinator.md). It starts nothing.
#
#   lv-dispatch.sh trial [hours]   begin watching; 72 hours by default
#   lv-dispatch.sh report          what it would have done beside what happened
#   lv-dispatch.sh status          is it on, and since when
#   lv-dispatch.sh stop            end the trial; its record stays
#   lv-dispatch.sh once            one look now, printed and not recorded
#   lv-dispatch.sh ensure          restart the watcher if a trial is on
#
# WHAT IT DOES
#
# Every minute it goes down the owner's project order (boosted plans first,
# lv-order.sh) and asks each project whose daemon is on what it would start,
# with that project's own `lv-orchestrate.sh --sweep --dry-run`. The first
# answer is the one job a real dispatcher would start now, and it stops there.
# That line is all it writes. The daemons carry on as before, and the report
# sets their real starts beside its picks.
#
# THE CLOCK starts at the first look with two projects on, since with one there
# is no order to test. It then runs for the hours given and ends by itself.
#
# IT CANNOT START ANYTHING: there is no call to lv-spawn.sh here, and no sweep
# without --dry-run. Git runs without its optional locks, so a look never makes
# a worker's commit wait.
#
# A project gets two minutes to answer. Three failures in a row set it aside
# for half an hour. Not in the trial: skipping a job that would only wait for
# the test queue, which changes how much is started and not whose turn it is.
#
# State: .claude/orchestrator/dispatch-trial/ (gitignored): on (the hours), begun,
# watch.pid, looks.tsv, projects, report. Seams: LV_DISPATCH_DIR,
# LV_DISPATCH_SECS, LV_DISPATCH_LIMIT, LV_DISPATCH_NO_WATCH, LV_ORDER_REGISTRY.
#
# Exit: 0 done · 1 usage or nothing to show · 3 refused.

set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SELF="$HERE/$(basename "$0")"
# shellcheck source=lv-orch-lib.sh
source "$HERE/lv-orch-lib.sh"

COORD="${LV_COORD_DIR:-$(wf_develop_root)}"
D="${LV_DISPATCH_DIR:-$COORD/.claude/orchestrator/dispatch-trial}"
SECS="${LV_DISPATCH_SECS:-60}"
LIMIT="${LV_DISPATCH_LIMIT:-120}"
TAB=$'\t'
export GIT_OPTIONAL_LOCKS=0

usage() { sed -n '2,12p' "$SELF" | sed 's/^# \{0,1\}//' >&2; exit 1; }
die() { echo "lv-dispatch: $1" >&2; exit "${2:-1}"; }
alive() { [ -n "${1:-}" ] && kill -0 "$1" 2>/dev/null; }
one_line() { head -1 "$1" 2>/dev/null; }

# ── The projects ──────────────────────────────────────────────────────────
# order_of_projects — "<name>TAB<path>", in the owner's order, for each project
# whose daemon is on. A project the order does not name comes after those it does.
order_of_projects() {
  local p name pid cfg
  while IFS= read -r p; do
    case "$p" in ''|\#*) continue ;; esac
    [ -d "$p" ] || continue
    cfg="$p/levain.yml"
    grep -qsE '^role:[[:space:]]*"?coordinator"?[[:space:]]*$' "$cfg" && continue
    pid=$(one_line "$p/.claude/orchestrator/daemon.pid")
    alive "$pid" || continue
    name=$(basename "$p")
    printf 'P\t%s\t%s\n' "$name" "$p"
  done <<< "${LV_ORDER_REGISTRY:-$("$HERE/lv-hook.sh" project-registry </dev/null 2>/dev/null)}" \
    | { [ -f "$(wf_order_file)" ] && awk -F'\t' '!/^#/ && $1 != "" { print "O\t" $1 }' "$(wf_order_file)"; cat; } \
    | awk -F'\t' '$1 == "O" { if (!($2 in r)) r[$2] = ++n; next }
                  { printf "%06d\t%s\t%s\n", ($2 in r ? r[$2] : 500000 + NR), $2, $3 }' | LC_ALL=C sort | cut -f2,3
}

# ask <path> — "<role>TAB<ID>" for each job that project would start now.
# Exit 1 when it failed or did not answer in time; everything it started for
# the answer is ended with it.
ask() {
  lv_strip_cr lv_python - "$LIMIT" "$1" <<'PY'
import os, re, signal, subprocess, sys
limit, path = float(sys.argv[1]), sys.argv[2]
env = {k: v for k, v in os.environ.items() if k not in ("CLAUDE_PROJECT_DIR", "_WF_DEVELOP_ROOT", "LV_COORD_DIR")}
try:
    p = subprocess.Popen(["scripts/lv-exec.sh", "lv-orchestrate.sh", "--sweep", "--dry-run"], cwd=path, env=env,
                         stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                         start_new_session=True)
except OSError:
    sys.exit(1)
try:
    out = p.communicate(timeout=limit)[0].decode("utf-8", "replace")
except subprocess.TimeoutExpired:
    os.killpg(p.pid, signal.SIGKILL)
    p.wait()
    sys.exit(1)
if p.returncode != 0:
    sys.exit(1)
for line in out.splitlines():
    m = re.match(r"\s*would spawn: (\S+) (\S+)", line) or re.match(r"\s*would resume (\S+) for ([^\s:]+)", line)
    if m:
        i = re.match(r"[A-Z]+-\d+", m[2])
        print(m[1], i[0] if i else m[2], sep="\t")
PY
}

# ── One look ──────────────────────────────────────────────────────────────
# look — one line: <epoch>TAB<state>TAB<free slots>TAB<seconds>TAB<project>TAB
# <role>TAB<ID>TAB<rank|boost>TAB<projects on, in order>TAB<those that failed>.
# state: pick · idle (nothing is ready) · limit (the usage limit is held).
look() {
  local t0 on names="" name path jobs hit="" state=idle by="" failed="" n i free=0 until_s boosts bname bid k
  t0=$(date +%s); on=$(order_of_projects)
  names=$(cut -f1 <<< "$on" | paste -sd, -)
  n=$(wf_slot_count workers)
  for ((i = 0; i < n; i++)); do [ -d "$(wf_slot_dir workers)/slot-$i" ] || free=$((free + 1)); done
  wf_load_held >/dev/null 2>&1 && free=0
  until_s=$(cut -f1 "$(wf_limit_hold_machine)" 2>/dev/null)
  if [[ "$until_s" =~ ^[0-9]+$ ]] && [ "$until_s" -gt "$t0" ]; then
    printf '%s\tlimit\t%s\t0\t\t\t\t\t%s\t\n' "$t0" "$free" "$names"; return 0
  fi

  ANSWERS=$(mktemp -d); mkdir -p "$ANSWERS/ok"
  # answer <name> <path> — its jobs, asked once a look.
  answer() {
    local f="$ANSWERS/$1" fails
    if [ ! -f "$f" ]; then
      fails=$(one_line "$D/fails/$1")   # <failures in a row> <set aside until>
      if [ "$(( $(cut -s -d' ' -f2 <<< "$fails") + 0 ))" -gt "$t0" ]; then : > "$f"
      elif ask "$2" > "$f"; then rm -f "$D/fails/$1"
      else
        : > "$f"; : > "$ANSWERS/ok/$1"
        if [ -d "$D" ]; then
          k=$(( ${fails%% *} + 1 )); mkdir -p "$D/fails"
          if [ "$k" -ge 3 ]; then printf '0 %s\n' "$((t0 + 1800))"; else printf '%s 0\n' "$k"; fi > "$D/fails/$1"
        fi
      fi
    fi
    cat "$f"
  }

  boosts=$(wf_boosts_live 2>/dev/null)
  while IFS=$'\t' read -r _ bname _ bid _; do
    [ -n "$bname" ] || continue
    path=$(awk -F'\t' -v w="$bname" '$1 == w { print $2 }' <<< "$on"); [ -n "$path" ] || continue
    jobs=$(answer "$bname" "$path")
    hit=$(awk -F'\t' -v w="$bid" '$2 == w && !n++' <<< "$jobs")
    if [ -n "$hit" ]; then name="$bname"; by=boost; state=pick; break; fi
  done <<< "$boosts"
  if [ -z "$hit" ]; then
    while IFS=$'\t' read -r name path; do
      [ -n "$name" ] || continue
      hit=$(answer "$name" "$path" | awk '!n++')
      if [ -n "$hit" ]; then by=rank; state=pick; break; fi
    done <<< "$on"
  fi
  failed=$(ls "$ANSWERS/ok" | paste -sd, -)
  rm -rf "${ANSWERS:?}"
  [ -n "$hit" ] || { name=""; hit="$TAB"; }
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$t0" "$state" "$free" "$(( $(date +%s) - t0 ))" "$name" "$hit" "$by" "$names" "$failed"
}

# ── The trial ─────────────────────────────────────────────────────────────
ends() { echo $(( $(one_line "$D/begun") + $(one_line "$D/on") * 3600 )); }

tick() {   # exit 1 once the trial is over
  local l
  l=$(look)
  date +%s > "$D/beat"
  if [ ! -f "$D/begun" ]; then
    case "$(cut -f9 <<< "$l")" in *,*) cut -f1 <<< "$l" > "$D/begun" ;; *) return 0 ;; esac
  fi
  printf '%s\n' "$l" >> "$D/looks.tsv"
  # Where each project's own events are, for the report.
  { cat "$D/projects" 2>/dev/null; order_of_projects; } | sort -u > "$D/projects.new" && mv -f "$D/projects.new" "$D/projects"
  [ "$(date +%s)" -lt "$(ends)" ]
}

watcher_alive() { alive "$(one_line "$D/watch.pid")"; }

ensure() {
  [ "${LV_UNATTENDED:-}" != 1 ] && [ -z "${LV_DISPATCH_NO_WATCH:-}" ] && [ -f "$D/on" ] && ! watcher_alive || return 0
  ( cd "$COORD" && LV_COORD_DIR="$COORD" exec nohup "$SELF" _watch ) >> "$D/watch.log" 2>&1 </dev/null &
  disown $! 2>/dev/null || true
}

watch() {
  if watcher_alive && [ "$(one_line "$D/watch.pid")" != $$ ]; then return 0; fi
  [ -f "$D/on" ] || { rm -f "$D/watch.pid"; return 0; }
  echo $$ > "$D/watch.pid"
  if ! tick; then finish; return 0; fi
  sleep "$SECS"
  # The same process, on whatever version is deployed by now.
  if [ -z "${LV_DISPATCH_DIR:-}" ] && [ -x "$COORD/scripts/lv-exec.sh" ]; then
    cd "$COORD" && exec scripts/lv-exec.sh lv-dispatch.sh _watch
  fi
  exec "$SELF" _watch
}

finish() {
  rm -f "$D/on" "$D/watch.pid"
  report > "$D/report" 2>&1
  "$HERE/lv-hook.sh" activity-log "the watch-only dispatcher trial is over: $(tail -1 "$D/report")" \
    --ref "lv-dispatch.sh report" >/dev/null 2>&1 </dev/null || true
}

trial() {
  local h="${1:-72}"
  [[ "$h" =~ ^[1-9][0-9]*$ ]] || usage
  [ ! -f "$D/on" ] || die "a trial is already on; see status" 3
  # The last trial's record is kept beside the new one.
  [ ! -s "$D/looks.tsv" ] || mv "$D" "$D-$(one_line "$D/begun")"
  mkdir -p "$D" || die "cannot write $D"
  rm -f "$D/begun" "$D/watch.pid"; echo "$h" > "$D/on"
  ensure
  echo "watching, and starting nothing. The $h hours begin when two projects are on."
}

status() {
  local b
  [ -d "$D" ] || { echo "no trial has been run"; return 0; }
  if [ ! -f "$D/on" ]; then echo "the trial is over: lv-dispatch.sh report"; return 0; fi
  watcher_alive && echo "watching (last look $(( $(date +%s) - $(one_line "$D/beat" || echo 0) + 0 ))s ago)" || echo "DOWN: on, but its watcher is not running (lv-dispatch.sh ensure)"
  if [ -f "$D/begun" ]; then b=$(ends); echo "$(wc -l < "$D/looks.tsv" | tr -d ' ') looks; ends $(wf_show_time "$b")"
  else echo "its $(one_line "$D/on") hours begin when two projects are on"; fi
}

# ── The report ────────────────────────────────────────────────────────────
report() {
  [ -s "$D/looks.tsv" ] || { echo "nothing recorded yet"; return 1; }
  lv_strip_cr lv_python - "$D" "$SECS" <<'PY'
import bisect, calendar, os, re, sys, time
d, secs = sys.argv[1], int(float(sys.argv[2]))
looks = []
for line in open(os.path.join(d, "looks.tsv"), errors="replace"):
    f = (line.rstrip("\n").split("\t") + [""] * 10)[:10]
    if f[0].isdigit():
        looks.append(dict(t=int(f[0]), state=f[1], free=int(f[2] or 0), secs=int(f[3] or 0), project=f[4], role=f[5],
                          id=f[6], by=f[7], on=[x for x in f[8].split(",") if x], failed=[x for x in f[9].split(",") if x]))
looks.sort(key=lambda l: l["t"])
first, last = looks[0]["t"], looks[-1]["t"]

starts, reasons = [], {}
for line in open(os.path.join(d, "projects"), errors="replace"):
    name, path = line.rstrip("\n").split("\t")
    try:
        events = open(os.path.join(path, ".claude/orchestrator/events.log"), errors="replace")
    except OSError:
        continue
    for e in events:
        f = e.rstrip("\n").split("\t")
        if len(f) < 4:
            continue
        try:
            t = calendar.timegm(time.strptime(f[0], "%Y-%m-%dT%H:%M:%SZ"))
        except ValueError:
            continue
        if not first <= t <= last + 1200:
            continue
        if f[1] == "spawn":
            starts.append(dict(t=t, project=name, id=f[2], role=f[3].split(" ")[0]))
        elif f[1] in ("skip", "held", "error", "stuck", "autonomy", "budget", "blocked", "gate-open"):
            reasons.setdefault((name, f[2]), []).append((t, f[3]))
starts.sort(key=lambda s: s["t"])

# Each real start, beside the last look before it.
times = [l["t"] for l in looks]
turn, unseen, ahead_ok, ahead_took = 0, 0, [], []
for s in [s for s in starts if s["t"] <= last]:
    l = looks[bisect.bisect_right(times, s["t"]) - 1]
    if l["state"] != "pick" or s["t"] - l["t"] > secs + 180:
        unseen += 1
    elif l["project"] == s["project"]:
        turn += 1
    elif l["by"] != "boost" and s["project"] in l["on"] and l["on"].index(s["project"]) < l["on"].index(l["project"]):
        unseen += 1   # ranked higher, and became ready after the look
    else:
        (ahead_ok if l["free"] >= 2 else ahead_took).append((s, l))

# Each thing it would have started: did its own daemon start it as well?
picks = {}
for l in looks:
    if l["state"] == "pick":
        picks.setdefault((l["project"], l["role"], l["id"]), []).append(l["t"])
never, waiting, started = [], [], 0
for (project, role, i), ts in picks.items():
    if any(s["project"] == project and s["id"] == i and s["role"] == role and s["t"] >= ts[0] - secs for s in starts):
        started += 1
    elif last - ts[-1] <= 2 * secs + 60 and last - ts[0] < 1200:
        waiting.append((project, role, i))
    else:
        why = [w for t, w in reasons.get((project, i), []) if t >= ts[0] - 3600]
        never.append((project, role, i, len(ts), why[-1] if why else "its daemon gave no reason"))

def when(t):
    return time.strftime("%b %d %H:%M", time.localtime(t))
def n(k, one, many=None):
    return f"{k} {one if k == 1 else many or one + 's'}"

took = sorted(l["secs"] for l in looks)
fails = {}
for l in looks:
    for p in l["failed"]:
        fails[p] = fails.get(p, 0) + 1
gaps = [(a, b) for a, b in zip(times, times[1:]) if b - a > secs + 600]
two = sum(len(l["on"]) > 1 for l in looks)
print(f"WATCH-ONLY DISPATCHER, {when(first)} to {when(last)}: {n(len(looks), 'look')}, {two} with two or more projects on")
print(f"A look took {took[len(took) // 2]}s usually, {took[-1]}s at most. No worker could start (slots taken, or load past its limit) in {sum(l['free'] == 0 for l in looks)}; the usage limit held {sum(l['state'] == 'limit' for l in looks)}.")
print()
print(f"What the projects really started: {len([s for s in starts if s['t'] <= last])}")
print(f"  {turn} were the project whose turn it was")
print(f"  {unseen} became ready between two looks, so nothing can be said")
print(f"  {len(ahead_ok)} went before a higher-ranked project with slots left for both")
print(f"  {len(ahead_took)} took the last free slot, or a full machine's next one, ahead of a higher-ranked project")
for s, l in ahead_took[:20]:
    print(f"      {when(s['t'])}  {s['project']} {s['role']} {s['id']}  before  {l['project']} {l['role']} {l['id']}{' (boosted)' if l['by'] == 'boost' else ''}")
if len(ahead_took) > 20:
    print(f"      and {len(ahead_took) - 20} more")
print()
print(f"What it would have started: {len(picks)}")
print(f"  {started} were started by their own project too")
if waiting:
    print(f"  {len(waiting)} are still waiting")
print(f"  {len(never)} never were" + (", and each needs a look: it may have been wrong to pick them" if never else ""))
for project, role, i, k, why in never[:20]:
    print(f"      {project} {role} {i}, seen {n(k, 'time')}: {why[:160]}")
if fails:
    print()
    print("Gave no answer: " + ", ".join(f"{p} {n(k, 'time')}" for p, k in sorted(fails.items())))
for a, b in gaps[:10]:
    print(f"No look from {when(a)} to {when(b)}")
print()
if not starts or two == 0:
    print("Too little happened to judge.")
elif never or fails:
    print("NOT READY for two projects: look at what is listed above first.")
elif not ahead_took:
    print("It picked nothing wrongly. No project took a slot out of turn, so one dispatcher would have changed little.")
else:
    print(f"READY for two projects: it picked nothing wrongly, and would have put {n(len(ahead_took), 'start')} in the owner's order.")
PY
}

cmd="${1:-status}"; [ $# -eq 0 ] || shift
case "$cmd" in
  status) status; exit 0 ;;
  report) report; exit $? ;;
  once) look | awk -F'\t' '{ if ($2 == "pick") print "would start " $5 " " $6 " " $7 ($8 == "boost" ? " (boosted)" : ""); else print ($2 == "limit" ? "the usage limit is held" : "nothing is ready")
          print "on, in order: " ($9 == "" ? "none" : $9) "; free worker slots: " $3 "; took " $4 "s" ($10 == "" ? "" : "; no answer from " $10) }'; exit 0 ;;
  ensure) ensure; exit 0 ;;
esac
[ "${LV_UNATTENDED:-}" != 1 ] || die "refused — a person starts and stops the trial, never an unattended worker" 3
case "$cmd" in
  trial) trial "${1:-72}" ;;
  stop) [ -f "$D/on" ] || die "no trial is on"; rm -f "$D/on"; report > "$D/report" 2>&1; echo "stopped; its watcher ends at its next look" ;;
  _watch) mkdir -p "$D"; watch ;;
  *) usage ;;
esac
