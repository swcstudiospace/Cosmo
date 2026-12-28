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
- `cargo test` (cosmo_native): 4 passed. `cargo clippy --all-targets -- -D warnings`, `cargo fmt --check`: clean.
- `mix compile --warnings-as-errors`: clean.
- `mix test` of the journal file, lease and ledger tests: 22 passed.
- `mix sobelow --threshold medium --skip --exit medium`: exit 0.
- Full `mix test` not run (orchestrator).

## Deviations
- Frame format and torn-vs-corrupt rules follow Wanda, not the plan's two-field header (orchestrator
  correction): bad length checksum is torn only with zeros behind the header; a sound length over the cap is
  corrupt; a sound length with a short payload is torn; a bad payload checksum is torn only with zeros behind.
- Corruption raises `RuntimeError` ("journal ... is corrupt at byte N") from `load` and `append`;
  `search` logs and skips that session.
- Wanda's projection was not ported: nothing in this phase's scope or acceptance needs it.

## For phase 216
- The lease belongs to the calling process from its first append until it ends or calls
  `Journal.File.close/1`; others get `{:error, :locked}`. A test that seeds a journal and then revives the
  session must `close/1` first.
- `Session` and `Reviver` already rescue a raising `load`; `append` raises only if damage appears after load.
