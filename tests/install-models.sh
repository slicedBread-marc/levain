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
export XDG_CACHE_HOME="$TEST_DIR/xdg-cache"   # machine worker slots and the usage hold (LVI-106)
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
# A client's LVI-078: the security catalogue is installed with the skills,
# under the git-ignored .claude/docs/, and the catalogue script finds it there.
assert_eq "the security catalogue is installed" "true" \
  "$([ -f "$C/.claude/docs/catalogue/security/web.md" ] && echo true || echo false)"
assert_eq "…and read from there" "SEC-RATE" \
  "$(cd "$C" && LV_SECURITY_CATALOGUE="" "$REPO_ROOT/scripts/v2.00/lv-security-catalogue.sh" --list | head -1 | cut -f1)"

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
echo "5. verify's security reviewer: orchestrator.models.securityReview (a client's LVI-073)"
sec_model() { grep 'lv:model securityReview' "$1" | sed -n 's/.*Agent(model: \([^,]*\),.*/\1/p'; }
assert_eq "the library's line carries the marker once" "1" "$(grep -c 'lv:model securityReview' "$REPO_ROOT/skills/lv-verify/SKILL.md")"
assert_eq "its default equals lv-spawn.sh's securityReview default" "$(spawn_default securityReview)" \
  "$(sec_model "$REPO_ROOT/skills/lv-verify/SKILL.md")"
new_client secplain 'project_slug: "models-secplain"
'
assert_eq "no key: sonnet" "sonnet" "$(sec_model "$C/.claude/skills/lv-verify/SKILL.md")"
assert_eq "the verify worker's own model is untouched" "sonnet" "$(m lv-verify)"
new_client secopus 'project_slug: "models-secopus"
orchestrator:
  models:
    verify: haiku
    securityReview: opus
'
assert_eq "securityReview: opus is rendered into the Agent line" "opus" "$(sec_model "$C/.claude/skills/lv-verify/SKILL.md")"
assert_eq "…and the marker survives for the next install" "1" "$(grep -c 'lv:model securityReview' "$C/.claude/skills/lv-verify/SKILL.md")"
assert_eq "…while lv-verify's frontmatter follows verify" "haiku" "$(m lv-verify)"
assert_eq "no other Agent line changed" "$(grep -c 'Agent(model: haiku' "$REPO_ROOT/skills/lv-verify/SKILL.md")" \
  "$(grep -c 'Agent(model: haiku' "$C/.claude/skills/lv-verify/SKILL.md")"
new_client secbad 'project_slug: "models-secbad"
orchestrator:
  models:
    securityReview: opus, prompt: "x"
'
assert_eq "a value that is not a model name keeps the default" "sonnet" "$(sec_model "$C/.claude/skills/lv-verify/SKILL.md")"

echo
echo "6. lv-route-inventory.sh lists the entry points a diff declares or changes"
R="$TEST_DIR/routes"; mkdir -p "$R"; cd "$R" || exit 1
git init -q -b develop . && git config user.email t@t && git config user.name t
printf 'x\n' > README; git add -A; git commit -qm init
git checkout -qb feature/x
mkdir -p src/Web src/App app/admin pages/api
cat > src/Web/Endpoints.cs <<'CS'
app.MapPost("/reset", Reset).AllowAnonymous();
var g = app.MapGroup("/admin").RequireAuthorization("Admin");
[HttpGet("{id}")]
[Authorize(Roles = "Admin")]
public class Plain {}
CS
printf "router.post('/login', handler)\napp.use(cors())\nconst x = data.get(1)\n" > src/server.js
printf 'export default function Page() {}\n' > app/admin/page.tsx
printf 'export default function h() {}\n' > pages/api/me.ts
printf '@page "/account"\n' > src/App/Account.razor
printf 'no page here\n' > src/App/Widget.razor
git add -A; git commit -qm routes
out=$("$REPO_ROOT/scripts/v2.00/lv-route-inventory.sh" develop)
has() { if printf '%s' "$out" | grep -F -- "$2" >/dev/null; then ok "$1"; else bad "$1" "no [$2] in: $out"; fi; }
has "a minimal-API MapPost" "src/Web/Endpoints.cs:1	aspnet-map"
has "…its AllowAnonymous" "src/Web/Endpoints.cs:1	auth-attr"
has "a MapGroup with RequireAuthorization" "src/Web/Endpoints.cs:2	aspnet-map"
has "an [HttpGet] attribute" "src/Web/Endpoints.cs:3	aspnet-attr"
has "an [Authorize] attribute" "src/Web/Endpoints.cs:4	auth-attr"
has "an Express-style router.post" "src/server.js:1	express"
has "app.use middleware" "src/server.js:2	express"
has "a file-based app route" "app/admin/page.tsx:0	file-route"
has "a pages/api route" "pages/api/me.ts:0	file-route"
has "a razor @page" "src/App/Account.razor:0	file-route"
if printf '%s' "$out" | grep "data.get\|Widget.razor\|README" >/dev/null; then bad "nothing else is listed" "$out"; else ok "nothing else is listed"; fi
assert_eq "an empty diff lists nothing" "" "$(git checkout -q develop && "$REPO_ROOT/scripts/v2.00/lv-route-inventory.sh" develop)"
git checkout -q feature/x
assert_eq "--tree reads the whole tree" "true" "$("$REPO_ROOT/scripts/v2.00/lv-route-inventory.sh" --tree | grep 'src/server.js:1	express' >/dev/null && echo true || echo false)"

echo
echo "================="
echo "Passed: $PASS   Failed: $FAIL"
[ "$FAIL" -eq 0 ]
