# Phase 218 summary: context and compaction

## Delta: Wanda phase 12 (fdaaa8c) against Cosmo

| Wanda | Cosmo before | Outcome |
| --- | --- | --- |
| `history_search` over the journal (`history.ex`) | only `session_search` (all sessions, snippets, no results of tools) | ported |
| A cut never splits a call from its result | the cut was at a turn's first input, with no check; `Provider.Prompt` could drop a call and keep its result | both fixed |
| Stable prefix, system row unchanged | `Compaction.messages/1` is already a pure function of the records | stated and tested |
| Planned compaction in the Rattle core (`core/compact`): drop useless results, trim, cut to a token window | one model summary past `:agent_compact_bytes` | not ported (different design; out of scope) |
| `drop`/`trim`/`shape`/`uncut`/`shrinking`/`cut_shrinks?`, job read offsets across cuts | none | not ported: they carry out the core's plan |
| Model-free `fallback/2` summary and `bound/2` | a failed summary is retried later; the prompt ceiling omits the oldest meanwhile, and `history_search` reads them | not ported |
| Host refuses a differing tool declared as `history_search` | no reserved names; `Tools.validate/1` rejects duplicates | not ported |

## Changed
- `agent/history.ex` (new, Origin: wanda): `run(args, journal, session_id)` over inputs, replies and tool
  results; `summary` records and the tool's own rows are not searched.
- `agent/tools/history.ex` (new, Origin: wanda): the `history_search` tool (read, allow).
- `agent/tools.ex`: in the default tools; `journal` in the context type.
- `agent/session.ex` (made by lane EditSafety217): `journal: state.journal` in the tool context.
- `agent/compaction.ex`: `through` stops before a call whose result stays verbatim; the summary message
  names `history_search`.
- `agent/provider/prompt.ex` (assigned by Main): a call and its results are kept or omitted together; when
  the newest such group alone is too large, its messages are each cut to an equal share.
- Tests: `test/agent/history_test.exs` (new), `test/agent/compaction_test.exs`.

## Wanda test cases
Ported (`history_test.exs`): query finds what was summarised; literal matching; row and id pages; calls
answered one at a time; refused arguments. Added: a live session finds a summarised-away detail.

Not ported:
- `history_test`: "a declared history_search may differ..." (no Host or reserved tool name in Cosmo).
- `compaction_test`: useless results; job reads replace nothing; short fields; atom keys; uncut range;
  trimmed write and edit lines; dropped result note; trimming ends; drop/trim idempotence; only what
  shrinks; cut shrinks; job offsets; index outside the context (all test the unported drop/trim/cut plan).
- `compaction_test`: the three `fallback` cases and "a bound cuts between characters" (no fallback;
  `Prompt.truncate/2` is the existing character-safe cut).
- `compaction_test` "a cut keeps the notices and the latest input": Cosmo has no notices; carrying the
  latest input is existing behaviour.
- `core/session/test/compaction_*`: test the unported core planner.

## Verification
- `mix test` of compaction, history, muse_provider, session_search, session, delegate, engine, planning,
  superpose, builtin_tools, workspace and bounded_surface tests: passed.
- `mix format --check-formatted` on the changed files: clean.
- Full suite not run (orchestrator).

## Phase 227 dispositions (2026-12-28)

Against `main` `62fb624c`; full census: `.planning/phases/227-code-quality-census/227-SUMMARY.md`.

- CQ227-44 Wanda planner, drop/trim and fallback summary not ported: **refused** — different compaction design; out of the phase's scope, reasons in the record.
