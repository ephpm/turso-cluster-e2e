#!/usr/bin/env bash
# Phase C replication checks. Times how long a write on node-a takes to
# appear on node-b.
set -euo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
NET=cluster-e2e-net

# wp-cli against node-b's MySQL frontend (reads local Turso engine on B).
wp_b() {
    podman run --rm --network "$NET" \
        -v "$HERE/data/wp-html:/var/www/html" \
        -w /var/www/html --user root \
        docker.io/library/wordpress:cli \
        config set DB_HOST 'ephpm-b:3306' --type=constant >/dev/null
    podman run --rm --network "$NET" \
        -v "$HERE/data/wp-html:/var/www/html" \
        -w /var/www/html --user root \
        docker.io/library/wordpress:cli \
        "$@"
}
wp_a() {
    podman run --rm --network "$NET" \
        -v "$HERE/data/wp-html:/var/www/html" \
        -w /var/www/html --user root \
        docker.io/library/wordpress:cli \
        config set DB_HOST 'ephpm-a:3306' --type=constant >/dev/null
    podman run --rm --network "$NET" \
        -v "$HERE/data/wp-html:/var/www/html" \
        -w /var/www/html --user root \
        docker.io/library/wordpress:cli \
        "$@"
}

echo "==> Test 1: siteurl is the same on both nodes"
wp_a option get siteurl
wp_b option get siteurl

echo
echo "==> Test 2: create a post on node-a, poll node-b until visible"
title="cluster-e2e-hello-$(date +%s)"
t0=$(date +%s%N)
wp_a post create --post_status=publish --post_title="$title" --porcelain >/dev/null
for i in $(seq 1 60); do
    if wp_b post list --field=post_title 2>/dev/null | grep -q "$title"; then
        t1=$(date +%s%N)
        lag_ms=$(( (t1 - t0) / 1000000 ))
        echo "  post replicated to node-b in ~${lag_ms}ms"
        break
    fi
    sleep 0.5
done

echo
echo "==> Test 3: 100 sequential writes on node-a, measure lag"
lags=()
for i in $(seq 1 100); do
    t0=$(date +%s%N)
    wp_a post create --post_status=publish --post_title="lag-check-$i-$$" --porcelain >/dev/null
    for j in $(seq 1 60); do
        if wp_b post list --field=post_title 2>/dev/null | grep -q "lag-check-$i-$$"; then
            t1=$(date +%s%N)
            lags+=($(( (t1 - t0) / 1000000 )))
            break
        fi
        sleep 0.2
    done
done
sorted=($(printf '%s\n' "${lags[@]}" | sort -n))
n=${#sorted[@]}
p50=${sorted[$(( n / 2 ))]}
p99=${sorted[$(( n * 99 / 100 ))]}
echo "  n=$n  p50=${p50}ms  p99=${p99}ms"
