defmodule OmegaHost.Spacetime.Kernel do
  @moduledoc """
  The Spacetime Kernel's pure operations (SPEC 1.0.0 §5, §8, §9) —
  the Elixir conformance twin of the Rattle kernel in
  `spacetime-continuum-kernel/kernel/src/`.

  Everything here is a pure function over an injected `RecordView`:
  `Assemble` performs no live external reads, writes no transition,
  publishes no flow event, and mutates no node (I1). The view is the
  record at a cut, supplied explicitly (SPEC §5.1, deviation D5 of
  the W3 record):

      view = %{
        "candidates" => [candidate],          # readable at the cut
        "reconciliation" => "reconciled" | "divergent" | "unknown",
        "reconciliation_detail" => %{"history" => h, "ledger" => l, "flow" => f} | nil
      }

      candidate = %{
        "component_id" => "kind/key", "kind" => kind, "key" => key,
        "value_ref" => artefact_ref, "provenance" => artefact_ref,
        "source_seq" => seq, "token_estimate" => u64,
        "mandatory" => bool,
        "provenance_resolves" => bool,   # at the cut
        "superseded_at_cut" => bool      # at the cut
      }

      artefact_ref = %{"kind" => k, "id" => id, "hash" => "sha256:…"}

  Fields are string-keyed maps in exactly the SPEC §2.1 shape, so the
  canonical serialisation (§4) is a direct `Canonical.encode/1` of
  the field minus `assembly_id`/`status` (§4.1, deviation D3: status
  is a derived view, never hashed, never stored mutable).
  """

  alias OmegaHost.Spacetime.Canonical

  @assembly_version "1.0.0"
  @kinds ["evidence", "ledger", "flow", "skill", "constraint"]
  @group_order %{"evidence" => 0, "ledger" => 1, "flow" => 2, "skill" => 3, "constraint" => 4}

  def assembly_version, do: @assembly_version
  def component_kinds, do: @kinds

  # ------------------------------------------------------------------
  # Cuts (§2, §4)

  @doc "A cut in canonical stored form: sorted by NodeId, at most one entry per node (the greatest seq wins)."
  def sort_cut(cut) do
    cut
    |> Enum.reduce(%{}, fn [node, seq], acc -> Map.update(acc, node, seq, &max(&1, seq)) end)
    |> Enum.map(fn {node, seq} -> [node, seq] end)
    |> Enum.sort_by(fn [node, _seq] -> node end)
  end

  @doc "The seq a cut assigns a node (missing = 0, §2)."
  def cut_seq(cut, node) do
    case Enum.find(cut, fn [n, _s] -> n == node end) do
      [_n, seq] -> seq
      nil -> 0
    end
  end

  @doc "`cut₁ ≤ cut₂` component-wise (§2)."
  def cut_leq(cut1, cut2) do
    Enum.all?(cut1, fn [node, seq] -> seq <= cut_seq(cut2, node) end)
  end

  def cut_hash(cut), do: Canonical.hash(sort_cut(cut))
  def params_hash(params), do: Canonical.hash(params)

  # ------------------------------------------------------------------
  # Assemble (§5)

  @doc """
  `Assemble(node_id, cut, params, record_view) -> {:ok, field} |
  {:refusal, reason}` (SPEC §12). Read-only (I1).

  Admission (§5.3): group order evidence → ledger → flow → skill →
  constraint, `component_id` order within a group; mandatory
  components admitted unconditionally; optionals admitted while the
  running token estimate fits `params["token_budget"]`, evicting —
  under pressure — strictly-lower-weight admitted optionals first,
  lowest weight first, ties broken by the lexicographically largest
  `component_id` (deviation D7's fixed reading). A candidate whose
  provenance does not resolve at the cut, or that was already
  superseded at the cut, is not admitted. Every eviction and
  non-admission is written into the field's `decision_trace` (§9).

  Named refusals: `budget_below_mandatory` (mandatory components
  cannot fit the budget), `missing_mandatory` (a mandatory component
  is absent from the record, or present but non-resolving /
  superseded at the cut).
  """
  def assemble(node_id, cut, params, view) do
    cut = sort_cut(cut)
    candidates = view["candidates"] || []
    mandatory = Enum.filter(candidates, & &1["mandatory"])
    optional = Enum.reject(candidates, & &1["mandatory"])

    with :ok <- check_mandatory_present(mandatory),
         :ok <- check_mandatory_budget(mandatory, params) do
      admitted_mandatory = Enum.map(mandatory, &component/1)

      {admitted, trace, _spent} =
        Enum.reduce(
          order(optional),
          {admitted_mandatory, [], token_sum(admitted_mandatory, candidates)},
          fn cand, {admitted, trace, spent} ->
            admit_optional(cand, admitted, trace, spent, candidates, params)
          end
        )

      components = order_components(admitted)

      field = %{
        "graph_id" => OmegaHost.Continuum.graph_of(node_id),
        "node_id" => node_id,
        "cut" => cut,
        "cut_hash" => cut_hash(cut),
        "assembly_version" => params["assembly_version"] || @assembly_version,
        "params_hash" => params_hash(params),
        "components" => components,
        "reconciliation" => view["reconciliation"] || "unknown",
        "reconciliation_detail" => view["reconciliation_detail"],
        "decision_trace" => trace
      }

      {:ok, Map.put(field, "assembly_id", assembly_id(field))}
    end
  end

  defp check_mandatory_present(mandatory) do
    cond do
      mandatory == [] ->
        {:refusal, "missing_mandatory"}

      Enum.any?(mandatory, &(not &1["provenance_resolves"] or &1["superseded_at_cut"])) ->
        {:refusal, "missing_mandatory"}

      true ->
        :ok
    end
  end

  defp check_mandatory_budget(mandatory, params) do
    if token_sum(Enum.map(mandatory, &component/1), mandatory) > params["token_budget"] do
      {:refusal, "budget_below_mandatory"}
    else
      :ok
    end
  end

  defp admit_optional(cand, admitted, trace, spent, candidates, params) do
    cond do
      not cand["provenance_resolves"] ->
        {admitted, trace ++ [trace_entry("not_admitted", cand, "provenance does not resolve at the cut")], spent}

      cand["superseded_at_cut"] ->
        {admitted, trace ++ [trace_entry("not_admitted", cand, "superseded at the cut")], spent}

      spent + cand["token_estimate"] <= params["token_budget"] ->
        {admitted ++ [component(cand)], trace, spent + cand["token_estimate"]}

      true ->
        evict_for(cand, admitted, trace, spent, candidates, params)
    end
  end

  # Eviction (D7): only admitted *optional* components whose weight is
  # strictly lower than the incoming component's weight are evictable;
  # among them, lowest weight first, ties broken by the largest
  # component_id. If evicting all of them still does not fit, the
  # incoming component is not admitted.
  defp evict_for(cand, admitted, trace, spent, candidates, params) do
    incoming_weight = weight(cand, params)
    estimates = Map.new(candidates, &{&1["component_id"], &1["token_estimate"]})

    evictable =
      admitted
      |> Enum.reject(&mandatory_component?(&1, candidates))
      |> Enum.filter(&(weight_of(&1, params) < incoming_weight))

    # Victims in D7 order: lowest weight first; for equal weights the
    # lexicographically largest component_id first.
    victims = order_victims(evictable, params)

    {kept, evicted, freed} =
      Enum.reduce(victims, {admitted, [], 0}, fn victim, {kept, evicted, freed} ->
        if spent - freed + cand["token_estimate"] <= params["token_budget"] do
          {kept, evicted, freed}
        else
          {List.delete(kept, victim), evicted ++ [victim], freed + estimates[victim["component_id"]]}
        end
      end)

    if spent - freed + cand["token_estimate"] <= params["token_budget"] do
      trace =
        trace ++
          Enum.map(evicted, fn victim ->
            %{
              "entry_kind" => "evicted",
              "component_id" => victim["component_id"],
              "reason" => "evicted under budget pressure for " <> cand["component_id"]
            }
          end)

      {kept ++ [component(cand)], trace, spent - freed + cand["token_estimate"]}
    else
      {admitted, trace ++ [trace_entry("not_admitted", cand, "token budget")], spent}
    end
  end

  defp order_victims(evictable, params) do
    evictable
    |> Enum.group_by(&weight_of(&1, params))
    |> Enum.sort_by(fn {weight, _comps} -> weight end)
    |> Enum.flat_map(fn {_weight, comps} ->
      Enum.sort_by(comps, & &1["component_id"], :desc)
    end)
  end

  defp mandatory_component?(comp, candidates) do
    case Enum.find(candidates, &(&1["component_id"] == comp["component_id"])) do
      nil -> false
      cand -> cand["mandatory"]
    end
  end

  defp weight_of(comp, params), do: weight(%{"kind" => comp["kind"]}, params)

  defp weight(cand, params) do
    (params["component_priorities"] || %{})[cand["kind"]] || 0
  end

  defp trace_entry(kind, cand, reason) do
    %{"entry_kind" => kind, "component_id" => cand["component_id"], "reason" => reason}
  end

  defp token_sum(components, candidates) do
    estimates = Map.new(candidates, &{&1["component_id"], &1["token_estimate"]})
    Enum.reduce(components, 0, fn comp, acc -> acc + (estimates[comp["component_id"]] || 0) end)
  end

  # The §2.1 component shape: exactly these keys, `superseded_by` null
  # at assembly time (filled only in audit views).
  defp component(cand) do
    %{
      "component_id" => cand["component_id"],
      "kind" => cand["kind"],
      "key" => cand["key"],
      "value_ref" => cand["value_ref"],
      "provenance" => cand["provenance"],
      "source_seq" => cand["source_seq"] || 0,
      "superseded_by" => nil
    }
  end

  @doc "Components in the fixed §5.3 order: group order, then `component_id` within a group."
  def order_components(components) do
    Enum.sort_by(components, fn comp -> {@group_order[comp["kind"]], comp["component_id"]} end)
  end

  defp order(candidates) do
    Enum.sort_by(candidates, fn cand -> {@group_order[cand["kind"]], cand["component_id"]} end)
  end

  @doc """
  `assembly_id` (§4.1): the hash of the canonical serialisation of
  the field **excluding `assembly_id` and excluding `status`** (D3).
  A pure function of the canonical content (I3).
  """
  def assembly_id(field) do
    field
    |> Map.delete("assembly_id")
    |> Map.delete("status")
    |> Canonical.hash()
  end

  @doc """
  The canonical serialisation of a field in its §4.1 hashed form
  (excluding `assembly_id` and `status`) — the artefact bytes of
  §6.1 and the byte-identity basis for S6/S7 comparisons.
  """
  def canonical_field(field) do
    field |> Map.delete("assembly_id") |> Map.delete("status") |> Canonical.encode()
  end

  # ------------------------------------------------------------------
  # Admissibility and candidate sets (§5.4)

  @doc """
  The six admissibility conditions of §5.4, checked against the view
  and params the field claims: (i) re-assembly reproduces the field's
  `assembly_id`; (ii) provenance is total; (iii) all mandatory
  components are present; (iv) the budget check passed (admitted
  token estimates fit); (v) no admitted component was superseded at
  the cut; (vi) a reconciliation status is recorded.
  """
  def admissible?(field, view, params) do
    by_id = Map.new(view["candidates"] || [], &{&1["component_id"], &1})

    with true <- assembly_id(field) == field["assembly_id"],
         true <- field["reconciliation"] in ["reconciled", "divergent", "unknown"],
         true <-
           Enum.all?(field["components"], fn comp ->
             is_map(comp["provenance"]) and is_binary(comp["provenance"]["hash"]) and
               is_binary(comp["provenance"]["id"]) and
               (by_id[comp["component_id"]] || %{})["provenance_resolves"] == true and
               (by_id[comp["component_id"]] || %{})["superseded_at_cut"] == false
           end),
         true <-
           Enum.all?(view["candidates"] || [], fn cand ->
             not cand["mandatory"] or
               Enum.any?(field["components"], &(&1["component_id"] == cand["component_id"]))
           end),
         true <-
           Enum.reduce(field["components"], 0, fn comp, acc ->
             acc + ((by_id[comp["component_id"]] || %{})["token_estimate"] || 0)
           end) <= params["token_budget"],
         {:ok, reassembled} <- assemble(field["node_id"], field["cut"], params, view) do
      reassembled["assembly_id"] == field["assembly_id"]
    else
      _ -> false
    end
  end

  @doc """
  A node's candidate set (§5.4): the admissible assemblies of a node
  at a cut, carried explicitly — never silently collapsed to
  whichever assembly happened to run first (D9). Adding a field with
  an `assembly_id` already in the set is a no-op.
  """
  def candidate_set_add(set, field) do
    if Enum.any?(set, &(&1["assembly_id"] == field["assembly_id"])) do
      set
    else
      set ++ [field]
    end
  end

  # ------------------------------------------------------------------
  # Settled predicate (§8)

  @doc """
  `IsSettled(field, reconciler_counts) -> bool` (SPEC §12): the field
  records `reconciliation: "reconciled"` **and** the reconciler's
  scoped report over exactly the field's cut shows
  history == ledger == flow for every node in the cut.

  `reconciler_counts` is `%{node_id => %{"history" => h, "ledger" =>
  l, "flow" => f}}` — the shape the host reconciler's per-node detail
  carries, scoped to the cut.
  """
  def settled?(field, reconciler_counts) do
    field["reconciliation"] == "reconciled" and
      Enum.all?(field["cut"], fn [node, _seq] ->
        case reconciler_counts[node] do
          %{"history" => h, "ledger" => h, "flow" => h} -> true
          _ -> false
        end
      end)
  end

  # ------------------------------------------------------------------
  # Staleness and decay (§3, §9)

  @doc "A field's age in transitions (§3 cause 1): Σ (current_seq − cut_seq) over cut nodes."
  def field_age(field, current_seqs) do
    Enum.reduce(field["cut"], 0, fn [node, seq], acc ->
      acc + max((current_seqs[node] || seq) - seq, 0)
    end)
  end

  @doc """
  `DecayReport(field, evaluated_at_cut, current_view) -> report`
  (SPEC §12, §9.1). Read-only audit over a recorded field.

  `current_view` supplies the present record:

      %{
        "seqs" => %{node_id => current_seq},
        "components" => %{component_id => %{"resolves" => bool,
                                            "superseded" => bool,
                                            "current_hash" => hash | nil}},
        "mandatory_ids" => [component_id],
        "reconciliation" => re-evaluated status at the evaluated cut
      }

  **The twin carries the SPEC's full `decayed` verdict** (§9.1): a
  field is `decayed` when at least one mandatory component is
  superseded or no longer resolves, **or the field would fail
  admissibility (§5.4) if evaluated at the current cut** — the
  record-checkable admissibility legs are exactly (ii) provenance
  resolution, (iii) mandatory presence, and (v) no superseded
  component, and the per-component resolution/supersession data in
  `current_view` is that re-evaluation. (The W3 Rattle `decay_report`
  implements only the mandatory clause; its record flags the
  re-evaluation leg for W4 — this twin implements it, see the wave
  record.) A component whose content hash now differs from the hash
  pinned in the field counts as superseded (§5.3(d): a different
  hash is a different component).
  """
  def decay_report(field, evaluated_at_cut, current_view) do
    evaluated_at_cut = sort_cut(evaluated_at_cut)
    age = field_age(field, current_view["seqs"] || %{})
    states = current_view["components"] || %{}
    mandatory_ids = current_view["mandatory_ids"] || []

    superseded =
      field["components"]
      |> Enum.filter(fn comp ->
        state = states[comp["component_id"]] || %{"resolves" => true, "superseded" => false}
        state["superseded"] == true or hash_changed?(comp, state)
      end)
      |> Enum.map(& &1["component_id"])

    unresolved =
      field["components"]
      |> Enum.filter(fn comp ->
        (states[comp["component_id"]] || %{"resolves" => true})["resolves"] != true
      end)
      |> Enum.map(& &1["component_id"])

    unreconciled = current_view["reconciliation"] != field["reconciliation"]

    mandatory_broken =
      Enum.any?(mandatory_ids, fn id -> id in superseded or id in unresolved end) or
        Enum.any?(mandatory_ids, fn id ->
          not Enum.any?(field["components"], &(&1["component_id"] == id))
        end)

    admissibility_fails_now = superseded != [] or unresolved != []

    verdict =
      cond do
        mandatory_broken or admissibility_fails_now -> "decayed"
        age > 0 or unreconciled -> "stale"
        true -> "current"
      end

    %{
      "assembly_id" => field["assembly_id"],
      "evaluated_at_cut" => evaluated_at_cut,
      "age_transitions" => age,
      "superseded_components" => superseded,
      "unreconciled_inputs" => unreconciled,
      "verdict" => verdict
    }
  end

  defp hash_changed?(comp, state) do
    is_binary(state["current_hash"]) and state["current_hash"] != comp["value_ref"]["hash"]
  end

  @doc "`current` per §3: age 0, no superseded component, reconciliation unchanged."
  def current?(field, current_view) do
    report = decay_report(field, field["cut"], current_view)
    report["verdict"] == "current"
  end
end
