#!/usr/bin/env bash
# lv-quality.sh [--days N] | --summary [--days N] | --roll [YYYY-MM] [--if-due] [--no-commit]
#
# The pipeline's own quality, measured (a client's LVI-075). Before it, bug
# links were optional free text — one client had 0 of 241 closed bugs naming
# the plan they escaped from — and escape rate, fix cycles and time in state
# were measured nowhere.
#
#   (default)     a report over the last --days (default 30)
#   --summary     one line, for /lv-tray
#   --roll        write plans/metrics/YYYY-MM.md for that month (default: the
#                 month before this one) and commit it through lv-commit.sh.
#                 --if-due does it only when that file is missing and the
#                 month has transition events (the daemon's daily tick calls
#                 it, so it rolls on the 1st)
#
# WHAT IT COUNTS
#   escape rate           bugs whose `**Regresses:**` names a plan, filed in the
#                         window ÷ plans that reached complete in the window
#   security escape rate  the same, for bugs whose title starts `security:`
#   fix cycles per plan   `→active` transitions after a plan's first `→verify`
#   time in state         median hours from entering a state to leaving it
#   verify clean-pass     verify→testing ÷ every transition out of verify
#   est. cost             `usage` events (lv-usage.sh, a client's LVI-081) summed
#                         per plan, per stage (role) and per model. Spawned
#                         workers only: interactive sessions are not counted.
#                         --summary adds the month-to-date est. spend
#   escapes by stage      escape.md `**Missed by:**` of bugs filed in the window
#                         (lv-escape.sh --summary, a client's LVI-082)
#   signal-met rate       `## Outcome` entries lv-outcome-check.sh appended to
#                         findings.md in the window: met ÷ (met + not met)
#
# Sources: `transition` events (LVI-074) in .claude/orchestrator/events.log and
# bug.md headers. No backfill — the counts start when this ships; events.log
# stays local, and --roll is what makes a month's numbers tracked.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lv-orch-lib.sh
source "$SELF_DIR/lv-orch-lib.sh"

days=30; mode=report; month=""; if_due=false; do_commit=true
while [ $# -gt 0 ]; do
  case "$1" in
    --days)      days="${2:?--days requires a number}"; shift 2 ;;
    --summary)   mode=summary; shift ;;
    --roll)      mode=roll; shift
                 if [ $# -gt 0 ] && [[ "$1" =~ ^[0-9]{4}-[0-9]{2}$ ]]; then month="$1"; shift; fi ;;
    --if-due)    if_due=true; shift ;;
    --no-commit) do_commit=false; shift ;;
    -h|--help)   wf_usage; exit 0 ;;
    *)           wf_bad_option "$1" ;;
  esac
done
case "$days" in ''|*[!0-9]*) echo "lv-quality: --days must be a number" >&2; exit 2 ;; esac

root="$(wf_develop_root)"
cd "$root" || exit 2
EVENTS="$(wf_orch_dir)/events.log"
now_iso="${LV_QUALITY_NOW:-$(wf_now)}"

# Window [from, to) as ISO stamps; ISO UTC strings compare lexically.
if [ "$mode" = roll ]; then
  if [ -z "$month" ]; then
    y=${now_iso:0:4}; m=$((10#${now_iso:5:2} - 1))
    [ "$m" -eq 0 ] && { m=12; y=$((y - 1)); }
    month=$(printf '%04d-%02d' "$y" "$m")
  fi
  from="${month}-01T00:00:00Z"
  y=${month:0:4}; m=$((10#${month:5:2} + 1))
  [ "$m" -eq 13 ] && { m=1; y=$((y + 1)); }
  to=$(printf '%04d-%02d-01T00:00:00Z' "$y" "$m")
  label="$month"
else
  from=$(awk -v n="$now_iso" -v d="$days" '
    function ep(s,  y, mo, dd, h, mi, se, a) {
      y = substr(s,1,4)+0; mo = substr(s,6,2)+0; dd = substr(s,9,2)+0
      h = substr(s,12,2)+0; mi = substr(s,15,2)+0; se = substr(s,18,2)+0
      if (mo <= 2) { y -= 1; mo += 12 }
      a = int(365.25 * (y + 4716)) + int(30.6001 * (mo + 1)) + dd - 2440588 - 1524 + 2 - int(y/100) + int(y/400)
      return a * 86400 + h * 3600 + mi * 60 + se }
    BEGIN { e = ep(n) - d * 86400
      # epoch back to civil date
      z = int(e / 86400) + 719468; era = int(z / 146097); doe = z - era * 146097
      yoe = int((doe - int(doe/1460) + int(doe/36524) - int(doe/146096)) / 365)
      y = yoe + era * 400; doy = doe - (365*yoe + int(yoe/4) - int(yoe/100)); mp = int((5*doy + 2)/153)
      dd = doy - int((153*mp+2)/5) + 1; mo = mp < 10 ? mp + 3 : mp - 9; if (mo <= 2) y++
      s = e % 86400; printf "%04d-%02d-%02dT%02d:%02d:%02dZ", y, mo, dd, int(s/3600), int(s%3600/60), s%60 }')
  to="9999"
  label="last $days days"
fi

# ── Bugs: regressing a plan, filed in the window ─────────────────────────────
bug_rows=$(for f in bugs/open/*/bug.md bugs/triaged/*/bug.md bugs/closed/*/bug.md; do
  [ -f "$f" ] || continue
  awk -v from="${from:0:10}" -v to="${to:0:10}" -v plre="^($LV_PLN_RE)-[0-9]+$" '
    NR == 1 { t = $0; sub(/^#[ \t]*/, "", t) }
    /^> \*\*Filed:\*\*/ { d = $0; sub(/.*\*\*Filed:\*\*[ \t]*/, "", d) }
    /^> \*\*Regresses:\*\*/ { r = $0; sub(/.*\*\*Regresses:\*\*[ \t]*/, "", r); sub(/[ \t]+$/, "", r) }
    END { if (d >= from && (to == "9999" || d < to) && r ~ plre) printf "%s\t%s\n", (tolower(t) ~ /^security:/) ? "security" : "other", r }
  ' "$f"
done)
escapes=$(printf '%s\n' "$bug_rows" | grep -c . || true)
sec_escapes=$(printf '%s\n' "$bug_rows" | grep -c '^security' || true)

# ── Transitions ─────────────────────────────────────────────────────────────
metrics=$( [ -f "$EVENTS" ] && awk -F'\t' -v from="$from" -v to="$to" '
  function ep(s,  y, mo, dd, h, mi, se, a) {
    y = substr(s,1,4)+0; mo = substr(s,6,2)+0; dd = substr(s,9,2)+0
    h = substr(s,12,2)+0; mi = substr(s,15,2)+0; se = substr(s,18,2)+0
    if (mo <= 2) { y -= 1; mo += 12 }
    a = int(365.25 * (y + 4716)) + int(30.6001 * (mo + 1)) + dd - 2440588 - 1524 + 2 - int(y/100) + int(y/400)
    return a * 86400 + h * 3600 + mi * 60 + se }
  $2 == "transition" {
    split($4, w, " "); n = split(w[1], st, "→"); if (n != 2) next
    id = $3; f = st[1]; t = st[2]; ts = $1
    # time in the state being left, when we saw it entered
    if ((id SUBSEP f) in entered && ts >= from && (to == "9999" || ts < to)) {
      dur = (ep(ts) - ep(entered[id, f])) / 3600; k = ++cnt[f]; durs[f, k] = dur
    }
    entered[id, t] = ts
    if (ts < from || (to != "9999" && ts >= to)) { if (t == "verify") seen_verify[id] = 1; next }
    if (t == "complete") done[id] = 1
    if (f == "verify") { vout++; if (t == "testing") vclean++ }
    if (t == "verify") seen_verify[id] = 1
    if (t == "active" && seen_verify[id]) cyc[id]++
    if (seen_verify[id]) touched[id] = 1
    any++
  }
  END {
    nd = 0; for (i in done) nd++
    nt = 0; tc = 0; for (i in touched) { nt++; tc += cyc[i] + 0 }
    printf "COMPLETED=%d\nVERIFY_OUT=%d\nVERIFY_CLEAN=%d\nCYCLE_PLANS=%d\nCYCLES=%d\nEVENTS=%d\n", nd, vout, vclean, nt, tc, any
    for (s in cnt) {
      m = cnt[s]
      for (i = 1; i <= m; i++) a[i] = durs[s, i]
      for (i = 2; i <= m; i++) { v = a[i]; j = i - 1; while (j > 0 && a[j] > v) { a[j+1] = a[j]; j-- } a[j+1] = v }
      med = (m % 2) ? a[(m+1)/2] : (a[m/2] + a[m/2+1]) / 2
      printf "MEDIAN\t%s\t%.1f\t%d\n", s, med, m
    }
  }' "$EVENTS")
val() { printf '%s\n' "$metrics" | sed -n "s/^$1=//p" | head -1; }
completed=$(val COMPLETED); completed=${completed:-0}
vout=$(val VERIFY_OUT); vout=${vout:-0}; vclean=$(val VERIFY_CLEAN); vclean=${vclean:-0}
cplans=$(val CYCLE_PLANS); cplans=${cplans:-0}; cycles=$(val CYCLES); cycles=${cycles:-0}
nevents=$(val EVENTS); nevents=${nevents:-0}

# ── Cost: usage events (LVI-081) ────────────────────────────────────────────
# <kind> TAB <key> TAB <usd> rows (kind plan|stage|model), and TOTAL / UNKNOWN.
cost_rows() {   # cost_rows <from> <to>
  [ -f "$EVENTS" ] || return 0
  awk -F'\t' -v from="$1" -v to="$2" '
    $2 == "usage" && $1 >= from && (to == "9999" || $1 < to) {
      n = split($4, w, " "); role = w[1]; model = w[2]
      if (w[3] == "unknown") { unk++; next }
      usd = ""; for (i = 3; i <= n; i++) if (w[i] ~ /^usd=/) usd = substr(w[i], 5)
      if (usd == "" || usd == "?") { unk++; next }
      plan[$3] += usd; stage[role] += usd; mod[model] += usd; tot += usd
    }
    END {
      for (k in plan) printf "plan\t%s\t%.2f\n", k, plan[k]
      for (k in stage) printf "stage\t%s\t%.2f\n", k, stage[k]
      for (k in mod) printf "model\t%s\t%.2f\n", k, mod[k]
      printf "TOTAL\t-\t%.2f\nUNKNOWN\t-\t%d\n", tot, unk
    }' "$EVENTS"
}
costs=$(cost_rows "$from" "$to")
cost_total=$(printf '%s\n' "$costs" | awk -F'\t' '$1 == "TOTAL" { print $3 }'); cost_total=${cost_total:-0.00}
cost_unknown=$(printf '%s\n' "$costs" | awk -F'\t' '$1 == "UNKNOWN" { print $3 }'); cost_unknown=${cost_unknown:-0}
cost_table() {   # cost_table <kind>
  printf '%s\n' "$costs" | awk -F'\t' -v k="$1" '$1 == k { printf "| %s | $%s est. |\n", $2, $3 }' | sort
}

# ── Success signals: ## Outcome entries in findings.md (LVI-081) ────────────
sig=$(for f in plans/*/findings.md; do
  [ -f "$f" ] || continue
  awk -v from="${from:0:10}" -v to="${to:0:10}" '
    /^## Outcome — / { d = $4; on = (d >= from && (to == "9999" || d < to)); next }
    /^## / { on = 0 }
    on && /^- not met:/ { nm++ ; next }
    on && /^- met:/ { m++ }
    END { printf "%d %d\n", m, nm }' "$f"
done | awk '{ m += $1; nm += $2 } END { printf "%d %d", m, nm }')
sig_met=${sig% *}; sig_not=${sig#* }

by_stage=$("$SELF_DIR/lv-escape.sh" --summary --from "$from" --to "$to" 2>/dev/null \
  | awk -F'\t' '{ printf "%s%s %s", (n++ ? " · " : ""), $1, $2 }')

pct() { if [ "$2" -gt 0 ]; then awk -v a="$1" -v b="$2" 'BEGIN { printf "%d%%", (a * 100) / b + 0.5 }'; else printf 'n/a'; fi; }
ratio() { if [ "$2" -gt 0 ]; then awk -v a="$1" -v b="$2" 'BEGIN { printf "%.1f", a / b }'; else printf 'n/a'; fi; }

escape_rate="$(pct "$escapes" "$completed") ($escapes/$completed)"
sec_rate="$(pct "$sec_escapes" "$completed") ($sec_escapes/$completed)"
fix_cycles="$(ratio "$cycles" "$cplans") ($cycles over $cplans plan(s))"
clean_rate="$(pct "$vclean" "$vout") ($vclean/$vout)"
medians=$(printf '%s\n' "$metrics" | awk -F'\t' '$1 == "MEDIAN" { printf "| %s | %s h | %d |\n", $2, $3, $4 }' | sort)

case "$mode" in
  summary)
    mtd=$(cost_rows "${now_iso:0:7}-01T00:00:00Z" 9999 | awk -F'\t' '$1 == "TOTAL" { print $3 }')
    printf 'quality (%sd): escapes %s · security %s · fix cycles %s · verify clean %s · est. spend MTD $%s\n' \
      "$days" "$(pct "$escapes" "$completed")" "$(pct "$sec_escapes" "$completed")" \
      "$(ratio "$cycles" "$cplans")" "$(pct "$vclean" "$vout")" "${mtd:-0.00}"
    exit 0 ;;
esac

render() {
  printf '# Pipeline quality — %s\n\n' "$label"
  printf '> Generated by lv-quality.sh from %s transition event(s) and bug headers. No backfill:\n' "$nevents"
  printf '> counts start with Levain 16.81.0 (a client'"'"'s LVI-075).\n\n'
  printf '| Measure | Value |\n|-|-|\n'
  printf '| Plans completed | %s |\n' "$completed"
  printf '| Escape rate (bugs regressing a plan ÷ plans completed) | %s |\n' "$escape_rate"
  printf '| Security escape rate (`security:` bugs) | %s |\n' "$sec_rate"
  printf '| Fix cycles per plan (`active` after first `verify`) | %s |\n' "$fix_cycles"
  printf '| Verify clean-pass rate | %s |\n' "$clean_rate"
  printf '| Escapes by stage that missed them | %s |\n' "${by_stage:-none reviewed}"
  printf '| Success signals met (`## Outcome`) | %s |\n' "$(pct "$sig_met" $((sig_met + sig_not))) ($sig_met/$((sig_met + sig_not)))"
  printf '| Workers cost (spawned workers only) | $%s est.%s |\n' "$cost_total" \
    "$([ "$cost_unknown" -gt 0 ] && printf ' + %s run(s) with no transcript' "$cost_unknown")"
  printf '\n## Median time in state\n\n'
  if [ -n "$medians" ]; then printf '| State | Median | Samples |\n|-|-|-|\n%s\n' "$medians"
  else printf 'No completed stays in the window.\n'; fi
  printf '\n## Estimated cost\n\n'
  printf '> Spawned workers only (lv-usage.sh); interactive sessions are not counted. Prices are\n'
  printf '> estimates from the published per-model table or orchestrator.prices.\n\n'
  if [ "$(printf '%s\n' "$costs" | grep -c '^plan')" -eq 0 ]; then
    printf 'No priced worker runs in the window.\n'
  else
    printf '| Plan | Est. cost |\n|-|-|\n%s\n\n' "$(cost_table plan)"
    printf '| Stage | Est. cost |\n|-|-|\n%s\n\n' "$(cost_table stage)"
    printf '| Model | Est. cost |\n|-|-|\n%s\n' "$(cost_table model)"
  fi
}

if [ "$mode" = report ]; then render; exit 0; fi

# ── --roll ──────────────────────────────────────────────────────────────────
out="plans/metrics/$month.md"
if $if_due; then
  [ -f "$out" ] && exit 0
  [ "$nevents" -gt 0 ] || exit 0
fi
mkdir -p plans/metrics
render > "$out"
echo "lv-quality: wrote $out"
if $do_commit; then
  "$SELF_DIR/lv-commit.sh" "metrics: pipeline quality for $month" --add "$out" >/dev/null \
    || { echo "lv-quality: $out written but not committed" >&2; exit 1; }
fi
exit 0
