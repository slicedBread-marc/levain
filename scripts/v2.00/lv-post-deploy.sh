#!/usr/bin/env bash
# lv-post-deploy.sh [--sha <sha>] [--base <rev>]
#
# After /lv-deploy pushes `main`: did the deploy run, and is production healthy?
# (a client's LVI-076). Before it, the only post-push step was the prose "Check
# /health endpoint": nothing read production_url, nothing watched the GitHub
# Actions run, and smoke_command ran before the push, not against the live site.
#
#   --sha    the pushed commit (default: main)
#   --base   what origin/main was before the push (default: <sha>^), for the
#            batch's plans when the result is red
#
# Three checks, each run only when configured:
#   1. CI      the project deploys through GitHub Actions — deploy.workflow in
#              levain.yml, or a .github/workflows/* file with a push trigger on
#              main — so `gh run watch` the run for <sha>, 20 minutes at most
#              (LV_POSTDEPLOY_CI_TIMEOUT seconds)
#   2. health  production_url is set: lv-wait-healthy.sh --url
#              production_url + health_path (default /health), 5 minutes at most
#              (LV_POSTDEPLOY_HEALTH_TIMEOUT)
#   3. smoke   post_deploy_smoke is set: run it with PRODUCTION_URL exported
#
# A red result opens a `deploy-health` gate on the batch's first plan — never
# self-answerable — whose context lists every plan in the batch with its
# Rollback section, and logs a `deploy-health` event. THERE IS NO AUTOMATIC
# ROLLBACK: a rollback chosen by a script can lose data after a migration.
# Nothing configured is `not configured`, not an error. The optional
# `post-deploy-check` pack hook gets the verdict either way.
#
# Then the logs (a client's LVI-083): unless the result is red,
# lv-post-deploy-logs.sh --watch is started detached for the batch's plans —
# new error signatures in production logs over the next 10 minutes file bugs,
# and 20 occurrences open the deploy-health gate. With no
# post_deploy_logs_command it prints `post-deploy logs: not configured`.
#
# Output (stdout):
#   POSTDEPLOY_CI=pass | fail (<conclusion>) | timeout | skipped (<why>)
#   POSTDEPLOY_HEALTH=pass | fail | skipped (<why>)
#   POSTDEPLOY_SMOKE=pass | fail (exit <n>) | skipped (<why>)
#   POSTDEPLOY=green | red | not configured
#   POSTDEPLOY_GATE=<artifact>   when a gate was opened
#   POSTDEPLOY_LOGS=not configured | watching (…)
# Exit 0 green or not configured · 1 red · 2 usage.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lv-orch-lib.sh
source "$SELF_DIR/lv-orch-lib.sh"

sha=""; base=""
while [ $# -gt 0 ]; do
  case "$1" in
    --sha)  sha="${2:?--sha requires a commit}"; shift 2 ;;
    --base) base="${2:?--base requires a revision}"; shift 2 ;;
    -h|--help) wf_usage; exit 0 ;;
    *) wf_bad_option "$1" ;;
  esac
done

root="$(wf_develop_root)"
cd "$root" || exit 2
[ -n "$sha" ] || sha=$(git rev-parse --verify -q refs/heads/main 2>/dev/null || true)
[ -n "$sha" ] || { echo "lv-post-deploy: no main and no --sha" >&2; exit 2; }
sha=$(git rev-parse --verify -q "$sha^{commit}" 2>/dev/null || echo "$sha")
[ -n "$base" ] || base="$sha^"

# ── 1. CI ───────────────────────────────────────────────────────────────────
deploys_via_actions() {   # → the workflow to watch ("" = any run on the sha), exit 1 when none
  local wf f
  wf=$(wf_cfg deploy.workflow "")
  if [ -n "$wf" ]; then printf '%s' "$wf"; return 0; fi
  for f in .github/workflows/*.yml .github/workflows/*.yaml; do
    [ -f "$f" ] || continue
    if grep -qE '^on:[[:space:]]*\[?[[:space:]]*push' "$f" \
       || { grep -qE '^[[:space:]]+push:' "$f" \
            && awk '/^[[:space:]]+push:/ { p = 1; next }
                    p && /^[[:space:]]{0,2}[a-z_]+:/ && !/branches/ { p = 0 }
                    p && /(^|[^a-z])main([^a-z]|$)/ { found = 1 }
                    END { exit !found }' "$f"; }; then
      printf '%s' "$(basename "$f")"; return 0
    fi
  done
  return 1
}

ci="skipped (no deploy.workflow and no push-to-main workflow)"
if workflow=$(deploys_via_actions); then
  if ! command -v gh >/dev/null 2>&1; then
    ci="skipped (gh not installed)"
  else
    budget="${LV_POSTDEPLOY_CI_TIMEOUT:-1200}"; poll="${LV_POSTDEPLOY_POLL:-10}"
    deadline=$(( $(date +%s) + budget ))
    run_id=""
    while [ -z "$run_id" ] && [ "$(date +%s)" -lt "$deadline" ]; do
      run_id=$(gh run list --commit "$sha" ${workflow:+--workflow "$workflow"} --limit 1 \
                 --json databaseId --jq '.[0].databaseId' 2>/dev/null || true)
      [ "$run_id" = null ] && run_id=""
      [ -n "$run_id" ] || sleep "$poll"
    done
    if [ -z "$run_id" ]; then
      ci="timeout (no run for ${sha:0:9} appeared)"
    else
      gh run watch "$run_id" --exit-status >/dev/null 2>&1 &
      wpid=$!
      while kill -0 "$wpid" 2>/dev/null && [ "$(date +%s)" -lt "$deadline" ]; do sleep 1; done
      if kill -0 "$wpid" 2>/dev/null; then
        kill "$wpid" 2>/dev/null; wait "$wpid" 2>/dev/null
        ci="timeout (run $run_id still going after ${budget}s)"
      elif wait "$wpid"; then
        ci=pass
      else
        concl=$(gh run view "$run_id" --json conclusion --jq '.conclusion' 2>/dev/null || echo failed)
        ci="fail (${concl:-failed}, run $run_id)"
      fi
    fi
  fi
fi

# ── 2. Health ───────────────────────────────────────────────────────────────
prod_url=$(wf_cfg production_url "")
health="skipped (no production_url)"
if [ -n "$prod_url" ]; then
  hp=$(wf_cfg health_path "/health")
  if "$SELF_DIR/lv-wait-healthy.sh" --url "${prod_url%/}$hp" --timeout "${LV_POSTDEPLOY_HEALTH_TIMEOUT:-300}" >/dev/null 2>&1; then
    health=pass
  else
    health="fail (${prod_url%/}$hp)"
  fi
fi

# ── 3. Smoke ────────────────────────────────────────────────────────────────
smoke_cmd=$(wf_cfg post_deploy_smoke "")
smoke="skipped (no post_deploy_smoke)"
if [ -n "$smoke_cmd" ]; then
  log="$(wf_orch_dir)/logs/post-deploy-smoke-$(date -u +%Y%m%dT%H%M%SZ).log"
  if PRODUCTION_URL="$prod_url" bash -c "$smoke_cmd" > "$log" 2>&1; then smoke=pass
  else smoke="fail (exit $?, $log)"; fi
fi

# ── Verdict ─────────────────────────────────────────────────────────────────
case "$ci$health$smoke" in
  *fail*|*timeout*) verdict=red ;;
  *) case "$ci$health$smoke" in *pass*) verdict=green ;; *) verdict="not configured" ;; esac ;;
esac

receipt=$(printf 'POSTDEPLOY_CI=%s\nPOSTDEPLOY_HEALTH=%s\nPOSTDEPLOY_SMOKE=%s\nPOSTDEPLOY=%s\n' "$ci" "$health" "$smoke" "$verdict")
printf '%s\n' "$receipt"
[ "$verdict" = "not configured" ] && echo "post-deploy: not configured" >&2

if [ "$verdict" = red ]; then
  plans=""
  eval "$("$SELF_DIR/lv-batch-plans.sh" "$base" "$sha" 2>/dev/null | grep '^BATCH_PLANS=')" 2>/dev/null || true
  plans="${BATCH_PLANS:-}"
  ctx="$(wf_orch_dir)/gates/deploy-health-${sha:0:12}.md"
  mkdir -p "$(dirname "$ctx")"
  {
    printf '# Production is not healthy after the push of %s\n\n' "${sha:0:12}"
    printf '%s\n\n' "$receipt"
    printf 'No automatic rollback was attempted. Each plan in the batch, with its Rollback section:\n'
    for p in $plans; do
      slug=$(wf_registry_field "$p" slug 2>/dev/null || true)
      pm="plans/$p-$slug/plan.md"
      printf '\n## %s%s\n\n' "$p" "${slug:+ — $slug}"
      if [ -f "$pm" ] && wf_section_body "$pm" "Rollback" | grep . >/dev/null; then
        wf_section_body "$pm" "Rollback"
      else
        printf '_(no Rollback section found)_\n'
      fi
    done
    [ -n "$plans" ] || printf '\n_(no plan carries code in this push)_\n'
  } > "$ctx"
  wf_event deploy-health "${plans%% *}" "red after push of ${sha:0:12}: CI $ci; health $health; smoke $smoke" 2>/dev/null || true
  gate_on="${plans%% *}"
  # A paced project's next push waits on this gate (lv-push-pace.sh), so a
  # batch that names no plan still needs one to hold.
  if [ -z "$gate_on" ]; then
    case "$(wf_cfg orchestrator.autonomy.push_gap_minutes 0)" in ''|0|*[!0-9]*) ;; *) gate_on=DEPLOY ;; esac
  fi
  if [ -n "$gate_on" ]; then
    if "$SELF_DIR/lv-gate-open.sh" "$gate_on" deploy-health \
         "Production is not healthy after the push of ${sha:0:12} (CI: $ci; health: $health; smoke: $smoke). Batch: $plans. Roll back, fix forward, or accept? Each plan's Rollback section is in the context file." \
         --context "$ctx" >/dev/null 2>&1; then
      echo "POSTDEPLOY_GATE=$gate_on"
    else
      echo "lv-post-deploy: could not open the deploy-health gate on $gate_on — read $ctx" >&2
    fi
  else
    echo "lv-post-deploy: red, and no plan carries code in this push to hold a gate — read $ctx" >&2
  fi
fi

# ── Logs (LVI-083) ──────────────────────────────────────────────────────────
if [ "$verdict" != red ]; then
  BATCH_PLANS=""
  eval "$("$SELF_DIR/lv-batch-plans.sh" "$base" "$sha" 2>/dev/null | grep '^BATCH_PLANS=')" 2>/dev/null || true
  "$SELF_DIR/lv-post-deploy-logs.sh" --watch --detach ${BATCH_PLANS:+--plans "$BATCH_PLANS"} 2>/dev/null \
    | grep '^POSTDEPLOY_LOGS=' || true
fi

hook_verdict=$(printf '%s' "$verdict" | tr ' ' '-')
printf '%s\n' "$receipt" | "$SELF_DIR/lv-hook.sh" post-deploy-check "$hook_verdict" "$sha" "{{project_slug}}" >/dev/null 2>&1 || true

[ "$verdict" = red ] && exit 1
exit 0
