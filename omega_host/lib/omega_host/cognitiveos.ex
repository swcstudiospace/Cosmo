defmodule OmegaHost.Cognitiveos do
  @moduledoc """
  The CognitiveOS facade (SPEC 1.0.0): the peer layer above both the
  Continuum Kernel and the Spacetime Kernel. It answers *which state
  will this node emerge into, and on what recorded evidence?* It adds
  **no state and no event** to either kernel (§1): emergence is a
  record *about* a GATE or LAND transition, keyed to that
  transition's seq.

  Layout (mirroring the Spacetime twin):

    * `OmegaHost.Cognitiveos.Canonical` — §8.2 canonical
      serialisation and hashes (Spacetime §4 adopted wholesale);
    * `OmegaHost.Cognitiveos.Kernel` — the pure operations: the
      §4.1 exact-rational update rule, the §6.1 measures with the
      normative fixed-point `ln`, and the §6.2 level readout;
    * `OmegaHost.Cognitiveos.Store` — the insert-only artefact
      store over an injected record view (open, accrue, propagate,
      gate/land emergence, re-superpose, derived status);
    * `OmegaHost.Cognitiveos.Tables` — the four §8.1 tables as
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

  alias OmegaHost.Continuum.Driver
  alias OmegaHost.Cognitiveos.{Kernel, Runtime, Store, Tables}

  defdelegate normalise(scores), to: Kernel
  defdelegate apply_batch(weights, batch), to: Kernel
  defdelegate coherence_report(weights), to: Kernel
  defdelegate level_readout(snapshots, node_id), to: Kernel
  defdelegate open_superposition(store, view, node_id, graph_id, cut, opened_seq, specs), to: Store
  defdelegate accrue_evidence(store, view, sup_id, cut, batch), to: Store
  defdelegate propagate_coupling_evidence(store, view, sup_id, source, target, factor), to: Store
  defdelegate emerge_at_gate(store, view, sup_id, transition, designated, spacetime, receipt_id), to: Store
  defdelegate emerge_at_land(store, view, sup_id, transition, designated, spacetime, receipt_id), to: Store
  defdelegate resuperpose(store, view, node_id, transition, extra_batches), to: Store
  defdelegate superposition_status(store, sup), to: Store, as: :status
  defdelegate ensure_tables(), to: Tables

  # ------------------------------------------------------------------
  # Runtime seam (W5): the superposition lifecycle attached to the
  # host's phase lifecycle — see OmegaHost.Cognitiveos.Runtime.
  # Ships behind that module's config flag (default off).

  @doc "A fresh runtime seam state (W5) — see `OmegaHost.Cognitiveos.Runtime.new/1`."
  def runtime(opts \\ []), do: Runtime.new(opts)

  @doc "Drive one kernel event through the runtime seam, attaching the §4.3 CognitiveOS effect."
  def runtime_transition(rt, node_id, event, opts \\ []),
    do: Runtime.transition(rt, node_id, event, opts)

  @doc "The §6 level report for a node's superposition, derived from the record alone (W5)."
  def runtime_readout(rt, node_id), do: Runtime.readout(rt, node_id)

  @doc "The deterministic receipt id an emergence writes under (§5.1)."
  def emergence_receipt_id(node_id, transition_seq, kind) do
    "cog-" <>
      (Store.emergence_id(node_id, transition_seq, kind)
       |> String.replace(["/", "@", ":"], "-")) <> "-receipt"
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
  def emerge_at_gate_live(store, view, sup_id, %{"seq" => seq} = transition, designated \\ nil, spacetime \\ nil) do
    receipt_id = emergence_receipt_id(node_id_of(store, sup_id), seq, "gate")

    with {:ok, store, record} <-
           Store.emerge_at_gate(store, view, sup_id, transition, designated, spacetime, receipt_id),
         :ok <- persist(store, sup_id, record) do
      {:ok, store, record}
    else
      {:refusal, _} = refusal -> refusal
      {:error, _} = error -> error
      other -> {:error, other}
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
  def emerge_at_land_live(store, view, sup_id, %{"seq" => seq} = transition, designated \\ nil, spacetime \\ nil) do
    receipt_id = emergence_receipt_id(node_id_of(store, sup_id), seq, "land")

    with {:ok, store, record} <-
           Store.emerge_at_land(store, view, sup_id, transition, designated, spacetime, receipt_id),
         :ok <- persist(store, sup_id, record) do
      {:ok, store, record}
    else
      {:refusal, _} = refusal -> refusal
      {:error, _} = error -> error
      other -> {:error, other}
    end
  end

  defp persist(store, sup_id, record) do
    {:ok, sup} = Store.fetch_superposition(store, sup_id)
    snapshot = Store.latest_snapshot(store, sup_id)

    detail =
      "superposition_id=#{sup_id} emerged_branch_id=#{record["emerged_branch_id"]} " <>
        "transition_seq=#{record["transition_seq"]} emergence_id=#{record["emergence_id"]}" <>
        if(record["kind"] == "land", do: " evidence_ref=#{record["evidence_ref"]}", else: "")

    with :ok <- Tables.ensure_tables(),
         outcome <- Tables.insert_superposition(sup),
         true <- outcome in [:inserted, :already_recorded],
         :ok <- Tables.insert_snapshot(snapshot),
         {:ok, _} <- Driver.seed_receipt(record["emergence_receipt_id"], "cognitiveos.emergence", record["kind"], detail),
         :ok <- Tables.insert_emergence(record) do
      :ok
    else
      {:error, _} = error -> error
      other -> {:error, other}
    end
  end

  defp node_id_of(store, sup_id) do
    case Store.fetch_superposition(store, sup_id) do
      {:ok, sup} -> sup["node_id"]
      :error -> sup_id
    end
  end
end
