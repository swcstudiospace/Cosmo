defmodule CosmoHost.Storefront.Tags do
  @moduledoc """
  The tag taxonomy (DESIGN §9): a small controlled vocabulary over
  candidates/listings encoding upsell intent and operational state.
  Tags exist only if they are in `storefront_tag_vocabulary` —
  free-text tags are refused. Assignments are immutable ledger
  records with provenance (`auto:<rule-id>` or `human:<actor>`);
  untagging is a superseding record, never a delete.

  `risk:receipt_only_stock` is auto-applied from the provenance
  tier (§3.1) and cannot be human-removed while that tier stands.
  """

  alias CosmoHost.Continuum
  alias CosmoHost.Storefront.{Ledger, Native}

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
  Seed the v1 vocabulary from the tags crate, completing any rows
  that are missing.

  Returns `:ok` when the vocabulary is in place (already complete,
  or completed by this call) and `{:error, reason}` when a seed
  insert fails — e.g. the ledger table is absent because the
  boot-time DDL did not land in this environment. Seeding is
  completion-based: a call interrupted mid-seed leaves a partial
  vocabulary that the next call completes, so `:ok` is never
  answered for a vocabulary that is not fully in place (a retired
  row keeps its row_id and is never resurrected). Availability
  probes must treat the error as "vocabulary unavailable", never
  raise on it: a probe that raises defeats the honest pending
  projections built on it (Books F-3).
  """
  @spec ensure_vocabulary() :: :ok | {:error, term()}
  def ensure_vocabulary do
    case Native.decode(Native.Tags.vocabulary()) do
      {:ok, %{"vocab_version" => version, "facets" => facets}} ->
        seed_missing(version, facets)

      _ ->
        :ok
    end
  end

  defp seed_missing(version, facets) do
    present =
      MapSet.new(Ledger.all("storefront_tag_vocabulary"), fn row -> row["row_id"] end)

    rows =
      for {facet, tags} <- facets, tag <- tags do
        %{
          "row_id" => "#{version}/#{facet}/#{tag}",
          "vocab_version" => version,
          "facet" => facet,
          "tag" => tag,
          "definition" => definition(facet, tag),
          "auto_rule" => auto_rule(facet, tag),
          "added_at" => now(),
          "retired_at" => nil
        }
      end

    rows
    |> Enum.reject(fn row -> MapSet.member?(present, row["row_id"]) end)
    |> Enum.reduce_while(:ok, fn row, :ok ->
      case Ledger.insert("storefront_tag_vocabulary", row) do
        {:ok, _} -> {:cont, :ok}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp definition(facet, tag) do
    case {facet, tag} do
      {"replenishment", "replenishable"} ->
        "genuinely replenishable: a repeat-purchase consumable cycle exists"

      {"replenishment", "consumable"} ->
        "used up in normal use"

      {"replenishment", "durable"} ->
        "long-life durable good"

      {"replenishment", "seasonal"} ->
        "demand is seasonal"

      {"bundle_role", "bundle_anchor"} ->
        "may anchor a virtual bundle"

      {"bundle_role", "bundle_addon"} ->
        "may be added to a virtual bundle"

      {"bundle_role", "complementary_pair:"} ->
        "complementary_pair:<listing_id> — pairs with the named listing"

      {"bundle_role", "bundle_ineligible"} ->
        "may not appear in bundles"

      {"family", "variation_parent"} ->
        "parent of a variation family"

      {"family", "variation_child"} ->
        "child of a variation family"

      {"family", "variation_gap:"} ->
        "variation_gap:<theme>:<value> — a missing variant worth sourcing"

      {"family", "standalone"} ->
        "not part of a variation family"

      {"offer", "sns_eligible"} ->
        "eligible for Subscribe & Save"

      {"offer", "sns_funded_5"} ->
        "S&S at 5% seller funding"

      {"offer", "sns_funded_10"} ->
        "S&S at 10% seller funding"

      {"offer", "coupon_candidate"} ->
        "candidate for a coupon vehicle"

      {"offer", "deal_candidate"} ->
        "candidate for a deal vehicle"

      {"offer", "btp_candidate"} ->
        "candidate for a business/pricing vehicle"

      {"risk", "receipt_only_stock"} ->
        "stock covered only by receipt-class provenance (auto from §3.1 tier)"

      {"risk", "gate_adjacent"} ->
        "same brand as a gated ASIN"

      {"risk", "aged_stock_watch"} ->
        "modelled stock age over 180 days"

      {"risk", "fx_sensitive"} ->
        "fails at +5% FX stress, passes unstressed"

      {"channel", "fba"} ->
        "fulfilled by Amazon"

      {"channel", "fbm"} ->
        "fulfilled by merchant"

      {"channel", "global_store_competing"} ->
        "the same item is sold via Amazon Global Store — the arbitrage gap is already closed to the customer"

      _ ->
        ""
    end
  end

  defp auto_rule(facet, tag) do
    cond do
      facet in ["family", "channel"] -> "auto:catalogue"
      facet == "risk" and tag == "receipt_only_stock" -> "auto:provenance-tier"
      true -> nil
    end
  end

  @doc "Whether a (facet, tag) pair is in the vocabulary (parameterised prefixes included)."
  def in_vocabulary?(facet, tag) do
    case ensure_vocabulary() do
      :ok ->
        Ledger.filter("storefront_tag_vocabulary", fn row -> row["facet"] == facet end)
        |> Enum.any?(fn row ->
          row["tag"] == tag or
            (String.ends_with?(row["tag"], ":") and String.starts_with?(tag, row["tag"]) and
               String.length(tag) > String.length(row["tag"]))
        end)

      {:error, _} ->
        # The vocabulary could not be seeded (e.g. its ledger table
        # is absent): the honest answer is "not in the vocabulary",
        # so callers degrade instead of crashing (Books F-3).
        false
    end
  end

  @doc """
  Assign or remove a tag (`store_tags_set`). Removal writes a
  superseding record; the history stays intact.
  """
  def set(args) do
    with {:ok, subject} <- req_string(args, "subject"),
         {:ok, facet} <- req_string(args, "facet"),
         {:ok, tag} <- req_string(args, "tag") do
      # Provenance is DERIVED here, never caller-supplied: the
      # tool path is the human path, so every assignment it writes
      # is `human:<actor>`. Accepting a caller "provenance" arg
      # would let a caller mint `auto:` rows or strip protected
      # tags by claiming a non-human provenance.
      provenance = "human:#{actor(args)}"

      if args["remove"] == true do
        remove(subject, facet, tag, provenance)
      else
        assign(subject, facet, tag, provenance, args["evidence_ref"])
      end
    end
  end

  @doc "Assign a tag with an explicit provenance (the internal + tool path)."
  def assign(subject, facet, tag, provenance, evidence_ref \\ nil) do
    ensure_vocabulary()

    if in_vocabulary?(facet, tag) do
      # A fresh assignment supersedes the current one for the
      # same (subject, facet, tag) — the chain is linked, so
      # exactly one current assignment exists per tuple.
      supersedes_id =
        case current_assignment(subject, facet, tag) do
          nil -> nil
          existing -> existing["assignment_id"]
        end

      row = %{
        "assignment_id" => unique_id("tag"),
        "subject" => subject,
        "facet" => facet,
        "tag" => tag,
        "provenance" => provenance,
        "evidence_ref" => evidence_ref,
        "at" => now(),
        "supersedes_id" => supersedes_id,
        "removed" => false
      }

      {:ok, _} = Ledger.insert("storefront_tag_assignments", row)

      {:ok,
       %{
         "tool" => "store_tags_set",
         "ok" => true,
         "action" => "assigned",
         "assignment" => row
       }}
    else
      {:error,
       "tag #{facet}:#{tag} is not in the controlled vocabulary (storefront_tag_vocabulary) — free-text tags are refused (DESIGN §9)"}
    end
  end

  defp remove(subject, facet, tag, provenance) do
    cond do
      # The protected tag clears ONLY through the internal
      # provenance-tier path (apply_provenance_risk/3, which passes
      # the auto provenance when the tier itself upgrades). Any
      # other removal — whatever provenance string it carries —
      # refuses while the tier stands.
      facet == "risk" and tag == "receipt_only_stock" and
        provenance != "auto:provenance-tier" and receipt_only_tier_stands?(subject) ->
        {:error,
         "refused: risk:receipt_only_stock is auto-applied from the provenance tier and cannot be removed while the tier stands (DESIGN §9)"}

      true ->
        case current_assignment(subject, facet, tag) do
          nil ->
            {:error, "not_found: no current assignment of #{facet}:#{tag} on #{subject}"}

          existing ->
            row = %{
              "assignment_id" => unique_id("tag"),
              "subject" => subject,
              "facet" => facet,
              "tag" => tag,
              "provenance" => provenance,
              "evidence_ref" => nil,
              "at" => now(),
              "supersedes_id" => existing["assignment_id"],
              "removed" => true
            }

            {:ok, _} = Ledger.insert("storefront_tag_assignments", row)

            {:ok,
             %{
               "tool" => "store_tags_set",
               "ok" => true,
               "action" => "removed",
               "assignment" => row,
               "superseded" => existing["assignment_id"]
             }}
        end
    end
  end

  defp receipt_only_tier_stands?(subject) do
    asin =
      cond do
        match?(%{}, Ledger.get("storefront_candidates", subject)) ->
          Ledger.get("storefront_candidates", subject)["asin"]

        match?(%{}, Ledger.get("storefront_listings", subject)) ->
          Ledger.get("storefront_listings", subject)["asin"]

        true ->
          # F-112: the subject may BE an ASIN (a direct ASIN-shaped
          # subject) — resolve its tier from the ASIN itself rather
          # than treating it as tier-less and letting the protected
          # tag be removed. Existence only (round-2 F-10): whether
          # the tier STANDS is decided per-lot below, never from an
          # ASIN-wide latest record.
          if CosmoHost.Storefront.Provenance.recorded_for?(subject),
            do: subject,
            else: nil
      end

    # F-121: the tier stands if ANY lot of the ASIN currently
    # stands receipt_only (per-lot latest) — the ASIN-wide latest
    # record may belong to a different, invoice-backed lot.
    is_binary(asin) &&
      CosmoHost.Storefront.Provenance.any_lot_tier?(asin, "receipt_only")
  end

  @doc "The current assignment for one (subject, facet, tag), or nil."
  def current_assignment(subject, facet, tag) do
    current_assignments()
    |> Enum.find(fn row ->
      row["subject"] == subject and row["facet"] == facet and row["tag"] == tag
    end)
  end

  @doc "Every current assignment (optionally for one subject)."
  def current_assignments(subject \\ nil) do
    all = Ledger.all("storefront_tag_assignments")

    superseded_ids =
      MapSet.new(Enum.map(all, fn row -> row["supersedes_id"] end) |> Enum.reject(&is_nil/1))

    # A row is current when nothing supersedes it and it is not itself a removal.
    all
    |> Enum.reject(fn row -> row["removed"] == true end)
    |> Enum.reject(fn row -> MapSet.member?(superseded_ids, row["assignment_id"]) end)
    |> Enum.filter(fn row -> is_nil(subject) or row["subject"] == subject end)
  end

  @doc """
  Facet query over tagged subjects (`store_tags_query`): `all` /
  `any` / `none` lists of `"facet:tag"` strings, evaluated by the
  tags crate's facet algebra.
  """
  def query(args) do
    assignments =
      current_assignments()
      |> Enum.map(fn row ->
        %{"subject" => row["subject"], "facet" => row["facet"], "tag" => row["tag"]}
      end)

    query = %{
      "all" => args["all"] || [],
      "any" => args["any"] || [],
      "none" => args["none"] || []
    }

    case Native.call(&Native.Tags.facet_match/1, %{"assignments" => assignments, "query" => query}) do
      {:ok, result} ->
        {:ok,
         %{
           "tool" => "store_tags_query",
           "ok" => true,
           "subjects" => result["subjects"],
           "count" => result["count"]
         }}

      {:error, error} ->
        {:error, error}
    end
  end

  @doc """
  The provenance-tier hook (§3.1/§9): a receipt-only tier
  auto-applies `risk:receipt_only_stock` to every candidate/listing
  carrying the ASIN; an invoice-grade tier supersedes it.
  """
  def apply_provenance_risk(asin, tier, provenance_id) do
    subjects =
      Ledger.filter("storefront_candidates", fn c -> c["asin"] == asin end)
      |> Enum.map(fn c -> c["candidate_id"] end)
      |> Kernel.++(
        Ledger.filter("storefront_listings", fn l -> l["asin"] == asin end)
        |> Enum.map(fn l -> l["listing_id"] end)
      )

    Enum.each(subjects, fn subject ->
      case tier do
        "receipt_only" ->
          if is_nil(current_assignment(subject, "risk", "receipt_only_stock")) do
            assign(subject, "risk", "receipt_only_stock", "auto:provenance-tier", provenance_id)
          end

        "invoice_grade" ->
          case current_assignment(subject, "risk", "receipt_only_stock") do
            nil -> :ok
            _existing -> remove(subject, "risk", "receipt_only_stock", "auto:provenance-tier")
          end

        _ ->
          :ok
      end
    end)

    :ok
  end
end
