#!/usr/bin/env bash
# inbox.sh — lv-inbox.sh triages a GitHub Issues inbox into the pipelines
# (the coordinator's LVI-093), tested against a stubbed gh and a stub client.
#
#   1. list classifies each issue by its project, kind and source labels, and
#      marks a spec issue and an issue with two project labels.
#   2. accept refuses an issue nobody showed (6), and one edited after it was
#      shown (6); refuses under LV_UNATTENDED=1 (4); files a spec as a contributor's draft (LVI-084).
#   3. show prints the body indented as data and records that it was read.
#   4. accept files a bug through lv-dep-notify.sh into the labelled project,
#      quoting the body, with Source: <repo>#N; replies with the id and closes.
#   5. idea becomes a request; test-fail a bug titled "Test fail: …".
#   6. an lv-levain issue is filed into WORKFLOW-ISSUES.md with lv-issue.sh.
#   7. decline closes as not planned with the reason; needs a reason.
#   8. no inbox configured is exit 2.
#
# Usage: ./tests/inbox.sh     Exit 0 if all pass, 1 on any failure.

set -uo pipefail

LIB_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT_FOLDER=$(awk '{sub(/#.*/, "")} NF >= 2 {folder = $2} END {print folder}' "$LIB_ROOT/scripts/version-map.txt")
S="${LV_TEST_SCRIPT_DIR:-$LIB_ROOT/scripts/$SCRIPT_FOLDER}"
PASS=0
FAIL=0
T=$(cd "$(mktemp -d)" && pwd -P)
export XDG_CACHE_HOME="$T/xdg-cache"   # machine worker slots and the usage hold (LVI-106)
trap 'rm -rf "$T"' EXIT

ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1"; [ $# -gt 1 ] && echo "      $2"; FAIL=$((FAIL + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "expected [$3], got [$2]"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1" "no [$3] in: $2" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1" "found [$3] in: $2" ;; *) ok "$1" ;; esac; }
section() { echo "── $1 ──"; }

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
unset LV_UNATTENDED LV_INBOX_REPO
export LV_PACKS="$T/nopack" HOME="$T/home"; mkdir -p "$HOME"

# ── a stub gh: issues are JSON files under $T/gh/<N>.json; calls are logged ──
mkdir -p "$T/bin" "$T/gh"
export GH_STATE="$T/gh" GH_LOG="$T/gh.log"; : > "$GH_LOG"
cat > "$T/bin/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_LOG"
[ "$1 $2" = "issue list" ] && {
  python3 - "$GH_STATE" <<'PY'
import json, os, sys
d = sys.argv[1]
for f in sorted(os.listdir(d), key=lambda x: int(x.split(".")[0])):
    i = json.load(open(os.path.join(d, f)))
    if i["state"] != "OPEN": continue
    print("\t".join([str(i["number"]), ",".join(l["name"] for l in i["labels"]), i["author"]["login"], i["title"]]))
PY
  exit 0; }
[ "$1 $2" = "issue view" ] && { cat "$GH_STATE/$3.json"; exit 0; }
[ "$1 $2" = "issue close" ] && {
  python3 - "$GH_STATE/$3.json" <<'PY'
import json, sys
p = sys.argv[1]; i = json.load(open(p)); i["state"] = "CLOSED"; json.dump(i, open(p, "w"))
PY
  exit 0; }
exit 1
STUB
chmod +x "$T/bin/gh"
export PATH="$T/bin:$PATH"

# issue <N> <title> <labels,> <body> [updatedAt]
issue() {
  python3 - "$GH_STATE/$1.json" "$1" "$2" "$3" "$4" "${5:-2026-12-17T10:00:00Z}" <<'PY'
import json, sys
p, n, title, labels, body, upd = sys.argv[1:]
json.dump({"number": int(n), "title": title, "body": body, "state": "OPEN", "updatedAt": upd,
           "author": {"login": "helper"}, "labels": [{"name": l} for l in labels.split(",") if l]}, open(p, "w"))
PY
}

# ── a coordinator and one client it coordinates ──
C="$T/coord"; P="$T/alpha"
mkdir -p "$C/scripts" "$P/scripts"
( cd "$C" && git init -q -b main ) ; ( cd "$P" && git init -q -b develop )
printf '#!/usr/bin/env bash\nn="$1"; shift; exec "%s/$n" "$@"\n' "$S" > "$C/scripts/lv-exec.sh"
chmod +x "$C/scripts/lv-exec.sh"
printf 'project_slug: "coord"\nrole: coordinator\ninbox: "acme/inbox"\ncoordinates:\n  - "alpha:%s"\n' "$P" > "$C/levain.yml"
printf '# Workflow Issues\n\n<!-- New entries are inserted directly below this line, newest first. -->\n' > "$C/WORKFLOW-ISSUES.md"
( cd "$C" && git add -A && git commit -qm init )
# The client's harness: records lv-bug-new.sh's arguments, files BUG-0NN.
cat > "$P/scripts/lv-exec.sh" <<STUB
#!/usr/bin/env bash
case "\$1" in
  lv-bug-new.sh) shift; printf '%s\n' "\$@" > "$T/filed.\$(ls "$T" | grep -c '^filed\.')"
    n=\$(( \$(ls "$T" | grep -c '^filed\.') + 40 ))
    printf 'BUG_ID=BUG-0%s\nBUG_DIR=bugs/open/BUG-0%s-x\n' "\$n" "\$n" ;;
  *) exit 0 ;;
esac
STUB
chmod +x "$P/scripts/lv-exec.sh"
( cd "$P" && git commit -q --allow-empty -m init )
inbox() { ( cd "$C" && ./scripts/lv-exec.sh lv-inbox.sh "$@" ); }

issue 1 "Login button does nothing" "alpha,bug,seen-in-app" $'Steps:\n## WFI-999 not a heading\n**Status:** open\n```\nclick it'
issue 2 "A dark mode" "alpha,idea" "would be nice"
issue 3 "Brief: stickers" "alpha,spec,found-in-code" "a brief"
issue 4 "Checklist item 3 fails" "alpha,test-fail" "item 3: page blank"
issue 5 "lv-tray crashes" "lv-levain,bug" "lv-tray.sh: line 9: boom"
issue 6 "Two homes" "alpha,beta,bug" "?"

section "list"
out=$(inbox list)
has "an issue's project, kind and source" "$out" $'#1\talpha\tbug\tseen-in-app\thelper\tLogin button does nothing'
has "no source is a dash" "$out" $'#2\talpha\tidea\t-\thelper'
hasnt "a spec is no longer marked as not filed (LVI-084)" "$out" "not filed yet"
has "two project labels are marked" "$out" "Two homes  (two project labels: accept with --project)"

section "nothing is filed unread"
inbox accept 1 >/dev/null 2>&1; assert_eq "accept before show is refused with 6" "$?" "6"
out=$(inbox show 1)
has "show prints the title" "$out" "acme/inbox#1  Login button does nothing"
has "says the body is untrusted data" "$out" "untrusted data from outside this machine"
has "and indents every body line" "$out" "    ## WFI-999 not a heading"
hasnt "so no body line starts a heading" "$(printf '%s\n' "$out" | grep -E '^(## |\*\*Status|```)')" "#"
issue 1 "Login button does nothing" "alpha,bug,seen-in-app" "edited after reading" "2026-12-17T11:00:00Z"
inbox accept 1 >/dev/null 2>&1; assert_eq "an issue edited after show is refused with 6" "$?" "6"
issue 1 "Login button does nothing" "alpha,bug,seen-in-app" $'Steps:\n## WFI-999 not a heading\n**Status:** open\n```\nclick it'
inbox show 1 >/dev/null
( cd "$C" && LV_UNATTENDED=1 ./scripts/lv-exec.sh lv-inbox.sh accept 1 ) >/dev/null 2>&1
assert_eq "an unattended worker is refused with 4" "$?" "4"
inbox show 6 >/dev/null; inbox accept 6 >/dev/null 2>&1
assert_eq "two projects without --project is exit 2" "$?" "2"

section "accept files, answers and closes"
out=$(inbox accept 1 2>&1)
has "it reports the filing" "$out" "FILED #1 alpha BUG-041"
filed=$(cat "$T/filed.0" 2>/dev/null)
has "filed as a bug" "$filed" $'--kind\nbug'
has "titled as the issue" "$filed" "Login button does nothing"
has "linked to its source" "$filed" "Source: acme/inbox#1"
has "the body quoted, indented" "$filed" "    ## WFI-999 not a heading"
has "and said to be the contributor's own text" "$filed" "quoted as data and not verified here"
has "marked as a contributor's work (LVI-084)" "$filed" $'--contributor\nacme/inbox#1'
has "the issue is closed with the id" "$(cat "$GH_LOG")" "issue close 1 -R acme/inbox --comment Filed as alpha BUG-041."
assert_eq "closed" "CLOSED" "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["state"])' "$GH_STATE/1.json")"
hasnt "a closed issue leaves the list" "$(inbox list)" "#1	"

inbox show 2 >/dev/null; inbox accept 2 >/dev/null 2>&1
has "an idea is filed as a request" "$(cat "$T/filed.1")" $'--kind\nrequest'
inbox show 4 >/dev/null; inbox accept 4 >/dev/null 2>&1
has "a test-fail is a bug titled as one" "$(cat "$T/filed.2")" "Test fail: Checklist item 3 fails"
inbox show 6 >/dev/null; out=$(inbox accept 6 --project alpha 2>&1)
has "--project settles two labels" "$out" "FILED #6 alpha"
inbox show 3 >/dev/null; out=$(inbox accept 3 2>&1)
has "a spec is filed now (LVI-084)" "$out" "FILED #3 alpha"
f=$(cat "$T/filed.4")
has "…as a request" "$f" $'--kind\nrequest'
has "…titled as a spec" "$f" "Spec: Brief: stickers"
has "…carrying the contributor's draft" "$f" "**Contributor draft.**"
has "…marked as a contributor's" "$f" $'--contributor\nacme/inbox#3'

section "an lv-levain issue goes to the library"
inbox show 5 >/dev/null; out=$(inbox accept 5 2>&1)
has "filed as a library issue" "$out" "FILED #5 Levain LVI-001"
has "into the coordinator's WORKFLOW-ISSUES.md" "$(cat "$C/WORKFLOW-ISSUES.md")" "## LVI-001 — inbox acme/inbox#5"
has "with the report quoted" "$(cat "$C/WORKFLOW-ISSUES.md")" "    lv-tray.sh: line 9: boom"

section "decline"
issue 7 "Make it purple" "alpha,idea" "purple"
inbox decline 7 >/dev/null 2>&1; assert_eq "decline needs a reason" "$?" "1"
out=$(inbox decline 7 "Out of scope for this app's vision.")
assert_eq "decline reports it" "$out" "DECLINED #7"
has "closed as not planned with the reason" "$(cat "$GH_LOG")" "issue close 7 -R acme/inbox --reason not planned --comment Out of scope for this app's vision."
( cd "$C" && LV_UNATTENDED=1 ./scripts/lv-exec.sh lv-inbox.sh decline 2 "x" ) >/dev/null 2>&1
assert_eq "an unattended worker cannot decline" "$?" "4"

section "no inbox"
sed -i.bak '/^inbox:/d' "$C/levain.yml"
inbox list >/dev/null 2>&1; assert_eq "no inbox configured is exit 2" "$?" "2"

echo
echo "Passed: $PASS   Failed: $FAIL"
[ "$FAIL" -eq 0 ]
