# Building the patched ePHPm binary

This demo needs an ePHPm binary built with two temporary patches that are
NOT in ephpm/ephpm's `main` — the whole point of the demo is to
show the incident is closed once those patches land upstream.

## The pin scheme (unwind markers: `UPSTREAM_PENDING_7855`)

1. **ephpm** on branch `feat/turso-cdc-replication` (ephpm/ephpm PR #186)
   — cluster channel v1 + Turso CDC replication. The fixture requires
   the two plumbing fixes surfaced by an earlier Phase C run of this
   demo (`bc24b2a` — URL-form primary-address parse + wildcard
   advertise refusal; `41a3726` — cross-endpoint election test). If
   you're building against an older commit of the branch, forward
   replication will silently never open.
2. **litewire** on branch `fix/mysql-frontend-framework-compat`
   (ephpm/litewire PR #11 — **MERGED** 2026-07-16 as `699e634`; the branch
   pin can move to litewire `main` at the next rebuild) — nine
   WordPress/Laravel MySQL wire-compat gaps.
3. **litewire** local edit disabling the pragma-TVF heal:
   ```
   crates/litewire-turso/src/lib.rs:346  fn sql_uses_pragma_tvf(sql: &str) -> bool { false }
   ```
   With the heal on we can't tell if #7855 actually fixes anything; with
   it off, `pragma_tvf_read_does_not_poison_session` becomes the incident
   regression test.
4. **turso** engine pinned via `[patch.crates-io]` to the upstream main
   merge commit of `tursodatabase/turso#7855`
   ("core/vdbe: close vtab cursors before transaction finalization",
   fixes #7466 — **MERGED** upstream 2026-07-16):
   `tursodatabase/turso@f2ba5a2b69f6c23bc7cc63ce66bc31925de23ce0`.
   Originally this pointed at the fork branch
   `luthermonson/turso@fix/pragma-vtab-txn-state`; re-pinned to the
   immutable upstream rev post-merge. Verified: all 44 litewire-turso
   tests (incl. the incident regression) pass on the upstream rev with
   the heal off.

All four sites carry the marker `UPSTREAM_PENDING_7855` so an `rg`
across ephpm + litewire finds every pin at unwind time.

## Where the patches live in the ephpm worktree

`ephpm-worktrees/cluster-e2e/Cargo.toml` has a `[patch]` block:

```toml
# UPSTREAM_PENDING_7855 — TEMPORARY PATCH BLOCK
[patch."https://github.com/ephpm/litewire.git"]
litewire = { path = "../../litewire/crates/litewire" }

[patch.crates-io]
turso = { git = "https://github.com/tursodatabase/turso", rev = "f2ba5a2b69f6c23bc7cc63ce66bc31925de23ce0" }
```

The path patch resolves to `C:/Users/luthe/litewire/` on this box, which
must already be on the `fix/mysql-frontend-framework-compat` branch
with the heal-off edit applied.

## Build

```
./scripts/build-binary.sh
```

That runs `cargo xtask release 8.4` inside WSL Ubuntu against the
worktree at `/mnt/c/Users/luthe/ephpm-worktrees/cluster-e2e` and copies
the resulting `ephpm` into `./bin/`.

**Note:** we intentionally do NOT pass `--no-sqld` here even though the
mode-turso-cdc path doesn't need sqld. The same binary drives BOTH
modes of the bench (mode-turso-cdc AND mode-sqld — see README for the
comparison), and building without sqld would make mode-sqld unable to
spawn its replication sidecar. Cost: an extra ~35 MB inside the binary
that mode-turso-cdc happens to never open.

Time budget on a decent laptop: ~20-40 min from a cold cache
(downloads: PHP SDK ~90 MB + sqld v0.24.32 + turso source pull; then a
full release build with `lto = "fat"`).

## Unwinding (status as of 2026-07-16)

Both upstream gates are now closed:

- `tursodatabase/turso#7855` merged → the turso pin now points at the
  upstream main rev `f2ba5a2` instead of the fork branch. Final unwind
  (delete the `[patch.crates-io]` block entirely + permanently remove
  the `sql_uses_pragma_tvf` heal from litewire) waits on the first
  turso crates.io release containing `f2ba5a2`.
- `ephpm/litewire#11` merged as `699e634` → bump the `litewire` git rev
  in `ephpm/Cargo.toml` to that commit (or later main) and drop the
  litewire path-patch.

```
rg UPSTREAM_PENDING_7855
```

Remove each remaining hit, then `cargo update -p turso -p litewire`.
