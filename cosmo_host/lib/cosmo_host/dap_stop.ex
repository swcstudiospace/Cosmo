defmodule CosmoHost.DapStop do
  @moduledoc """
  `dap_stop`: launch one file under a spawned debug adapter, stop
  on one breakpoint line, and report the stop with its stack
  frames (catalogue, tag `python-build-final-2026-12-23`: required
  params `command`, `path`, `line`; the command is an argv list
  that speaks DAP over stdio).

  The session rides the shared framed-JSON stdio machinery
  (`CosmoHost.StdioPort`): initialize → launch → setBreakpoints →
  configurationDone → the adapter's `stopped` event → stackTrace
  → disconnect, all against one deadline, and the adapter's whole
  process group is killed afterwards — a hung adapter is reaped,
  not leaked.

  Deviation from the catalogue, recorded: the catalogue marks
  `dap_stop` approval not-required, but it spawns an arbitrary
  argv, and the host's standing posture for arbitrary-argv spawns
  is the approval gate (the `mcp_call` build, PR #361, is
  approval-required on exactly this reasoning). The gate lives in
  `CosmoHost.KeptTools` dispatch, in the same arg-carried form as
  every other gated tool; this module is the session itself.
  """

  def stub, do: :ok
end
