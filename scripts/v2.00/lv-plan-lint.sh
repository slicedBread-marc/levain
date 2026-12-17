#!/usr/bin/env bash
# lv-plan-lint.sh <PLN-NNN>
#
# Checks a plan's `## Security` section (a client's LVI-077). A plan that
# touches auth, input or user data states what it protects and how it will be
# attacked, and every abuse case becomes an automated test. Before this the
# template had no security section and the spec review checked "auth on
# endpoints, input sanitization, no hardcoded secrets" in one prose line.
#
# REQUIRED when lv-lane.sh's security detection fires on the plan text
# (`lv-lane.sh security-detect`: auth or route policy, secrets, a new endpoint
# or form, user input stored or echoed, persistent user data). Then:
#   - `## Security` exists, with every sub-head filled:
#       ### Assets · ### Entry points · ### Trust boundaries · ### Abuse cases
#       · ### Security events logged
#     and no `Not applicable:` in place of it;
#   - each Entry points bullet says who may call it ("who may call");
#   - each Abuse cases bullet has an id (AC1, AC2, …) and names the attacker,
#     the action and the expected refusal;
#   - each abuse case id appears in a `## Tests` row tagged `[security]` whose
#     Type is not Manual, or else in a `#### Manual` criterion marked
#     `(external)` — the only manual form allowed.
# NOT REQUIRED (detection does not fire): the section may be absent or read
# `Not applicable: <reason>`. Nothing is checked.
#
# Not retroactive: a plan whose registry WF column is older than the version
# that shipped this rule is exempt. One drafted or amended since carries the
# new version there, and is checked.
#
# SUCCESS SIGNAL (a client's LVI-081). A plan spec'd from a brief (a
# `> **Brief:**` header naming one) should carry `## Success Signal` with at
# least one `- … — check: auto … | eyes` line. Missing → one `LINT-WARN:` line;
# never a failure, and never on a plan older than SIGNAL_SINCE.
#
# Output: one `LINT: <problem>` line per problem, then
#   PLAN_LINT_SECURITY=required | not-required | exempt (WF <v>)
#   PLAN_LINT=pass | fail
# Exit 0 pass · 1 fail · 2 usage or no such plan.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lv-orch-lib.sh
source "$SELF_DIR/lv-orch-lib.sh"

SINCE="16.83.0"
SIGNAL_SINCE="16.87.0"

id="${1:-}"
case "$id" in -h|--help) wf_usage; exit 0 ;; esac
id=$(printf '%s' "$id" | grep -oE "^($LV_PLN_RE)-[0-9]+" || true)
[ -n "$id" ] || { echo "Usage: $0 <$LV_PLN-NNN>" >&2; exit 2; }
root="$(wf_develop_root)"
slug=$(wf_registry_field "$id" slug)
plan_md="$root/plans/$id-$slug/plan.md"
[ -n "$slug" ] && [ -f "$plan_md" ] || { echo "lv-plan-lint: no plan.md for $id" >&2; exit 2; }

wfv=$(wf_registry_field "$id" wf)

# Success Signal: warned, never failed (LVI-081). Printed before any exit below.
older_than() {   # older_than <version> — the plan's WF predates it
  printf '%s' "$wfv" | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' >/dev/null \
    && [ "$(printf '%s\n%s\n' "$wfv" "$1" | sort -V | head -1)" != "$1" ]
}
if ! older_than "$SIGNAL_SINCE" \
   && grep -qE '^> \*\*Brief:\*\*[[:space:]]*[^[:space:]_]' "$plan_md" \
   && ! grep -qiE '^> \*\*Brief:\*\*[[:space:]]*(—|-|none|n/a)[[:space:]]*$' "$plan_md"; then
  if ! wf_section_body "$plan_md" "Success Signal" | grep -E '^[[:space:]]*-[[:space:]].*check:[[:space:]]*(auto|eyes)' >/dev/null; then
    echo "LINT-WARN: plan comes from a brief and has no ## Success Signal line (- <outcome> — check: auto … | eyes — after: Nd)"
  fi
fi
if printf '%s' "$wfv" | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' >/dev/null \
   && [ "$(printf '%s\n%s\n' "$wfv" "$SINCE" | sort -V | head -1)" != "$SINCE" ]; then
  echo "PLAN_LINT_SECURITY=exempt (WF $wfv)"
  echo "PLAN_LINT=pass"
  exit 0
fi

if ! reasons=$("$SELF_DIR/lv-lane.sh" security-detect "$id" 2>/dev/null); then
  echo "PLAN_LINT_SECURITY=not-required"
  echo "PLAN_LINT=pass"
  exit 0
fi

problems=()
sec=$(wf_section_body "$plan_md" "Security")
sub() {   # sub <name> → body of `### <name>` inside ## Security
  printf '%s\n' "$sec" | awk -v h="$1" '
    /^###[ \t]/ { t = $0; sub(/^###[ \t]+/, "", t); sub(/[ \t]+$/, "", t); on = (tolower(t) ~ "^" tolower(h)); next }
    on { print }'
}
filled() {   # a body with real text: not blank, not a template [placeholder]
  printf '%s\n' "$1" | grep -vE '^[[:space:]]*$' | grep -vE '^[[:space:]]*(-[[:space:]]*)?\[[^]]*\][[:space:]]*$' | grep . >/dev/null
}

if [ -z "$(printf '%s' "$sec" | tr -d '[:space:]')" ]; then
  problems+=("no ## Security section, and detection fires: $(printf '%s' "$reasons" | head -3 | paste -sd';' -)")
elif printf '%s\n' "$sec" | grep -iE '^[[:space:]]*not applicable:' >/dev/null; then
  problems+=("## Security says Not applicable, but detection fires: $(printf '%s' "$reasons" | head -3 | paste -sd';' -)")
else
  for h in "Assets" "Entry points" "Trust boundaries" "Abuse cases" "Security events logged"; do
    body=$(sub "$h")
    filled "$body" || problems+=("### $h is missing or empty under ## Security")
  done
  while IFS= read -r b; do
    [ -n "$b" ] || continue
    printf '%s' "$b" | grep -i 'who may call' >/dev/null || problems+=("Entry point does not say who may call it: $(printf '%s' "$b" | cut -c1-100)")
  done < <(sub "Entry points" | grep -E '^[[:space:]]*[-*][[:space:]]')

  tests=$(wf_section_body "$plan_md" "Tests")
  manual=$(awk '/^#### Manual/ { on = 1; next } /^#{1,4} / { on = 0 } on' "$plan_md")
  while IFS= read -r b; do
    [ -n "$b" ] || continue
    ac=$(printf '%s' "$b" | grep -oE 'AC[0-9]+' | head -1)
    if [ -z "$ac" ]; then problems+=("Abuse case has no id (AC1, AC2, …): $(printf '%s' "$b" | cut -c1-100)"); continue; fi
    for w in attacker action refus; do
      printf '%s' "$b" | grep -i "$w" >/dev/null || problems+=("$ac does not name the $w$([ "$w" = refus ] && echo 'al (expected refusal)')")
    done
    rows=$(printf '%s\n' "$tests" | grep -E '^\|' | grep -F '[security]' | grep -E "(^|[^A-Za-z0-9])$ac([^0-9]|$)" || true)
    auto=$(printf '%s\n' "$rows" | awk -F'|' 'NF > 3 && tolower($3) !~ /manual/' | grep -c . || true)
    ext=$(printf '%s\n' "$manual" | grep -E "(^|[^A-Za-z0-9])$ac([^0-9]|$)" | grep -c '(external)' || true)
    if [ "${auto:-0}" -eq 0 ] && [ "${ext:-0}" -eq 0 ]; then
      if [ -n "$rows" ]; then problems+=("$ac is tested only by a Manual [security] row — automate it, or make it an (external) #### Manual criterion")
      else problems+=("$ac has no automated ## Tests row tagged [security] naming it"); fi
    fi
  done < <(sub "Abuse cases" | grep -E '^[[:space:]]*[-*][[:space:]]')
fi

if [ "${#problems[@]}" -gt 0 ]; then
  for p in "${problems[@]}"; do echo "LINT: $p"; done
  echo "PLAN_LINT_SECURITY=required"
  echo "PLAN_LINT=fail"
  exit 1
fi
echo "PLAN_LINT_SECURITY=required"
echo "PLAN_LINT=pass"
exit 0
