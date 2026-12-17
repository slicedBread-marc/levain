#!/usr/bin/env bash
# lv-wait-healthy.sh
# Derives the feature port from the current branch name and waits for
# the health endpoint to respond (max 20 seconds).
# Exit 0 on success, 1 on timeout.
#
#   lv-wait-healthy.sh --url <url> [--timeout <seconds>]
#     waits for <url> to answer 2xx instead, polling every 5 seconds, for at
#     most --timeout seconds (default 300). lv-post-deploy.sh uses it against
#     production_url + health_path after a push to main (a client's LVI-076).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

if [ "${1:-}" = "--url" ]; then
  url="${2:?--url requires a URL}"; timeout=300
  [ "${3:-}" = "--timeout" ] && timeout="${4:?--timeout requires seconds}"
  interval="${LV_HEALTH_INTERVAL:-5}"
  deadline=$(( $(date +%s) + timeout ))
  while :; do
    if curl -fsS -o /dev/null --max-time 10 "$url" 2>/dev/null; then
      echo "✓ healthy: $url"
      exit 0
    fi
    [ "$(date +%s)" -lt "$deadline" ] || break
    sleep "$interval"
  done
  echo "✗ not healthy within ${timeout}s: $url" >&2
  exit 1
fi

# Derive plan folder from current branch (feature/PLN-NNN-name → PLN-NNN-name)
BRANCH=$(git branch --show-current)
PLAN_FOLDER=$(echo "$BRANCH" | sed 's|feature/||')

eval "$("$SCRIPT_DIR/lv-plan-port.sh" "$PLAN_FOLDER")"

for i in $(seq 1 20); do
  if curl -s "http://localhost:$FEATURE_PORT/health" > /dev/null 2>&1; then
    echo "✓ App is ready at http://localhost:$FEATURE_PORT"
    exit 0
  fi
  sleep 1
done

echo "✗ App failed to start within 20 seconds" >&2
exit 1
