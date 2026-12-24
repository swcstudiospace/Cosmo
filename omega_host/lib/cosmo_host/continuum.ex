defmodule CosmoHost.Continuum do
  @moduledoc """
  The Graph Phase Continuum inside the Cosmo host (Wave 3).

  Kernel SPEC 1.0.0 / phase machine 1.1.0: every continuum node is an
  OTP process (`CosmoHost.Continuum.Node`) running the kernel phase
  machine (`CosmoHost.Continuum.Machine`); every transition is written,
  in SPEC §6 order, to the Databend ledger and the JetStream flow on
  the Texas plane by the `CosmoHost.Continuum.Driver`; the
  `CosmoHost.Continuum.Reconciler` proves ledger == flow == machine
  history per graph and reports divergence as a held graph, with the
  evidence, never silently.
  """

  @kernel_version "1.0.0"

  def kernel_version, do: @kernel_version
  def machine_version, do: CosmoHost.Continuum.Machine.version()

  @doc """
  ISO-8601 UTC timestamp, millisecond precision, `Z` suffix — the
  ledger's `at` format (the kernel driver's `new Date().toISOString()`
  shape).
  """
  def iso_now do
    DateTime.utc_now()
    |> DateTime.truncate(:millisecond)
    |> DateTime.to_iso8601()
  end

  @doc "The graph a node belongs to: `<graph>/<node>` — the first segment."
  def graph_of(node_id), do: node_id |> String.split("/") |> hd()
end
