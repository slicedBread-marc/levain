#!/usr/bin/env bash
# workflows.sh — the public repository's GitHub Actions workflows keep their
# rules (the coordinator's LVI-090, LVI-100, LVI-102):
#   - every job carries the guard `if: github.repository == 'slicedBread-marc/levain'`,
#     so nothing runs in the private library, whose minutes are shared;
#   - no pull_request_target trigger, and no secret other than the token;
#   - every action is pinned by a full commit SHA, with its version in a comment;
#   - every step's first job in ci/suite/pr asserts no real claude is installed.
#
# Usage: ./tests/workflows.sh     Exit 0 if all pass, 1 on any failure.
set -uo pipefail
LIB_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
W="$LIB_ROOT/.github/workflows"
PASS=0; FAIL=0
ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }

ls "$W"/*.yml >/dev/null 2>&1 || { echo "  skip: no workflows"; exit 0; }

# Pinning and triggers are read line by line, so they need nothing installed.
unpinned=$(grep -nE '^\s*(-\s*)?uses:\s*[^.[:space:]]' "$W"/*.yml | grep -vE 'uses:\s*[^@ ]+@[0-9a-f]{40}\s+#\s*v[0-9]' || true)
[ -z "$unpinned" ] && ok "every action is pinned by a full SHA, with its version" || bad "every action is pinned by a full SHA, with its version" "$unpinned"
grep -nE '^\s*[^#[:space:]].*pull_request_target' "$W"/*.yml >/dev/null && bad "no pull_request_target" || ok "no pull_request_target"
secrets=$(grep -nE '^\s*[^#[:space:]].*secrets\.' "$W"/*.yml | grep -v 'secrets.GITHUB_TOKEN' || true)
[ -z "$secrets" ] && ok "no secret but the token" || bad "no secret but the token" "$secrets"

if ! python3 -c 'import yaml' 2>/dev/null; then
  echo "  skip: the per-job checks need PyYAML (python3 -c 'import yaml' failed)"
else
  out=$(python3 - "$W" <<'PY'
import os, sys, yaml
d = sys.argv[1]
guard = "github.repository == 'slicedBread-marc/levain'"
for f in sorted(os.listdir(d)):
    if not f.endswith(".yml"): continue
    wf = yaml.safe_load(open(os.path.join(d, f)))
    for name, job in (wf.get("jobs") or {}).items():
        if job.get("if") != guard:
            print("noguard %s:%s" % (f, name))
        steps = job.get("steps") or []
        if f in ("ci.yml", "suite.yml", "pr.yml") and steps:
            first = (steps[0].get("run") or "")
            if "command -v claude" not in first:
                print("noclaude %s:%s" % (f, name))
PY
)
  noguard=$(printf '%s\n' "$out" | grep '^noguard' || true)
  [ -z "$noguard" ] && ok "every job carries the repository guard" || bad "every job carries the repository guard" "$noguard"
  noclaude=$(printf '%s\n' "$out" | grep '^noclaude' || true)
  [ -z "$noclaude" ] && ok "every suite and smoke job first asserts no real claude" || bad "every suite and smoke job first asserts no real claude" "$noclaude"
fi

echo
echo "Passed: $PASS   Failed: $FAIL"
[ "$FAIL" -eq 0 ]
