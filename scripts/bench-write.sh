#!/usr/bin/env bash
# Bench workload 3: write-heavy (wp post create loop).
#
# Drives N concurrent `wp post create` clients against the primary and
# measures write throughput plus observed replication lag on the
# replica. Serial-per-client (each client waits for its wp-cli call to
# return before firing the next), so effective concurrency == N clients.
#
# Usage: scripts/bench-write.sh <mode> [iteration]
# Output: bench/results/mode-<mode>/write/iter-<n>-c<N>.txt
# -o pipefail intentionally NOT set: wp_cli calls funnel through
# podman-remote which on this Windows/git-bash box occasionally exits
# non-zero on stdout redirection races (harmless — the wp call already
# succeeded server-side). pipefail would abort the whole sweep on such
# a false-positive.
set -eu

HERE="$(cd "$(dirname "$0")/.." && pwd)"
MODE="${1:?usage: $0 <mode> [iter]}"
ITER="${2:-1}"
NET=cluster-e2e-net

# shellcheck disable=SC1091
source "$HERE/scripts/lib-wp.sh"

OUT="$HERE/bench/results/mode-$MODE/write"
mkdir -p "$OUT"

CONCURRENCIES=(1 4 16)
# Small POSTS_PER_CLIENT because the Turso engine's write path is
# ~1-2s per commit and CDC replication lag can extend past 10s. With
# 25 per client at c=16 that's 400 writes → several minutes to
# complete and drain. 5 posts × 16 clients = 80 keeps a single data
# point under ~2 min; adjust upward if you have more time budget.
POSTS_PER_CLIENT=5

# Point at node-a once — the individual client subshells all inherit
# the same wp-config.php (shared docroot volume).
wp_cli config set DB_HOST 'ephpm-a:3306' --type=constant >/dev/null

for c in "${CONCURRENCIES[@]}"; do
    total_posts=$(( c * POSTS_PER_CLIENT ))
    marker="wbench-$MODE-$ITER-c$c-$$"
    echo "==> write-heavy c=$c posts=$total_posts marker=$marker"

    # NOTE on concurrency model: we tried `( inner ) &` background
    # subshells and it broke under this box's git-bash/podman-remote
    # combination (podman-run inside the backgrounded subshell never
    # spawned the container). Fall back to serialising the wp-cli
    # calls but INTERLEAVE per-client so we still measure the primary
    # under contention for the shared docroot volume + MySQL frontend.
    # Absolute throughput is a lower bound; relative comparison across
    # `c` is still meaningful for showing per-request cost / saturation.
    t0=$(date +%s%N)
    for round in $(seq 1 $POSTS_PER_CLIENT); do
        for cli in $(seq 1 $c); do
            wp_cli post create --post_status=publish \
                --post_title="$marker-cli$cli-p$round" \
                --porcelain >/dev/null 2>&1 || true
        done
    done
    t1=$(date +%s%N)
    write_ms=$(( (t1 - t0) / 1000000 ))
    write_rps="0"
    if [[ $write_ms -gt 0 ]]; then
        write_rps=$(awk -v p="$total_posts" -v ms="$write_ms" 'BEGIN{printf "%.2f", p*1000/ms}')
    fi

    # Point wp at node-b and poll for the LAST post from client 1.
    wp_cli config set DB_HOST 'ephpm-b:3306' --type=constant >/dev/null
    tt0=$(date +%s%N)
    last_marker="$marker-cli1-p$POSTS_PER_CLIENT"
    catchup_ms=-1
    for j in $(seq 1 120); do
        # awk-based test avoids MINGW bash's `grep -q` quirk that
        # occasionally echoes matched lines to stdout.
        found=$(wp_cli post list --field=post_title --posts_per_page=200 2>/dev/null \
            | awk -v m="$last_marker" 'index($0,m){found=1; exit} END{print found+0}')
        if [[ "$found" == "1" ]]; then
            tt1=$(date +%s%N)
            catchup_ms=$(( (tt1 - tt0) / 1000000 ))
            break
        fi
        sleep 0.5
    done

    # Use awk instead of `grep -c … || echo 0` — under MINGW bash, that
    # pipeline leaks `-c` into stdout on some hosts.
    visible_on_b=$(wp_cli post list --field=post_title --posts_per_page=1000 2>/dev/null \
        | awk -v m="$marker" 'index($0,m){n++} END{print n+0}')

    # Reset to node-a for the next concurrency point.
    wp_cli config set DB_HOST 'ephpm-a:3306' --type=constant >/dev/null

    cat > "$OUT/iter-$ITER-c$c.txt" <<EOF
mode=$MODE
iter=$ITER
concurrency=$c
posts_per_client=$POSTS_PER_CLIENT
total_posts=$total_posts
write_ms=$write_ms
write_rps=$write_rps
replica_catchup_ms=$catchup_ms
visible_on_replica=$visible_on_b
EOF
    cat "$OUT/iter-$ITER-c$c.txt"
done
