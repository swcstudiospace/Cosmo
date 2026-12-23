defmodule OmegaHost.Connections.Client do
  @moduledoc """
  One supervised client process per connection (Wave 4). The process
  owns no socket — the estate's surfaces are request/response seams
  (scripts, loopback MCP, a CLI) — it owns the connection's probe
  state: the last live read's result and when it ran. Supervision is
  the connection discipline: if the client dies, its supervisor
  raises it again and the next probe re-establishes the read from
  scratch, with no host intervention (proven in this wave's receipts
  by killing each client and probing again).
  """

  use GenServer

  alias OmegaHost.Continuum

  # ------------------------------------------------------------------
  # Lifecycle

  def child_spec({name, transport}) do
    %{
      id: {__MODULE__, name},
      start: {__MODULE__, :start_link, [{name, transport}]},
      restart: :permanent
    }
  end

  def start_link({name, transport}) do
    GenServer.start_link(__MODULE__, {name, transport}, name: via(name))
  end

  def via(name), do: {:via, Registry, {OmegaHost.Connections.Registry, name}}

  def whereis(name) do
    case Registry.lookup(OmegaHost.Connections.Registry, name) do
      [{pid, _}] -> pid
      [] -> nil
    end
  end

  # ------------------------------------------------------------------
  # Client API

  @doc "Run the connection's live read now; returns the transport result."
  def probe(name), do: GenServer.call(via(name), :probe, 200_000)

  @doc "The last probe entry (`%{result, at}`), or `nil` if never probed."
  def last(name) do
    GenServer.call(via(name), :last)
  catch
    :exit, _ -> nil
  end

  # ------------------------------------------------------------------
  # Server

  @impl true
  def init({name, transport}) do
    {:ok, %{name: name, transport: transport, last: nil}}
  end

  @impl true
  def handle_call(:probe, _from, state) do
    result = state.transport.read()
    entry = %{result: result, at: Continuum.iso_now()}
    {:reply, result, %{state | last: entry}}
  end

  def handle_call(:last, _from, state) do
    {:reply, state.last, state}
  end
end
