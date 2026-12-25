defmodule CosmoHost.Metrics do
  @moduledoc """
  The host's metrics in the Prometheus text format. Turns, tool calls and model
  requests are counted from the agent engine's `[:cosmo, :agent, ...]`
  telemetry events since this process started; the rest is read at scrape time.
  """

  use GenServer

  alias CosmoHost.Continuum.Ledger
  alias CosmoHost.{Dispatch, Readiness}

  @table __MODULE__
  @counted [:turn, :tool, :model]
  @events for kind <- @counted, phase <- [:stop, :exception], do: [:cosmo, :agent, kind, phase]
  @counters [
    {:turn, "cosmo_agent_turns_total", "reason", "Agent turns ended, by reason."},
    {:tool, "cosmo_agent_tool_calls_total", "outcome", "Agent tool calls, by outcome."},
    {:model, "cosmo_agent_model_requests_total", "outcome", "Agent model requests, by outcome."}
  ]

  @spec start_link(term()) :: GenServer.on_start()
  def start_link(arg), do: GenServer.start_link(__MODULE__, arg, name: __MODULE__)

  @impl true
  def init(_arg) do
    :ets.new(@table, [:named_table, :public, write_concurrency: true])
    # A handler left by a killed predecessor is replaced.
    _ = :telemetry.detach(__MODULE__)
    :ok = :telemetry.attach_many(__MODULE__, @events, &__MODULE__.handle_event/4, nil)
    {:ok, nil}
  end

  @doc false
  def handle_event([:cosmo, :agent, kind, phase], _measurements, metadata, _config) do
    key = {kind, label(value(kind, phase, metadata))}
    :ets.update_counter(@table, key, 1, {key, 0})
  end

  @doc "Every metric, in the Prometheus text exposition format."
  @spec render() :: iodata()
  def render do
    counts = @table |> :ets.tab2list() |> Enum.sort()

    [
      gauge("cosmo_agent_sessions_running", "Agent session processes running.", sessions()),
      for {kind, name, label, help} <- @counters do
        [
          header(name, help, "counter"),
          for {{^kind, value}, count} <- counts do
            [name, "{", label, "=\"", value, "\"} ", Integer.to_string(count), "\n"]
          end
        ]
      end,
      gauge(
        "cosmo_dispatch_in_flight",
        "Dispatched work orders not yet finished; absent when the ledger cannot say.",
        dispatch_in_flight()
      ),
      gauge("cosmo_beam_memory_bytes", "Memory allocated by the BEAM.", :erlang.memory(:total)),
      gauge("cosmo_beam_processes", "Processes on the BEAM.", :erlang.system_info(:process_count))
    ]
  end

  defp value(_kind, :exception, _metadata), do: "exception"
  defp value(:turn, :stop, metadata), do: metadata[:reason] || metadata[:outcome]
  defp value(:model, :stop, metadata), do: metadata[:outcome]

  defp value(:tool, :stop, metadata) do
    case metadata do
      %{outcome: outcome} when outcome != nil -> outcome
      %{ok: true} -> "ok"
      %{ok: false} -> "error"
      _ -> nil
    end
  end

  # Only short plain words become label values: no escaping, bounded series.
  defp label(nil), do: "unknown"

  defp label(value) when is_atom(value) and not is_boolean(value),
    do: label(Atom.to_string(value))

  defp label(value) when is_binary(value),
    do: if(Regex.match?(~r/\A[\w.:-]{1,64}\z/, value), do: value, else: "other")

  defp label(_value), do: "other"

  defp header(name, help, type),
    do: ["# HELP ", name, " ", help, "\n# TYPE ", name, " ", type, "\n"]

  defp gauge(name, help, nil), do: header(name, help, "gauge")

  defp gauge(name, help, value),
    do: [header(name, help, "gauge"), name, " ", Integer.to_string(value), "\n"]

  defp sessions do
    if Process.whereis(CosmoHost.Agent.Registry),
      do: Registry.count(CosmoHost.Agent.Registry),
      else: 0
  end

  defp dispatch_in_flight do
    if Ledger.enabled?(), do: Readiness.bounded(&count_in_flight/0, nil)
  end

  defp count_in_flight do
    states = Enum.map_join(Dispatch.in_flight_states(), ",", &"'#{&1}'")

    case Ledger.query("SELECT count() FROM dispatches WHERE status IN (#{states})") do
      {:ok, [[n] | _]} when is_integer(n) -> n
      {:ok, [[n] | _]} when is_binary(n) -> String.to_integer(n)
      _ -> nil
    end
  end
end
