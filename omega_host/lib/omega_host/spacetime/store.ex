defmodule OmegaHost.Spacetime.Store do
  @moduledoc """
  The artefact store: an in-memory model of the three insert-only
  Spacetime tables (SPEC §11) plus the `continuum_receipts` rows the
  collapse operations write (§6.2) — the twin of the Rattle kernel's
  `ArtefactStore` (W3 deviation D6), with the same rules:

    * `record_assembly/2` is idempotent: the same `assembly_id` is
      the same field, so a second record is a no-op returning the
      existing row (§6.1). It never overwrites (I8).
    * Collapses are duplicate-refusing by their deterministic
      `collapse_id` (`duplicate_collapse`, deviation D8).
    * Marks are insert-only and duplicate-refusing.
    * There is no update and no delete anywhere in this module —
      "superseded" and "cleared" are computed views (I8), and field
      status is a derived view over the collapse rows (§2.2).

  The durable form of the same three tables is
  `OmegaHost.Spacetime.Tables` (Databend DDL in the host's style);
  this store is the injected seam that makes the pure cores —
  collapse, coupling, conformance — testable in the plane-disabled
  test env (sibling design §6 constraint).
  """

  alias OmegaHost.Spacetime.Kernel

  defstruct assemblies: %{}, collapses: %{}, marks: [], receipts: %{}

  def new, do: %__MODULE__{}

  # ------------------------------------------------------------------
  # Assemblies (§6.1)

  @doc "`RecordAssembly(store, field) -> {:inserted, store} | {:already_recorded, store}` (SPEC §12)."
  def record_assembly(store, field) do
    if Map.has_key?(store.assemblies, field["assembly_id"]) do
      {:already_recorded, store}
    else
      {:inserted, put_in(store.assemblies[field["assembly_id"]], field)}
    end
  end

  def fetch_assembly(store, assembly_id), do: Map.fetch(store.assemblies, assembly_id)
  def assemblies(store), do: Map.values(store.assemblies)

  # ------------------------------------------------------------------
  # Receipts (the §6.2 model of continuum_receipts rows)

  @doc "Seed a receipt row in the store (the model's `Driver.seed_receipt`). Existing ids are kept."
  def seed_receipt(store, receipt_id, tool, outcome, detail) do
    if Map.has_key?(store.receipts, receipt_id) do
      store
    else
      put_in(store.receipts[receipt_id], %{
        "receipt_id" => receipt_id,
        "tool" => tool,
        "outcome" => outcome,
        "detail" => detail
      })
    end
  end

  def fetch_receipt(store, receipt_id), do: Map.fetch(store.receipts, receipt_id)

  @doc "Whether a `ledger://receipts/<id>` ref resolves in the store."
  def resolves?(store, "ledger://receipts/" <> receipt_id),
    do: Map.has_key?(store.receipts, receipt_id)

  def resolves?(_store, _other), do: false

  # ------------------------------------------------------------------
  # Collapse (§6.2–§6.4)

  @doc "The deterministic collapse id (§2.3): `node_id ++ \"@\" ++ transition_seq ++ \":\" ++ kind`."
  def collapse_id(node_id, transition_seq, kind),
    do: node_id <> "@" <> Integer.to_string(transition_seq) <> ":" <> kind

  @doc "Whether a string is a canonical LAND-resolving receipt ref (§2: the only such form)."
  def receipt_ref?("ledger://receipts/" <> id) when id != "", do: true
  def receipt_ref?(_other), do: false

  @doc """
  `CollapseAtGate(store, field, gate_transition, receipt_id)` (SPEC
  §12): the field must be recorded; the GATE `question` is carried
  verbatim (I4). Writes the `spacetime.collapse` receipt + the
  collapse row (§6.2). No collapse exists for ACTIVATE / RESUME /
  REPROPOSE — there is no function for them, by design (§6.3).
  """
  def collapse_at_gate(store, field, %{"seq" => seq, "question" => question}, receipt_id) do
    record = %{
      "collapse_id" => collapse_id(field["node_id"], seq, "gate"),
      "node_id" => field["node_id"],
      "graph_id" => field["graph_id"],
      "kind" => "gate",
      "assembly_id" => field["assembly_id"],
      "field_hash" => field["assembly_id"],
      "cut" => field["cut"],
      "transition_seq" => seq,
      "question" => question,
      "evidence_ref" => nil,
      "collapse_receipt_id" => receipt_id
    }

    write_collapse(store, field, record)
  end

  @doc """
  `CollapseAtLand(store, field, land_transition, current_view,
  reconciler_counts, receipt_id)` (SPEC §12). Guards, in order:
  field recorded (`field_not_recorded`) → evidence ref in canonical
  form (`bad_evidence_ref`) → field current at the LAND cut
  (`stale_field`, §3) → field settled (`not_settled`, §8) →
  duplicate (`duplicate_collapse`). The `evidence_ref` is carried
  verbatim (I4); no LAND collapse ever cites a stale or non-settled
  field (I5). If the kernel LAND transition itself refuses, the
  driver writes no collapse (§6.4) — this operation is called only
  after a LAND has been driven.
  """
  def collapse_at_land(store, field, %{"seq" => seq, "evidence_ref" => evidence_ref}, current_view, reconciler_counts, receipt_id) do
    record = %{
      "collapse_id" => collapse_id(field["node_id"], seq, "land"),
      "node_id" => field["node_id"],
      "graph_id" => field["graph_id"],
      "kind" => "land",
      "assembly_id" => field["assembly_id"],
      "field_hash" => field["assembly_id"],
      "cut" => field["cut"],
      "transition_seq" => seq,
      "question" => nil,
      "evidence_ref" => evidence_ref,
      "collapse_receipt_id" => receipt_id
    }

    cond do
      not Map.has_key?(store.assemblies, field["assembly_id"]) ->
        {:refusal, "field_not_recorded"}

      not receipt_ref?(evidence_ref) ->
        {:refusal, "bad_evidence_ref"}

      not Kernel.current?(field, current_view) ->
        {:refusal, "stale_field"}

      not Kernel.settled?(field, reconciler_counts) ->
        {:refusal, "not_settled"}

      true ->
        write_collapse(store, field, record)
    end
  end

  defp write_collapse(store, field, record) do
    cond do
      not Map.has_key?(store.assemblies, field["assembly_id"]) ->
        {:refusal, "field_not_recorded"}

      Map.has_key?(store.collapses, record["collapse_id"]) ->
        {:refusal, "duplicate_collapse"}

      true ->
        detail =
          "assembly_id=#{record["assembly_id"]} cut_hash=#{field["cut_hash"]} " <>
            "transition_seq=#{record["transition_seq"]} collapse_id=#{record["collapse_id"]}" <>
            if(record["kind"] == "land", do: " evidence_ref=#{record["evidence_ref"]}", else: "")

        store =
          store
          |> seed_receipt(record["collapse_receipt_id"], "spacetime.collapse", record["kind"], detail)
          |> put_in([Access.key(:collapses), record["collapse_id"]], record)

        {:ok, store, record}
    end
  end

  def collapses(store), do: Map.values(store.collapses)
  def fetch_collapse(store, collapse_id), do: Map.fetch(store.collapses, collapse_id)

  def collapse_for(store, node_id, kind) do
    store.collapses
    |> Map.values()
    |> Enum.filter(&(&1["node_id"] == node_id and &1["kind"] == kind))
    |> Enum.sort_by(& &1["transition_seq"])
    |> List.last()
  end

  # ------------------------------------------------------------------
  # Marks (§7.3)

  @doc "Record a re-assembly mark (insert-only; an identical mark is a no-op)."
  def record_mark(store, mark) do
    if Enum.member?(store.marks, mark) do
      {:already_recorded, store}
    else
      {:inserted, %{store | marks: store.marks ++ [mark]}}
    end
  end

  def marks(store), do: store.marks
  def marks_for(store, node_id), do: Enum.filter(store.marks, &(&1["node_id"] == node_id))

  # ------------------------------------------------------------------
  # Derived field status (§2.2)

  @doc """
  A field's derived status (§2.2): `provisional` when no collapse
  cites it; `gate_collapsed` when a gate collapse cites it and no
  land collapse does; `land_collapsed` when a land collapse cites
  it; `frozen` — the terminal reading of a land-collapsed field
  whose node is `landed` (pass the node's state as `node_state`).
  Status is never stored on the field and never hashed (D3).
  """
  def field_status(store, field, node_state \\ nil) do
    citing = Enum.filter(store.collapses |> Map.values(), &(&1["assembly_id"] == field["assembly_id"]))

    cond do
      Enum.any?(citing, &(&1["kind"] == "land")) and node_state == "landed" -> "frozen"
      Enum.any?(citing, &(&1["kind"] == "land")) -> "land_collapsed"
      Enum.any?(citing, &(&1["kind"] == "gate")) -> "gate_collapsed"
      true -> "provisional"
    end
  end
end
