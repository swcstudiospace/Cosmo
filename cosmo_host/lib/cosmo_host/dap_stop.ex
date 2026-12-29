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
  """
  def stub, do: :ok
end
