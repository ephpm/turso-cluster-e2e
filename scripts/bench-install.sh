#!/usr/bin/env bash
# Bench workload 1: install-time.
#
# Measures wall-clock for a fresh `wp core install` (DDL-heavy one-shot).
# Assumes the cluster is UP (scripts/up.sh <mode>) and the docroot is
# clean (scripts/down.sh --wipe-data was run beforehand, then up.sh).
#
# Usage: scripts/bench-install.sh <mode> [iteration]
# Output: bench/results/mode-<mode>/install/iter-<n>.txt
set -euo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
MODE="${1:?usage: $0 <mode> [iter]}"
ITER="${2:-1}"
NET=cluster-e2e-net

OUT="$HERE/bench/results/mode-$MODE/install"
mkdir -p "$OUT"

echo "==> Install-time bench for mode=$MODE iter=$ITER"

t0=$(date +%s%N)
# NOTE: `.wp-install.txt` (not `.log`) — the repo's .gitignore covers
# `*.log` and we want the transcript to survive commit as evidence.
bash "$HERE/scripts/wp-install.sh" > "$OUT/iter-$ITER.wp-install.txt" 2>&1
t1=$(date +%s%N)
wall_ms=$(( (t1 - t0) / 1000000 ))

install_ok=FAIL
if grep -q "WordPress installed successfully" "$OUT/iter-$ITER.wp-install.txt"; then
    install_ok=PASS
fi

# Home page smoke test
http_code=$(curl -s -o /dev/null -w "%{http_code}" -H "Host: 127.0.0.1:18100" http://127.0.0.1:18100/ 2>&1 || echo 000)

cat > "$OUT/iter-$ITER.txt" <<EOF
mode=$MODE
iter=$ITER
wall_ms=$wall_ms
install=$install_ok
homepage_http=$http_code
EOF
cat "$OUT/iter-$ITER.txt"
