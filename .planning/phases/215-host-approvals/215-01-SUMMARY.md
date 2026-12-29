# 215-01 summary: host approvals

## Changed
- `agent/policy/rules.ex` (new, Origin: wanda): operator rules (`config :cosmo_host, :agent_rules`: nil, absolute path of `{"tools": {name: allow|ask|deny}}`, or `{module, opts}`), 2 s timeout; unreadable, slow or malformed denies every tool. Read as each turn opens; replaces the declared decisions sent to the core.
- `agent/session.ex`: the kernel gets `mode` at open and on each switch. Approvals survive a restart: calls still waiting are put to the new kernel under their ids (no model request, no second assistant row) and asked again; earlier denials stay denied. Stopped sessions report their pending approvals. The "was awaiting approval when the host restarted" note is gone. For 216: `gave_up` stops init and shows in the summary; a new session loads no journal.
- `agent/policy.ex`, `guards/plan_mode.ex`: one plan-mode line for core and guard; `plan_write` is declared `read` to the core.
- Web: `/console/approvals` (`ApprovalsLive`, nav link), `GET /agent/approvals`, `POST /agent/sessions/:id/revive` (given-up sessions, also a button on the page). Answers use the existing `POST /agent/sessions/:id/approvals/:call_id`. `cosmo_host_web/approvals.ex` (new).
- Tests: `test/agent/approvals_test.exs`, `test/cosmo_host_web/approvals_test.exs`; the restart-note test in `engine_test.exs` removed.

## Verification
- `mix test` of `test/cosmo_host_web`, approvals, session, engine, agent_api, policy tests: 127 passed (seeds 1-3).
- `mix sobelow --threshold medium --skip --exit medium`: exit 0.
- Full `mix test` not run (orchestrator).

## Wanted config
- `config/runtime.exs`: `config :cosmo_host, :agent_rules, System.get_env("COSMO_AGENT_RULES")` (unset means no rules file).

## Phase 227 dispositions (2026-12-28)

Against `main` `62fb624c`; full census: `.planning/phases/227-code-quality-census/227-SUMMARY.md`.

- CQ227-42 `COSMO_AGENT_RULES` wiring wanted: **fixed** — 3488f59b (#319), `config/runtime.exs`.
