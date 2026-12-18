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
        # The guard, alone or narrowed further (`guard && <condition>`).
        if job.get("if") != guard and not str(job.get("if", "")).startswith(guard + " && "):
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

# pr.yml's two own checks (the coordinator's LVI-100).
SC="$LIB_ROOT/.github/scripts/skills-check.sh"
if [ -x "$SC" ]; then
  T=$(cd "$(mktemp -d)" && pwd -P); trap 'rm -rf "$T"' EXIT
  "$SC" "$LIB_ROOT"/skills/*/SKILL.md >/dev/null && ok "skills-check passes every skill in the library" || bad "skills-check passes every skill in the library" "$("$SC" "$LIB_ROOT"/skills/*/SKILL.md | grep FAIL)"
  mkdir -p "$T/lv-zz"; printf -- '---\nname: lv-zz\ndescription: x\n---\nbody\n' > "$T/lv-zz/SKILL.md"
  out=$("$SC" "$T/lv-zz/SKILL.md"); rc=$?
  [ "$rc" -ne 0 ] && case "$out" in *"no **\`help\`"*) true ;; *) false ;; esac && ok "and fails one with no help line, saying so" || bad "and fails one with no help line" "$out"
  printf -- '---\nname: lv-other\ndescription: x\n---\n' > "$T/lv-zz/SKILL.md"
  out=$("$SC" "$T/lv-zz/SKILL.md")
  case "$out" in *"is not its folder"*) ok "and one whose name is not its folder" ;; *) bad "and one whose name is not its folder" "$out" ;; esac
  L="$LIB_ROOT/.github/pr-denylist.txt"
  # Built from pieces, so this file holds no home path itself.
  u=Users; printf 'see /%s/someone/notes\n' "$u" > "$T/hit"; printf 'fine: /usr/local/bin, /home/runner/work, /%s/Shared/x\n' "$u" > "$T/clean"
  ( cd "$LIB_ROOT" && LV_DENYLIST="$L" ./check-denylist.sh --require-list --text "$T/hit" >/dev/null 2>&1 ); [ $? -eq 1 ] && ok "the PR denylist catches a home path" || bad "the PR denylist catches a home path"
  ( cd "$LIB_ROOT" && LV_DENYLIST="$L" ./check-denylist.sh --require-list --text "$T/clean" >/dev/null 2>&1 ) && ok "and passes a runner's paths" || bad "and passes a runner's paths"
fi

echo
echo "Passed: $PASS   Failed: $FAIL"
[ "$FAIL" -eq 0 ]
