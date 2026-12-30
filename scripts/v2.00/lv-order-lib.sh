# shellcheck shell=bash
# lv-order-lib.sh — the machine-wide project order, plan boosts, and the
# schedule they give the suite queue (the coordinator's LVI-117). Sourced by
# lv-orch-lib.sh; lv-order.sh is the command and the rack's `o` the screen.
#
# Every project on a machine shares its suite slots, and the queue used to know
# only "deploy, release, the rest" and the time of asking: a project nobody was
# waiting for could hold both slots for hours in front of the one somebody was.
#
#   project-order   one project a line, first is first: <name>TAB<slug>. The
#                   comment `# source=` says vision (seeded by the
#                   project-ranking hook, and re-seeded when that changes) or
#                   operator (a person picked, so nothing re-seeds it).
#   boosts          <epoch>TAB<name>TAB<slug>TAB<ID>TAB<path>: one plan or bug
#                   ahead of the whole order until it is complete.
#
# Both live beside the operator's config.yml and are written only by
# lv-order.sh, which refuses an unattended worker: a person sets the order.
# With neither file, the queue is what it was before: class, then time.
#
# The files are read each time a waiter looks, never copied into a queue
# entry, so a new order reaches runs that are already waiting.

# Beside whichever operator config is in use. A caller working on a registry of
# its own (LV_DEPLOYMENTS: a fixture) gets an order of its own, never the
# machine's.
wf_order_dir() {
  if [ -n "${LV_ORDER_DIR:-}" ]; then printf '%s' "$LV_ORDER_DIR"
  elif [ -n "${LV_OPERATOR_CONFIG:-}" ]; then dirname "$LV_OPERATOR_CONFIG"
  elif [ -n "${LV_DEPLOYMENTS:-}" ]; then printf '%s/levain-order' "$(dirname "$LV_DEPLOYMENTS")"
  else printf '%s/levain' "${XDG_CONFIG_HOME:-$HOME/.config}"; fi
}
wf_order_file() { printf '%s/project-order' "$(wf_order_dir)"; }
wf_boost_file() { printf '%s/boosts' "$(wf_order_dir)"; }

# wf_order_on — 0 when an order or a boost is in force.
wf_order_on() { [ -s "$(wf_order_file)" ] || [ -s "$(wf_boost_file)" ]; }

# _wf_reg_row <path> <PLN-n> — "state<TAB>deps" from that project's registry.
_wf_reg_row() {
  [ -f "$1/plans/REGISTRY.md" ] || return 0
  awk -F'|' -v id="$2" '
    function t(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    t($2) == id { print t($4) "\t" t($10); exit }' "$1/plans/REGISTRY.md"
}

# _wf_bug_plan <path> <BUG-n> — the plan a bug became: the plan whose own
# `Bug:` line names it. Empty while it has none.
_wf_bug_plan() {
  local f
  f=$(grep -lE "^> \*\*Bug:\*\*[[:space:]]*$2([^0-9]|\$)" "$1"/plans/*/plan.md 2>/dev/null | head -1) || true
  [ -n "$f" ] || return 0
  basename "$(dirname "$f")" | grep -oE '^[A-Z]+-[0-9]+' || true
}

_wf_id_open() {   # <path> <id>: does this still have work ahead of it?
  local st d
  case "$(lv_id_kind "$2")" in
    bug) for d in "$1"/bugs/open/"$2" "$1"/bugs/open/"$2"-* "$1"/bugs/triaged/"$2" "$1"/bugs/triaged/"$2"-*; do
             [ -e "$d" ] && return 0
           done
           return 1 ;;
    *) st=$(_wf_reg_row "$1" "$2"); st=${st%%$'\t'*}
       case "$st" in ''|complete|abandoned|rolled-back|rolled_back) return 1 ;; esac ;;
  esac
}

# wf_boost_ids <path> <ID> — every id the boost covers while it lasts: the plan
# (and the bug it came from) and the unfinished work it depends on, which it
# cannot start without. Exit 1, printing nothing, once the boosted thing itself
# is finished: that is how a boost ends without anybody ending it.
wf_boost_ids() {
  local path="$1" id="$2" plan="" seen=" " todo cur d row
  [ -d "$path" ] || return 1
  case "$(lv_id_kind "$id")" in
    bug) plan=$(_wf_bug_plan "$path" "$id")
           _wf_id_open "$path" "${plan:-$id}" || return 1 ;;
    *) _wf_id_open "$path" "$id" || return 1 ;;
  esac
  todo="$id $plan"
  while [ -n "${todo// /}" ]; do
    # shellcheck disable=SC2086
    set -- $todo; cur="$1"; shift; todo="$*"
    case "$seen" in *" $cur "*) continue ;; esac
    seen="$seen$cur "
    printf '%s\n' "$cur"
    row=""
    case "$(lv_id_kind "$cur")" in
      bug) plan=$(_wf_bug_plan "$path" "$cur")
             if [ -n "$plan" ]; then row="$plan"; else
               # Not specced yet: what its report links to is what it waits for.
               row=$(sed -n 's/^> \*\*Links:\*\*//p' "$path"/bugs/{open,triaged}/"$cur"-*/bug.md 2>/dev/null | head -1) || true
             fi ;;
      *) row=$(_wf_reg_row "$path" "$cur"); row=${row#*$'\t'} ;;
    esac
    for d in $(printf '%s' "$row" | tr ',;' '  '); do
      [[ "$d" =~ ^[A-Z]+-[0-9]+$ ]] || continue
      if [ "$(lv_id_kind "$d")" = bug ]; then plan=$(_wf_bug_plan "$path" "$d"); [ -z "$plan" ] || d="$plan"; fi
      if _wf_id_open "$path" "$d"; then todo="$todo $d"; fi
    done
  done
  return 0
}

# wf_boosts_live — "<n>TAB<name>TAB<slug>TAB<ID>TAB<boosted ID>" for every id a
# live boost covers; n is 1 for the latest pick, which goes first.
wf_boosts_live() {
  local f n=0 name slug id path ids i
  f=$(wf_boost_file); [ -s "$f" ] || return 0
  while IFS=$'\t' read -r _ name slug id path; do
    [ -n "$path" ] || continue
    ids=$(wf_boost_ids "$path" "$id") || continue
    n=$((n + 1))
    for i in $ids; do printf '%s\t%s\t%s\t%s\t%s\n' "$n" "$name" "$slug" "$i" "$id"; done
  done <<< "$(sort -rn "$f")"
}

# wf_order_max_wait — seconds after which a waiting suite goes to the front
# once, whatever its rank: LV_SUITE_MAX_WAIT, else suite.maxWaitHours, else 4h.
wf_order_max_wait() {
  local h
  [ -n "${LV_SUITE_MAX_WAIT:-}" ] && { printf '%s' "$LV_SUITE_MAX_WAIT"; return 0; }
  h=$(wf_operator_cfg suite.maxWaitHours 4)
  case "$h" in ''|*[!0-9]*|0) h=4 ;; esac
  printf '%s' $((h * 3600))
}

# wf_slot_schedule [pool] — the queue in the order it will be served, one line
# per waiter: <ahead>TAB<start|wait>TAB<entry>TAB<project>TAB<stage>TAB<since
# epoch>TAB<why>. `start` means a slot is there for it now. Read-only.
#
# The order: a live project's deploy, then its release (any project's, when no
# order is set); a run that has waited past wf_order_max_wait; boosted plans,
# latest pick first; then the project order. Within one project, deploy,
# release, the rest, each first come first served.
#
# While work of a higher rank is under way (a worker, a suite, or a waiter),
# everything below it holds at most ONE full-suite slot between it, so the
# other is there when the higher one asks. With a single slot nothing is kept
# back: it would only stand idle.
wf_slot_schedule() {
  local pool="${1:-}" d wd n on=0 now maxw free=0 i f
  d=$(wf_slot_dir "$pool"); wd=$(wf_slot_dir workers); n=$(wf_slot_count "$pool")
  wf_order_on && on=1
  now=$(date +%s); maxw=$(wf_order_max_wait)
  for ((i = 0; i < n; i++)); do [ -d "$d/slot-$i" ] || free=$((free + 1)); done
  {
    if [ "$on" = 1 ]; then
      [ -f "$(wf_order_file)" ] && awk -F'\t' '/^#/ || $1 == "" { next } { r++; print "O\t" r "\t" $1 "\t" $2 }' "$(wf_order_file)"
      wf_boosts_live | awk '{ print "B\t" $0 }'
    fi
    for f in "$wd"/slot-*/info; do
      [ -f "$f" ] && awk -F= -v OFS='\t' '$1=="project"{p=$2} $1=="stage"{s=$2} END{print "W",p,s}' "$f"
    done
    for f in "$d"/slot-*/info; do
      [ -f "$f" ] && awk -F= -v OFS='\t' '$1=="project"{p=$2} $1=="stage"{s=$2} END{print "H",p,s}' "$f"
    done
    for f in "$d"/queue/*; do
      [ -f "$f" ] && awk -F= -v OFS='\t' -v e="${f##*/}" '
        $1=="project"{p=$2} $1=="stage"{s=$2} $1=="live"{l=$2}
        END { split(e, a, "-"); print "Q", e, p, s, (l == "" ? 1 : l), a[1]+0, a[2]+0 }' "$f"
    done
    true   # an unmatched glob above is no failure, under a caller's pipefail
  } | awk -F'\t' -v OFS='\t' -v on="$on" -v now="$now" -v maxw="$maxw" '
    function key(p, s,   id, k, best) {
      best = (p in rank) ? 1000 + rank[p] : 99999
      if (!on) return 0
      while (match(s, /[A-Z]+-[0-9]+/)) {
        id = substr(s, RSTART, RLENGTH); s = substr(s, RSTART + RLENGTH)
        k = p SUBSEP id
        if (k in boost && boost[k] < best) best = boost[k]
      }
      return best
    }
    $1 == "O" { if (!($3 in rank)) rank[$3] = $2; if ($4 != "" && !($4 in rank)) rank[$4] = $2; next }
    $1 == "B" { if (!(($3,$5) in boost)) boost[$3,$5] = $2; if (!(($4,$5) in boost)) boost[$4,$5] = $2; next }
    $1 == "W" || $1 == "H" { k = key($2, $3); if (top == "" || k < top) top = k
                             if ($1 == "H") held[++h] = k; next }
    $1 == "Q" {
      k = key($3, $4); if (top == "" || k < top) top = k
      jump = ($6 < 2 && (!on || $5 == 1)) ? $6 : 5
      old = (on && jump == 5 && now - $7 >= maxw) ? 0 : 1
      q[++m] = sprintf("%d %d %05d %d %010d\t%s\t%s\t%s\t%s\t%s\t%s", jump, old, old ? k : 0, $6, $7, $2, $3, $4, $7, k, (jump < 5 || !old))
    }
    END { print "0\t" top; for (i = 1; i <= h; i++) print "1\t" held[i]
          for (i = 1; i <= m; i++) print "2 " q[i] }' | LC_ALL=C sort | awk -F'\t' -v OFS='\t' -v free="$free" -v n="$n" -v pool="$pool" '
    $1 == "0" { top = $2; next }
    $1 == "1" { if ($2 > top) low++; next }
    {
      islow = ($6 > top); go = "wait"; why = "every slot is taken"
      if (free > 0) {
        if (pool == "" && n >= 2 && islow && !$7 && low >= 1) why = "a slot is kept for higher-ranked work"
        else { go = "start"; why = ""; free--; if (islow) low++ }
      }
      print ahead + 0, go, $2, $3, $4, $5, why
      ahead++
    }'
}
