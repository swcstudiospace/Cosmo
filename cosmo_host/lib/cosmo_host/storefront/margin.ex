defmodule CosmoHost.Storefront.Margin do
  @moduledoc """
  The margin engine context (DESIGN §1.2/§2): assembles the full
  parameter set for a candidate, runs the `storefront_margin`
  crate, persists the immutable evaluation, and drives the
  candidate node by the verdict —

    * `pass` → `LAND` with the evidence ref (margin evaluation +
      provenance record), once the §3.3 checklist is also clear;
    * `kill` → `HOLD` with the firing kill-rule as the reason (a
      killed candidate is held, never deleted — `REPROPOSE` with a
      changed parameter set is the recorded retry path);
    * `gated` (kill-rule 7, or a missing UNSOURCED input) → `GATE`
      with the exact question named;
    * a failing compliance item → `HOLD` (the Compliance context
      performs that hold when the check is recorded; here it is
      re-checked before any landing).

  An evaluation is immutable once written; re-evaluation is a new
  record. Evaluating a `held` candidate requires
  `"repropose" => true` — the node is REPROPOSEd and re-activated
  first, so the retry is on the record.
  """

  alias CosmoHost.Continuum
  alias CosmoHost.Storefront.{Compliance, Config, Ledger, Native, Nodes, Provenance, Scope}

  defp unique_id(prefix),
    do: prefix <> "-" <> Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)

  defp now, do: Continuum.iso_now()

  defp req_string(args, name) do
    case args[name] do
      value when is_binary(value) and value != "" -> {:ok, value}
      _ -> {:error, "#{name} must be a non-empty string"}
    end
  end

  @doc "Run the margin engine over a candidate + parameter set (`store_margin_evaluate`)."
  def evaluate(args) do
    with {:ok, candidate_id} <- req_string(args, "candidate_id"),
         {:ok, candidate} <- fetch_candidate(candidate_id),
         {:ok, params} <- fetch_params(args),
         :ok <- classes_gate(candidate),
         :ok <- prepare_node(candidate, args) do
      request = assemble_request(candidate, params)
      evaluation_id = unique_id("eval")

      case Native.call(&Native.Margin.evaluate/1, request) do
        {:error, error} ->
          handle_engine_error(candidate, error)

        {:ok, result} ->
          record = persist_evaluation(evaluation_id, candidate_id, request, result)
          node_outcome = drive_node(candidate, record, result)

          {:ok,
           %{
             "tool" => "store_margin_evaluate",
             "ok" => true,
             "evaluation" => record,
             "verdict" => result["verdict"],
             "kill_rule" => result["kill_rule"],
             "rules_fired" => result["rules_fired"],
             "node_phase" => phase_of(candidate),
             "node_outcome" => node_outcome
           }}
      end
    end
  end

  defp fetch_candidate(candidate_id) do
    case Scope.candidate_record(candidate_id) do
      nil -> {:error, "not_found: no candidate #{candidate_id}"}
      record -> {:ok, record}
    end
  end

  # F-32 (defence in depth): a candidate whose mandatory-standard
  # classes were never accounted for (no classes carried and no
  # explicit no-mandatory-classes assertion on its scoped record)
  # GATEs at evaluation instead of evaluating past the §3.3
  # checklist. Scope.add refuses such candidates at scope time;
  # this catches records written before that check existed.
  defp classes_gate(candidate) do
    # F-134: a class list carrying blank or non-string entries
    # (a record written before Scope.add validated them, F-125)
    # is as unaccounted as an empty list.
    classes = candidate["classes"] || []

    accounted? =
      classes != [] and
        Enum.all?(classes, fn class -> is_binary(class) and String.trim(class) != "" end)

    if not accounted? and candidate["no_mandatory_classes"] != true do
      question =
        "mandatory-standard classes not accounted for (F-32): the candidate carries no classes and no no_mandatory_classes assertion — record its §3.3 classes or assert none apply"

      case Nodes.transition(candidate["node_id"], %{"type" => "GATE", "question" => question}) do
        {:ok, _} ->
          Scope.set_stage(candidate["candidate_id"], "gated")

        _ ->
          # F-128: a refused GATE most often means the node is
          # already gated (a repeat evaluation) — its stage mirror
          # must still read gated; any other state is left alone.
          if Nodes.state(candidate["node_id"]) == {:ok, "gated"} do
            Scope.set_stage(candidate["candidate_id"], "gated")
          end

          :ok
      end

      {:error, "gated: #{question}"}
    else
      :ok
    end
  end

  defp fetch_params(args) do
    case args["params"] do
      params when is_map(params) -> {:ok, params}
      _ -> {:error, "params must be the full margin parameter set object (DESIGN §2.1)"}
    end
  end

  # Bring the node into a state where an evaluation outcome can be
  # applied: gated → GATE_APPROVE (the evaluation supplies the
  # answer), proposed → ACTIVATE, held → REPROPOSE + ACTIVATE only
  # on the recorded retry path.
  defp prepare_node(candidate, args) do
    node_id = candidate["node_id"]

    case Nodes.state(node_id) do
      {:ok, "active"} ->
        :ok

      {:ok, "gated"} ->
        case Nodes.transition(node_id, %{
               "type" => "GATE_APPROVE",
               "note" => "evaluation inputs supplied"
             }) do
          {:ok, _} -> :ok
          {:refused, why} -> {:error, "could not resume gated candidate: #{why}"}
          {:error, reason} -> {:error, "could not resume gated candidate: #{inspect(reason)}"}
        end

      {:ok, "proposed"} ->
        case Nodes.transition(node_id, %{"type" => "ACTIVATE"}) do
          {:ok, _} -> :ok
          {:refused, why} -> {:error, "could not activate candidate: #{why}"}
          {:error, reason} -> {:error, "could not activate candidate: #{inspect(reason)}"}
        end

      {:ok, "held"} ->
        if args["repropose"] == true do
          with {:ok, _} <-
                 Nodes.transition(node_id, %{
                   "type" => "REPROPOSE",
                   "note" => "re-evaluation with a changed parameter set"
                 }),
               {:ok, _} <- Nodes.transition(node_id, %{"type" => "ACTIVATE"}) do
            :ok
          else
            {:refused, why} -> {:error, "could not repropose held candidate: #{why}"}
            {:error, reason} -> {:error, "could not repropose held candidate: #{inspect(reason)}"}
          end
        else
          {:error,
           "candidate is held (killed or blocked): re-evaluation is the REPROPOSE path — pass \"repropose\" => true with a changed parameter set"}
        end

      {:ok, "landed"} ->
        {:error, "candidate has already landed; a re-evaluation does not move a landed node"}

      {:error, error} ->
        {:error, error}

      other ->
        {:error, "unexpected node state: #{inspect(other)}"}
    end
  end

  defp assemble_request(candidate, params) do
    {sufficient, _reason} = Provenance.sufficient_for?(candidate)

    params
    |> Map.put_new("weight_grams_per_unit", weight_grams(candidate))
    |> Map.put_new("dims_cm", candidate["dims_cm"])
    |> Map.put("provenance_sufficient", sufficient)
    |> Map.put("mandatory_standard_class", (candidate["classes"] || []) != [])
    # The kill thresholds are owner-controlled configuration
    # (§2.4/§3.2 configurables), never caller input: a caller who
    # could set min_net_cents in the evaluate params could switch
    # the kill rules off. Forced from Config, overriding params.
    |> Map.put("thresholds", Config.get("kill_thresholds"))
    |> Map.reject(fn {_k, v} -> is_nil(v) end)
  end

  defp weight_grams(candidate) do
    case candidate["weight_kg"] do
      kg when is_number(kg) -> round(kg * 1000)
      _ -> nil
    end
  end

  # A missing UNSOURCED input is the candidate's gating question,
  # not an error to hide (§2.3): the node GATEs with the question
  # named and the tool reports the gate.
  defp handle_engine_error(candidate, error) do
    if String.starts_with?(error, "missing required input:") do
      question = "margin evaluation needs an input with no default: #{error}"

      case Nodes.transition(candidate["node_id"], %{"type" => "GATE", "question" => question}) do
        {:ok, _} ->
          Scope.set_stage(candidate["candidate_id"], "gated")

        _ ->
          # F-128: a refused GATE most often means the node is
          # already gated (a repeat evaluation) — its stage mirror
          # must still read gated; any other state is left alone.
          if Nodes.state(candidate["node_id"]) == {:ok, "gated"} do
            Scope.set_stage(candidate["candidate_id"], "gated")
          end

          :ok
      end

      {:ok,
       %{
         "tool" => "store_margin_evaluate",
         "ok" => true,
         "outcome" => "gated",
         "candidate_id" => candidate["candidate_id"],
         "question" => question,
         "node_phase" => "gated"
       }}
    else
      {:error, error}
    end
  end

  defp persist_evaluation(evaluation_id, candidate_id, request, result) do
    # The §8 columns, plus `detail`: the full crate output, so
    # store_margin_get serves every cost line without recomputation.
    record = %{
      "evaluation_id" => evaluation_id,
      "candidate_id" => candidate_id,
      "engine_version" => result["engine_version"],
      "fee_table_version" => result["fee_table_version"],
      "params" => request,
      "detail" => result,
      "cash_landed_aud" => result["cash_landed_cents_per_unit"],
      "economic_landed_aud" => result["economic_landed_cents_per_unit"],
      "net_aud_per_unit" => result["net_cents_per_unit"],
      "margin_pct" => if(result["margin_bp"], do: result["margin_bp"] / 100),
      "margin_per_kg" => result["margin_per_kg_cents"],
      "roi_on_landed" => if(result["roi_bp"], do: result["roi_bp"] / 100),
      "fx_stressed_net" => result["stressed_net_cents_per_unit"],
      "verdict" => result["verdict"],
      "kill_rule" => result["kill_rule"],
      "at" => now()
    }

    {:ok, _} = Ledger.insert("storefront_margin_evaluations", record)
    record
  end

  # Apply the verdict to the node. Returns a short outcome string
  # for the tool result; a refused transition is reported in it,
  # never swallowed.
  defp drive_node(candidate, record, result) do
    node_id = candidate["node_id"]
    candidate_id = candidate["candidate_id"]

    case result["verdict"] do
      "pass" ->
        case Compliance.verdict_for(candidate_id, candidate["classes"] || []) do
          {"fail", failing, _missing} ->
            reason = "mandatory-standard failure: #{hd(failing)}"
            Nodes.transition(node_id, %{"type" => "HOLD", "reason" => reason})
            Scope.set_stage(candidate_id, "held")
            "held: #{reason}"

          {"incomplete", _failing, missing} ->
            question =
              "compliance checklist incomplete for classes #{inspect(candidate["classes"])}: #{Enum.join(missing, "; ")}"

            Nodes.transition(node_id, %{"type" => "GATE", "question" => question})
            Scope.set_stage(candidate_id, "gated")
            "gated: #{question}"

          _clear ->
            land(candidate, record)
        end

      "kill" ->
        reason =
          "margin kill rule #{result["kill_rule"]} (rules fired: #{inspect(result["rules_fired"])})"

        Nodes.transition(node_id, %{"type" => "HOLD", "reason" => reason})
        Scope.set_stage(candidate_id, "held")
        "held: #{reason}"

      "gated" ->
        Nodes.transition(node_id, %{"type" => "GATE", "question" => result["gate_reason"]})
        Scope.set_stage(candidate_id, "gated")
        "gated: #{result["gate_reason"]}"

      _landed_only ->
        Scope.set_stage(candidate_id, "costed")
        "costed (no sell side in the parameter set)"
    end
  end

  defp land(candidate, record) do
    candidate_id = candidate["candidate_id"]
    # F-131: the LAND receipt's evidence is the candidate's OWN
    # lot record — never an ASIN-wide latest (the sufficiency
    # decision itself is made lot-scoped at evaluation time via
    # Provenance.sufficient_for?/1).
    provenance = Provenance.latest_for_candidate(candidate)
    provenance_id = if provenance, do: provenance["provenance_id"], else: ""

    with {:ok, evidence_ref} <-
           Nodes.seed_land_receipt(record["evaluation_id"], provenance_id, candidate_id),
         :ok <- check_layer2(evidence_ref),
         {:ok, _record} <-
           Nodes.transition(candidate["node_id"], %{
             "type" => "LAND",
             "evidenceRef" => evidence_ref
           }) do
      Scope.set_stage(candidate_id, "landed")
      "landed with evidence #{evidence_ref}"
    else
      {:refused, why} -> "LAND refused: #{why}"
      {:error, reason} -> "LAND failed: #{inspect(reason)}"
    end
  end

  # In ledger-disabled mode the Driver's receipt check is replaced
  # by the storefront-ledger resolution (Nodes moduledoc); in
  # ledger mode the Driver performs layer 2 itself.
  defp check_layer2(evidence_ref) do
    if Ledger.sql_backend?() or Nodes.evidence_resolves?(evidence_ref) do
      :ok
    else
      {:error, "landing evidence does not resolve in the storefront ledger"}
    end
  end

  defp phase_of(candidate) do
    case Nodes.state(candidate["node_id"]) do
      {:ok, state} -> state
      _ -> nil
    end
  end

  @doc "Read a persisted evaluation (`store_margin_get`)."
  def get(args) do
    with {:ok, evaluation_id} <- req_string(args, "evaluation_id") do
      case Ledger.get("storefront_margin_evaluations", evaluation_id) do
        nil ->
          {:error, "not_found: no evaluation #{evaluation_id}"}

        record ->
          {:ok,
           %{
             "tool" => "store_margin_get",
             "ok" => true,
             "evaluation" => record
           }}
      end
    end
  end
end
