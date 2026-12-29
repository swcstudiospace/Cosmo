defmodule CosmoHost.StorefrontTest do
  @moduledoc """
  Storefront W3–W5 host proof (DESIGN §11): the 19-tool surface,
  the W3.2 candidate continuum end-to-end (scope → evaluate →
  landed/held with evidence refs; a killed candidate REPROPOSEs
  with a changed parameter set), the W4.1 provenance/compliance
  gates, W4.2 gate configurables, W4.3 listing composition rules,
  W4.4 the paper-mode SP-API boundary (suite green with the
  credential placeholder empty; fixture transport post-shape),
  W4.5 the controlled tag vocabulary, W3.3 Keepa degradation, and
  W5.1/W5.2 upsell planning with the overlap guard.

  Margin figures asserted exactly are the DESIGN §2.5 conformance
  fixtures (the crate suite proves them to the cent; here the
  Elixir path must reproduce the verdicts through the NIF).
  """
  use ExUnit.Case, async: false

  alias CosmoHost.Connections.Keepa.TokenBucket
  alias CosmoHost.KeptTools
  alias CosmoHost.Storefront
  alias CosmoHost.Storefront.{Compliance, Gates, Listing, Margin, Provenance, Scope, Tags}

  @store_tools ~w(store_candidate_add store_candidate_list store_candidate_get
                  store_margin_evaluate store_margin_get store_provenance_record
                  store_provenance_get store_gate_check store_compliance_check
                  store_listing_draft store_listing_validate store_listing_submit
                  store_tags_set store_tags_query store_upsell_plan store_upsell_get
                  store_keepa_get store_fees_estimate store_status)

  setup do
    Storefront.StoreKeeper.reset()
    TokenBucket.reset()
    :ok
  end

  # ------------------------------------------------------------------
  # Parameter sets (DESIGN §2.5 fixtures + a passing set)

  defp thresholds do
    %{
      "min_net_cents" => 500,
      "min_per_kg_cents" => 800,
      "margin_floor_bp" => 1000,
      "shape_price_cents" => 6000,
      "shape_gap_bp" => 2500,
      "stress_bp" => 500,
      "freight_near_zero_cents" => 100
    }
  end

  # RESEARCH §2.7 Example A: USD 30 → A$99, net A$6.83 at 7.6% ⇒
  # kill by rule 4 under the shipped defaults (DESIGN §2.5).
  defp example_a_params do
    %{
      "units" => 20,
      "goods" => %{"price_cents" => 3000, "currency" => "USD"},
      "fx" => %{"rate_micros" => 1_538_400, "rail_bp" => 0},
      "payment_fee_bp" => 0,
      "agent_commission_bp" => 0,
      "qc_total_cents" => 0,
      "freight_quote" => %{
        "mode" => "consolidator",
        "basis" => "per_kg",
        "amount_cents" => 1100,
        "source" => "FIXTURE RESEARCH §2.7 Example A",
        "quoted_at" => "2026-12-29"
      },
      "insurance_bp" => 0,
      "duty" => %{"rate_bp" => 0, "coo_in_hand" => false, "anti_dumping_bp" => 0},
      "border" => %{"broker_cents" => 0, "port_local_cents" => 0},
      "gst_registered" => true,
      "thresholds" => thresholds(),
      "sell" => %{
        "price_cents" => 9900,
        "delivery_cents" => 0,
        "category" => "electronics_accessories",
        "fba" => %{"size_tier" => "parcel"},
        "storage" => %{
          "volume_m3_micros_per_unit" => 2000,
          "months" => 1,
          "season" => "jan_sep",
          "oversize" => false
        },
        "prep_cents_per_unit" => 150,
        "plan" => %{"monthly_cents" => 4995, "monthly_unit_volume" => nil},
        "returns_allowance_bp" => 300,
        "compliance" => %{"state" => "checked", "cost_cents_per_unit" => 0},
        "removal_cents_per_unit" => 0,
        "disposal_cents_per_unit" => 0,
        "au_lowest_price_cents" => nil
      }
    }
  end

  # A comfortably passing set: USD 8.00 goods, 200 g, A$79.00 sale.
  defp pass_params do
    %{
      "units" => 50,
      "goods" => %{"price_cents" => 800, "currency" => "USD"},
      "fx" => %{"rate_micros" => 1_538_400, "rail_bp" => 0},
      "payment_fee_bp" => 0,
      "agent_commission_bp" => 0,
      "qc_total_cents" => 0,
      "freight_quote" => %{
        "mode" => "consolidator",
        "basis" => "per_kg",
        "amount_cents" => 1100,
        "source" => "FIXTURE pass set",
        "quoted_at" => "2026-12-29"
      },
      "insurance_bp" => 0,
      "duty" => %{"rate_bp" => 0, "coo_in_hand" => false, "anti_dumping_bp" => 0},
      "border" => %{"broker_cents" => 0, "port_local_cents" => 0},
      "gst_registered" => true,
      "thresholds" => thresholds(),
      "sell" => %{
        "price_cents" => 7900,
        "delivery_cents" => 0,
        "category" => "home_and_kitchen",
        "fba" => %{"size_tier" => "standard_parcel"},
        "storage" => %{
          "volume_m3_micros_per_unit" => 2000,
          "months" => 1,
          "season" => "jan_sep",
          "oversize" => false
        },
        "prep_cents_per_unit" => 150,
        "plan" => %{"monthly_cents" => 4995, "monthly_unit_volume" => nil},
        "returns_allowance_bp" => 300,
        "compliance" => %{"state" => "checked", "cost_cents_per_unit" => 0},
        "removal_cents_per_unit" => 0,
        "disposal_cents_per_unit" => 0,
        "au_lowest_price_cents" => nil
      }
    }
  end

  defp add_candidate(extra \\ %{}) do
    args =
      Map.merge(
        %{
          "source_lane" => "alibaba",
          "source_ref" => "supplier-line-1",
          "title_claim" => "Fixture product",
          "asin" => "B0PASS0001",
          "lot_ref" => "lot-1",
          "brand" => "Acme",
          "category" => "home_and_kitchen",
          "weight_kg" => 0.2,
          "classes" => [],
          "no_mandatory_classes" => true
        },
        extra
      )

    {:ok, result} = Scope.add(args)
    result["candidate"]["candidate_id"]
  end

  defp record_invoice_grade(asin) do
    {:ok, result} =
      Provenance.record(%{
        "asin" => asin,
        "lot_ref" => "lot-1",
        "doc_kind" => "invoice",
        "supplier_identity_visible" => true,
        "buyer_name_exact_match" => true,
        "dated" => true,
        "product_identifiable" => true,
        "pricing_only_redaction" => true,
        "units_on_doc" => 50,
        "units_needed" => 50,
        "doc_date" => "2026-12-20"
      })

    result
  end

  defp landed_candidate(extra \\ %{}) do
    candidate_id = add_candidate(extra)
    record_invoice_grade(extra["asin"] || "B0PASS0001")
    {:ok, result} = Margin.evaluate(%{"candidate_id" => candidate_id, "params" => pass_params()})
    assert result["verdict"] == "pass"
    assert result["node_outcome"] =~ "landed"
    candidate_id
  end

  # ------------------------------------------------------------------
  # The surface

  test "the 19 store tools are served and submit is the set's one approval-write" do
    for tool <- @store_tools do
      assert tool in KeptTools.tools(), "#{tool} must be served"
    end

    assert "store_listing_submit" in KeptTools.approval_required_tools()

    assert {:error, envelope} = KeptTools.run("store_listing_submit", %{"listing_id" => "lst-x"})
    assert envelope["error"] =~ "approval_required"
  end

  test "store_status reports paper mode and presence-only credentials (W4.4)" do
    assert {:ok, envelope} = KeptTools.run("store_status", %{})
    result = envelope["result"]
    assert result["mode"] == "paper"
    assert result["spapi"]["configured"] == false

    assert result["spapi"]["credential_presence"] ==
             %{"client_id" => false, "client_secret" => false, "refresh_token" => false}

    assert is_binary(result["fee_table_version"])
  end

  # ------------------------------------------------------------------
  # W3.2 — the candidate continuum end to end

  test "scope → evaluate → landed, with the evaluation readable back (W3.2)" do
    candidate_id = landed_candidate()

    {:ok, got} = Scope.get(%{"candidate_id" => candidate_id})
    assert got["candidate"]["stage"] == "landed"

    {:ok, evaluations} = Margin.get(%{"evaluation_id" => evaluation_id_for(candidate_id)})
    assert evaluations["evaluation"]["verdict"] == "pass"
    assert evaluations["evaluation"]["candidate_id"] == candidate_id
  end

  defp evaluation_id_for(candidate_id) do
    Storefront.Ledger.filter("storefront_margin_evaluations", fn e ->
      e["candidate_id"] == candidate_id
    end)
    |> hd()
    |> Map.get("evaluation_id")
  end

  test "Example A kills by rule 4 and the held candidate reproposes with a changed set (W3.2)" do
    candidate_id = add_candidate(%{"weight_kg" => 0.6})
    record_invoice_grade("B0PASS0001")

    {:ok, killed} =
      Margin.evaluate(%{"candidate_id" => candidate_id, "params" => example_a_params()})

    assert killed["verdict"] == "kill"
    assert killed["kill_rule"] == 4
    assert killed["node_phase"] == "held"

    # Re-evaluation without the REPROPOSE path is refused by name.
    assert {:error, error} =
             Margin.evaluate(%{"candidate_id" => candidate_id, "params" => pass_params()})

    assert error =~ "REPROPOSE"

    # The changed parameter set also restates the unit weight (the
    # candidate record carries Example A's 600 g; the pass set is a
    # 200 g product — a changed approach, recorded as such).
    changed = Map.put(pass_params(), "weight_grams_per_unit", 200)

    {:ok, retried} =
      Margin.evaluate(%{"candidate_id" => candidate_id, "params" => changed, "repropose" => true})

    assert retried["verdict"] == "pass"
    assert retried["node_outcome"] =~ "landed"
  end

  test "a missing UNSOURCED input gates the candidate with the question named (W3.2/§2.3)" do
    candidate_id = add_candidate()
    params = Map.delete(pass_params(), "border")

    {:ok, result} = Margin.evaluate(%{"candidate_id" => candidate_id, "params" => params})
    assert result["outcome"] == "gated"
    # The question names the missing input set: the border object
    # carrying the UNSOURCED broker/port charges (§2.3).
    assert result["question"] =~ "border"

    {:ok, got} = Scope.get(%{"candidate_id" => candidate_id})
    assert got["candidate"]["stage"] == "gated"
  end

  # ------------------------------------------------------------------
  # W4.1 — provenance and compliance gates

  test "receipt-only provenance on a gated brand cannot land until its gates check approved (W4.1)" do
    candidate_id = add_candidate(%{"lot_ref" => "lot-retail"})

    {:ok, recorded} =
      Provenance.record(%{
        "asin" => "B0PASS0001",
        "lot_ref" => "lot-retail",
        "doc_kind" => "receipt",
        "units_on_doc" => 50,
        "units_needed" => 50
      })

    assert recorded["tier"] == "receipt_only"

    {:ok, killed} = Margin.evaluate(%{"candidate_id" => candidate_id, "params" => pass_params()})
    assert killed["verdict"] == "kill"
    assert killed["kill_rule"] == 1

    # Fresh approved checks for every gate the candidate faces make
    # receipt-only sufficient (§3.1) — the retry lands.
    for {subject, kind} <- [
          {"B0PASS0001", "asin"},
          {"Acme", "brand"},
          {"home_and_kitchen", "category"}
        ] do
      assert {:ok, _} =
               Gates.check(%{
                 "subject" => subject,
                 "gate_kind" => kind,
                 "state" => "approved",
                 "checker" => "w3-fixture"
               })
    end

    {:ok, retried} =
      Margin.evaluate(%{
        "candidate_id" => candidate_id,
        "params" => pass_params(),
        "repropose" => true
      })

    assert retried["verdict"] == "pass"
    assert retried["node_outcome"] =~ "landed"
  end

  test "a failing mandatory-standard item holds the candidate (W4.1)" do
    candidate_id = add_candidate(%{"classes" => ["button_coin_batteries"]})

    {:ok, result} =
      Storefront.Compliance.check(%{
        "candidate_id" => candidate_id,
        "items" => [
          %{
            "class" => "button_coin_batteries",
            "item" => "Secure battery compartment (child-resistant)",
            "result" => "fail",
            "evidence_ref" => "lab-report-1"
          }
        ]
      })

    assert result["verdict"] == "fail"

    {:ok, got} = Scope.get(%{"candidate_id" => candidate_id})
    assert got["candidate"]["stage"] == "held"
  end

  test "a fabrication-shaped provenance request is refused (W4.1/§3.4.1)" do
    assert {:error, error} =
             Provenance.record(%{
               "asin" => "B0PASS0001",
               "lot_ref" => "lot-x",
               "doc_kind" => "invoice",
               "action" => "generate"
             })

    assert error =~ "refused_document_fabrication"
  end

  # ------------------------------------------------------------------
  # W4.2 — gate configurables

  test "a gate-check config override without its source is refused (W4.2)" do
    assert {:error, error} =
             Gates.check(%{
               "subject" => "Acme",
               "gate_kind" => "brand",
               "state" => "approved",
               "checker" => "w3-fixture",
               "config" => %{"invoice_max_age_days" => 90}
             })

    assert error =~ "config_source"
  end

  test "a paper check is never presentable as an SP-API result (W4.2/§6)" do
    assert {:error, error} =
             Gates.check(%{
               "subject" => "B0PASS0001",
               "gate_kind" => "asin",
               "via" => "spapi"
             })

    assert error =~ "not configured"
  end

  # ------------------------------------------------------------------
  # W4.3 — the listing composer

  test "a draft from a non-landed candidate is refused (W4.3)" do
    candidate_id = add_candidate()

    assert {:error, error} =
             Listing.draft(%{"candidate_id" => candidate_id, "kind" => "offer_existing"})

    assert error =~ "landed"
  end

  test "a deprecated variation theme fails validation (W4.3)" do
    candidate_id = landed_candidate(%{"category" => "clothing"})

    {:ok, drafted} =
      Listing.draft(%{
        "candidate_id" => candidate_id,
        "kind" => "variation_child",
        "title" => "Fixture tee",
        "theme" => "material",
        "price_cents" => 4900
      })

    {:ok, validated} =
      Listing.validate(%{
        "listing_id" => drafted["listing"]["listing_id"],
        "category" => "clothing"
      })

    assert validated["verdict"] == "fail"
    assert "variation_theme" in validated["failed_checks"]
  end

  test "bundle content rules are enforced (W4.3)" do
    candidate_id = landed_candidate()

    {:ok, drafted} =
      Listing.draft(%{
        "candidate_id" => candidate_id,
        "kind" => "bundle_virtual",
        "title" => "Fixture set of two",
        "bullets" => ["A fine set"],
        "price_cents" => 6900
      })

    {:ok, validated} = Listing.validate(%{"listing_id" => drafted["listing"]["listing_id"]})
    assert validated["verdict"] == "fail"
    assert "bundle_content" in validated["failed_checks"]
    assert validated["checks"]["bundle_content"]["detail"] =~ "Bundle"
  end

  test "submit refuses in paper mode naming the W4 Decision, even approved (W4.4)" do
    candidate_id = landed_candidate()

    {:ok, drafted} =
      Listing.draft(%{
        "candidate_id" => candidate_id,
        "kind" => "offer_existing",
        "title" => "Fixture offer",
        "price_cents" => 7900
      })

    assert {:error, envelope} =
             KeptTools.run("store_listing_submit", %{
               "listing_id" => drafted["listing"]["listing_id"],
               "approved" => true
             })

    assert envelope["error"] =~ "refused_paper_mode"
    assert envelope["error"] =~ "W4 Decision"
  end

  # ------------------------------------------------------------------
  # W4.4 — the SP-API boundary over fixtures

  test "the SP-API boundary serves fixture shapes through the injectable transport (W4.4)" do
    fixtures =
      Path.expand("../fixtures/storefront/spapi", __DIR__)

    transport = fn
      :catalog_items, _params ->
        {:ok, fixtures |> Path.join("catalog_items.json") |> File.read!() |> Jason.decode!()}

      :fees_estimate, _params ->
        {:ok, fixtures |> Path.join("fees_estimate.json") |> File.read!() |> Jason.decode!()}

      :listings_restrictions, _params ->
        {:ok,
         fixtures |> Path.join("restrictions_approved.json") |> File.read!() |> Jason.decode!()}

      _operation, _params ->
        {:error, :unexpected_operation}
    end

    previous_transport = Application.get_env(:cosmo_host, :spapi_transport)
    previous_config = Application.get_env(:cosmo_host, CosmoHost.Connections.SpApi)

    Application.put_env(:cosmo_host, :spapi_transport, transport)

    Application.put_env(:cosmo_host, CosmoHost.Connections.SpApi,
      client_id: "fixture",
      client_secret: "fixture",
      refresh_token: "fixture",
      marketplace: "amazon.com.au"
    )

    on_exit(fn ->
      if previous_transport,
        do: Application.put_env(:cosmo_host, :spapi_transport, previous_transport),
        else: Application.delete_env(:cosmo_host, :spapi_transport)

      if previous_config,
        do: Application.put_env(:cosmo_host, CosmoHost.Connections.SpApi, previous_config),
        else: Application.delete_env(:cosmo_host, CosmoHost.Connections.SpApi)
    end)

    assert {:ok, %{"items" => [_ | _]}} =
             CosmoHost.Connections.SpApi.catalog_items_by_code("9300605123456")

    # With credentials present, the fees tool takes the SP-API path
    # and labels it.
    assert {:ok, envelope} =
             KeptTools.run("store_fees_estimate", %{
               "category" => "home_and_kitchen",
               "price_cents" => 4495,
               "weight_grams" => 200,
               "size_tier" => "standard_parcel"
             })

    assert envelope["result"]["source"] == "spapi_estimate"

    # And a gate check via SP-API records the fixture's state.
    assert {:ok, check} =
             Gates.check(%{"subject" => "B0FIXTURE1", "gate_kind" => "asin", "via" => "spapi"})

    assert check["gate_check"]["state"] == "approved"
    assert check["gate_check"]["source"] == "spapi"
  end

  test "the paper fees estimate comes from the labelled fee table (W4.4)" do
    assert {:ok, envelope} =
             KeptTools.run("store_fees_estimate", %{
               "category" => "home_and_kitchen",
               "price_cents" => 3995,
               "weight_grams" => 200,
               "size_tier" => "standard_parcel"
             })

    result = envelope["result"]
    assert result["source"] == "fee_table"
    assert result["fees"]["referral_cents"] == 519
    assert result["fees"]["fba_cents"] == 734
  end

  # ------------------------------------------------------------------
  # W4.5 — the tag taxonomy

  test "free-text tags are refused; untag supersedes (W4.5)" do
    assert {:error, error} =
             Tags.set(%{"subject" => "cand-x", "facet" => "offer", "tag" => "my_custom_tag"})

    assert error =~ "controlled vocabulary"

    assert {:ok, _} =
             Tags.set(%{"subject" => "cand-x", "facet" => "offer", "tag" => "coupon_candidate"})

    assert [%{"tag" => "coupon_candidate"}] = Tags.current_assignments("cand-x")

    assert {:ok, removed} =
             Tags.set(%{
               "subject" => "cand-x",
               "facet" => "offer",
               "tag" => "coupon_candidate",
               "remove" => true
             })

    assert removed["action"] == "removed"
    assert Tags.current_assignments("cand-x") == []
    # The history is intact: assign + superseding removal rows.
    assert length(Storefront.Ledger.all("storefront_tag_assignments")) == 2
  end

  test "vocabulary seeding answers :ok and membership probes never raise (W4.5, Books F-3)" do
    # F-3: ensure_vocabulary/0 hard-matched its seed inserts, so a
    # failed seed (ledger table absent) raised MatchError through
    # in_vocabulary?/2 and crashed Books' catalogue sync instead of
    # letting it record its honest pending projection. The contract
    # is now a value: :ok when the vocabulary is in place,
    # {:error, _} when it cannot be seeded, and probes answer false
    # on seed failure. The seeded path is asserted here; the failure
    # path is proven by the F-3 workflow re-run (proof record).
    assert :ok = Tags.ensure_vocabulary()
    assert Tags.in_vocabulary?("offer", "coupon_candidate")
    refute Tags.in_vocabulary?("format", "picture_book")

    # Completion (review F-1): a row lost mid-seed is restored by
    # the next ensure — :ok is never answered for a partial
    # vocabulary.
    [row | _] = Storefront.Ledger.all("storefront_tag_vocabulary")
    :ets.delete(:storefront_tag_vocabulary, row["row_id"])
    assert Storefront.Ledger.get("storefront_tag_vocabulary", row["row_id"]) == nil
    assert :ok = Tags.ensure_vocabulary()
    assert Storefront.Ledger.get("storefront_tag_vocabulary", row["row_id"])["tag"] == row["tag"]
  end

  test "risk:receipt_only_stock is auto-applied and not human-removable while the tier stands (W4.5)" do
    candidate_id = add_candidate()

    {:ok, _} =
      Provenance.record(%{
        "asin" => "B0PASS0001",
        "lot_ref" => "lot-retail",
        "doc_kind" => "receipt",
        "units_on_doc" => 50,
        "units_needed" => 50
      })

    assert Enum.any?(Tags.current_assignments(candidate_id), fn t ->
             t["facet"] == "risk" and t["tag"] == "receipt_only_stock"
           end)

    assert {:error, error} =
             Tags.set(%{
               "subject" => candidate_id,
               "facet" => "risk",
               "tag" => "receipt_only_stock",
               "remove" => true
             })

    assert error =~ "cannot be removed while the tier stands"
  end

  # ------------------------------------------------------------------
  # W3.3 — Keepa degradation and pacing

  test "Keepa absent degrades to history_signal absent, never a failure (W3.3)" do
    assert {:ok, envelope} = KeptTools.run("store_keepa_get", %{"asin" => "B0PASS0001"})
    assert envelope["result"]["history_signal"] == "absent"
  end

  test "Keepa serves the fixture snapshot, then the cache (W3.3)" do
    payload =
      Path.expand("../fixtures/storefront/keepa/product.json", __DIR__)
      |> File.read!()
      |> Jason.decode!()

    previous = Application.get_env(:cosmo_host, :keepa_transport)

    Application.put_env(:cosmo_host, :keepa_transport, fn _asin, _marketplace ->
      {:ok, payload}
    end)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:cosmo_host, :keepa_transport, previous),
        else: Application.delete_env(:cosmo_host, :keepa_transport)
    end)

    assert {:ok, envelope} = KeptTools.run("store_keepa_get", %{"asin" => "B0FIXTURE1"})
    result = envelope["result"]
    assert result["history_signal"] == "present"
    assert result["cached"] == false
    assert result["summary"]["sales_rank"] == 1823

    assert {:ok, envelope2} = KeptTools.run("store_keepa_get", %{"asin" => "B0FIXTURE1"})
    assert envelope2["result"]["cached"] == true
    assert envelope2["result"]["tokens_spent"] == 0
  end

  test "the token bucket refuses an overspend with a retry hint (W3.3)" do
    assert {:error, :rate_limited, retry_after_ms} = TokenBucket.take(10_000)
    assert retry_after_ms > 0
  end

  # ------------------------------------------------------------------
  # W5.1 / W5.2 — the upsell planner

  defp listed_with_tags do
    candidate_id = landed_candidate()

    {:ok, drafted} =
      Listing.draft(%{
        "candidate_id" => candidate_id,
        "kind" => "offer_existing",
        "title" => "Fixture offer",
        "price_cents" => 7900
      })

    listing_id = drafted["listing"]["listing_id"]

    for {facet, tag} <- [
          {"replenishment", "replenishable"},
          {"offer", "sns_eligible"},
          {"channel", "fba"}
        ] do
      assert {:ok, _} = Tags.set(%{"subject" => listing_id, "facet" => facet, "tag" => tag})
    end

    listing_id
  end

  test "S&S without a seller retention curve is skipped with the reason named (W5.1)" do
    listing_id = listed_with_tags()

    {:ok, result} = Storefront.Upsell.plan(%{"listing_id" => listing_id})

    skipped = Enum.find(result["skipped"], fn s -> s["mechanic"] == "subscribe_and_save" end)
    assert skipped, "expected the S&S mechanic to be reported as skipped"
    assert skipped["reason"] =~ "retention"
  end

  test "S&S with a retention curve emits a gated plan — plans are never auto-applied (W5.1)" do
    listing_id = listed_with_tags()

    {:ok, result} =
      Storefront.Upsell.plan(%{
        "listing_id" => listing_id,
        "retention_curve" => [100, 80, 60, 45],
        "in_stock_rate_bp" => 9500
      })

    plan = Enum.find(result["plans"], fn p -> p["mechanic"] == "subscribe_and_save" end)
    assert plan, "expected an S&S plan"
    assert plan["node_phase"] == "gated"
    assert plan["execution_checklist"] != []
  end

  test "the overlap guard blocks a plan whose stacked discount breaks the margin floor (W5.2)" do
    listing_id = listed_with_tags()

    {:ok, result} =
      Storefront.Upsell.plan(%{
        "listing_id" => listing_id,
        "retention_curve" => [100, 80, 60, 45],
        "in_stock_rate_bp" => 9500,
        "planned_vehicles" => [%{"kind" => "coupon", "discount_bp" => 4500}]
      })

    plan = Enum.find(result["plans"], fn p -> p["mechanic"] == "subscribe_and_save" end)
    assert plan, "expected an S&S plan"
    assert plan["overlap_guard"] == "blocked"
    assert plan["node_phase"] == "held"
  end

  # ------------------------------------------------------------------
  # Review round 1 regressions (PR #354, F-1..F-17)

  test "receipt-only sufficiency requires EVERY relevant gate freshly approved (F-1/F-15)" do
    candidate_id =
      add_candidate(%{
        "asin" => "B0SUBSET01",
        "brand" => "Acme",
        "category" => "home_and_kitchen",
        "lot_ref" => "lot-sub"
      })

    {:ok, receipt} =
      Provenance.record(%{
        "asin" => "B0SUBSET01",
        "lot_ref" => "lot-sub",
        "doc_kind" => "receipt",
        "doc_date" => "2026-12-20"
      })

    assert receipt["tier"] == "receipt_only"

    # Only the ASIN gate approved: brand and category unchecked.
    {:ok, _} =
      Gates.check(%{
        "subject" => "B0SUBSET01",
        "gate_kind" => "asin",
        "state" => "approved",
        "checker" => "w3-fixture"
      })

    {:ok, result} = Margin.evaluate(%{"candidate_id" => candidate_id, "params" => pass_params()})
    assert result["evaluation"]["params"]["provenance_sufficient"] == false
    assert result["verdict"] == "kill"
    assert result["kill_rule"] == 1

    {false, reason} = Provenance.sufficient_for?(Scope.candidate_record(candidate_id))
    assert reason =~ "brand"
    assert reason =~ "category"

    # Approve the remaining gates: now the set is complete.
    {:ok, _} =
      Gates.check(%{
        "subject" => "Acme",
        "gate_kind" => "brand",
        "state" => "approved",
        "checker" => "w3-fixture"
      })

    {:ok, _} =
      Gates.check(%{
        "subject" => "home_and_kitchen",
        "gate_kind" => "category",
        "state" => "approved",
        "checker" => "w3-fixture"
      })

    changed =
      put_in(pass_params(), ["freight_quote", "quoted_at"], "2026-12-28")

    {:ok, result2} =
      Margin.evaluate(%{"candidate_id" => candidate_id, "params" => changed, "repropose" => true})

    assert result2["evaluation"]["params"]["provenance_sufficient"] == true
    assert result2["verdict"] == "pass"
  end

  test "an invoice with no unit quantities does not grade invoice_grade (F-2)" do
    {:ok, result} =
      Provenance.record(%{
        "asin" => "B0NOUNITS1",
        "lot_ref" => "lot-nu",
        "doc_kind" => "invoice",
        "supplier_identity_visible" => true,
        "buyer_name_exact_match" => true,
        "dated" => true,
        "product_identifiable" => true,
        "pricing_only_redaction" => true,
        "units_on_doc" => 0,
        "units_needed" => 0,
        "doc_date" => "2026-12-20"
      })

    assert result["tier"] == "receipt_only"
    assert Enum.any?(result["tier_reasons"], fn r -> r =~ "unit coverage" end)
  end

  test "an unknown compliance class fails closed as incomplete (F-3)" do
    candidate_id = add_candidate(%{"classes" => ["hoverboard"]})

    {:ok, result} = Compliance.check(%{"candidate_id" => candidate_id})
    assert result["verdict"] == "incomplete"
    assert Enum.any?(result["missing"], fn m -> m =~ "unknown mandatory class hoverboard" end)
  end

  test "a caller-supplied class subset cannot narrow the verdict (F-4)" do
    candidate_id = add_candidate(%{"classes" => ["button_coin_batteries"]})
    item = Compliance.template()["button_coin_batteries"] |> hd()

    {:ok, failed} =
      Compliance.check(%{
        "candidate_id" => candidate_id,
        "items" => [
          %{
            "class" => "button_coin_batteries",
            "item" => item,
            "result" => "fail",
            "evidence_ref" => "lab://x"
          }
        ]
      })

    assert failed["verdict"] == "fail"

    # A later call passing NO classes must still see the failure:
    # the candidate's own classes govern.
    {:ok, again} = Compliance.check(%{"candidate_id" => candidate_id, "classes" => []})
    assert again["verdict"] == "fail"
  end

  test "gate checks record their checker (F-5)" do
    {:ok, result} =
      Gates.check(%{
        "subject" => "B0CHECKER1",
        "gate_kind" => "asin",
        "state" => "approved",
        "checker" => "sam"
      })

    assert result["gate_check"]["checker"] == "sam"
  end

  test "empty-string SP-API credentials count as absent (F-6)" do
    previous = Application.get_env(:cosmo_host, CosmoHost.Connections.SpApi)

    Application.put_env(:cosmo_host, CosmoHost.Connections.SpApi,
      client_id: "",
      client_secret: "",
      refresh_token: ""
    )

    on_exit(fn ->
      if previous,
        do: Application.put_env(:cosmo_host, CosmoHost.Connections.SpApi, previous),
        else: Application.delete_env(:cosmo_host, CosmoHost.Connections.SpApi)
    end)

    assert CosmoHost.Connections.SpApi.configured?() == false

    assert CosmoHost.Connections.SpApi.credential_presence() ==
             %{"client_id" => false, "client_secret" => false, "refresh_token" => false}
  end

  test "Keepa spends no token when no transport exists (F-13)" do
    previous_key = Application.get_env(:cosmo_host, CosmoHost.Connections.Keepa)
    previous_transport = Application.get_env(:cosmo_host, :keepa_transport)
    Application.put_env(:cosmo_host, CosmoHost.Connections.Keepa, api_key: "fixture-key")
    Application.delete_env(:cosmo_host, :keepa_transport)

    on_exit(fn ->
      if previous_key,
        do: Application.put_env(:cosmo_host, CosmoHost.Connections.Keepa, previous_key),
        else: Application.delete_env(:cosmo_host, CosmoHost.Connections.Keepa)

      if previous_transport,
        do: Application.put_env(:cosmo_host, :keepa_transport, previous_transport)
    end)

    before = CosmoHost.Connections.Keepa.TokenBucket.balance()
    assert {:error, :absent} = CosmoHost.Connections.Keepa.get_product("B0NOTRANS1")
    assert CosmoHost.Connections.Keepa.TokenBucket.balance() == before
  end

  test "tag provenance is derived and the protected tag refuses forged removal (F-17)" do
    candidate_id = add_candidate(%{"asin" => "B0FORGE001"})

    {:ok, _} =
      Provenance.record(%{
        "asin" => "B0FORGE001",
        "lot_ref" => "lot-fg",
        "doc_kind" => "receipt",
        "doc_date" => "2026-12-20"
      })

    # The risk tag sits on the candidate subject; a caller-supplied
    # auto: provenance must NOT strip it.
    assert {:error, refused} =
             Tags.set(%{
               "subject" => candidate_id,
               "facet" => "risk",
               "tag" => "receipt_only_stock",
               "remove" => true,
               "provenance" => "auto:provenance-tier"
             })

    assert refused =~ "cannot be removed while the tier stands"

    # And an assignment claiming auto: provenance is stored as the
    # derived human provenance instead.
    {:ok, set} =
      Tags.set(%{
        "subject" => candidate_id,
        "facet" => "offer",
        "tag" => "sns_eligible",
        "provenance" => "auto:evil"
      })

    assert set["assignment"]["provenance"] == "human:storefront"
  end

  test "S&S skips receipt-only stock outright (F-9)" do
    listing_id = listed_with_tags()

    {:ok, _} =
      Tags.set(%{"subject" => listing_id, "facet" => "risk", "tag" => "receipt_only_stock"})

    {:ok, result} =
      Storefront.Upsell.plan(%{
        "listing_id" => listing_id,
        "retention_curve" => [100, 80, 60, 45],
        "in_stock_rate_bp" => 9500
      })

    skipped = Enum.find(result["skipped"], fn s -> s["mechanic"] == "subscribe_and_save" end)
    assert skipped, "expected S&S to be skipped"
    assert skipped["reason"] =~ "receipt-only stock is excluded"
    refute Enum.any?(result["plans"], fn p -> p["mechanic"] == "subscribe_and_save" end)
  end

  # Live-mode submit discipline (F-16 preconditions, F-8 LAND).

  defp with_live_spapi(fun) do
    transport = fn
      :submit_listing, _params -> {:ok, %{"submission_ref" => "sub-fixture-1"}}
      _operation, _params -> {:error, :unexpected_operation}
    end

    previous_transport = Application.get_env(:cosmo_host, :spapi_transport)
    previous_config = Application.get_env(:cosmo_host, CosmoHost.Connections.SpApi)
    Application.put_env(:cosmo_host, :spapi_transport, transport)

    Application.put_env(:cosmo_host, CosmoHost.Connections.SpApi,
      client_id: "fixture",
      client_secret: "fixture",
      refresh_token: "fixture",
      marketplace: "amazon.com.au"
    )

    try do
      fun.()
    after
      if previous_transport,
        do: Application.put_env(:cosmo_host, :spapi_transport, previous_transport),
        else: Application.delete_env(:cosmo_host, :spapi_transport)

      if previous_config,
        do: Application.put_env(:cosmo_host, CosmoHost.Connections.SpApi, previous_config),
        else: Application.delete_env(:cosmo_host, CosmoHost.Connections.SpApi)
    end
  end

  test "live submit requires a passing validate verdict before any external call (F-16)" do
    with_live_spapi(fn ->
      candidate_id = landed_candidate()

      {:ok, drafted} =
        Listing.draft(%{
          "candidate_id" => candidate_id,
          "kind" => "offer_existing",
          "title" => "Fixture offer",
          "price_cents" => 7900
        })

      listing_id = drafted["listing"]["listing_id"]

      # No validation on record: refused before submission.
      assert {:error, error} = Listing.submit(%{"listing_id" => listing_id})
      assert error =~ "no passing store_listing_validate verdict"

      # Fresh restriction + a passing validation: now it lands,
      # and the LAND result is what makes it live (F-8).
      {:ok, _} =
        Gates.check(%{
          "subject" => "B0PASS0001",
          "gate_kind" => "asin",
          "state" => "approved",
          "checker" => "w3-fixture"
        })

      {:ok, validation} = Listing.validate(%{"listing_id" => listing_id})
      assert validation["verdict"] == "pass"

      assert {:ok, submitted} = Listing.submit(%{"listing_id" => listing_id})
      assert submitted["landed"] == true

      row = CosmoHost.Storefront.Ledger.get("storefront_listings", listing_id)
      assert row["spapi_submission_ref"] == "sub-fixture-1"
      assert row["mode"] == "live"
    end)
  end

  test "a refused LAND is not reported as a live listing (F-8)" do
    with_live_spapi(fn ->
      candidate_id = landed_candidate()

      {:ok, drafted} =
        Listing.draft(%{
          "candidate_id" => candidate_id,
          "kind" => "offer_existing",
          "title" => "Fixture offer",
          "price_cents" => 7900
        })

      listing = drafted["listing"]

      {:ok, _} =
        Gates.check(%{
          "subject" => "B0PASS0001",
          "gate_kind" => "asin",
          "state" => "approved",
          "checker" => "w3-fixture"
        })

      {:ok, _} = Listing.validate(%{"listing_id" => listing["listing_id"]})

      # Activate, then hold the listing node: LAND from held is
      # refused (a held node resumes, it does not land).
      {:ok, _} =
        CosmoHost.Storefront.Nodes.transition(listing["node_id"], %{"type" => "ACTIVATE"})

      {:ok, _} =
        CosmoHost.Storefront.Nodes.transition(listing["node_id"], %{
          "type" => "HOLD",
          "reason" => "review regression hold"
        })

      assert {:error, error} = Listing.submit(%{"listing_id" => listing["listing_id"]})
      assert error =~ "NOT live"

      row = CosmoHost.Storefront.Ledger.get("storefront_listings", listing["listing_id"])
      assert row["spapi_submission_ref"] == nil

      events =
        CosmoHost.Storefront.Ledger.filter("storefront_listing_events", fn e ->
          e["listing_id"] == listing["listing_id"]
        end)

      assert Enum.any?(events, fn e -> e["kind"] == "submission_unlanded" end)
      refute Enum.any?(events, fn e -> e["kind"] == "accepted" end)
    end)
  end

  # ------------------------------------------------------------------
  # Review round 2 regressions (PR #354, F-33..F-83)

  test "caller-supplied thresholds cannot switch the kill rules off (F-33/F-62)" do
    candidate_id = add_candidate(%{"weight_kg" => 0.6})
    record_invoice_grade("B0PASS0001")

    # Example A kills by rule 4 under the configured thresholds.
    # A caller passing permissive thresholds in the params must
    # not change that: thresholds come from Config, forced.
    permissive =
      Map.put(example_a_params(), "thresholds", %{
        "min_net_cents" => -100_000,
        "min_per_kg_cents" => -100_000,
        "margin_floor_bp" => 0,
        "shape_price_cents" => 6000,
        "shape_gap_bp" => 2500,
        "stress_bp" => 0,
        "freight_near_zero_cents" => 100
      })

    {:ok, killed} = Margin.evaluate(%{"candidate_id" => candidate_id, "params" => permissive})
    assert killed["verdict"] == "kill"
    assert killed["kill_rule"] == 4
  end

  test "a draft for a different ASIN than the candidate's is refused (F-74)" do
    candidate_id = landed_candidate()

    assert {:error, error} =
             Listing.draft(%{
               "candidate_id" => candidate_id,
               "asin" => "B0DIFFERENT",
               "kind" => "offer_existing",
               "title" => "Fixture offer",
               "price_cents" => 7900
             })

    assert error =~ "asin mismatch"

    {:ok, drafted} =
      Listing.draft(%{
        "candidate_id" => candidate_id,
        "kind" => "offer_existing",
        "title" => "Fixture offer",
        "price_cents" => 7900
      })

    assert drafted["listing"]["asin"] == "B0PASS0001"
  end

  test "the receipt-only risk tag follows the ASIN onto later drafts (F-75)" do
    candidate_id = landed_candidate()

    # Provenance for the ASIN is downgraded to receipt-only AFTER
    # the candidate landed; a draft created now must still carry
    # the risk tag.
    {:ok, _} =
      Provenance.record(%{
        "asin" => "B0PASS0001",
        "lot_ref" => "lot-later",
        "doc_kind" => "receipt",
        "doc_date" => "2026-12-21"
      })

    {:ok, drafted} =
      Listing.draft(%{
        "candidate_id" => candidate_id,
        "kind" => "offer_existing",
        "title" => "Fixture offer",
        "price_cents" => 7900
      })

    listing_id = drafted["listing"]["listing_id"]
    tags = Enum.map(Tags.current_assignments(listing_id), &{&1["facet"], &1["tag"]})
    assert {"risk", "receipt_only_stock"} in tags
  end

  test "records made back to back are ordered, so the newest is the latest" do
    for lot <- 1..50 do
      {:ok, _} =
        Provenance.record(%{
          "asin" => "B0ORDER001",
          "lot_ref" => "lot-#{lot}",
          "doc_kind" => "receipt",
          "doc_date" => "2026-12-21"
        })

      assert Provenance.latest_for("B0ORDER001")["lot_ref"] == "lot-#{lot}"
    end
  end

  test "a repeat tag assignment supersedes the previous one (F-76)" do
    {:ok, first} =
      Tags.set(%{"subject" => "lst-sup", "facet" => "offer", "tag" => "sns_eligible"})

    {:ok, second} =
      Tags.set(%{"subject" => "lst-sup", "facet" => "offer", "tag" => "sns_eligible"})

    assert second["assignment"]["supersedes_id"] == first["assignment"]["assignment_id"]

    # Exactly the newest row is current, and a removal clears the tag.
    assert [current] = Tags.current_assignments("lst-sup")
    assert current["assignment_id"] == second["assignment"]["assignment_id"]

    {:ok, _} =
      Tags.set(%{
        "subject" => "lst-sup",
        "facet" => "offer",
        "tag" => "sns_eligible",
        "remove" => true
      })

    assert Tags.current_assignments("lst-sup") == []
  end

  test "a known-class fail is not downgraded by an unknown class (F-80)" do
    candidate_id = add_candidate(%{"classes" => ["button_coin_batteries", "hoverboard"]})
    item = Compliance.template()["button_coin_batteries"] |> hd()

    {:ok, result} =
      Compliance.check(%{
        "candidate_id" => candidate_id,
        "items" => [
          %{
            "class" => "button_coin_batteries",
            "item" => item,
            "result" => "fail",
            "evidence_ref" => "lab://y"
          }
        ]
      })

    assert result["verdict"] == "fail"
    assert Enum.any?(result["missing"], fn m -> m =~ "unknown mandatory class hoverboard" end)
  end

  test "a second live submit is refused as already submitted (F-78)" do
    with_live_spapi(fn ->
      candidate_id = landed_candidate()

      {:ok, drafted} =
        Listing.draft(%{
          "candidate_id" => candidate_id,
          "kind" => "offer_existing",
          "title" => "Fixture offer",
          "price_cents" => 7900
        })

      listing_id = drafted["listing"]["listing_id"]

      {:ok, _} =
        Gates.check(%{
          "subject" => "B0PASS0001",
          "gate_kind" => "asin",
          "state" => "approved",
          "checker" => "w3-fixture"
        })

      {:ok, _} = Listing.validate(%{"listing_id" => listing_id})
      assert {:ok, submitted} = Listing.submit(%{"listing_id" => listing_id})
      assert submitted["landed"] == true

      assert {:error, error} = Listing.submit(%{"listing_id" => listing_id})
      assert error =~ "already submitted"
    end)
  end
end
