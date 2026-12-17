#!/usr/bin/env bash
# sweep-issues.sh — collect workflow-harness problems reported by every client.
#
# Clients file process bugs into their own WORKFLOW-ISSUES.md as they hit them
# (scripts/lv-exec.sh lv-issue.sh). This walks deployments.txt, gathers the open
# ones, and prints them grouped by project so they can be fixed HERE — in the
# library — rather than worked around individually in each client.
#
#   ./sweep-issues.sh              open issues, grouped by client
#   ./sweep-issues.sh --all        include already-resolved entries
#   ./sweep-issues.sh --count      one "<client>: <n>" line per project
#   ./sweep-issues.sh --resolve LVI-003 --client app "fixed in v2.6.0"
#   ./sweep-issues.sh --sweepable  open issues a sweep may take (with --count too):
#                                  every open one not waiting on an answer
#   ./sweep-issues.sh --left       open issues waiting on an answer, one TSV line
#                                  each: client, id, class, date, reason
#   ./sweep-issues.sh --note LVI-003 --client app "needs-operator: <question>"
#                                  write "**Sweep:** left <date> — <text>" as the
#                                  entry's last line, and commit it (LVI-051).
#                                  The commit says "held by the operator";
#                                  lv-library-sweep.sh passes --by sweep, and its
#                                  commits say "left by a blind sweep"
#   ./sweep-issues.sh --answer LVI-003 --client app "<the operator's answer>"
#                                  write "**Answer:** Decided by the operator
#                                  <date> — <text>" directly under the entry's
#                                  last Sweep note, and commit it as
#                                  "chore(workflow): LVI-003 answered" (the
#                                  coordinator's LVI-104). Exit 3 no such entry,
#                                  4 not open, 5 not waiting on an answer
#
# WAITING ON AN ANSWER (LVI-051)
#
# A blind sweep that leaves an issue, or an operator holding one by hand,
# writes a `**Sweep:** left` line onto it (--note): its date, a class (needs-operator, needs-attended,
# not-library, unsure, held or blocked; the order is the rack's, see lv-rack.sh DECIDE STATES) and the
# reason, which for needs-operator is the question. An open entry is WAITING
# while that line is the entry's last non-blank line. Anything written under it
# (an operator's answer, a new note, more evidence) makes the entry sweepable
# again, and a later sweep that leaves it writes a fresh note under the answer.
# Position stands in for "newer than the issue's last edit": the file is
# edited by hand, so git blame dates are not reliable, but the order of its
# lines is. An edit ABOVE the note does not count. Answer below it.
#   ./sweep-issues.sh --upstream   open issues and PRs on the public repo
#                                  (gh; LV_UPSTREAM_REPO overrides it). Taking
#                                  one in: docs/upstream-intake.md
#
# Exit 0 if any open issues were found, 1 if every client is clean — so
# `./sweep-issues.sh >/dev/null && echo "work to do"` reads correctly.

set -uo pipefail

# Pre-14.0.0 environment names: each WF_* still seeds its LV_* counterpart
# unless that is set already, so shell profiles and daemons started before the
# rename keep working.
for _wf in $(compgen -e | grep '^WF_' || true); do
  _lv="LV_${_wf#WF_}"; [ -n "${!_lv+x}" ] || export "$_lv=${!_wf}"
done; unset _wf _lv

LIB_ROOT="$(cd "$(dirname "$0")" && pwd)"
# The client list (LVI-013): the project-registry hook — deployments.txt in
# this library by default, the owner's pack when one implements it.
# LV_DEPLOYMENTS names a file to read instead, and wins over any pack: it is
# the test suite's seam, so a test never walks the real clients.
registry() {
  if [ -n "${LV_DEPLOYMENTS:-}" ]; then
    [ -f "$LV_DEPLOYMENTS" ] || return 0
    sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "$LV_DEPLOYMENTS" | grep -v '^#' | grep -v '^$' || true
  else
    CLAUDE_PROJECT_DIR="$LIB_ROOT" LV_LIBRARY="$LIB_ROOT" "$LIB_ROOT/scripts/v2.00/lv-hook.sh" project-registry </dev/null
  fi
}

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BOLD='\033[1m'; DIM='\033[2m'; NC='\033[0m'
[ -t 1 ] || { GREEN=''; YELLOW=''; BOLD=''; DIM=''; NC=''; }

# ── --upstream: what strangers sent (LVI-019) ─────────────────────────────
#
# The clients' WORKFLOW-ISSUES.md files are only this operator's reports. Users
# of the public copy report on GitHub, and nothing listed those, so a public
# issue or PR sat unseen until somebody went looking. It needs no registry,
# so it is answered before the registry is read. Listing only: taking one in
# is a human's read first (docs/upstream-intake.md), never a script's.
if [ "${1:-}" = "--upstream" ]; then
  repo="${LV_UPSTREAM_REPO:-slicedBread-marc/levain}"
  command -v gh >/dev/null 2>&1 || { echo "sweep-issues.sh: --upstream needs the gh CLI" >&2; exit 2; }
  fmt='.[] | "  #\(.number)  \(.title)  — \(.author.login), updated \(.updatedAt[0:10])"'
  issues=$(gh issue list -R "$repo" --state open --limit 100 --json number,title,author,updatedAt --jq "$fmt" 2>&1) \
    || { echo "sweep-issues.sh: gh could not list $repo's issues: $issues" >&2; exit 2; }
  prs=$(gh pr list -R "$repo" --state open --limit 100 --json number,title,author,updatedAt --jq "$fmt" 2>&1) \
    || { echo "sweep-issues.sh: gh could not list $repo's pull requests: $prs" >&2; exit 2; }
  n=0
  if [ -n "$issues" ]; then
    printf "${BOLD}══ %s — issues${NC}\n%s\n\n" "$repo" "$issues"; n=$((n + $(printf '%s\n' "$issues" | wc -l)))
  fi
  if [ -n "$prs" ]; then
    printf "${BOLD}══ %s — pull requests${NC}\n%s\n\n" "$repo" "$prs"; n=$((n + $(printf '%s\n' "$prs" | wc -l)))
  fi
  if [ "$n" -eq 0 ]; then
    printf "${GREEN}Nothing open on %s.${NC}\n" "$repo"; exit 1
  fi
  printf "${YELLOW}%d open on %s.${NC} Read each before anything else, then take it in by\n" "$n" "$repo"
  echo "  docs/upstream-intake.md — never apply one unread."
  exit 0
fi

CLIENT_LIST=$(registry) || { echo "sweep-issues.sh: the project-registry hook failed" >&2; exit 1; }
[ -n "$CLIENT_LIST" ] || { echo "sweep-issues.sh: no projects in the registry (deployments.txt)" >&2; exit 1; }

mode="list"
show_all=false
resolve_id=""
resolve_client=""
resolve_note="resolved"
sweepable=false
note_by=operator

while [ $# -gt 0 ]; do
  case "$1" in
    --all)     show_all=true; shift ;;
    --count)   mode="count"; shift ;;
    --resolve) mode="resolve"; resolve_id="${2:?--resolve requires LVI-NNN}"; shift 2 ;;
    --note)    mode="note"; resolve_id="${2:?--note requires LVI-NNN}"; resolve_note=""; shift 2 ;;
    --answer)  mode="answer"; resolve_id="${2:?--answer requires LVI-NNN}"; resolve_note=""; shift 2 ;;
    --by)      note_by="${2:?--by requires sweep or operator}"; shift 2 ;;
    --sweepable) sweepable=true; shift ;;
    --left)    mode="left"; shift ;;
    --client)  resolve_client="${2:?--client requires a name}"; shift 2 ;;
    -h|--help) sed -n '2,47p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *)         resolve_note="$1"; shift ;;
  esac
done
if [ "$mode" = note ]; then
  [ -n "$resolve_client" ] || { echo "sweep-issues.sh: --note needs --client <name>" >&2; exit 2; }
  [ -n "$resolve_note" ] || { echo "sweep-issues.sh: --note needs the note's text" >&2; exit 2; }
  # Who left it goes in the commit subject. Every note used to commit as "left
  # by a blind sweep", so an operator's own hold read as a sweep having looked
  # at an issue none ever touched (the coordinator's LVI-091).
  case "$note_by" in
    sweep)    note_subject="left by a blind sweep" ;;
    operator) note_subject="held by the operator" ;;
    *) echo "sweep-issues.sh: --by takes sweep or operator, not '$note_by'" >&2; exit 2 ;;
  esac
fi

if [ "$mode" = answer ]; then
  [ -n "$resolve_client" ] || { echo "sweep-issues.sh: --answer needs --client <name>" >&2; exit 2; }
  [ -n "$resolve_note" ] || { echo "sweep-issues.sh: --answer needs the answer's text" >&2; exit 2; }
fi

# open_entries <WORKFLOW-ISSUES.md> — the entries whose status is open, whole.
#
# An entry's status is its OWN `**Status:**` line: the first one that starts a
# line inside that entry. Not any occurrence anywhere in it.
#
# Reporters paste evidence into the Actual block, and the most natural evidence
# for a workflow issue is a diff of WORKFLOW-ISSUES.md itself. client-a's
# WFI-065 carries one, so its body holds `+**Status:** open` three times — and
# the listing, which matched anywhere in the entry, printed that RESOLVED issue
# under a client with nothing open. The count never agreed, because it anchored
# to the line start, so one run printed an issue and then said "no open
# workflow issues" directly underneath it.
#
# Both callers now read this, so there is one rule and nothing left to disagree.
open_entries() {
  # <file> [open|sweepable|left] — open (the default) prints every open entry
  # whole; sweepable leaves out the ones WAITING on an answer (see the header);
  # left prints only those, as "id<TAB>class<TAB>date<TAB>reason".
  #
  # The file is read twice: the first pass records every entry's status, so a
  # `blocked: LVI-087, LVI-089 — why` note can be lifted by the entries it
  # names. Once every id it names is resolved in the same file, the entry is
  # no longer waiting: it is sweepable again with nobody answering it, because
  # nobody had anything to decide (the coordinator's LVI-094: an ordering hold
  # must not ask the operator to release it). An id the file does not hold
  # keeps the block.
  #
  # An entry whose own Status is `held` (set by hand before the held class
  # existed, the coordinator did so by hand) is listed by `left` as class held, so the operator
  # sees it on the decide screen instead of it vanishing; it is never open, so
  # never sweepable.
  awk -v RS='\n## ' -v want="${2:-open}" '
    function status_of(n, line,   i) {
      for (i = 1; i <= n; i++)
        if (line[i] ~ /^\*\*Status:\*\*/) return line[i]
      return ""
    }
    FNR == NR {
      if (NR == 1) next
      n = split($0, line, "\n")
      id = line[1]; sub(/ .*/, "", id)
      st = status_of(n, line); sub(/^\*\*Status:\*\* */, "", st); sub(/[ \t\r].*/, "", st)
      status[id] = st
      next
    }
    FNR > 1 {
      n = split($0, line, "\n")
      st = status_of(n, line)
      id = line[1]; sub(/ .*/, "", id)
      held = (st ~ /^\*\*Status:\*\* *held/)
      if (st !~ /^\*\*Status:\*\* *open/ && !held) next
      last = ""
      for (i = n; i >= 1; i--)
        if (line[i] ~ /[^ \t\r]/) { last = line[i]; break }
      if (held) {
        if (want != "left") next
        s = last
        if (s ~ /^\*\*Sweep:\*\* left /) {
          sub(/^\*\*Sweep:\*\* left */, "", s); date = s; sub(/ .*/, "", date)
          sub(/^[^ ]* */, "", s); sub(/^— */, "", s); sub(/^[a-z-]+: */, "", s)
        } else {
          date = ""; s = st; sub(/^\*\*Status:\*\* *held[ :—-]*/, "", s)
          if (s == "") s = "Status set to held by hand"
        }
        sub(/\r$/, "", s)
        printf "%s\t%s\t%s\t%s\n", id, "held", date, s
        next
      }
      waiting = (last ~ /^\*\*Sweep:\*\* left /)
      cls = "unsure"; rest = ""; date = ""
      if (waiting) {
        s = last; sub(/^\*\*Sweep:\*\* left */, "", s); sub(/\r$/, "", s)
        date = s; sub(/ .*/, "", date)
        rest = s; sub(/^[^ ]* */, "", rest); sub(/^— */, "", rest)
        if (rest ~ /^(needs-operator|needs-attended|not-library|unsure|held|blocked):/) {
          cls = rest; sub(/:.*/, "", cls); sub(/^[^:]*: */, "", rest)
        }
        if (cls == "blocked") {
          ids = rest; sub(/ — .*/, "", ids)
          lifted = 0; open_dep = 0
          while (match(ids, /[A-Z]+-[0-9]+/)) {
            dep = substr(ids, RSTART, RLENGTH); ids = substr(ids, RSTART + RLENGTH)
            lifted = 1
            if (!(dep in status) || status[dep] == "open" || status[dep] == "held") open_dep = 1
          }
          if (lifted && !open_dep) waiting = 0
        }
      }
      if (want == "open" || (want == "sweepable" && !waiting)) { print "## " $0; next }
      if (want == "left" && waiting)
        printf "%s\t%s\t%s\t%s\n", id, cls, date, rest
    }
  ' "$1" "$1"
}

# add_note <file> <num> <line> — <line> as the last line of the entry headed
# "## <PREFIX>-<num> ", after its body, before the next heading. Exit 3 when no
# such entry, 4 when it is not open; the file is untouched either way.
add_note() {
  local tmp rc
  tmp=$(mktemp "$1.XXXXXX") || return 1
  NOTE="$3" awk -v num="$2" '
    function flush(   i, st) {
      for (i = 1; i <= nb; i++) if (buf[i] ~ /^\*\*Status:\*\*/) { st = buf[i]; break }
      if (st !~ /^\*\*Status:\*\* *open/) { for (i = 1; i <= nb; i++) print buf[i]; rc = 4; return }
      while (nb > 0 && buf[nb] ~ /^[ \t\r]*$/) nb--
      for (i = 1; i <= nb; i++) print buf[i]
      print ""; print ENVIRON["NOTE"]
      rc = 0
    }
    BEGIN { rc = 3 }
    intarget && /^## / { flush(); print ""; intarget = 0; done = 1 }
    !done && !intarget && $0 ~ ("^## [A-Z]+-" num " ") { intarget = 1; nb = 0 }
    intarget { buf[++nb] = $0; next }
    { print }
    END { if (intarget) flush(); exit rc }
  ' "$1" > "$tmp"; rc=$?
  if [ "$rc" -eq 0 ]; then mv -f "$tmp" "$1"; else rm -f "$tmp"; fi
  return "$rc"
}

# entry_waiting <file> <num> — exit 0 when the entry headed "## <PREFIX>-<num> "
# is open and WAITING (its last non-blank line is a `**Sweep:** left` note),
# 3 when there is no such entry, 4 when it is not open, 5 when it is open but
# not waiting. An answer is only ever written under a question (LVI-104).
entry_waiting() {
  awk -v num="$2" '
    function judge(   i, st, last) {
      for (i = 1; i <= nb; i++) if (buf[i] ~ /^\*\*Status:\*\*/) { st = buf[i]; break }
      if (st !~ /^\*\*Status:\*\* *open/) return 4
      for (i = nb; i >= 1; i--) if (buf[i] ~ /[^ \t\r]/) { last = buf[i]; break }
      return (last ~ /^\*\*Sweep:\*\* left /) ? 0 : 5
    }
    BEGIN { rc = 3 }
    intarget && /^## / { rc = judge(); intarget = 0; done = 1 }
    !done && !intarget && $0 ~ ("^## [A-Z]+-" num " ") { intarget = 1; nb = 0; next }
    intarget { buf[++nb] = $0 }
    END { if (intarget) rc = judge(); exit rc }
  ' "$1"
}

# answer_text <text> — the operator's words, prefixed "Decided by the operator
# <date> — " unless they already start that way, flattened to one line.
answer_text() {
  local t; t=$(printf '%s' "$1" | tr '\n' ' ')
  case "$t" in
    "Decided by the operator"*) printf '%s' "$t" ;;
    *) printf 'Decided by the operator %s — %s' "$(date +%Y-%m-%d)" "$t" ;;
  esac
}

total=0
clients=0
answered=0
answer_rc=3
noted=0
resolved=0

while IFS= read -r client; do
  [ -n "$client" ] || continue
  case "$client" in \#*) continue ;; esac
  [ -d "$client" ] || { echo -e "${YELLOW}  skip: $client (not found)${NC}" >&2; continue; }

  name=$(basename "$client")
  issues="$client/WORKFLOW-ISSUES.md"
  clients=$((clients + 1))

  open_body=""
  if [ -f "$issues" ]; then
    if $sweepable; then open_body=$(open_entries "$issues" sweepable)
    else open_body=$(open_entries "$issues"); fi
  fi
  # Count what would be PRINTED. These used to be two rules — a grep here and
  # an awk below — and they disagreed the moment an entry's body contained the
  # word they both looked for (see open_entries).
  n=$(printf '%s' "$open_body" | grep -c '^## ' || true)
  n=${n:-0}

  case "$mode" in
    count)
      printf '%s: %s\n' "$name" "$n"
      ;;

    resolve)
      if [ -n "$resolve_client" ] && [ "$resolve_client" != "$name" ]; then continue; fi
      [ -f "$issues" ] || continue
      grep -qE "^## [A-Z]{1,5}-${resolve_id#*-} " "$issues" 2>/dev/null || continue
      # Resolve through the client's own script so the format stays owned by
      # one place, and the client's version of it is the one that runs.
      #
      # Report what it actually said, not what we asked for: an entry resolved
      # earlier is left alone, and a caller sweeping a batch needs to see which
      # of its IDs were already on the record rather than a uniform "resolved".
      out=$( cd "$client" && ./scripts/lv-exec.sh lv-issue.sh --resolve "$resolve_id" "$resolve_note" 2>&1 )
      case "$out" in
        # Already resolved is the end state the caller asked for, so it counts.
        *"not overwriting"*) echo -e "${YELLOW}  $name: $out${NC}"; resolved=$((resolved + 1)); continue ;;
      esac

      # Commit it, here, now. lv-issue.sh commits its own writes as of the
      # coordinator's LVI-060; a client still on an older copy does not, and a
      # resolve has no session of its own to commit it: this loop is
      # the only thing that ran, it leaves a tracked file dirty in a repo it
      # does not otherwise touch, and then walks away.
      #
      # That is not a cosmetic gap. A resolve written on 2026-08-16 was still
      # sitting unstaged in client-a when that project's own workers merged
      # develop -> release -> main; the merge swept the working tree and nine
      # resolutions vanished with no error anywhere. The library reported them
      # resolved, the client reported them open, and the next sweep re-fixed
      # bugs that were already fixed. Exactly the loss WFI-164 describes, one
      # level up.
      #
      # An explicit pathspec and no branch handling on purpose: a sweep must
      # never move a client's checkout (WFI-157). If WORKFLOW-ISSUES.md is the
      # only path named, whatever branch the client is standing on is where the
      # record lands, which is correct on every branch.
      #
      # Subject, then the note as the BODY. A resolution note is a paragraph —
      # the whole point is that it explains the fix — and putting it after -m
      # as one string makes it all one subject line, which `git log --oneline`
      # then renders as a wall.
      # A client on 16.12.0+ committed it already (lv-issue.sh, LVI-060).
      if ( cd "$client" && git diff --quiet HEAD -- WORKFLOW-ISSUES.md 2>/dev/null ); then
        echo -e "${GREEN}  $name: $resolve_id resolved and committed${NC}"
        resolved=$((resolved + 1))
        continue
      fi
      crc=0
      cout=$( cd "$client" \
        && git add WORKFLOW-ISSUES.md \
        && git commit -q -m "chore(workflow): $resolve_id resolved upstream" \
             -m "$resolve_note" -- WORKFLOW-ISSUES.md 2>&1 ) || crc=$?
      if [ "$crc" -eq 0 ]; then
        echo -e "${GREEN}  $name: $resolve_id resolved and committed${NC}"
        resolved=$((resolved + 1))
      else
        echo -e "${YELLOW}  $name: $resolve_id resolved but NOT committed — it will be lost${NC}"
        printf '%s\n' "$cout" | sed 's/^/      /'
      fi
      ;;

    left)
      [ -f "$issues" ] && open_entries "$issues" left | sed "s/^/$name	/"
      ;;

    note)
      [ "$resolve_client" = "$name" ] || continue
      [ -f "$issues" ] || continue
      text=$(printf '%s' "$resolve_note" | tr '\n' ' ')
      nrc=0
      add_note "$issues" "${resolve_id#*-}" "**Sweep:** left $(date -u +%Y-%m-%dT%H:%M:%SZ) — $text" || nrc=$?
      case "$nrc" in
        0) ;;
        3) echo -e "${YELLOW}  $name: no entry $resolve_id${NC}"; continue ;;
        4) echo -e "${YELLOW}  $name: $resolve_id is not open, not noting it${NC}"; continue ;;
        *) echo -e "${YELLOW}  $name: could not write the note${NC}"; continue ;;
      esac
      # Committed for the reason --resolve commits (below): a note left
      # unstaged in a client is swept away by that client's next merge.
      crc=0
      cout=$( cd "$client" \
        && git add WORKFLOW-ISSUES.md \
        && git commit -q -m "chore(workflow): $resolve_id $note_subject" \
             -m "$text" -- WORKFLOW-ISSUES.md 2>&1 ) || crc=$?
      noted=$((noted + 1))
      if [ "$crc" -eq 0 ]; then
        echo -e "${GREEN}  $name: $resolve_id noted and committed${NC}"
      else
        echo -e "${YELLOW}  $name: $resolve_id noted but NOT committed${NC}"
        printf '%s\n' "$cout" | sed 's/^/      /'
      fi
      ;;

    answer)
      [ "$resolve_client" = "$name" ] || continue
      [ -f "$issues" ] || continue
      arc=0; entry_waiting "$issues" "${resolve_id#*-}" || arc=$?
      case "$arc" in
        0) ;;
        3) echo -e "${YELLOW}  $name: no entry $resolve_id${NC}"; answer_rc=3; continue ;;
        4) echo -e "${YELLOW}  $name: $resolve_id is not open, not answering it${NC}"; answer_rc=4; continue ;;
        *) echo -e "${YELLOW}  $name: $resolve_id is not waiting on an answer (its last line is not a Sweep left note)${NC}"; answer_rc=5; continue ;;
      esac
      text=$(answer_text "$resolve_note")
      nrc=0
      add_note "$issues" "${resolve_id#*-}" "**Answer:** $text" || nrc=$?
      [ "$nrc" -eq 0 ] || { echo -e "${YELLOW}  $name: could not write the answer${NC}"; answer_rc=1; continue; }
      # Committed for the reason --note is: an unstaged edit is swept away by
      # the client's next merge.
      crc=0
      cout=$( cd "$client" \
        && git add WORKFLOW-ISSUES.md \
        && git commit -q -m "chore(workflow): $resolve_id answered" \
             -m "$text" -- WORKFLOW-ISSUES.md 2>&1 ) || crc=$?
      if [ "$crc" -eq 0 ]; then
        echo -e "${GREEN}  $name: $resolve_id answered and committed${NC}"
        answered=$((answered + 1)); answer_rc=0
      else
        echo -e "${YELLOW}  $name: $resolve_id answered but NOT committed${NC}"
        printf '%s\n' "$cout" | sed 's/^/      /'
        answer_rc=1
      fi
      ;;

    list)
      # An entry's status is its OWN `**Status:**` line — the first one that
      # starts a line inside the record — not any occurrence anywhere in it.
      #
      # Reporters paste evidence into the Actual block, and the most natural
      # evidence for a workflow issue is a diff of WORKFLOW-ISSUES.md itself.
      # client-a's WFI-065 carries one, so its body contains `+**Status:**
      # open` three times; an unanchored match read the entry as open and the
      # sweep printed a RESOLVED issue under a client that had none. The count
      # above never agreed — it anchors — so the same run said "no open
      # workflow issues" directly below the issue it had just printed.
      if $show_all; then
        body=$([ -f "$issues" ] && awk -v RS='\n## ' 'NR > 1 { print "## " $0 }' "$issues" || true)
      else
        body="$open_body"
      fi
      if [ -n "$body" ]; then
        echo -e "\n${BOLD}══ $name ${NC}${DIM}($client)${NC}"
        printf '%s\n' "$body"
      fi
      ;;
  esac

  total=$((total + n))
done <<< "$CLIENT_LIST"

if [ "$mode" = "list" ]; then
  echo
  if [ "$total" -gt 0 ]; then
    echo -e "${YELLOW}${total} open workflow issue(s) across ${clients} client(s).${NC}"
    echo "Fix them in this library, then:"
    echo "  ./deploy-all.sh"
    echo "  ./sweep-issues.sh --resolve LVI-NNN --client <name> \"fixed in vX.Y.Z\""
    $sweepable && echo "Issues waiting on an answer to a sweep's note are left out; --left lists them."
  else
    echo -e "${GREEN}No open workflow issues across ${clients} client(s).${NC}"
  fi
fi

[ "$mode" = note ] && { [ "$noted" -gt 0 ]; exit; }
# --answer: 0 answered and committed; 3 no such entry (or no such client), 4 not
# open, 5 not waiting, 1 written but not committed.
[ "$mode" = answer ] && exit "$answer_rc"
# --resolve: 0 when the entry ends resolved and committed (or already was), 1 when
# no client holds it or the write was not committed. lv-library-sweep.sh's
# resolve-pending keeps an entry on 1; falling through to the open count below
# made that every entry, every time, and pending grew to 42 (2026-12-09).
[ "$mode" = resolve ] && { [ "$resolved" -gt 0 ]; exit; }
[ "$total" -gt 0 ]
