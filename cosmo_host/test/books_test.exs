defmodule CosmoHost.BooksTest do
  @moduledoc """
  Books W3 — the personalisation engine + print-ready composer:
  the 15 `book_*` tools registered at DESIGN §7's exact count, the
  §2.2 structural-personalisation rule (letter-quest variation and
  the string-swap refusal), the §4 asset-ingest refusals, the §6
  compliance guards, and the W3 exit evidence: one sample title
  rendered end-to-end in paper mode — a personalised proof passing
  preflight under `bookvault_au_pb_85x85` and the same source's
  catalogue edition passing under `kdp_premium_85x85`.
  """
  use ExUnit.Case, async: false

  alias CosmoHost.Books
  alias CosmoHost.Books.Store
  alias CosmoHost.KeptTools

  @tools ~w(book_title_register book_title_get book_asset_ingest book_asset_list
            book_profile_list book_render_personalised book_render_catalogue
            book_preflight_get book_colouring_assemble book_order_intake
            book_order_get book_fulfil_plan book_fulfil_submit
            book_catalogue_sync book_status)

  @reads ~w(book_title_get book_asset_list book_profile_list
            book_preflight_get book_order_get book_status)

  setup do
    :ok = Store.reset()
    :ok
  end

  # The sample letter-quest source: pools of ≥3 variants for every
  # letter of both the sample name (AVA) and the catalogue hero
  # (Milo), an opening page, and a journey pool.
  defp letter_pools do
    Map.new(~w(A V M I L O), fn letter ->
      {letter, ["#{letter}-alpha", "#{letter}-bravo", "#{letter}-charlie"]}
    end)
  end

  defp sample_source do
    %{
      "format_class" => "letter_quest",
      "age_band" => "4-6",
      "page_target" => 28,
      "catalogue_hero" => "Milo",
      "variation_threshold" => 0.3,
      "slot_schema" => ["child_name", "avatar_variant", "dedication"],
      "pages" => [
        %{"kind" => "opening", "text" => "{child_name} and the Letter Quest", "scene" => "cover"},
        %{
          "kind" => "opening",
          "text" => "For {child_name}, with love. {dedication}",
          "scene" => "dedication"
        }
      ],
      "letter_scenes" => letter_pools(),
      "journey_scenes" => ["river-crossing", "pine-forest", "stone-bridge", "moon-meadow"]
    }
  end

  defp register_sample! do
    {:ok, title} =
      Books.title_register(%{"title_id" => "letter-quest-one", "story_source" => sample_source()})

    title
  end

  test "the 15 book_* tools are served, at the design's exact posture counts" do
    for tool <- @tools do
      assert tool in KeptTools.tools(), "#{tool} must be served"
    end

    assert Books.tools() |> length() == 15
    assert Books.read_tools() |> length() == 6

    for tool <- @reads do
      assert tool in KeptTools.read_tools(), "#{tool} must be a read tool"
    end

    assert "book_fulfil_submit" in KeptTools.approval_required_tools()
    # Roster arithmetic at Books landing: 53 + 15 book_* + 6 lsp_* = 74;
    # +1 since for the sys_lsp_diagnostics alias (Wave 5 remainder).
    assert length(KeptTools.tools()) == 134
  end

  test "title registration validates the age-band page budget" do
    source = %{sample_source() | "page_target" => 40}

    assert {:error, msg} =
             Books.title_register(%{"title_id" => "too-long", "story_source" => source})

    assert msg =~ "outside the 4-6 budget"
  end

  test "title registration refuses a letter pool with fewer than 3 variants" do
    source = put_in(sample_source(), ["letter_scenes", "A"], ["only-one"])

    assert {:error, msg} =
             Books.title_register(%{"title_id" => "thin-pool", "story_source" => source})

    assert msg =~ "≥3 variants"
  end

  test "asset ingest refuses missing rights basis, licensed characters and stock without resale rights" do
    register_sample!()

    assert {:error, msg} =
             Books.asset_ingest(%{
               "title_id" => "letter-quest-one",
               "kind" => "scene",
               "origin" => "commissioned"
             })

    assert msg =~ "rights_basis is required"

    assert {:error, msg} =
             Books.asset_ingest(%{
               "title_id" => "letter-quest-one",
               "kind" => "scene",
               "origin" => "licensed",
               "rights_basis" => "Bluey character art, no paperwork"
             })

    assert msg =~ "no licensed characters, ever"

    assert {:error, msg} =
             Books.asset_ingest(%{
               "title_id" => "letter-quest-one",
               "kind" => "line_art",
               "origin" => "licensed",
               "rights_basis" => "stock pack download"
             })

    assert msg =~ "stock packs are inadmissible"

    assert {:ok, asset} =
             Books.asset_ingest(%{
               "title_id" => "letter-quest-one",
               "kind" => "scene",
               "origin" => "ai_generated",
               "rights_basis" => "generated in-house, all rights held",
               "qa_state" => "passed"
             })

    assert asset["disclosure_flag"] == true
  end

  test "W3 exit evidence: sample title renders end-to-end in paper mode under both profiles" do
    register_sample!()

    # Personalised proof under the BookVault AU profile.
    assert {:ok, personalised} =
             Books.render_personalised(%{
               "title_id" => "letter-quest-one",
               "personalisation" => %{
                 "child_name" => "Ava",
                 "avatar_variant" => "ava-variant-1",
                 "dedication" => "For Ava"
               },
               "profile_id" => "bookvault_au_pb_85x85"
             })

    render = personalised["render"]
    assert render["state"] == "landed"
    assert render["preflight"]["ok"] == true
    assert render["page_count"] == 28
    assert render["pdf_ref"] =~ "sha256:"
    assert personalised["variation_distance"] >= 0.3

    # The same source's catalogue edition under the KDP premium profile.
    assert {:ok, pack} = Books.render_catalogue(%{"title_id" => "letter-quest-one"})
    catalogue = pack["render"]
    assert catalogue["state"] == "landed"
    assert catalogue["preflight"]["ok"] == true
    assert catalogue["page_count"] == 28
    assert pack["metadata_sheet"]["disclosure"]["disclosure_required"] == false

    # The two interiors are materially different books.
    assert render["variation_fingerprint"] != catalogue["variation_fingerprint"]

    # Preflight is readable back by render id.
    assert {:ok, verdict} = Books.preflight_get(%{"render_id" => render["render_id"]})
    assert verdict["preflight"]["ok"] == true
  end

  test "different names produce materially different letter-quest interiors" do
    register_sample!()

    {:ok, ava} =
      Books.render_personalised(%{
        "title_id" => "letter-quest-one",
        "personalisation" => %{"child_name" => "Ava", "avatar_variant" => "v1"}
      })

    {:ok, milo} =
      Books.render_personalised(%{
        "title_id" => "letter-quest-one",
        "personalisation" => %{"child_name" => "Milo", "avatar_variant" => "v1"}
      })

    assert ava["render"]["variation_fingerprint"] != milo["render"]["variation_fingerprint"]
  end

  test "string-swap personalisation is refused: bedtime with single-variant axes" do
    source = %{
      "format_class" => "bedtime",
      "age_band" => "4-6",
      "page_target" => 24,
      "catalogue_hero" => "Milo",
      "catalogue_avatar" => "catalogue-default",
      "variation_threshold" => 0.3,
      "pages" => [
        %{"text" => "{child_name} goes to bed.", "scene" => "room", "axis" => "setting"},
        %{"text" => "{child_name} dreams.", "scene" => "dream", "axis" => "companion"}
      ],
      "setting_pool" => ["only-room"],
      "companion_pool" => ["only-cat"]
    }

    {:ok, _} = Books.title_register(%{"title_id" => "bedtime-one", "story_source" => source})

    assert {:error, msg} =
             Books.render_personalised(%{
               "title_id" => "bedtime-one",
               "personalisation" => %{
                 "child_name" => "Ava",
                 "avatar_variant" => "catalogue-default",
                 "dedication" => ""
               }
             })

    assert msg =~ "variation_too_shallow"
  end

  test "catalogue duplicate-content guard refuses an identical second catalogue edition" do
    register_sample!()
    assert {:ok, _pack} = Books.render_catalogue(%{"title_id" => "letter-quest-one"})
    assert {:error, msg} = Books.render_catalogue(%{"title_id" => "letter-quest-one"})
    assert msg =~ "duplicate-content guard"
  end

  test "order intake renders, fulfil plan manifests, submit refuses at each gate" do
    register_sample!()

    assert {:ok, intake} =
             Books.order_intake(%{
               "title_id" => "letter-quest-one",
               "personalisation" => %{"child_name" => "Ava", "avatar_variant" => "v1"}
             })

    order = intake["order"]
    assert order["fulfil_state"] == "rendered"
    assert order["returns_copy"] =~ "Australian Consumer Law"

    assert {:ok, manifest} = Books.fulfil_plan(%{"order_id" => order["order_id"]})
    assert manifest["partner"] == "bookvault"
    assert manifest["cost_basis"] =~ "assumed"

    # Gate 1: no approval in args (the host's approval gate fires first).
    assert {:error, msg} = KeptTools.run("book_fulfil_submit", %{"order_id" => order["order_id"]})
    assert msg["error"] =~ "approval_required"

    # Gate 2: approved, but paper mode refuses naming the W5 Decision.
    assert {:error, msg} =
             Books.fulfil_submit(%{"order_id" => order["order_id"], "approved" => true})

    assert msg =~ "paper_mode"
    assert msg =~ "W5"
  end

  test "colouring assembly builds a spec book and refuses niche-less sets" do
    {:ok, _} =
      Books.title_register(%{
        "title_id" => "dino-colouring",
        "story_source" => %{
          "format_class" => "fixed_story",
          "age_band" => "4-6",
          "page_target" => 24,
          "pages" => [%{"text" => "Dino Colouring", "scene" => "cover"}]
        }
      })

    designs =
      for _i <- 1..12 do
        {:ok, asset} =
          Books.asset_ingest(%{
            "title_id" => "dino-colouring",
            "kind" => "line_art",
            "origin" => "commissioned",
            "rights_basis" => "commissioned from the studio illustrator, copyright assigned",
            "qa_state" => "passed"
          })

        asset["asset_id"]
      end

    assert {:error, msg} =
             Books.colouring_assemble(%{
               "set_id" => "dino-set-noniche",
               "title_id" => "dino-colouring",
               "designs" => designs,
               "niche" => %{"theme" => "dinosaurs"}
             })

    assert msg =~ "niche"

    assert {:ok, report} =
             Books.colouring_assemble(%{
               "set_id" => "dino-set-1",
               "title_id" => "dino-colouring",
               "title" => "Dinosaurs, bold and easy",
               "designs" => designs,
               "niche" => %{
                 "theme" => "dinosaurs",
                 "age_band" => "4-8",
                 "difficulty" => "bold_easy",
                 "line" => "kids"
               }
             })

    # 12 designs on rectos + blank versos + title/copyright/test pages.
    assert report["page_count"] == 27
    assert report["preflight"]["ok"] == true
    assert report["state"] == "landed"
  end

  test "catalogue sync records an honest pending projection while the sibling surface is unserved" do
    register_sample!()

    assert {:ok, projection} = Books.catalogue_sync(%{"title_id" => "letter-quest-one"})

    # The Storefront tools are served, but their vocabulary has no format or
    # personalisation facet yet, so the projection waits.
    assert "store_candidate_add" in KeptTools.tools()
    assert projection["state"] == "sibling_surface_pending"
    assert "picture_book" in projection["vocabulary_requests"]["format"]
  end

  test "book_status reports mode, profile verification and the open W5 gates" do
    assert {:ok, status} = Books.status(%{})
    assert status["mode"] == "paper"
    assert status["tools"] == 15
    assert status["pod_credentials"] =~ "absent"
    assert "w5_pod_partner_credentials" in status["open_gates"]

    kdp = Enum.find(status["profiles"], &(&1["profile_id"] == "kdp_premium_85x85"))
    assert kdp["verified_against"] =~ "re-verified"
    bookvault = Enum.find(status["profiles"], &(&1["profile_id"] == "bookvault_au_pb_85x85"))
    assert bookvault["verified_against"] =~ "assumed"
  end

  test "personalisation payload validation: bad names and IP dedications refused" do
    register_sample!()

    assert {:error, msg} =
             Books.render_personalised(%{
               "title_id" => "letter-quest-one",
               "personalisation" => %{"child_name" => "Ava123"}
             })

    assert msg =~ "child_name"

    assert {:error, msg} =
             Books.render_personalised(%{
               "title_id" => "letter-quest-one",
               "personalisation" => %{
                 "child_name" => "Ava",
                 "dedication" => "with Bluey and friends"
               }
             })

    assert msg =~ "third-party IP"
  end

  test "review fixes: a held render cannot be planned for fulfilment" do
    # A two-page bedtime book passes the §2.2 variation rule (real
    # scene pools) but fails every profile's 24-page floor at
    # preflight, so its render is held — and a held render must not
    # be laundered into a fulfilment plan.
    source = %{
      "format_class" => "bedtime",
      "age_band" => "4-6",
      "page_target" => 24,
      "catalogue_hero" => "Milo",
      "catalogue_avatar" => "catalogue-default",
      "variation_threshold" => 0.3,
      "pages" => [
        %{"text" => "{child_name} goes to bed.", "scene" => "room", "axis" => "setting"},
        %{"text" => "{child_name} dreams.", "scene" => "dream", "axis" => "companion"}
      ],
      "setting_pool" => ["room-a", "room-b", "room-c"],
      "companion_pool" => ["cat-a", "cat-b", "cat-c"]
    }

    {:ok, _} = Books.title_register(%{"title_id" => "bedtime-held", "story_source" => source})

    {:ok, intake} =
      Books.order_intake(%{
        "title_id" => "bedtime-held",
        "personalisation" => %{"child_name" => "Ava", "avatar_variant" => "ava-variant-1"}
      })

    assert intake["order"]["fulfil_state"] == "preflight_failed"

    assert {:error, msg} = Books.fulfil_plan(%{"order_id" => intake["order"]["order_id"]})
    assert msg =~ "held"
  end

  test "review fixes: the order list never carries personalisation payloads" do
    register_sample!()

    {:ok, _intake} =
      Books.order_intake(%{
        "title_id" => "letter-quest-one",
        "personalisation" => %{
          "child_name" => "Ava",
          "avatar_variant" => "ava-variant-1",
          "dedication" => "For Ava"
        }
      })

    {:ok, %{"orders" => orders}} = Books.order_get(%{})
    assert orders != []

    for order <- orders do
      refute Map.has_key?(order["personalisation"], "child_name")
      refute Map.has_key?(order["personalisation"], "dedication")
      assert order["personalisation"]["child_name_present"] == true
    end
  end

  test "review fixes: a non-binary child_name is a validation error, not a crash" do
    register_sample!()

    assert {:error, msg} =
             Books.render_personalised(%{
               "title_id" => "letter-quest-one",
               "personalisation" => %{"child_name" => 123}
             })

    assert msg =~ "child_name is required"
  end

  test "review fixes: negated licence and resale phrases never satisfy the rights checks" do
    register_sample!()

    # "unlicensed" contains "licence" — it records the opposite.
    assert {:error, msg} =
             Books.asset_ingest(%{
               "title_id" => "letter-quest-one",
               "kind" => "scene",
               "origin" => "licensed",
               "rights_basis" => "unlicensed Bluey art, drawn in-house",
               "file_ref" => "asset://neg-1"
             })

    assert msg =~ "no licensed characters"

    # "no resale end-products permitted" contains the grant phrase.
    assert {:error, msg} =
             Books.asset_ingest(%{
               "title_id" => "letter-quest-one",
               "kind" => "scene",
               "origin" => "licensed",
               "rights_basis" => "stock pack — no resale end-products permitted",
               "file_ref" => "asset://neg-2"
             })

    assert msg =~ "stock packs are inadmissible"
  end

  test "review fixes: metadata scan recurses into nested maps and survives odd shapes" do
    register_sample!()

    assert {:error, msg} =
             Books.render_catalogue(%{
               "title_id" => "letter-quest-one",
               "metadata" => %{
                 "title" => "Ava and the Letter Quest",
                 "age_band" => "4-6",
                 "translations" => %{"fr" => "avec Bluey"}
               }
             })

    assert msg =~ "blocklist"

    assert {:error, msg} =
             Books.render_catalogue(%{
               "title_id" => "letter-quest-one",
               "metadata" => "not-a-map"
             })

    assert msg =~ "metadata must be a map"
  end

  test "review fixes: an innocent word containing a blocklist substring is not refused" do
    register_sample!()

    assert {:ok, _pack} =
             Books.render_catalogue(%{
               "title_id" => "letter-quest-one",
               "metadata" => %{
                 "title" => "A Marvellous Letter Quest",
                 "age_band" => "4-6",
                 "keywords" => ["marvellous", "letters"]
               }
             })
  end

  test "review fixes: a colouring niche line outside kids/adults is refused" do
    assert {:error, msg} =
             Books.colouring_assemble(%{
               "set_id" => "set-bad-line",
               "title_id" => "colouring-one",
               "designs" => [],
               "niche" => %{
                 "theme" => "ocean",
                 "age_band" => "4-8",
                 "difficulty" => "easy",
                 "line" => "teen"
               }
             })

    assert msg =~ "line"
  end
end
