# Phase 213 summary: durable journal

## Changed
- `native/cosmo_native/src/journal.rs` (new): Wanda's frame
  `<<size::32, crc32(<<size::32>>)::32, crc32(payload)::32, payload>>`, 16 MiB cap, NIFs
  `journal_header/1` and `journal_scan/1` (both DirtyCpu; payloads are sub-binaries). `crc32fast` added.
- `lib/cosmo_host/native.ex`: the two NIF stubs.
- `agent/journal/file.ex` (new): `CosmoHost.Agent.Journal.File`, one `journal.log` per session under
  `:agent_journal_dir` (default `~/.omega-host/journal`), one frame per append, datasync, torn tail cut
  into `journal.log.torn`.
- `agent/journal/lease.ex` (new): Wanda's epoch lease (OS pid + start time + boot id + Erlang process).
- Tests: `test/agent/journal_file_test.exs`, `test/agent/journal_lease_test.exs`, Rust tests in `journal.rs`.
- Default backend, `journal.ex` and `session.ex` unchanged.

## Verification
- `cargo test` (cosmo_native): 5 passed. `cargo clippy --all-targets -- -D warnings`, `cargo fmt --check`: clean.
- `mix compile --warnings-as-errors`: clean.
- `mix test` of the journal file, lease and ledger tests: 39 passed.
- `mix sobelow --threshold medium --skip --exit medium`: exit 0.
- Full `mix test` not run (orchestrator).

## Deviations
- Frame format and torn-vs-corrupt rules follow Wanda, not the plan's two-field header (orchestrator
  correction): bad length checksum is torn only with zeros behind the header; a sound length over the cap is
  corrupt; a sound length with a short payload is torn; a bad payload checksum is torn only with zeros behind.
- Corruption raises `RuntimeError` ("journal ... is corrupt at byte N") from `load` and `append`;
  `search` logs and skips that session.
- Wanda's projection was not ported: nothing in this phase's scope or acceptance needs it.

## PR #294 review fixes
- F-1: under a live lease a reader takes a bad last frame for one not yet written (`journal_followed/2` tells
  it from mid-file damage); readers never write.
- F-2: lease epoch files are never pruned, so no epoch is issued twice (one small file pair per writer open).
- F-3: the `.released` marker is written with sync and the directory synced.
- F-4: corrupt payload offsets are counted from the frames. F-5: `journal.log.torn` is at most 32 MiB.
- F-6: a missing or stale NIF gives `{:error, :native_unavailable}` (`:agent_journal_native` is the test seam).
- F-7: `sessions/0` lists only validly named real directories with a regular `journal.log`.

## PR #295 review fixes
- A CRC-valid payload that is not a list of maps with integer `seq` is corruption.
- Journal directories are 0700 and journal, lease and torn files 0600, whatever the umask.
- `Lease.release/1` (and `Journal.File.close/1`) returns the write error.

## PR #294 re-review fixes
- F-8: `Lease.live?/2` is false for a directory that is gone. F-9: `held?/1` requires the highest epoch.
- F-10: a symlinked session directory or `journal.log` is `{:error, :unsafe_path}` for load, append and acquire.

## PR #294 round 3 fixes
- F-13: writer recovery validates payloads as replay does. F-14: the `.released` marker is created exclusively.
- F-16: a lease that cannot be released stays with its process. F-19: an unreadable lease file counts as held.

## For phase 216
- The lease belongs to the calling process from its first append until it ends or calls
  `Journal.File.close/1`; others get `{:error, :locked}`. A test that seeds a journal and then revives the
  session must `close/1` first.
- `Session` and `Reviver` already rescue a raising `load`; `append` raises only if damage appears after load.
