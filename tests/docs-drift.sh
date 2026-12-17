#!/usr/bin/env bash
# docs-drift.sh — a change that renames or removes something documented also
# fixes the docs that mention it (a client's LVI-085).
#
#   1. A fixture repo whose plan renames a script the README mentions: one
#      PLAN-SCOPED **Docs** line; plans/, CHANGELOG.md and docs.drift.exclude
#      are not searched; still-present identifiers are not drift.
#   2. Removed config keys, env vars, routes and public types are caught.
#   3. The cap: 20 lines, then one summary line.
#   4. --tree: backticked paths that name no tracked file.
#
# Usage: ./tests/docs-drift.sh   Exit 0 if all pass, 1 on any failure.

set -uo pipefail
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$REPO_ROOT/scripts/v2.00"
PASS=0; FAIL=0
TEST_DIR=$(mktemp -d)
cleanup() { [ -z "${KEEP:-}" ] && rm -rf "$TEST_DIR"; return 0; }
trap cleanup EXIT
ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want [$2], got [$3]"; fi; }
assert_has() { if printf '%s' "$3" | grep -F -- "$2" >/dev/null; then ok "$1"; else bad "$1" "no [$2] in: $(printf '%s' "$3" | head -c 700)"; fi; }
assert_not() { if printf '%s' "$3" | grep -F -- "$2" >/dev/null; then bad "$1" "found [$2]"; else ok "$1"; fi; }

C="$TEST_DIR/c"; git init -q -b develop "$C"; cd "$C" || exit 1
git config user.email t@t; git config user.name t
printf 'project_slug: "dd"\ndocs:\n  drift:\n    exclude:\n      - "notes/**"\n' > levain.yml
mkdir -p scripts plans/PLN-001-x notes src docs
printf '#!/bin/sh\necho hi\n' > scripts/deploy-old.sh
printf '# App\n\nRun `scripts/deploy-old.sh` to ship.\nKeep `src/Keep.cs`.\n' > README.md
printf '# Plan\nmentions deploy-old.sh\n' > plans/PLN-001-x/plan.md
printf '# Changes\n- deploy-old.sh added\n' > CHANGELOG.md
printf 'deploy-old.sh in notes\n' > notes/old.md
printf '{ "Mail": { "From": "x", "ApiBase": "y" } }\n' > src/appsettings.json
printf 'namespace A;\npublic sealed class LegacyMailer { }\npublic class Keep { }\n' > src/Mail.cs
printf 'public class Keep { }\n' > src/Keep.cs
printf 'const k = process.env.MAILER_TOKEN;\napp.get("/api/legacy-report", h);\n' > src/server.js
printf '# Config\n\n`Mail:ApiBase` sets the base. `MAILER_TOKEN` is the key. `LegacyMailer` sends.\nGET /api/legacy-report lists it. `Keep` stays.\n' > docs/config.md
git add -A; git commit -qm base
git checkout -q -b feature/x
git mv scripts/deploy-old.sh scripts/deploy.sh
printf '{ "Mail": { "From": "x" } }\n' > src/appsettings.json
printf 'namespace A;\npublic class Keep { }\n' > src/Mail.cs
printf 'const k = 1;\n' > src/server.js
git add -A; git commit -qm change

echo "1. a renamed script"
out=$("$S/lv-docs-drift.sh" develop); rc=$?
assert_eq "drift: exit 1" "1" "$rc"
assert_has "the README line is reported, PLAN-SCOPED" "**Docs**: README.md:3 still mentions scripts/deploy-old.sh, removed in this plan ← PLAN-SCOPED" "$out"
assert_has "…and the basename" "still mentions deploy-old.sh" "$out"
assert_not "plans/ is not searched" "plans/PLN-001" "$out"
assert_not "CHANGELOG.md is not searched" "CHANGELOG.md" "$out"
assert_not "docs.drift.exclude is honoured" "notes/old.md" "$out"
assert_not "an identifier still in the code is not drift" "mentions Keep" "$out"

echo "2. keys, env vars, routes, types"
assert_has "a removed appsettings key" "docs/config.md:3 still mentions Mail:ApiBase" "$out"
assert_has "a removed env var" "still mentions MAILER_TOKEN" "$out"
assert_has "a removed public type" "still mentions LegacyMailer" "$out"
assert_has "a removed route template" "docs/config.md:4 still mentions /api/legacy-report" "$out"
assert_has "the verdict line" "DOCS_DRIFT=" "$out"
sed -i.bak 's/deploy-old/deploy/' README.md; rm -f README.md.bak
printf '# Config\n' > docs/config.md
git add -A; git commit -qm docs
out=$("$S/lv-docs-drift.sh" develop); rc=$?
assert_eq "docs fixed: clean, exit 0" "0|DOCS_DRIFT=clean" "$rc|$out"

echo "3. the cap"
for i in $(seq 1 25); do printf 'Line %s: see deploy-old.sh\n' "$i"; done > docs/many.md
git add -A; git commit -qm many
out=$("$S/lv-docs-drift.sh" develop)
assert_eq "20 lines and one summary" "21" "$(printf '%s\n' "$out" | grep -c '^\*\*Docs\*\*')"
assert_has "…the summary" "…and 5 more mention(s)" "$out"

echo "4. --tree"
out=$("$S/lv-docs-drift.sh" --tree); rc=$?
assert_eq "--tree: every backticked path exists, clean" "0|DOCS_DRIFT=clean" "$rc|$out"
printf '# x\nRun `tools/gone.sh`.\n' > docs/tree.md; git add -A; git commit -qm tree
out=$("$S/lv-docs-drift.sh" --tree); rc=$?
assert_eq "…a doc naming no tracked file: exit 1" "1" "$rc"
assert_has "…the missing script is named" "docs/tree.md:2 mentions tools/gone.sh" "$out"
assert_not "…an existing path is fine" "src/Keep.cs" "$out"
assert_has "verify runs it, every lane" "lv-docs-drift.sh develop" "$(grep -F 'lv-docs-drift.sh develop' "$REPO_ROOT/skills/lv-verify/SKILL.md")"

echo ""
echo "docs-drift: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
