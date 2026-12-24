defmodule CosmoHost.Learning.LandGuard do
  @moduledoc """
  Amendment A-1 — the outcome-typed LAND guard (design §1.4), host
  leg. Adopted by this programme's host build under the wave brief's
  scoped amendment; the kernel itself is untouched.

  A graph may declare `evidence_policy: "outcome-typed"` at
  creation. For such a graph, LAND gains a **third guard layer**,
  evaluated after the existing two layers (existence + receipt
  check) and in the SPEC §6 order (evidence resolved before the
  actor is touched): the evidence ref must resolve to an outcome
  row in `continuum_outcomes` with `verdict = pass` and
  `scorer_kind ∈ {verifier, gate}`. A fail, a partial, a `self`
  pass, or a bare receipt all refuse; the harness ledgers the
  refusal as a GATE_REFUSAL receipt naming this layer.

  Graphs with no declared policy — every pre-existing graph — are
  checked against nothing here: their behaviour is byte-for-byte
  what it was before this module existed. Only graphs the learning
  layer itself creates (episode companion graphs, forge graphs)
  are born outcome-typed.

  Conformance: this layer is what proposed **K11** tests — see
  `test/learning/k11_test.exs`, written so the kit's owners can
  adopt it verbatim.
  """

  alias CosmoHost.Continuum
  alias CosmoHost.Learning.{Outcome, Store}

  @doc """
  Check layer 3 for a LAND on `node_id` citing `evidence_ref`.

  Returns `:ok` (layer satisfied, or the node's graph is not
  outcome-typed) or `{:refused, why}`. Lookup functions may be
  injected (the K11 test does), defaulting to the ledger store.
  """
  def check(node_id, evidence_ref, opts \\ []) do
    policy_fun = Keyword.get(opts, :policy_fun, &Store.fetch_policy/1)
    outcome_fun = Keyword.get(opts, :outcome_fun, &Store.fetch_outcome/1)
    graph_id = Continuum.graph_of(node_id)

    case policy_fun.(graph_id) do
      {:ok, policy} ->
        check_policy(policy, evidence_ref, outcome_fun)

      {:error, reason} ->
        {:refused, "A-1 outcome-typed guard: policy lookup failed: #{inspect(reason)}"}

      policy ->
        check_policy(policy, evidence_ref, outcome_fun)
    end
  end

  defp check_policy("outcome-typed", evidence_ref, outcome_fun),
    do: check_outcome(evidence_ref, outcome_fun)

  defp check_policy(_policy, _evidence_ref, _outcome_fun), do: :ok

  defp check_outcome(evidence_ref, outcome_fun) do
    case outcome_id_from_ref(evidence_ref) do
      nil ->
        {:refused,
         "A-1 outcome-typed guard: evidence ref is not a ledger receipt ref naming an outcome"}

      outcome_id ->
        case outcome_fun.(outcome_id) do
          {:ok, outcome} ->
            if Outcome.satisfies_land_guard?(outcome) do
              :ok
            else
              {:refused,
               "A-1 outcome-typed guard: outcome #{outcome_id} is verdict=#{outcome["verdict"]} " <>
                 "scorer_kind=#{outcome["scorer_kind"]} — LAND requires a verifier/gate pass"}
            end

          :none ->
            {:refused,
             "A-1 outcome-typed guard: evidence ref resolves to no outcome row (#{outcome_id})"}

          {:error, reason} ->
            {:refused, "A-1 outcome-typed guard: outcome lookup failed: #{inspect(reason)}"}
        end
    end
  end

  @doc "The outcome id an evidence ref names (outcome ids ARE receipt ids, §1.3), or nil."
  def outcome_id_from_ref(ref) when is_binary(ref) do
    case Regex.run(~r{^ledger://receipts/(.+)$}, ref) do
      [_, id] -> id
      _ -> nil
    end
  end

  def outcome_id_from_ref(_), do: nil
end
