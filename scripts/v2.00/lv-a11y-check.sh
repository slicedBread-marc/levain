#!/usr/bin/env bash
# lv-a11y-check.sh <PLN-NNN> <base-url> <path>…   |   --refresh <base-url> [--no-commit]
#
# Pages a plan changes are checked for accessibility, without a human (a
# client's LVI-084). /lv-test calls it once, after the criteria, with every
# distinct path its headless criteria visited. Each path is checked on every
# viewport by lv-headless-a11y.sh (axe-core, WCAG 2.1 A and AA) and compared
# with the tracked baseline, .levain/a11y-baseline.json, keyed by
# path + rule + target.
#
#   A violation at or above accessibility.failOn and not in the baseline
#     → `**A11y**: <path> <rule> (<impact>) <target> ← PLAN-SCOPED`, appended
#       unchecked to the plan's findings.md under `## Accessibility — <date>`;
#       exit 1, and the plan goes back to active
#   Below failOn → one report-only summary line
#   In the shared layout (header, nav, footer, outside main), and the same
#     rule + target is in the baseline for another path → one report-only
#     line. The baseline knows only the paths some plan has visited, so a
#     header button baselined on /round read as new on every other page and
#     sent back a plan that never touched it (a client's LVI-090). A page's
#     own content is never excused this way: `#email` on two pages is two
#     elements.
#   No baseline yet → report-only: the baseline is written (on develop,
#     committed) from what this run found, and nothing is sent back
#
#   --refresh <base-url>   lv-deploy, after a green deploy: re-run every path
#                          the baseline knows against <base-url> and rewrite
#                          the baseline from what is there now, committed on
#                          develop
#
# levain.yml:
#   accessibility:
#     enabled: true          # default true; false skips everything (A11Y=disabled)
#     failOn: serious        # critical | serious | moderate | minor
#     viewports:             # default the headless default, 390x844
#       - 390x844
#       - 1024x768
#
# No manual criterion and no gate: a person is never asked about this.
# Output ends with A11Y=pass | fail | baseline-written | disabled | error.
# Exit 0 pass / report-only · 1 new violations at or above failOn · 2 usage
# or no result (lv-headless-a11y.sh exit 2 on every page).

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lv-orch-lib.sh
source "$SELF_DIR/lv-orch-lib.sh"

refresh=false; commit=true; plan=""
case "${1:-}" in
  -h|--help) wf_usage; exit 0 ;;
  --refresh) refresh=true; shift ;;
  *) plan=$(printf '%s' "${1:-}" | grep -oE "^($LV_PLN_RE)-[0-9]+" || true); shift 2>/dev/null || true
     [ -n "$plan" ] || { echo "Usage: $0 <PLN-NNN> <base-url> <path>… | --refresh <base-url>" >&2; exit 2; } ;;
esac
base="${1:-}"; shift 2>/dev/null || true
[ -n "$base" ] || { echo "lv-a11y-check: a base URL is required" >&2; exit 2; }
paths=()
while [ $# -gt 0 ]; do
  case "$1" in --no-commit) commit=false ;; *) paths+=("$1") ;; esac
  shift
done

root="$(wf_develop_root)"
if [ "$(wf_cfg accessibility.enabled true)" = false ]; then
  echo "A11Y=disabled"; exit 0
fi
fail_on=$(wf_cfg accessibility.failOn serious)
viewports=$(wf_cfg_list accessibility.viewports)
[ -n "$viewports" ] || viewports="390x844"
BL="$root/.levain/a11y-baseline.json"

# Every path /lv-test has checked, so --refresh re-reads pages that had no
# violations too (untracked; the baseline's own __paths__ is the tracked copy).
SEEN="$(wf_orch_dir)/state/a11y-paths"; mkdir -p "$(dirname "$SEEN")"
if $refresh; then
  [ -f "$BL" ] || { echo "A11Y=pass (no baseline to refresh)"; exit 0; }
  while IFS= read -r p; do [ -n "$p" ] && paths+=("$p"); done < <( {
    lv_strip_cr lv_python -c '
import json, sys
d = json.load(open(sys.argv[1]))
print("\n".join(d.get("__paths__", []) + [k.split("|")[0] for k in d if k != "__paths__"]))' "$BL" 2>/dev/null
    cat "$SEEN" 2>/dev/null; } | grep . | sort -u)
else
  printf '%s\n' "${paths[@]}" >> "$SEEN"
fi
[ "${#paths[@]}" -gt 0 ] || { echo "A11Y=pass (no paths)"; exit 0; }

# Run every path × viewport; collect "<path>\t<json>" lines.
results=""; ran=0; errs=""
for p in "${paths[@]}"; do
  for vp in $viewports; do
    w=${vp%x*}; h=${vp#*x}
    out=$("$SELF_DIR/lv-headless-a11y.sh" "${base%/}$p" '[]' "$w" "$h" 2>/dev/null); rc=$?
    if [ "$rc" -eq 2 ]; then errs="$errs $p@$vp(${out#ERROR })"; continue; fi
    ran=$((ran + 1))
    results+="$p"$'\t'"$(printf '%s\n' "$out" | grep '^\[' | tail -1)"$'\n'
  done
done
if [ "$ran" -eq 0 ]; then
  echo "lv-a11y-check: no page could be checked:$errs" >&2
  echo "A11Y=error"; exit 2
fi
[ -n "$errs" ] && echo "A11y not checked (report only):$errs"

had_baseline=true; [ -f "$BL" ] || had_baseline=false
verdict=$(LV_RESULTS="$results" lv_strip_cr lv_python - "$BL" "$fail_on" "$had_baseline" "$refresh" <<'PY'
import json, os, sys
bl_path, fail_on, had, refresh = sys.argv[1], sys.argv[2], sys.argv[3] == "true", sys.argv[4] == "true"
RANK = {"critical": 4, "serious": 3, "moderate": 2, "minor": 1}
floor = RANK.get(fail_on, 3)
found, shared = {}, set()
for line in os.environ["LV_RESULTS"].splitlines():
    if "\t" not in line: continue
    path, js = line.split("\t", 1)
    try: rows = json.loads(js or "[]")
    except ValueError: continue
    for r in rows:
        k = "%s|%s|%s" % (path, r["rule"], r["target"])
        found[k] = r.get("impact") or "minor"
        if r.get("shared"): shared.add(k)
base = {}
if had:
    try: base = json.load(open(bl_path))
    except (OSError, ValueError): base = {}
if not had or refresh:
    os.makedirs(os.path.dirname(bl_path), exist_ok=True)
    out = dict(sorted({k: {"impact": v} for k, v in found.items()}.items()))
    out["__paths__"] = sorted({l.split("\t", 1)[0] for l in os.environ["LV_RESULTS"].splitlines() if "\t" in l})
    json.dump(out, open(bl_path, "w"), indent=1)
    print("WROTE\t%d" % len(found))
    sys.exit(0)
below = layout = 0
known = {k.split("|", 1)[1] for k in base if "|" in k}
for k, imp in sorted(found.items(), key=lambda kv: (-RANK.get(kv[1], 0), kv[0])):
    if k in base and k != "__paths__": continue
    if k in shared and k.split("|", 1)[1] in known:
        layout += 1
        continue
    if RANK.get(imp, 0) >= floor:
        path, rule, target = k.split("|", 2)
        print("NEW\t%s\t%s\t%s\t%s" % (path, rule, imp, target))
    else:
        below += 1
print("BELOW\t%d" % below)
print("LAYOUT\t%d" % layout)
PY
)

if printf '%s\n' "$verdict" | grep '^WROTE' >/dev/null; then
  n=$(printf '%s\n' "$verdict" | sed -n 's/^WROTE\t//p')
  if $refresh; then echo "A11y baseline refreshed: $n known violation(s)"; else
    echo "A11y: no baseline yet — report only; $n violation(s) recorded as the baseline"; fi
  if $commit; then
    ( cd "$root" && "$SELF_DIR/lv-commit.sh" "a11y: baseline $($refresh && echo refreshed || echo written) ($n known)" --add .levain/a11y-baseline.json --branch develop >/dev/null 2>&1 ) \
      || echo "lv-a11y-check: baseline written, not committed" >&2
  fi
  echo "A11Y=baseline-written"; exit 0
fi

new=$(printf '%s\n' "$verdict" | grep '^NEW' || true)
below=$(printf '%s\n' "$verdict" | sed -n 's/^BELOW\t//p'); below=${below:-0}
[ "$below" -gt 0 ] && echo "A11y (report only): $below new violation(s) below $fail_on"
layout=$(printf '%s\n' "$verdict" | sed -n 's/^LAYOUT\t//p'); layout=${layout:-0}
[ "$layout" -gt 0 ] && echo "A11y (report only): $layout violation(s) in the shared layout, already in the baseline on another page"
if [ -z "$new" ]; then echo "A11Y=pass"; exit 0; fi

lines=$(printf '%s\n' "$new" | awk -F'\t' '{ printf "- [ ] **A11y**: %s %s (%s) %s ← PLAN-SCOPED\n", $2, $3, $4, $5 }')
printf '%s\n' "$lines" | sed 's/^- \[ \] //'
slug=$(wf_registry_field "$plan" slug 2>/dev/null || true)
f="$root/plans/$plan-$slug/findings.md"
if [ -n "$slug" ] && [ -d "$(dirname "$f")" ]; then
  printf '\n## Accessibility — %s\n\n%s\n' "$(date +%Y-%m-%d)" "$lines" >> "$f"
  echo "A11Y_FINDINGS=plans/$plan-$slug/findings.md"
fi
echo "A11Y=fail"
exit 1
