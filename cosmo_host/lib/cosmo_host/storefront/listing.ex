defmodule CosmoHost.Storefront.Listing do
  @moduledoc """
  The Listing Composer (DESIGN §1.4): drafts for ASINs the account
  is approved to sell, composed **only** from `landed` candidates —
  margin-passed and provenance/compliance-passed. Drafts are
  structured and diff-able and are never auto-submitted in paper
  mode; `store_listing_submit` is the set's one approval-write and
  refuses in paper mode naming the W4 Decision (§6).

  Hard content rules baked in (§3.4): brand copy/images are never
  copied into a draft (the text screen refuses disease claims and
  restricted keywords, and a draft's copy is the seller's own);
  "bought at retail" never maps to condition `New` automatically
  (the condition guard); parallel-import drafts carry the seller's
  own ACL guarantee wording and never imply an AU manufacturer
  warranty.
  """

  alias CosmoHost.Connections.SpApi
  alias CosmoHost.Continuum
  alias CosmoHost.Storefront.{Fees, Gates, Ledger, Native, Nodes, Provenance, Scope}

  @kinds ["offer_existing", "new_asin", "variation_child", "bundle_virtual"]

  # Variation themes per category — the examples carried in
  # RESEARCH §2.2 (secondary-sourced). Validity is membership in the
  # category's current definition: themes were deprecated in bulk in
  # 2025, so a theme outside the definition fails (§1.4/W4.3).
  @variation_themes %{
    "clothing" => ["size", "colour", "size_colour", "package_count"],
    "pet" => ["flavour", "scent", "quantity"],
    "electronics" => ["colour", "configuration", "storage"]
  }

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

  @doc "The listing kinds the composer produces."
  def kinds, do: @kinds

  @doc """
  Compose a listing draft from a landed candidate
  (`store_listing_draft`). Refuses when the candidate is not
  `landed`, when the draft text trips the §3.4 screens, or when a
  `New` condition assertion fails the condition guard.
  """
  def draft(args) do
    with {:ok, candidate_id} <- req_string(args, "candidate_id"),
         {:ok, candidate} <- fetch_candidate(candidate_id),
         :ok <- require_landed(candidate),
         :ok <- check_asin(args, candidate),
         {:ok, kind} <- fetch_kind(args),
         :ok <- require_price_and_title(args),
         :ok <- screen_content(args),
         :ok <- check_condition(args) do
      listing_id = unique_id("lst")
      node_id = Nodes.listing_node(listing_id)
      provenance = Provenance.latest_for_candidate(candidate)

      listing = %{
        "listing_id" => listing_id,
        "node_id" => node_id,
        "candidate_id" => candidate_id,
        "asin" => candidate["asin"],
        "sku" => args["sku"],
        "kind" => kind,
        "condition_assertion" => normalise_condition(args["condition_assertion"]),
        "lot_ref" => candidate["lot_ref"],
        "price_aud" => args["price_cents"],
        "provenance_tier_at_draft" => if(provenance, do: provenance["tier"]),
        "mode" => SpApi.mode(),
        "spapi_submission_ref" => nil,
        "brand_registry" => args["brand_registry"] || false,
        "updated_at" => now()
      }

      {:ok, _} = Ledger.put("storefront_listings", listing)

      {:ok, _} =
        Ledger.insert("storefront_listing_events", %{
          "event_id" => unique_id("evt"),
          "listing_id" => listing_id,
          "seq" => 1,
          "kind" => "drafted",
          "payload" => %{
            "title" => args["title"],
            "bullets" => args["bullets"] || [],
            "components" => args["components"] || [],
            "theme" => args["theme"],
            "condition_source_kind" => args["condition_source_kind"],
            "condition_opened" => args["condition_opened"],
            "condition_damaged" => args["condition_damaged"],
            "image_brief" => args["image_brief"],
            "parallel_import" => args["parallel_import"] || false
          },
          "at" => now(),
          "actor" => actor(args)
        })

      {:ok, _} = Nodes.ensure(node_id, args["title"] || listing_id, actor(args))

      # F-75/F-87: the receipt-only risk tag follows the ASIN's
      # standing tier, not the moment provenance was recorded — a
      # listing drafted after a receipt-only record must carry it.
      # Risk tagging is ASIN-wide and conservative (F-121): if ANY
      # lot of the ASIN currently stands receipt_only, the tag is
      # applied to this listing; the lot-scoped record above
      # governs only the tier the draft records as its own (F-65).
      if standing =
           Provenance.standing_record_for_tier(candidate["asin"], "receipt_only") do
        CosmoHost.Storefront.Tags.assign(
          listing_id,
          "risk",
          "receipt_only_stock",
          "auto:provenance-tier",
          standing["provenance_id"]
        )
      end

      {:ok,
       %{
         "tool" => "store_listing_draft",
         "ok" => true,
         "listing" => listing,
         "node" => %{"node_id" => node_id, "phase" => "proposed"},
         "note" =>
           "a draft is Cosmo's own ledger record — nothing is submitted in paper mode (DESIGN §1.4)"
       }}
    end
  end

  # The draft's ASIN is the candidate's — never a caller-supplied
  # substitute. A mismatched asin argument is refused outright:
  # a landed candidate for one ASIN must not produce a draft (or
  # a submission payload) for another.
  defp check_asin(args, candidate) do
    case args["asin"] do
      nil ->
        :ok

      asin ->
        if asin == candidate["asin"] do
          :ok
        else
          {:error, "asin mismatch: the candidate's ASIN is #{candidate["asin"]}, not #{asin}"}
        end
    end
  end

  defp fetch_candidate(candidate_id) do
    case Scope.candidate_record(candidate_id) do
      nil -> {:error, "not_found: no candidate #{candidate_id}"}
      record -> {:ok, record}
    end
  end

  defp require_landed(candidate) do
    case Nodes.state(candidate["node_id"]) do
      {:ok, "landed"} ->
        :ok

      {:ok, phase} ->
        {:error,
         "refused: listing drafts compose only from a landed candidate (margin pass + provenance/compliance pass); candidate #{candidate["candidate_id"]} is #{phase} (DESIGN §1.4)"}

      {:error, error} ->
        {:error, error}
    end
  end

  defp fetch_kind(args) do
    case args["kind"] do
      kind when kind in @kinds -> {:ok, kind}
      _ -> {:error, "kind must be one of: #{Enum.join(@kinds, ", ")}"}
    end
  end

  defp screen_content(args) do
    text =
      ([args["title"] || ""] ++ (args["bullets"] || []))
      |> Enum.join("\n")

    case Native.call(&Native.Compliance.screen_text/1, %{"text" => text}) do
      {:ok, %{"clear" => true}} ->
        :ok

      {:ok, %{"findings" => findings}} ->
        matched = Enum.map_join(findings, ", ", fn f -> "#{f["kind"]}:#{f["matched"]}" end)

        {:error,
         "refused: draft content trips the §3.4 screens (#{matched}) — hard lines are refusals, not warnings"}

      {:error, error} ->
        {:error, error}
    end
  end

  # F-104: a draft must carry a title and a price — a draft with
  # price_cents nil (stored as price_aud=nil) or no title is
  # refused by name, never composed.
  defp require_price_and_title(args) do
    cond do
      not (is_binary(args["title"]) and args["title"] != "") ->
        {:error, "title_required: a listing draft requires a title (F-104)"}

      not (is_integer(args["price_cents"]) and args["price_cents"] > 0) ->
        {:error,
         "price_required: a listing draft requires price_cents, a positive integer in AUD cents (F-104) — a draft with no price is refused by name"}

      true ->
        :ok
    end
  end

  # F-105/F-120: condition is normalised case-insensitively AND
  # trimmed before the crate guard runs — "new"/"NEW" must not
  # bypass the guard, and neither may padded spellings ("New ",
  # " new"); a non-string condition is refused by name, and a
  # passing New assertion is stored in its canonical form ("New").
  defp normalise_condition(condition) when is_binary(condition) do
    trimmed = String.trim(condition)
    if String.downcase(trimmed) == "new", do: "New", else: trimmed
  end

  defp normalise_condition(condition), do: condition

  defp check_condition(args) do
    cond do
      not is_nil(args["condition_assertion"]) and not is_binary(args["condition_assertion"]) ->
        {:error, "condition_assertion must be a string (F-105)"}

      is_binary(args["condition_assertion"]) and
          String.downcase(String.trim(args["condition_assertion"])) == "new" ->
        guard_args = %{
          "source_kind" => args["condition_source_kind"] || "unknown",
          "opened" => args["condition_opened"] || false,
          "damaged" => args["condition_damaged"] || false
        }

        case Native.call(&Native.Compliance.condition_guard/1, guard_args) do
          {:ok, %{"may_assert_new" => true}} ->
            :ok

          {:ok, %{"reason" => reason}} ->
            {:error, "refused: condition New cannot be asserted — #{reason}"}

          {:error, error} ->
            {:error, error}
        end

      true ->
        :ok
    end
  end

  @doc """
  Validate a draft (`store_listing_validate`): variation-theme
  validity against the category's current definition, bundle
  content rules, a fee re-estimate, and a restriction re-query —
  gates are re-queried, never assumed (§1.4). A fresh restriction
  on the ASIN holds the listing node.
  """
  def validate(args) do
    with {:ok, listing_id} <- req_string(args, "listing_id"),
         {:ok, listing} <- fetch_listing(listing_id) do
      draft = draft_payload(listing_id)

      checks = %{
        "variation_theme" => variation_check(listing, draft, args),
        "bundle_content" => bundle_check(listing, draft),
        "condition_guard" => condition_check(listing, draft),
        "fee_reestimate" => fee_check(listing, args),
        "restriction_requery" => restriction_check(listing)
      }

      failed =
        checks
        |> Enum.filter(fn {_name, check} -> check["result"] == "fail" end)
        |> Enum.map(fn {name, _} -> name end)

      verdict = if failed == [], do: "pass", else: "fail"

      if checks["restriction_requery"]["result"] == "fail" do
        Nodes.transition(listing["node_id"], %{
          "type" => "HOLD",
          "reason" =>
            "restriction appeared on re-query: #{checks["restriction_requery"]["detail"]}"
        })
      end

      seq = Ledger.next_seq("storefront_listing_events", "listing_id", listing_id)

      {:ok, _} =
        Ledger.insert("storefront_listing_events", %{
          "event_id" => unique_id("evt"),
          "listing_id" => listing_id,
          "seq" => seq,
          "kind" => if(verdict == "pass", do: "validated", else: "restricted"),
          "payload" => %{"checks" => checks, "verdict" => verdict},
          "at" => now(),
          "actor" => actor(args)
        })

      {:ok,
       %{
         "tool" => "store_listing_validate",
         "ok" => true,
         "listing_id" => listing_id,
         "verdict" => verdict,
         "failed_checks" => failed,
         "checks" => checks
       }}
    end
  end

  defp fetch_listing(listing_id) do
    case Ledger.get("storefront_listings", listing_id) do
      nil -> {:error, "not_found: no listing #{listing_id}"}
      listing -> {:ok, listing}
    end
  end

  defp draft_payload(listing_id) do
    Ledger.filter("storefront_listing_events", fn e ->
      e["listing_id"] == listing_id and e["kind"] == "drafted"
    end)
    |> Enum.max_by(fn e -> e["seq"] || 0 end, fn -> %{"payload" => %{}} end)
    |> Map.get("payload")
  end

  defp variation_check(listing, draft, args) do
    theme = args["theme"] || draft["theme"]

    cond do
      listing["kind"] != "variation_child" and is_nil(theme) ->
        %{"result" => "not_applicable", "detail" => "not a variation draft"}

      true ->
        category = theme_category(args, listing)

        case Map.fetch(@variation_themes, category || "") do
          :error ->
            %{
              "result" => "fail",
              "detail" =>
                "no current variation-theme definition for category #{inspect(category)} — validity cannot be established (themes were deprecated in bulk in 2025; checked against the current definition)"
            }

          {:ok, valid_themes} ->
            if theme in valid_themes do
              %{
                "result" => "pass",
                "detail" => "theme #{theme} is valid for #{category} under the current definition"
              }
            else
              %{
                "result" => "fail",
                "detail" =>
                  "theme #{inspect(theme)} is not in the current #{category} definition (#{Enum.join(valid_themes, ", ")}) — deprecated or invalid theme"
              }
            end
        end
    end
  end

  # F-116: the candidate's recorded category is authoritative —
  # a caller-supplied category may only fill a gap, never override
  # the record the draft was composed from.
  defp theme_category(args, listing) do
    case Scope.candidate_record(listing["candidate_id"]) do
      %{"category" => category} when is_binary(category) and category != "" ->
        category

      _ ->
        args["category"]
    end
  end

  # F-115: validation re-checks the condition guard over the
  # draft's stored assertion and source facts — the guard is not
  # a draft-time-only check.
  defp condition_check(listing, draft) do
    case listing["condition_assertion"] do
      nil ->
        %{"result" => "not_applicable", "detail" => "no condition assertion on the draft"}

      assertion when is_binary(assertion) ->
        if String.trim(assertion) == "" do
          # Round-2 F-12: a blank assertion is no assertion — it
          # must not be reported as a guard pass.
          %{"result" => "not_applicable", "detail" => "blank condition assertion on the draft"}
        else
          condition_check_asserted(listing, draft)
        end

      _assertion ->
        condition_check_asserted(listing, draft)
    end
  end

  defp condition_check_asserted(listing, draft) do
    assertion = listing["condition_assertion"]

    if is_binary(assertion) and String.downcase(String.trim(assertion)) == "new" and
         not (is_binary(draft["condition_source_kind"]) and
                String.trim(draft["condition_source_kind"]) != "") do
      # F-127: a New assertion whose source facts were never
      # recorded (a draft stored before the facts were stamped)
      # cannot be re-verified — fail closed rather than letting
      # check_condition's defaults (unknown source, unopened,
      # undamaged) stand in for evidence.
      %{
        "result" => "fail",
        "detail" =>
          "condition source facts not recorded on the draft — the New assertion cannot be re-verified at validation (F-115/F-127)"
      }
    else
      args = %{
        "condition_assertion" => assertion,
        "condition_source_kind" => draft["condition_source_kind"],
        "condition_opened" => draft["condition_opened"],
        "condition_damaged" => draft["condition_damaged"]
      }

      case check_condition(args) do
        :ok ->
          %{"result" => "pass", "detail" => "condition guard re-checked at validation (F-115)"}

        {:error, error} ->
          %{"result" => "fail", "detail" => error}
      end
    end
  end

  defp bundle_check(listing, draft) do
    if listing["kind"] != "bundle_virtual" do
      %{"result" => "not_applicable", "detail" => "not a bundle draft"}
    else
      title = draft["title"] || ""
      bullets = draft["bullets"] || []
      brief = draft["image_brief"] || %{}

      problems =
        []
        |> Kernel.++(
          if String.contains?(title, "Bundle"),
            do: [],
            else: ["title does not contain \"Bundle\""]
        )
        |> Kernel.++(
          if(
            match?(first when is_binary(first) and first != "", hd(bullets ++ [""])) and
              String.contains?(String.downcase(hd(bullets ++ [""])), "includes"),
            do: [],
            else: ["first bullet does not name the bundle contents"]
          )
        )
        |> Kernel.++(
          if(brief["shows_all_components"] == true,
            do: [],
            else: ["main image brief does not show every component"]
          )
        )
        |> Kernel.++(
          if(brief["shows_only_components"] == true,
            do: [],
            else: ["main image brief shows more than the components"]
          )
        )

      if problems == [] do
        %{"result" => "pass", "detail" => "bundle content rules satisfied (§1.4)"}
      else
        %{"result" => "fail", "detail" => Enum.join(problems, "; ")}
      end
    end
  end

  defp fee_check(listing, args) do
    estimate_args = %{
      "category" => args["category"] || theme_category(args, listing),
      "price_cents" => listing["price_aud"],
      "weight_grams" => args["weight_grams"],
      "size_tier" => args["size_tier"]
    }

    if Enum.any?(estimate_args, fn {_k, v} -> is_nil(v) end) do
      %{
        "result" => "not_applicable",
        "detail" => "fee re-estimate needs category, price, weight and size tier"
      }
    else
      case Fees.estimate(estimate_args) do
        {:ok, result} ->
          %{
            "result" => "pass",
            "detail" => "fees re-estimated from #{result["source"]}",
            "fees" => result["fees"]
          }

        {:error, error} ->
          %{"result" => "fail", "detail" => error}
      end
    end
  end

  defp restriction_check(listing) do
    asin = listing["asin"]

    cond do
      is_nil(asin) or asin == "" ->
        %{"result" => "not_applicable", "detail" => "no ASIN to re-query"}

      true ->
        case Gates.fresh_state(asin, "asin") do
          nil ->
            %{
              "result" => "fail",
              "detail" =>
                "no fresh restriction check for ASIN #{asin} — gates are re-queried, never assumed (§3.2)"
            }

          "approved" ->
            %{"result" => "pass", "detail" => "fresh restriction check: approved"}

          state ->
            %{"result" => "fail", "detail" => "fresh restriction check: #{state}"}
        end
    end
  end

  @doc """
  Submit a validated draft (`store_listing_submit`) — the set's
  one approval-write. KeptTools has already required
  `"approved" => true`; here the mode gate applies: in paper mode
  the submission refuses naming the W4 Decision, whatever the
  approval. Post-Decision, the order is: a passing validate
  verdict on record, then a fresh approved restriction re-query —
  both BEFORE the external submission, so a restricted or invalid
  draft never reaches Amazon — then the submission, then the
  LAND transition, whose result is honoured: a refused LAND is
  not a live listing (§1.7).
  """
  def submit(args) do
    with {:ok, listing_id} <- req_string(args, "listing_id"),
         {:ok, listing} <- fetch_listing(listing_id),
         :ok <- not_already_submitted(listing) do
      if SpApi.mode() == "paper" do
        {:error,
         "refused_paper_mode: store_listing_submit cannot submit while the SP-API credential placeholder is empty — filling it is Ove's W4 Decision (DESIGN §6). Nothing was submitted."}
      else
        do_submit(listing, args)
      end
    end
  end

  # Submission is not repeatable: a listing that already carries
  # a submission ref has been submitted — a second call must not
  # send a second external submission.
  defp not_already_submitted(listing) do
    case listing["spapi_submission_ref"] do
      nil -> :ok
      ref -> {:error, "already submitted (#{ref}) — a repeat submission is refused"}
    end
  end

  # The latest validation event decides: a `validated` event newer
  # than any `restricted` event is a passing verdict on record.
  defp passing_validation?(listing) do
    Ledger.filter("storefront_listing_events", fn event ->
      event["listing_id"] == listing["listing_id"] and
        event["kind"] in ["validated", "restricted"]
    end)
    |> Enum.max_by(fn event -> event["seq"] || 0 end, fn -> nil end)
    |> case do
      %{"kind" => "validated"} -> true
      _ -> false
    end
  end

  defp do_submit(listing, args) do
    # Preconditions BEFORE any external call: a passing
    # store_listing_validate verdict on record, and a fresh
    # approved restriction state for the ASIN. A restricted or
    # invalid draft must never reach Amazon — the re-query is a
    # precondition of submission, not a post-hoc check on a
    # submission that already happened.
    cond do
      not passing_validation?(listing) ->
        {:error,
         "no passing store_listing_validate verdict on record for this listing — validate before submit"}

      Gates.fresh_state(listing["asin"], "asin") != "approved" ->
        {:error,
         "the restriction re-query for #{listing["asin"]} is not freshly approved — refusing to submit (DESIGN §1.7: the listing does not land on an API response alone)"}

      true ->
        submit_live(listing, args)
    end
  end

  defp submit_live(listing, args) do
    payload = %{
      "asin" => listing["asin"],
      "sku" => listing["sku"],
      "kind" => listing["kind"],
      "price_cents" => listing["price_aud"],
      "condition" => listing["condition_assertion"]
    }

    case SpApi.submit_listing(payload) do
      {:ok, %{"submission_ref" => ref}} ->
        # The LAND transition is the landing: its result is
        # honoured. A refused LAND means the listing is NOT live,
        # whatever the API returned — the submission is recorded
        # as unlanded evidence, never as a live listing. (The
        # draft node is still `proposed` — validate never
        # activates it — so the landing sequence activates first.)
        if Nodes.state(listing["node_id"]) == {:ok, "proposed"} do
          Nodes.transition(listing["node_id"], %{"type" => "ACTIVATE"})
        end

        land_result =
          Nodes.transition(listing["node_id"], %{
            "type" => "LAND",
            "evidenceRef" => "spapi://submissions/#{ref}"
          })

        case land_result do
          {:ok, _landed} ->
            updated =
              Map.merge(listing, %{
                "spapi_submission_ref" => ref,
                "mode" => "live",
                "updated_at" => now()
              })

            {:ok, _} = Ledger.put("storefront_listings", updated)

            seq =
              Ledger.next_seq("storefront_listing_events", "listing_id", listing["listing_id"])

            {:ok, _} =
              Ledger.insert("storefront_listing_events", %{
                "event_id" => unique_id("evt"),
                "listing_id" => listing["listing_id"],
                "seq" => seq,
                "kind" => "accepted",
                "payload" => %{"submission_ref" => ref},
                "at" => now(),
                "actor" => actor(args)
              })

            {:ok,
             %{
               "tool" => "store_listing_submit",
               "ok" => true,
               "listing_id" => listing["listing_id"],
               "submission_ref" => ref,
               "landed" => true
             }}

          refused ->
            reason =
              case refused do
                {:refused, why} -> why
                {:error, why} -> inspect(why)
              end

            seq =
              Ledger.next_seq("storefront_listing_events", "listing_id", listing["listing_id"])

            {:ok, _} =
              Ledger.insert("storefront_listing_events", %{
                "event_id" => unique_id("evt"),
                "listing_id" => listing["listing_id"],
                "seq" => seq,
                "kind" => "submission_unlanded",
                "payload" => %{"submission_ref" => ref, "land_refusal" => reason},
                "at" => now(),
                "actor" => actor(args)
              })

            {:error,
             "submission accepted (#{ref}) but LAND was refused (#{reason}) — the listing is NOT live"}
        end

      {:ok, _other} ->
        {:error, "SP-API submission response carried no submission_ref"}

      {:error, :not_configured} ->
        {:error, "SP-API transport is not configured; nothing was submitted"}

      {:error, error} ->
        {:error, "SP-API submission failed: #{inspect(error)}"}
    end
  end
end
