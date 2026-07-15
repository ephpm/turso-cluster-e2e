#!/usr/bin/env bash
# Bring up the two-node ePHPm cluster + WordPress runner.
#
# Precondition: bin/ephpm exists (glibc-linked Linux binary built with
# the temporary Turso+litewire patches -- see BUILDING.md).
set -euo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
NET=cluster-e2e-net
IMG=ephpm-cluster-e2e:local

if [[ ! -f "$HERE/bin/ephpm" ]]; then
    echo "error: bin/ephpm missing. See BUILDING.md" >&2
    exit 1
fi

echo "==> Building the slim image (binary + tini)..."
podman build -f "$HERE/docker/Dockerfile.quick" -t "$IMG" "$HERE"

echo "==> Ensuring podman network $NET exists..."
podman network exists "$NET" || podman network create "$NET"

echo "==> Removing any previous cluster containers..."
for n in ephpm-a ephpm-b wp-runner; do
    podman rm -f "$n" 2>/dev/null || true
done

mkdir -p "$HERE/data/node-a" "$HERE/data/node-b" "$HERE/data/wp-html"

# Host port map (chosen to avoid 8080/9090/18443/9944/9950/9951/9960
# per the ephemerd runner conventions).
#   Node A: HTTP 18100 -> 8080 (WP through node A)
#           MySQL 13306 -> 3306 (external DB port for CLI wp-cli)
#   Node B: HTTP 18200 -> 8080 (WP through node B)
#           MySQL 13307 -> 3306
# Cluster gossip / channel / KV stay inside the podman network -- no
# host mapping needed, containers reach each other by name.
echo "==> Starting node-a (primary election candidate)..."
podman run -d --name ephpm-a --network "$NET" \
    -p 18100:8080 -p 13306:3306 \
    -v "$HERE/configs/node-a.toml:/etc/ephpm/ephpm.toml:ro" \
    -v "$HERE/data/node-a:/var/lib/ephpm" \
    -v "$HERE/data/wp-html:/var/www/html" \
    "$IMG"

echo "==> Starting node-b (initial replica)..."
podman run -d --name ephpm-b --network "$NET" \
    -p 18200:8080 -p 13307:3306 \
    -v "$HERE/configs/node-b.toml:/etc/ephpm/ephpm.toml:ro" \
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

echo "==> Cluster up. Node A: http://127.0.0.1:18100  Node B: http://127.0.0.1:18200"
echo "    Follow logs:  podman logs -f ephpm-a"
echo "    Next step  :  scripts/wp-install.sh"
