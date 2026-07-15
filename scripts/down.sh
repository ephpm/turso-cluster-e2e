#!/usr/bin/env bash
# Tear down the cluster-e2e demo (containers + network + data).
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"

for n in ephpm-a ephpm-b wp-runner; do
    podman rm -f "$n" 2>/dev/null || true
done
podman network rm cluster-e2e-net 2>/dev/null || true

if [[ "${1:-}" == "--wipe-data" ]]; then
    rm -rf "$HERE/data"
    echo "==> Data directories removed"
fi
