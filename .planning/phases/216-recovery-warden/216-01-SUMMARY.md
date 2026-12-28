# Phase 216 summary: crash recovery, warden and durable-by-default sessions

## Changed
- `agent/journal/tee.ex` (new): the default journal. Disk first (`Journal.File`), copied to the ledger for
  audit; ledger-only sessions load from the ledger and are written to disk before their first new entry.
  On load, ledger entries beyond the disk journal's last seq (a rolled-back release writes only there) are
  appended to disk first, within `:agent_catch_up_ms` (2 s), and skipped when the ledger does not answer.
- `agent/journal/audit.ex` (new): background copy to the ledger, per-session offset in `ledger.ack`, retry
  with backoff, catch-up at start. An outage holds no session.
- `agent/journal/ledger.ex`: `load_after/2`.
- `agent/journal/file.ex`: `writer_live?/1`, `stored?/1`, `frames_after/2`, `import_history/2`, `ack/1`, `put_ack/2`.
- `agent/journal.ex`: `default/0` is the configured journal, else `Journal.Tee`.
- `agent/recovery.ex` (new, Origin: wanda): boot takes up sessions with work pending in the last 24 h, one at a
  time; not child sessions, not given-up ones, not unreadable journals.
- `agent/warden.ex` (new, Origin: wanda): `gave_up` / `revived` journal records, `revive/2`.
- `agent/reviver.ex`: backoff 250 ms to 30 s, gives up on the 5th consecutive failure, stable after 30 s,
  clean exit resets the count; the boot rescan moved to `Recovery`.
- `agent/supervisor.ex`: `Journal.Audit` and `Recovery` last (still `rest_for_one`); `Agent.Guests` before
  `Jobs` (for phase 219).
- `agent/session.ex` (by lane Approvals215): a given-up session does not start, status `gave_up`, a new
  session does not load its journal.
- `config/runtime.exs`: `COSMO_GUESTS_ENV` (lane Guests219), `COSMO_AGENT_RULES` (lane Approvals215).
- `config/test.exs`: tests use the memory journal by default and a temporary journal root.
- Tests: `test/agent/recovery_test.exs`, `test/agent/journal_tee_test.exs`.

## Verification
- `mix test test/agent test/cosmo_host`: 272 passed, 2 excluded (three runs).
- Full suite not run (orchestrator).

## Configuration (all have defaults)
`:agent_journal_dir` (`~/.omega-host/journal`), `:agent_recover_within_ms` (86400000),
`:agent_recover_every_ms` (200), `:agent_revive_ms` ({250, 30000}), `:agent_stable_ms` (30000), `:agent_catch_up_ms` (2000).

## Live check
- 216.4 passed on release `92359bccff2f` (2026-12-28): boot recovery resumed the turn after SIGKILL, the input
  appeared once and no tool ran. Details: `.planning/milestones/v24-MILESTONE-AUDIT.md`.

## Remains
- Given-up sessions are revived with `POST /agent/sessions/:id/revive` or from `/console/approvals`.
- After a rollback, entries the old release wrote whose seq is not above the disk journal's last are not
  taken over (only seqs beyond it are appended).

## PR #319 review fixes
- F-2: a give-up still to be written is dropped by a revival.
- F-3: ledger entries that cannot be written to disk fail the load (unless another process is writing them).
- F-4: revivals of one session are serialized.
- F-5: a journal that stays unreadable no longer keeps the other source's sessions from being taken up.
- F-11: each session that fails to copy to the ledger has its own retry timer.
- F-26: a ledger-only session's history is written to disk when it is loaded, so appends never ask the ledger;
  ledger reads are limited to `:agent_ledger_read_ms` (15 s), the catch-up to 2 s.
- F-24: the ledger copy mark is reset when the journal is found shorter than it.
- F-34: a source that cannot be listed is retried beside the sessions that did not answer, not before them.
- F-35: the catch-up returns only what the disk holds; a journal held by another writer is `{:error, :locked}`.
- F-37: a journal that shrinks under the ledger copy is `:reset`.
