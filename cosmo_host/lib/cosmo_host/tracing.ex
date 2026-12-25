defmodule CosmoHost.Tracing do
  @moduledoc """
  The newest spans of the agent engine, kept in memory.

  It listens for the `:stop` and `:exception` events of the
  `[:cosmo, :agent, :turn | :model | :tool | :journal]` telemetry spans and
  keeps the last 2,000 in an ETS table. Metadata carries `trace_id`
  (`"<session>/<turn>"`), `session_id`, `turn` and, where they apply, `name`,
  `outcome`, `reason` (turn) and `ok` (tool). Nothing else is kept: no
  arguments, no content. Tracing is optional: without this process the engine
  runs the same and `recent/1` is empty.
  """

  use GenServer

  @table __MODULE__
  @limit 2_000
  @events for kind <- [:turn, :model, :tool, :journal],
              phase <- [:stop, :exception],
              do: [:cosmo, :agent, kind, phase]
  @metadata [:trace_id, :session_id, :turn, :name, :outcome, :reason, :ok]

  @spec start_link(term()) :: GenServer.on_start()
  def start_link(arg), do: GenServer.start_link(__MODULE__, arg, name: __MODULE__)

  @doc "The number of spans kept."
  def limit, do: @limit

  @doc """
  The kept spans whose `trace_id` starts with `trace_prefix`, oldest first, as
  JSON-encodable maps. `""` gives all of them.
  """
  @spec recent(String.t()) :: [map()]
  def recent(trace_prefix) when is_binary(trace_prefix) do
    for {_seq, span} <- :ets.tab2list(@table),
        String.starts_with?(span["trace_id"] || "", trace_prefix),
        do: span
  rescue
    ArgumentError -> []
  end

  @impl true
  def init(_arg) do
    Process.flag(:trap_exit, true)
    :ets.new(@table, [:ordered_set, :public, :named_table, write_concurrency: true])
    _ = :telemetry.detach(__MODULE__)

    :ok =
      :telemetry.attach_many(__MODULE__, @events, &__MODULE__.handle_event/4, :atomics.new(1, []))

    {:ok, nil}
  end

  @impl true
  def terminate(_reason, _state), do: :telemetry.detach(__MODULE__)

  @doc false
  # Runs in the emitting process.
  def handle_event([:cosmo, :agent, kind, phase], measurements, metadata, counter) do
    seq = :atomics.add_get(counter, 1, 1)
    :ets.insert(@table, {seq, span(kind, phase, measurements, metadata)})
    :ets.delete(@table, seq - @limit)
  end

  defp span(kind, phase, measurements, metadata) do
    base = %{
      "span" => Atom.to_string(kind),
      "event" => Atom.to_string(phase),
      "at" => DateTime.to_iso8601(DateTime.utc_now())
    }

    base =
      case measurements do
        %{duration: duration} when is_integer(duration) ->
          Map.put(base, "duration_us", System.convert_time_unit(duration, :native, :microsecond))

        _ ->
          base
      end

    Enum.reduce(@metadata, base, fn key, span ->
      case Map.get(metadata, key) do
        nil -> span
        value -> Map.put(span, Atom.to_string(key), plain(value))
      end
    end)
  end

  defp plain(value) when is_boolean(value) or is_number(value), do: value
  defp plain(value) when is_atom(value), do: Atom.to_string(value)

  defp plain(value) when is_binary(value) do
    if String.valid?(value), do: value, else: inspect(value, limit: 20)
  end

  defp plain(value), do: inspect(value, limit: 20, printable_limit: 500)
end
