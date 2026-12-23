defmodule OmegaHost.Spacetime do
  @moduledoc """
  The Spacetime Kernel facade (SPEC 1.0.0): the peer context layer
  over the Continuum Kernel. It answers *what context does this
  phase work from?* — assembly, collapse, coupling, settlement and
  decay over the kernel's ledger/flow record. It adds **no state and
  no event** to the Continuum Kernel (§1): collapse is a record
  *about* a GATE or LAND transition, keyed to that transition's seq.

  Layout (following the sibling continuums' module conventions):

    * `OmegaHost.Spacetime.Canonical` — §4 canonical serialisation
      and hashes, byte-for-byte with the Rattle kernel;
    * `OmegaHost.Spacetime.Kernel` — the pure operations: assemble,
      admissibility, candidate sets, settled, decay (over an
      injected record view, testable in the plane-disabled env);
    * `OmegaHost.Spacetime.Store` — the insert-only artefact store
      (the injected seam modelling the §11 tables);
    * `OmegaHost.Spacetime.Coupling` — shares / dependents /
      propagate over recorded artefacts;
    * `OmegaHost.Spacetime.Tables` — the three §11 tables as
      Databend DDL in the host's style, Ledger-backed inserts.

  The live collapse functions below compose the existing host
  patterns: the kernel `Driver` drives the transition (its §6 order
  unchanged), and the Spacetime layer then writes the
  `spacetime.collapse` receipt (§6.2, via `Driver.seed_receipt`)
  plus the assembly artefact and collapse rows. If the LAND
  transition itself refuses, no collapse is written (§6.4).
  """

  alias OmegaHost.Continuum.Driver
  alias OmegaHost.Spacetime.{Coupling, Kernel, Store, Tables}

  defdelegate assemble(node_id, cut, params, view), to: Kernel
  defdelegate admissible?(field, view, params), to: Kernel
  defdelegate candidate_set_add(set, field), to: Kernel
  defdelegate settled?(field, reconciler_counts), to: Kernel
  defdelegate decay_report(field, evaluated_at_cut, current_view), to: Kernel
  defdelegate current?(field, current_view), to: Kernel
  defdelegate field_age(field, current_seqs), to: Kernel
  defdelegate propagate_change(store, change, landed_nodes), to: Coupling
  defdelegate dependents(store, ref), to: Coupling
  defdelegate record_assembly(store, field), to: Store
  defdelegate collapse_at_gate(store, field, gate_transition, receipt_id), to: Store
  defdelegate collapse_at_land(store, field, land_transition, current_view, counts, receipt_id),
    to: Store

  defdelegate field_status(store, field, node_state \\ nil), to: Store
  defdelegate ensure_tables(), to: Tables

  @doc "The deterministic receipt id a collapse writes under (§6.2)."
  def collapse_receipt_id(node_id, transition_seq, kind) do
    "spacetime-" <>
      (Store.collapse_id(node_id, transition_seq, kind)
       |> String.replace(["/", "@", ":"], "-"))
  end

  # ------------------------------------------------------------------
  # Live collapse (plane-backed; the pure guards are Store's)

  @doc """
  Gate collapse against the live ledger, after the driver has driven
  the GATE transition: records the assembly artefact if absent,
  seeds the `spacetime.collapse` receipt, and inserts the collapse
  row (§6.2). `gate_transition` is `%{"seq" => seq, "question" =>
  question}` from the driven GATE record.
  """
  def collapse_at_gate_live(field, %{"seq" => seq, "question" => question}) do
    receipt_id = collapse_receipt_id(field["node_id"], seq, "gate")
    record = gate_record(field, seq, question, receipt_id)

    with :ok <- Tables.ensure_tables(),
         outcome <- Tables.insert_assembly(field),
         true <- outcome in [:inserted, :already_recorded],
         {:ok, _} <- Driver.seed_receipt(receipt_id, "spacetime.collapse", "gate", receipt_detail(field, record)),
         :ok <- Tables.insert_collapse(record) do
      {:ok, record}
    else
      {:error, _} = error -> error
      other -> {:error, other}
    end
  end

  @doc """
  Land collapse against the live ledger, after the driver has driven
  the LAND transition. The Spacetime driver-layer rule (§6.4): the
  designated field must be **current** (§3) and **settled** (§8) at
  the LAND cut — checked here against the supplied current view and
  the reconciler's scoped counts; a stale or non-settled field is a
  named refusal, never a mirrored collapse. This rule does not amend
  the kernel's LAND evidence guard (§1), which the driver has
  already applied in full.
  """
  def collapse_at_land_live(field, %{"seq" => seq, "evidence_ref" => evidence_ref}, current_view, reconciler_counts) do
    receipt_id = collapse_receipt_id(field["node_id"], seq, "land")
    record = land_record(field, seq, evidence_ref, receipt_id)

    cond do
      not Store.receipt_ref?(evidence_ref) ->
        {:refusal, "bad_evidence_ref"}

      not Kernel.current?(field, current_view) ->
        {:refusal, "stale_field"}

      not Kernel.settled?(field, reconciler_counts) ->
        {:refusal, "not_settled"}

      true ->
        with :ok <- Tables.ensure_tables(),
             outcome <- Tables.insert_assembly(field),
             true <- outcome in [:inserted, :already_recorded],
             {:ok, _} <-
               Driver.seed_receipt(receipt_id, "spacetime.collapse", "land", receipt_detail(field, record)),
             :ok <- Tables.insert_collapse(record) do
          {:ok, record}
        else
          {:error, _} = error -> error
          other -> {:error, other}
        end
    end
  end

  defp gate_record(field, seq, question, receipt_id) do
    %{
      "collapse_id" => Store.collapse_id(field["node_id"], seq, "gate"),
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
  end

  defp land_record(field, seq, evidence_ref, receipt_id) do
    gate_record(field, seq, nil, receipt_id)
    |> Map.merge(%{
      "collapse_id" => Store.collapse_id(field["node_id"], seq, "land"),
      "kind" => "land",
      "evidence_ref" => evidence_ref
    })
  end

  defp receipt_detail(field, record) do
    "assembly_id=#{record["assembly_id"]} cut_hash=#{field["cut_hash"]} " <>
      "transition_seq=#{record["transition_seq"]} collapse_id=#{record["collapse_id"]}" <>
      if(record["kind"] == "land", do: " evidence_ref=#{record["evidence_ref"]}", else: "")
  end
end
