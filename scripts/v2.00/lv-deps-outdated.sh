#!/usr/bin/env bash
# lv-deps-outdated.sh [--tree <dir>] | --due
#
# Dependencies and runtimes are kept current on a schedule, not only when an
# advisory forces it (a client's LVI-086). LVI-071/079 scan for vulnerable
# packages; nothing checked outdated ones, so upgrades piled up into risky
# majors.
#
# The daily scan of main (lv-security-daily.sh) calls this on the 1st of each
# month — or the first daily scan after it, when the machine was off — in its
# detached worktree of main (--tree). It runs
# deps.outdated_command there — empty means detected: `dotnet list <sln>
# package --outdated` when there is a .sln/.slnx (else each .csproj), and/or
# `npm outdated --json` when there is a package.json. Direct dependencies only
# (both tools' default). A custom command may print either tool's output, or
# `<package>\t<from>\t<to>` lines.
#
#   patch and minor updates → ONE grouped Low bug `deps: monthly update YYYY-MM`
#       (agent:deps) listing package, from, to. Skipped, with an event, while
#       last month's grouped bug is still open. It may take the operator's
#       standing trusted lane (lane.default); nothing else here does
#   each major → its own Medium bug `deps: <pkg> <from>→<to> major`, deduped by
#       title against open bugs, normal lane
#   the runtime — TargetFramework (netN.M), package.json engines.node, a
#       Dockerfile FROM tag of a dotnet or node image — is a major, filed only
#       when the project is at least one major behind the newest generally
#       available release still in support (.NET release metadata, the Node
#       release schedule; LV_DEPS_LATEST_DOTNET / LV_DEPS_LATEST_NODE override)
#
# What is NOT filed (the coordinator's LVI-108), each with an event:
#   - a NuGet major whose package has builds only for a newer .NET than the
#     project targets: it cannot be restored there. Read from the package's
#     nuspec (LV_DEPS_NUGET_URL overrides the feed); one that cannot be read, a
#     private feed's, is filed as before
#   - a major, or a runtime, already closed as won't-fix. The decision covers
#     that target major (0.x: that minor), so the next major is filed again
#   - a runtime major on a held runtime: deps.hold_runtime in levain.yml, else
#     in the operator's ~/.config/levain/config.yml for every project on the
#     machine. `dotnet:10 node:24` holds the projects ON those majors; a project
#     on another is not held. No expiry: it stands until it is removed. `none`
#     in levain.yml opts a project out of the operator's
#   For the first two the newest usable release below that major is offered
#   instead, because the tool reports only the newest of all and would
#   otherwise hide every patch of the line the project stays on.
#   The vulnerability scan (lv-security-scan.sh) reads none of this.
#
# .levain/deps-ignore.txt — LVI-071's allowlist format and rule:
#   `<package | package@version | runtime:dotnet | runtime:node> <expires YYYY-MM-DD> <reason>`
#   An entry with no expiry or one more than 90 days out is invalid; an
#   expired one stops ignoring.
# Never auto-merges: it only files bugs, which go through the pipeline.
#
#   --due          exit 0 (printing why) when this month's run has not happened,
#                  1 when it has
#
# Output ends DEPS_OUTDATED=<n patch/minor> grouped, <m> major, <r> runtime; <f> filed[; <h> held]
# Exit 0 · 2 usage.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lv-orch-lib.sh
source "$SELF_DIR/lv-orch-lib.sh"

tree=""; mode=run
while [ $# -gt 0 ]; do
  case "$1" in
    --tree) tree="${2:?--tree requires a directory}"; shift 2 ;;
    --due) mode=due; shift ;;
    -h|--help) wf_usage; exit 0 ;;
    *) wf_bad_option "$1" ;;
  esac
done

ROOT="$(wf_develop_root)"
SD="$(wf_orch_dir)/security"; mkdir -p "$SD"
STATE="$SD/deps.state"
today="${LV_DEPS_TODAY:-$(date +%Y-%m-%d)}"
month="${today:0:7}"

if [ "$mode" = due ]; then
  [ "$(cut -f1 "$STATE" 2>/dev/null | head -1)" = "$month" ] && exit 1
  echo "monthly dependency check ($month)"; exit 0
fi

[ -n "$tree" ] || tree="$ROOT"
cd "$tree" || exit 0
printf '%s\t%s\trunning\n' "$month" "$(wf_now)" > "$STATE"

# ── Ignores (LVI-071's rule) ────────────────────────────────────────────────
ign_file="$ROOT/.levain/deps-ignore.txt"
limit=$(date -j -v+90d -f %Y-%m-%d "$today" +%Y-%m-%d 2>/dev/null || date -d "$today +90 days" +%Y-%m-%d 2>/dev/null || echo 9999-12-31)
ignores=""
if [ -f "$ign_file" ]; then
  while read -r id exp _; do
    case "$id" in ''|\#*) continue ;; esac
    [[ "$exp" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || { wf_event deps "—" "deps-ignore '$id' has no expiry — invalid, ignored"; continue; }
    [[ "$exp" > "$limit" ]] && { wf_event deps "—" "deps-ignore '$id' expires $exp, more than 90 days out — invalid, ignored"; continue; }
    [[ "$exp" < "$today" ]] && continue
    ignores+="$id"$'\n'
  done < "$ign_file"
fi
ignored() {   # ignored <pkg> <to>
  printf '%s' "$ignores" | grep -ixF -- "$1" >/dev/null || printf '%s' "$ignores" | grep -ixF -- "$1@$2" >/dev/null
}

# ── Outdated packages → "<pkg>\t<from>\t<to>\t<.NET major, NuGet only>" ─────
parse() {   # stdin: dotnet text, npm JSON or TSV
  lv_strip_cr lv_python -c '
import json, re, sys
t = sys.stdin.read()
s = t.strip()
if s.startswith("{"):
    try:
        for k, v in json.loads(s).items():
            if isinstance(v, list): v = v[0] if v else {}
            frm = v.get("current") or v.get("wanted"); to = v.get("latest")
            if frm and to and frm != to: print("%s\t%s\t%s" % (k, frm, to))
    except ValueError: pass
    sys.exit(0)
tfm = ""
for line in t.splitlines():
    m = re.match(r"^\s*\[([^\]]+)\]", line)
    if m:
        v = re.match(r"net(\d+)\.\d", m.group(1)); tfm = v.group(1) if v else ""
        continue
    m = re.match(r"^\s*>\s*(\S+)\s+(\S+)\s+(\S+)\s+(\S+)", line)
    if m:
        # "Not found at the sources" is no version (LVI-021, from a client).
        if m.group(3) != m.group(4) and m.group(4)[0].isdigit(): print("%s\t%s\t%s\t%s" % (m.group(1), m.group(3), m.group(4), tfm))
        continue
    p = line.split("\t")
    if len(p) == 3 and p[1] != p[2]: print(line)
'
}
outdated=""
cmd=$(wf_cfg deps.outdated_command "")
if [ -n "$cmd" ]; then
  outdated=$(bash -c "$cmd" 2>/dev/null </dev/null | parse)
else
  sln=$(ls *.sln *.slnx 2>/dev/null | head -1)
  if [ -n "$sln" ] && command -v dotnet >/dev/null 2>&1; then
    outdated+=$(dotnet list "$sln" package --outdated 2>/dev/null </dev/null | parse)$'\n'
  elif command -v dotnet >/dev/null 2>&1; then
    for p in $(git ls-files '*.csproj' 2>/dev/null); do
      outdated+=$(dotnet list "$p" package --outdated 2>/dev/null </dev/null | parse)$'\n'
    done
  fi
  if [ -f package.json ] && command -v npm >/dev/null 2>&1; then
    outdated+=$(npm outdated --json 2>/dev/null </dev/null | parse)$'\n'
  fi
fi
outdated=$(printf '%s\n' "$outdated" | grep . | sort -u)

major_of() { printf '%s' "$1" | sed -E 's/^[^0-9]*//; s/[^0-9].*$//'; }
minor_of() { printf '%s' "$1" | sed -E 's/^[^0-9]*[0-9]+\.?//; s/[^0-9].*$//'; }
is_major() {   # is_major <from> <to>
  local fm tm; fm=$(major_of "$1"); tm=$(major_of "$2")
  [ -n "$fm" ] && [ -n "$tm" ] && { [ "$tm" -gt "$fm" ] || { [ "$fm" -eq 0 ] && [ "$tm" -eq 0 ] && [ "$(minor_of "$2")" != "$(minor_of "$1")" ]; }; }
}

# ── Majors already decided, or that cannot be used (LVI-108) ────────────────
line_of() { local m; m=$(major_of "$1"); if [ "$m" = 0 ]; then printf '0.%s' "$(minor_of "$1")"; else printf '%s' "$m"; fi; }
# "<package>\t<target line>" of every major closed as won't-fix.
declined=""
while IFS= read -r f; do
  [ -n "$f" ] || continue
  t=$(sed -nE '1,5s/^# deps: (.+) [^ ]+→([^ ]+) major$/\1	\2/p' "$f" | head -1)
  [ -n "$t" ] && declined+="${t%%$'\t'*}"$'\t'"$(line_of "${t#*$'\t'}")"$'\n'
done < <(grep -lE "^Closed as won't-fix:" "$ROOT"/bugs/closed/*/bug.md 2>/dev/null)
declined_major() { printf '%s' "$declined" | grep -ixF -- "$1"$'\t'"$(line_of "$2")" >/dev/null; }

NUGET="${LV_DEPS_NUGET_URL:-https://api.nuget.org/v3-flatcontainer}"
lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
needs_newer_dotnet() {   # needs_newer_dotnet <pkg> <version> <.NET major> — 0 only when the nuspec says so
  [ -n "$3" ] || return 1
  local id v; id=$(lower "$1"); v=$(lower "$2")
  [ "$(curl -fsS -m 20 "$NUGET/$id/$v/$id.nuspec" 2>/dev/null | LV_HAVE="$3" lv_strip_cr lv_python -c '
import os, re, sys
t = re.sub(r"<!--.*?-->", "", sys.stdin.read(), flags=re.S)
have = int(os.environ["LV_HAVE"])
groups = re.findall(r"<group\b([^>]*)>", t)
# A group with no framework, or for anything but .NET 5+, is not a newer .NET.
need = []
for g in groups:
    m = re.search(r"targetFramework\s*=\s*[\"\x27](?:net|\.NETCoreApp)(\d+)\.\d", g)
    need.append(int(m.group(1)) if m else 0)
print("yes" if need and min(need) > have else "no")' 2>/dev/null)" = yes ]
}
below() {   # below <pkg> <from> <refused version> — newest stable release of each line in between, newest first
  local id; id=$(lower "$1")
  curl -fsS -m 20 "$NUGET/$id/index.json" 2>/dev/null | LV_FROM="$2" LV_TO="$3" lv_strip_cr lv_python -c '
import json, os, re, sys
def key(v): return tuple((list(map(int, re.findall(r"\d+", v.split("+")[0].split("-")[0]))) + [0] * 4)[:4])
def line(k): return k[:2] if k[0] == 0 else k[:1]
try: vs = json.load(sys.stdin)["versions"]
except Exception: sys.exit(0)
lo, hi = key(os.environ["LV_FROM"]), key(os.environ["LV_TO"]); best = {}
for v in vs:
    k = key(v)
    if "-" in v or k <= lo or k >= hi or line(k) == line(hi): continue
    if line(k) not in best or k > best[line(k)][0]: best[line(k)] = (k, v)
for k, v in sorted(best.values(), reverse=True): print(v)' 2>/dev/null
}

grouped=""; majors=""; held=0
while IFS=$'\t' read -r pkg from to net; do
  [ -n "$pkg" ] || continue
  ignored "$pkg" "$to" && continue
  if is_major "$from" "$to"; then
    why=""
    if declined_major "$pkg" "$to"; then why="closed as won't-fix"
    elif needs_newer_dotnet "$pkg" "$to" "$net"; then why="no build for .NET $net"; fi
    if [ -n "$why" ]; then
      held=$((held + 1)); alt=""
      if [ -n "$net" ]; then
        for v in $(below "$pkg" "$from" "$to"); do
          is_major "$from" "$v" && declined_major "$pkg" "$v" && continue
          needs_newer_dotnet "$pkg" "$v" "$net" && continue
          alt="$v"; break
        done
      fi
      wf_event deps "—" "$pkg ${from}→${to} not filed: $why${alt:+; $alt offered instead}"
      { [ -n "$alt" ] && ! ignored "$pkg" "$alt"; } || continue
      to="$alt"
    fi
  fi
  if is_major "$from" "$to"; then
    majors+="$pkg"$'\t'"$from"$'\t'"$to"$'\n'
  else
    grouped+="$pkg"$'\t'"$from"$'\t'"$to"$'\n'
  fi
done <<< "$outdated"
# One package in projects on different .NETs reads as several rows.
grouped=$(printf '%s' "$grouped" | sort -u); grouped+="${grouped:+$'\n'}"
majors=$(printf '%s' "$majors" | sort -u); majors+="${majors:+$'\n'}"

# ── Runtimes ────────────────────────────────────────────────────────────────
latest_dotnet() {
  [ -n "${LV_DEPS_LATEST_DOTNET:-}" ] && { printf '%s' "$LV_DEPS_LATEST_DOTNET"; return; }
  curl -fsS -m 20 https://dotnetcli.blob.core.windows.net/dotnet/release-metadata/releases-index.json 2>/dev/null | lv_strip_cr lv_python -c '
import json, sys
try:
    rel = json.load(sys.stdin)["releases-index"]
    ok = [int(r["channel-version"].split(".")[0]) for r in rel if r.get("support-phase") in ("active", "maintenance")]
    print(max(ok))
except Exception: pass' 2>/dev/null
}
latest_node() {
  [ -n "${LV_DEPS_LATEST_NODE:-}" ] && { printf '%s' "$LV_DEPS_LATEST_NODE"; return; }
  curl -fsS -m 20 https://raw.githubusercontent.com/nodejs/Release/main/schedule.json 2>/dev/null | LV_TODAY="$today" lv_strip_cr lv_python -c '
import json, os, sys
try:
    t = os.environ["LV_TODAY"]; d = json.load(sys.stdin)
    ok = [int(k.lstrip("v").split(".")[0]) for k, v in d.items() if k.startswith("v") and not k.startswith("v0") and v.get("start", "9") <= t < v.get("end", "0")]
    print(max(ok))
except Exception: pass' 2>/dev/null
}
hold=$(wf_cfg deps.hold_runtime ""); [ -n "$hold" ] || hold=$(wf_operator_cfg deps.hold_runtime "")
for h in ${hold//,/ }; do
  [[ "$h" =~ ^((dotnet|node):[0-9]+|none)$ ]] || wf_event deps "—" "deps.hold_runtime '$h' is not dotnet:<major>, node:<major> or none — ignored"
done
add_runtime() {   # add_runtime <name> <hold key> <from> <to>
  local why=""
  if [[ " ${hold//,/ } " == *" $2:$3 "* ]]; then why="held by deps.hold_runtime"
  elif declined_major "$1" "$4"; then why="closed as won't-fix"; fi
  if [ -n "$why" ]; then held=$((held + 1)); wf_event deps "—" "$1 $3→$4 not filed: $why"; return; fi
  runtimes+="$1"$'\t'"$3"$'\t'"$4"$'\n'
}
runtimes=""   # "<name>\t<from>\t<to>"
dn_have=""; nd_have=""
for p in $(git ls-files '*.csproj' 2>/dev/null); do
  v=$(sed -nE 's/.*<TargetFrameworks?>[^<]*net([0-9]+)\.[0-9]+.*/\1/p' "$p" | head -1)
  [ -n "$v" ] && { [ -z "$dn_have" ] || [ "$v" -lt "$dn_have" ]; } && dn_have="$v"
done
for f in $(git ls-files 'Dockerfile' '*/Dockerfile' '*.Dockerfile' 2>/dev/null); do
  while read -r img; do
    tag=${img##*:}; [ "$tag" = "$img" ] && continue
    m=$(printf '%s' "$tag" | sed -nE 's/^([0-9]+).*/\1/p'); [ -n "$m" ] || continue
    case "$img" in
      *dotnet*) { [ -z "$dn_have" ] || [ "$m" -lt "$dn_have" ]; } && dn_have="$m" ;;
      node:*|*/node:*) { [ -z "$nd_have" ] || [ "$m" -lt "$nd_have" ]; } && nd_have="$m" ;;
    esac
  done < <(sed -nE 's/^[[:space:]]*FROM[[:space:]]+(--platform=[^[:space:]]+[[:space:]]+)?([^[:space:]]+).*/\2/Ip' "$f")
done
if [ -f package.json ]; then
  v=$(lv_strip_cr lv_python -c 'import json,re; e=json.load(open("package.json")).get("engines",{}).get("node",""); m=re.search(r"(\d+)", e); print(m.group(1) if m else "")' 2>/dev/null)
  [ -n "$v" ] && { [ -z "$nd_have" ] || [ "$v" -lt "$nd_have" ]; } && nd_have="$v"
fi
if [ -n "$dn_have" ] && ! printf '%s' "$ignores" | grep -ixF runtime:dotnet >/dev/null; then
  want=$(latest_dotnet)
  if [ -z "$want" ]; then wf_event deps "—" "runtime check skipped: .NET release metadata unreachable"
  elif [ "$dn_have" -lt "$want" ]; then add_runtime .NET dotnet "$dn_have" "$want"; fi
fi
if [ -n "$nd_have" ] && ! printf '%s' "$ignores" | grep -ixF runtime:node >/dev/null; then
  want=$(latest_node)
  if [ -z "$want" ]; then wf_event deps "—" "runtime check skipped: Node release schedule unreachable"
  elif [ "$nd_have" -lt "$want" ]; then add_runtime Node node "$nd_have" "$want"; fi
fi

# ── Filing ──────────────────────────────────────────────────────────────────
cd "$ROOT" || exit 0
open_title() { grep -rlsxF -- "# $1" bugs/open/*/bug.md bugs/triaged/*/bug.md 2>/dev/null | head -1; }
filed=0
n_g=$(printf '%s' "$grouped" | grep -c . || true); n_m=$(printf '%s' "$majors" | grep -c . || true); n_r=$(printf '%s' "$runtimes" | grep -c . || true)

if [ "$n_g" -gt 0 ]; then
  y=${month:0:4}; mo=$((10#${month:5:2} - 1)); [ "$mo" -eq 0 ] && { mo=12; y=$((y - 1)); }
  prev=$(printf '%04d-%02d' "$y" "$mo")
  if [ -n "$(open_title "deps: monthly update $prev")" ]; then
    wf_event deps "—" "monthly update skipped: last month's ($prev) grouped bug is still open"
  elif [ -z "$(open_title "deps: monthly update $month")" ]; then
    list=$(printf '%s' "$grouped" | awk -F'\t' 'NF == 3 { printf "- %s %s → %s\n", $1, $2, $3 }')
    # The grouped bug alone may carry the operator's standing trusted lane.
    if LV_DEPS_GROUPED=1 "$SELF_DIR/lv-bug-new.sh" "deps: monthly update $month" --severity Low --source agent:deps --regresses pre-existing \
         --description "Patch and minor updates of direct dependencies, found by the monthly check of main:
$list" >/dev/null 2>&1; then filed=$((filed + 1)); fi
  fi
fi
while IFS=$'\t' read -r pkg from to; do
  [ -n "$pkg" ] || continue
  t="deps: $pkg ${from}→${to} major"
  [ -n "$(open_title "$t")" ] && continue
  "$SELF_DIR/lv-bug-new.sh" "$t" --severity Medium --source agent:deps --lane normal --regresses pre-existing \
    --description "A major update of a direct dependency: $pkg $from → $to. Read its release notes for breaking changes." \
    >/dev/null 2>&1 && filed=$((filed + 1))
done <<< "$majors"
while IFS=$'\t' read -r rt from to; do
  [ -n "$rt" ] || continue
  t="deps: $rt ${from}→${to} major"
  [ -n "$(open_title "$t")" ] && continue
  "$SELF_DIR/lv-bug-new.sh" "$t" --severity Medium --source agent:deps --lane normal --regresses pre-existing \
    --description "The project targets $rt $from; the newest generally available $rt still in support is $to. A runtime upgrade is a major: SDK, base images and CI move together." \
    >/dev/null 2>&1 && filed=$((filed + 1))
done <<< "$runtimes"

result="$n_g grouped, $n_m major, $n_r runtime; $filed filed"
[ "$held" -gt 0 ] && result+="; $held held"
printf '%s\t%s\t%s\n' "$month" "$(wf_now)" "$result" > "$STATE"
wf_event deps "—" "monthly check: $result"
echo "DEPS_OUTDATED=$result"
exit 0
