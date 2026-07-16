#!/usr/bin/env bash
# Bring up the two-node ePHPm cluster in a chosen mode.
#
# Usage: scripts/up.sh <turso-cdc|sqld>
#
# Precondition: bin/ephpm exists (glibc-linked Linux binary built with
# the UPSTREAM_PENDING_7855 patches — see BUILDING.md).
set -euo pipefail

MODE="${1:-turso-cdc}"
case "$MODE" in
    turso-cdc|sqld) ;;
    *)
        echo "usage: $0 <turso-cdc|sqld>" >&2
        exit 2
        ;;
esac

HERE="$(cd "$(dirname "$0")/.." && pwd)"
NET=cluster-e2e-net
IMG=ephpm-cluster-e2e:local
CFG_DIR="$HERE/configs/mode-$MODE"

if [[ ! -f "$HERE/bin/ephpm" ]]; then
    echo "error: bin/ephpm missing. Run scripts/build-binary.sh first." >&2
    exit 1
fi
if [[ ! -f "$CFG_DIR/node-a.toml" || ! -f "$CFG_DIR/node-b.toml" ]]; then
    echo "error: mode config missing at $CFG_DIR" >&2
    exit 1
fi

echo "==> Building the slim image (binary + tini)..."
# `$HERE` may be a Windows path (e.g. `C:/Users/...`) when the script is
# run from git-bash on Windows; podman's remote client rejects that as a
# context arg. `cd`-ing first sidesteps it — the context is `.`.
( cd "$HERE" && podman build -f docker/Dockerfile.quick -t "$IMG" . )

# Static subnet so [cluster] bind can be a specific IP (needed by the
# advertise-address contract after ephpm@bc24b2a — 0.0.0.0 would fail
# startup with a config error). Subnet chosen to avoid the podman
# default 10.89.0.0/24 to not collide with other demos.
NET_SUBNET="10.89.42.0/24"
IP_A="10.89.42.10"
IP_B="10.89.42.11"

if podman network exists "$NET"; then
    existing_subnet=$(podman network inspect "$NET" --format '{{range .Subnets}}{{.Subnet}}{{end}}' 2>/dev/null || echo "")
    if [[ "$existing_subnet" != "$NET_SUBNET" ]]; then
        echo "==> Removing stale $NET (subnet mismatch: $existing_subnet != $NET_SUBNET)..."
        for n in ephpm-a ephpm-b wp-runner bench-runner; do
            podman rm -f "$n" 2>/dev/null || true
        done
        podman network rm "$NET"
    fi
fi
if ! podman network exists "$NET"; then
    echo "==> Creating podman network $NET ($NET_SUBNET)..."
    podman network create --subnet "$NET_SUBNET" "$NET"
fi

echo "==> Removing any previous cluster containers..."
for n in ephpm-a ephpm-b wp-runner bench-runner; do
    podman rm -f "$n" 2>/dev/null || true
done

mkdir -p "$HERE/data/node-a" "$HERE/data/node-b" "$HERE/data/wp-html"

# Host port map (avoids 8080/9090/18443/9944/9950/9951/9960).
#   Node A: HTTP 18100 → 8080, MySQL 13306 → 3306
#   Node B: HTTP 18200 → 8080, MySQL 13307 → 3306
# gossip/channel/KV stay inside the podman network.
echo "==> Starting node-a (mode: $MODE, IP $IP_A)..."
podman run -d --name ephpm-a --network "$NET" --ip "$IP_A" \
    -p 18100:8080 -p 13306:3306 \
    -v "$CFG_DIR/node-a.toml:/etc/ephpm/ephpm.toml:ro" \
    -v "$HERE/data/node-a:/var/lib/ephpm" \
    -v "$HERE/data/wp-html:/var/www/html" \
    "$IMG"

# Wait for node-a to settle its self-election as primary BEFORE starting
# node-b. Both nodes bootstrap as Primary in the ~1-2s window before
# they can see each other via gossip. If they race, the second writer
# wins the last-write-wins gossip KV `sqlite:primary` slot and the
# first-started node has to demote itself. Deterministic election
# needs staggered startup — this is honesty item #6 in the README
# (no consensus underneath the election).
echo "==> Waiting 8s for node-a to claim primary before starting node-b..."
sleep 8

echo "==> Starting node-b (mode: $MODE, IP $IP_B)..."
podman run -d --name ephpm-b --network "$NET" --ip "$IP_B" \
    -p 18200:8080 -p 13307:3306 \
    -v "$CFG_DIR/node-b.toml:/etc/ephpm/ephpm.toml:ro" \
    -v "$HERE/data/node-b:/var/lib/ephpm" \
    -v "$HERE/data/wp-html:/var/www/html" \
    "$IMG"

echo "==> Waiting for /_ephpm/health on both nodes..."
for host_port in 18100 18200; do
    for i in $(seq 1 60); do
        if curl -fsS "http://127.0.0.1:${host_port}/_ephpm/health" >/dev/null 2>&1; then
            echo "  node on :$host_port ready"
            break
        fi
        sleep 1
    done
done

echo "==> Cluster up (mode: $MODE). Node A: http://127.0.0.1:18100  Node B: http://127.0.0.1:18200"
echo "    Logs:  podman logs -f ephpm-a"
echo "    Next:  scripts/wp-install.sh"
