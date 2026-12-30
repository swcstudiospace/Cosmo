defmodule CosmoHost.Continuum do
  @moduledoc """
  The Graph Phase Continuum inside the Cosmo host (Wave 3).

  Kernel SPEC 1.0.0 / phase machine 1.3.0: every continuum node is an
  OTP process (`CosmoHost.Continuum.Node`) running the kernel phase
  machine (`CosmoHost.Continuum.Machine`); every transition is written,
  in SPEC §6 order, to the Databend ledger and the JetStream flow on
  the Texas plane by the `CosmoHost.Continuum.Driver`; the
  `CosmoHost.Continuum.Reconciler` proves ledger == flow == machine
  history per graph and reports divergence as a held graph, with the
  evidence, never silently.

  Machine 1.2.0 adds the lease mechanic (edge-case fixes W1):
  `active` nodes hold a heartbeat lease naming their holder
  (`CosmoHost.Continuum.Lease`); a lapsed lease fires EXPIRE into the
  new `orphaned` phase, from which ADOPT or STOP proceed; TRANSFER is
  the recorded succession; and `CosmoHost.Continuum.Reaper` closes
  records past a 7-day terminal TTL cross-scope, by transition, never
  by delete. `CosmoHost.Continuum.Sweeper` runs both on a tick.

  Edge-case fixes W2 add the mechanics around the machine, no new
  phase or event: `CosmoHost.Continuum.Attempts` (attempt budget
  with failure fingerprinting — identical failures at budget force
  a HOLD whose only return is REPROPOSE), sticky held/landed at the
  ledger's snapshot chokepoint (`Ledger.terminal_write_check/2`
  refuses a write that would mutate a terminal node), the closure
  invariant (`CosmoHost.Continuum.Closure`, a sweeper leg: a parent
  whose children all landed lands on their evidence or holds with
  a reason within one cycle), and the LAND evidence guard on the
  node's unmirrored path, so no writer lands without a
  ledger-resolvable reference.

  Machine 1.3.0 adds the `dormant` phase and gates that can die
  (edge-case fixes W3): a node enters `dormant` only with a named
  wake condition and a check-in cadence (`CosmoHost.Continuum.Dormancy`)
  — displayed as dormant everywhere, never as running, never as
  stopped; WAKE returns it to the phase it slept from, and a lapsed
  cadence orphans it by the same EXPIRE as a lapsed lease. GATE
  records carry (question, owner, expiry, subject); the sweeper's
  gate leg (`CosmoHost.Continuum.Gates`) holds a gate whose subject
  has landed or been retired with reason "gate subject gone", and
  re-surfaces an expired gate exactly once as a Decision receipt.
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

  @doc """
  Whether `id` is usable as a graph, node or node-name id: a non-empty string
  without whitespace, control characters, the NATS wildcards `*` and `>`, or an
  empty `.`- or `/`-separated token (ids become flow subjects).
  """
  def valid_id?(id) when is_binary(id) do
    String.valid?(id) and Regex.match?(~r/\A[^\s\x00-\x1F\x7F*>]+\z/, id) and
      "" not in String.split(id, [".", "/"])
  end

  def valid_id?(_id), do: false

  @doc "A `valid_id?/1` id without `/`: `graph_of/1` reads the graph as the first segment."
  def valid_graph_id?(id), do: valid_id?(id) and not String.contains?(id, "/")

  @doc "A `valid_graph_id?/1` id without `.`, which would split the node's flow subject."
  def valid_node_name?(id), do: valid_graph_id?(id) and not String.contains?(id, ".")

  @doc "The graph a node belongs to: `<graph>/<node>` — the first segment."
  def graph_of(node_id), do: node_id |> String.split("/") |> hd()
end
