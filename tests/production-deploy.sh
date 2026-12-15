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
[ "$rc" -eq 0 ] && [ ! -f "$PD_LOG" ] && printf '%s' "$o" | grep -q "pushing main is the deploy" \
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
  && printf '%s' "$o" | grep -q "pinned it at release-branches/main" && grep -q "^box $C/release-branches/main" "$PD_LOG" 2>/dev/null \
  && ok "no main worktree: pinned at release-branches/main, then deployed" || bad "no main worktree: pinned" "rc=$rc out=$o"
rm -f "$PD_LOG" "$C/release-branches/main/prebuilt"
git -C "$C/release-branches/main" merge -q develop
o=$(run); rc=$?
[ "$rc" -eq 2 ] && printf '%s' "$o" | grep -q "push main first" && [ ! -f "$PD_LOG" ] && ok "main ahead of origin: refused" || bad "unpushed main" "rc=$rc out=$o"
git -C "$C/release-branches/main" push -q origin main
echo x >> "$C/release-branches/main/levain.yml"
o=$(run); rc=$?
[ "$rc" -eq 2 ] && printf '%s' "$o" | grep -q "uncommitted" && ok "dirty main worktree: refused" || bad "dirty" "rc=$rc out=$o"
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
[ "$rc" -eq 64 ] && printf '%s' "$o" | grep -q "nothing deploys target 'box'" && ok "no pack: refused with 64" || bad "default hook" "rc=$rc out=$o"

echo "── 6. pending ──"
pend && bad "a failed commit is not pending" || ok "a failed commit is not pending (a human reads it first)"
retry() { (cd "$C" && "$SCRIPTS/lv-production-deploy.sh" --retry) 2>&1; }
o=$(retry); rc=$?
[ "$rc" -eq 0 ] && printf '%s' "$o" | grep -q "pending again" && pend \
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

echo ""; echo "Passed: $PASS   Failed: $FAIL"
[ "$FAIL" -eq 0 ]
