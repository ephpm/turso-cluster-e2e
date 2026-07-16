#!/usr/bin/env bash
# Kill the primary, verify writes continue on the new primary, and time
# the failover window. Mode-agnostic.
#
# Usage: scripts/failover.sh [mode]
set -euo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
NET=cluster-e2e-net
MODE="${1:-unknown}"

# shellcheck disable=SC1091
source "$HERE/scripts/lib-wp.sh"

# Lowest-ordinal wins → node-a. Verify from logs before running:
#     podman logs ephpm-a 2>&1 | grep -Ei 'elected role|primary'
echo "==> Assuming ephpm-a is primary (lowest-ordinal node_id wins)."

echo "==> Killing ephpm-a..."
t0=$(date +%s%N)
podman kill ephpm-a >/dev/null

echo "==> Polling node-b until it accepts a write..."
window_ms=-1
wp_cli config set DB_HOST 'ephpm-b:3306' --type=constant >/dev/null 2>&1 || true
for i in $(seq 1 240); do
    if wp_cli post create --post_status=publish --post_title="post-failover-$$-$i" --porcelain >/dev/null 2>&1; then
        t1=$(date +%s%N)
        window_ms=$(( (t1 - t0) / 1000000 ))
        echo "  node-b accepted a write ~${window_ms}ms after kill"
        break
    fi
    sleep 0.5
done

echo
echo "==> Restarting node-a to test rejoin..."
podman start ephpm-a >/dev/null

echo "==> Waiting for the post-failover row to appear via ex-primary..."
catchup_ms=-1
t2=$(date +%s%N)
wp_cli config set DB_HOST 'ephpm-a:3306' --type=constant >/dev/null 2>&1 || true
for i in $(seq 1 120); do
    if wp_cli post list --field=post_title --posts_per_page=50 2>/dev/null | grep -q "post-failover-$$"; then
        t3=$(date +%s%N)
        catchup_ms=$(( (t3 - t2) / 1000000 ))
        echo "  ex-primary caught up ~${catchup_ms}ms after restart"
        break
    fi
    sleep 1
done

echo
echo "FAILOVER mode=$MODE promotion_ms=$window_ms rejoin_catchup_ms=$catchup_ms"
