#!/usr/bin/env bash
# lv-resources.sh — what the machine is doing, which job is using it, and what
# each project's test runs have cost (the coordinator's LVI-119, first stage:
# record and show). Nothing here decides anything yet: admission is still the
# slots and maxLoad.
#
#   lv-resources.sh                 the machine, the running jobs, past runs
#   lv-resources.sh line            the machine in one line
#   lv-resources.sh save            write it where the rack reads it, one part a line:
#                                   "<label> TAB <value> TAB <ok|warn|bad|idle>"
#   lv-resources.sh history [project]   what past test runs cost
#   lv-resources.sh estimate <project> <full|filtered|smoke>
#                                   "<runs> <seconds> <cores> <peak MB>", the 90th
#                                   percentile of the last 20; exit 1 when under 3
#
# Used by lv-suite-run.sh:
#   lv-resources.sh _watch <pid> <file>    follow that process and everything it
#                                   starts, keeping its totals in <file>
#   lv-resources.sh _record <project> <stage> <scope> <result> <seconds> <file>
#
# HOW IT MEASURES
#
# CPU of a run is the processor time of its whole process tree, sampled every 5
# seconds; a child stays counted after its parent has gone. Processes that live
# and die between two samples are missed, so CPU reads a little low. Memory is
# the sum of resident sizes, which counts shared pages more than once, so it
# reads high. Work done inside a container VM belongs to the VM, not the run.
#
# Memory free is what the system says it could give out (macOS memory pressure,
# Linux MemAvailable), not the free pages, which are always few.
#
# History: <cache>/levain/usage.tsv, one line per finished run, machine-wide. A
# reused verdict and a run that never started leave no line.
#
# Seams: LV_RESOURCES_SECS (5), LV_RESOURCES_PS (a file in place of `ps`).
# Exit: 0 done · 1 usage, no history, or no Python.

set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lv-orch-lib.sh
source "$HERE/lv-orch-lib.sh"
CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/levain"
USAGE="$CACHE/usage.tsv"
export LV_RESOURCES_SECS="${LV_RESOURCES_SECS:-5}"

py() { lv_has_python || { echo "lv-resources: needs Python 3" >&2; return 1; }; lv_strip_cr lv_python - "$@" <<'PY'
import os, re, shutil, subprocess, sys, time

def run(*a):
    try: return subprocess.run(a, capture_output=True, text=True, env={**os.environ, "LC_ALL": "C"}).stdout
    except OSError: return ""

def secs(t):                      # [dd-]hh:mm:ss or mm:ss.cc
    d, _, t = t.rpartition("-")
    s = 0.0
    for p in t.split(":"): s = s * 60 + float(p)
    return s + int(d or 0) * 86400

def procs():                      # pid -> (ppid, %cpu, rss KB, cpu seconds)
    f = os.environ.get("LV_RESOURCES_PS")
    out = open(f).read() if f else run("ps", "-A", "-o", "pid=,ppid=,%cpu=,rss=,time=")
    r = {}
    for line in out.splitlines():
        try:
            pid, pp, c, m, t = line.split()
            r[int(pid)] = (int(pp), float(c), int(m), secs(t))
        except ValueError: pass
    return r

def tree(ps, roots, skip=()):     # every live descendant of the roots, and them
    kids = {}
    for pid, v in ps.items(): kids.setdefault(v[0], []).append(pid)
    seen, todo = set(), [p for p in roots if p in ps]
    while todo:
        p = todo.pop()
        if p in seen or p in skip: continue
        seen.add(p); todo += kids.get(p, [])
    return seen

def dur(s):
    s = int(s)
    return f"{s}s" if s < 90 else f"{s/60:.0f} min" if s < 5400 else f"{s/3600:.1f} h"
def gb(mb): return f"{mb/1024:.1f} GB" if mb >= 1000 else f"{mb:.0f} MB"

def machine(ps):
    cores = os.cpu_count() or 1
    if sys.platform == "darwin":
        cpu = sum(v[1] for v in ps.values()) / cores
        total = int(run("sysctl", "-n", "hw.memsize") or 0) / 2**20
        m = re.search(r"free percentage: (\d+)", run("memory_pressure", "-Q"))
        free = total * int(m[1]) / 100 if m else None
        m = re.search(r"used = ([\d.]+)M", run("sysctl", "-n", "vm.swapusage"))
        swap = float(m[1]) if m else 0
    else:
        def stat():
            v = [int(x) for x in open("/proc/stat").readline().split()[1:]]
            return sum(v), v[3] + v[4]
        try:
            a = stat(); time.sleep(0.3); b = stat()
            cpu = 100 * (1 - (b[1] - a[1]) / max(1, b[0] - a[0]))
            i = {l.split(":")[0]: int(l.split()[1]) / 1024 for l in open("/proc/meminfo")}
            total, free, swap = i["MemTotal"], i.get("MemAvailable"), i["SwapTotal"] - i["SwapFree"]
        except (OSError, KeyError): cpu, total, free, swap = 0, 0, None, 0
    return cores, min(100, cpu), total, free, swap

def slots(d):
    out = []
    try: names = sorted(os.listdir(d))
    except OSError: return out
    for n in names:
        if not n.startswith("slot-"): continue
        try: i = dict(l.rstrip("\n").split("=", 1) for l in open(f"{d}/{n}/info") if "=" in l)
        except OSError: continue
        if i.get("pid", "").isdigit(): out.append(i)
    return out

def history(path, project=None):  # (project, scope) -> runs, oldest first
    h = {}
    try: lines = open(path).read().splitlines()
    except OSError: return h
    for l in lines:
        f = l.split("\t")
        if len(f) != 9 or (project and f[1] != project): continue
        try: h.setdefault((f[1], f[3]), []).append(tuple(float(x) for x in f[5:9]))
        except ValueError: pass
    return h

def high(v, q=0.9):
    v = sorted(v); return v[min(len(v) - 1, int(q * len(v)))]
def estimate(runs):               # seconds, average cores, peak MB
    r = runs[-20:]
    return high([x[0] for x in r]), high([x[1] / max(1, x[0]) for x in r]), high([x[3] for x in r])

def level(v, warn, bad): return "bad" if v >= bad else "warn" if v >= warn else "ok"
def parts(ps, d):                 # (label, value, level): used/total, the worst first to be read
    cores, cpu, total, free, swap = machine(ps)
    load, g = os.getloadavg()[0], 1024
    out = [("cpu", f"{cpu:.0f}%", level(cpu, 75, 95)),
           ("load", f"{load:.1f}/{cores}", level(load / cores, 1, 2))]
    if free is None: out.append(("mem", "?", "idle"))
    else:
        used = total - free
        out.append(("mem", f"{used/g:.0f}/{total/g:.0f}G", level(used / max(1, total), 0.75, 0.9)))
    # Under half a gigabyte is what any long-running system parks there.
    if swap >= 512: out.append(("swap", f"{swap/g:.1f}G", level(swap / max(1, total), 0.05, 0.25)))
    try:
        left = shutil.disk_usage(d["coord"]).free / 2**30
        out.append(("disk", (f"{left/1024:.1f}T" if left >= 1000 else f"{left:.0f}G") + " free", level(-left, -60, -20)))
    except OSError: out.append(("disk", "?", "idle"))
    # Every slot taken is a busy machine, not a sick one: yellow, never red.
    for name, where, n in (("tests", "full", "nfull"), ("quick", "scoped", "nscoped"), ("workers", "workers", "nworkers")):
        used = len(slots(d[where]))
        out.append((name, f"{used}/{d[n]}", "idle" if not used else "warn" if used >= int(d[n]) else "ok"))
    return out

def line(ps, d):
    tty = sys.stdout.isatty() and not os.environ.get("NO_COLOR")
    c = {"ok": "\033[32m", "warn": "\033[33m", "bad": "\033[1;31m", "idle": "\033[2m"}
    return " · ".join(f"\033[2m{a}\033[0m {c[l]}{v}\033[0m" if tty else f"{a} {v}" for a, v, l in parts(ps, d))

def show_history(h):
    if not h: print("  no test run has been measured yet"); return
    print(f"  {'project':<18}{'scope':<10}{'runs':>5}{'usual':>9}{'long':>9}{'cores':>7}{'peak memory':>13}")
    for (p, s), r in sorted(h.items(), key=lambda x: -high([y[0] for y in x[1]], 0.5)):
        t, c, m = estimate(r)
        print(f"  {p:<18}{s:<10}{len(r):>5}{dur(high([x[0] for x in r[-20:]], 0.5)):>9}{dur(t):>9}{c:>7.1f}{gb(m):>13}")

def watch(root, path):
    every, first, last, dead, peak_c, peak_m = float(os.environ["LV_RESOURCES_SECS"]), {}, {}, 0.0, 0.0, 0
    mine, was, t0, known = os.getpid(), 0.0, time.time(), {root}
    prev = t0
    while True:
        ps = procs()
        if root not in ps: return
        # What it started and has lost since still counts, while it lives.
        known = tree(ps, known, skip={mine, os.getppid()}) | {root}
        for p in list(last):
            if p not in ps or ps[p][3] < last[p]: dead += last.pop(p) - first.pop(p)
        for p in known:
            if p not in ps: continue
            # The root was there before the watch; all else began under it.
            first.setdefault(p, ps[p][3] if p == root and not last else 0.0)
            last[p] = ps[p][3]
        cpu, now = dead + sum(last[p] - first[p] for p in last), time.time()
        if now - prev >= 1: peak_c, was, prev = max(peak_c, (cpu - was) / (now - prev)), cpu, now
        peak_m = max(peak_m, sum(ps[p][2] for p in known if p in ps) // 1024)
        with open(path + ".tmp", "w") as f: f.write(f"{cpu:.0f}\t{peak_c:.1f}\t{peak_m}\n")
        os.replace(path + ".tmp", path)
        until = time.time() + every
        while time.time() < until:       # gone with the run, not up to 5 s after it
            try: os.kill(root, 0)
            except OSError: return
            time.sleep(min(0.2, every))

cmd, coord, full, scoped, workers, nfull, nscoped, nworkers, usage, *args = sys.argv[1:]
d = dict(coord=coord, full=full, scoped=scoped, workers=workers, nfull=nfull, nscoped=nscoped, nworkers=nworkers)
if cmd == "watch": watch(int(args[0]), args[1])
elif cmd == "line": print(line(procs(), d))
elif cmd == "parts": print("\n".join("\t".join(p) for p in parts(procs(), d)))
elif cmd == "history": show_history(history(usage, args[0] if args else None))
elif cmd == "estimate":
    r = history(usage, args[0]).get((args[0], args[1]), [])
    if len(r) < 3: sys.exit(1)
    t, c, m = estimate(r); print(f"{len(r)} {t:.0f} {c:.1f} {m:.0f}")
elif cmd == "show":
    ps, h = procs(), history(usage)
    print(line(ps, d)); print("\nRunning now")
    suites = [("full", i) for i in slots(full)] + [("scoped", i) for i in slots(scoped)]
    taken, rows = set(), []
    for kind, i in suites:
        t = tree(ps, [int(i["pid"])]); taken |= t; rows.append((kind, i, t))
    # A worker that waits on its own test run is not charged for it twice.
    rows += [("worker", i, tree(ps, [int(i["pid"])], skip=taken)) for i in slots(workers)]
    if not rows: print("  nothing")
    for kind, i, t in rows:
        ran = 0
        try:
            import calendar
            ran = time.time() - calendar.timegm(time.strptime(i["started"], "%Y-%m-%dT%H:%M:%SZ"))
        except (KeyError, ValueError): pass
        note = ""
        if kind == "full" and len(h.get((i.get("project"), "full"), [])) >= 3:
            e = estimate(h[(i["project"], "full")])[0]
            note = f"  usually up to {dur(e)}" + (" — far over" if ran > 1.5 * e else "")
        what = "worker" if kind == "worker" else f"tests ({kind})"
        print(f"  {i.get('project', '?'):<18}{what:<16}{i.get('stage', ''):<22}{dur(ran):>8}"
              f"{sum(ps[p][1] for p in t)/100:>6.1f} cores{gb(sum(ps[p][2] for p in t)/1024):>10}{note}")
    print("\nPast test runs (waiting for a slot not counted)"); show_history(h)
PY
}
with() {   # <python command> [args]
  local c="$1"; shift
  py "$c" "$(wf_develop_root)" "$(wf_slot_dir)" "$(wf_slot_dir scoped)" "$(wf_slot_dir workers)" \
    "$(wf_slot_count)" "$(wf_slot_count scoped)" "$(wf_slot_count workers)" "$USAGE" "$@"
}

case "${1:-show}" in
  show) with show ;;
  line) with line ;;
  save)
    mkdir -p "$CACHE" && with parts > "$CACHE/resources.$$" 2>/dev/null \
      && mv -f "$CACHE/resources.$$" "$CACHE/resources" || { rm -f "$CACHE/resources.$$"; exit 1; } ;;
  history) shift; with history "$@" ;;
  estimate) [ $# -eq 3 ] || exit 1; with estimate "$2" "$3" ;;
  _watch) [ $# -eq 3 ] || exit 1; py watch - - - - 0 0 0 - "$2" "$3" 2>/dev/null ;;
  _record)
    [ $# -eq 7 ] && [ -s "$7" ] && mkdir -p "$CACHE" || exit 1
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$2" "$3" "$4" "${5%% *}" "$6" "$(cat "$7")" >> "$USAGE" ;;
  *) sed -n '2,19p' "$0" >&2; exit 1 ;;
esac
