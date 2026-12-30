#!/usr/bin/env bash
# lv-order.sh [--show]
# lv-order.sh --top <project>
# lv-order.sh --reset
# lv-order.sh --boost <project> <PLN-n|BUG-n>
# lv-order.sh --unboost <project> <PLN-n|BUG-n>
# lv-order.sh --off
# lv-order.sh --queue
# lv-order.sh --fields
#
# The machine-wide project order (the coordinator's LVI-117): which project's
# full test suites go first, on a machine where every project shares the suite
# slots. Specs and coding are not ordered; each project's own limits still
# bound those. The rack's `o` is the same thing as a screen.
#
#   --show        the order, the boosts, the queue and what is held. The default.
#   --top         that project becomes number 1; every project that was above
#                 it moves down one, and the rest keep their order.
#   --reset       back to the owner's own ranking (the project-ranking hook),
#                 else the project registry's order. Boosts stay.
#   --boost       one plan or bug goes ahead of every project, with the
#                 unfinished work it depends on, until it is complete or
#                 abandoned. Then the project order applies again by itself.
#                 The latest boost goes first.
#   --unboost     end a boost early.
#   --off         no order and no boosts: deploy, release, then first come.
#   --queue       the waiting suites, in the order they will be served.
#   --fields      all of it, tab-separated, for the rack.
#
# While no person has picked, the order follows the owner's ranking and is
# re-seeded when that changes. After a pick it is the person's until --reset.
#
# An unattended worker is refused every change (exit 3): a person sets the
# order. Exit: 0 done, 1 no such project or item, 2 usage, 3 refused.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lv-orch-lib.sh
source "$HERE/lv-orch-lib.sh"

usage() { sed -n '2,37p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit "${1:-2}"; }
die() { echo "lv-order: $1" >&2; exit "${2:-1}"; }

ORDER=$(wf_order_file); BOOSTS=$(wf_boost_file)
TAB=$'\t'

hook() { "$HERE/lv-hook.sh" "$@" </dev/null 2>/dev/null; }

# registry — "<name>TAB<slug>TAB<path>" for every project that runs a pipeline.
# The slug is what a worker or a suite writes in its slot.
registry() {
  local p cfg slug
  while IFS= read -r p || [ -n "$p" ]; do
    case "$p" in ''|\#*) continue ;; esac
    [ -d "$p" ] || continue
    cfg="$p/levain.yml"; [ -f "$cfg" ] || cfg="$p/claude-workflow.yml"
    grep -qsE '^role:[[:space:]]*"?coordinator"?[[:space:]]*$' "$cfg" && continue
    slug=$(_wf_cfg_scalar "$cfg" project_slug 2>/dev/null) || slug=""
    printf '%s\t%s\t%s\n' "$(basename "$p")" "${slug:-$(basename "$p")}" "$p"
  done <<< "${LV_ORDER_REGISTRY:-$(hook project-registry || true)}"
}
REG=""
reg() { [ -n "$REG" ] || REG=$(registry); printf '%s\n' "$REG"; }

# find_project <name> — its registry line.
# It reads to the end: a reader that leaves early fails the writer under pipefail.
find_project() { reg | awk -F'\t' -v w="$1" '($1 == w || $2 == w) && !n++'; }

source_of() { [ -f "$ORDER" ] || return 0; awk 'sub(/^# source=/, "") && !n++' "$ORDER"; }
names() { [ -f "$ORDER" ] || return 0; awk -F'\t' '/^#/ || $1 == "" { next } { print $1 }' "$ORDER"; }

# write_order <source> — names on stdin; written whole, through a rename.
write_order() {
  local tmp n line
  mkdir -p "$(dirname "$ORDER")"
  tmp=$(mktemp "$ORDER.XXXXXX")
  { printf '# The machine-wide project order. Written by lv-order.sh; change it there or on the rack (o).\n'
    printf '# source=%s\n' "$1"
    while IFS= read -r n; do
      [ -n "$n" ] || continue
      line=$(find_project "$n"); [ -n "$line" ] || continue
      printf '%s\n' "$line" | cut -f1,2
    done; } > "$tmp"
  mv "$tmp" "$ORDER"
}

# ranking — the owner's order, whole: ranked, then unmentioned projects in
# registry order, then the ones marked last. Exit 1 when the owner has none;
# the registry's order is still printed.
ranking() {
  local out rc=0
  out=$(hook project-ranking) || rc=1
  { printf '%s\n' "$out"; echo "="; reg | cut -f1; } | awk -F'\t' '
    /^=$/ { reg = 1; next }
    $1 == "" { next }
    !reg && $1 == "last" { if (!($2 in last)) { last[$2] = 1; tail[++t] = $2 }; next }
    !reg { if (!($1 in want)) { want[$1] = 1; head[++h] = $1 }; next }
    { known[$1] = 1; if (!($1 in want) && !($1 in last)) mid[++m] = $1 }
    END { for (i = 1; i <= h; i++) if ((head[i] in known) && !(head[i] in last)) print head[i]
          for (i = 1; i <= m; i++) print mid[i]
          for (i = 1; i <= t; i++) if (tail[i] in known) print tail[i] }'
  return "$rc"
}

# sync — follow the owner's ranking while no person has picked. With no
# ranking and no order, there is none: nothing is written.
sync() {
  local want
  [ "$(source_of)" = operator ] && return 0
  [ "${LV_UNATTENDED:-}" = 1 ] && return 0
  want=$(ranking) || return 0
  [ -n "$want" ] || return 0
  [ "$want" = "$(names)" ] || printf '%s\n' "$want" | write_order vision
}

# prune — drop the boosts whose work is finished.
prune() {
  local tmp at name slug id path
  [ -s "$BOOSTS" ] || return 0
  [ "${LV_UNATTENDED:-}" = 1 ] && return 0
  tmp=$(mktemp "$BOOSTS.XXXXXX")
  while IFS=$'\t' read -r at name slug id path; do
    [ -n "$path" ] || continue
    # A project that is not there right now is no proof its work is done.
    if [ ! -d "$path" ] || wf_boost_ids "$path" "$id" >/dev/null; then
      printf '%s\t%s\t%s\t%s\t%s\n' "$at" "$name" "$slug" "$id" "$path" >> "$tmp"
    fi
  done < "$BOOSTS"
  if cmp -s "$tmp" "$BOOSTS"; then rm -f "$tmp"; else mv "$tmp" "$BOOSTS"; fi
}

person_only() {
  [ "${LV_UNATTENDED:-}" != 1 ] || die "a person sets the order; an unattended worker may not" 3
}

# drift — 0 when a person's order differs from the owner's ranking.
drift() {
  local want
  [ "$(source_of)" = operator ] || return 1
  want=$(ranking) || return 1
  [ "$want" != "$(names)" ]
}

ago() { local s=$(( $(date +%s) - $1 )); if [ "$s" -ge 5400 ]; then printf '%sh' $(( (s + 1800) / 3600 )); else printf '%sm' $((s / 60)); fi; }

queue() {
  local ahead project stage since why any=false
  while IFS=$'\t' read -r ahead _ _ project stage since why; do
    [ -n "$ahead" ] || continue
    any=true
    printf '  %-16s %-22s queued · %s ahead · %s%s\n' "$project" "$stage" "$ahead" "$(ago "$since")" "${why:+ · $why}"
  done <<< "$(wf_slot_schedule)"
  $any || echo "  no suite is waiting"
}

# holds — "<name>TAB<ID>TAB<author>TAB<why>" for every unfinished plan somebody
# is holding (lv-direct.sh). A hold needs a release; a queued run does not.
holds() {
  local name slug path f id
  while IFS=$'\t' read -r name slug path; do
    [ -n "$path" ] || continue
    for f in $(grep -lE '^## D-[0-9]+ — hold' "$path"/plans/*/directives.md 2>/dev/null || true); do
      id=$(basename "$(dirname "$f")" | grep -oE '^[A-Z]+-[0-9]+' || true)
      [ -n "$id" ] && _wf_id_open "$path" "$id" || continue
      # The library answers "which project" once per process; this is another one.
      (cd "$path" && _WF_DEVELOP_ROOT="$path" && wf_directives_live "$id") | awk -F'\037' -v OFS='\t' -v n="$name" -v i="$id" '
        $2 == "hold" { gsub(/\t/, " ", $7); a = $4; w = $7 } END { if (a != "" || w != "") print n, i, a, w }'
    done
  done <<< "$(reg)"
}

mode=show
case "${1:---show}" in
  --show|--queue|--fields|--reset|--off) mode="${1:---show}"; mode="${mode#--}"; [ $# -le 1 ] || usage ;;
  --top) mode=top; [ $# -eq 2 ] || usage ;;
  --boost|--unboost) mode="${1#--}"; [ $# -eq 3 ] || usage ;;
  -h|--help) usage 0 ;;
  *) usage ;;
esac

case "$mode" in
  show)
    sync; prune
    if [ -s "$ORDER" ]; then
      printf 'PROJECT ORDER (%s)\n' "$(if [ "$(source_of)" = operator ]; then echo "picked by a person"; else echo "from the owner's ranking"; fi)"
      names | awk '{ printf "  %2d  %s\n", NR, $0 }'
      drift && echo "  differs from the owner's ranking; --reset goes back to it"
    else echo "PROJECT ORDER: none — deploy, release, then first come, first served"; fi
    if [ -s "$BOOSTS" ]; then
      echo "BOOSTED (ahead of every project until complete)"
      sort -rn "$BOOSTS" | awk -F'\t' '{ printf "  %s %s\n", $2, $4 }'
    fi
    echo "TEST QUEUE"; queue
    held=$(holds)
    [ -z "$held" ] || { echo "HELD (until released: lv-direct.sh)"; awk -F'\t' '{ printf "  %-16s %-10s by %s — %s\n", $1, $2, $3, substr($4, 1, 90) }' <<< "$held"; } ;;
  queue) queue ;;
  fields)
    sync; prune
    printf 'source\t%s\t%s\n' "$(source_of)" "$(drift && echo differs || echo same)"
    names | awk -v OFS='\t' '{ print "rank", NR, $0 }'
    [ -s "$BOOSTS" ] && sort -rn "$BOOSTS" | awk -F'\t' -v OFS='\t' '{ print "boost", $2, $4 }'
    # The rack knows projects by name; a slot knows the slug.
    { reg | awk -F'\t' '{ print "M\t" $2 "\t" $1 }'; wf_slot_schedule | awk '{ print "Q\t" $0 }'; } | awk -F'\t' -v OFS='\t' '
      $1 == "M" { n[$2] = $3; next }
      { print "queue", ($5 in n ? n[$5] : $5), $2, $3, $6, $7, $8 }'
    holds | awk '{ print "held\t" $0 }' ;;
  top)
    person_only; sync
    line=$(find_project "$2"); [ -n "$line" ] || die "'$2' is not in the project registry"
    name=${line%%"$TAB"*}
    cur=$(names); [ -n "$cur" ] || cur=$(ranking || true)
    printf '%s\n%s\n' "$name" "$(grep -vxF -- "$name" <<< "$cur" || true)" | write_order operator
    echo "lv-order: $name is number 1" ;;
  reset)
    person_only
    src=vision; want=$(ranking) || src=operator
    printf '%s\n' "$want" | write_order "$src"
    echo "lv-order: back to $([ "$src" = vision ] && echo "the owner's ranking" || echo "the project registry's order")" ;;
  off)
    person_only
    rm -f "$ORDER" "$BOOSTS"
    # A ranking would seed it again at the next look; say so in the file.
    if hook project-ranking >/dev/null; then : | write_order operator; fi
    echo "lv-order: no order, no boosts" ;;
  boost|unboost)
    person_only
    [[ "$3" =~ ^[A-Z]+-[0-9]+$ ]] || usage
    line=$(find_project "$2"); [ -n "$line" ] || die "'$2' is not in the project registry"
    IFS=$'\t' read -r name slug path <<< "$line"
    if [ "$mode" = boost ]; then
      ids=$(wf_boost_ids "$path" "$3") || die "$3 in $name is finished, or does not exist"
    fi
    mkdir -p "$(dirname "$BOOSTS")"; touch "$BOOSTS"
    tmp=$(mktemp "$BOOSTS.XXXXXX")
    awk -F'\t' -v n="$name" -v i="$3" '!($2 == n && $4 == i)' "$BOOSTS" > "$tmp"
    if [ "$mode" = boost ]; then
      # Later than every boost there, so two in one second still have an order.
      at=$(awk -F'\t' -v t="$(date +%s)" '$1 >= t { t = $1 + 1 } END { print t }' "$tmp")
      printf '%s\t%s\t%s\t%s\t%s\n' "$at" "$name" "$slug" "$3" "$path" >> "$tmp"
      mv "$tmp" "$BOOSTS"
      echo "lv-order: $name $3 goes ahead of every project until it is complete$(printf '%s\n' "$ids" | grep -vx "$3" | paste -sd ' ' - | sed 's/^\(..*\)$/ (with \1)/')"
    else
      cmp -s "$tmp" "$BOOSTS" && { rm -f "$tmp"; die "$name $3 is not boosted"; }
      mv "$tmp" "$BOOSTS"; echo "lv-order: $name $3 is no longer boosted"
    fi ;;
esac
