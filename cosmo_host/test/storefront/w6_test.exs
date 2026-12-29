defmodule CosmoHost.StorefrontW6Test do
  @moduledoc """
  Storefront W6 — remediation regressions (W6.0) and the paper
  dry run (W6.1, DESIGN §11 W6) exercised as a WORKFLOW through
  the real KeptTools surface against the booted host (owner
  requirement, 2026-12-30): every one of the 19 `store_*` tools
  is invoked in workflow order, with the dry run's required
  outcomes asserted, and per-tool inputs/outputs recorded as
  receipts (written to the path in `W6_RECEIPT_PATH` when set,
  else a temp file).

  Fixtures/paper records ONLY — no live SP-API call, no live
  selling. `store_listing_submit`'s live path is FLIP-PROOF (see
  BUILD-RECORD.md proof table); its paper-mode refusal naming the
  W4 Decision is proven here.
  """
  use ExUnit.Case, async: false

  alias CosmoHost.Connections.Keepa.TokenBucket
  alias CosmoHost.KeptTools
  alias CosmoHost.Storefront
  alias CosmoHost.Storefront.{Compliance, Config, Gates, Listing, Margin, Provenance, Scope, Tags}

  setup do
    Storefront.StoreKeeper.reset()
    TokenBucket.reset()
    Process.put(:w6_receipts, [])
    :ok
  end

  # ------------------------------------------------------------------
  # Tool-surface helpers + receipt recording

  defp run!(tool, args) do
    assert {:ok, envelope} = KeptTools.run(tool, args)
    result = envelope["result"]
    record_receipt(tool, args, %{"ok" => true, "result" => trim(result)})
    result
  end

  defp run_err!(tool, args) do
    assert {:error, envelope} = KeptTools.run(tool, args)
    error = envelope["error"]
    record_receipt(tool, args, %{"ok" => false, "error" => error})
    error
  end

  defp record_receipt(tool, args, output) do
    entry = %{"tool" => tool, "input" => trim(args), "output" => output}
    Process.put(:w6_receipts, Process.get(:w6_receipts, []) ++ [entry])
  end

  # Trim decision-irrelevant bulk (full parameter sets, crate
  # detail blobs) from receipts; ids, verdicts and figures stay.
  defp trim(value) when is_map(value) do
    Map.new(value, fn
      {k, _v} when k in ["params", "detail", "payload", "config_used"] -> {k, "<trimmed>"}
      {k, v} -> {k, trim(v)}
    end)
  end

  defp trim(value) when is_list(value), do: Enum.map(value, &trim/1)
  defp trim(value), do: value

  defp flush_receipts! do
    path =
      System.get_env("W6_RECEIPT_PATH") ||
        Path.join(System.tmp_dir!(), "w6_workflow_receipts.json")

    File.write!(
      path,
      Jason.encode!(%{"run" => "w6-paper-dry-run", "receipts" => Process.get(:w6_receipts, [])},
        pretty: true
      )
    )

    path
  end

  # ------------------------------------------------------------------
  # Parameter sets (copied from the W3–W5 suite's DESIGN §2.5 fixtures)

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

  defp add_candidate(extra) do
    args =
      Map.merge(
        %{
          "source_lane" => "alibaba",
          "source_ref" => "w6-line",
          "title_claim" => "W6 fixture product",
          "asin" => "B0W6BASE01",
          "brand" => "Acme",
          "category" => "home_and_kitchen",
          "weight_kg" => 0.2,
          "classes" => [],
          "no_mandatory_classes" => true,
          "lot_ref" => "lot-1"
        },
        extra
      )

    {:ok, result} = Scope.add(args)
    result["candidate"]["candidate_id"]
  end

  defp record_invoice_grade(asin, lot_ref) do
    {:ok, result} =
      Provenance.record(%{
        "asin" => asin,
        "lot_ref" => lot_ref,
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

  defp landed_candidate(extra) do
    candidate_id = add_candidate(extra)
    record_invoice_grade(extra["asin"] || "B0W6BASE01", extra["lot_ref"] || "lot-1")
    {:ok, result} = Margin.evaluate(%{"candidate_id" => candidate_id, "params" => pass_params()})
    assert result["verdict"] == "pass"
    candidate_id
  end

  # ------------------------------------------------------------------
  # W6.0 — remediation regressions

  test "F-65: provenance sufficiency is lot-scoped — one lot's invoice cannot clear another lot" do
    candidate_id =
      add_candidate(%{"asin" => "B0W6LOT001", "lot_ref" => "lot-b", "brand" => "Acme"})

    # invoice_grade exists, but only for lot-a.
    record_invoice_grade("B0W6LOT001", "lot-a")

    assert {false, reason} = Provenance.sufficient_for?(Scope.candidate_record(candidate_id))
    assert reason =~ "lot lot-b"

    {:ok, killed} = Margin.evaluate(%{"candidate_id" => candidate_id, "params" => pass_params()})
    assert killed["verdict"] == "kill"
    assert killed["kill_rule"] == 1

    # The candidate's own lot records invoice_grade: now sufficient.
    record_invoice_grade("B0W6LOT001", "lot-b")
    assert {true, _} = Provenance.sufficient_for?(Scope.candidate_record(candidate_id))
    assert Provenance.latest_for("B0W6LOT001", "lot-b")["tier"] == "invoice_grade"
    assert Provenance.latest_for("B0W6LOT001", "lot-a")["tier"] == "invoice_grade"
  end

  test "F-87: provenance recorded before scoping still tags the candidate at Scope.add" do
    {:ok, _} =
      Provenance.record(%{
        "asin" => "B0W6PRE001",
        "lot_ref" => "lot-pre",
        "doc_kind" => "receipt",
        "doc_date" => "2026-12-20"
      })

    candidate_id = add_candidate(%{"asin" => "B0W6PRE001", "lot_ref" => "lot-pre"})

    assert Enum.any?(Tags.current_assignments(candidate_id), fn t ->
             t["facet"] == "risk" and t["tag"] == "receipt_only_stock"
           end)
  end

  test "F-96: StoreKeeper.reset is available in the test build and clears the tables" do
    add_candidate(%{})
    assert Storefront.Ledger.all("storefront_candidates") != []
    assert Storefront.StoreKeeper.reset() == :ok
    assert Storefront.Ledger.all("storefront_candidates") == []
  end

  test "F-103: Compliance.check refuses malformed items/classes by name, never raises" do
    candidate_id = add_candidate(%{"classes" => ["button_coin_batteries"]})

    assert {:error, error} =
             Compliance.check(%{"candidate_id" => candidate_id, "items" => "not-a-list"})

    assert error =~ "items_malformed"

    assert {:error, error2} =
             Compliance.check(%{
               "candidate_id" => candidate_id,
               "items" => [%{"class" => 42, "item" => "x", "result" => "pass"}]
             })

    assert error2 =~ "items_malformed"

    assert {:error, error3} =
             Compliance.check(%{"candidate_id" => candidate_id, "classes" => "button"})

    assert error3 =~ "classes_malformed"
  end

  test "F-104: Listing.draft requires price and title by name" do
    candidate_id = landed_candidate(%{"asin" => "B0W6PRC001", "lot_ref" => "lot-p"})

    assert {:error, error} =
             Listing.draft(%{
               "candidate_id" => candidate_id,
               "kind" => "offer_existing",
               "title" => "Fixture offer"
             })

    assert error =~ "price_required"

    assert {:error, error2} =
             Listing.draft(%{
               "candidate_id" => candidate_id,
               "kind" => "offer_existing",
               "price_cents" => 7900
             })

    assert error2 =~ "title_required"
  end

  test "F-32: Scope.add refuses classes omitted by default (compliance bypass by omission)" do
    base = %{
      "source_lane" => "alibaba",
      "source_ref" => "w6-f32",
      "title_claim" => "F-32 fixture",
      "asin" => "B0W6F32001",
      "lot_ref" => "lot-f32"
    }

    assert {:error, error} = Scope.add(base)
    assert error =~ "classes_required"

    assert {:error, error2} = Scope.add(Map.put(base, "classes", []))
    assert error2 =~ "classes_required"

    assert {:ok, _} =
             Scope.add(Map.merge(base, %{"classes" => [], "no_mandatory_classes" => true}))
  end

  test "F-25/F-102: manual gate checks name their checker; a malformed TTL config refuses by name" do
    assert {:error, error} =
             Gates.check(%{
               "subject" => "B0W6CHK001",
               "gate_kind" => "asin",
               "state" => "approved",
               "checker" => ""
             })

    assert error =~ "checker"

    {:ok, checked} =
      Gates.check(%{
        "subject" => "B0W6CHK001",
        "gate_kind" => "asin",
        "state" => "approved",
        "checker" => "w6-checker"
      })

    assert checked["gate_check"]["checker"] == "w6-checker"

    {:ok, _} = Config.set("gate_ttl_hours", "24", "w6-test", "F-102 regression fixture")

    assert {:error, ttl_error} =
             Gates.check(%{
               "subject" => "B0W6CHK001",
               "gate_kind" => "asin",
               "state" => "approved",
               "checker" => "w6-checker"
             })

    assert ttl_error =~ "gate_ttl_hours"

    {:ok, _} = Config.set("gate_ttl_hours", 24, "w6-test", "F-102 regression restore")

    assert {:ok, _} =
             Gates.check(%{
               "subject" => "B0W6CHK001",
               "gate_kind" => "asin",
               "state" => "approved",
               "checker" => "w6-checker"
             })
  end

  test "F-105: condition case cannot bypass the crate guard; a passing New is stored canonically" do
    candidate_id = landed_candidate(%{"asin" => "B0W6CND001", "lot_ref" => "lot-c"})

    for condition <- ["new", "NEW"] do
      assert {:error, error} =
               Listing.draft(%{
                 "candidate_id" => candidate_id,
                 "kind" => "offer_existing",
                 "title" => "Fixture offer",
                 "price_cents" => 7900,
                 "condition_assertion" => condition,
                 "condition_source_kind" => "retail_purchase"
               })

      assert error =~ "condition New cannot be asserted"
    end

    assert {:error, non_string} =
             Listing.draft(%{
               "candidate_id" => candidate_id,
               "kind" => "offer_existing",
               "title" => "Fixture offer",
               "price_cents" => 7900,
               "condition_assertion" => 5
             })

    assert non_string =~ "must be a string"

    {:ok, drafted} =
      Listing.draft(%{
        "candidate_id" => candidate_id,
        "kind" => "offer_existing",
        "title" => "Fixture offer",
        "price_cents" => 7900,
        "condition_assertion" => "NEW",
        "condition_source_kind" => "factory_new"
      })

    assert drafted["listing"]["condition_assertion"] == "New"

    # F-115: validation re-checks the guard over the stored assertion.
    {:ok, validated} = Listing.validate(%{"listing_id" => drafted["listing"]["listing_id"]})
    assert validated["checks"]["condition_guard"]["result"] == "pass"
  end

  test "F-112: the protected receipt-only tag cannot be removed via an ASIN-shaped subject" do
    {:ok, _} =
      Provenance.record(%{
        "asin" => "B0W6ASN001",
        "lot_ref" => "lot-asin",
        "doc_kind" => "receipt",
        "doc_date" => "2026-12-20"
      })

    {:ok, _} =
      Tags.assign("B0W6ASN001", "risk", "receipt_only_stock", "auto:provenance-tier", "prov-x")

    assert {:error, error} =
             Tags.set(%{
               "subject" => "B0W6ASN001",
               "facet" => "risk",
               "tag" => "receipt_only_stock",
               "remove" => true
             })

    assert error =~ "cannot be removed while the tier stands"
  end

  test "F-118: a candidate naming an ASIN must name its lot — no lot, no borrowed provenance" do
    assert {:error, error} =
             Scope.add(%{
               "source_lane" => "alibaba",
               "source_ref" => "w6-nolot",
               "title_claim" => "No-lot candidate",
               "asin" => "B0W6NOLOT1",
               "classes" => [],
               "no_mandatory_classes" => true
             })

    assert error =~ "lot_ref_required"

    # Even a record scoped before the check (hand-built here)
    # cannot borrow another lot's invoice_grade record.
    record_invoice_grade("B0W6NOLOT1", "lot-other")

    assert {false, reason} =
             Provenance.sufficient_for?(%{"asin" => "B0W6NOLOT1", "lot_ref" => nil})

    assert reason =~ "names no lot"
  end

  test "F-119: a manual gate check with NO checker identity at all is refused" do
    assert {:error, error} =
             Gates.check(%{
               "subject" => "B0W6ANON01",
               "gate_kind" => "asin",
               "state" => "approved"
             })

    assert error =~ "checker_required"
  end

  test "F-120: padded condition spellings cannot bypass the New guard" do
    candidate_id = landed_candidate(%{"asin" => "B0W6PAD001", "lot_ref" => "lot-pad"})

    assert {:error, error} =
             Listing.draft(%{
               "candidate_id" => candidate_id,
               "kind" => "offer_existing",
               "title" => "Padded widget",
               "price_cents" => 4999,
               "condition_assertion" => " New ",
               "condition_source_kind" => "retail_purchase",
               "condition_opened" => true
             })

    assert error =~ "condition New cannot be asserted"

    # A padded but guard-passing assertion is stored canonically.
    {:ok, drafted} =
      Listing.draft(%{
        "candidate_id" => candidate_id,
        "kind" => "offer_existing",
        "title" => "Padded widget",
        "price_cents" => 4999,
        "condition_assertion" => " new ",
        "condition_source_kind" => "factory_new"
      })

    assert drafted["listing"]["condition_assertion"] == "New"
  end

  test "F-121: another lot's invoice_grade record does not clear this lot's receipt-only tag protection" do
    # lot-b stands receipt_only; lot-a's invoice_grade record is
    # the ASIN-wide latest — the protected tag must still stand.
    {:ok, _} =
      Provenance.record(%{
        "asin" => "B0W6LOTS01",
        "lot_ref" => "lot-b",
        "doc_kind" => "receipt",
        "doc_date" => "2026-12-20"
      })

    record_invoice_grade("B0W6LOTS01", "lot-a")

    {:ok, _} =
      Tags.assign("B0W6LOTS01", "risk", "receipt_only_stock", "auto:provenance-tier", "prov-y")

    assert {:error, error} =
             Tags.set(%{
               "subject" => "B0W6LOTS01",
               "facet" => "risk",
               "tag" => "receipt_only_stock",
               "remove" => true
             })

    assert error =~ "cannot be removed while the tier stands"
    assert Provenance.any_lot_tier?("B0W6LOTS01", "receipt_only")
  end

  test "F-12 (round 2): a blank stored condition assertion validates as not_applicable, never a guard pass" do
    candidate_id = landed_candidate(%{"asin" => "B0W6BLNK01", "lot_ref" => "lot-blank"})

    {:ok, drafted} =
      Listing.draft(%{
        "candidate_id" => candidate_id,
        "kind" => "offer_existing",
        "title" => "Blank-assertion widget",
        "price_cents" => 4999,
        "condition_assertion" => ""
      })

    {:ok, validated} = Listing.validate(%{"listing_id" => drafted["listing"]["listing_id"]})
    assert validated["checks"]["condition_guard"]["result"] == "not_applicable"
  end

  test "F-13/F-18 (round 2): junk compliance items cannot manufacture a pass — the template is the checklist" do
    candidate_id =
      add_candidate(%{
        "asin" => "B0W6JUNK01",
        "lot_ref" => "lot-junk",
        "classes" => ["button_coin_batteries"],
        "no_mandatory_classes" => false
      })

    # F-126: blank item fields are refused by name at validation.
    assert {:error, malformed} =
             Compliance.check(%{
               "candidate_id" => candidate_id,
               "items" => [%{"class" => "", "item" => "", "result" => ""}]
             })

    assert malformed =~ "items_malformed"

    # And with no items recorded at all, the template checklist
    # is unmet — the verdict is incomplete, never a pass.
    {:ok, result} = Compliance.check(%{"candidate_id" => candidate_id, "items" => []})
    assert result["verdict"] == "incomplete"
    assert result["missing"] != []
  end

  test "F-124 (round 3): a whitespace-only checker identity is refused" do
    assert {:error, error} =
             Gates.check(%{
               "subject" => "B0W6WS0001",
               "gate_kind" => "asin",
               "state" => "approved",
               "checker" => "   "
             })

    assert error =~ "checker_required"
  end

  test "F-125 (round 3): blank class names do not account for a candidate's classes" do
    assert {:error, error} =
             Scope.add(%{
               "source_lane" => "alibaba",
               "source_ref" => "w6-blankclass",
               "title_claim" => "Blank-class candidate",
               "asin" => "B0W6BLNK02",
               "lot_ref" => "lot-bc",
               "classes" => [""],
               "no_mandatory_classes" => false
             })

    assert error =~ "classes_required"
  end

  test "F-127 (round 3): a stored New assertion with no recorded source facts fails validation closed" do
    candidate_id = landed_candidate(%{"asin" => "B0W6LEG001", "lot_ref" => "lot-leg"})

    # A legacy-shaped draft, stored directly: New asserted, no
    # condition source facts in the draft payload.
    listing_id = "lst-w6-legacy"

    {:ok, _} =
      CosmoHost.Storefront.Ledger.put("storefront_listings", %{
        "listing_id" => listing_id,
        "node_id" => CosmoHost.Storefront.Nodes.listing_node(listing_id),
        "candidate_id" => candidate_id,
        "asin" => "B0W6LEG001",
        "kind" => "offer_existing",
        "condition_assertion" => "New ",
        "lot_ref" => "lot-leg",
        "price_aud" => 4999,
        "mode" => "paper"
      })

    {:ok, _} =
      CosmoHost.Storefront.Ledger.insert("storefront_listing_events", %{
        "event_id" => "evt-w6-legacy",
        "listing_id" => listing_id,
        "seq" => 1,
        "kind" => "drafted",
        "payload" => %{"title" => "Legacy widget"},
        "at" => "2026-12-20T00:00:00Z",
        "actor" => "w6"
      })

    {:ok, validated} = Listing.validate(%{"listing_id" => listing_id})
    assert validated["checks"]["condition_guard"]["result"] == "fail"
    assert validated["checks"]["condition_guard"]["detail"] =~ "cannot be re-verified"
  end

  test "F-130 (round 5): a blank checker does not shadow a real actor in the stored identity" do
    {:ok, result} =
      Gates.check(%{
        "subject" => "B0W6SHDW01",
        "gate_kind" => "asin",
        "state" => "approved",
        "checker" => "   ",
        "actor" => "sam"
      })

    assert result["gate_check"]["checker"] == "sam"
  end

  test "F-132 (round 5): whitespace-only lot_ref names no lot, on either side of the record" do
    assert {:error, error} =
             Scope.add(%{
               "source_lane" => "alibaba",
               "source_ref" => "w6-wslot",
               "title_claim" => "Whitespace-lot candidate",
               "asin" => "B0W6WSLOT1",
               "lot_ref" => "   ",
               "classes" => [],
               "no_mandatory_classes" => true
             })

    assert error =~ "lot_ref"

    assert {:error, prov_error} =
             Provenance.record(%{
               "asin" => "B0W6WSLOT1",
               "lot_ref" => "   ",
               "doc_kind" => "invoice",
               "doc_date" => "2026-12-20"
             })

    assert prov_error =~ "lot_ref"
  end

  test "F-133 (round 5): provenance ordering follows record order, not millisecond ties" do
    {:ok, _} =
      Provenance.record(%{
        "asin" => "B0W6SEQ001",
        "lot_ref" => "lot-seq",
        "doc_kind" => "receipt",
        "doc_date" => "2026-12-20"
      })

    record_invoice_grade("B0W6SEQ001", "lot-seq")
    assert Provenance.latest_for("B0W6SEQ001", "lot-seq")["tier"] == "invoice_grade"

    {:ok, _} =
      Provenance.record(%{
        "asin" => "B0W6SEQ001",
        "lot_ref" => "lot-seq",
        "doc_kind" => "receipt",
        "doc_date" => "2026-12-21"
      })

    assert Provenance.latest_for("B0W6SEQ001", "lot-seq")["tier"] == "receipt_only"
  end

  test "F-134 (round 5): Margin's classes gate also refuses blank class entries on legacy records" do
    candidate_id = "cand-w6-legacy-classes"
    node_id = CosmoHost.Storefront.Nodes.candidate_node(candidate_id)

    {:ok, _} =
      CosmoHost.Storefront.Ledger.put("storefront_candidates", %{
        "candidate_id" => candidate_id,
        "node_id" => node_id,
        "asin" => "B0W6LEGCLS",
        "stage" => "scoped",
        "source_lane" => "alibaba"
      })

    {:ok, _} =
      CosmoHost.Storefront.Ledger.insert("storefront_candidate_events", %{
        "event_id" => "evt-w6-legacy-classes",
        "candidate_id" => candidate_id,
        "seq" => 1,
        "kind" => "scoped",
        "payload" => %{
          "classes" => [""],
          "no_mandatory_classes" => false,
          "lot_ref" => "lot-legacy",
          "asin" => "B0W6LEGCLS"
        },
        "at" => "2026-12-20T00:00:00Z",
        "actor" => "w6"
      })

    assert {:error, error} =
             Margin.evaluate(%{"candidate_id" => candidate_id, "params" => pass_params()})

    assert error =~ "gated"
  end

  # ------------------------------------------------------------------
  # W6.1 — the paper dry run, end-to-end through KeptTools (all 19 tools)

  test "W6.1 paper dry run: the full DESIGN §11 W6 workflow through the tool surface" do
    # -- status over the empty run -----------------------------------
    status0 = run!("store_status", %{})
    assert status0["mode"] == "paper"

    # -- scope: one Alibaba-lane candidate, one US-arbitrage candidate
    a =
      run!("store_candidate_add", %{
        "source_lane" => "alibaba",
        "source_ref" => "alibaba-line-w6-a",
        "title_claim" => "Acme widget (button-battery powered)",
        "asin" => "B0W6ALIB01",
        "brand" => "Acme",
        "category" => "home_and_kitchen",
        "weight_kg" => 0.2,
        "classes" => ["button_coin_batteries"],
        "lot_ref" => "lot-a1"
      })

    a_id = a["candidate"]["candidate_id"]

    b =
      run!("store_candidate_add", %{
        "source_lane" => "amazon_us",
        "source_ref" => "us-offer-w6-b",
        "title_claim" => "Globex gadget",
        "asin" => "B0W6USARB1",
        "brand" => "Globex",
        "category" => "electronics",
        "weight_kg" => 0.6,
        "classes" => [],
        "no_mandatory_classes" => true,
        "lot_ref" => "lot-b1"
      })

    b_id = b["candidate"]["candidate_id"]

    list = run!("store_candidate_list", %{})
    assert list["count"] >= 2

    got_a = run!("store_candidate_get", %{"candidate_id" => a_id})
    assert got_a["candidate"]["asin"] == "B0W6ALIB01"
    assert got_a["classes"] == ["button_coin_batteries"]

    # -- Keepa: absent degradation first, then the cached fixture ----
    absent = run!("store_keepa_get", %{"asin" => "B0W6ALIB01", "candidate_id" => a_id})
    assert absent["history_signal"] == "absent"

    payload =
      Path.expand("../fixtures/storefront/keepa/product.json", __DIR__)
      |> File.read!()
      |> Jason.decode!()

    previous_keepa = Application.get_env(:cosmo_host, :keepa_transport)

    Application.put_env(:cosmo_host, :keepa_transport, fn _asin, _marketplace ->
      {:ok, payload}
    end)

    on_exit(fn ->
      if previous_keepa,
        do: Application.put_env(:cosmo_host, :keepa_transport, previous_keepa),
        else: Application.delete_env(:cosmo_host, :keepa_transport)
    end)

    present = run!("store_keepa_get", %{"asin" => "B0W6USARB1", "candidate_id" => b_id})
    assert present["history_signal"] == "present"
    assert present["enrichment"] == "recorded"

    cached = run!("store_keepa_get", %{"asin" => "B0W6USARB1"})
    assert cached["cached"] == true

    got_b = run!("store_candidate_get", %{"candidate_id" => b_id})
    assert got_b["candidate"]["history_signal"] == "present"

    # -- fees estimate (paper fee table) ------------------------------
    fees =
      run!("store_fees_estimate", %{
        "category" => "home_and_kitchen",
        "price_cents" => 7900,
        "weight_grams" => 200,
        "size_tier" => "standard_parcel"
      })

    assert fees["source"] == "fee_table"
    assert fees["fees"]["total_fees_cents"] > 0

    # -- provenance: one invoice_grade, one receipt_only --------------
    prov_a =
      run!("store_provenance_record", %{
        "asin" => "B0W6ALIB01",
        "lot_ref" => "lot-a1",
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

    assert prov_a["tier"] == "invoice_grade"

    prov_b =
      run!("store_provenance_record", %{
        "asin" => "B0W6USARB1",
        "lot_ref" => "lot-b1",
        "doc_kind" => "receipt",
        "units_on_doc" => 50,
        "units_needed" => 50,
        "doc_date" => "2026-12-20"
      })

    assert prov_b["tier"] == "receipt_only"

    get_a = run!("store_provenance_get", %{"asin" => "B0W6ALIB01"})
    assert [%{"lot_ref" => "lot-a1", "tier" => "invoice_grade"}] = get_a["lots"]
    assert get_a["appeal_readiness"]["provenance_id"] == prov_a["provenance"]["provenance_id"]

    get_b = run!("store_provenance_get", %{"asin" => "B0W6USARB1"})
    assert [%{"lot_ref" => "lot-b1", "tier" => "receipt_only"}] = get_b["lots"]

    # -- gate checks recorded (checker named, F-25) -------------------
    for {subject, kind} <- [
          {"B0W6ALIB01", "asin"},
          {"B0W6USARB1", "asin"},
          {"Globex", "brand"},
          {"electronics", "category"}
        ] do
      check =
        run!("store_gate_check", %{
          "subject" => subject,
          "gate_kind" => kind,
          "state" => "approved",
          "checker" => "w6-checker"
        })

      assert check["gate_check"]["state"] == "approved"
      assert check["gate_check"]["checker"] == "w6-checker"
    end

    # -- compliance: one class failure holds A, then corrected --------
    template_items = Compliance.template()["button_coin_batteries"]
    assert is_list(template_items) and template_items != []

    failed =
      run!("store_compliance_check", %{
        "candidate_id" => a_id,
        "items" => [
          %{
            "class" => "button_coin_batteries",
            "item" => hd(template_items),
            "result" => "fail",
            "evidence_ref" => "lab://w6-fail"
          }
        ]
      })

    assert failed["verdict"] == "fail"
    assert run!("store_candidate_get", %{"candidate_id" => a_id})["candidate"]["stage"] == "held"

    corrected =
      run!("store_compliance_check", %{
        "candidate_id" => a_id,
        "items" =>
          Enum.map(template_items, fn item ->
            %{
              "class" => "button_coin_batteries",
              "item" => item,
              "result" => "pass",
              "evidence_ref" => "lab://w6-pass"
            }
          end)
      })

    assert corrected["verdict"] == "pass"

    # -- margin: A passes (after the compliance hold, via REPROPOSE),
    #    B is killed by a named rule (rule 4, margin floor) -----------
    eval_a =
      run!("store_margin_evaluate", %{
        "candidate_id" => a_id,
        "params" => pass_params(),
        "repropose" => true
      })

    assert eval_a["verdict"] == "pass"
    assert eval_a["node_outcome"] =~ "landed"

    got_eval_a =
      run!("store_margin_get", %{"evaluation_id" => eval_a["evaluation"]["evaluation_id"]})

    assert got_eval_a["evaluation"]["verdict"] == "pass"

    eval_b =
      run!("store_margin_evaluate", %{"candidate_id" => b_id, "params" => example_a_params()})

    assert eval_b["verdict"] == "kill"
    assert eval_b["kill_rule"] == 4

    got_eval_b =
      run!("store_margin_get", %{"evaluation_id" => eval_b["evaluation"]["evaluation_id"]})

    assert got_eval_b["evaluation"]["kill_rule"] == 4

    # -- the receipt_only candidate's listing path is refused while held
    refused =
      run_err!("store_listing_draft", %{
        "candidate_id" => b_id,
        "kind" => "offer_existing",
        "title" => "Globex gadget offer",
        "price_cents" => 7900
      })

    assert refused =~ "landed"

    # B reproposes with a passing set (receipt-only is sufficient
    # because every gate it faces is freshly approved, §3.1).
    eval_b2 =
      run!("store_margin_evaluate", %{
        "candidate_id" => b_id,
        "params" => Map.put(pass_params(), "weight_grams_per_unit", 200),
        "repropose" => true
      })

    assert eval_b2["verdict"] == "pass"
    assert eval_b2["node_outcome"] =~ "landed"

    # -- listing drafts: offer-on-existing, variation family, bundle --
    offer =
      run!("store_listing_draft", %{
        "candidate_id" => a_id,
        "kind" => "offer_existing",
        "title" => "Acme widget — fixture offer",
        "price_cents" => 7900,
        "sku" => "W6-A-OFFER"
      })

    offer_id = offer["listing"]["listing_id"]

    variation =
      run!("store_listing_draft", %{
        "candidate_id" => b_id,
        "kind" => "variation_child",
        "title" => "Globex gadget — Blue",
        "theme" => "colour",
        "price_cents" => 7900,
        "sku" => "W6-B-BLUE"
      })

    variation_id = variation["listing"]["listing_id"]
    # F-75: the later-drafted receipt-only listing carries the risk tag.
    assert variation["listing"]["provenance_tier_at_draft"] == "receipt_only"

    bundle =
      run!("store_listing_draft", %{
        "candidate_id" => a_id,
        "kind" => "bundle_virtual",
        "title" => "Acme Bundle — widget and gadget set",
        "bullets" => [
          "Includes one Acme widget and one Globex gadget",
          "Both components buyable alone"
        ],
        "components" => ["B0W6ALIB01", "B0W6USARB1"],
        "image_brief" => %{"shows_all_components" => true, "shows_only_components" => true},
        "price_cents" => 12900,
        "sku" => "W6-A-BUNDLE"
      })

    bundle_id = bundle["listing"]["listing_id"]

    for {listing_id, extra} <- [
          {offer_id, %{"weight_grams" => 200, "size_tier" => "standard_parcel"}},
          {variation_id, %{}},
          {bundle_id, %{"weight_grams" => 200, "size_tier" => "standard_parcel"}}
        ] do
      validated = run!("store_listing_validate", Map.merge(%{"listing_id" => listing_id}, extra))

      assert validated["verdict"] == "pass",
             "expected #{listing_id} to validate: #{inspect(validated)}"
    end

    bundle_validated = run!("store_listing_validate", %{"listing_id" => bundle_id})
    assert bundle_validated["checks"]["bundle_content"]["result"] == "pass"

    # -- submit: approval gate, then the paper-mode refusal -----------
    unapproved = run_err!("store_listing_submit", %{"listing_id" => offer_id})
    assert unapproved =~ "approval_required"

    paper_refusal =
      run_err!("store_listing_submit", %{"listing_id" => offer_id, "approved" => true})

    assert paper_refusal =~ "refused_paper_mode"
    assert paper_refusal =~ "W4 Decision"

    # -- tags ----------------------------------------------------------
    for {subject, facet, tag} <- [
          {offer_id, "replenishment", "replenishable"},
          {offer_id, "offer", "sns_eligible"},
          {offer_id, "channel", "fba"},
          {offer_id, "offer", "coupon_candidate"},
          {offer_id, "bundle_role", "bundle_anchor"},
          {offer_id, "bundle_role", "complementary_pair:#{bundle_id}"},
          {bundle_id, "bundle_role", "bundle_addon"},
          {variation_id, "replenishment", "replenishable"},
          {variation_id, "offer", "sns_eligible"},
          {variation_id, "channel", "fba"}
        ] do
      run!("store_tags_set", %{"subject" => subject, "facet" => facet, "tag" => tag})
    end

    risk_subjects = run!("store_tags_query", %{"all" => ["risk:receipt_only_stock"]})
    assert variation_id in risk_subjects["subjects"]
    refute offer_id in risk_subjects["subjects"]

    sns_subjects = run!("store_tags_query", %{"all" => ["offer:sns_eligible"]})
    assert offer_id in sns_subjects["subjects"]
    assert variation_id in sns_subjects["subjects"]

    # -- upsell plans for the listed set --------------------------------
    plans =
      run!("store_upsell_plan", %{
        "listing_id" => offer_id,
        "retention_curve" => [100, 80, 60, 45],
        "in_stock_rate_bp" => 9500,
        "attach_share_bp" => 6000,
        "cannibalised_share_bp" => 2000,
        "bundle_buyers" => 20,
        "coupon_fee_fixed_cents" => 500,
        "coupon_fee_bp" => 250,
        "coupon_attributed_sales_cents" => 20000,
        "coupon_attributed_orders" => 10,
        "coupon_discount_bp" => 500
      })

    sns_plan = Enum.find(plans["plans"], fn p -> p["mechanic"] == "subscribe_and_save" end)
    assert sns_plan, "expected an S&S plan: #{inspect(plans)}"
    assert sns_plan["overlap_guard"] == "clear"

    bundle_plan = Enum.find(plans["plans"], fn p -> p["mechanic"] == "virtual_bundle" end)
    assert bundle_plan, "expected a bundle plan: #{inspect(plans)}"

    got_plan = run!("store_upsell_get", %{"plan_id" => sns_plan["plan_id"]})
    assert got_plan["plan"]["mechanic"] == "subscribe_and_save"

    # Coupon plan BLOCKED by the overlap guard, both vehicles named.
    blocked =
      run!("store_upsell_plan", %{
        "listing_id" => offer_id,
        "coupon_fee_fixed_cents" => 500,
        "coupon_fee_bp" => 250,
        "coupon_attributed_sales_cents" => 20000,
        "coupon_attributed_orders" => 10,
        "coupon_discount_bp" => 4500,
        "planned_vehicles" => [%{"kind" => "deal", "discount_bp" => 4500}]
      })

    coupon_plan = Enum.find(blocked["plans"], fn p -> p["mechanic"] == "coupon" end)
    assert coupon_plan, "expected a coupon plan: #{inspect(blocked)}"
    assert coupon_plan["overlap_guard"] == "blocked"
    assert inspect(coupon_plan["overlap_detail"]) =~ "coupon"
    assert inspect(coupon_plan["overlap_detail"]) =~ "deal"

    # Receipt-only stock is excluded from S&S (DESIGN §9).
    b_plans =
      run!("store_upsell_plan", %{
        "listing_id" => variation_id,
        "retention_curve" => [100, 80, 60, 45],
        "in_stock_rate_bp" => 9500
      })

    skipped_sns = Enum.find(b_plans["skipped"], fn s -> s["mechanic"] == "subscribe_and_save" end)
    assert skipped_sns["reason"] =~ "receipt-only"
    refute Enum.any?(b_plans["plans"], fn p -> p["mechanic"] == "subscribe_and_save" end)

    # -- status over the whole run --------------------------------------
    status1 = run!("store_status", %{})
    assert status1["mode"] == "paper"
    assert status1["counts"]["candidates"] == 2
    assert status1["counts"]["listings"] == 3
    assert status1["counts"]["evaluations"] >= 3
    assert status1["counts"]["upsell_plans"] >= 3

    path = flush_receipts!()
    assert File.exists?(path)

    tools_seen =
      Process.get(:w6_receipts, [])
      |> Enum.map(fn r -> r["tool"] end)
      |> Enum.uniq()
      |> Enum.sort()

    assert tools_seen ==
             ~w(store_candidate_add store_candidate_get store_candidate_list
                store_compliance_check store_fees_estimate store_gate_check
                store_keepa_get store_listing_draft store_listing_submit
                store_listing_validate store_margin_evaluate store_margin_get
                store_provenance_get store_provenance_record store_status
                store_tags_query store_tags_set store_upsell_get store_upsell_plan)
  end
end
