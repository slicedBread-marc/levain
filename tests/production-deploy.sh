#!/usr/bin/env bash
# production-deploy.sh — lv-production-deploy.sh, the deploy for a `main` that pushing does not
# reach (deploy_target in levain.yml), and its hook, tested.
#
#   1. No deploy_target: says pushing is the deploy, exits 0, and calls no hook.
#   2. Pins release-branches/main when no worktree holds main (step 4 runs it before step 6);
#      refuses (exit 2) a dirty main worktree, or a main not yet on origin.
#   3. Pushed and clean: runs deploy_prebuild_command in the main worktree, then the
#      production-deploy hook with <target> <worktree>, and passes its exit code through.
#   4. A failing prebuild exits 1 and never reaches the hook.
#   5. The library's default hook refuses every target with 64.
#   6. --pending: yes for a pushed main with no recorded outcome; no once it is recorded,
#      ok or failed; yes again when main moves. lv-list-deploy.sh offers DEPLOY on it.
#
# Usage: ./tests/production-deploy.sh     Exit 0 if all pass, 1 on any failure.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPTS="${LV_TEST_SCRIPT_DIR:-$REPO_ROOT/scripts/v2.00}"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ✓ $1"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $1${2:+ — $2}"; }
T=$(cd "$(mktemp -d)" && pwd -P); trap 'rm -rf "$T"' EXIT
export LV_PACKS="$T/no-packs"   # never the operator's real packs
mkdir -p "$LV_PACKS"

UP="$T/up.git"; C="$T/client"
git init -q --bare "$UP"; git init -q -b develop "$C"
git -C "$C" config user.email t@t; git -C "$C" config user.name t
printf 'project_slug: "pd-test"\n' > "$C/levain.yml"
git -C "$C" add levain.yml; git -C "$C" commit -qm init
git -C "$C" remote add origin "$UP"; git -C "$C" branch main; git -C "$C" push -q origin develop main
mkdir -p "$C/.lv-local/hooks"
cat > "$C/.lv-local/hooks/production-deploy" <<'H'
#!/usr/bin/env bash
echo "$1 $2 $(cat "$2/prebuilt" 2>/dev/null || echo no-prebuild)" > "${PD_LOG:?}"
exit "${PD_RC:-0}"
H
chmod +x "$C/.lv-local/hooks/production-deploy"
export PD_LOG="$T/hook.log"
run() { (cd "$C" && CLAUDE_PROJECT_DIR="$C" "$SCRIPTS/lv-production-deploy.sh" "$@") 2>&1; }

echo "── 1. no deploy_target ──"
o=$(run); rc=$?
[ "$rc" -eq 0 ] && [ ! -f "$PD_LOG" ] && printf '%s' "$o" | grep "pushing main is the deploy" >/dev/null \
  && ok "pushing is the deploy; no hook is called" || bad "no target" "rc=$rc out=$o"
[ -z "$(run --target)" ] && ok "--target prints nothing" || bad "--target prints nothing"

printf 'project_slug: "pd-test"\ndeploy_target: "box"\ndeploy_prebuild_command: "date > prebuilt"\n' > "$C/levain.yml"
git -C "$C" commit -qam target
[ "$(run --target)" = box ] && ok "--target prints box" || bad "--target prints box"

echo "── 2. refusals ──"
o=$(run); rc=$?
# /lv-deploy step 4 runs this for a main an earlier run pushed, before step 6
# pins anything (a client's LVI-001): it pins release-branches/main itself.
[ "$rc" -eq 0 ] && [ "$(git -C "$C/release-branches/main" branch --show-current 2>/dev/null)" = main ] \
  && printf '%s' "$o" | grep "pinned it at release-branches/main" >/dev/null && grep -q "^box $C/release-branches/main" "$PD_LOG" 2>/dev/null \
  && ok "no main worktree: pinned at release-branches/main, then deployed" || bad "no main worktree: pinned" "rc=$rc out=$o"
rm -f "$PD_LOG" "$C/release-branches/main/prebuilt"
git -C "$C/release-branches/main" merge -q develop
o=$(run); rc=$?
[ "$rc" -eq 2 ] && printf '%s' "$o" | grep "push main first" >/dev/null && [ ! -f "$PD_LOG" ] && ok "main ahead of origin: refused" || bad "unpushed main" "rc=$rc out=$o"
git -C "$C/release-branches/main" push -q origin main
echo x >> "$C/release-branches/main/levain.yml"
o=$(run); rc=$?
[ "$rc" -eq 2 ] && printf '%s' "$o" | grep "uncommitted" >/dev/null && ok "dirty main worktree: refused" || bad "dirty" "rc=$rc out=$o"
git -C "$C/release-branches/main" checkout -q -- levain.yml

echo "── 3. deploys ──"
o=$(run); rc=$?
read -r t w p < "$PD_LOG" 2>/dev/null || true
[ "$rc" -eq 0 ] && [ "$t" = box ] && [ "$w" = "$C/release-branches/main" ] && [ "$p" != no-prebuild ] \
  && ok "prebuild ran in the main worktree, then the hook got box <worktree>" || bad "deploys" "rc=$rc log=$(cat "$PD_LOG" 2>/dev/null) out=$o"
rm -f "$PD_LOG" "$C/release-branches/main/prebuilt"
o=$(PD_RC=5 run); rc=$?
[ "$rc" -eq 5 ] && ok "the hook's exit code passes through" || bad "exit passthrough" "rc=$rc"

pend() { (cd "$C" && "$SCRIPTS/lv-production-deploy.sh" --pending) >/dev/null 2>&1; }
pend && bad "recorded ok: not pending" || ok "recorded ok: not pending"
[ "$(cd "$C" && "$SCRIPTS/lv-production-deploy.sh" --status | cut -c1-6)" = "failed" ] && ok "--status shows the last (failed) outcome" || bad "--status"

echo "── 4. failing prebuild ──"
rm -f "$PD_LOG"
sed -i.bak 's/^deploy_prebuild_command:.*/deploy_prebuild_command: "false"/' "$C/levain.yml" && rm "$C/levain.yml.bak"
o=$(run); rc=$?
[ "$rc" -eq 1 ] && [ ! -f "$PD_LOG" ] && ok "a failing prebuild exits 1 and deploys nothing" || bad "failing prebuild" "rc=$rc out=$o"

echo "── 5. the default hook ──"
rm "$C/.lv-local/hooks/production-deploy"
sed -i.bak 's/^deploy_prebuild_command:.*//' "$C/levain.yml" && rm "$C/levain.yml.bak"
o=$(run); rc=$?
[ "$rc" -eq 64 ] && printf '%s' "$o" | grep "nothing deploys target 'box'" >/dev/null && ok "no pack: refused with 64" || bad "default hook" "rc=$rc out=$o"

echo "── 6. pending ──"
pend && bad "a failed commit is not pending" || ok "a failed commit is not pending (a human reads it first)"
retry() { (cd "$C" && "$SCRIPTS/lv-production-deploy.sh" --retry) 2>&1; }
o=$(retry); rc=$?
[ "$rc" -eq 0 ] && printf '%s' "$o" | grep "pending again" >/dev/null && pend \
  && ok "--retry clears the failed record, so the same commit is pending again (LVI-002/009/096)" || bad "--retry" "rc=$rc out=$o"
o=$(retry); rc=$?
[ "$rc" -eq 1 ] && pend && ok "--retry with nothing failed exits 1 and changes nothing" || bad "--retry, nothing failed" "rc=$rc out=$o"
printf 'ok %s\n' "$(git -C "$C" rev-parse origin/main)" > "$C/.claude/orchestrator/production-deploy"
o=$(retry); rc=$?
[ "$rc" -eq 1 ] && ! pend && [ "$(cd "$C" && "$SCRIPTS/lv-production-deploy.sh" --status | cut -c1-2)" = ok ] \
  && ok "--retry never touches an ok record" || bad "--retry on ok" "rc=$rc out=$o"
git -C "$C/release-branches/main" commit -q --allow-empty -m next && git -C "$C/release-branches/main" push -q origin main
git -C "$C" fetch -q origin
pend && ok "a new pushed main is pending" || bad "a new pushed main is pending"
o=$(cd "$C" && "$SCRIPTS/lv-list-deploy.sh" 2>/dev/null); [ "$o" = DEPLOY ] && ok "lv-list-deploy offers DEPLOY for it" || bad "lv-list-deploy offers DEPLOY" "out=$o"
printf 'project_slug: "pd-test"\n' > "$C/levain.yml"
pend && bad "no deploy_target: never pending" || ok "no deploy_target: never pending"
o=$(cd "$C" && "$SCRIPTS/lv-list-deploy.sh" 2>/dev/null); [ -z "$o" ] && ok "…and lv-list-deploy offers nothing" || bad "no target, nothing offered" "out=$o"

grep -q 'lv-production-deploy.sh --retry' "$REPO_ROOT/skills/lv-attend/SKILL.md" \
  && ok "/lv-attend's stuck retry runs --retry for DEPLOY" || bad "/lv-attend's stuck retry runs --retry for DEPLOY"

echo "── 7. post-deploy check (a client's LVI-076) ──"
P="$T/pd2"; git init -q -b develop "$P"; git -C "$P" config user.email t@t; git -C "$P" config user.name t
mkdir -p "$P/plans/PLN-005-pay" "$P/src" "$P/.lv-local/hooks" "$T/site" "$T/ghbin"
printf '# Plan Registry\n\n| ID | Slug | State | Priority | Branch | Updated | WF | Tags | Deps |\n|-|-|-|-|-|-|-|-|-|\n| PLN-005 | pay | complete | — | — | 2026-12-01 | 16.0.0 | — | — |\n\n<!-- Counter: 9 -->\n' > "$P/plans/REGISTRY.md"
printf '# Pay\n\n## Goal\nPay.\n\n## Rollback\nRevert the pay commit; the migration is additive, leave it.\n\n## Notes\nx\n' > "$P/plans/PLN-005-pay/plan.md"
printf 'project_slug: "pd2"\n' > "$P/levain.yml"; printf '.claude/\n.lv-local/\n' > "$P/.gitignore"
git -C "$P" add -A; git -C "$P" commit -qm init; git -C "$P" branch main
BASE=$(git -C "$P" rev-parse main)
printf 'pay\n' > "$P/src/pay.cs"; git -C "$P" add -A; git -C "$P" commit -qm "implement(PLN-005-pay): pay"
git -C "$P" branch -f main develop
post() { (cd "$P" && "$SCRIPTS/lv-post-deploy.sh" --base "$BASE" "$@") 2>&1; }
o=$(post); rc=$?
[ "$rc" -eq 0 ] && printf '%s' "$o" | grep "^POSTDEPLOY=not configured" >/dev/null && printf '%s' "$o" | grep "post-deploy: not configured" >/dev/null \
  && ok "nothing configured: 'post-deploy: not configured', exit 0" || bad "not configured" "rc=$rc out=$o"
printf 'ok\n' > "$T/site/health"
printf 'project_slug: "pd2"\nproduction_url: "file://%s/site"\npost_deploy_smoke: "test -n \\"$PRODUCTION_URL\\""\n' "$T" > "$P/levain.yml"
o=$(post); rc=$?
[ "$rc" -eq 0 ] && printf '%s' "$o" | grep "^POSTDEPLOY_HEALTH=pass" >/dev/null && printf '%s' "$o" | grep "^POSTDEPLOY_SMOKE=pass" >/dev/null && printf '%s' "$o" | grep "^POSTDEPLOY=green" >/dev/null \
  && ok "healthy production_url + health_path and a passing smoke (PRODUCTION_URL exported): green" || bad "green" "rc=$rc out=$o"
cat > "$T/ghbin/gh" <<'G'
#!/bin/sh
case "$1 $2" in
  "run list") echo 4242 ;;
  "run watch") sleep "${GH_WATCH_SLEEP:-0}"; exit "${GH_WATCH_RC:-0}" ;;
  "run view") echo failure ;;
esac
G
chmod +x "$T/ghbin/gh"
mkdir -p "$P/.github/workflows"; printf 'on:\n  push:\n    branches: [main]\njobs: {}\n' > "$P/.github/workflows/deploy.yml"
o=$(PATH="$T/ghbin:$PATH" post); rc=$?
[ "$rc" -eq 0 ] && printf '%s' "$o" | grep "^POSTDEPLOY_CI=pass" >/dev/null && ok "a push-to-main workflow is watched with gh run watch: pass" || bad "ci pass" "rc=$rc out=$o"
printf '#!/usr/bin/env bash\necho "$1 $2" > "%s/hook.args"\n' "$T" > "$P/.lv-local/hooks/post-deploy-check"; chmod +x "$P/.lv-local/hooks/post-deploy-check"
o=$(PATH="$T/ghbin:$PATH" GH_WATCH_RC=1 post); rc=$?
[ "$rc" -eq 1 ] && printf '%s' "$o" | grep "^POSTDEPLOY_CI=fail (failure, run 4242)" >/dev/null && printf '%s' "$o" | grep "^POSTDEPLOY=red" >/dev/null \
  && ok "a failed run is red (exit 1)" || bad "ci red" "rc=$rc out=$o"
printf '%s' "$o" | grep "^POSTDEPLOY_GATE=PLN-005" >/dev/null && ok "…and opens a deploy-health gate on the batch's plan" || bad "gate opened" "$o"
g=$(cat "$P"/.claude/orchestrator/gates/PLN-005* 2>/dev/null; cat "$P"/.claude/orchestrator/gates/deploy-health-*.md 2>/dev/null)
printf '%s' "$g" | grep "deploy-health" >/dev/null && printf '%s' "$g" | grep "the migration is additive" >/dev/null \
  && ok "…whose context carries the plan's Rollback section" || bad "rollback in context" "$g"
grep -q "deploy-health	PLN-005	red after push" "$P/.claude/orchestrator/events.log" && ok "…and logs the event" || bad "event logged"
[ "$(cat "$T/hook.args" 2>/dev/null)" = "red $(git -C "$P" rev-parse main)" ] && ok "the post-deploy-check hook gets the verdict" || bad "hook verdict" "$(cat "$T/hook.args" 2>&1)"
[ "$(git -C "$P" rev-parse main)" = "$(git -C "$P" rev-parse develop)" ] && ok "nothing rolled back" || bad "no rollback"
(cd "$P" && "$SCRIPTS/lv-gate-close.sh" PLN-005 "seen" >/dev/null 2>&1)
o=$(PATH="$T/ghbin:$PATH" GH_WATCH_SLEEP=5 LV_POSTDEPLOY_CI_TIMEOUT=2 post); rc=$?
[ "$rc" -eq 1 ] && printf '%s' "$o" | grep "^POSTDEPLOY_CI=timeout" >/dev/null && ok "a run past the timeout is red" || bad "ci timeout" "rc=$rc out=$o"
(cd "$P" && "$SCRIPTS/lv-gate-close.sh" PLN-005 "seen" >/dev/null 2>&1)
rm "$T/site/health"
o=$(PATH="$T/ghbin:$PATH" LV_POSTDEPLOY_HEALTH_TIMEOUT=1 LV_HEALTH_INTERVAL=1 post); rc=$?
[ "$rc" -eq 1 ] && printf '%s' "$o" | grep "^POSTDEPLOY_HEALTH=fail" >/dev/null && ok "an unhealthy production_url is red" || bad "health red" "rc=$rc out=$o"
grep -q "deploy-health" "$SCRIPTS/lv-gate-open.sh" && ! printf '%s' "$(bash -c "source '$SCRIPTS/lv-orch-lib.sh'; echo \$LV_GATE_SELF_ANSWERABLE")" | grep deploy-health >/dev/null \
  && ok "deploy-health is documented and never self-answerable" || bad "deploy-health not self-answerable"

echo ""; echo "Passed: $PASS   Failed: $FAIL"
[ "$FAIL" -eq 0 ]
