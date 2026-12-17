#!/usr/bin/env bash
# smoke.sh — install Levain into a fresh project and run its doctor, as a new
# user would: `install.sh --no-commit` into a `git init` project, then
# `scripts/lv-exec.sh lv-doctor.sh` there. The public workflow runs it on
# Ubuntu, macOS, and Windows (Git Bash and WSL).
#
#   tests/ci/smoke.sh [<scratch-dir>]
#
# Exit 0 when the install and every required doctor check pass.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCRATCH="${1:-${RUNNER_TEMP:-${TMPDIR:-/tmp}}}"
P="$SCRATCH/levain-smoke-$$"
mkdir -p "$P"
cd "$P"
git init -q
git config user.name "smoke" && git config user.email "smoke@example.invalid"
printf '# smoke\n' > README.md && git add README.md && git commit -qm init
echo "── install ──"
# The first run writes levain.yml from the template and stops, as it does for
# a new user; they set project_slug, and the second run installs.
LV_PACKS= bash "$ROOT/install.sh" --no-commit "$P" || true
sed 's/^project_slug: ""/project_slug: "smoke"/' levain.yml > levain.yml.tmp && mv levain.yml.tmp levain.yml
LV_PACKS= bash "$ROOT/install.sh" --no-commit "$P"
echo "── doctor ──"
scripts/lv-exec.sh lv-doctor.sh
