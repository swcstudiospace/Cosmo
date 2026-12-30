defmodule CosmoHost.Cognitiveos do
  @moduledoc """
  The CognitiveOS facade (SPEC 1.0.0): the peer layer above both the
  Continuum Kernel and the Spacetime Kernel. It answers *which state
  will this node emerge into, and on what recorded evidence?* It adds
  **no state and no event** to either kernel (§1): emergence is a
  record *about* a GATE or LAND transition, keyed to that
  transition's seq.

  Layout (mirroring the Spacetime twin):

    * `CosmoHost.Cognitiveos.Canonical` — §8.2 canonical
      serialisation and hashes (Spacetime §4 adopted wholesale);
    * `CosmoHost.Cognitiveos.Kernel` — the pure operations: the
      §4.1 exact-rational update rule, the §6.1 measures with the
      normative fixed-point `ln`, and the §6.2 level readout;
    * `CosmoHost.Cognitiveos.Store` — the insert-only artefact
      store over an injected record view (open, accrue, propagate,
      gate/land emergence, re-superpose, derived status);
    * `CosmoHost.Cognitiveos.Tables` — the four §8.1 tables as
      Databend DDL in the host's style, Ledger-backed inserts.

  The live emergence functions below compose the existing host
  patterns: the kernel `Driver` has driven the transition (its §6
  order unchanged) and, in a both-layers host, the Spacetime
  collapse has been written (§2.3 write order); the CognitiveOS
  layer then writes the `cognitiveos.emergence` receipt (§5.1, via
  `Driver.seed_receipt`) plus the superposition/snapshot/emergence
  rows, citing the Spacetime collapse by id when one is supplied.
  If the kernel transition refuses, no emergence is written (§5.3).
  """

  alias CosmoHost.Continuum.Driver
  alias CosmoHost.Cognitiveos.{Kernel, Runtime, RuntimeServer, Store, Tables}

  defdelegate normalise(scores), to: Kernel
  defdelegate apply_batch(weights, batch), to: Kernel
  defdelegate coherence_report(weights), to: Kernel
  defdelegate coherence_report(store, sup_id, snapshot_seq), to: Store
  defdelegate level_readout(store, sup_id), to: Store

  defdelegate open_superposition(store, view, node_id, graph_id, cut, opened_seq, specs),
    to: Store

  defdelegate accrue_evidence(store, view, sup_id, cut, batch), to: Store
  defdelegate propagate_coupling_evidence(store, view, sup_id, source, target, factor), to: Store

  defdelegate emerge_at_gate(store, view, sup_id, transition, designated, spacetime, receipt_id),
    to: Store

  defdelegate emerge_at_land(store, view, sup_id, transition, designated, spacetime, receipt_id),
    to: Store

  defdelegate resuperpose(store, view, node_id, transition, extra_batches), to: Store
  defdelegate superposition_status(store, sup), to: Store, as: :status
  defdelegate ensure_tables(), to: Tables

  # ------------------------------------------------------------------
  # Runtime seam (W5): the superposition lifecycle attached to the
  # host's phase lifecycle — see CosmoHost.Cognitiveos.Runtime.
  # Ships behind that module's config flag (default off).

  @doc "A fresh runtime seam state (W5) — see `CosmoHost.Cognitiveos.Runtime.new/1`."
  def runtime(opts \\ []), do: Runtime.new(opts)

  @doc "Drive one kernel event through the runtime seam, attaching the §4.3 CognitiveOS effect."
  def runtime_transition(rt, node_id, event, opts \\ []),
    do: Runtime.transition(rt, node_id, event, opts)

  @doc """
  Route one kernel event (L-19 readiness): through the held
  runtime seam (`RuntimeServer`) when `Runtime.enabled?/0` is
  on, straight to the Driver when it is off — the off path is
  the pre-L-19 behaviour exactly. Replies in the
  `Driver.transition/2` shape either way. The `:runtime_server`
  option names the server (tests); production callers take the
  supervised default.
  """
  def route_transition(node_id, event, opts \\ []) do
    if Runtime.enabled?() do
      server = Keyword.get(opts, :runtime_server, RuntimeServer)
      RuntimeServer.transition(server, node_id, event, opts)
    else
      Driver.transition(node_id, event)
    end
  end

  @doc "The §6 level report for a node's superposition, derived from the record alone (W5)."
  def runtime_readout(rt, node_id), do: Runtime.readout(rt, node_id)

  @doc "The deterministic receipt id an emergence writes under (§5.1)."
  def emergence_receipt_id(node_id, transition_seq, kind) do
    "cog-" <>
      escape_component(node_id) <>
      "-" <>
      Integer.to_string(transition_seq) <> "-emerge-" <> escape_component(kind) <> "-receipt"
  end

  # Percent-escaping `-` and the structural separators makes the
  # encoding injective: distinct (node, seq, kind) triples never
  # collide (e.g. "g/n" vs "g-n").
  defp escape_component(value) do
    value
    |> String.codepoints()
    |> Enum.map_join("", fn
      "%" -> "%25"
      "-" -> "%2D"
      "/" -> "%2F"
      "@" -> "%40"
      ":" -> "%3A"
      char -> char
    end)
  end

  # ------------------------------------------------------------------
  # Live emergence (plane-backed; the pure guards are Store's)

  @doc """
  Gate emergence against the live ledger, after the driver has
  driven the GATE transition (and, in a both-layers host, after the
  Spacetime gate collapse): seeds the `cognitiveos.emergence`
  receipt and inserts the superposition/snapshot/emergence rows
  (§5.1). `view` carries the recorded transition and the §5.3(b)
  facts, exactly as the pure store consumes them. `spacetime` is
  `%{"collapse_id" => _, "assembly_id" => _}` or nil (§2.3).
  """
  def emerge_at_gate_live(
        store,
        view,
        sup_id,
        %{"seq" => seq} = transition,
        designated \\ nil,
        spacetime \\ nil
      ) do
    receipt_id = emergence_receipt_id(node_id_of(store, sup_id), seq, "gate")

    case Store.emerge_at_gate(store, view, sup_id, transition, designated, spacetime, receipt_id) do
      {:ok, store, record} ->
        case persist(store, sup_id, record) do
          :ok -> {:ok, store, record}
          {:error, reason} -> {:error, reason, store}
        end

      {:refusal, _} = refusal ->
        refusal
    end
  end

  @doc """
  Land emergence against the live ledger, after the driver has
  driven the LAND transition. The CognitiveOS driver-layer rule
  (§5.3(b)): the superposition must be **current and settled** at
  the LAND cut — checked in the pure store against the view; a
  stale or unsettled superposition is a named refusal, never a
  mirrored emergence. This rule does not amend the kernel's LAND
  evidence guard (§1), which the driver has already applied in full.
  """
  def emerge_at_land_live(
        store,
        view,
        sup_id,
        %{"seq" => seq} = transition,
        designated \\ nil,
        spacetime \\ nil
      ) do
    receipt_id = emergence_receipt_id(node_id_of(store, sup_id), seq, "land")

    case Store.emerge_at_land(store, view, sup_id, transition, designated, spacetime, receipt_id) do
      {:ok, store, record} ->
        case persist(store, sup_id, record) do
          :ok -> {:ok, store, record}
          {:error, reason} -> {:error, reason, store}
        end

      {:refusal, _} = refusal ->
        refusal
    end
  end

  defp persist(store, sup_id, record) do
    {:ok, sup} = Store.fetch_superposition(store, sup_id)

    # A recorded emergence is refused before any write: the receipt seed is a
    # REPLACE and would overwrite the recorded one (I11).
    with :ok <- Tables.ensure_tables(),
         :ok <- Tables.check_emergence_absent(record["emergence_id"]) do
      case Tables.insert_superposition(sup) do
        outcome when outcome in [:inserted, :already_recorded] ->
          with :ok <- insert_all_snapshots(store, sup_id),
               {:ok, _} <-
                 Driver.seed_receipt(
                   record["emergence_receipt_id"],
                   "cognitiveos.emergence",
                   record["kind"],
                   Store.receipt_detail(record)
                 ),
               :ok <- Tables.insert_emergence(record) do
            :ok
          end

        {:error, _} = error ->
          error
      end
    else
      {:error, _} = error -> error
    end
  end

  defp insert_all_snapshots(store, sup_id) do
    Enum.reduce_while(Store.snapshots_for(store, sup_id), :ok, fn snapshot, :ok ->
      case Tables.insert_snapshot(snapshot) do
        outcome when outcome in [:ok, :already_recorded] -> {:cont, :ok}
        {:error, _} = error -> {:halt, error}
        other -> {:halt, {:error, other}}
      end
    end)
  end

  defp node_id_of(store, sup_id) do
    case Store.fetch_superposition(store, sup_id) do
      {:ok, sup} -> sup["node_id"]
      :error -> sup_id
    end
  end
end
