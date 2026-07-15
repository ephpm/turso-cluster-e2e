#!/usr/bin/env bash
# WordPress install through node A's MySQL frontend (host port 13306).
# Uses the wordpress:cli image so this box needs no PHP CLI or wp-cli.
set -euo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
NET=cluster-e2e-net

echo "==> Removing prior wp-runner if present..."
podman rm -f wp-runner 2>/dev/null || true

# Run wp-cli attached to the docroot volume and the cluster network.
# The MySQL frontend on node-a listens on 3306; from inside the podman
# network we can reach it as ephpm-a:3306 (no host port needed).
echo "==> wp core download..."
podman run --rm --name wp-runner --network "$NET" \
    -v "$HERE/data/wp-html:/var/www/html" \
    -w /var/www/html --user root \
    docker.io/library/wordpress:cli \
    core download --force

echo "==> wp config create (host = ephpm-a:3306)..."
podman run --rm --name wp-runner --network "$NET" \
    -v "$HERE/data/wp-html:/var/www/html" \
    -w /var/www/html --user root \
    docker.io/library/wordpress:cli \
    config create \
        --dbname=wordpress \
        --dbuser=root \
        --dbpass= \
        --dbhost=ephpm-a:3306 \
        --skip-check

echo "==> wp db create..."
podman run --rm --name wp-runner --network "$NET" \
    -v "$HERE/data/wp-html:/var/www/html" \
    -w /var/www/html --user root \
    docker.io/library/wordpress:cli \
    db create || true

echo "==> wp core install (writes through node-a; every DDL/DML should"
echo "    replicate to node-b via cluster.channel CDC)..."
podman run --rm --name wp-runner --network "$NET" \
    -v "$HERE/data/wp-html:/var/www/html" \
    -w /var/www/html --user root \
    docker.io/library/wordpress:cli \
    core install \
        --url=http://127.0.0.1:18100 \
        --title="cluster-e2e demo" \
        --admin_user=admin \
        --admin_password=admin \
        --admin_email=admin@example.com \
        --skip-email
