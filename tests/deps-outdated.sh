#!/usr/bin/env bash
# deps-outdated.sh — the monthly dependency and runtime check (a client's LVI-086).
#
#   1. --due: once a month.
#   2. Stubbed dotnet + npm: patch/minor → one grouped Low bug listing package,
#      from and to; each major → its own Medium bug; runtime (TargetFramework,
#      engines.node, Dockerfile tag) only when a major behind the newest
#      supported release.
#   3. Dedupe: majors by title; the grouped bug skipped while last month's is open.
#   4. .levain/deps-ignore.txt: LVI-071's format, 90-day limit, expiry.
#   5. Lane: the grouped bug alone takes a standing trusted lane.
#   6. Wired into the daily scan.
#   7. Not re-filed (the coordinator's LVI-108): a NuGet major with builds only
#      for a newer .NET, a major closed as won't-fix, a held runtime — and the
#      newest usable release is offered instead.
#
# Usage: ./tests/deps-outdated.sh   Exit 0 if all pass, 1 on any failure.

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
assert_has() { if printf '%s' "$3" | grep -F -- "$2" >/dev/null; then ok "$1"; else bad "$1" "no [$2] in: $(printf '%s' "$3" | head -c 600)"; fi; }
assert_not() { if printf '%s' "$3" | grep -F -- "$2" >/dev/null; then bad "$1" "found [$2]"; else ok "$1"; fi; }
unset LV_UNATTENDED LV_ROLE

BIN="$TEST_DIR/bin"; mkdir -p "$BIN"
cat > "$BIN/dotnet" <<'STUB'
#!/usr/bin/env bash
cat <<'OUT'
Project `App` has the following updates to its packages
   [net8.0]:
   Top-level Package          Requested   Resolved   Latest
   > Serilog                  3.1.0       3.1.0      3.1.1
   > Dapper                   2.0.123     2.0.123    2.1.35
   > Newtonsoft.Json          12.0.3      12.0.3     13.0.3
   > Polly                    7.2.4       7.2.4      8.4.0
   > In.House                 1.0.0       1.0.0      Not found at the sources
OUT
STUB
cat > "$BIN/npm" <<'STUB'
#!/usr/bin/env bash
echo '{ "left-pad": { "current": "1.1.0", "wanted": "1.1.0", "latest": "1.3.0" }, "react": { "current": "17.0.2", "wanted": "17.0.2", "latest": "19.0.0" } }'
STUB
chmod +x "$BIN"/*
export PATH="$BIN:$PATH" LV_DEPS_LATEST_DOTNET=10 LV_DEPS_LATEST_NODE=24
# No network, and never the operator's own machine-wide config.
export LV_DEPS_NUGET_URL="file://$TEST_DIR/nuget" LV_OPERATOR_CONFIG="$TEST_DIR/operator.yml"

C="$TEST_DIR/client"; git init -q -b develop "$C"; cd "$C" || exit 1
git config user.email t@t; git config user.name "Op Erator"
printf 'project_slug: "dd"\nprojectProfile:\n  tier: pre-launch\nlane:\n  default: trusted\n  set_by: Op Erator\n  set_on: 2026-12-01\n' > levain.yml
mkdir -p plans bugs/open bugs/triaged bugs/closed src .levain
printf '.claude/orchestrator/\n' > .gitignore
printf '# Plan Registry\n\n| ID | Slug | State | Priority | Branch | Updated | WF | Tags | Deps |\n|-|-|-|-|-|-|-|-|-|\n\n<!-- Counter: 9 -->\n' > plans/REGISTRY.md
printf 'Microsoft Visual Studio Solution File\n' > App.sln
printf '<Project><PropertyGroup><TargetFramework>net8.0</TargetFramework></PropertyGroup></Project>\n' > src/App.csproj
printf '{ "name": "x", "engines": { "node": ">=22" } }\n' > package.json
printf 'FROM mcr.microsoft.com/dotnet/aspnet:8.0 AS base\nFROM node:23-alpine\n' > Dockerfile
printf 'Serilog 2027-01-30 waiting on a sink\nPolly 2026-11-01 expired\nleft-pad 2099-01-01 too far out\n' > .levain/deps-ignore.txt
git add -A; git commit -qm init
D="$S/lv-deps-outdated.sh"
titles() { grep -h '^# ' bugs/open/*/bug.md 2>/dev/null | sed 's/^# //' | sort; }
field() { grep -l -xF "# $1" bugs/open/*/bug.md | head -1 | xargs grep -h "^> \*\*$2:\*\*" | sed "s/^> \*\*$2:\*\* //"; }

echo "1. --due"
LV_DEPS_TODAY=2027-01-01 "$D" --due >/dev/null; assert_eq "a month not yet run: due" "0" "$?"

echo "2. a run"
out=$(LV_DEPS_TODAY=2027-01-01 "$D"); rc=$?
assert_eq "exit 0" "0" "$rc"
assert_has "the receipt" "DEPS_OUTDATED=2 grouped, 3 major, 2 runtime; 6 filed" "$out"
T=$(titles)
assert_has "one grouped bug" "deps: monthly update 2027-01" "$T"
g=$(grep -l -xF "# deps: monthly update 2027-01" bugs/open/*/bug.md)
assert_has "…listing package, from, to" "- Dapper 2.0.123 → 2.1.35" "$(cat "$g")"
assert_has "…npm's too" "- left-pad 1.1.0 → 1.3.0" "$(cat "$g")"
assert_not "…an ignored package is left out" "Serilog" "$(cat "$g")"
assert_not "…and one no source knows is no update (a client's LVI-021)" "In.House" "$(cat "$g")$T"
assert_eq "…Low, agent:deps" "Low|agent:deps" "$(field 'deps: monthly update 2027-01' Severity)|$(field 'deps: monthly update 2027-01' Source)"
assert_has "a major gets its own bug" "deps: Newtonsoft.Json 12.0.3→13.0.3 major" "$T"
assert_has "…an expired ignore stops ignoring" "deps: Polly 7.2.4→8.4.0 major" "$T"
assert_has "…npm majors too" "deps: react 17.0.2→19.0.0 major" "$T"
assert_eq "…Medium" "Medium" "$(field 'deps: react 17.0.2→19.0.0 major' Severity)"
assert_has "runtime: net8 is behind 10" "deps: .NET 8→10 major" "$T"
assert_has "runtime: engines.node 22 (lowest of it and node:23) is behind 24" "deps: Node 22→24 major" "$T"
assert_eq "--due: not again this month" "1" "$(LV_DEPS_TODAY=2027-01-15 "$D" --due >/dev/null; echo $?)"

echo "5. lane"
assert_has "the grouped bug takes the standing trusted lane" "express, trusted" "$(field 'deps: monthly update 2027-01' Lane)"
assert_eq "a major never does" "" "$(field 'deps: react 17.0.2→19.0.0 major' Lane)"

echo "3. dedupe"
out=$(LV_DEPS_TODAY=2027-02-01 "$D")
assert_has "last month's grouped bug still open: skipped" "0 filed" "$out"
assert_has "…with an event" "monthly update skipped: last month's (2027-01) grouped bug is still open" "$(cat .claude/orchestrator/events.log)"
assert_eq "majors not filed twice" "1" "$(titles | grep -c 'deps: react')"
mkdir -p bugs/closed; mv "$(dirname "$g")" bugs/closed/
out=$(LV_DEPS_TODAY=2027-03-01 "$D")
assert_has "closed: the next month's grouped bug is filed" "deps: monthly update 2027-03" "$(titles)"

echo "4. ignores"
printf 'runtime:dotnet 2027-03-20 holding on 8\nNoExpiry\n' > .levain/deps-ignore.txt
rm -rf bugs/open/*
out=$(LV_DEPS_TODAY=2027-03-02 "$D")
assert_not "runtime:dotnet ignores the runtime" "deps: .NET" "$(titles)"
assert_has "an entry without an expiry is invalid" "deps-ignore 'NoExpiry' has no expiry" "$(cat .claude/orchestrator/events.log)"
assert_has "too far out is invalid" "deps-ignore 'left-pad' expires 2099-01-01, more than 90 days out" "$(cat .claude/orchestrator/events.log)"
out=$(LV_DEPS_TODAY=2027-04-01 "$D")
assert_has "an expired runtime ignore stops ignoring" "deps: .NET 8→10 major" "$(titles)"

printf 'runtime:node 2027-06-01 later\n' > .levain/deps-ignore.txt; rm -rf bugs/open/*
LV_DEPS_LATEST_DOTNET=8 LV_DEPS_TODAY=2027-05-01 "$D" >/dev/null
assert_not "current runtime: nothing filed" "deps: .NET" "$(titles)"

echo "7. postponed majors (LVI-108)"
nuget() {   # nuget <pkg> <version> <group tfm>... — a nuspec, and the version in the index
  local id v d g; id=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]'); v="$2"; d="$TEST_DIR/nuget/$id"; shift 2
  mkdir -p "$d/$v"; echo "$v" >> "$d/versions"
  { echo '<package><metadata><dependencies>'; for g in "$@"; do echo "<group targetFramework=\"$g\" />"; done; echo '</dependencies></metadata></package>'; } > "$d/$v/$id.nuspec"
  printf '{"versions":[%s]}' "$(sed 's/.*/"&"/' "$d/versions" | paste -sd, -)" > "$d/index.json"
}
nuget Ef.Only 10.0.12 net10.0; nuget Ef.Only 10.0.17 net10.0; nuget Ef.Only 11.0.0-rc.1 net10.0; nuget Ef.Only 11.0.1 net11.0
nuget Bcl.Both 11.0.1 net10.0 net11.0 .NETStandard2.0
nuget Jump.Two 10.1.0 net8.0; nuget Jump.Two 11.0.1 net11.0
nuget Std.Old 11.0.1 .NETStandard2.0
nuget Cbor.Declined 10.0.17 net10.0; nuget Cbor.Declined 11.0.2 net10.0
cat > "$BIN/dotnet" <<'STUB'
#!/usr/bin/env bash
cat <<OUT
   [net${STUB_NET:-10}.0]:
   > Ef.Only          10.0.12   10.0.12   11.0.1
   > Bcl.Both         10.0.16   10.0.16   11.0.1
   > Jump.Two         9.0.0     9.0.0     11.0.1
   > Std.Old          10.0.0    10.0.0    11.0.1
   > Cbor.Declined    10.0.16   10.0.16   11.0.2
   > Private.Feed     1.0.0     1.0.0     2.0.0
OUT
STUB
tfm() { printf '<Project><PropertyGroup><TargetFramework>net%s.0</TargetFramework></PropertyGroup></Project>\n' "$1" > src/App.csproj; printf 'FROM mcr.microsoft.com/dotnet/aspnet:%s.0\n' "$1" > Dockerfile; git add -A; git commit -qm "net$1"; }
closed() {   # closed <NNN> <title> <note>
  mkdir -p "bugs/closed/BUG-$1-x"; printf '# %s\n\n> **Status:** Closed\n\n## Notes\n%s\n' "$2" "$3" > "bugs/closed/BUG-$1-x/bug.md"
}
closed 801 "deps: Cbor.Declined 10.0.15→11.0.1 major" "Closed as won't-fix: postponed — closed by decision, not fixed"
closed 802 "deps: Std.Old 10.0.0→11.0.1 major" "Fixed by plan: PLN-009-std"
rm -rf bugs/open/* .levain/deps-ignore.txt package.json; tfm 10
export LV_DEPS_LATEST_DOTNET=11
out=$(LV_DEPS_TODAY=2027-06-01 "$D"); T=$(titles); E=$(cat .claude/orchestrator/events.log)
assert_has "the receipt counts what was held" "DEPS_OUTDATED=2 grouped, 4 major, 1 runtime; 6 filed; 3 held" "$out"
assert_not "a net11.0-only major is not filed on net10.0" "Ef.Only" "$T"
assert_has "…with an event" "Ef.Only 10.0.12→11.0.1 not filed: no build for .NET 10; 10.0.17 offered instead" "$E"
g=$(grep -l -xF "# deps: monthly update 2027-06" bugs/open/*/bug.md)
assert_has "…its own line's newest stable patch is grouped instead" "- Ef.Only 10.0.12 → 10.0.17" "$(cat "$g")"
assert_has "a major that still ships net10.0 is filed" "deps: Bcl.Both 10.0.16→11.0.1 major" "$T"
assert_has "a netstandard-only major is filed" "deps: Std.Old 10.0.0→11.0.1 major" "$T"
assert_has "an older major that fits is filed instead" "deps: Jump.Two 9.0.0→10.1.0 major" "$T"
assert_has "a package the feed does not know is filed" "deps: Private.Feed 1.0.0→2.0.0 major" "$T"
assert_not "a major closed as won't-fix is not filed, whatever its patch" "Cbor.Declined" "$T"
assert_has "…its patches still are" "- Cbor.Declined 10.0.16 → 10.0.17" "$(cat "$g")"
assert_has "no hold: the runtime is filed" "deps: .NET 10→11 major" "$T"

rm -rf bugs/open/*; closed 803 "deps: .NET 10→11 major" "Closed as won't-fix: postponed — closed by decision, not fixed"
LV_DEPS_TODAY=2027-07-01 "$D" >/dev/null
assert_not "a runtime closed as won't-fix is not filed" "deps: .NET" "$(titles)"
LV_DEPS_LATEST_DOTNET=12 LV_DEPS_TODAY=2027-08-01 "$D" >/dev/null
assert_has "…the next runtime major is" "deps: .NET 10→12 major" "$(titles)"

rm -rf bugs/open/* bugs/closed/BUG-803-x; printf 'deps:\n  hold_runtime: "dotnet:10"\n' > "$LV_OPERATOR_CONFIG"
LV_DEPS_LATEST_DOTNET=12 LV_DEPS_TODAY=2027-09-01 "$D" >/dev/null
assert_not "the operator's hold covers every project on that runtime" "deps: .NET" "$(titles)"
assert_has "…with an event" ".NET 10→12 not filed: held by deps.hold_runtime" "$(cat .claude/orchestrator/events.log)"
cp levain.yml "$TEST_DIR/levain.bak"; printf 'deps:\n  hold_runtime: none\n' >> levain.yml
LV_DEPS_TODAY=2027-10-01 "$D" >/dev/null
assert_has "a project opts out with none" "deps: .NET 10→11 major" "$(titles)"
cp "$TEST_DIR/levain.bak" levain.yml

rm -rf bugs/open/*; tfm 11
STUB_NET=11 LV_DEPS_LATEST_DOTNET=12 LV_DEPS_TODAY=2027-11-01 "$D" >/dev/null; T=$(titles)
assert_has "a project on 11 is not held by dotnet:10" "deps: .NET 11→12 major" "$T"
assert_has "…and gets the net11.0-only major" "deps: Ef.Only 10.0.12→11.0.1 major" "$T"

echo "6. wiring"
assert_has "the daily scan runs it monthly" "lv-deps-outdated.sh" "$(grep -F 'lv-deps-outdated.sh' "$S/lv-security-daily.sh")"

echo ""
echo "deps-outdated: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
