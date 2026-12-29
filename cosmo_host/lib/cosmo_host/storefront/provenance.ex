defmodule CosmoHost.Storefront.Provenance do
  @moduledoc """
  Provenance & compliance gate, part 1: per-ASIN invoice-grade
  provenance tracking (DESIGN §3.1). One record per (ASIN, supply
  lot) — provenance attaches to stock, not just to a product.

  This context records document *metadata + verification state*
  only. It never generates, edits, completes or back-dates a
  document: a request shaped like document generation is refused
  (§3.4.1, a hard line encoded as a refusal, not a warning).
  """

  alias CosmoHost.Storefront.{Config, Ledger, Native, Tags}

  # Keys whose presence marks a request as document generation /
  # editing rather than metadata recording (§3.4.1).
  @fabrication_keys [
    "generate",
    "create_document",
    "edit_document",
    "complete_document",
    "backdate",
    "document_content",
    "template"
  ]

  defp unique_id(prefix),
    do: prefix <> "-" <> Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)

  # The newest record decides the tier, so two records made in the same
  # millisecond must still order: this one keeps microseconds.
  defp verified_now, do: DateTime.to_iso8601(DateTime.utc_now())
  defp actor(args), do: args["actor"] || "storefront"

  defp req_string(args, name) do
    case args[name] do
      value when is_binary(value) and value != "" -> {:ok, value}
      _ -> {:error, "#{name} must be a non-empty string"}
    end
  end

  @doc """
  Record provenance document metadata for a lot
  (`store_provenance_record`). The tier is derived by the
  compliance crate from the recorded facts — never asserted by the
  caller.
  """
  def record(args) do
    with :ok <- refuse_fabrication(args),
         {:ok, asin} <- req_string(args, "asin"),
         {:ok, lot_ref} <- req_string(args, "lot_ref"),
         :ok <- check_lot_ref(lot_ref),
         {:ok, doc_kind} <- req_string(args, "doc_kind") do
      lot_ref = String.trim(lot_ref)

      derive_args = %{
        "doc_kind" => doc_kind,
        "supplier_identity_visible" => args["supplier_identity_visible"] || false,
        "buyer_name_exact_match" => args["buyer_name_exact_match"] || false,
        "dated" => args["dated"] || false,
        "product_identifiable" => args["product_identifiable"] || false,
        "pricing_only_redaction" => args["pricing_only_redaction"] || false,
        "units_on_doc" => args["units_on_doc"] || 0,
        "units_needed" => args["units_needed"] || 0
      }

      case Native.call(&Native.Compliance.derive_tier/1, derive_args) do
        {:ok, %{"tier" => tier, "reasons" => reasons}} ->
          record = %{
            "provenance_id" => unique_id("prov"),
            "seq" => Ledger.next_seq("storefront_provenance_records", "asin", asin),
            "asin" => asin,
            "lot_ref" => lot_ref,
            "tier" => tier,
            "doc_kind" => doc_kind,
            "supplier_name" => args["supplier_name"],
            "buyer_name_match" => args["buyer_name_exact_match"] || false,
            "doc_date" => args["doc_date"],
            "units_on_doc" => args["units_on_doc"] || 0,
            "units_covered" => args["units_needed"] || 0,
            "pricing_only_redaction" => args["pricing_only_redaction"] || false,
            "file_ref" => args["file_ref"],
            "verified_by" => args["verified_by"] || actor(args),
            "verified_at" => verified_now(),
            "supersedes_id" => args["supersedes_id"]
          }

          {:ok, _} = Ledger.insert("storefront_provenance_records", record)
          Tags.apply_provenance_risk(asin, tier, record["provenance_id"])

          {:ok,
           %{
             "tool" => "store_provenance_record",
             "ok" => true,
             "provenance" => record,
             "tier" => tier,
             "tier_reasons" => reasons
           }}

        {:error, error} ->
          {:error, error}
      end
    end
  end

  defp refuse_fabrication(args) do
    attempted =
      Enum.filter(@fabrication_keys, fn key ->
        value = args[key]
        not is_nil(value) and value != false and value != ""
      end)

    action = args["action"]

    if attempted != [] or action in ["generate", "edit", "create", "complete", "backdate"] do
      {:error,
       "refused_document_fabrication: store_provenance_record records metadata of genuine documents only — it never creates, edits, completes, templates or back-dates an invoice, LOA, licence, test report or certificate (DESIGN §3.4.1)"}
    else
      :ok
    end
  end

  @doc """
  The latest provenance record for an ASIN, or nil. With a
  `lot_ref`, the latest record **for that lot** (F-65: provenance
  attaches to (ASIN, lot), DESIGN §3.1 — an invoice_grade record
  for one lot must never clear another lot's stock).
  """
  def latest_for(asin, lot_ref \\ nil) do
    Ledger.filter("storefront_provenance_records", fn r ->
      r["asin"] == asin and (is_nil(lot_ref) or r["lot_ref"] == lot_ref)
    end)
    |> Enum.max_by(fn r -> {r["verified_at"] || "", r["seq"] || 0} end, fn -> nil end)
  end

  @doc """
  Whether ANY provenance record exists for an ASIN (PR #374
  round-2 F-10). Used where a caller must decide whether a
  subject string names an ASIN with provenance at all — an
  existence probe only; tier decisions go through the lot-scoped
  reads, never an ASIN-wide latest record.
  """
  def recorded_for?(asin) do
    Ledger.filter("storefront_provenance_records", fn r -> r["asin"] == asin end) != []
  end

  @doc """
  The latest provenance record for a candidate's OWN (ASIN, lot)
  (F-118). A candidate that names no lot has no lot provenance:
  the ASIN-wide `latest_for/1` must never stand in for a lot the
  candidate does not name, or one lot's invoice_grade record
  clears another lot's unprovenanced stock.
  """
  def latest_for_candidate(candidate) do
    case candidate["lot_ref"] do
      lot when is_binary(lot) and lot != "" ->
        if String.trim(lot) == "", do: nil, else: latest_for(candidate["asin"], String.trim(lot))

      _ ->
        nil
    end
  end

  @doc """
  Whether ANY lot of the ASIN currently stands at the given tier
  (F-121): records are grouped per lot and each lot's latest
  record decides that lot's tier — one lot's newer invoice_grade
  record must not clear another lot's standing receipt_only tier.
  """
  def any_lot_tier?(asin, tier), do: standing_record_for_tier(asin, tier) != nil

  @doc """
  The standing record for a tier: among the lots whose LATEST
  record is at `tier`, the most recently verified one (or nil).
  Backs `any_lot_tier?/2` and the draft-time risk re-application,
  which needs the standing record's id as its evidence ref.
  """
  def standing_record_for_tier(asin, tier) do
    Ledger.filter("storefront_provenance_records", fn r -> r["asin"] == asin end)
    |> Enum.group_by(fn r -> r["lot_ref"] end)
    |> Enum.map(fn {_lot, records} ->
      Enum.max_by(records, fn r -> {r["verified_at"] || "", r["seq"] || 0} end, fn -> nil end)
    end)
    |> Enum.reject(&is_nil/1)
    |> Enum.filter(fn r -> r["tier"] == tier end)
    |> Enum.max_by(fn r -> {r["verified_at"] || "", r["seq"] || 0} end, fn -> nil end)
  end

  # F-132: a whitespace-only lot_ref names no lot.
  defp check_lot_ref(lot_ref) do
    if String.trim(lot_ref) == "" do
      {:error, "lot_ref must be a non-blank string (F-132)"}
    else
      :ok
    end
  end

  @doc """
  Per-ASIN provenance view (`store_provenance_get`): the tier per
  lot plus appeal-readiness arithmetic (180-day application window,
  365-day appeal window, unit minimums) from the gate configurables.
  """
  def get(args) do
    with {:ok, asin} <- req_string(args, "asin") do
      records =
        Ledger.filter("storefront_provenance_records", fn r -> r["asin"] == asin end)
        |> Enum.sort_by(fn r -> r["verified_at"] || "" end, :desc)

      lots =
        records
        |> Enum.group_by(fn r -> r["lot_ref"] end)
        |> Enum.map(fn {lot_ref, lot_records} ->
          latest = hd(lot_records)

          %{
            "lot_ref" => lot_ref,
            "tier" => latest["tier"],
            "provenance_id" => latest["provenance_id"],
            "doc_kind" => latest["doc_kind"],
            "doc_date" => latest["doc_date"],
            "units_on_doc" => latest["units_on_doc"],
            "verified_at" => latest["verified_at"]
          }
        end)

      readiness = appeal_readiness(records, args)

      {:ok,
       %{
         "tool" => "store_provenance_get",
         "ok" => true,
         "asin" => asin,
         "lots" => lots,
         "appeal_readiness" => readiness,
         "config_source" => Config.source_note("gate_defaults")
       }}
    end
  end

  defp appeal_readiness(records, args) do
    invoice =
      Enum.find(records, fn r -> r["tier"] == "invoice_grade" and not is_nil(r["doc_date"]) end)

    case invoice do
      nil ->
        nil

      record ->
        case Date.from_iso8601(String.slice(record["doc_date"], 0, 10)) do
          {:ok, doc_date} ->
            age_days = Date.diff(Date.utc_today(), doc_date)
            config = Config.get("gate_defaults")

            case Native.call(&Native.Compliance.gate_arithmetic/1, %{
                   "doc_age_days" => age_days,
                   "invoice_max_age_days" => config["invoice_max_age_days"],
                   "appeal_max_age_days" => config["appeal_max_age_days"],
                   "units_on_doc" => record["units_on_doc"],
                   "invoice_min_units" => config["invoice_min_units"],
                   "units_needed" => args["units_needed"] || record["units_covered"] || 0
                 }) do
              {:ok, arithmetic} -> Map.put(arithmetic, "provenance_id", record["provenance_id"])
              {:error, _} -> nil
            end

          _ ->
            nil
        end
    end
  end

  @doc """
  Whether the provenance position is sufficient for the gates a
  candidate faces (DESIGN §2.4 rule 1 — the hard provenance gate).
  Returns `{sufficient?, reason}`:

    * `invoice_grade` is sufficient;
    * `receipt_only` is sufficient only when every relevant gate
      (ASIN, brand, category) has a fresh recorded check in state
      `approved` — with no gate checks recorded, sufficiency is
      unproven and the answer is no;
    * `none` (or no record) is never sufficient.
  """
  @spec sufficient_for?(map()) :: {boolean(), binary()}
  def sufficient_for?(candidate) do
    asin = candidate["asin"]

    cond do
      is_nil(asin) or asin == "" ->
        {false, "no ASIN matched yet — no provenance can attach"}

      true ->
        case latest_for_candidate(candidate) do
          nil ->
            if is_binary(candidate["lot_ref"]) and candidate["lot_ref"] != "" do
              {false,
               "no provenance record for ASIN #{asin} lot #{candidate["lot_ref"]} (F-65: provenance is lot-scoped, DESIGN §3.1)"}
            else
              {false,
               "candidate for ASIN #{asin} names no lot — provenance attaches to (ASIN, lot) and no lot's record may clear it (F-65/F-118)"}
            end

          %{"tier" => "invoice_grade"} ->
            {true, "invoice_grade provenance"}

          %{"tier" => "receipt_only"} ->
            receipt_only_sufficiency(candidate)

          %{"tier" => tier} ->
            {false, "provenance tier #{tier} is never sufficient"}
        end
    end
  end

  # Receipt-only sufficiency is per-gate complete (DESIGN §3.1):
  # EVERY relevant gate — the ASIN gate, the brand gate and the
  # category gate, for each subject the candidate carries — must
  # have its own fresh `approved` check. A subset, however clean,
  # is not sufficiency: an unchecked gate is an unproven gate
  # (§3.2: gate state is only ever a live query result).
  defp receipt_only_sufficiency(candidate) do
    required =
      [
        {candidate["asin"], "asin"},
        {candidate["brand"], "brand"},
        {candidate["category"], "category"}
      ]
      |> Enum.filter(fn {subject, _kind} -> is_binary(subject) and subject != "" end)

    outcomes =
      Enum.map(required, fn {subject, kind} ->
        {subject, kind, CosmoHost.Storefront.Gates.fresh_state(subject, kind)}
      end)

    unproven = Enum.filter(outcomes, fn {_s, _k, state} -> state != "approved" end)

    if unproven == [] do
      {true, "receipt_only provenance over ASIN/brand/category gates all freshly approved"}
    else
      named =
        Enum.map_join(unproven, ", ", fn {subject, kind, state} ->
          "#{subject}/#{kind}=#{state || "unchecked"}"
        end)

      {false, "receipt_only provenance cannot satisfy gates: #{named}"}
    end
  end
end
