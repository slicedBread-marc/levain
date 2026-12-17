#!/usr/bin/env bash
# check-shellcheck.sh — shellcheck over every tracked shell script, failing only
# on findings that are not in the committed baseline.
#
#   ./check-shellcheck.sh             exit 1 on any finding not in the baseline
#   ./check-shellcheck.sh --update    rewrite the baseline from the tree as it is
#
# The scripts are every tracked *.sh plus every tracked file whose first line is
# a sh/bash shebang, checked at `-S warning`.
#
# The baseline (shellcheck-baseline.txt) holds the findings accepted as they
# stand — mostly unused variables (SC2034) — one per line as
# `<file> TAB <code> TAB <the flagged line's text, trimmed>`. No line numbers:
# an edit above a finding moves it without making it new. A key that occurs
# twice in the tree has to occur twice in the baseline.
#
# Real faults are fixed, not baselined (the coordinator's LVI-099): a
# `producer | grep -q` under pipefail (SC2337), an unguarded `rm -rf "$v/..."`
# (SC2115), redirections in the wrong order (SC2069), and every error.
#
# The baseline records the shellcheck version it was built with. A different
# local version only warns: a new release can flag code nobody touched, and
# that should read as a version change, not as somebody's new finding. CI
# installs the recorded version.
#
# Exit 0 clean (baseline-only findings), 1 new findings, 2 cannot run.

set -uo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
BASELINE="$ROOT/shellcheck-baseline.txt"
UPDATE=false
case "${1:-}" in
  "") ;;
  --update) UPDATE=true ;;
  -h|--help) sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  *) echo "check-shellcheck: unknown option '$1'" >&2; exit 2 ;;
esac

command -v shellcheck >/dev/null 2>&1 || { echo "check-shellcheck: shellcheck is not installed" >&2; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "check-shellcheck: python3 is required" >&2; exit 2; }

version=$(shellcheck --version | sed -n 's/^version:[[:space:]]*//p')
cd "$ROOT" || exit 2

files=$(mktemp "${TMPDIR:-/tmp}/check-shellcheck.XXXXXX") || exit 2
found=$(mktemp "${TMPDIR:-/tmp}/check-shellcheck.XXXXXX") || exit 2
trap 'rm -f "$files" "$found" "$found.json" "$found.err"' EXIT

git ls-files -z | python3 -c '
import sys, re
shebang = re.compile(rb"^#!.*\b(ba|da|k)?sh\b")
for p in sys.stdin.buffer.read().split(b"\0"):
    if not p:
        continue
    if p.endswith(b".sh"):
        print(p.decode()); continue
    try:
        with open(p, "rb") as f:
            first = f.readline()
    except OSError:
        continue
    if shebang.match(first):
        print(p.decode())
' > "$files"

# shellcheck exits 1 whenever it finds anything; only its output matters here.
tr '\n' '\0' < "$files" | xargs -0 shellcheck -S warning -f json1 > "$found.json" 2>"$found.err"
rc=$?
if [ ! -s "$found.json" ]; then
  echo "check-shellcheck: shellcheck produced no report (exit $rc)" >&2
  cat "$found.err" >&2
  rm -f "$found.json" "$found.err"
  exit 2
fi

python3 - "$found.json" "$BASELINE" "$UPDATE" "$version" <<'PY'
import collections, json, sys
report, baseline_path, update, version = sys.argv[1], sys.argv[2], sys.argv[3] == "true", sys.argv[4]
comments = json.load(open(report))["comments"]
lines_of = {}
def text_of(path, line):
    if path not in lines_of:
        with open(path, encoding="utf-8", errors="replace") as f:
            lines_of[path] = f.read().split("\n")
    ls = lines_of[path]
    return ls[line - 1].strip() if 0 < line <= len(ls) else ""
found = []
for c in comments:
    key = "%s\tSC%d\t%s" % (c["file"], c["code"], text_of(c["file"], c["line"]))
    found.append((key, c))
if update:
    with open(baseline_path, "w") as f:
        f.write("# shellcheck %s\n" % version)
        f.write("# Accepted shellcheck -S warning findings: file<TAB>code<TAB>flagged line, trimmed.\n")
        f.write("# Rebuild with ./check-shellcheck.sh --update; never add a real fault here.\n")
        for k in sorted(k for k, _ in found):
            f.write(k + "\n")
    print("check-shellcheck: baseline rewritten, %d findings, shellcheck %s" % (len(found), version))
    sys.exit(0)
base = collections.Counter()
base_version = None
try:
    with open(baseline_path) as f:
        for raw in f:
            raw = raw.rstrip("\n")
            if raw.startswith("# shellcheck ") and base_version is None:
                base_version = raw[len("# shellcheck "):].strip()
            elif raw and not raw.startswith("#"):
                base[raw] += 1
except FileNotFoundError:
    print("check-shellcheck: no baseline at %s — every finding counts as new" % baseline_path, file=sys.stderr)
if base_version and base_version != version:
    print("check-shellcheck: WARNING — baseline built with shellcheck %s, this is %s; "
          "findings below may be the new version's, not new code" % (base_version, version), file=sys.stderr)
left = collections.Counter(base)
new = []
for key, c in found:
    if left[key] > 0:
        left[key] -= 1
    else:
        new.append(c)
stale = sum(left.values())
for c in new:
    print("%s:%d:%d: %s: %s [SC%d]" % (c["file"], c["line"], c["column"], c["level"], c["message"], c["code"]))
summary = "check-shellcheck: %d findings, %d in the baseline, %d new" % (len(found), len(found) - len(new), len(new))
if stale:
    summary += "; %d baseline entries no longer occur (./check-shellcheck.sh --update to drop them)" % stale
print(summary)
sys.exit(1 if new else 0)
PY
status=$?
rm -f "$found.json" "$found.err"
exit "$status"
