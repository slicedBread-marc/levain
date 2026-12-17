#!/usr/bin/env bash
# error-signatures.sh — new production errors after a deploy are noticed by the
# pipeline (a client's LVI-083).
#
#   1. lv-error-signatures.sh over fixture .NET and Node logs: exception type +
#      first frame in the namespace, 5xx status + route template, normalised
#      generic lines; a token-like string never reaches the output.
#   2. lv-post-deploy-logs.sh: not configured; --baseline; --watch files one bug
#      per new signature (High for 5xx), --regresses the single plan, never the
#      baseline's, never raw text; ≥20 occurrences open deploy-health; --daily
#      dedupes against open bugs.
#
# Usage: ./tests/error-signatures.sh   Exit 0 if all pass, 1 on any failure.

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
unset LV_UNATTENDED LV_ROLE LV_ARTIFACT

C="$TEST_DIR/client"; git init -q -b develop "$C"; cd "$C" || exit 1
git config user.email t@t; git config user.name t
printf 'project_slug: "es"\nnamespace_convention: "Acme.Shop"\n' > levain.yml
mkdir -p plans/PLN-007-orders bugs/open; printf '.claude/\n' > .gitignore
{
  printf '# Plan Registry\n\n| ID | Slug | State | Priority | Branch | Updated | WF | Tags | Deps |\n|-|-|-|-|-|-|-|-|-|\n'
  printf '| PLN-007 | orders | complete | — | — | 2026-12-01 | 16.90.0 | — | — |\n'
  printf '\n<!-- Counter: 9 -->\n'
} > plans/REGISTRY.md
printf '# Orders\n' > plans/PLN-007-orders/plan.md
git add -A; git commit -qm init

# Split so the source holds no key-shaped literal: a public push is refused on one (push protection).
TOKEN="sk_live_""9fQ2xLmP7rT4vW8zY1bN3cD5"
cat > "$TEST_DIR/dotnet.log" <<EOF
2026-12-17T10:00:00Z info: Microsoft.Hosting.Lifetime[0] Application started
2026-12-17T10:00:01Z fail: Microsoft.AspNetCore.Diagnostics.ExceptionHandlerMiddleware[1]
      An unhandled exception has occurred while executing the request.
      System.InvalidOperationException: Sequence contains no elements for user marc@example.com
         at System.Linq.ThrowHelper.ThrowNoElementsException()
         at Acme.Shop.Orders.OrderService.Load(Int32 id) in /src/Orders/OrderService.cs:line 42
         at Acme.Shop.Web.OrdersController.Get(Int32 id)
2026-12-17T10:00:02Z fail: Microsoft.AspNetCore.Diagnostics.ExceptionHandlerMiddleware[1]
      System.InvalidOperationException: Sequence contains no elements for user other@example.com
         at System.Linq.ThrowHelper.ThrowNoElementsException()
         at Acme.Shop.Orders.OrderService.Load(Int32 id) in /src/Orders/OrderService.cs:line 42
2026-12-17T10:00:03Z HTTP GET /orders/1234?x=1 responded 500 in 12ms
2026-12-17T10:00:04Z HTTP GET /orders/99 responded 500 in 10ms
2026-12-17T10:00:05Z HTTP GET /health responded 200 in 1ms
2026-12-17T10:00:06Z warn: Error: upstream timed out after 3000ms Authorization: Bearer $TOKEN request 7f3a9b2c4d
2026-12-17T10:00:07Z Unhandled exception. System.NullReferenceException: Object reference not set
   at Acme.Shop.Cart.CartService.Total() in /src/Cart/CartService.cs:line 9
EOF
cat > "$TEST_DIR/node.log" <<EOF
TypeError: Cannot read properties of undefined (reading 'name')
    at getUser (/app/src/users.js:10:5)
    at Layer.handle (/app/node_modules/express/lib/router/layer.js:95:5)
POST /api/session 502 14.2 ms - 21
Error: connect ECONNREFUSED 10.0.0.1:5432 api_key=$TOKEN
EOF

echo "1. lv-error-signatures.sh"
out=$("$S/lv-error-signatures.sh" < "$TEST_DIR/dotnet.log")
assert_has ".NET: exception type + first frame in the namespace, counted" "	exception	System.InvalidOperationException	Acme.Shop.Orders.OrderService.Load	2" "$out"
assert_has "…an unhandled exception the same way" "	exception	System.NullReferenceException	Acme.Shop.Cart.CartService.Total	1" "$out"
assert_has "5xx: status + route template, query dropped" "	http	500	GET /orders/{id}	2" "$out"
assert_has "generic Error: lines are normalised" "	generic	error	<ts> warn: Error: upstream timed out after <n>ms Authorization: <redacted>" "$out"
assert_not "the token never reaches the output" "$TOKEN" "$out"
assert_not "…nor an email" "@example.com" "$out"
assert_not "…nor the exception's message" "Sequence contains" "$out"
assert_eq "the signature is sha1 of kind|type|frame" \
  "$(printf 'exception|System.InvalidOperationException|Acme.Shop.Orders.OrderService.Load' | shasum | cut -d' ' -f1)" \
  "$(printf '%s\n' "$out" | grep OrderService | cut -f1)"
out=$("$S/lv-error-signatures.sh" < "$TEST_DIR/node.log")
assert_has "Node: the first frame outside node_modules" "	exception	TypeError	getUser app/src/users.js	1" "$out"
assert_has "…a 5xx access-log line" "	http	502	POST /api/session	1" "$out"
assert_not "…and the token is gone here too" "$TOKEN" "$out"

echo "2. lv-post-deploy-logs.sh"
out=$("$S/lv-post-deploy-logs.sh" --watch)
assert_has "no command: not configured, no failure" "post-deploy logs: not configured" "$out"
# The "production" log: what the command prints depends on a phase file.
cat > "$TEST_DIR/logs.sh" <<EOF
#!/usr/bin/env bash
cat "$TEST_DIR/phase-\$(cat "$TEST_DIR/phase")"
echo "since=\$LV_SINCE" >> "$TEST_DIR/since.log"
EOF
chmod +x "$TEST_DIR/logs.sh"
printf 'project_slug: "es"\nnamespace_convention: "Acme.Shop"\npost_deploy_logs_command: "%s"\nproduction_logs_url: "https://logs.example/app"\n' "$TEST_DIR/logs.sh" > levain.yml
grep -A4 'Unhandled exception' "$TEST_DIR/dotnet.log" > "$TEST_DIR/phase-before"
cat "$TEST_DIR/dotnet.log" > "$TEST_DIR/phase-after"
echo before > "$TEST_DIR/phase"
assert_has "--baseline records what production already throws" "POSTDEPLOY_LOGS=baseline 1" "$("$S/lv-post-deploy-logs.sh" --baseline)"
assert_has "…over 60 minutes" "since=60" "$(cat "$TEST_DIR/since.log")"
echo after > "$TEST_DIR/phase"
out=$(LV_PDL_POLL=0 LV_PDL_MINUTES=0 "$S/lv-post-deploy-logs.sh" --watch --plans "PLN-007")
assert_has "--watch files the new signatures, not the baseline's" "POSTDEPLOY_LOGS=3 new, 3 filed" "$out"
bugs=$(cat bugs/open/*/bug.md)
assert_has "a 5xx bug, High" "# error: HTTP 500 GET /orders/{id}" "$bugs"
assert_has "an exception bug" "# error: System.InvalidOperationException at Acme.Shop.Orders.OrderService.Load" "$bugs"
assert_not "the baseline's signature is not filed" "NullReferenceException" "$bugs"
assert_has "…regressing the one plan the release carried" "> **Regresses:** PLN-007" "$bugs"
assert_has "…from agent:post-deploy" "agent:post-deploy" "$bugs"
assert_has "…with production_logs_url" "https://logs.example/app" "$bugs"
assert_not "no raw log text is filed" "$TOKEN" "$bugs"
assert_not "…nor an email" "@example.com" "$bugs"
st=$(cat .claude/orchestrator/state/error-signatures)
assert_not "state keeps no raw text either" "Sequence contains" "$st"
assert_eq "…one line per signature" "3" "$(grep -c . .claude/orchestrator/state/error-signatures)"
n=$(ls -d bugs/open/* | wc -l | tr -d ' ')
LV_PDL_POLL=0 LV_PDL_MINUTES=0 "$S/lv-post-deploy-logs.sh" --watch --plans "PLN-007" >/dev/null
assert_eq "a signature already in state is not filed again" "$n" "$(ls -d bugs/open/* | wc -l | tr -d ' ')"
for i in $(seq 1 21); do printf '2026-12-17T11:00:%02dZ HTTP POST /checkout responded 503 in 9ms\n' "$i"; done > "$TEST_DIR/phase-storm"
echo storm > "$TEST_DIR/phase"
out=$(LV_PDL_POLL=0 LV_PDL_MINUTES=0 "$S/lv-post-deploy-logs.sh" --watch --plans "PLN-007")
assert_has "≥20 occurrences of new signatures open deploy-health" "deploy-health gate opened" "$out"
assert_has "…on the batch's first plan" "deploy-health" "$(cat .claude/orchestrator/gates/PLN-007.gate 2>/dev/null)"
printf '2026-12-17T12:00:00Z Unhandled exception. System.TimeoutException: x\n   at Acme.Shop.Pay.Gateway.Charge()\n' > "$TEST_DIR/phase-daily"
echo daily > "$TEST_DIR/phase"; : > "$TEST_DIR/since.log"
out=$("$S/lv-post-deploy-logs.sh" --daily)
assert_has "--daily reads 24 hours" "since=1440" "$(cat "$TEST_DIR/since.log")"
assert_has "…and files what is new" "daily: 1 new, 1 filed" "$out"
assert_has "…with no plan to blame: unknown" "> **Regresses:** unknown" "$(grep -l TimeoutException bugs/open/*/bug.md | xargs cat)"
rm -f .claude/orchestrator/state/error-signatures
out=$("$S/lv-post-deploy-logs.sh" --daily)
assert_has "deduped by signature against open bugs" "daily: 1 new, 0 filed" "$out"
assert_has "the daily tick runs it" "lv-post-deploy-logs.sh --daily" "$(cat "$S/lv-security-daily.sh")"
assert_has "lv-post-deploy.sh starts the watch" "lv-post-deploy-logs.sh\" --watch --detach" "$(cat "$S/lv-post-deploy.sh")"

echo ""
echo "error-signatures: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
