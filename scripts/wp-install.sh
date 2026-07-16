#!/usr/bin/env bash
# WordPress install through node A's MySQL frontend.
#
# Uses the wordpress:cli image so this box needs no PHP CLI or wp-cli.
# Mode-agnostic — the mode is picked at scripts/up.sh time; this only
# talks to the running cluster via ephpm-a's MySQL frontend.
set -euo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
NET=cluster-e2e-net

# Small helper — runs wp-cli in a throwaway container attached to the
# shared docroot volume and cluster network. `--allow-root` is required
# by modern wordpress:cli images when the container UID is 0.
#
# The image's docker-entrypoint.sh doesn't honor WP_CLI_PHP_ARGS on
# recent versions, so we bypass it with `--entrypoint php` and invoke
# `php -d memory_limit=512M /usr/local/bin/wp` directly. The default
# 128M is too small for `wp core download`'s phar extraction.
wp_run() {
    podman run --rm --name wp-runner --network "$NET" \
        -v "$HERE/data/wp-html:/var/www/html" \
        -w /var/www/html --user root \
        --entrypoint php \
        docker.io/library/wordpress:cli \
        -d memory_limit=512M /usr/local/bin/wp --allow-root "$@"
}

echo "==> Removing prior wp-runner if present..."
podman rm -f wp-runner 2>/dev/null || true

echo "==> wp core download..."
wp_run core download --force

echo "==> wp config create (host = ephpm-a:3306)..."
wp_run config create \
    --dbname=wordpress \
    --dbuser=root \
    --dbpass= \
    --dbhost=ephpm-a:3306 \
    --skip-check \
    --force

echo "==> wp db create (idempotent — ignore 'already exists')..."
wp_run db create 2>&1 || true

echo "==> wp core install..."
wp_run core install \
    --url=http://127.0.0.1:18100 \
    --title="cluster-e2e demo" \
    --admin_user=admin \
    --admin_password=admin \
    --admin_email=admin@example.com \
    --skip-email
