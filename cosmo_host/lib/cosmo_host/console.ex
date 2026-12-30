defmodule CosmoHost.Console do
  @moduledoc """
  Read models for the console face (Wave 6 — Phoenix LiveView).

  The face holds no state of its own and bypasses nothing: every
  function here reads the host's live surfaces at call time — the
  Wave 3 ledger + phase machine (through the Wave 5 harness reads),
  the Wave 4 connection clients, the Wave 5 HITL relay, the Swarm
  workpool graphs, and the K13 telemetry ledger — and every steering
  action the face offers is an `CosmoHost.Harness` operation, with
  the harness's own principal discipline (a consumer principal is
  refused by the harness, and the refusal is ledgered there).

  Reads return `{:ok, value} | {:error, reason}` so a page renders
  the surface's own error (e.g. the ledger disabled in the test env)
  as a panel instead of crashing the view.
  """

  alias CosmoHost.{Connections, Harness, Telemetry}
  alias CosmoHost.Connections.Continuum, as: ConnectionsContinuum
  alias CosmoHost.Continuum.Ledger
  alias CosmoHost.Harness.Relay

  @states ~w(proposed active gated held landed orphaned dormant)

  @doc "The kernel's seven states, in lifecycle order."
  def states, do: @states

  # ------------------------------------------------------------------
  # Continuum

  @doc "All registered graphs, from the ledger (the harness read)."
  def graphs, do: Harness.graphs()

  @doc """
  The nodes of one graph with their live views (state, hold origin +
  reason, gate question, evidence ref, history). A node whose view
  cannot be read is returned with state `"unknown"` and the error
  named — never silently dropped.
  """
  def graph_nodes(graph_id) do
    with {:ok, node_ids} <- Ledger.nodes_under_prefix(graph_id <> "/") do
      nodes =
        node_ids
        |> Enum.take(60)
        |> Enum.map(fn node_id ->
          case Harness.node(node_id) do
            {:ok, view} ->
              view

            {:error, reason} ->
              %{
                "node_id" => node_id,
                "state" => "unknown",
                "title" => nil,
                "owner" => nil,
                "gate_question" => nil,
                "hold_reason" => nil,
                "hold_origin" => nil,
                "evidence_ref" => nil,
                "history" => [],
                "source" => "error: #{reason}"
              }
          end
        end)

      {:ok, nodes}
    end
  end

  @doc "Held + gated nodes across the whole ledger — the board (SPEC §2: both are waits in place)."
  def attention, do: Ledger.held_gated("")

  @doc "Per-state counts for a list of node views."
  def state_counts(nodes) do
    base = Map.new(@states, &{&1, 0})

    Enum.reduce(nodes, base, fn node, acc ->
      Map.update(acc, node["state"], 0, &(&1 + 1))
    end)
  end

  # ------------------------------------------------------------------
  # Connections

  @doc "Per-connection status: client pid + last probe entry (the Wave 4 read)."
  def connections, do: Connections.status()

  @doc """
  Run one connection's live read through its supervised client and
  record the outcome in the continuum — the same path the Wave 4
  HTTP surface drives (`ConnectionController.probe`).
  """
  def probe(name) do
    with {:ok, atom} <- Connections.resolve(name),
         pid when is_pid(pid) <- Connections.Client.whereis(atom) do
      result = Connections.probe(atom)
      _record = ConnectionsContinuum.record(name, result)
      {:ok, Connections.format_result(result)}
    else
      :error -> {:error, "unknown connection: #{name}"}
      nil -> {:error, "client not running for #{name}"}
    end
  end

  @doc "Probe every connection, in ADR order. Returns `[{name, result}]`."
  def probe_all do
    Enum.map(Connections.names(), fn name -> {name, probe(name)} end)
  end

  # ------------------------------------------------------------------
  # Harness: pending gates + workpools

  @doc """
  Gates awaiting an answer. A gated node is *answerable from the
  face* only when the HITL relay holds a pending question for it
  (raised by this host's harness); a node gated by another driver
  carries its question in its snapshot and is listed as such — the
  face never invents an answer path the relay does not hold.
  """
  def pending_gates do
    case Ledger.held_gated("") do
      {:ok, rows} ->
        gates =
          rows
          |> Enum.filter(&(&1["state"] == "gated"))
          |> Enum.map(fn row ->
            base = %{
              node_id: row["node_id"],
              snapshot_question: row["gate_question"],
              question: row["gate_question"],
              receipt_id: nil,
              answerable: false
            }

            # Agent turns are answered through their session, not from here.
            case not String.starts_with?(row["node_id"], "agent-") &&
                   Relay.pending(row["node_id"]) do
              {:ok, question} ->
                %{
                  base
                  | question: question["detail"],
                    receipt_id: question["receipt_id"],
                    answerable: true
                }

              _ ->
                base
            end
          end)

        {:ok, gates}

      {:error, _} = error ->
        error
    end
  end

  @doc """
  Swarm workpools: the pool graphs (a pool is a projection over one
  correlation; its units are continuum nodes on the pool's graph),
  each with its unit views.
  """
  def pools do
    case Harness.graphs() do
      {:ok, graphs} ->
        pools =
          graphs
          |> Enum.filter(&String.contains?(&1["graph_id"], "workpool"))
          |> Enum.map(fn graph ->
            nodes =
              case graph_nodes(graph["graph_id"]) do
                {:ok, nodes} -> nodes
                {:error, _} -> []
              end

            %{graph: graph, nodes: nodes}
          end)

        {:ok, pools}

      {:error, _} = error ->
        error
    end
  end

  # ------------------------------------------------------------------
  # Telemetry

  @doc "The most recent K13 invocation-telemetry records, newest first."
  def telemetry(limit \\ 50), do: Telemetry.recent(limit)

  @doc "Harness health (binding, seam version, leg liveness)."
  def health, do: Harness.health()
end
