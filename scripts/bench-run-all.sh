#!/usr/bin/env bash
# End-to-end bench sweep: for each mode, teardown → bring up → wp install
# → run 3 iterations of each of the three workloads. Serialised.
#
# Usage: scripts/bench-run-all.sh
# Output: bench/results/mode-<mode>/... plus bench/results/summary.txt
set -euo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
MODES=(turso-cdc sqld)
ITERATIONS=3

mkdir -p "$HERE/bench/results"
: > "$HERE/bench/results/summary.txt"

for MODE in "${MODES[@]}"; do
    echo
    echo "############################################################"
    echo "# MODE=$MODE"
    echo "############################################################"

    bash "$HERE/scripts/down.sh" --wipe-data || true
    sleep 3
    bash "$HERE/scripts/up.sh" "$MODE"
    sleep 5

    # Fresh install once per mode. bench-install iter 1 is the install
    # timing sample.
    bash "$HERE/scripts/bench-install.sh" "$MODE" 1
    # Sanity: replication check before hammering it
    bash "$HERE/scripts/replicate-check.sh" "$MODE" | tee -a "$HERE/bench/results/summary.txt"

    for i in $(seq 1 "$ITERATIONS"); do
        echo "== $MODE iter $i =="
        bash "$HERE/scripts/bench-read.sh" "$MODE" "$i"  || true
        bash "$HERE/scripts/bench-write.sh" "$MODE" "$i" || true
    done
done

echo
echo "==> Bench complete. Results under $HERE/bench/results/"
