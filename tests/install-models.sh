#!/usr/bin/env bash
# install-models.sh — levain.yml's orchestrator.models.<role> decides the model
# an attended skill runs on, not only a daemon spawn (a client's LVI-057).
# install.sh writes the key into the skill's frontmatter `model:` line; with no
# key the skill keeps its own line, which must equal lv-spawn.sh's default so
# attended and daemon runs agree out of the box.
#
# Usage: ./tests/install-models.sh

set -uo pipefail
unset LV_UNATTENDED LV_SESSION_PID

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PASS=0
FAIL=0
TEST_DIR=$(mktemp -d)
trap 'rm -rf "$TEST_DIR"' EXIT

ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want [$2], got [$3]"; fi; }

# The frontmatter model: line of a SKILL.md (the first, before the closing ---).
fm_model() { awk 'NR == 1 && /^---/ { f = 1; next } f && /^---/ { exit } f && /^model:/ { sub(/^model:[[:space:]]*/, ""); print; exit }' "$1"; }

echo "install-models.sh"
echo "================="

echo
echo "1. Each skill's own model: line equals the daemon's default for its role"
spawn_default() {
  # default_model() from lv-spawn.sh, evaluated without running the script.
  bash -c "$(awk '/^default_model\(\) \{/,/^\}/' "$REPO_ROOT/scripts/v2.00/lv-spawn.sh"); default_model $1"
}
for pair in spec:lv-spec implement:lv-implement verify:lv-verify test:lv-test \
            consistency:lv-consistency release:lv-release deploy:lv-deploy; do
  role=${pair%%:*}; skill=${pair#*:}
  assert_eq "$skill runs attended on what the daemon's $role worker runs" \
    "$(spawn_default "$role")" "$(fm_model "$REPO_ROOT/skills/$skill/SKILL.md")"
done

new_client() {
  C="$TEST_DIR/$1"; mkdir -p "$C"
  ( cd "$C" && git init -q . && git checkout -qb develop && git commit -q --allow-empty -m init )
  printf '%s' "$2" > "$C/levain.yml"
  LV_INSTALL_NO_COMMIT=1 bash "$REPO_ROOT/install.sh" "$C" >"$TEST_DIR/$1.log" 2>&1
  assert_eq "install succeeds ($1)" "0" "$?"
}
m() { fm_model "$C/.claude/skills/$1/SKILL.md"; }

echo
echo "2. No models block: the skills' own lines"
new_client plain 'project_slug: "models-plain"
'
assert_eq "lv-spec: opus" "opus" "$(m lv-spec)"
assert_eq "lv-implement: sonnet" "sonnet" "$(m lv-implement)"
assert_eq "lv-test: haiku" "haiku" "$(m lv-test)"
assert_eq "lv-accept: sonnet" "sonnet" "$(m lv-accept)"
# A client's LVI-067: a skill's reference/ files are installed beside it,
# templatized like SKILL.md, and a stale one is removed.
for f in "$REPO_ROOT"/skills/lv-test/reference/*.md; do
  assert_eq "lv-test reference/$(basename "$f") is installed" "true" \
    "$([ -f "$C/.claude/skills/lv-test/reference/$(basename "$f")" ] && echo true || echo false)"
done
assert_eq "…templatized (no {{project_slug}} left)" "0" "$(cat "$C"/.claude/skills/lv-test/reference/*.md | grep -c '{{project_slug}}')"
assert_eq "…with the project's slug in" "true" "$(grep -q 'models-plain-pln' "$C/.claude/skills/lv-test/reference/environment.md" && echo true || echo false)"
touch "$C/.claude/skills/lv-test/reference/retired.md"
LV_INSTALL_NO_COMMIT=1 bash "$REPO_ROOT/install.sh" "$C" >/dev/null 2>&1
assert_eq "a reference the library no longer ships is removed" "false" \
  "$([ -f "$C/.claude/skills/lv-test/reference/retired.md" ] && echo true || echo false)"

echo
echo "3. orchestrator.models decides, opus included"
new_client tiers 'project_slug: "models-tiers"
orchestrator:
  enabled: false
  max_concurrent:
    test: 1
    accept: 3
  models:
    spec: "sonnet"      # quoted, with a comment
    test: opus
    accept: '"'"'opus'"'"'
    deploy: claude-sonnet-5-5
  other:
    implement: haiku
implement: haiku
'
assert_eq "lv-spec takes the configured sonnet (quotes and comment stripped)" "sonnet" "$(m lv-spec)"
assert_eq "lv-test: opus" "opus" "$(m lv-test)"
assert_eq "lv-accept: opus" "opus" "$(m lv-accept)"
assert_eq "lv-deploy: a full model id" "claude-sonnet-5-5" "$(m lv-deploy)"
assert_eq "lv-implement: a key outside models is not read" "sonnet" "$(m lv-implement)"
assert_eq "lv-tray: no role, its own line" "haiku" "$(m lv-tray)"
assert_eq "only the frontmatter line changes" "1" "$(grep -c '^model:' "$C/.claude/skills/lv-test/SKILL.md")"
assert_eq "the rest of the frontmatter is intact" "lv-test" \
  "$(awk 'NR>1 && /^name:/ { sub(/^name:[[:space:]]*/, ""); print; exit }' "$C/.claude/skills/lv-test/SKILL.md")"

echo
echo "4. A value that is not a model name is refused, not rendered"
new_client bad 'project_slug: "models-bad"
orchestrator:
  models:
    test: opus; rm -rf x
'
assert_eq "lv-test keeps haiku" "haiku" "$(m lv-test)"
if grep -q "orchestrator.models.test: .* is not a model name" "$TEST_DIR/bad.log"; then ok "…and install says so"; else bad "…and install says so" "$(grep -i model "$TEST_DIR/bad.log" | head -3)"; fi

echo
echo "================="
echo "Passed: $PASS   Failed: $FAIL"
[ "$FAIL" -eq 0 ]
