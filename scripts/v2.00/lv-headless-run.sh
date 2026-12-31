#!/usr/bin/env bash
# lv-headless-run.sh <PLN-ID> <N> [--account <id>] [--verb-gap "<what was missing>"] \
#                    <eval|session|screenshot|http|mjs> <args...>
# lv-headless-run.sh <PLN-ID> <N> --judge PASS|FAIL [--why "<what you saw>"]
#
# Runs one headless check for criterion N of a plan and SAVES it, so the check
# outlives the session (a client's LVI-061). lv-test and /lv-accept run every
# criterion's check through here; lv-headless-replay.sh replays the saved
# files; lv-manual-gate.sh reads them as the evidence behind an ERROR row.
#
# Before this, headless checks were one-shot: the actions JSON lived only in
# the session. A client's /lv-accept rewrote from scratch, two days later,
# three checks lv-test had attempted — and passed all three in two minutes.
#
#   eval|session|screenshot   runs lv-headless-<runner>.sh <args...> unchanged
#                             (same arguments, same exit contract, same
#                             stdout) and saves what it ran
#   http <url> [options]      lv-headless-http.sh: status, header and body
#                             checks over curl, no browser — the `[security]`
#                             criteria from the catalogue (a client's LVI-078)
#   mjs <script.mjs> [args]   raw Playwright, only when no verb fits. Needs
#                             --verb-gap, which the row's Notes repeat as
#                             `verb-gap: <what was missing>` so the vocabulary
#                             grows. The script is saved beside the JSON as
#                             c<N>.mjs and run from the headless browser's
#                             cache (it imports 'playwright' and
#                             './actions.mjs'); its exit is the verdict
#   --judge PASS|FAIL         a screenshot is captured, not judged: after you
#                             Read the PNG, record your verdict on the saved
#                             file. Refused on any other runner
#
# N is the criterion's number in the first column of
# `lv-manual-lint.sh <PLN-ID> --live`, the number test-progress.md's # column
# uses. Saved to the develop root, last run wins, one file per criterion:
#
#   plans/PLN-NNN-<slug>/headless/c<N>.json
#   {
#     "criterion": N,
#     "text": "<criterion as lv-manual-lint.sh --live prints it>",
#     "runner": "eval|session|screenshot|http|mjs",
#     "args": ["<exact argument>", ...],
#     "account": "<sign-in used, or empty>",
#     "build": "<full sha of HEAD in the plan's tree>",
#     "appPort": "<$FEATURE_PORT when it ran, if set>",
#     "verdict": "PASS|FAIL|ERROR|CAPTURED",
#     "output": "<the verdict line the run printed>",
#     "verbGap": "<mjs only>",
#     "levain": "<harness version>",
#     "ranAt": "<UTC>"
#   }
#
# Commit it with test-progress.md: `--add plans/PLN-NNN-<slug>/headless`.
#
# LV_HEADLESS_NO_SAVE=1 runs exactly the same way and writes nothing: the
# release-tip replay in lv-regress.sh reads saved checks, never rewrites them.
#
# Exit: the runner's own (0 PASS, 1 FAIL, 2 ERROR). 64 when this script's own
# arguments are wrong — nothing ran and nothing was saved.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lv-orch-lib.sh
source "$SELF_DIR/lv-orch-lib.sh"

usage() { sed -n '2,5p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }

case "${1:-}" in -h|--help) sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;; esac
[ $# -ge 3 ] || usage

plan_id=$(printf '%s' "$1" | grep -oE "($LV_PLN_RE)-[0-9]+" || true)
n="$2"; shift 2
[ -n "$plan_id" ] || { echo "lv-headless-run: '$1' names no plan" >&2; usage; }
case "$n" in ''|*[!0-9]*) echo "lv-headless-run: criterion number must be a number, got '$n'" >&2; usage ;; esac

ROOT="$(wf_develop_root)"
slug=$(wf_registry_field "$plan_id" slug "$ROOT/plans/REGISTRY.md")
[ -n "$slug" ] || { echo "lv-headless-run: $plan_id is not in $ROOT/plans/REGISTRY.md" >&2; exit 64; }
DIR="$ROOT/plans/$plan_id-$slug/headless"
FILE="$DIR/c$n.json"

# json_str <text> — a JSON string literal, bash only: this must work on a
# machine where node is the thing that is missing.
json_str() {
  local s="$1"
  s="${s//\\/\\\\}"; s="${s//\"/\\\"}"
  s="${s//$'\n'/\\n}"; s="${s//$'\r'/\\r}"; s="${s//$'\t'/\\t}"
  printf '"%s"' "$s"
}

# field <file> <key> — a string field of a file this script wrote (one key per line).
field() { sed -n "s/^  \"$2\": \"\(.*\)\",\{0,1\}\$/\1/p" "$1" 2>/dev/null | head -1; }

account=""; verb_gap=""; judge=""; why=""
while [ $# -gt 0 ]; do
  case "$1" in
    --account)  account="${2-}"; shift 2 ;;
    --verb-gap) verb_gap="${2-}"; shift 2 ;;
    --judge)    judge="${2-}"; shift 2 ;;
    --why)      why="${2-}"; shift 2 ;;
    *) break ;;
  esac
done

# ── --judge: a screenshot's verdict, after the PNG was Read ───────────────
if [ -n "$judge" ]; then
  case "$judge" in PASS|FAIL) ;; *) echo "lv-headless-run: --judge takes PASS or FAIL" >&2; exit 64 ;; esac
  [ -f "$FILE" ] || { echo "lv-headless-run: no saved check for $plan_id #$n ($FILE)" >&2; exit 64; }
  [ "$(field "$FILE" runner)" = "screenshot" ] || { echo "lv-headless-run: --judge is for a screenshot; $plan_id #$n ran '$(field "$FILE" runner)', whose exit is its verdict" >&2; exit 64; }
  line="$judge judged screenshot${why:+: $why}"
  tmp="$FILE.tmp.$$"
  sed -e "s/^  \"verdict\": \".*\",\$/  \"verdict\": \"$judge\",/" \
      -e "s|^  \"output\": .*,\$|  \"output\": $(json_str "$line" | sed 's/[|&\\]/\\&/g'),|" "$FILE" > "$tmp" && mv -f "$tmp" "$FILE"
  echo "$line"
  exit 0
fi

runner="${1:-}"; shift || true
case "$runner" in
  eval|session|screenshot|http) script="$SELF_DIR/lv-headless-$runner.sh" ;;
  mjs)
    [ -n "$verb_gap" ] || { echo "lv-headless-run: raw Playwright needs --verb-gap \"<what no verb could do>\" — the row's Notes repeat it as verb-gap:, so the vocabulary grows" >&2; exit 64; }
    src="${1:-}"
    [ -n "$src" ] && [ -f "$src" ] || { echo "lv-headless-run: mjs needs the script's path, got '${src}'" >&2; exit 64; }
    ;;
  *) echo "lv-headless-run: runner must be eval, session, screenshot, http or mjs, got '$runner'" >&2; exit 64 ;;
esac

# The build is the tree the app runs from. Called at the develop root, HEAD is
# develop's, and a check of the plan's worktree was stamped with a commit it
# never ran (a client's LVI-008).
build_dir=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
[ "$build_dir" = "$ROOT" ] && [ -e "$ROOT/feature-branches/$plan_id-$slug/.git" ] && build_dir="$ROOT/feature-branches/$plan_id-$slug"
build=$(git -C "$build_dir" rev-parse HEAD 2>/dev/null || echo unknown)
text=$("$SELF_DIR/lv-manual-lint.sh" "$plan_id" --live 2>/dev/null \
  | awk -F'\t' -v n="$n" '$1 == n { t = $5; sub(/^[[:space:]]*-[[:space:]]*\[[ xX]\][[:space:]]*/, "", t); print t; exit }')
mkdir -p "$DIR"

saved_args=("$@")
if [ "$runner" = mjs ]; then
  # The saved copy is the one that runs, so a replay runs what was recorded.
  [ "${LV_HEADLESS_NO_SAVE:-}" = "1" ] || [ "$(cd "$(dirname "$src")" && pwd)/$(basename "$src")" = "$DIR/c$n.mjs" ] \
    || cp -f "$src" "$DIR/c$n.mjs"
  saved_args=("headless/c$n.mjs" "${@:2}")
  # shellcheck source=lv-headless-common.sh
  source "$SELF_DIR/lv-headless-common.sh"
  mjs_src="$DIR/c$n.mjs"; [ "${LV_HEADLESS_NO_SAVE:-}" = "1" ] && mjs_src="$src"
  out=$( { wf_headless_ensure_ready || exit 2
           run="$CACHE_DIR/run-c$n-$$.mjs"; cp -f "$mjs_src" "$run"
           wf_run_in_tmp headless-mjs node "$run" "${@:2}"; rc=$?; rm -f "$run"; exit $rc; } )
  rc=$?
else
  out=$(bash "$script" "$@")
  rc=$?
fi
[ -n "$out" ] && printf '%s\n' "$out"

line=$(printf '%s\n' "$out" | grep -E '^(PASS|FAIL|ERROR|OK)( |$)' | tail -1)
[ -n "$line" ] || line=$(printf '%s\n' "$out" | awk 'NF { l = $0 } END { print l }')
case "$rc" in
  0) verdict=PASS; [ "$runner" = screenshot ] && verdict=CAPTURED ;;
  1) verdict=FAIL ;;
  *) verdict=ERROR ;;
esac
[ -n "$line" ] || line="$verdict (exit $rc, no output)"

# A regression replay reads the saved checks and writes none (LVI-066).
[ "${LV_HEADLESS_NO_SAVE:-}" = "1" ] && exit "$rc"

# What was typed into a password field is not saved: the file is committed, and
# a dev sign-in's password went into a client's history this way (its LVI-010).
# With no python to read the steps, any that mention a password are left out.
without_password() {
  case "$1" in *[Pp]ass*|*PASS*|*[Pp]wd*|*[Ss]ecret*) ;; *) printf '%s' "$1"; return ;; esac
  case "$1" in \[*|\{*) ;; *) printf '%s' "$1"; return ;; esac
  printf '%s' "$1" | lv_strip_cr lv_python -c '
import json, re, sys
steps = json.load(sys.stdin)
def walk(o):
    if isinstance(o, list):
        for x in o: walk(x)
    elif isinstance(o, dict):
        if isinstance(o.get("value"), str) and re.search(r"pass|pwd|secret", str(o.get("selector", "")), re.I):
            o["value"] = "$LV_TEST_PASSWORD"
        for x in o.values(): walk(x)
walk(steps)
sys.stdout.write(json.dumps(steps, ensure_ascii=False))' 2>/dev/null || printf '[]'
}
for i in ${saved_args[@]+"${!saved_args[@]}"}; do saved_args[$i]=$(without_password "${saved_args[$i]}"); done

levain=$(tr -d '[:space:]' < "$ROOT/.claude/workflow-version" 2>/dev/null || true)
{
  printf '{\n'
  printf '  "criterion": %s,\n' "$n"
  printf '  "text": %s,\n' "$(json_str "$text")"
  printf '  "runner": "%s",\n' "$runner"
  printf '  "args": ['
  sep=""
  for a in ${saved_args[@]+"${saved_args[@]}"}; do printf '%s%s' "$sep" "$(json_str "$a")"; sep=", "; done
  printf '],\n'
  printf '  "account": %s,\n' "$(json_str "$account")"
  printf '  "build": "%s",\n' "$build"
  [[ "${FEATURE_PORT:-}" =~ ^[0-9]+$ ]] && printf '  "appPort": "%s",\n' "$FEATURE_PORT"
  printf '  "verdict": "%s",\n' "$verdict"
  printf '  "output": %s,\n' "$(json_str "$line")"
  [ -n "$verb_gap" ] && printf '  "verbGap": %s,\n' "$(json_str "$verb_gap")"
  printf '  "levain": "%s",\n' "${levain:-unknown}"
  printf '  "ranAt": "%s"\n' "$(wf_now)"
  printf '}\n'
} > "$FILE.tmp.$$" && mv -f "$FILE.tmp.$$" "$FILE"
echo "lv-headless-run: saved $plan_id #$n → plans/$plan_id-$slug/headless/c$n.json ($verdict)" >&2
exit "$rc"
