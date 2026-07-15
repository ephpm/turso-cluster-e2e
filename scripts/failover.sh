#!/usr/bin/env bash
# Kill the primary, verify writes continue on the new primary, and time
# the failover window.
set -euo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
NET=cluster-e2e-net

# ePHPm exposes /_ephpm/health for liveness but has no HTTP endpoint
# for the elected sqlite primary today (KV inspection would need the
# RESP2 protocol via the KV socket). For the demo, we assume node-a
# is primary because its cluster.node_id sorts first alphabetically and
# lowest-ordinal-wins is the election policy (see
# ephpm-cluster/src/sqlite_election.rs). Verify from logs:
#     podman logs ephpm-a 2>&1 | grep -i 'elected role'
echo "==> Assuming ephpm-a is primary (lowest-ordinal node_id wins)."

echo "==> Killing ephpm-a (assumed primary)..."
t0=$(date +%s%N)
podman kill ephpm-a

echo "==> Polling node-b until it accepts a write..."
for i in $(seq 1 120); do
    if podman run --rm --network "$NET" \
        -v "$HERE/data/wp-html:/var/www/html" -w /var/www/html --user root \
        docker.io/library/wordpress:cli \
        post create --post_status=publish --post_title="post-failover-$$" --porcelain 2>/dev/null; then
        t1=$(date +%s%N)
        window_ms=$(( (t1 - t0) / 1000000 ))
        echo "  node-b accepted a write ~${window_ms}ms after kill"
        break
    fi
    sleep 0.5
done

echo "==> Restarting node-a to test rejoin as replica..."
podman start ephpm-a

echo "==> Waiting for the post-failover row to appear on the ex-primary..."
# Point wp-cli at the restarted ephpm-a and poll until the failover row is
# visible via node-a's local Turso engine (i.e. it caught up as replica).
podman run --rm --network "$NET" \
    -v "$HERE/data/wp-html:/var/www/html" -w /var/www/html --user root \
    docker.io/library/wordpress:cli \
    config set DB_HOST 'ephpm-a:3306' --type=constant >/dev/null
for i in $(seq 1 60); do
    if podman run --rm --network "$NET" \
        -v "$HERE/data/wp-html:/var/www/html" -w /var/www/html --user root \
        docker.io/library/wordpress:cli \
        post list --field=post_title 2>/dev/null | grep -q "post-failover-$$"; then
        echo "  ex-primary caught up"
        break
    fi
    sleep 1
done
