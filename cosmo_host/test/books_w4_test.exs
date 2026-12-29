defmodule CosmoHost.BooksW4Test do
  @moduledoc """
  Books W4 — colouring tooling: design sets as first-class
  versioned objects, the `books_colour_scan` QA queue (the scanner
  flags, never passes), assembler deepening under
  `kdp_bw_8511_colouring` (structure, page bands, price floor),
  ledger replay/rehydration of operational state, and the W4 exit
  evidence: one children's and one adult colouring title assembled
  end-to-end in paper mode, each passing preflight.
  """
  use ExUnit.Case, async: false

  alias CosmoHost.Books
  alias CosmoHost.Books.Store

  setup do
    :ok = Store.reset()
    :ok
  end

  defp register_title!(title_id) do
    {:ok, _} =
      Books.title_register(%{
        "title_id" => title_id,
        "story_source" => %{
          "format_class" => "fixed_story",
          "age_band" => "4-6",
          "page_target" => 24,
          "pages" => [%{"text" => title_id, "scene" => "cover"}]
        }
      })

    :ok
  end

  defp design!(title_id, attrs \\ %{}) do
    {:ok, asset} =
      Books.asset_ingest(
        Map.merge(
          %{
            "title_id" => title_id,
            "kind" => "line_art",
            "origin" => "commissioned",
            "rights_basis" => "commissioned from the studio illustrator, copyright assigned",
            "qa_state" => "passed"
          },
          attrs
        )
      )

    asset["asset_id"]
  end

  defp designs!(title_id, n, attrs \\ %{}), do: for(_ <- 1..n, do: design!(title_id, attrs))

  @kids_niche %{
    "theme" => "dinosaurs",
    "age_band" => "4-8",
    "difficulty" => "bold_easy",
    "line" => "kids"
  }

  @adult_niche %{
    "theme" => "mandalas",
    "age_band" => "adult",
    "difficulty" => "intricate",
    "line" => "adults"
  }

  # A clean 300x300 grayscale raster: long horizontal lines on white.
  defp clean_raster do
    base = List.duplicate(255, 300 * 300)

    Enum.reduce(Enum.take_every(10..299, 20), base, fn row, acc ->
      Enum.reduce(10..289, acc, fn x, a -> List.replace_at(a, row * 300 + x, 0) end)
    end)
    |> :erlang.list_to_binary()
  end

  test "design sets are first-class versioned objects: create, revise, list" do
    register_title!("set-life")
    designs = designs!("set-life", 12)

    assert {:ok, %{"set" => set}} =
             Books.colouring_assemble(%{
               "action" => "create_set",
               "set_id" => "life-set",
               "title_id" => "set-life",
               "title" => "Dino Bold",
               "designs" => designs,
               "niche" => @kids_niche,
               "price_usd" => 12.99
             })

    assert set["version"] == 1
    assert set["state"] == "proposed"
    assert set["price_floor"]["floor_usd"] == 9.99
    assert set["price_floor"]["below_floor"] == false

    revised = designs ++ [design!("set-life")]

    assert {:ok, %{"set" => set2}} =
             Books.colouring_assemble(%{
               "action" => "revise_set",
               "set_id" => "life-set",
               "title_id" => "set-life",
               "title" => "Dino Bold, revised",
               "designs" => revised,
               "niche" => @kids_niche,
               "revision_note" => "one more design"
             })

    assert set2["version"] == 2

    assert {:ok, fetched} =
             Books.colouring_assemble(%{"action" => "get_set", "set_id" => "life-set"})

    assert fetched["version"] == 2
    assert length(fetched["versions"]) == 2
    assert hd(fetched["versions"])["version"] == 1

    assert {:ok, %{"sets" => sets}} = Books.colouring_assemble(%{"action" => "list_sets"})
    assert Enum.any?(sets, &(&1["set_id"] == "life-set"))
  end

  test "set registration refuses an out-of-vocabulary difficulty" do
    register_title!("set-diff")

    assert {:error, msg} =
             Books.colouring_assemble(%{
               "action" => "create_set",
               "set_id" => "diff-set",
               "title_id" => "set-diff",
               "designs" => [],
               "niche" => %{@kids_niche | "difficulty" => "easy"}
             })

    assert msg =~ "difficulty"
  end

  test "colour scan flags low DPI, queues the design, and only a human can pass it" do
    register_title!("scan-title")
    design = design!("scan-title", %{"origin" => "ai_generated", "qa_state" => "passed"})

    # 100x100 at 1in placed = 100 effective DPI, below the floor.
    raster = :binary.copy(<<255>>, 100 * 100)

    assert {:ok, %{"scan" => scan}} =
             Books.colouring_assemble(%{
               "action" => "scan",
               "asset_id" => design,
               "raster_base64" => Base.encode64(raster),
               "width_px" => 100,
               "height_px" => 100,
               "placed_w_in" => 1.0,
               "placed_h_in" => 1.0
             })

    assert scan["effective_dpi"] == 100.0
    assert scan["dpi_pass"] == false
    assert "effective_dpi_below_300" in scan["flags"]
    assert scan["scanner_passes_art"] == false
    assert scan["queued"] == true

    # The scanned design is flagged: it cannot enter an assembly.
    assert {:ok, %{"qa_queue" => [entry]}} =
             Books.colouring_assemble(%{"action" => "qa_list", "state" => "flagged"})

    assert entry["asset_id"] == design

    designs = [design | designs!("scan-title", 11)]

    assert {:error, msg} =
             Books.colouring_assemble(%{
               "set_id" => "scan-set",
               "title_id" => "scan-title",
               "designs" => designs,
               "niche" => @kids_niche
             })

    assert msg =~ "qa_state"

    # A human resolution — naming the reviewer — is what passes it.
    assert {:error, msg} =
             Books.colouring_assemble(%{
               "action" => "qa_resolve",
               "qa_id" => entry["qa_id"],
               "decision" => "passed"
             })

    assert msg =~ "reviewer"

    assert {:ok, %{"qa_entry" => resolved}} =
             Books.colouring_assemble(%{
               "action" => "qa_resolve",
               "qa_id" => entry["qa_id"],
               "decision" => "passed",
               "reviewer" => "ove-review"
             })

    assert resolved["state"] == "passed"

    # The human pass clears the defect-scan queue — it does NOT
    # launder the design's measured resolution (review F-5): the
    # scan persisted 100x100 @ 1in onto the asset, so assembly
    # still refuses on the 300 DPI floor.
    assert {:error, msg} =
             Books.colouring_assemble(%{
               "set_id" => "scan-set",
               "title_id" => "scan-title",
               "designs" => designs,
               "niche" => @kids_niche
             })

    assert msg =~ "300 DPI"

    # The fix is a proper-resolution rescan: 300x300 @ 1in. AI
    # origin queues it again (the human defect scan is mandatory
    # per scan), a human passes it again, and only then does the
    # design assemble.
    assert {:ok, %{"scan" => rescan}} =
             Books.colouring_assemble(%{
               "action" => "scan",
               "asset_id" => design,
               "raster_base64" => Base.encode64(clean_raster()),
               "width_px" => 300,
               "height_px" => 300,
               "placed_w_in" => 1.0,
               "placed_h_in" => 1.0
             })

    assert rescan["dpi_pass"] == true
    assert rescan["queued"] == true

    assert {:ok, %{"qa_entry" => resolved2}} =
             Books.colouring_assemble(%{
               "action" => "qa_resolve",
               "qa_id" => rescan["qa_id"],
               "decision" => "passed",
               "reviewer" => "ove-review"
             })

    assert resolved2["state"] == "passed"

    assert {:ok, report} =
             Books.colouring_assemble(%{
               "set_id" => "scan-set",
               "title_id" => "scan-title",
               "designs" => designs,
               "niche" => @kids_niche
             })

    assert report["state"] == "landed"
  end

  test "colour scan of clean commissioned line art at 300 DPI carries no flags and is not queued" do
    register_title!("clean-title")
    design = design!("clean-title")

    assert {:ok, %{"scan" => scan}} =
             Books.colouring_assemble(%{
               "action" => "scan",
               "asset_id" => design,
               "raster_base64" => Base.encode64(clean_raster()),
               "width_px" => 300,
               "height_px" => 300,
               "placed_w_in" => 1.0,
               "placed_h_in" => 1.0
             })

    assert scan["flags"] == []
    assert scan["dpi_pass"] == true
    assert scan["queued"] == false
    # Even so, the scanner itself never passes art.
    assert scan["verdict"] == "flagged_for_human_qa"
  end

  test "assembly refuses a design below the 300 DPI floor at placed size" do
    register_title!("dpi-title")

    low =
      design!("dpi-title", %{"width_px" => 850, "placed_w_in" => 8.5})

    designs = [low | designs!("dpi-title", 11)]

    assert {:error, msg} =
             Books.colouring_assemble(%{
               "set_id" => "dpi-set",
               "title_id" => "dpi-title",
               "designs" => designs,
               "niche" => @kids_niche
             })

    assert msg =~ "300 DPI"
  end

  test "price-floor awareness is surfaced on the assembly report" do
    register_title!("price-title")
    designs = designs!("price-title", 12)

    assert {:ok, report} =
             Books.colouring_assemble(%{
               "set_id" => "price-set",
               "title_id" => "price-title",
               "designs" => designs,
               "niche" => @kids_niche,
               "price_usd" => 7.99
             })

    assert report["price_floor"]["below_floor"] == true
    assert report["price_floor"]["warning"] =~ "9.99"
  end

  test "ledger replay rebuilds operational state from event payloads" do
    rows = %{
      "title_payloads" => [
        %{"title_id" => "replayed", "state" => "proposed"},
        %{"title_id" => "replayed", "state" => "active"}
      ],
      "order_payloads" => [%{"order_id" => "ord-1", "fulfil_state" => "rendered"}],
      "set_payloads" => [
        %{"set_id" => "s1", "version" => 1},
        %{"set_id" => "s1", "version" => 2}
      ],
      "qa_payloads" => [%{"qa_id" => "q1", "asset_id" => "a1", "state" => "flagged"}],
      "asset_rows" => [
        ["a1", "replayed", "line_art", "commissioned", "assigned", false, "passed", nil, nil]
      ],
      "render_rows" => [
        ["r1", "replayed", "catalogue", nil, "kdp_premium_85x85", 1, "fp", "sha256:x", "pass"]
      ]
    }

    state = Store.build_state_from_replay(rows)
    # Later events win per id.
    assert state.titles["replayed"]["state"] == "active"
    assert state.sets["s1"]["version"] == 2
    assert length(state.set_versions["s1"]) == 2
    assert state.assets["a1"]["qa_state"] == "passed"
    assert state.renders["r1"]["state"] == "landed"
    assert state.qa["q1"]["state"] == "flagged"
    assert state.orders["ord-1"]["fulfil_state"] == "rendered"

    # And rehydration is an honest no-op while the ledger is off.
    assert Store.rehydrate() == :ledger_disabled
  end

  test "W4 exit evidence: a children's and an adult colouring title assemble end-to-end in paper mode" do
    # Children's line: 12 designs, bold-and-easy dinosaurs.
    register_title!("kids-dino")
    kids = designs!("kids-dino", 12)

    assert {:ok, kids_report} =
             Books.colouring_assemble(%{
               "set_id" => "kids-dino-set",
               "title_id" => "kids-dino",
               "title" => "Dinosaurs for Little Hands",
               "designs" => kids,
               "niche" => @kids_niche,
               "price_usd" => 10.99
             })

    assert kids_report["profile_id"] == "kdp_bw_8511_colouring"
    assert kids_report["page_count"] == 27
    assert kids_report["preflight"]["ok"] == true
    assert kids_report["state"] == "landed"
    assert kids_report["structure"]["recto_only_designs"] == true
    assert kids_report["structure"]["blank_versos"] == true

    assert kids_report["structure"]["front_matter"] == [
             "title-page",
             "copyright-page",
             "colour-test-page"
           ]

    # Adult line: 50 designs, intricate mandalas (the band floor).
    register_title!("adult-mandala")
    adults = designs!("adult-mandala", 50)

    assert {:ok, adult_report} =
             Books.colouring_assemble(%{
               "set_id" => "adult-mandala-set",
               "title_id" => "adult-mandala",
               "title" => "Intricate Mandalas",
               "designs" => adults,
               "niche" => @adult_niche,
               "price_usd" => 14.99
             })

    assert adult_report["design_count"] == 50
    assert adult_report["page_count"] == 103
    assert adult_report["preflight"]["ok"] == true
    assert adult_report["state"] == "landed"
    assert adult_report["price_floor"]["below_floor"] == false
  end

  test "paper-mode export writes the assembled PDF when BOOKS_ARTEFACT_DIR is set" do
    dir = Path.join(System.tmp_dir!(), "books-w4-export-#{System.unique_integer([:positive])}")
    System.put_env("BOOKS_ARTEFACT_DIR", dir)
    on_exit(fn -> System.delete_env("BOOKS_ARTEFACT_DIR") end)

    register_title!("export-title")
    designs = designs!("export-title", 12)

    assert {:ok, report} =
             Books.colouring_assemble(%{
               "set_id" => "export-set",
               "title_id" => "export-title",
               "designs" => designs,
               "niche" => @kids_niche
             })

    assert report["artefact_path"] == Path.join(dir, "export-set-v1.pdf")
    bytes = File.read!(report["artefact_path"])
    assert bytes == File.read!(report["artefact_path"])
    assert Store.content_ref(bytes) == report["pdf_ref"]
    assert byte_size(bytes) == report["pdf_bytes"]
  end

  test "adult band refuses fewer than 50 designs" do
    register_title!("adult-short")
    designs = designs!("adult-short", 49)

    assert {:error, msg} =
             Books.colouring_assemble(%{
               "set_id" => "adult-short-set",
               "title_id" => "adult-short",
               "designs" => designs,
               "niche" => @adult_niche
             })

    assert msg =~ "50–100"
  end

  # --- Review round 1 regressions (PR #373) ---

  test "ingest refuses non-numeric geometry instead of disabling the DPI gate (F-4)" do
    register_title!("geom-title")

    assert {:error, msg} =
             Books.asset_ingest(%{
               "title_id" => "geom-title",
               "kind" => "line_art",
               "origin" => "commissioned",
               "rights_basis" => "commissioned from the studio illustrator, copyright assigned",
               "qa_state" => "passed",
               "width_px" => "2550"
             })

    assert msg =~ "width_px"
  end

  test "assembly refuses a design below the floor on the vertical axis only (F-3)" do
    register_title!("vdpi-title")

    soft_vertical =
      design!("vdpi-title", %{
        "width_px" => 2550,
        "placed_w_in" => 8.5,
        "height_px" => 1100,
        "placed_h_in" => 11.0
      })

    designs = [soft_vertical | designs!("vdpi-title", 11)]

    assert {:error, msg} =
             Books.colouring_assemble(%{
               "set_id" => "vdpi-set",
               "title_id" => "vdpi-title",
               "designs" => designs,
               "niche" => @kids_niche
             })

    assert msg =~ "300 DPI"
    assert msg =~ "100.0"
  end

  test "a scan persists its measured geometry onto the asset (F-5)" do
    register_title!("persist-title")
    design = design!("persist-title", %{"origin" => "ai_generated", "qa_state" => "passed"})

    assert {:ok, %{"scan" => scan}} =
             Books.colouring_assemble(%{
               "action" => "scan",
               "asset_id" => design,
               "raster_base64" => Base.encode64(:binary.copy(<<255>>, 100 * 100)),
               "width_px" => 100,
               "height_px" => 100,
               "placed_w_in" => 1.0,
               "placed_h_in" => 1.0
             })

    assert scan["queued"] == true

    [asset] = Store.list_assets(%{"title_id" => "persist-title", "kind" => "line_art"})
    assert asset["width_px"] == 100
    assert asset["placed_w_in"] == 1.0
    assert asset["qa_state"] == "flagged"
  end

  test "rescanning a flagged asset refreshes its one open queue entry (F-8)" do
    register_title!("dup-title")
    design = design!("dup-title", %{"origin" => "ai_generated", "qa_state" => "passed"})
    raster = Base.encode64(clean_raster())

    scan = fn ->
      {:ok, %{"scan" => s}} =
        Books.colouring_assemble(%{
          "action" => "scan",
          "asset_id" => design,
          "raster_base64" => raster,
          "width_px" => 300,
          "height_px" => 300,
          "placed_w_in" => 1.0,
          "placed_h_in" => 1.0
        })

      s
    end

    first = scan.()
    second = scan.()
    assert first["qa_id"] == second["qa_id"]

    {:ok, %{"qa_queue" => queue}} =
      Books.colouring_assemble(%{"action" => "qa_list", "state" => "flagged"})

    assert length(Enum.filter(queue, &(&1["asset_id"] == design))) == 1
  end

  test "the scan refuses a raster over the pixel cap (F-13)" do
    register_title!("cap-title")
    design = design!("cap-title", %{})

    assert {:error, msg} =
             Books.colouring_assemble(%{
               "action" => "scan",
               "asset_id" => design,
               "raster_base64" => Base.encode64(:binary.copy(<<255>>, 25_000_001)),
               "width_px" => 25_000_001,
               "height_px" => 1,
               "placed_w_in" => 1.0,
               "placed_h_in" => 1.0
             })

    assert msg =~ "cap"
  end

  test "set registration refuses a set_id carrying path traversal (F-1/F-11)" do
    register_title!("trav-title")

    assert {:error, msg} =
             Books.colouring_assemble(%{
               "action" => "create_set",
               "set_id" => "../evil-set",
               "title_id" => "trav-title",
               "designs" => [],
               "niche" => @kids_niche
             })

    assert msg =~ "set_id"
  end

  test "replay skips malformed rows instead of raising (F-23)" do
    rows = %{
      "asset_rows" => [
        ["too", "short"],
        "not-a-row",
        ["a1", "t1", "line_art", "commissioned", "assigned", false, "passed", nil, nil]
      ],
      "render_rows" => [[1, 2], ["r1", "t1", "catalogue", nil, "p", 1, "fp", "sha256:x", "pass"]]
    }

    state = Store.build_state_from_replay(rows)
    assert Map.has_key?(state.assets, "a1")
    assert Map.has_key?(state.renders, "r1")
    assert map_size(state.assets) == 1
  end

  test "set registration refuses a non-numeric price (F-19)" do
    register_title!("price2-title")

    assert {:error, msg} =
             Books.colouring_assemble(%{
               "action" => "create_set",
               "set_id" => "price2-set",
               "title_id" => "price2-title",
               "designs" => [],
               "niche" => @kids_niche,
               "price_usd" => "7.99"
             })

    assert msg =~ "price_usd"
  end

  test "the raw raster argument is size-capped too (F-16/F-31)" do
    register_title!("rawcap-title")
    design = design!("rawcap-title", %{})

    assert {:error, msg} =
             Books.colouring_assemble(%{
               "action" => "scan",
               "asset_id" => design,
               "raster" => :binary.copy(<<255>>, 25_000_001),
               "width_px" => 25_000_001,
               "height_px" => 1,
               "placed_w_in" => 1.0,
               "placed_h_in" => 1.0
             })

    assert msg =~ "cap"
  end

  test "scan accepts integral float dimensions from JSON callers (F-27)" do
    register_title!("floatdim-title")
    design = design!("floatdim-title", %{})

    assert {:ok, %{"scan" => scan}} =
             Books.colouring_assemble(%{
               "action" => "scan",
               "asset_id" => design,
               "raster_base64" => Base.encode64(clean_raster()),
               "width_px" => 300.0,
               "height_px" => 300.0,
               "placed_w_in" => 1.0,
               "placed_h_in" => 1.0
             })

    assert scan["dpi_pass"] == true
  end

  test "replay folds asset snapshot rows by seq, not by row order (F-43/F-50)" do
    rows = %{
      "asset_rows" => [
        [
          "a7",
          "t7",
          "line_art",
          "commissioned",
          "assigned",
          false,
          "passed",
          nil,
          nil,
          2550,
          3300,
          8.5,
          11.0,
          nil,
          7
        ],
        [
          "a7",
          "t7",
          "line_art",
          "commissioned",
          "assigned",
          false,
          "flagged",
          nil,
          nil,
          100,
          100,
          1.0,
          1.0,
          nil,
          3
        ],
        [
          "a7",
          "t7",
          "line_art",
          "commissioned",
          "assigned",
          false,
          "rejected",
          nil,
          nil,
          100,
          100,
          1.0,
          1.0,
          nil,
          nil
        ]
      ],
      "render_rows" => []
    }

    state = Store.build_state_from_replay(rows)
    # Highest seq (7, "passed") wins even though it arrives first.
    assert state.assets["a7"]["qa_state"] == "passed"
    assert state.assets["a7"]["width_px"] == 2550
  end

  test "a revision that omits fields keeps the existing set's values (F-34/F-46)" do
    register_title!("keep-title")
    designs = designs!("keep-title", 12)

    assert {:ok, %{"set" => _}} =
             Books.colouring_assemble(%{
               "action" => "create_set",
               "set_id" => "keep-set",
               "title_id" => "keep-title",
               "title" => "Keep Me",
               "designs" => designs,
               "niche" => @kids_niche,
               "price_usd" => 11.99
             })

    assert {:ok, %{"set" => revised}} =
             Books.colouring_assemble(%{
               "action" => "revise_set",
               "set_id" => "keep-set",
               "title_id" => "keep-title",
               "revision_note" => "note only"
             })

    assert revised["version"] == 2
    assert revised["price_usd"] == 11.99
    assert revised["title"] == "Keep Me"
    assert revised["designs"] == designs
    assert revised["niche"] == @kids_niche
  end

  test "replay rebuilds asset geometry and carries the event seq forward (F-6/F-7)" do
    rows = %{
      "title_payloads" => [],
      "order_payloads" => [],
      "set_payloads" => [],
      "qa_payloads" => [],
      "max_event_seq" => 41,
      "asset_rows" => [
        [
          "a9",
          "t9",
          "line_art",
          "commissioned",
          "assigned",
          false,
          "passed",
          nil,
          nil,
          2550,
          3300,
          8.5,
          11.0,
          "style-1"
        ]
      ],
      "render_rows" => []
    }

    state = Store.build_state_from_replay(rows)
    assert state.assets["a9"]["width_px"] == 2550
    assert state.assets["a9"]["placed_h_in"] == 11.0
    assert state.assets["a9"]["style_ref"] == "style-1"
    assert state.seq == 41
  end
end
