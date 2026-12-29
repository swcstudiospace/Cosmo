# Phase 217 summary: edit safety from the journal and a port-isolated core

## Changed
- `agent/shown.ex` (new, Origin: wanda): shown lines are read from the journal's `workspace_read` results that
  came before the model's last reply and after the latest summary's `through`.
- `agent/workspace.ex`: no longer a GenServer (removed from `supervisor.ex`); `edit/5` and `write/5` take the
  shown lines. A path with a newline is refused, so a name cannot pose as a read's header.
- `agent/core.ex`, `agent/core/port.ex` (Origin: wanda), `agent/core/nif.ex` (new): one interface for the turn
  core. Port core (`cosmo_turn_port`, `packet: 4`, empty environment, 1 MiB frames) is the default; the NIF is
  the fallback when the port core cannot start.
- `agent/session.ex`: uses `Core`; a core that ends under a turn is replaced and the turn is taken up from the
  journal as after a restart; on the fourth loss in one turn it ends with `kernel_lost`. A turn taken up again
  (core loss or restart) keeps its limit of model calls: the replies in the journal come off it. Passes `shown` to the
  edit tools, and `journal` to all tools (for phase 218).
- `config/config.exs`: `:agent_core`, `:agent_core_fallback`; optional `:agent_core_binary`.
- `deploy/release.sh`, `.github/workflows/host-ci.yml`: build the binary into `priv/native/cosmo_turn_port`.
- Tests: `test/agent/core_test.exs`, `test/agent/shown_test.exs` (new); `workspace_test.exs`, `guests_test.exs`.

## Behaviour changes
- A read and an edit in the same reply: the edit is refused.
- Lines read before a compaction summary no longer count as shown.
- The 256-files-per-session limit on shown lines is gone.

## Verification
- `mix test test/agent test/cosmo_host_web`: 328 passed, 2 excluded.
- `mix compile --warnings-as-errors --force`, `mix format`, `mix credo --only warning`, `mix sobelow` (exit 0),
  `mix dialyzer`: passed.
- `bash -n deploy/release.sh`: ok. No release was run; host CI has not run.

## Note
- A local checkout without `priv/native/cosmo_turn_port` uses the NIF and logs a warning at each turn. Build it
  with the two commands in `deploy/release.sh`.

## Phase 227 dispositions (2026-12-28)

Against `main` `62fb624c`; full census: `.planning/phases/227-code-quality-census/227-SUMMARY.md`.

- CQ227-43 No release run and host CI not run: **fixed** — released 92359bcc (v24 audit); CI ran on #321.
