#!/usr/bin/env bash
# lv-outcome-check.sh [--run] [--dry-run]
#
# Did a shipped plan do what its Goal said? (a client's LVI-081, part B.)
# A plan's `## Success Signal` lines say how anyone would know:
#
#   - <observable outcome> — check: auto <command | URL | lv-headless-*.sh …> — after: <N>d
#   - <observable outcome> — check: eyes — after: <N>d
#
# (`after:` defaults to 14d.) The daily tick (lv-housekeep.sh) runs this. For
# every `complete` plan with such lines whose work has reached main:
#
#   · the first day it is seen on main is recorded as its deploy date
#     (.claude/orchestrator/state/outcomes/<PLN>.deployed);
#   · an `auto` signal, once N days have passed, is run — a URL answering
#     2xx/3xx, or a command or headless check exiting 0, is met — and
#     `## Outcome — YYYY-MM-DD` with `- met: …` or `- not met: …` and the
#     evidence is appended to the plan's findings.md on develop and committed.
#     Not met files one Low bug `outcome: PLN-NNN signal not met`
#     (agent:outcome-check). The plan is never reopened. A headless check that
#     could not run (exit 2) is tried again the next day;
#   · an `eyes` signal goes onto the plan's `## Post-ship checklist` with its
#     due date, where lv-end-state.sh lists it. No gate.
#
# Each signal is acted on once (state/outcomes/<PLN>.<hash>). A check runs at
# most 300 s, in the develop checkout. Nothing here fails the tick.
#
#   --dry-run   say what would be checked, change nothing
#
# LV_OUTCOME_TODAY (YYYY-MM-DD) and LV_OUTCOME_STAGE (forces wf_dep_stage's
# answer) are for tests.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lv-orch-lib.sh
source "$SELF_DIR/lv-orch-lib.sh"

dry=false
while [ $# -gt 0 ]; do
  case "$1" in
    --run) shift ;;
    --dry-run) dry=true; shift ;;
    -h|--help) wf_usage; exit 0 ;;
    *) wf_bad_option "$1" ;;
  esac
done

root="$(wf_develop_root)"
cd "$root" || exit 0
ST="$(wf_orch_dir)/state/outcomes"; mkdir -p "$ST"
today="${LV_OUTCOME_TODAY:-$(date +%Y-%m-%d)}"
US=$(printf '\037')

add_days() {   # add_days <YYYY-MM-DD> <n>
  lv_strip_cr lv_python -c 'import datetime,sys; print((datetime.date.fromisoformat(sys.argv[1]) + datetime.timedelta(days=int(sys.argv[2]))).isoformat())' "$1" "$2" 2>/dev/null
}
capped() {     # capped <seconds> <cmd…> — run with a wall-clock cap
  perl -e 'alarm shift; exec @ARGV or exit 127' "$@"
}
key_of() { printf '%s' "$1" | cksum | cut -d' ' -f1; }

checked=0; met=0; notmet=0; listed=0
while IFS="$US" read -r id slug state _; do
  [ "$state" = complete ] || continue
  plan="plans/$id-$slug/plan.md"; findings="plans/$id-$slug/findings.md"
  [ -f "$plan" ] || continue
  signals=$(wf_section_body "$plan" "Success Signal" | grep -E '^[[:space:]]*-[[:space:]].*check:[[:space:]]*(auto|eyes)' || true)
  [ -n "$signals" ] || continue
  stage="${LV_OUTCOME_STAGE:-$(wf_dep_stage "$id")}"
  [ "$stage" = main ] || continue
  [ -f "$ST/$id.deployed" ] || { $dry || printf '%s\n' "$today" > "$ST/$id.deployed"; }
  deployed=$(cat "$ST/$id.deployed" 2>/dev/null || echo "$today")

  while IFS= read -r line; do
    [ -n "$line" ] || continue
    k=$(key_of "$line")
    [ -f "$ST/$id.$k" ] && continue
    outcome=$(printf '%s' "$line" | sed -E 's/^[[:space:]]*-[[:space:]]*//; s/[[:space:]]+—[[:space:]]*check:.*$//')
    kind=$(printf '%s' "$line" | sed -nE 's/.*check:[[:space:]]*(auto|eyes).*/\1/p')
    n=$(printf '%s' "$line" | sed -nE 's/.*after:[[:space:]]*([0-9]+)[[:space:]]*d.*/\1/p'); n=${n:-14}
    due=$(add_days "$deployed" "$n"); [ -n "$due" ] || continue

    if [ "$kind" = eyes ]; then
      if $dry; then echo "would list $id eyes signal (due $due): $outcome"; continue; fi
      item="- [ ] Success signal (due $due): $outcome"
      if ! grep -qF -- "$item" "$plan"; then
        if grep -qE '^## Post-ship checklist([[:space:]]|$)' "$plan"; then
          awk -v item="$item" '
            /^## Post-ship checklist([ \t]|$)/ { print; on = 1; next }
            on && /^## / { print item; print ""; on = 0; done = 1 }
            { print }
            END { if (on && !done) print item }' "$plan" > "$plan.tmp" && mv "$plan.tmp" "$plan"
        else
          printf '\n## Post-ship checklist\n\n%s\n' "$item" >> "$plan"
        fi
        "$SELF_DIR/lv-commit.sh" "outcome($id): eyes signal on the post-ship checklist, due $due" --add "$plan" >/dev/null 2>&1 || true
      fi
      : > "$ST/$id.$k"; listed=$((listed + 1))
      wf_event outcome "$id" "eyes signal listed, due $due"
      continue
    fi

    [[ "$today" < "$due" ]] && continue
    check=$(printf '%s' "$line" | sed -E 's/.*check:[[:space:]]*auto[[:space:]]+//; s/[[:space:]]+—[[:space:]]*after:.*$//')
    if $dry; then echo "would check $id: $check"; continue; fi
    rc=0; evidence=""
    case "$check" in
      http://*|https://*)
        url=${check%% *}
        code=$(curl -sS -o /dev/null -m 60 -w '%{http_code}' "$url" 2>/dev/null || echo 000)
        case "$code" in 2*|3*) rc=0 ;; *) rc=1 ;; esac
        evidence="GET $url → HTTP $code" ;;
      headless-eval*|lv-headless-*)
        s=${check%% *}; args=${check#"$s"}
        [ "$s" = headless-eval ] && s=lv-headless-eval.sh
        case "$s" in *.sh) ;; *) s="$s.sh" ;; esac
        out=$(eval "capped 300 \"\$SELF_DIR/\$s\" $args" 2>&1); rc=$?
        if [ "$rc" -eq 2 ]; then wf_event outcome "$id" "headless check could not run; tried again tomorrow"; continue; fi
        evidence="$s exit $rc: $(printf '%s' "$out" | tail -2 | tr '\n' ' ' | cut -c1-200)" ;;
      *)
        out=$(capped 300 bash -c "$check" 2>&1); rc=$?
        evidence="\`$check\` exit $rc: $(printf '%s' "$out" | tail -2 | tr '\n' ' ' | cut -c1-200)" ;;
    esac
    verdict=met; [ "$rc" -eq 0 ] || verdict="not met"
    [ -f "$findings" ] || printf '# Findings — %s\n' "$id" > "$findings"
    printf '\n## Outcome — %s\n\n- %s: %s — %s\n' "$today" "$verdict" "$outcome" "$evidence" >> "$findings"
    "$SELF_DIR/lv-commit.sh" "outcome($id): success signal $verdict" --add "$findings" >/dev/null 2>&1 || true
    : > "$ST/$id.$k"; checked=$((checked + 1))
    wf_event outcome "$id" "$verdict: $outcome"
    if [ "$verdict" = met ]; then met=$((met + 1)); continue; fi
    notmet=$((notmet + 1))
    title="outcome: $id signal not met"
    if grep -rlqsF -- "# $title" bugs/open bugs/triaged 2>/dev/null; then continue; fi
    LV_UNATTENDED=1 "$SELF_DIR/lv-bug-new.sh" "$title" --severity Low --source agent:outcome-check \
      --description "$id's success signal was checked $n day(s) after it reached main ($deployed) and was not met. The plan is not reopened." \
      --expected "$outcome" --actual "$evidence" --links "$id" >/dev/null 2>&1 || true
  done <<< "$signals"
done < <(wf_registry_rows)

$dry || echo "outcomes: $checked checked ($met met, $notmet not met), $listed eyes signal(s) listed"
exit 0
