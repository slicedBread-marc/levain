#!/usr/bin/env bash
# lv-checklist.sh list [<PLN-ID>] [--open] [--json]
# lv-checklist.sh state <PLN-ID> <text>
# lv-checklist.sh tick <PLN-ID> <text> --evidence <url> --by <who> [--task <TSK-ID>]
#
# A plan's post-ship checklist, read and ticked by a script (LVI-081).
#
# A pre-launch plan ships its eyes criteria onto `## Post-ship checklist` in its
# plan.md (lv-manual-gate.sh PRELAUNCH); lv-end-state.sh lists the unticked
# ones. Until now a person ticked them by hand. A contributor's Task wraps these
# items (lv-task.sh), so ticking one is a recorded, committed step:
#
#   - [ ] <text>
#   - [x] <text> _(ticked by <who> via <TSK-ID>, <date>: <evidence url>)_
#
# An item is named by its TEXT, the whole line after `- [ ] `, never by its
# position: a later amendment may add or reorder items, and a position would
# then tick the wrong one. The text must match exactly one item.
#
#   list     every item, or one plan's, as `<plan-dir> TAB <x| > TAB <text>`,
#            or a JSON array of {plan, ticked, text}. --open: unticked only.
#   state    prints ticked, open or missing for one item. Exit 0 unless the
#            plan itself is missing.
#   tick     ticks one item and commits plan.md (pathspec-scoped, lv-commit.sh).
#            Ticking an item already ticked changes nothing and exits 0.
#
# Who may tick: never a pipeline worker (LV_UNATTENDED=1 is refused, exit 6). A
# contributor's pass reaches here through the coordinator's lv-task.sh, which
# runs this script through THIS project's lv-exec.sh, so the commit is this
# project's own. A coordinator has no plans and refuses (exit 1).
#
# Exit: 0 ok · 1 usage, or no such plan or item · 2 the text matches more than
# one item · 6 refused.

set -euo pipefail

SELF_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SELF_DIR/lv-orch-lib.sh"

cmd="${1:-}"; [ $# -gt 0 ] && shift
plan="" text="" evidence="" by="" task="" json=false open_only=false
while [ $# -gt 0 ]; do
  case "$1" in
    --evidence) evidence="${2:?--evidence needs a url}"; shift 2 ;;
    --by)       by="${2:?--by needs a contributor id}"; shift 2 ;;
    --task)     task="${2:?--task needs a task id}"; shift 2 ;;
    --json)     json=true; shift ;;
    --open)     open_only=true; shift ;;
    -h|--help)  wf_usage "$0"; exit 0 ;;
    -*)         wf_bad_option "$1" ;;
    *)
      if [ -z "$plan" ]; then plan="$1"; elif [ -z "$text" ]; then text="$1"; else wf_bad_option "$1"; fi
      shift ;;
  esac
done

refuse() { echo "lv-checklist: refused — $1" >&2; exit 6; }
die()    { echo "lv-checklist: $1" >&2; exit "${2:-1}"; }

[ "$(wf_cfg role client)" = "coordinator" ] && die "this is a coordinator — it has no plans"
root="$(wf_develop_root)"

json_str() {
  printf '"%s"' "$(printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e $'s/\t/\\\\t/g' -e 's/\r//g')"
}

# items <plan.md> → `x|space TAB text` per item in the post-ship checklist. The
# text of a ticked item is its text before the tick annotation.
items() {
  awk '
    /^## Post-ship checklist([ \t]|$)/ { f = 1; next }
    /^## / { f = 0 }
    f && /^- \[[ xX]\] / {
      mark = (substr($0, 4, 1) == " ") ? " " : "x"
      t = substr($0, 7)
      sub(/ _\(ticked by [^)]*\)_$/, "", t)
      print mark "\t" t
    }' "$1"
}

plan_file() {
  local id d
  id=$(printf '%s' "$1" | grep -oE "^($LV_PLN_RE)-[0-9]+$" || true)
  [ -n "$id" ] || die "'$1' is not a plan id"
  d=$(wf_plan_dir "$id") || die "no plan folder for $id"
  [ -f "$d/plan.md" ] || die "no plan.md for $id"
  printf '%s' "$d/plan.md"
}

case "$cmd" in
  list)
    if [ -n "$plan" ]; then files=("$(plan_file "$plan")")
    else files=(); for f in "$root"/plans/*/plan.md; do [ -f "$f" ] && files+=("$f"); done
    fi
    first=true
    $json && printf '['
    for f in ${files[@]+"${files[@]}"}; do
      d=$(basename "$(dirname "$f")")
      while IFS=$'\t' read -r mark t; do
        [ -n "$t" ] || continue
        $open_only && [ "$mark" = "x" ] && continue
        if $json; then
          $first || printf ','
          first=false
          printf '{"plan":%s,"ticked":%s,"text":%s}' "$(json_str "$(printf '%s' "$d" | grep -oE "^($LV_PLN_RE)-[0-9]+")")" \
            "$([ "$mark" = x ] && echo true || echo false)" "$(json_str "$t")"
        else
          printf '%s\t%s\t%s\n' "$d" "$mark" "$t"
        fi
      done < <(items "$f")
    done
    $json && printf ']\n'
    exit 0 ;;

  state|tick)
    [ -n "$plan" ] && [ -n "$text" ] || { wf_usage "$0" >&2; exit 1; }
    f=$(plan_file "$plan")
    hits=$(items "$f" | awk -F'\t' -v t="$text" '$2 == t { print $1 }')
    n=$(printf '%s' "$hits" | grep -c . || true)
    if [ "$cmd" = state ]; then
      case "$n" in
        0) echo missing ;;
        1) [ "$hits" = x ] && echo ticked || echo open ;;
        *) die "'$text' matches $n items in $plan" 2 ;;
      esac
      exit 0
    fi
    [ "$n" -gt 0 ] || die "no post-ship checklist item in $plan reads: $text"
    [ "$n" -eq 1 ] || die "'$text' matches $n items in $plan — name it by its whole text" 2
    [ "${LV_UNATTENDED:-0}" = "1" ] && refuse "a pipeline worker does not tick a person's check (LV_UNATTENDED=1)"
    [ -n "$evidence" ] && [ -n "$by" ] || die "tick needs --evidence <url> and --by <who>"
    printf '%s' "$evidence" | grep -E '^https?://[^[:space:]]+$' >/dev/null || die "--evidence must be an http(s) url"
    printf '%s' "$by" | grep -E '^[A-Za-z0-9._-]{1,40}$' >/dev/null || die "--by must be a contributor id"
    [ -z "$task" ] || printf '%s' "$task" | grep -E "^($LV_TSK_RE)-[0-9]+$" >/dev/null || die "--task must be a task id"
    if [ "$hits" = x ]; then echo "already ticked: $text"; exit 0; fi
    note="ticked by $by${task:+ via $task}, $(wf_today): $evidence"
    tmp=$(mktemp "$f.XXXXXX")
    awk -v t="$text" -v note="$note" '
      /^## Post-ship checklist([ \t]|$)/ { f = 1; print; next }
      /^## / { f = 0 }
      f && !done && $0 == "- [ ] " t { print "- [x] " t " _(" note ")_"; done = 1; next }
      { print }' "$f" > "$tmp"
    mv "$tmp" "$f"
    rel="${f#"$root"/}"
    id=$(basename "$(dirname "$f")" | grep -oE "^($LV_PLN_RE)-[0-9]+")
    (cd "$root" && "$SELF_DIR/lv-commit.sh" "checklist($id): ticked by $by${task:+ via $task}" --add "$rel" >/dev/null) \
      || die "the tick is written but could not be committed: $rel"
    echo "ticked: $id — $text"
    exit 0 ;;

  ""|*) wf_usage "$0" >&2; exit 1 ;;
esac
