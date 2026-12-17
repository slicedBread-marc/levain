#!/usr/bin/env bash
# lv-test-escalate.sh prepare <PLN-ID>
# lv-test-escalate.sh collect <PLN-ID> <level-2 output file>
#
# Level 2 of acceptance (a client's LVI-062): before lv-test hands a plan to a
# person, one subagent on a stronger model (testEscalate.model, default
# sonnet) tries the criteria the first pass left unsettled, while the app, the
# accounts and the suite are still live.
#
# A client's PLN-237: haiku left three criteria for a human ("no history-back
# verb", "not reached"), the plan waited 37 hours in accept, and a sonnet
# /lv-accept scripted all three in two minutes. lv-accept's step 6 already did
# this, but only once a person had opened it; auto-test mode's sonnet agent
# never fired at all without plans/auto-test-log.md. This runs it unattended,
# from lv-test's top level (subagents do not nest).
#
# Config (levain.yml):
#   testEscalate:
#     enabled: true         # false skips level 2
#     model: sonnet         # opus allowed; runs even when the tester is on it,
#                           # because a fresh context is part of the value
#     maxCriteria: 8        # past this, the rest go to accept as setup-failed
#     timeoutMinutes: 20    # the brief tells the subagent to stop by then
#
# prepare — eval-safe:
#   ESCALATE='true|false'   ESCALATE_WHY='<why not, when false>'
#   ESCALATE_MODEL='sonnet' ESCALATE_TIMEOUT_MIN='20'
#   ESCALATE_CRITERIA='3 5' the criteria (lv-manual-lint.sh --live numbers)
#                           the subagent gets: lv-manual-gate.sh's
#                           CHROME_UNSETTLED, first maxCriteria of them
#   ESCALATE_OVERFLOW='9'   the ones past maxCriteria
#   ESCALATE_BRIEF='<file>' the subagent's whole prompt: authority, the output
#                           contract, and per criterion its text, its saved
#                           headless/c<N>.json and the line it printed, the
#                           sign-in recipe, $FEATURE_PORT and the plan's Goal
#
# collect — reads the subagent's reply and prints one line per criterion it
# was given, checked against the files on disk, never taken on its word:
#   SETTLED <N> PASS|FAIL headless/c<N>.json   the saved check says so, on
#                                              this build
#   LEFT <N> <category> <one line>             unreached-state | needs-human |
#                                              setup-failed | disputed-fail
# A criterion with no valid line, a SETTLED the saved file does not back, and
# every overflow criterion come back LEFT … setup-failed. Exit 0.
#
# Exit 64 usage.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lv-orch-lib.sh
source "$SELF_DIR/lv-orch-lib.sh"

mode="${1:-}"
case "$mode" in
  -h|--help) sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  prepare|collect) ;;
  *) echo "Usage: $0 prepare <PLN-ID> | collect <PLN-ID> <output-file>" >&2; exit 64 ;;
esac
plan_id=$(printf '%s' "${2:-}" | grep -oE "($LV_PLN_RE)-[0-9]+" || true)
[ -n "$plan_id" ] || { echo "Usage: $0 $mode <PLN-ID>" >&2; exit 64; }

ROOT="$(wf_develop_root)"
slug=$(wf_registry_field "$plan_id" slug "$ROOT/plans/REGISTRY.md")
[ -n "$slug" ] || { echo "lv-test-escalate: $plan_id is not in the registry" >&2; exit 64; }
PLAN_DIR="$ROOT/plans/$plan_id-$slug"
STATE="$(wf_orch_dir)/escalate-$plan_id.list"

enabled=$(wf_cfg testEscalate.enabled true)
model=$(wf_cfg testEscalate.model sonnet)
max=$(wf_cfg testEscalate.maxCriteria 8)
timeout=$(wf_cfg testEscalate.timeoutMinutes 20)
case "$max" in ''|*[!0-9]*) max=8 ;; esac
case "$timeout" in ''|*[!0-9]*) timeout=20 ;; esac
case "$model" in haiku|sonnet|opus) ;; *) model=sonnet ;; esac

field() { sed -n "s/^  \"$2\": \"\(.*\)\",\{0,1\}\$/\1/p" "$1" 2>/dev/null | head -1; }

if [ "$mode" = prepare ]; then
  CHROME_UNSETTLED=""
  eval "$("$SELF_DIR/lv-manual-gate.sh" "$plan_id" 2>/dev/null)" 2>/dev/null || true
  all="$CHROME_UNSETTLED"
  take=""; over=""; i=0
  for n in $all; do
    i=$((i + 1))
    if [ "$i" -le "$max" ]; then take="$take${take:+ }$n"; else over="$over${over:+ }$n"; fi
  done
  why=""
  [ "$enabled" = "false" ] && why="testEscalate.enabled is false"
  [ -z "$why" ] && [ -z "$take" ] && why="no unsettled criterion a model can try"
  printf '%s\n%s\n' "$take" "$over" > "$STATE" 2>/dev/null || true

  brief=""
  if [ -z "$why" ]; then
    brief="$(wf_orch_dir)/escalate-$plan_id.md"
    live=$("$SELF_DIR/lv-manual-lint.sh" "$plan_id" --live 2>/dev/null)
    goal=$(awk '/^##[[:space:]]+Goal/ { g = 1; next } /^##[[:space:]]/ { g = 0 } g' "$PLAN_DIR/plan.md" 2>/dev/null | sed '/^[[:space:]]*$/d' | head -20)
    note=$(wf_cfg_text test_account_note "")
    {
      cat <<EOF
# Level 2 acceptance — $plan_id

You are level 2 of acceptance for $plan_id. A first pass left the criteria
below unsettled. Settle each one with headless Playwright against the app at
http://localhost:${FEATURE_PORT:-<FEATURE_PORT>} if any honest script can.

## Authority — the whole of it

- You MAY run \`scripts/lv-exec.sh lv-headless-run.sh\`, \`lv-headless-replay.sh\`,
  \`lv-fresh-account.sh\` and the \`lv-headless-*.sh\` tools' \`--help\`, and read
  the project's files and docs.
- You MAY write only \`plans/$plan_id-$slug/headless/c<N>.json\` and \`c<N>.mjs\`,
  and only through \`lv-headless-run.sh\` (raw Playwright: \`mjs\` with
  \`--verb-gap "<what no verb could do>"\`).
- You may NOT edit source, commit, touch the registry, open or close gates, or
  write test-progress.md. The tester records and commits what you report.
- Run every check through \`lv-headless-run.sh $plan_id <N> …\`, so it is saved:
  the tester believes the saved file, not your words.
- A criterion that changes what an account holds runs on
  \`lv-fresh-account.sh c<N>-<build short sha>\` (unset: the recipe's accounts).
- Set up from each criterion's \`[start: <token>]\`: anonymous, signed-in (the
  recipe), fresh-account (\`lv-fresh-account.sh\`), a dev route, or
  fixture:<name> (levain.yml test_fixtures). Then run its actions.
- A missing verb is never a reason: write the Playwright script.
- Stop by ${timeout} minutes after you start. Report what is left as
  \`LEFT <N> setup-failed timeout\`.

## Output contract — your final message, one line per criterion, nothing else

    SETTLED <N> PASS|FAIL headless/c<N>.json
    LEFT <N> unreached-state|needs-human|setup-failed|disputed-fail <one line>

## The plan's goal

$goal

## Sign-in recipe (test_account_note)

${note:-(none configured)}

## Criteria
EOF
      for n in $take; do
        t=$(printf '%s\n' "$live" | awk -F'\t' -v n="$n" '$1 == n { t = $5; sub(/^[[:space:]]*-[[:space:]]*\[[ xX]\][[:space:]]*/, "", t); print t; exit }')
        printf '\n### %s. %s\n\n' "$n" "$t"
        if [ -f "$PLAN_DIR/headless/c$n.json" ]; then
          printf 'First pass saved headless/c%s.json (runner %s, verdict %s on %s):\n\n    %s\n\nIts arguments are in the file; replay or fix them rather than starting over.\n' \
            "$n" "$(field "$PLAN_DIR/headless/c$n.json" runner)" "$(field "$PLAN_DIR/headless/c$n.json" verdict)" \
            "$(field "$PLAN_DIR/headless/c$n.json" build | cut -c1-7)" "$(field "$PLAN_DIR/headless/c$n.json" output)"
        else
          printf 'No saved check: the first pass never ran one.\n'
        fi
      done
    } > "$brief"
  fi

  wf_emit ESCALATE "$([ -z "$why" ] && echo true || echo false)"
  wf_emit ESCALATE_WHY "$why"
  wf_emit ESCALATE_MODEL "$model"
  wf_emit ESCALATE_TIMEOUT_MIN "$timeout"
  wf_emit ESCALATE_CRITERIA "$take"
  wf_emit ESCALATE_OVERFLOW "$over"
  wf_emit ESCALATE_BRIEF "$brief"
  exit 0
fi

# ── collect ───────────────────────────────────────────────────────────────
reply="${3:-}"
[ -n "$reply" ] && [ -f "$reply" ] || { echo "Usage: $0 collect <PLN-ID> <output-file>" >&2; exit 64; }
take=$(sed -n 1p "$STATE" 2>/dev/null)
over=$(sed -n 2p "$STATE" 2>/dev/null)
head_sha=$(git rev-parse HEAD 2>/dev/null || true)

for n in $take; do
  line=$(grep -E "^[[:space:]]*(SETTLED|LEFT)[[:space:]]+${n}[[:space:]]" "$reply" | tail -1 | sed 's/^[[:space:]]*//')
  kind=""; num=""; third=""
  read -r kind num third _ <<< "$line"
  case "$kind" in
    SETTLED)
      f="$PLAN_DIR/headless/c$n.json"
      v=$(field "$f" verdict); b=$(field "$f" build)
      if [ "$third" != PASS ] && [ "$third" != FAIL ]; then
        echo "LEFT $n setup-failed level 2 reported '$third', which is not PASS or FAIL"
      elif [ ! -f "$f" ]; then
        echo "LEFT $n setup-failed level 2 reported $third but saved no headless/c$n.json"
      elif [ "$v" != "$third" ]; then
        echo "LEFT $n setup-failed level 2 reported $third but headless/c$n.json says ${v:-nothing}"
      elif [ -n "$head_sha" ] && [ "$b" != "$head_sha" ]; then
        echo "LEFT $n setup-failed headless/c$n.json is from build ${b:0:7}, not ${head_sha:0:7}"
      else
        echo "SETTLED $n $third headless/c$n.json"
      fi ;;
    LEFT)
      case "$third" in
        unreached-state|needs-human|setup-failed|disputed-fail) echo "$line" ;;
        *) echo "LEFT $n setup-failed level 2 gave no valid category: ${line:0:80}" ;;
      esac ;;
    *) echo "LEFT $n setup-failed no answer from level 2 (timeout or malformed reply)" ;;
  esac
done
for n in $over; do
  echo "LEFT $n setup-failed over testEscalate.maxCriteria ($max)"
done
exit 0
