defmodule CosmoHost.Cognitiveos.RuntimeServer do
  @moduledoc """
  The held CognitiveOS runtime (50 logic upgrades, L-19 readiness).

  `CosmoHost.Cognitiveos.Runtime` is a pure seam: a caller builds
  a `%Runtime{}`, drives transitions through it, and threads the
  state back. Nothing in the running host held one, so the seam
  could never attach to a real phase lifecycle. This server is
  the holder: it keeps one `%Runtime{live: true}` (the production
  driver, `Driver.transition_with_seq/2`, with Tables-layer
  persistence on the emergence paths) and serves transitions
  against it, normalising the seam's replies to the
  `CosmoHost.Continuum.Driver.transition/2` shape
  (`{:ok, result} | {:refused, why} | {:error, reason}`) so a
  routed caller drops in without a shape change.

  Readiness, not activation: the server runs regardless of the
  flag, but the routed production path — the facade's
  `route_transition/3`, used by `CosmoHost.Harness` at its four
  transition sites — consults `Runtime.enabled?/0` first, and
  the flag still defaults off: with the flag off every routed
  call goes to the Driver directly and this server is never
  called. Activation is the flag flip plus the
  superposition-opening policy for production nodes, both gated
  future steps (the register's A6 scope), not this wiring.

  Caller scope: the Harness is the host's phase-lifecycle driver,
  the caller the seam's moduledoc names ("the superposition
  lifecycle attached to the host's phase lifecycle"). Data Mesh's
  own node drives and the Superpose archive's default driver keep
  the direct Driver path — routing them is a separate design
  choice, not swept in here.

  State note: the held runtime's store is the seam's working
  record (the transitions it drove, superpositions opened
  against it). A restart rebuilds it empty; the ledger remains
  the record of what the driver drove. Pre-activation — no
  superpositions are opened in production — that is the honest
  posture; persistence of the seam's own store belongs to the
  gated activation design.
  """

  use GenServer

  alias CosmoHost.Cognitiveos.Runtime

  # ------------------------------------------------------------------
  # Client

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  def child_spec(opts) do
    %{
      id: __MODULE__,
      start: {__MODULE__, :start_link, [opts]},
      type: :worker
    }
  end

  @doc """
  Drive one kernel event on one node through the held runtime,
  attaching the §4.3 CognitiveOS effect. Replies in the
  `Driver.transition/2` shape: `{:ok, result}` (the result
  carries the transition plus its emergence/currency fields),
  `{:refused, why}` or `{:error, reason}`.
  """
  @spec transition(GenServer.server(), String.t(), map(), keyword()) ::
          {:ok, map()} | {:refused, term()} | {:error, term()}
  def transition(server \\ __MODULE__, node_id, event, opts \\ []) do
    GenServer.call(server, {:transition, node_id, event, opts})
  end

  @doc "The held runtime itself (readouts, tests)."
  @spec runtime(GenServer.server()) :: Runtime.t()
  def runtime(server \\ __MODULE__), do: GenServer.call(server, :runtime)

  # ------------------------------------------------------------------
  # Server

  @impl true
  def init(opts) do
    runtime = Keyword.get(opts, :runtime) || Runtime.new(live: true)
    {:ok, %{runtime: runtime}}
  end

  @impl true
  def handle_call({:transition, node_id, event, opts}, _from, state) do
    case Runtime.transition(state.runtime, node_id, event, opts) do
      {:ok, runtime, result} -> {:reply, {:ok, result}, %{state | runtime: runtime}}
      {:refused, why, runtime} -> {:reply, {:refused, why}, %{state | runtime: runtime}}
      {:error, reason, runtime} -> {:reply, {:error, reason}, %{state | runtime: runtime}}
    end
  end

  def handle_call(:runtime, _from, state), do: {:reply, state.runtime, state}
end
