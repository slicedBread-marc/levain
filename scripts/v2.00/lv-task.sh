#!/usr/bin/env bash
# lv-task.sh new --assignee <id> --title <t> --link <url> [--direction <text> | --direction-file <f|->]
#                --item "<project> <ID> [<checklist item text>]" [--item ...]
# lv-task.sh list [--assignee <id>] [--state open|all] [--json]
# lv-task.sh show <TSK-ID> [--json]
# lv-task.sh attach <TSK-ID> --item "<project> <ID> [<text>]"
# lv-task.sh pass <TSK-ID> <n> --evidence <url>
# lv-task.sh handback <TSK-ID> <n> --issue <url> [--brief <url>]
# lv-task.sh handback <TSK-ID> <n> --id <ID>
# lv-task.sh withdraw <TSK-ID> [--note <text>]
# lv-task.sh close-check [--json]
# lv-task.sh pull
# lv-task.sh contributors
#
# Tasks: one contributor's assignment, wrapping pipeline items (LVI-081).
#
# Levain tracks pieces of work; a Task keeps a PERSON's work on track. It is one
# assignment to one contributor: a title, a link, a few lines of direction, and
# the items it wraps, which may sit in several projects (a coordinator's Task
# can wrap an item in one project and two in another). It lives in
# tasks/<TSK-ID>.md in the project that writes it, usually the coordinator, and
# is committed there. Nothing is migrated: a contributor never needs access to
# that repo. The `task-sink` hook hands each change to whatever shows Tasks to
# the contributor (a portal), and the `task-results` hook brings results back.
# docs/tasks.md is the contract.
#
# LEVAIN HOLDS NO PERSONAL RECORDS. A contributor is an opaque id from
# levain.yml `contributors:` (never a name or an email), and a Task holds no
# hours, punches or notes about a person. Those belong to the portal.
#
# ITEMS, AND WHEN EACH IS DONE
#
#   checklist  <project> <PLN-ID> "<item text>"   a post-ship checklist item.
#              Done when TICKED — by `pass`, through that project's own
#              lv-checklist.sh, so the commit is the project's.
#   bug        <project> <BUG-ID>                  done when the bug is closed.
#   plan       <project> <PLN-ID>                  done when the plan is complete.
#
# Bugs and plans are read from the project, never set from here. Any item can
# also end HANDED BACK: the contributor recorded a fail (`handback --issue`,
# optionally with a brief for a fix), and once the operator's triage has filed
# it, `handback --id` closes the item. The item does not wait for the fix to
# ship; re-checking it is a new item on a later Task.
#
# A Task CLOSES when every item is ticked, done or handed back (`close-check`,
# which the rack runs). `withdraw` ends one by hand.
#
# LIVE PROJECTS: an item from a project that is past pre-launch is refused
# until that project declares a staging environment (LVI-076): a contributor's
# pass ticks staging only and never authorizes a production push.
#
#   new          writes TSK-NNN and commits it. Every assignee must be listed in
#                contributors:, and every project in that contributor's
#                `projects`. Prints the id.
#   list/show    plain lines, or JSON (schema 1, docs/tasks.md). Item status is
#                as recorded; `close-check` refreshes bug and plan items.
#   attach       adds an item to an open Task (triage gathers a filing here).
#   pass         records a pass on a checklist item and ticks it in its project.
#   handback     --issue: the contributor's fail, waiting on triage.
#                --id: triage filed it; the item is handed back.
#   pull         asks the task-results hook for results recorded elsewhere,
#                applies each (a pass ticks; a fail waits on triage) and
#                consumes it there. Result text never reaches this script: only
#                ids and urls, each checked against a strict pattern.
#   contributors the configured ids, one per line: <id> TAB <roles> TAB <projects>
#
# Never run by a pipeline worker (LV_UNATTENDED=1 is refused for every write,
# exit 6): assigning a person work is the operator's act.
#
# Exit: 0 ok · 1 usage or not found · 2 refused input · 3 a project refused
# (not pre-launch, no such item) · 6 refused (pipeline worker)

set -euo pipefail

SELF_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SELF_DIR/lv-orch-lib.sh"
source "$SELF_DIR/lv-lock.sh"

cmd="${1:-}"; [ $# -gt 0 ] && shift
assignee="" title="" link="" direction="" direction_file="" state_filter=open json=false
evidence="" issue="" brief="" filed="" note=""
items_in=() pos=()
while [ $# -gt 0 ]; do
  case "$1" in
    --assignee)       assignee="${2:?--assignee needs a contributor id}"; shift 2 ;;
    --title)          title="${2:?--title needs text}"; shift 2 ;;
    --link)           link="${2:?--link needs a url}"; shift 2 ;;
    --direction)      direction="${2?--direction needs text}"; shift 2 ;;
    --direction-file) direction_file="${2:?--direction-file needs a file or -}"; shift 2 ;;
    --item)           items_in+=("${2:?--item needs \"<project> <ID> [text]\"}"); shift 2 ;;
    --state)          state_filter="${2:?--state needs open or all}"; shift 2 ;;
    --evidence)       evidence="${2:?--evidence needs a url}"; shift 2 ;;
    --issue)          issue="${2:?--issue needs a url}"; shift 2 ;;
    --brief)          brief="${2:?--brief needs a url}"; shift 2 ;;
    --id)             filed="${2:?--id needs the filed id}"; shift 2 ;;
    --note)           note="${2:?--note needs text}"; shift 2 ;;
    --json)           json=true; shift ;;
    -h|--help)        wf_usage "$0"; exit 0 ;;
    -*)               wf_bad_option "$1" ;;
    *)                pos+=("$1"); shift ;;
  esac
done

die()    { echo "lv-task: $1" >&2; exit "${2:-1}"; }
refuse() { echo "lv-task: refused — $1" >&2; exit 6; }
writer() { [ "${LV_UNATTENDED:-0}" = "1" ] && refuse "a pipeline worker does not assign people work (LV_UNATTENDED=1)"; return 0; }

ROOT="$(wf_develop_root)"
TASKS="$ROOT/tasks"
URL_RE='^https?://[^[:space:]<>"]+$'
# is_url <value> — http(s), no whitespace or markup characters, at most 2000
# characters. (BSD grep caps a {n,m} repetition at 255, so length is separate.)
is_url() { [ "${#1}" -le 2000 ] && printf '%s' "$1" | grep -E "$URL_RE" >/dev/null; }
ID_RE='^[A-Z]{1,5}-[0-9]{1,6}$'
SLUG_RE='^[A-Za-z0-9._-]{1,64}$'

json_str() {
  printf '%s' "$1" | awk 'BEGIN { ORS = ""; printf "\"" }
    { gsub(/\\/, "\\\\"); gsub(/"/, "\\\""); gsub(/\t/, "\\t"); gsub(/\r/, "")
      if (NR > 1) printf "\\n"; print }
    END { printf "\"" }'
}

# ── Contributors ──────────────────────────────────────────────────────────
# levain.yml:
#   contributors:
#     c1:
#       roles: tester
#       projects: client-f client-c
contributor_rows() {
  local cfg; lv_config_into cfg "$ROOT"
  [ -f "$cfg" ] || return 0
  awk '
    /^[^ #]/ { sec = $0; sub(/:.*/, "", sec); next }
    sec != "contributors" { next }
    /^  [A-Za-z0-9._-]+:[ \t]*$/ { if (id != "") print id "\t" r "\t" p; id = $1; sub(/:$/, "", id); r = ""; p = ""; next }
    /^    roles:/    { v = $0; sub(/^    roles:[ \t]*/, "", v); gsub(/[\[\],"]/, " ", v); gsub(/  +/, " ", v); sub(/^ /, "", v); sub(/ $/, "", v); r = v; next }
    /^    projects:/ { v = $0; sub(/^    projects:[ \t]*/, "", v); gsub(/[\[\],"]/, " ", v); gsub(/  +/, " ", v); sub(/^ /, "", v); sub(/ $/, "", v); p = v; next }
    END { if (id != "") print id "\t" r "\t" p }' "$cfg"
}

contributor_projects() {
  contributor_rows | awk -F'\t' -v id="$1" '$1 == id { print $3; found = 1 } END { exit !found }'
}

# ── Projects ──────────────────────────────────────────────────────────────
# project_path <name> — a coordinator's coordinates: entry, or this project
# itself (by project_slug or folder name).
project_path() {
  local name="$1" entry
  if [ "$(wf_cfg role client)" = "coordinator" ]; then
    while IFS= read -r entry; do
      [ -n "$entry" ] || continue
      [ "${entry%%:*}" = "$name" ] && { printf '%s' "${entry#*:}"; return 0; }
    done < <(wf_cfg_list coordinates)
    return 1
  fi
  if [ "$name" = "$(basename "$ROOT")" ] || [ "$name" = "$(wf_cfg project_slug "")" ]; then
    printf '%s' "$ROOT"; return 0
  fi
  return 1
}

project_prelaunch() { ( LV_CFG_ROOT="$1"; wf_prelaunch ); }

# kind_of <path> <ID> — bug when a bug folder carries it, plan when a plan
# folder does. Prefix-agnostic: the target may rename its prefixes.
kind_of() {
  local p="$1" id="$2" d
  for d in "$p"/bugs/open/"$id"-* "$p"/bugs/open/"$id" "$p"/bugs/closed/"$id"-* "$p"/bugs/closed/"$id"; do
    [ -e "$d" ] && { echo bug; return 0; }
  done
  for d in "$p"/plans/"$id"-*; do [ -d "$d" ] && { echo plan; return 0; }; done
  return 1
}

# item_done <path> <kind> <ID> <text> → exit 0 when the item reached its target.
item_done() {
  local p="$1" kind="$2" id="$3" text="$4" d
  case "$kind" in
    bug)  for d in "$p"/bugs/closed/"$id"-* "$p"/bugs/closed/"$id"; do [ -e "$d" ] && return 0; done; return 1 ;;
    plan) [ "$(wf_state_of "$id" "$p/plans/REGISTRY.md")" = complete ] ;;
    checklist) [ "$(target_run "$p" lv-checklist.sh state "$id" "$text" 2>/dev/null)" = ticked ] ;;
  esac
}

# target_run <path> <script> [args] — the target's own harness, so whatever it
# writes is committed by that project.
target_run() {
  local p="$1"; shift
  if [ "$p" = "$ROOT" ]; then "$SELF_DIR/$1" "${@:2}"; return; fi
  [ -x "$p/scripts/lv-exec.sh" ] || { echo "lv-task: $p has no scripts/lv-exec.sh" >&2; return 1; }
  ( cd "$p" && LV_CFG_ROOT= scripts/lv-exec.sh "$@" )
}

# ── The file ──────────────────────────────────────────────────────────────
# tasks/TSK-NNN.md:
#   # TSK-NNN — <title>
#   > **Assignee:** c1 · **State:** open · **Created:** <date> · **Closed:** —
#   > **Link:** <url>
#   ## Direction
#   <text>
#   ## Items
#   - <n> | <project> | <kind> | <ID> | <status> | <text>
#   ## Log
#   - <utc> <event>
task_file() {
  local id="$1"
  printf '%s' "$id" | grep -E "^($LV_TSK_RE)-[0-9]+$" >/dev/null || die "'$id' is not a task id"
  [ -f "$TASKS/$id.md" ] || die "no task $id"
  printf '%s' "$TASKS/$id.md"
}

field() { sed -n "s/.*\*\*$2:\*\* \([^·]*\).*/\1/p" "$1" | head -1 | sed 's/[[:space:]]*$//'; }

# items_of <file> → n TAB project TAB kind TAB id TAB status TAB text
items_of() {
  awk '/^## Items/ { f = 1; next } /^## / { f = 0 }
    f && /^- [0-9]+ \| / {
      line = substr($0, 3); out = ""
      for (i = 1; i <= 5; i++) { k = index(line, " | "); out = out substr(line, 1, k - 1) "\t"; line = substr(line, k + 3) }
      print out line }' "$1"
}

direction_of() { awk '/^## Direction/ { f = 1; next } /^## / { f = 0 } f' "$1" | sed '1{/^$/d;}' | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}'; }

set_status() {  # <file> <n> <status>
  local tmp; tmp=$(mktemp "$1.XXXXXX")
  awk -v n="$2" -v st="$3" '/^## Items/ { f = 1 } /^## Log/ { f = 0 }
    f && index($0, "- " n " | ") == 1 {
      line = substr($0, 3); pre = ""
      for (i = 1; i <= 4; i++) { k = index(line, " | "); pre = pre substr(line, 1, k + 2); line = substr(line, k + 3) }
      k = index(line, " | "); print "- " pre st " | " substr(line, k + 3); next }
    { print }' "$1" > "$tmp" && mv "$tmp" "$1"
}

set_header() {  # <file> <key> <value>
  local tmp; tmp=$(mktemp "$1.XXXXXX")
  awk -v k="$2" -v v="$3" 'index($0, "**" k ":** ") && !done {
      pat = "\\*\\*" k ":\\*\\* [^·]*"; sub(pat, "**" k ":** " v " "); sub(/ +$/, ""); done = 1 }
    { print }' "$1" > "$tmp" && mv "$tmp" "$1"
}

log_event() { printf -- '- %s %s\n' "$(wf_now)" "$2" >> "$1"; }

commit_task() {  # <file> <message>
  (cd "$ROOT" && "$SELF_DIR/lv-commit.sh" "$2" --add "tasks/$(basename "$1")" >/dev/null) \
    || die "written but not committed: tasks/$(basename "$1")"
}

task_json() {
  local f="$1" id st first=true n p k i s t closed
  id=$(basename "$f" .md); closed=$(field "$f" Closed)
  printf '{"schema":1,"id":%s,"assignee":%s,"state":%s,"created":%s,"closed":%s,"title":%s,"link":%s,"direction":%s,"items":[' \
    "$(json_str "$id")" "$(json_str "$(field "$f" Assignee)")" "$(json_str "$(field "$f" State)")" \
    "$(json_str "$(field "$f" Created)")" "$([ "$closed" = "—" ] || [ -z "$closed" ] && echo null || json_str "$closed")" \
    "$(json_str "$(sed -n '1s/^# [^ ]* — //p' "$f")")" "$(json_str "$(field "$f" Link)")" "$(json_str "$(direction_of "$f")")"
  while IFS=$'\t' read -r n p k i s t; do
    $first || printf ','; first=false
    printf '{"n":%s,"project":%s,"kind":%s,"id":%s,"status":%s,"text":%s}' "$n" "$(json_str "$p")" "$(json_str "$k")" \
      "$(json_str "$i")" "$(json_str "$s")" "$([ -n "$t" ] && json_str "$t" || echo null)"
  done < <(items_of "$f")
  printf ']}'
}

# sink <file> — hand the Task to task-sink as <TSK-ID> <json-file>. An observe
# hook gets no stdin, so the JSON travels as a file that lives for the call.
sink() {
  local j; j=$(mktemp "${TMPDIR:-/tmp}/lv-task.XXXXXX") || return 0
  task_json "$1" > "$j"
  "$SELF_DIR/lv-hook.sh" task-sink "$(basename "$1" .md)" "$j" >&2 || true
  rm -f "$j"
}

# parse_item "<project> <ID> [text]" <assignee> → n-less row: project TAB kind TAB id TAB text
parse_item() {
  local spec="$1" who="$2" project id text path kind allowed st
  project="${spec%% *}"; spec="${spec#"$project"}"; spec="${spec# }"
  id="${spec%% *}"; text="${spec#"$id"}"; text="${text# }"
  printf '%s' "$project" | grep -E "$SLUG_RE" >/dev/null || die "item: '$project' is not a project name" 2
  printf '%s' "$id" | grep -E "$ID_RE" >/dev/null || die "item: '$id' is not an id" 2
  allowed=$(contributor_projects "$who") || die "'$who' is not in contributors:" 2
  case " $allowed " in *" $project "*) ;; *) die "'$who' does not work on $project (contributors.$who.projects)" 2 ;; esac
  path=$(project_path "$project") || die "no project '$project' here (coordinates:)" 2
  project_prelaunch "$path" \
    || die "$project is past pre-launch and declares no staging environment; a contributor's pass may not stand for production (LVI-076)" 3
  kind=$(kind_of "$path" "$id") || die "$project has no $id" 3
  if [ -n "$text" ]; then
    [ "$kind" = plan ] || die "item text names a checklist item, and $id is a $kind" 2
    [ "${#text}" -le 1000 ] || die "item text is over 1000 characters" 2
    st=$(target_run "$path" lv-checklist.sh state "$id" "$text" 2>/dev/null) \
      || die "$project $id: the text matches more than one checklist item; give its whole text" 2
    case "$st" in
      open|ticked) ;;
      *) die "$project $id has no post-ship checklist item reading: $text" 3 ;;
    esac
    kind=checklist
  fi
  printf '%s\t%s\t%s\t%s\n' "$project" "$kind" "$id" "$text"
}

# ── Applying a result (pass, handback, pull) ──────────────────────────────
apply_pass() {  # <task-id> <n> <evidence>
  local f n="$2" row p k i s t path who
  f=$(task_file "$1")
  [ "$(field "$f" State)" = open ] || die "$1 is not open" 2
  row=$(items_of "$f" | awk -F'\t' -v n="$n" '$1 == n') ; [ -n "$row" ] || die "$1 has no item $n" 1
  IFS=$'\t' read -r _ p k i s t <<< "$row"
  [ "$k" = checklist ] || die "item $n is a $k: it is read from $p, never set" 2
  is_url "$3" || die "--evidence must be an http(s) url" 2
  [ "$s" = ticked ] && return 0
  path=$(project_path "$p") || die "no project '$p' here" 3
  who=$(field "$f" Assignee)
  target_run "$path" lv-checklist.sh tick "$i" "$t" --evidence "$3" --by "$who" --task "$1" >/dev/null || die "$p refused the tick" 3
  set_status "$f" "$n" ticked
  log_event "$f" "item $n pass $3"
  commit_task "$f" "task($1): item $n ticked"
  sink "$f"
}

apply_handback() {  # <task-id> <n> <issue> <brief> <filed-id>
  local f n="$2" row s
  f=$(task_file "$1")
  [ "$(field "$f" State)" = open ] || die "$1 is not open" 2
  row=$(items_of "$f" | awk -F'\t' -v n="$n" '$1 == n') ; [ -n "$row" ] || die "$1 has no item $n" 1
  IFS=$'\t' read -r _ _ _ _ s _ <<< "$row"
  if [ -n "$5" ]; then
    printf '%s' "$5" | grep -E "$ID_RE" >/dev/null || die "--id must be the filed id" 2
    [ "$s" = handed-back ] && return 0
    set_status "$f" "$n" handed-back
    log_event "$f" "item $n handed back as $5"
  else
    is_url "$3" || die "--issue must be an http(s) url" 2
    [ -z "$4" ] || is_url "$4" || die "--brief must be an http(s) url" 2
    case "$s" in failed|handed-back|ticked|done) return 0 ;; esac
    set_status "$f" "$n" failed
    log_event "$f" "item $n fail issue=$3${4:+ brief=$4}"
  fi
  commit_task "$f" "task($1): item $n ${5:+handed back as $5}${5:-failed, waiting on triage}"
  sink "$f"
}

# ── Verbs ─────────────────────────────────────────────────────────────────
case "$cmd" in
  contributors) contributor_rows; exit 0 ;;

  new)
    writer
    [ -n "$assignee" ] && [ -n "$title" ] && [ -n "$link" ] && [ ${#items_in[@]} -gt 0 ] \
      || die "new needs --assignee, --title, --link and at least one --item"
    printf '%s' "$assignee" | grep -E "$SLUG_RE" >/dev/null || die "--assignee must be a contributor id" 2
    title=$(printf '%s' "$title" | tr '\n\t' '  ' | sed 's/^ *//; s/ *$//')
    [ -n "$title" ] && [ "${#title}" -le 200 ] || die "--title must be 1-200 characters" 2
    is_url "$link" || die "--link must be an http(s) url" 2
    if [ -n "$direction_file" ]; then
      if [ "$direction_file" = - ]; then direction=$(cat); else direction=$(cat "$direction_file"); fi
    fi
    [ "${#direction}" -le 4000 ] || die "direction is over 4000 characters" 2
    printf '%s\n' "$direction" | grep '^## ' >/dev/null && die "direction may not contain a '## ' heading line" 2
    [ ${#items_in[@]} -le 50 ] || die "a task wraps at most 50 items" 2
    rows=""
    for spec in "${items_in[@]}"; do rows+="$(parse_item "$spec" "$assignee")"$'\n'; done
    mkdir -p "$TASKS"
    wf_lock_acquire tasks
    max=0
    for f in "$TASKS"/*.md; do
      [ -f "$f" ] || continue
      num=$(basename "$f" .md | grep -oE "^($LV_TSK_RE)-[0-9]+$" | grep -oE '[0-9]+$' || true)
      [ -n "$num" ] && [ "$((10#$num))" -gt "$max" ] && max=$((10#$num))
    done
    id=$(printf '%s-%03d' "$LV_TSK" $((max + 1)))
    f="$TASKS/$id.md"
    {
      printf '# %s — %s\n\n' "$id" "$title"
      printf '> **Assignee:** %s · **State:** open · **Created:** %s · **Closed:** —\n' "$assignee" "$(wf_today)"
      printf '> **Link:** %s\n\n## Direction\n\n%s\n\n## Items\n\n' "$link" "$direction"
      n=0
      while IFS=$'\t' read -r p k i t; do
        [ -n "$p" ] || continue
        n=$((n + 1)); printf -- '- %d | %s | %s | %s | open | %s\n' "$n" "$p" "$k" "$i" "$t"
      done <<< "$rows"
      printf '\n## Log\n\n'
    } > "$f"
    log_event "$f" "created for $assignee"
    commit_task "$f" "task($id): new, for $assignee"
    sink "$f"
    echo "$id"
    exit 0 ;;

  attach)
    writer
    [ ${#pos[@]} -eq 1 ] && [ ${#items_in[@]} -eq 1 ] || die "attach <TSK-ID> --item \"<project> <ID> [text]\""
    f=$(task_file "${pos[0]}")
    [ "$(field "$f" State)" = open ] || die "${pos[0]} is not open" 2
    row=$(parse_item "${items_in[0]}" "$(field "$f" Assignee)")
    IFS=$'\t' read -r p k i t <<< "$row"
    items_of "$f" | awk -F'\t' -v p="$p" -v i="$i" -v t="$t" '$2 == p && $4 == i && $6 == t { found = 1 } END { exit !found }' \
      && { echo "already on ${pos[0]}: $p $i"; exit 0; }
    n=$(( $(items_of "$f" | awk -F'\t' 'END { print $1 + 0 }') + 1 ))
    last=$(awk '/^## Items/ { f = 1 } /^## Log/ { f = 0 } f && /^- [0-9]+ \| / { l = NR } END { print l + 0 }' "$f")
    tmp=$(mktemp "$f.XXXXXX")
    awk -v at="$last" -v line="- $n | $p | $k | $i | open | $t" '{ print } NR == at { print line }' "$f" > "$tmp"
    mv "$tmp" "$f"
    log_event "$f" "item $n attached: $p $i"
    commit_task "$f" "task(${pos[0]}): attached $p $i"
    sink "$f"
    echo "attached as item $n"
    exit 0 ;;

  pass)
    writer
    [ ${#pos[@]} -eq 2 ] && [ -n "$evidence" ] || die "pass <TSK-ID> <n> --evidence <url>"
    apply_pass "${pos[0]}" "${pos[1]}" "$evidence"
    echo "${pos[0]} item ${pos[1]}: ticked"
    exit 0 ;;

  handback)
    writer
    [ ${#pos[@]} -eq 2 ] || die "handback <TSK-ID> <n> --issue <url> [--brief <url>] | --id <ID>"
    [ -n "$issue" ] || [ -n "$filed" ] || die "handback needs --issue or --id"
    apply_handback "${pos[0]}" "${pos[1]}" "$issue" "$brief" "$filed"
    echo "${pos[0]} item ${pos[1]}: ${filed:+handed back as $filed}${filed:-failed, waiting on triage}"
    exit 0 ;;

  withdraw)
    writer
    [ ${#pos[@]} -eq 1 ] || die "withdraw <TSK-ID> [--note <text>]"
    f=$(task_file "${pos[0]}")
    [ "$(field "$f" State)" = open ] || die "${pos[0]} is not open" 2
    set_header "$f" State withdrawn; set_header "$f" Closed "$(wf_today)"
    log_event "$f" "withdrawn${note:+: $(printf '%s' "$note" | tr '\n' ' ')}"
    commit_task "$f" "task(${pos[0]}): withdrawn"
    sink "$f"
    echo "${pos[0]}: withdrawn"
    exit 0 ;;

  close-check)
    writer
    closed=()
    for f in "$TASKS"/*.md; do
      [ -f "$f" ] && [ "$(field "$f" State)" = open ] || continue
      id=$(basename "$f" .md); changed=false; all=true
      while IFS=$'\t' read -r n p k i s t; do
        case "$s" in ticked|done|handed-back) continue ;; esac
        path=$(project_path "$p") || { all=false; continue; }
        if [ "$k" != checklist ] && item_done "$path" "$k" "$i" "$t"; then
          set_status "$f" "$n" done; log_event "$f" "item $n done ($p $i)"; changed=true
        elif [ "$k" = checklist ] && [ "$s" = open ] && item_done "$path" "$k" "$i" "$t"; then
          set_status "$f" "$n" ticked; log_event "$f" "item $n ticked in $p"; changed=true
        else
          all=false
        fi
      done < <(items_of "$f")
      if $all; then
        set_header "$f" State closed; set_header "$f" Closed "$(wf_today)"
        log_event "$f" "closed: every item reached its target"; changed=true; closed+=("$id")
      fi
      if $changed; then commit_task "$f" "task($id): $($all && echo closed || echo items refreshed)"; sink "$f"; fi
    done
    if $json; then
      printf '['; first=true
      for id in ${closed[@]+"${closed[@]}"}; do $first || printf ','; first=false; json_str "$id"; done
      printf ']\n'
    else
      for id in ${closed[@]+"${closed[@]}"}; do echo "closed: $id"; done
    fi
    exit 0 ;;

  pull)
    writer
    rc=0; out=$("$SELF_DIR/lv-hook.sh" task-results list </dev/null) || rc=$?
    [ "$rc" -eq 3 ] && exit 0
    [ "$rc" -eq 0 ] || die "task-results list failed (exit $rc)" 1
    applied=() refused=0
    # Tab is whitespace to `read`, so empty columns would collapse; split on
    # a unit separator instead.
    while IFS=$'\037' read -r ref tid n outcome ev iss br; do
      [ -n "$ref" ] || continue
      if ! printf '%s' "$ref" | grep -E "$SLUG_RE" >/dev/null \
        || ! printf '%s' "$tid" | grep -E "^($LV_TSK_RE)-[0-9]+$" >/dev/null \
        || ! printf '%s' "$n" | grep -E '^[0-9]{1,3}$' >/dev/null; then
        echo "lv-task: pull: a malformed result line was skipped" >&2; refused=$((refused + 1)); continue
      fi
      case "$outcome" in
        pass) ( apply_pass "$tid" "$n" "$ev" ) && applied+=("$ref") || refused=$((refused + 1)) ;;
        fail) ( apply_handback "$tid" "$n" "$iss" "${br:-}" "" ) && applied+=("$ref") || refused=$((refused + 1)) ;;
        *)    echo "lv-task: pull: result $ref has outcome '$outcome'; skipped" >&2; refused=$((refused + 1)) ;;
      esac
    done < <(printf '%s\n' "$out" | tr '\t' '\037')
    if [ ${#applied[@]} -gt 0 ]; then
      "$SELF_DIR/lv-hook.sh" task-results consume "${applied[@]}" </dev/null >/dev/null \
        || echo "lv-task: pull: applied ${#applied[@]} but the source did not mark them consumed; the next pull re-applies them, which changes nothing" >&2
    fi
    echo "pulled: ${#applied[@]} applied, $refused skipped"
    exit 0 ;;

  list)
    case "$state_filter" in open|all) ;; *) die "--state is open or all" ;; esac
    first=true; $json && printf '['
    for f in "$TASKS"/*.md; do
      [ -f "$f" ] || continue
      [ "$state_filter" = all ] || [ "$(field "$f" State)" = open ] || continue
      [ -z "$assignee" ] || [ "$(field "$f" Assignee)" = "$assignee" ] || continue
      if $json; then $first || printf ','; first=false; task_json "$f"
      else
        tot=$(items_of "$f" | grep -c . || true)
        fin=$(items_of "$f" | awk -F'\t' '$5 ~ /^(ticked|done|handed-back)$/' | grep -c . || true)
        printf '%s\t%s\t%s\t%s/%s\t%s\n' "$(basename "$f" .md)" "$(field "$f" Assignee)" "$(field "$f" State)" "$fin" "$tot" \
          "$(sed -n '1s/^# [^ ]* — //p' "$f")"
      fi
    done
    $json && printf ']\n'
    exit 0 ;;

  show)
    [ ${#pos[@]} -eq 1 ] || die "show <TSK-ID>"
    f=$(task_file "${pos[0]}")
    if $json; then task_json "$f"; printf '\n'; else cat "$f"; fi
    exit 0 ;;

  ""|*) wf_usage "$0" >&2; exit 1 ;;
esac
