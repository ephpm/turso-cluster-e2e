# Archive: pre-plumbing-fix Phase C run

These files are the **first** Phase C bring-up transcript and node logs
from the ephpm build BEFORE commits `bc24b2a` (URL-form primary address
parse + wildcard advertise) and `41a3726` (cross-endpoint election
test) landed on `feat/turso-cdc-replication`.

They document the two bugs that this fixture surfaced:

1. `turso_cdc::elected_to_role` parsed `http://<addr>` as a raw
   `SocketAddr`, so every election result fell through to `127.0.0.1:0`
   and no replica ever dialed.
2. The cluster channel published `listen_addr()` verbatim, so a node
   bound on `0.0.0.0:8094` told peers to dial `0.0.0.0:8094` on their
   own local stack (refused).

Both are fixed in the current fixture. The current Phase C transcript
lives at `../phase-c-transcript.txt` (post-fix).

Kept for the record: the fixture found real bugs. That's the point.
