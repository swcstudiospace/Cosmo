defmodule CosmoHost.Spacetime.Assembly do
  @moduledoc """
  The assembly function A (Spacetime Kernel SPEC §5): the pure,
  ordered, budgeted, provenance-total construction of a `Field`
  from a stated cut, stated params, and an injected record view.
  The Elixir twin of the Rattle kernel's `assemble(view, cut,
  params)` — same inputs, same outputs (§5.5's determinism claim is
  replay from the recorded cut, and §4.2's normative vector is
  reproduced byte-for-byte by the twin's tests).

  The **record view** (§5.1) is an input, never an ambient read:
  `Assemble` performs no live external reads. The view is a map:

    * `:candidates` — the candidate components readable at the cut.
      Each candidate carries the §2.1 component fields
      (`component_id`, `kind`, `key`, `value_ref`, `provenance`,
      `source_seq`) plus its admission facts: `tokens` (the token
      estimate), `mandatory`, `provenance_resolves` and
      `superseded_at_cut`. Token estimates live only in the view —
      they steer admission and are never carried into the field;
    * `:mandatory_ids` — the component ids §5.3 makes mandatory for
      this node (its own history and snapshot; its task and any
      open gate question / hold reason), as enumerated from the
      record by the view's producer;
    * `:reconciliation` — the reconciler's status at the cut, and
      `:reconciliation_detail` its `{history, ledger, flow}` counts
      (or nil).

  Admission (§5.3): mandatory components are admitted
  unconditionally — seated in a first pass, before any optional
  can consume budget, so the field's total can never exceed the
  budget through a late-group mandatory; the rest are considered
  group by group in the fixed order (evidence, ledger, flow,
  skill, constraint), within a group by `component_id`. A candidate whose provenance does not
  resolve at the cut, or that was already superseded at the cut, is
  not admitted (I2, §5.4(v)). On budget overflow, eviction removes
  the lowest-`component_priorities`-weight admitted non-mandatory
  components first (ties: the lexicographically largest
  `component_id` first), never a mandatory component and never a
  component whose weight is not lower than the incoming one's — in
  that case the incoming component is not admitted. Every eviction
  and non-admission is written into the field's `decision_trace`
  (§2.1's trace entries; routine admissions are not traced — the
  §4.2 vector's trace is empty).

  Refusals (§5.3, §12): `{:refusal, "budget_below_mandatory"}` when
  the mandatory components alone cannot fit the budget;
  `{:refusal, "missing_mandatory"}` when a mandatory component is
  absent from the record at the cut — including one that is present
  as a candidate but inadmissible (unresolved provenance or
  superseded), since §5.4 makes such a field inadmissible rather
  than silently mandatory-less. Malformed inputs are
  `{:error, :invalid_input}`.
  """

  alias CosmoHost.Spacetime.Canonical

  @groups ["evidence", "ledger", "flow", "skill", "constraint"]
  @kinds @groups

  def groups, do: @groups

  @doc """
  `Assemble(node_id, graph_id, cut, params, view)` (§5.1, §12).

  `cut` is a list of `[node_id, seq]` pairs (normalised here:
  sorted by node, one entry per node, the largest seq kept, per
  §2's cut definition). `params` is the §5.2 AssemblyParams map
  (`token_budget`, `component_priorities`, `assembly_version`).
  Returns `{:ok, field}`, `{:refusal, name}`, or
  `{:error, :invalid_input}`.
  """
  @spec assemble(String.t(), String.t(), list(), map(), map()) ::
          {:ok, map()} | {:refusal, String.t()} | {:error, :invalid_input}
  def assemble(node_id, graph_id, cut, params, view) do
    cond do
      not (is_binary(node_id) and node_id != "" and is_binary(graph_id) and graph_id != "") ->
        {:error, :invalid_input}

      not valid_cut?(cut) ->
        {:error, :invalid_input}

      not valid_params?(params) ->
        {:error, :invalid_input}

      not valid_view?(view) ->
        {:error, :invalid_input}

      true ->
        do_assemble(node_id, graph_id, normalise_cut(cut), params, view)
    end
  end

  defp valid_cut?(cut) when is_list(cut) do
    Enum.all?(cut, fn
      [node, seq] -> is_binary(node) and is_integer(seq) and seq >= 0
      _ -> false
    end)
  end

  defp valid_cut?(_), do: false

  defp valid_params?(%{
         "token_budget" => budget,
         "component_priorities" => priorities,
         "assembly_version" => version
       })
       when is_integer(budget) and budget >= 0 and is_map(priorities) and is_binary(version) do
    Enum.all?(priorities, fn {_kind, weight} -> is_integer(weight) and weight >= 0 end)
  end

  defp valid_params?(_), do: false

  defp valid_view?(%{
         candidates: candidates,
         mandatory_ids: mandatory_ids,
         reconciliation: rec,
         reconciliation_detail: detail
       })
       when is_list(candidates) and is_list(mandatory_ids) and
              rec in ["reconciled", "divergent", "unknown"] and
              (is_nil(detail) or is_map(detail)) do
    # Component ids are identities: a duplicated id would admit
    # the same component twice into one field. The reconciliation
    # detail is a counts map: its values ride into the field and
    # the canonical encoder, so they must be integers (a tuple or
    # pid there is malformed input, not a crash at encode time).
    detail_ok? =
      is_nil(detail) or
        Enum.all?(detail, fn {_plane, count} -> is_integer(count) end)

    if detail_ok? and Enum.all?(candidates, &valid_candidate?/1) do
      ids = Enum.map(candidates, & &1["component_id"])
      length(ids) == length(Enum.uniq(ids))
    else
      false
    end
  end

  defp valid_view?(_), do: false

  defp valid_candidate?(%{
         "component_id" => component_id,
         "kind" => kind,
         "key" => key,
         "value_ref" => %{"kind" => v_kind, "id" => v_id, "hash" => v_hash} = value_ref,
         "provenance" => %{"kind" => p_kind, "id" => p_id, "hash" => p_hash} = provenance,
         "source_seq" => seq,
         "tokens" => tokens,
         "mandatory" => mandatory,
         "provenance_resolves" => resolves,
         "superseded_at_cut" => superseded
       })
       when kind in @kinds and is_binary(component_id) and component_id != "" and
              is_binary(key) and is_integer(seq) and seq >= 0 and
              is_integer(tokens) and tokens >= 0 and is_boolean(mandatory) and
              is_boolean(resolves) and is_boolean(superseded) and
              is_binary(v_kind) and is_binary(v_id) and is_binary(v_hash) and
              is_binary(p_kind) and is_binary(p_id) and is_binary(p_hash) and
              map_size(value_ref) == 3 and map_size(provenance) == 3,
       do: true

  defp valid_candidate?(_), do: false

  defp normalise_cut(cut) do
    cut
    |> Enum.reduce(%{}, fn [node, seq], acc -> Map.update(acc, node, seq, &max(&1, seq)) end)
    |> Enum.map(fn {node, seq} -> [node, seq] end)
    |> Enum.sort_by(fn [node, _seq] -> node end)
  end

  defp do_assemble(node_id, graph_id, cut, params, view) do
    candidates = view.candidates
    candidate_ids = MapSet.new(Enum.map(candidates, & &1["component_id"]))

    missing = Enum.reject(view.mandatory_ids, &MapSet.member?(candidate_ids, &1))

    # Mandatory status has ONE source: the view's mandatory_ids
    # (the §5.3 designation). The candidate's own "mandatory" flag
    # is a view-side echo of it and is not consulted — two sources
    # for the same fact could disagree, and the budget precheck,
    # the admission passes and the missing check must all judge
    # the same set.
    mandatory_set = MapSet.new(view.mandatory_ids)

    mandatory_tokens =
      candidates
      |> Enum.filter(
        &(MapSet.member?(mandatory_set, &1["component_id"]) and &1["provenance_resolves"] and
            not &1["superseded_at_cut"])
      )
      |> Enum.map(& &1["tokens"])
      |> Enum.sum()

    cond do
      missing != [] ->
        {:refusal, "missing_mandatory"}

      mandatory_tokens > params["token_budget"] ->
        {:refusal, "budget_below_mandatory"}

      true ->
        {admitted, trace} = admit(candidates, params, mandatory_set)
        admitted_ids = MapSet.new(Enum.map(admitted, & &1["component_id"]))

        if Enum.any?(view.mandatory_ids, &(not MapSet.member?(admitted_ids, &1))) do
          # A mandatory component that is present but not admissible
          # (unresolved provenance, superseded at the cut) is absent
          # from the record for the field's purposes (§5.4): the
          # assembly is refused, never silently produced without it.
          {:refusal, "missing_mandatory"}
        else
          build_field(node_id, graph_id, cut, params, view, admitted, trace)
        end
    end
  end

  defp build_field(node_id, graph_id, cut, params, view, admitted, trace) do
    field = %{
      "graph_id" => graph_id,
      "node_id" => node_id,
      "cut" => cut,
      "cut_hash" => Canonical.cut_hash(cut),
      "assembly_version" => params["assembly_version"],
      "params_hash" => Canonical.params_hash(params),
      "components" => Enum.map(admitted, &field_component/1),
      "reconciliation" => view.reconciliation,
      "reconciliation_detail" => Map.get(view, :reconciliation_detail),
      "decision_trace" => trace,
      "status" => "provisional"
    }

    {:ok, Map.put(field, "assembly_id", Canonical.assembly_id(field))}
  end

  # The §2.1 FieldComponent: the candidate's identity fields, with
  # superseded_by null at assembly time (filled only in audit
  # views). Token estimates and admission flags stay in the view.
  defp field_component(candidate) do
    %{
      "component_id" => candidate["component_id"],
      "kind" => candidate["kind"],
      "key" => candidate["key"],
      "value_ref" => candidate["value_ref"],
      "provenance" => candidate["provenance"],
      "source_seq" => candidate["source_seq"],
      "superseded_by" => nil
    }
  end

  # Admission runs in two passes over the group-ordered
  # candidates. Pass 1 seats the mandatory candidates: §5.3 admits
  # them unconditionally, so they are seated before any optional
  # can consume budget — an optional admitted early can never push
  # a later-group mandatory (the node's task rides in the last
  # group) past the budget. Pass 2 admits the optionals in group
  # order under the budget, with eviction. The field's component
  # order is §5.3 order regardless of admission order, so the
  # admitted set is re-sorted before the field is built. Trace
  # entries accumulate in decision order.
  defp admit(candidates, params, mandatory_set) do
    ordered =
      @groups
      |> Enum.flat_map(fn group ->
        candidates
        |> Enum.filter(&(&1["kind"] == group))
        |> Enum.sort_by(& &1["component_id"])
      end)

    {mandatory, optionals} =
      Enum.split_with(ordered, &MapSet.member?(mandatory_set, &1["component_id"]))

    {admitted, total, trace} =
      Enum.reduce(mandatory, {[], 0, []}, fn candidate, {admitted, total, trace} ->
        cond do
          not candidate["provenance_resolves"] ->
            {admitted, total,
             trace ++
               [trace_entry("not_admitted", candidate, "provenance does not resolve at the cut")]}

          candidate["superseded_at_cut"] ->
            {admitted, total,
             trace ++ [trace_entry("not_admitted", candidate, "superseded at the cut")]}

          true ->
            {[candidate | admitted], total + candidate["tokens"], trace}
        end
      end)

    {admitted, _total, trace} =
      Enum.reduce(optionals, {admitted, total, trace}, fn candidate, {admitted, total, trace} ->
        cond do
          not candidate["provenance_resolves"] ->
            {admitted, total,
             trace ++
               [trace_entry("not_admitted", candidate, "provenance does not resolve at the cut")]}

          candidate["superseded_at_cut"] ->
            {admitted, total,
             trace ++ [trace_entry("not_admitted", candidate, "superseded at the cut")]}

          total + candidate["tokens"] <= params["token_budget"] ->
            {[candidate | admitted], total + candidate["tokens"], trace}

          true ->
            case evict_for(candidate, admitted, total, params, mandatory_set) do
              {:ok, admitted, total, evicted_trace} ->
                {[candidate | admitted], total + candidate["tokens"], trace ++ evicted_trace}

              :cannot_fit ->
                {admitted, total,
                 trace ++
                   [
                     trace_entry(
                       "not_admitted",
                       candidate,
                       "budget exhausted; no lower-weight component to evict"
                     )
                   ]}
            end
        end
      end)

    {in_field_order(admitted), trace}
  end

  # §5.3 order: group order first, component_id within a group.
  defp in_field_order(admitted) do
    rank = @groups |> Enum.with_index() |> Map.new()

    Enum.sort_by(admitted, fn candidate ->
      {rank[candidate["kind"]], candidate["component_id"]}
    end)
  end

  # Evict admitted non-mandatory components of strictly lower
  # weight than the incoming one — lowest weight first, ties by
  # largest component_id first — until the incoming fits. If it
  # still does not fit, nothing is evicted (the attempt is atomic:
  # the incoming component is simply not admitted).
  defp evict_for(incoming, admitted, total, params, mandatory_set) do
    incoming_weight = weight(params, incoming)
    needed = total + incoming["tokens"] - params["token_budget"]

    evictable =
      admitted
      |> Enum.reject(&MapSet.member?(mandatory_set, &1["component_id"]))
      |> Enum.filter(&(weight(params, &1) < incoming_weight))
      |> Enum.sort_by(
        fn candidate -> {weight(params, candidate), candidate["component_id"]} end,
        fn
          {w1, id1}, {w2, id2} -> w1 < w2 or (w1 == w2 and id1 > id2)
        end
      )

    {to_evict, freed} =
      Enum.reduce_while(evictable, {[], 0}, fn candidate, {acc, freed} ->
        if freed >= needed do
          {:halt, {acc, freed}}
        else
          {:cont, {[candidate | acc], freed + candidate["tokens"]}}
        end
      end)

    if freed >= needed do
      evicted_ids = MapSet.new(Enum.map(to_evict, & &1["component_id"]))
      remaining = Enum.reject(admitted, &MapSet.member?(evicted_ids, &1["component_id"]))

      trace =
        to_evict
        |> Enum.reverse()
        |> Enum.map(
          &trace_entry(
            "evicted",
            &1,
            "evicted under budget pressure for a higher-weight component"
          )
        )

      {:ok, remaining, total - freed, trace}
    else
      :cannot_fit
    end
  end

  defp trace_entry(entry_kind, candidate, reason) do
    %{
      "entry_kind" => entry_kind,
      "component_id" => candidate["component_id"],
      "reason" => reason
    }
  end

  defp weight(params, candidate),
    do: Map.get(params["component_priorities"], candidate["kind"], 0)
end
