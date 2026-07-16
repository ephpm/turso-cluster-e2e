#!/usr/bin/env bash
# Bench workload 2: read-heavy (rendered WP home page, warm cache).
#
# Drives oha at increasing concurrency against node-a's rendered
# WordPress home page. Client container is on the same podman network
# to eliminate host-network variance.
#
# Prerequisite: scripts/wp-install.sh has run and the home page returns
# 200 through both nodes.
#
# Usage: scripts/bench-read.sh <mode> [iteration]
# Output: bench/results/mode-<mode>/read/iter-<n>-c<N>.json
set -euo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
MODE="${1:?usage: $0 <mode> [iter]}"
ITER="${2:-1}"
NET=cluster-e2e-net

OUT="$HERE/bench/results/mode-$MODE/read"
mkdir -p "$OUT"

# oha via ghcr.io/hatoo/oha:latest — small, single-static-binary image.
# --insecure not needed (HTTP). -j = JSON out. Fixed duration + increasing
# concurrency lets us map the load curve.
CONCURRENCIES=(1 4 16 64)
DURATION="20s"

# Warm the page cache once (avoids first-request PHP compile cost in the
# first data point).
podman run --rm --network "$NET" \
    ghcr.io/hatoo/oha:latest --no-tui --output-format json -c 4 -z 3s http://ephpm-a:8080/ >/dev/null 2>&1 || true

for c in "${CONCURRENCIES[@]}"; do
    echo "==> read-heavy c=$c duration=$DURATION"
    podman run --rm --network "$NET" \
        ghcr.io/hatoo/oha:latest --no-tui --output-format json -c "$c" -z "$DURATION" \
        http://ephpm-a:8080/ \
        > "$OUT/iter-$ITER-c$c.json" 2>&1 || {
            echo "  oha exit non-zero (see $OUT/iter-$ITER-c$c.json)"
        }
    # Quick summary from the JSON
    if command -v jq >/dev/null 2>&1; then
        jq -r '"  rps=\(.rps.mean|floor) p50=\(.latencyPercentiles.p50) p99=\(.latencyPercentiles.p99) 2xx=\(.statusCodeDistribution."200"//0) other=\(.statusCodeDistribution|to_entries|map(select(.key!="200"))|map(.value)|add//0)"' \
            "$OUT/iter-$ITER-c$c.json" 2>/dev/null || true
    fi
done
