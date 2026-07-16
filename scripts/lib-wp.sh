#!/usr/bin/env bash
# Sourced helpers for wp-cli invocation from other scripts.
#
# Usage:
#   source "$HERE/scripts/lib-wp.sh"
#   wp_at ephpm-a:3306 option get siteurl
#
# The `wp` command from the docker.io/library/wordpress:cli image is
# invoked via `--entrypoint php` because its docker-entrypoint.sh no
# longer honors `WP_CLI_PHP_ARGS` on recent images, and the default
# 128M memory limit isn't enough for `wp core download` and heavy
# post-list queries.
#
# Callers must set:
#   HERE  (repo root, ends without trailing slash)
#   NET   (podman network name)

wp_cli() {
    # Bare wp invocation (no DB_HOST swap). Caller is responsible for
    # having pointed wp-config.php at the right node beforehand.
    podman run --rm --network "$NET" \
        -v "$HERE/data/wp-html:/var/www/html" \
        -w /var/www/html --user root \
        --entrypoint php \
        docker.io/library/wordpress:cli \
        -d memory_limit=512M /usr/local/bin/wp --allow-root "$@"
}

wp_at() {
    local host="$1"; shift
    wp_cli config set DB_HOST "$host" --type=constant >/dev/null
    wp_cli "$@"
}
