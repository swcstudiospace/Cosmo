defmodule CosmoHost.Storefront.Nodes do
  @moduledoc """
  Continuum node driving for the storefront domains (DESIGN §1.7):
  candidates, listings and upsell plans are nodes on the host's
  existing phase machine — `store/candidate/<id>`,
  `store/listing/<id>`, `store/upsell/<id>` (graph `store`).

  Two driving modes, one discipline:

    * **Ledger enabled (production):** transitions go through
      `CosmoHost.Continuum.Driver`, which mirrors every taken
      transition into `continuum_transitions` and enforces the
      two-layer LAND evidence guard against `continuum_receipts`.
      Callers land with a `ledger://receipts/<id>` ref whose receipt
      the domain context seeded (`seed_land_receipt/3`).
    * **Ledger disabled (unit suite, dev):** transitions are taken
      on the node process with a commit function that appends the
      machine record to the storefront node's own history in the
      local store, and LAND's layer-2 check is the domain context's
      storefront-ledger resolution (the evaluation and provenance
      records must exist in `storefront_margin_evaluations` /
      `storefront_provenance_records`). The machine's own layer-1
      guard (a non-empty evidence ref) applies in both modes.

  Either way a refusal changes nothing and is reported, never
  routed around.
  """

  require Logger

  alias CosmoHost.Continuum.{Driver, Ledger, Machine, Node}
  alias CosmoHost.Storefront.Ledger, as: StorefrontLedger

  @graph "store"

  @doc "The graph every storefront node belongs to."
  def graph, do: @graph

  @doc "Node id for a candidate."
  def candidate_node(candidate_id), do: "store/candidate/#{candidate_id}"

  @doc "Node id for a listing."
  def listing_node(listing_id), do: "store/listing/#{listing_id}"

  @doc "Node id for an upsell plan."
  def upsell_node(plan_id), do: "store/upsell/#{plan_id}"

  @doc """
  Ensure the node process exists and (in ledger mode) the graph is
  registered. Returns `{:ok, node_id}`.
  """
  def ensure(node_id, title, owner) do
    if Ledger.enabled?() do
      case Ledger.register_graph(@graph, "Storefront", owner) do
        :ok ->
          :ok

        {:error, reason} ->
          Logger.warning("storefront: graph register failed: #{inspect(reason)}")
      end
    end

    case Node.ensure_node(node_id, title, owner) do
      {:ok, _pid} -> {:ok, node_id}
      {:error, reason} -> {:error, "could not start node #{node_id}: #{inspect(reason)}"}
    end
  end

  @doc "The node's current phase, or an error when it is not running."
  @spec state(binary()) :: {:ok, binary()} | {:error, binary()}
  def state(node_id) do
    case Node.read(node_id) do
      {:ok, machine} -> {:ok, Machine.state(machine)}
      {:error, reason} -> {:error, "node #{node_id} state unreadable: #{inspect(reason)}"}
    end
  end

  @doc """
  Take one transition. `event` is the machine event map
  (`%{"type" => "ACTIVATE"}` etc.). Returns `{:ok, record}`,
  `{:refused, why}` or `{:error, reason}` in the Driver's shapes.
  """
  @spec transition(binary(), map()) :: {:ok, map()} | {:refused, binary()} | {:error, term()}
  def transition(node_id, event) do
    event = Map.put_new(event, "at", CosmoHost.Continuum.iso_now())

    if Ledger.enabled?() do
      Driver.transition(node_id, event)
    else
      local_transition(node_id, event)
    end
  end

  defp local_transition(node_id, event) do
    case Node.ensure_node(node_id) do
      {:ok, _pid} ->
        commit = fn _machine, record ->
          append_history(node_id, record)
          {:commit, {:ok, record}}
        end

        case Node.transition(node_id, event, commit) do
          {:ok, record} -> {:ok, record}
          {:refused, state} -> {:refused, "machine refused #{event["type"]} in state #{state}"}
          {:error, reason} -> {:error, reason}
          other -> other
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp append_history(node_id, record) do
    history = node_history(node_id)
    :ets.insert(:storefront_node_history, {node_id, history ++ [record]})
    :ok
  end

  @doc "The locally-mirrored transition history for a node (ledger-disabled mode)."
  def node_history(node_id) do
    case :ets.lookup(:storefront_node_history, node_id) do
      [{_id, history}] -> history
      [] -> []
    end
  end

  @doc """
  Seed the continuum receipt a production LAND resolves against:
  the receipt id is deterministic over the evaluation, its detail
  names the evaluation and provenance records that are the landing
  evidence (DESIGN §1.7). No-op `{:ok, ref}` in ledger-disabled
  mode, where the ref is the storefront-ledger pair itself.
  """
  @spec seed_land_receipt(binary(), binary(), binary()) :: {:ok, binary()} | {:error, term()}
  def seed_land_receipt(evaluation_id, provenance_id, candidate_id) do
    if Ledger.enabled?() do
      receipt_id = "storefront-eval-#{evaluation_id}"

      detail =
        Jason.encode!(%{
          "evaluation_id" => evaluation_id,
          "provenance_id" => provenance_id,
          "candidate_id" => candidate_id
        })

      case Ledger.seed_receipt(receipt_id, "store_margin_evaluate", "landed_evidence", detail) do
        :ok -> {:ok, "ledger://receipts/#{receipt_id}"}
        {:error, _} = error -> error
      end
    else
      {:ok, "storefront://evaluations/#{evaluation_id}+provenance/#{provenance_id}"}
    end
  end

  @doc """
  Layer-2 evidence resolution in ledger-disabled mode: the ref
  must name a margin evaluation and a provenance record that both
  exist in the storefront ledger (DESIGN §1.7/§4.1 — the ref must
  resolve in the ledger).
  """
  @spec evidence_resolves?(binary()) :: boolean()
  def evidence_resolves?(ref) when is_binary(ref) do
    case Regex.run(~r{^storefront://evaluations/([^\+]+)\+provenance/(.+)$}, ref) do
      [_, evaluation_id, provenance_id] ->
        StorefrontLedger.get("storefront_margin_evaluations", evaluation_id) != nil and
          StorefrontLedger.get("storefront_provenance_records", provenance_id) != nil

      _ ->
        false
    end
  end

  def evidence_resolves?(_), do: false
end
