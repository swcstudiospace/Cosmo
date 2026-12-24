defmodule CosmoHost.Connections.Continuum do
  @moduledoc """
  The five connections in the continuum (Wave 4): one graph,
  `omega-host-connections-w4`, with one node per connection, driven
  through the Wave 3 machine + bindings under the SPEC §6 driver
  discipline — so the connections appear in the Databend ledger and
  the JetStream flow like everything else in this host.

  A probe's outcome is seeded as a ledger receipt first (the evidence
  store), then the node is driven:

    * a successful read LANDs the node, with the receipt as its
      evidence (a landed node is the claim "this connection was read
      live, and here is the receipt");
    * a failed read HOLDs the node with the failure as its reason —
      never a false landed.

  A node already landed is terminal (SPEC: landed is the only
  terminal state): later probes still seed their receipts, so the
  audit trail grows without rewriting history. A held node whose
  connection later reads live is RESUMEd to its recorded origin and
  then LANDed.
  """

  alias CosmoHost.Continuum
  alias CosmoHost.Continuum.{Driver, Ledger, Node}

  @graph "omega-host-connections-w4"
  @correlation "muse-omega-prime-rewrite-20261223"

  def graph, do: @graph

  def node_id(name), do: @graph <> "/" <> name

  @doc """
  Record one probe outcome for one connection. Returns
  `{:ok, %{receipt_id, node_state, driven}}` or `{:error, reason}`.
  """
  def record(name, result) do
    node_id = node_id(name)

    with :ok <-
           Ledger.register_graph(
             @graph,
             "Omega Host — the five connections (Wave 4)",
             "omega-host"
           ),
         {:ok, receipt_id} <- seed(name, result) do
      drive(node_id, result, receipt_id)
    end
  end

  defp seed(name, result) do
    receipt_id = "rcpt-w4-#{name}-#{:os.system_time(:millisecond)}"

    {outcome, detail} =
      case result do
        {:ok, summary} -> {"reachable", "live read ok: " <> compact(summary)}
        {:error, reason} -> {"unreachable", "live read failed: " <> to_string(reason)}
      end

    case Driver.seed_receipt(receipt_id, "connection." <> name, outcome, detail, @correlation) do
      {:ok, _} -> {:ok, receipt_id}
      {:error, _} = error -> error
    end
  end

  defp drive(node_id, result, receipt_id) do
    events = actions(current_state(node_id), result, receipt_id)

    driven =
      Enum.reduce_while(events, {:ok, []}, fn event, {:ok, acc} ->
        case Driver.transition(node_id, event) do
          {:ok, record} -> {:cont, {:ok, acc ++ [record["event"]]}}
          other -> {:halt, other}
        end
      end)

    case driven do
      {:ok, taken} ->
        {:ok,
         %{
           "receipt_id" => receipt_id,
           "node_id" => node_id,
           "node_state" => current_state(node_id),
           "driven" => taken
         }}

      {:refused, why} ->
        {:error, "continuum drive refused for #{node_id}: #{why}"}

      {:error, reason} ->
        {:error, "continuum drive failed for #{node_id}: #{inspect(reason)}"}
    end
  end

  @doc """
  The events to drive for a node in `state` given a probe `result`
  (pure; unit-tested). `state` is the node's current continuum state
  or `nil` when it has no record yet.
  """
  def actions(state, {:ok, _summary}, receipt_id) do
    land = %{"type" => "LAND", "evidenceRef" => "ledger://receipts/" <> receipt_id}

    case state do
      nil -> [%{"type" => "ACTIVATE"}, land]
      "proposed" -> [%{"type" => "ACTIVATE"}, land]
      "active" -> [land]
      "held" -> [%{"type" => "RESUME"}, land]
      _other -> []
    end
  end

  def actions(state, {:error, reason}, _receipt_id) do
    hold = %{"type" => "HOLD", "reason" => to_string(reason)}

    case state do
      nil -> [%{"type" => "ACTIVATE"}, hold]
      "proposed" -> [%{"type" => "ACTIVATE"}, hold]
      "active" -> [hold]
      _other -> []
    end
  end

  # The node's current continuum state: the live process when one is
  # running, else the ledger snapshot, else nil (no record yet).
  defp current_state(node_id) do
    case Node.whereis(node_id) do
      pid when is_pid(pid) ->
        case Node.read(node_id) do
          {:ok, machine} -> Continuum.Machine.state(machine)
          {:error, _} -> nil
        end

      nil ->
        case Ledger.fetch_snapshot_row(node_id) do
          {:ok, {state, _snapshot}} -> state
          _ -> nil
        end
    end
  end

  defp compact(summary) do
    summary
    |> Enum.sort()
    |> Enum.map(fn {k, v} -> "#{k}=#{format_value(v)}" end)
    |> Enum.join(" ")
    |> String.slice(0, 300)
  end

  defp format_value(v) when is_map(v),
    do: v |> Enum.sort() |> Enum.map(fn {k, x} -> "#{k}:#{x}" end) |> Enum.join(",")

  defp format_value(v) when is_list(v), do: Enum.join(v, ",")
  defp format_value(v), do: to_string(v)
end
