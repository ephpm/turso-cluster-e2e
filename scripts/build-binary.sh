#!/usr/bin/env bash
# Build the patched ePHPm binary into bin/ephpm.
#
# Assumes:
#   - You have a local sibling checkout of ephpm at ../ephpm-worktrees/cluster-e2e
#     with the UPSTREAM_PENDING_7855 patch block in its Cargo.toml pointing
#     at ../../litewire (path patch) and the luthermonson/turso fork (git patch).
#   - Your host has a Linux Rust toolchain (native Linux, WSL, or a Docker
#     builder). This script uses WSL Ubuntu by default.
#
# Output: ./bin/ephpm (glibc-dynamic, targets glibc >= 2.31).
set -euo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$HERE/bin"

WORKTREE="${WORKTREE:-/mnt/c/Users/luthe/ephpm-worktrees/cluster-e2e}"
PHP_VER="${PHP_VER:-8.4}"

# The same binary drives BOTH cluster-e2e modes:
#   - mode-turso-cdc: engine="turso" + cdc_experimental=true (sqld unused)
#   - mode-sqld     : default engine + cluster.enabled=true (sqld sidecar)
# So we do NOT pass --no-sqld here — the release xtask auto-downloads sqld
# and embeds it via include_bytes!(). Cost: ~35MB extra in the binary.
echo "==> Building ePHPm from worktree $WORKTREE (PHP $PHP_VER, sqld embedded)..."
wsl -d Ubuntu-22.04 --user luther --exec bash -lc "
    cd '$WORKTREE' && \
    export CARGO_NET_GIT_FETCH_WITH_CLI=true && \
    export CARGO_TARGET_DIR=/home/luther/build-cluster-e2e/target && \
    cargo xtask release $PHP_VER
"

# Copy out the resulting binary
wsl -d Ubuntu-22.04 --user luther --exec bash -lc "
    cp /home/luther/build-cluster-e2e/target/*-unknown-linux-gnu/release/ephpm '$HERE/bin/ephpm'
"

echo "==> bin/ephpm ready ($(du -h "$HERE/bin/ephpm" | awk '{print $1}'))"
