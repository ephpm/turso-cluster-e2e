#!/usr/bin/env bash
# Phase C replication checks. Times how long a write on node-a takes to
# appear on node-b. Mode-agnostic (the running cluster was set up in a
# specific mode by scripts/up.sh; this script just exercises it).
#
# Outputs a summary line at the end suitable for scraping:
#   REPLCHECK mode=<mode> siteurl_ab=<PASS|FAIL> post_lag_ms=<n>
#            p50_ms=<n> p99_ms=<n> samples=<n>
set -euo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
NET=cluster-e2e-net
MODE="${1:-unknown}"

# shellcheck disable=SC1091
source "$HERE/scripts/lib-wp.sh"

wp_a() { wp_at 'ephpm-a:3306' "$@"; }
wp_b() { wp_at 'ephpm-b:3306' "$@"; }

echo "==> Test 1: siteurl on both nodes"
# `|| true` on each: wp exits non-zero when the DB isn't installed
# (expected on the replica for the FIRST call in mode-turso-cdc where
# snapshot bootstrap is missing) — swallow so `set -e -o pipefail`
# doesn't abort the whole script before we've reported the failure.
url_a=$(wp_a option get siteurl 2>&1 | tail -1 || true)
url_b=$(wp_b option get siteurl 2>&1 | tail -1 || true)
echo "  node-a: $url_a"
echo "  node-b: $url_b"
siteurl_ab=FAIL
if [[ "$url_a" == "$url_b" && -n "$url_a" && "$url_a" != Error* ]]; then
    siteurl_ab=PASS
fi

echo
echo "==> Test 2: single write on node-a, poll node-b"
title="cluster-e2e-hello-$(date +%s)"
post_lag_ms=-1
t0=$(date +%s%N)
wp_a post create --post_status=publish --post_title="$title" --porcelain >/dev/null
for i in $(seq 1 60); do
    if wp_b post list --field=post_title 2>/dev/null | awk -v m="$title" 'index($0,m){f=1; exit} END{exit !f}'; then
        t1=$(date +%s%N)
        post_lag_ms=$(( (t1 - t0) / 1000000 ))
        echo "  replicated in ~${post_lag_ms}ms"
        break
    fi
    sleep 0.5
done
if [[ $post_lag_ms -eq -1 ]]; then
    echo "  TIMEOUT: post never appeared on node-b (30s cap)"
fi

echo
echo "==> Test 3: 50 sequential writes, replication-lag distribution"
lags=()
for i in $(seq 1 50); do
    t0=$(date +%s%N)
    wp_a post create --post_status=publish --post_title="lag-check-$i-$$" --porcelain >/dev/null
    for j in $(seq 1 60); do
        if wp_b post list --field=post_title 2>/dev/null | awk -v m="lag-check-$i-$$" 'index($0,m){f=1; exit} END{exit !f}'; then
            t1=$(date +%s%N)
            lags+=($(( (t1 - t0) / 1000000 )))
            break
        fi
        sleep 0.2
    done
done
n=${#lags[@]}
p50=-1; p99=-1
if [[ $n -gt 0 ]]; then
    sorted=($(printf '%s\n' "${lags[@]}" | sort -n))
    p50=${sorted[$(( n / 2 ))]}
    p99=${sorted[$(( n * 99 / 100 ))]}
    echo "  n=$n  p50=${p50}ms  p99=${p99}ms"
else
    echo "  0/50 replicated within timeout"
fi

echo
echo "REPLCHECK mode=$MODE siteurl_ab=$siteurl_ab post_lag_ms=$post_lag_ms p50_ms=$p50 p99_ms=$p99 samples=$n"
