#!/usr/bin/env bash
# lv-escape.sh --candidates | --file <BUG-NNN> | --summary [--from <date>] [--to <date>]
#
# Escape review (a client's LVI-082). A bug filed with `--regresses PLN-NNN`
# escaped a shipped plan: something in spec, verify or test should have caught
# it. The daemon's escape-review role reads the bug and the plan, writes
# escape.md in the bug's folder, and this script turns that into a lesson for
# the library — so the same class does not recur across plans and clients.
#
#   --candidates   bugs (open, triaged or closed) whose bug.md names a plan in
#                  **Regresses:** and whose folder has no escape.md, one
#                  BUG-NNN per line. The orchestrator's candidates for the role
#   --file <BUG>   act on that bug's escape.md, then commit it with
#                  `escape(BUG-NNN): …` (lv-commit.sh):
#                    Missed by: spec | verify | test  → lv-issue.sh, --source
#                                  lv-<stage>, the change as expected behaviour
#                    Missed by: catalogue            → lv-issue.sh against lv-test
#                                  proposing a catalogue entry
#                    Missed by: none-foreseeable     → nothing filed
#                  Before filing, an open entry in WORKFLOW-ISSUES.md with the same
#                  source and class (`escape: <stage>` in its context) covers it:
#                  escape.md gets `**Covered by:** LVI-NNN` and nothing is filed.
#                  Prints ESCAPE_MISSED_BY=… and ESCAPE_ACTION=filed|covered|none
#   --summary      `<stage>\t<count>` for escape.md files of bugs filed in
#                  [--from, --to) (lv-quality.sh)
#
# escape.md shape (the worker writes it; lines are read by their labels):
#   # Escape review — BUG-NNN
#   **Plan:** PLN-NNN
#   **Missed by:** spec | verify | test | catalogue | none-foreseeable
#   **Why:** <three sentences at most>
#   **Change that would have caught it:** <one change, stated as expected behaviour>
#
# Exit 0 · 1 escape.md missing or malformed · 2 usage.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lv-orch-lib.sh
source "$SELF_DIR/lv-orch-lib.sh"

mode="${1:-}"; shift 2>/dev/null || true
root="$(wf_develop_root)"
cd "$root" || exit 2

bug_dir() {   # bug_dir <BUG-NNN> → bugs/<state>/BUG-NNN-slug
  local d
  for d in bugs/open/"$1"-* bugs/triaged/"$1"-* bugs/closed/"$1"-* bugs/open/"$1" bugs/triaged/"$1" bugs/closed/"$1"; do
    [ -f "$d/bug.md" ] && { printf '%s' "$d"; return 0; }
  done
  return 1
}
field() {     # field <file> <label> → the text after **<label>:**
  sed -n "s/^\*\*$2:\*\*[[:space:]]*//p" "$1" | head -1 | sed 's/[[:space:]]*$//'
}

case "$mode" in
  --candidates)
    for f in bugs/open/*/bug.md bugs/triaged/*/bug.md bugs/closed/*/bug.md; do
      [ -f "$f" ] || continue
      [ -f "$(dirname "$f")/escape.md" ] && continue
      grep -qE "^> \*\*Regresses:\*\*[[:space:]]*($LV_PLN_RE)-[0-9]+[[:space:]]*$" "$f" || continue
      basename "$(dirname "$f")" | grep -oE "^($LV_BUG_RE)-[0-9]+" || true
    done | sort -u
    ;;

  --summary)
    from="0000"; to="9999"
    while [ $# -gt 0 ]; do
      case "$1" in --from) from="$2"; shift 2 ;; --to) to="$2"; shift 2 ;; *) wf_bad_option "$1" ;; esac
    done
    for e in bugs/*/*/escape.md; do
      [ -f "$e" ] || continue
      d=$(sed -n 's/^> \*\*Filed:\*\*[[:space:]]*//p' "$(dirname "$e")/bug.md" 2>/dev/null | head -1 | cut -c1-10)
      [ -n "$d" ] || continue
      # ISO dates: string order is date order (SC2071 misreads them as numbers).
      # shellcheck disable=SC2071
      [[ "$d" < "${from:0:10}" ]] && continue
      # shellcheck disable=SC2071
      [ "$to" = 9999 ] || [[ "$d" < "${to:0:10}" ]] || continue
      field "$e" "Missed by" | awk '{ print $1 }'
    done | sort | uniq -c | awk '{ printf "%s\t%d\n", $2, $1 }'
    ;;

  --file)
    bug=$(printf '%s' "${1:-}" | grep -oE "^($LV_BUG_RE)-[0-9]+" || true)
    [ -n "$bug" ] || { echo "Usage: $0 --file <BUG-NNN>" >&2; exit 2; }
    dir=$(bug_dir "$bug") || { echo "lv-escape: no bug folder for $bug" >&2; exit 1; }
    esc="$dir/escape.md"
    [ -f "$esc" ] || { echo "lv-escape: $esc does not exist — write it first" >&2; exit 1; }
    missed=$(field "$esc" "Missed by" | awk '{ print tolower($1) }')
    plan=$(field "$esc" "Plan" | grep -oE "^($LV_PLN_RE)-[0-9]+" || true)
    [ -n "$plan" ] || plan=$(sed -n 's/^> \*\*Regresses:\*\*[[:space:]]*//p' "$dir/bug.md" | head -1)
    why=$(field "$esc" "Why")
    change=$(field "$esc" "Change that would have caught it")
    case "$missed" in
      spec|verify|test) source="lv-$missed" ;;
      catalogue)        source="lv-test" ;;
      none-foreseeable) source="" ;;
      *) echo "lv-escape: $esc has no valid **Missed by:** (spec|verify|test|catalogue|none-foreseeable)" >&2; exit 1 ;;
    esac
    if [ -n "$source" ] && { [ -z "$change" ] || [ -z "$why" ]; }; then
      echo "lv-escape: $esc needs **Why:** and **Change that would have caught it:**" >&2; exit 1
    fi
    action=none; ref=""
    if [ -n "$source" ]; then
      # An open entry with the same source and class already covers it.
      ref=$(awk -v src="$source" -v cls="escape: $missed" '
        /^## [A-Z]+-[0-9]+ — / { id = $2; s = $4; open = 0; ctx = ""; next }
        /^\*\*Status:\*\*[[:space:]]*open/ { open = 1 }
        /^\*\*Context:\*\*/ { ctx = $0 }
        id != "" && s == src && open && index(ctx, cls) { print id; id = "" }
      ' WORKFLOW-ISSUES.md 2>/dev/null | tail -1)
      if [ -n "$ref" ]; then
        action=covered
        printf '\n**Covered by:** %s\n' "$ref" >> "$esc"
      else
        expected="$change"
        [ "$missed" = catalogue ] && expected="A security/test catalogue entry: $change"
        out=$("$SELF_DIR/lv-issue.sh" --source "$source" --expected "$expected" \
              --actual "$bug escaped $plan: $why" \
              --context "escape: $missed; $bug regresses $plan (escape review, LVI-082)" 2>&1 || true)
        ref=$(printf '%s\n' "$out" | grep -oE '[A-Z]+-[0-9]+' | grep -vE "^($LV_BUG_RE|$LV_PLN_RE)-" | head -1)
        action=filed
        printf '\n**Filed:** %s\n' "${ref:-an lv-issue}" >> "$esc"
      fi
    fi
    "$SELF_DIR/lv-commit.sh" "escape($bug): missed by $missed${ref:+ — $action $ref}" --add "$esc" >/dev/null 2>&1 \
      || echo "lv-escape: $esc written but not committed" >&2
    wf_event escape "$bug" "missed by $missed; $action${ref:+ $ref}"
    echo "ESCAPE_MISSED_BY=$missed"
    echo "ESCAPE_ACTION=$action${ref:+ $ref}"
    ;;

  -h|--help) wf_usage ;;
  *) wf_usage >&2; exit 2 ;;
esac
exit 0
