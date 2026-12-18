#!/usr/bin/env bash
# lv-profile.sh [--show|--check]
#
# Reads this project's declared governance tier (`projectProfile.tier` in
# levain.yml — see docs/project-profile.md) and reports on it.
# `--check` compares it against the knobs it recommends and flags drift.
#
# This script is READ-ONLY. It never writes levain.yml. The tier is
# a recorded stance — the reason specApproval.mode, manualTestGate, and
# orchestrator.autonomy are set the way they are — and a runtime switch in
# two places until projectProfile.live_from: lv-autonomy.sh lets a pre-launch
# project push to production unattended (LVI-036), and question gates take the
# worker's recommendation, with human checks moved to the end state
# (wf_self_answers, lv-end-state.sh, a client's LVI-034). Applying a tier (or a tier change)
# to those knobs is a deliberate edit, same as any other config change; ask
# Claude to "apply the <tier> profile" and it edits them by hand, the same
# way a human would, with the rationale comments intact.
#
#   lv-profile.sh --show     tier, reason, who, when, cosmeticCheck and
#                            testMode in force, and the posture of each
#                            environment (projectProfile.staging, LVI-076)
#   lv-profile.sh --check    tier's recommendation vs. the actual knobs
#
# Exit (--check): 0 no drift, 1 drift found, 2 no tier declared or unknown tier.
# Exit (--show):  0 always if a tier is declared, 1 if none is.

set -euo pipefail

# shellcheck source=lv-orch-lib.sh
source "$(dirname "$0")/lv-orch-lib.sh"

mode="${1:---show}"

tier=$(wf_cfg projectProfile.tier "")
reason=$(wf_cfg projectProfile.reason "")
set_by=$(wf_cfg projectProfile.set_by "")
set_on=$(wf_cfg projectProfile.set_on "")
live_from=$(wf_cfg projectProfile.live_from "")
case "$live_from" in null|'~'|Null|NULL) live_from="" ;; esac
today="${LV_AUTONOMY_TODAY:-$(wf_today)}"

if [ -z "$tier" ]; then
  echo "No projectProfile declared in levain.yml." >&2
  echo "See docs/project-profile.md to add one." >&2
  exit "$([ "$mode" = "--check" ] && echo 2 || echo 1)"
fi

case "$mode" in
  --show)
    echo "tier:   $tier"
    echo "reason: ${reason:-(none recorded)}"
    echo "set by: ${set_by:-?} on ${set_on:-?}"
    echo "live:   ${live_from:-(not set — no real users)}"
    # What /lv-test step 3c reads to skip (eyes:cosmetic) criteria (LVI-026):
    # "end-state" only when it is in force, i.e. pre-launch.
    if wf_prelaunch_cosmetic_skipped; then echo "cosmeticCheck: end-state"; else echo "cosmeticCheck: run"; fi
    echo "testMode: $(wf_test_mode)"
    # Posture by environment (the coordinator's LVI-076).
    case "$(wf_posture_name)" in
      pre-launch) echo "posture: pre-launch everywhere (develop, release, production)" ;;
      staging)
        echo "posture: develop/release/staging pre-launch, production strict"
        echo "staging: $(wf_cfg projectProfile.staging.deploy_target "") (set by $(wf_cfg projectProfile.staging.set_by "") on $(wf_cfg projectProfile.staging.set_on ""))" ;;
      *) echo "posture: strict everywhere" ;;
    esac
    ;;

  --check)
    case "$tier" in
      pre-launch) want_spec="verdict"; want_cosmetic="false" ;;
      governed)   want_spec="gate";    want_cosmetic="true"  ;;
      *)
        echo "Unknown tier '$tier' — expected pre-launch or governed. See docs/project-profile.md." >&2
        exit 2
        ;;
    esac

    spec_mode=$(wf_cfg specApproval.mode verdict)
    block_cosmetic=$(wf_cfg manualTestGate.blockOnCosmetic true)
    standing_for=$(wf_cfg_list orchestrator.autonomy.standing_for 2>/dev/null | tr '\n' ',' | sed 's/,$//')

    drift=0

    if [ "$spec_mode" != "$want_spec" ]; then
      echo "DRIFT specApproval.mode: $spec_mode (tier '$tier' recommends $want_spec)"
      drift=1
    fi

    if [ "$block_cosmetic" != "$want_cosmetic" ]; then
      echo "DRIFT manualTestGate.blockOnCosmetic: $block_cosmetic (tier '$tier' recommends $want_cosmetic)"
      drift=1
    fi

    # projectProfile.cosmeticCheck (a client's LVI-026): end-state skips the
    # headless check of (eyes:cosmetic) criteria for a bulk pass at the end. It
    # is inert on a governed project (wf_prelaunch_cosmetic_skipped), so set
    # there it describes a stance the project no longer has.
    cosmetic_check=$(wf_cfg projectProfile.cosmeticCheck run)
    case "$cosmetic_check" in
      run|end-state) ;;
      *) echo "DRIFT projectProfile.cosmeticCheck: '$cosmetic_check' — expected run or end-state"; drift=1 ;;
    esac
    if [ "$tier" = "governed" ] && [ "$cosmetic_check" = "end-state" ]; then
      echo "DRIFT projectProfile.cosmeticCheck: end-state under a governed tier — it is ignored there; remove it or return to pre-launch"
      drift=1
    fi

    # projectProfile.testMode (the coordinator's LVI-074): relaxed is ignored
    # once the project is governed or live (wf_test_mode), so the key left
    # behind says the project tests less than it does.
    test_mode=$(wf_cfg projectProfile.testMode strict)
    case "$test_mode" in
      strict) ;;
      relaxed)
        if [ "$tier" = "governed" ]; then
          echo "DRIFT projectProfile.testMode: relaxed under a governed tier — strict is in force; set testMode: strict or remove it"
          drift=1
        elif printf '%s' "$live_from" | grep -E '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' >/dev/null && ! [ "$live_from" \> "$today" ]; then
          echo "DRIFT projectProfile.testMode: relaxed, but live_from $live_from has passed — strict is in force; set testMode: strict or remove it"
          drift=1
        elif [ -n "$live_from" ] && ! why=$("$(dirname "$0")/lv-end-state.sh" --ready); then
          # A go-live date is set, and what is on release never ran the suite.
          echo "DRIFT projectProfile.live_from: $live_from is set with testMode: relaxed and no green regression. $why"
          drift=1
        fi ;;
      *) echo "DRIFT projectProfile.testMode: '$test_mode' — expected strict or relaxed; strict is in force"; drift=1 ;;
    esac

    # lane.default (the coordinator's LVI-075) stops applying when the project
    # is no longer pre-launch; left behind, it reads as a lane that still runs.
    lane_default=$(wf_cfg lane.default "")
    case "$lane_default" in
      ""|normal|null|'~') ;;
      express|trusted)
        if [ "$tier" = "governed" ] || ! LV_LANE_TODAY="$today" wf_prelaunch; then
          echo "DRIFT lane.default: $lane_default, but the project is not pre-launch — it is ignored; remove it"
          drift=1
        elif [ -z "$(wf_cfg lane.set_by "")" ] || ! [[ "$(wf_cfg lane.set_on "")" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
          echo "DRIFT lane.default: $lane_default is ignored without lane.set_by and lane.set_on (YYYY-MM-DD)"
          drift=1
        fi ;;
      *) echo "DRIFT lane.default: '$lane_default' — expected trusted or express"; drift=1 ;;
    esac

    # projectProfile.staging (the coordinator's LVI-076): all three keys or it
    # loosens nothing, and on a pre-launch project it does nothing at all.
    st_target=$(wf_cfg projectProfile.staging.deploy_target "")
    st_by=$(wf_cfg projectProfile.staging.set_by "")
    st_on=$(wf_cfg projectProfile.staging.set_on "")
    if [ -n "$st_target$st_by$st_on" ]; then
      if [ -z "$st_target" ]; then
        echo "DRIFT projectProfile.staging: declared with no deploy_target — there is no staging deploy, so it loosens nothing; add the target or remove the declaration"
        drift=1
      elif [ "$st_target" = "$(wf_cfg deploy_target "")" ]; then
        echo "DRIFT projectProfile.staging.deploy_target: '$st_target' is production's deploy_target — staging must be its own deploy; lv-staging-deploy.sh refuses it"
        drift=1
      fi
      if [ -z "$st_by" ] || ! [[ "$st_on" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
        echo "DRIFT projectProfile.staging: needs set_by and set_on (YYYY-MM-DD) — it loosens nothing until both are recorded"
        drift=1
      fi
      if LV_LANE_TODAY="$today" wf_prelaunch; then
        echo "DRIFT projectProfile.staging: declared on a pre-launch project — it does nothing until the project is live; keep it only if go-live is near"
        drift=1
      fi
    fi

    if [ "$tier" = "governed" ] && printf '%s' "$standing_for" | grep "production-push" >/dev/null; then
      echo "DRIFT orchestrator.autonomy.standing_for includes production-push under a governed tier — review whether that grant should still stand"
      drift=1
    fi

    # A pre-launch project no longer needs a standing grant to push: since
    # LVI-036 lv-autonomy.sh authorizes production-push by default until
    # live_from. What drifts now is the date itself — a pre-launch tier whose
    # live_from has passed is a live project still described as having no
    # users. The push is already attended (lv-autonomy.sh stops the default on
    # live_from), but every other knob the tier recommends is still loose.
    if [ -n "$live_from" ] && ! printf '%s' "$live_from" | grep -E '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' >/dev/null; then
      echo "DRIFT projectProfile.live_from: '$live_from' is not YYYY-MM-DD — lv-autonomy.sh refuses every action until it is"
      drift=1
    elif [ "$tier" = "pre-launch" ] && [ -n "$live_from" ] && ! [ "$live_from" \> "$today" ]; then
      echo "DRIFT projectProfile.tier: pre-launch, but live_from $live_from has passed — the project is live; set tier: governed and apply its knobs"
      drift=1
    fi

    [ "$drift" -eq 0 ] && echo "OK — '$tier' tier, no drift ($set_by, $set_on)"
    exit "$drift"
    ;;

  *)
    echo "Usage: $0 [--show|--check]" >&2
    exit 2
    ;;
esac
