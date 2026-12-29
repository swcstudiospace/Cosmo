defmodule CosmoHost.Storefront.Scope do
  @moduledoc """
  The Scope / candidate pipeline context (DESIGN §1.1): candidates
  enter from three source lanes (Alibaba/1688 supplier lines, Amazon
  US offers, wholesale spreadsheets), are recorded as continuum
  nodes (`store/candidate/<id>`), and carry their source claims —
  landed-cost inputs are *claims* at this stage; the margin engine
  (§1.2) decides. Scope never contacts a supplier and never places
  an order.

  A candidate's scope score (demand signal + gap signal) is
  explicitly **not** a buy decision. Keepa is an enrichment, never a
  gate (§7): without it, `history_signal` is `"absent"` and scoring
  proceeds from source data alone.
  """

  alias CosmoHost.Continuum
  alias CosmoHost.Storefront.{Ledger, Native, Nodes}

  @lanes ["alibaba", "1688", "amazon_us", "wholesale_sheet"]

  @doc "The source lanes a candidate may be scoped from."
  def lanes, do: @lanes

  defp unique_id(prefix),
    do: prefix <> "-" <> Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)

  defp now, do: Continuum.iso_now()
  defp actor(args), do: args["actor"] || "storefront"

  defp req_string(args, name) do
    case args[name] do
      value when is_binary(value) and value != "" -> {:ok, value}
      _ -> {:error, "#{name} must be a non-empty string"}
    end
  end

  @doc """
  Scope a candidate from a source lane (`store_candidate_add`).
  Creates the `proposed` node and activates it (§1.7: ACTIVATE on
  scope). MOQ reality (per-colour/size multiplication) is computed
  by the match crate and flagged on the record when it bites.
  """
  def add(args) do
    with {:ok, lane} <- req_string(args, "source_lane"),
         :ok <- check_lane(lane),
         :ok <- check_classes(args),
         :ok <- check_lot_ref(args),
         {:ok, source_ref} <- req_string(args, "source_ref"),
         {:ok, title} <- req_string(args, "title_claim") do
      candidate_id = unique_id("cand")
      node_id = Nodes.candidate_node(candidate_id)

      moq = moq_reality(args["moq"])
      score = scope_score(args)
      lot_ref = if is_binary(args["lot_ref"]), do: String.trim(args["lot_ref"])

      payload = %{
        "source_lane" => lane,
        "source_ref" => source_ref,
        "title_claim" => title,
        "asin" => args["asin"],
        "upc_ean" => args["upc_ean"],
        "brand" => args["brand"],
        "category" => args["category"],
        "classes" => args["classes"] || [],
        "lot_ref" => lot_ref,
        "no_mandatory_classes" => args["no_mandatory_classes"] == true,
        "moq" => moq,
        "demand_signal" => args["demand_signal"],
        "gap_signal" => args["gap_signal"],
        "supplier_verification" => args["supplier_verification"]
      }

      {:ok, _} =
        Ledger.insert("storefront_candidate_events", %{
          "event_id" => unique_id("evt"),
          "candidate_id" => candidate_id,
          "seq" => 1,
          "kind" => "scoped",
          "payload" => payload,
          "at" => now(),
          "actor" => actor(args)
        })

      snapshot = %{
        "candidate_id" => candidate_id,
        "node_id" => node_id,
        "source_lane" => lane,
        "source_ref" => source_ref,
        "asin" => args["asin"],
        "upc_ean" => args["upc_ean"],
        "title_claim" => title,
        "weight_kg" => args["weight_kg"],
        "dims_cm" => args["dims_cm"],
        "moq_units" => if(moq, do: moq["effective_moq"]),
        "scope_score" => score,
        "history_signal" => "absent",
        "stage" => "scoped",
        "brand" => args["brand"],
        "category" => args["category"],
        "lot_ref" => lot_ref,
        "updated_at" => now()
      }

      {:ok, _} = Ledger.put("storefront_candidates", snapshot)
      {:ok, _} = Nodes.ensure(node_id, title, actor(args))
      {:ok, _} = Nodes.transition(node_id, %{"type" => "ACTIVATE"})

      # F-87: provenance recorded BEFORE this candidate was scoped
      # must still land its risk tier on the candidate — the
      # receipt-only tag follows the (ASIN, lot), not the moment
      # the provenance record happened to be written.
      apply_existing_provenance_risk(args["asin"], lot_ref, candidate_id)

      {:ok,
       %{
         "tool" => "store_candidate_add",
         "ok" => true,
         "candidate" => candidate_view(snapshot),
         "moq_reality" => moq,
         "node" => %{"node_id" => node_id, "phase" => "active"}
       }}
    end
  end

  # F-32: the candidate's mandatory-standard classes must be
  # accounted for at scope time. Omitting them (or passing an
  # empty list) without an explicit `no_mandatory_classes`
  # assertion is a compliance bypass by omission and is refused
  # by name; the margin evaluation gates on the same condition
  # for records that predate this check.
  # F-118: provenance attaches to (ASIN, lot) (DESIGN §3.1). A
  # candidate that names an ASIN must name its lot — omitting
  # lot_ref let a candidate borrow ANY lot's provenance at
  # sufficiency time. A supplied lot_ref must be a non-empty
  # string. Candidates not yet matched to an ASIN need no lot.
  defp check_lot_ref(args) do
    cond do
      is_binary(args["lot_ref"]) and String.trim(args["lot_ref"]) != "" ->
        :ok

      not is_nil(args["lot_ref"]) ->
        {:error, "lot_ref must be a non-blank string (F-118/F-132)"}

      is_binary(args["asin"]) and args["asin"] != "" ->
        {:error,
         "lot_ref_required: a candidate naming an ASIN must name its lot — provenance attaches to (ASIN, lot), DESIGN §3.1 (F-65/F-118)"}

      true ->
        :ok
    end
  end

  defp check_classes(args) do
    classes = args["classes"]
    asserted = args["no_mandatory_classes"] == true

    cond do
      is_list(classes) and classes != [] and
          Enum.all?(classes, fn class -> is_binary(class) and String.trim(class) != "" end) ->
        :ok

      is_list(classes) and classes != [] ->
        {:error,
         "classes_required: every mandatory-standard class must be a non-blank class name — blank or whitespace entries do not account for a class (F-32/F-125)"}

      (is_nil(classes) or classes == []) and asserted ->
        :ok

      is_nil(classes) or classes == [] ->
        {:error,
         "classes_required: a candidate must carry its mandatory-standard classes (DESIGN §3.3), or explicitly assert \"no_mandatory_classes\" => true — an omitted/empty class list is a compliance bypass by omission (F-32)"}

      true ->
        {:error, "classes must be a list of class name strings"}
    end
  end

  defp apply_existing_provenance_risk(asin, lot_ref, candidate_id)
       when is_binary(asin) and asin != "" and is_binary(lot_ref) and lot_ref != "" do
    case CosmoHost.Storefront.Provenance.latest_for(asin, lot_ref) do
      %{"tier" => "receipt_only", "provenance_id" => provenance_id} ->
        CosmoHost.Storefront.Tags.assign(
          candidate_id,
          "risk",
          "receipt_only_stock",
          "auto:provenance-tier",
          provenance_id
        )

      _ ->
        :ok
    end
  end

  defp apply_existing_provenance_risk(_asin, _lot_ref, _candidate_id), do: :ok

  defp check_lane(lane) do
    if lane in @lanes,
      do: :ok,
      else: {:error, "source_lane must be one of: #{Enum.join(@lanes, ", ")}"}
  end

  defp moq_reality(nil), do: nil

  defp moq_reality(moq) when is_map(moq) do
    case Native.call(&Native.Match.moq_reality/1, moq) do
      {:ok, result} -> result
      {:error, _} -> nil
    end
  end

  defp moq_reality(_), do: nil

  defp scope_score(args) do
    case {args["demand_signal"], args["gap_signal"]} do
      {demand, gap} when is_number(demand) and is_number(gap) ->
        Float.round(0.5 * demand + 0.5 * gap, 4)

      _ ->
        nil
    end
  end

  @doc """
  The full candidate record: the derived snapshot merged with the
  scoped event's payload (classes, MOQ, supplier verification) —
  the record the other contexts consume.
  """
  def candidate_record(candidate_id) do
    case Ledger.get("storefront_candidates", candidate_id) do
      nil ->
        nil

      snapshot ->
        scoped =
          Ledger.filter("storefront_candidate_events", fn event ->
            event["candidate_id"] == candidate_id and event["kind"] == "scoped"
          end)
          |> Enum.min_by(fn event -> event["seq"] || 0 end, fn -> %{"payload" => %{}} end)

        Map.merge(snapshot, %{
          "classes" => scoped["payload"]["classes"] || [],
          "lot_ref" => scoped["payload"]["lot_ref"] || snapshot["lot_ref"],
          "no_mandatory_classes" => scoped["payload"]["no_mandatory_classes"] || false,
          "moq" => scoped["payload"]["moq"],
          "supplier_verification" => scoped["payload"]["supplier_verification"]
        })
    end
  end

  @doc "List candidates (`store_candidate_list`), filtered by stage/lane."
  def list(args) do
    limit = args["limit"] || 50

    candidates =
      Ledger.all("storefront_candidates")
      |> Enum.filter(fn c -> is_nil(args["stage"]) or c["stage"] == args["stage"] end)
      |> Enum.filter(fn c ->
        is_nil(args["source_lane"]) or c["source_lane"] == args["source_lane"]
      end)
      |> Enum.sort_by(fn c -> c["candidate_id"] end)
      |> Enum.take(limit)
      |> Enum.map(&candidate_view/1)

    {:ok,
     %{
       "tool" => "store_candidate_list",
       "ok" => true,
       "count" => length(candidates),
       "candidates" => candidates
     }}
  end

  @doc "One candidate with its phase, latest evaluation and provenance tier (`store_candidate_get`)."
  def get(args) do
    with {:ok, candidate_id} <- req_string(args, "candidate_id") do
      case candidate_record(candidate_id) do
        nil ->
          {:error, "not_found: no candidate #{candidate_id}"}

        record ->
          phase =
            case Nodes.state(record["node_id"]) do
              {:ok, state} -> state
              _ -> nil
            end

          latest_evaluation =
            Ledger.filter("storefront_margin_evaluations", fn e ->
              e["candidate_id"] == candidate_id
            end)
            |> Enum.max_by(fn e -> e["at"] || "" end, fn -> nil end)

          {:ok,
           %{
             "tool" => "store_candidate_get",
             "ok" => true,
             "candidate" => candidate_view(record),
             "phase" => phase,
             "classes" => record["classes"],
             "moq" => record["moq"],
             "supplier_verification" => record["supplier_verification"],
             "latest_evaluation" =>
               if(latest_evaluation,
                 do: %{
                   "evaluation_id" => latest_evaluation["evaluation_id"],
                   "verdict" => latest_evaluation["verdict"],
                   "kill_rule" => latest_evaluation["kill_rule"],
                   "net_aud_per_unit" => latest_evaluation["net_aud_per_unit"],
                   "at" => latest_evaluation["at"]
                 }
               )
           }}
      end
    end
  end

  @doc """
  Record a Keepa enrichment against a candidate (§7): an `enriched`
  event plus the derived snapshot's history signal. Called by the
  Keepa read path; enrichment never gates anything.
  """
  def record_enrichment(candidate_id, summary, actor_name \\ "storefront") do
    case Ledger.get("storefront_candidates", candidate_id) do
      nil ->
        {:error, "not_found: no candidate #{candidate_id}"}

      snapshot ->
        seq = Ledger.next_seq("storefront_candidate_events", "candidate_id", candidate_id)

        {:ok, _} =
          Ledger.insert("storefront_candidate_events", %{
            "event_id" => unique_id("evt"),
            "candidate_id" => candidate_id,
            "seq" => seq,
            "kind" => "enriched",
            "payload" => %{"keepa_summary" => summary},
            "at" => now(),
            "actor" => actor_name
          })

        {:ok, _} =
          Ledger.put(
            "storefront_candidates",
            Map.merge(snapshot, %{"history_signal" => "present", "updated_at" => now()})
          )

        {:ok, snapshot}
    end
  end

  @doc "Update a candidate snapshot's stage (derived state) after an evaluation or check."
  def set_stage(candidate_id, stage) do
    case Ledger.get("storefront_candidates", candidate_id) do
      nil ->
        {:error, "not_found: no candidate #{candidate_id}"}

      snapshot ->
        Ledger.put(
          "storefront_candidates",
          Map.merge(snapshot, %{"stage" => stage, "updated_at" => now()})
        )
    end
  end

  @doc """
  Rebuild a candidate snapshot from its event stream plus its
  evaluations (snapshots are derived, §8): identity fields from the
  scoped event, stage from the latest evaluation verdict and the
  node's phase.
  """
  def rebuild_snapshot(candidate_id) do
    case candidate_record(candidate_id) do
      nil ->
        {:error, "not_found: no candidate #{candidate_id}"}

      record ->
        phase =
          case Nodes.state(record["node_id"]) do
            {:ok, state} -> state
            _ -> nil
          end

        latest_evaluation =
          Ledger.filter("storefront_margin_evaluations", fn e ->
            e["candidate_id"] == candidate_id
          end)
          |> Enum.max_by(fn e -> e["at"] || "" end, fn -> nil end)

        stage =
          cond do
            phase == "landed" -> "landed"
            phase == "held" -> "held"
            latest_evaluation != nil -> "evaluated"
            true -> record["stage"]
          end

        set_stage(candidate_id, stage)
    end
  end

  defp candidate_view(record) do
    Map.take(record, [
      "candidate_id",
      "node_id",
      "source_lane",
      "source_ref",
      "asin",
      "upc_ean",
      "title_claim",
      "weight_kg",
      "dims_cm",
      "moq_units",
      "scope_score",
      "history_signal",
      "stage",
      "brand",
      "category",
      "lot_ref",
      "updated_at"
    ])
  end
end
