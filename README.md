# cluster-e2e — a two-node ePHPm Turso cluster demo

Reproducible fixture for the ePHPm v0.6.0 "real multi-node clustered
SQLite" story: **two ePHPm containers**, one podman network, WordPress
installed through the primary, replication proven with wp-cli on the
replica, and a kill-primary failover measured.

Everything here is upstream **except** four load-bearing temporary
patches that all carry the marker `UPSTREAM_PENDING_7855` so we can grep
them out cleanly once the upstream fix lands. See [BUILDING.md](./BUILDING.md).

## What this actually is

- **Not production.** Turso Database is Beta upstream (v0.7.0), the
  Phase 2 CDC-native replication path in ePHPm is
  `EXPERIMENTAL`-labeled scaffolding, and the litewire MySQL frontend
  wire-compat fixes it depends on are on an open PR (ephpm/litewire#11).
- **A truth-audit artifact.** The whole point is to prove — or disprove
  — that the shipping stack's replication actually works end-to-end
  once `tursodatabase/turso#7855` lands. The Phase A verification below
  is the honest verdict.

## Phase A — does upstream turso#7855 close the ePHPm incident?

The ePHPm side has been carrying a
[heal](https://github.com/ephpm/litewire/blob/fix/mysql-frontend-framework-compat/crates/litewire-turso/src/lib.rs#L346)
in `litewire-turso` that force-restarts autocommit after every
pragma-TVF read (`SELECT ... FROM pragma_table_info(...)`) because the
first such read leaves the connection in a phantom-transaction state:
subsequent writes appear locally but never commit. Without the heal,
`dbDelta()` (WordPress upgrade path) silently drops schema.

Upstream root-caused it (`PragmaVirtualTableCursor` outlives Halt so
`is_nested_stmt()` misclassifies the outer statement) and shipped
[turso#7855](https://github.com/tursodatabase/turso/pull/7855) with a
regression test suite mirroring the exact incident shape.

**To verify #7855 actually closes our incident (not just a related
reduction), we did this:**

1. Point `litewire`'s `Cargo.toml` at
   `[patch.crates-io] turso = { git = "https://github.com/luthermonson/turso", branch = "fix/pragma-vtab-txn-state" }`
   — i.e. the exact commits of upstream PR #7855.
2. Replace `sql_uses_pragma_tvf(sql: &str) -> bool` with `false`. The
   heal is now inert.
3. Run the `pragma_tvf_read_does_not_poison_session` regression test:
   a session does `CREATE TABLE anchor`, `SELECT name FROM pragma_table_info('anchor')`,
   then `CREATE TABLE after_tvf` + `INSERT`. A separate session must see
   the row via `SELECT COUNT(*) FROM after_tvf`.

**Result: PASS.**

```
$ cargo test -p litewire-turso
   Compiling turso v0.7.0 (https://github.com/luthermonson/turso?branch=fix%2Fpragma-vtab-txn-state#e7c5b4b9)
   ...
running 25 tests
test tests::pragma_tvf_read_does_not_poison_session ... ok
test tests::basic_crud ... ok
test tests::per_conn_transaction_isolation ... ok
...
test result: ok. 25 passed; 0 failed; 0 ignored; 0 measured; 0 filtered out; finished in 0.16s

     Running tests/cdc_ddl_capture.rs
test result: ok. 7 passed; 0 failed;
     Running tests/cdc_replication.rs
test result: ok. 9 passed; 0 failed;
     Running tests/litewire_basics.rs
test result: ok. 2 passed; 0 failed;
     Running tests/multi_factory_same_file.rs
test result: ok. 1 passed; 0 failed;

$ cargo test -p litewire-backend -p litewire-translate
test result: ok. 192 passed; 0 failed;
$ cargo test -p litewire-mysql
test result: ok. 20 passed; 0 failed;
```

All 256 tests across the backend / translate / mysql / turso crates
pass with turso#7855 applied and the litewire heal disabled. **We can
drop the heal the day #7855 merges.**

See [evidence/phase-a-transcript.txt](./evidence/phase-a-transcript.txt)
for the raw output.

## Phase B — bring up the cluster

```
./scripts/build-binary.sh                     # ~20-40 min from cold
./scripts/up.sh                               # ~30s
```

Two containers (`ephpm-a`, `ephpm-b`) on a podman network. Each runs
ePHPm with `engine = "turso"`, `[db.sqlite.replication] cdc_experimental = true`,
and cluster gossip pointing at the peer. `ephpm-a` publishes
`127.0.0.1:18100` (HTTP) and `127.0.0.1:13306` (MySQL frontend), `ephpm-b`
publishes `127.0.0.1:18200` / `127.0.0.1:13307`.

The MySQL wire frontend is served **by ePHPm itself** on every node.
There is no external `mysqld`; PHP connects to `127.0.0.1:3306`
(container-local) and pdo\_mysql speaks to the litewire proxy, which
speaks to the local Turso engine — the primary captures writes into
`turso_cdc` and streams batches over the cluster channel; the replica
reads its own local Turso engine and applies incoming batches.

Ports are chosen to avoid ports the ephemerd runner fleet already claims
(8080/9090/18443/9944/9950/9951/9960).

## Phase C — prove replication

```
./scripts/wp-install.sh          # wp core install through node-a
./scripts/replicate-check.sh     # option get siteurl on both; post create on A; poll B
./scripts/failover.sh            # kill ephpm-a; measure how long node-b takes to accept writes
```

Evidence transcript: [evidence/phase-c-transcript.txt](./evidence/phase-c-transcript.txt).

Phase C results (actual, from the first end-to-end run):

| Test | Result | Notes |
|------|--------|-------|
| Both nodes boot, gossip, elect primary | PASS | node-a wins on lowest-ordinal |
| MySQL wire + HTTP + KV data plane + cluster channel bind | PASS | node-a and node-b |
| `wp core install` from node-a (dbDelta writes commit) | **PASS** | proves turso#7855 closes the incident at the app layer |
| `wp option get siteurl` via node-a | PASS | returns `http://127.0.0.1:18100` |
| `wp option get siteurl` via node-b | **FAIL** | node-b's DB is empty; only turso internal tables |
| Post created on A visible on B | not run | prerequisite (replication) is broken |
| 100-write lag histogram | not run | same |
| Laravel `artisan migrate` | not run | same |
| Kill-primary failover | not run | same |

Root causes for the FAIL — three concrete bugs in
`ephpm/feat/turso-cdc-replication` (PR #186) that this exercise
surfaced. See [phase-c-transcript.txt §4](./evidence/phase-c-transcript.txt)
for the log evidence:

1. **Snapshot bootstrap missing.** Documented gap (Phase 2.1 reserves
   the `snapshot/` stream prefix but nothing writes to it yet). A
   replica joining an already-populated primary starts empty.
2. **Address encoding mismatch.** `sqlite_election` emits primary
   addresses as `http://<addr>` (a URL — fits the sqld gRPC path).
   `turso_cdc::elected_to_role` parses that field as a raw `SocketAddr`
   and fails at the `http://` scheme. Even forward replication never
   opens a stream.
3. **Wildcard advertise address.** The cluster channel advertises its
   `listen_addr()` verbatim (`0.0.0.0:8094`), which isn't a routable
   dial target from a peer. Needs a real advertise field (like the
   gossip layer already has).

None of these are papered over. If (2) and (3) get fixed AND both
nodes start empty simultaneously (so no snapshot bootstrap is needed),
forward CDC replication should work — that's the next test cycle for
this fixture. Until then this repo stands as an honest reproducer of
the current state.

## Phase D — honesty checklist

**Additions from the actual Phase C run** (see phase-c-transcript.txt §4):

0. Two bootstrap bugs in `turso_cdc.rs` block forward CDC replication
   today — address parse mismatch (`http://` vs `SocketAddr`) and
   wildcard advertise (`0.0.0.0`). Both are fixable in ephpm without
   touching litewire or turso. Neither is a design flaw, both are
   plumbing.
0.5. The primary CDC tail loop starts before any wire session has
   created the `turso_cdc` table, spamming "no such table" ERROR
   logs ~10/s until the first PHP request lands. Cosmetic (the loop
   recovers) but user-hostile.

**Original list (still applicable to the design as a whole):**

Everything below is a real limitation of this stack today. None of these
are papered over.

1. **Fresh replica bootstrap is not implemented.** A brand-new node-b
   started against an already-populated node-a will only see writes
   from the moment its `cdc/default` stream is open. The operator
   ships the initial DB file out-of-band, or accepts forward-only
   replication. Snapshot-over-transport is
   [reserved](https://github.com/ephpm/ephpm/blob/feat/turso-cdc-replication/crates/ephpm-server/src/turso_cdc.rs#L67-L72)
   in `ephpm_cluster::stream_type::SNAPSHOT_PREFIX` but not built.
2. **Kill-primary loses unshipped batches.** A committed transaction on
   the primary whose CDC row hadn't yet been polled + broadcast + written
   by the subscriber is gone. Same divergence class as sqld async
   replication. No sync/quorum knob.
3. **Watermark resets on restart.** `CdcTailer::new(&mgmt, 0)` starts
   from cursor 0; on a primary restart it re-scans and re-broadcasts
   already-replayed batches. `apply_batch` is idempotent so replicas
   are unaffected, but bandwidth is wasted.
4. **Turso engine limitations.** `VACUUM` is rejected. Empty result sets
   from unexecuted prepared SELECTs need `column_decltype` to fill in
   types; when Turso 0.7 can't provide it, the wire frontend falls
   back to a LIMIT 0 probe. Some pragma paths still surprising.
5. **TLS between nodes is deferred.** `[cluster.channel]` handshakes
   with a shared secret (HKDF-derived ChaCha20-Poly1305 for the KV
   plane); the cluster channel data plane is opaque yamux over TCP —
   authenticated by the channel handshake, not TLS-wrapped.
6. **Election is gossip-KV lowest-ordinal-wins.** It's stable and
   simple, but there's no Raft/Paxos underneath. Split brains during
   partitions are avoided by TTL-heartbeat expiry, not consensus.
7. **PHP mode = "fpm" (request-per-thread).** WordPress runs stock; the
   ePHPm `worker` adapter is a separate story and not tested here.
8. **This is not benchmarked as prod-comparable.** Numbers in
   `evidence/phase-c-transcript.txt` come from one operator's box and
   are meant as "does replication actually work and how long does a
   round trip take", not "here is how our clustered SQLite compares
   to \<X\>".

## Repo layout

```
configs/          node-a.toml, node-b.toml — the actual cluster config
docker/           Dockerfile.quick — slim wrap of ./bin/ephpm
scripts/          build-binary.sh, up.sh, down.sh, wp-install.sh,
                  replicate-check.sh, failover.sh
evidence/         phase-a-transcript.txt (Phase A verification),
                  phase-c-transcript.txt (cluster + replication + failover)
BUILDING.md       how the temp patches are applied and how to unwind them
```

## License

MIT. This is a demonstration fixture — the interesting code is upstream
in [ephpm/ephpm](https://github.com/ephpm/ephpm) and
[ephpm/litewire](https://github.com/ephpm/litewire).
