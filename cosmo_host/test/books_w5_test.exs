defmodule CosmoHost.BooksW5Test do
  @moduledoc """
  Books W5 — catalogue + orders to the boundary (DESIGN §10-W5):

    * composed PDF bytes are persisted content-addressed and
      retrievable by `pdf_ref`, hash-verified (the runtime-proven
      W3 gap: renders persisted only ref + size, bytes dropped);
    * `book_fulfil_plan` verifies the print file it references
      and refuses to plan against bytes the toolset no longer
      holds;
    * the KDP publishing pack is emitted from the persisted
      bytes — interior + cover + metadata sheet carrying the §6
      compliance run — and written to the artefact directory
      when one is configured;
    * `book_catalogue_sync` runs the §6 compliance profile and
      degrades honestly (pending projection, never a crash)
      while the sibling vocabulary lacks the requested facets
      and the `own_catalogue` source lane;
    * `book_fulfil_submit`'s refusal gates still hold.
  """
  use ExUnit.Case, async: false

  alias CosmoHost.Books
  alias CosmoHost.Books.{Artefacts, Store}

  setup do
    :ok = Store.reset()
    :ok
  end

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

  defp render_ava! do
    {:ok, personalised} =
      Books.render_personalised(%{
        "title_id" => "letter-quest-one",
        "personalisation" => %{
          "child_name" => "Ava",
          "avatar_variant" => "ava-variant-1",
          "dedication" => "For Ava"
        },
        "profile_id" => "bookvault_au_pb_85x85"
      })

    personalised["render"]
  end

  describe "artefact persistence" do
    test "persist/fetch round-trips bytes under their content address, hash-verified" do
      bytes = "%PDF-w5-round-trip"
      assert {:ok, record} = Artefacts.persist(bytes)
      assert record["ref"] == Store.content_ref(bytes)
      assert record["verified"] == true
      assert {:ok, ^bytes} = Artefacts.fetch(record["ref"])
      assert Artefacts.held?(record["ref"])
    end

    test "fetch refuses an unknown ref, an invalid ref, and names the failure" do
      missing = Store.content_ref("never persisted")
      assert {:error, reason} = Artefacts.fetch(missing)
      assert reason =~ "artefact_missing"
      refute Artefacts.held?(missing)

      assert {:error, reason} = Artefacts.fetch("../etc/passwd")
      assert reason =~ "invalid_ref"
    end

    test "disk write-through: bytes land at the content-address path and survive store reset" do
      dir =
        Path.join(System.tmp_dir!(), "books-w5-artefacts-#{System.unique_integer([:positive])}")

      System.put_env("BOOKS_ARTEFACT_DIR", dir)

      on_exit(fn ->
        System.delete_env("BOOKS_ARTEFACT_DIR")
        File.rm_rf(dir)
      end)

      bytes = "%PDF-w5-disk"
      assert {:ok, record} = Artefacts.persist(bytes)

      assert record["path"] ==
               Path.join(dir, "#{String.trim_leading(record["ref"], "sha256:")}.pdf")

      assert File.read!(record["path"]) == bytes

      # A restarted session (store reset) still retrieves the
      # bytes from the write-through, hash-verified.
      :ok = Store.reset()
      assert {:ok, ^bytes} = Artefacts.fetch(record["ref"])
    end

    test "a corrupt file at the content address is repaired on re-persist and never served" do
      dir = Path.join(System.tmp_dir!(), "books-w5-corrupt-#{System.unique_integer([:positive])}")
      System.put_env("BOOKS_ARTEFACT_DIR", dir)

      on_exit(fn ->
        System.delete_env("BOOKS_ARTEFACT_DIR")
        File.rm_rf(dir)
      end)

      bytes = "%PDF-w5-genuine"
      {:ok, record} = Artefacts.persist(bytes)
      File.write!(record["path"], "%PDF-tampered")

      # The tampered bytes do not hash to the ref: never served.
      :ok = Store.reset()
      assert {:error, reason} = Artefacts.fetch(record["ref"])
      assert reason =~ "artefact_integrity"

      # Re-persisting the genuine bytes repairs the file.
      assert {:ok, repaired} = Artefacts.persist(bytes)
      assert repaired["repaired"] == true
      assert File.read!(record["path"]) == bytes
    end
  end

  describe "renders + fulfilment boundary" do
    test "a personalised render's bytes are retrievable by pdf_ref and the plan verifies them" do
      register_sample!()
      render = render_ava!()
      assert render["pdf_persisted"] == true

      assert {:ok, bytes} = Artefacts.fetch(render["pdf_ref"])
      assert byte_size(bytes) == render["pdf_bytes"]
      assert Store.content_ref(bytes) == render["pdf_ref"]

      {:ok, intake} =
        Books.order_intake(%{
          "title_id" => "letter-quest-one",
          "personalisation" => %{"child_name" => "Ava", "avatar_variant" => "v1"}
        })

      assert {:ok, manifest} = Books.fulfil_plan(%{"order_id" => intake["order"]["order_id"]})
      {:ok, order_render} = Store.get_render(intake["order"]["render_id"])
      assert manifest["file_ref"] == order_render["pdf_ref"]
      assert manifest["file_bytes"] == order_render["pdf_bytes"]
      assert manifest["file_verified"] == true
      assert manifest["file_bytes"] > 0
      assert manifest["state"] == "plan_made"
    end

    test "fulfil_plan refuses when the render's bytes are not held" do
      register_sample!()

      ghost_render = %{
        "render_id" => "render-ghost",
        "title_id" => "letter-quest-one",
        "edition_class" => "personalised",
        "order_id" => "order-ghost",
        "profile_id" => "bookvault_au_pb_85x85",
        "profile_version" => 1,
        "variation_fingerprint" => "ghost",
        "pdf_ref" => Store.content_ref("bytes that were never persisted"),
        "preflight" => %{"ok" => true},
        "state" => "landed"
      }

      :ok = Store.put_render(ghost_render)

      :ok =
        Store.put_order(%{
          "order_id" => "order-ghost",
          "node_id" => "node-ghost",
          "title_id" => "letter-quest-one",
          "channel" => "own_checkout",
          "personalisation" => %{"child_name" => "Ava"},
          "render_id" => "render-ghost",
          "fulfil_state" => "rendered",
          "partner" => nil,
          "partner_ref" => nil,
          "last_event" => "intaken"
        })

      assert {:error, reason} = Books.fulfil_plan(%{"order_id" => "order-ghost"})
      assert reason =~ "cannot plan fulfilment"
      assert reason =~ "artefact_missing"
    end

    test "order states run intaken → rendered → plan_made and submit still refuses at both gates" do
      register_sample!()

      {:ok, intake} =
        Books.order_intake(%{
          "title_id" => "letter-quest-one",
          "personalisation" => %{"child_name" => "Ava", "avatar_variant" => "v1"}
        })

      order = intake["order"]
      assert order["last_event"] == "intaken"
      assert order["fulfil_state"] == "rendered"
      assert order["returns_copy"] =~ "Australian Consumer Law"
      refute order["returns_copy"] =~ "no refunds"

      {:ok, _manifest} = Books.fulfil_plan(%{"order_id" => order["order_id"]})
      {:ok, planned} = Books.order_get(%{"order_id" => order["order_id"]})
      assert planned["fulfil_state"] == "plan_made"
      assert planned["last_event"] == "plan_made"

      assert {:error, msg} = Books.fulfil_submit(%{"order_id" => order["order_id"]})
      assert msg =~ "approval_required"

      assert {:error, msg} =
               Books.fulfil_submit(%{"order_id" => order["order_id"], "approved" => true})

      assert msg =~ "paper_mode"
    end
  end

  describe "KDP publishing pack" do
    test "pack is emitted from persisted bytes with cover, disclosure sheet and compliance run" do
      register_sample!()

      {:ok, _asset} =
        Books.asset_ingest(%{
          "title_id" => "letter-quest-one",
          "kind" => "scene",
          "origin" => "ai_generated",
          "rights_basis" => "generated in-house, all rights held",
          "qa_state" => "passed"
        })

      assert {:ok, pack} =
               Books.render_catalogue(%{
                 "title_id" => "letter-quest-one",
                 "metadata" => %{
                   "title" => "Milo and the Letter Quest",
                   "age_band" => "4-6",
                   "keywords" => ["letter quest", "personalised alphabet adventure"]
                 }
               })

      interior = pack["interior_pdf"]
      assert interior["verified"] == true
      assert interior["file_ref"] == pack["render"]["pdf_ref"]
      assert {:ok, interior_bytes} = Artefacts.fetch(interior["file_ref"])
      assert byte_size(interior_bytes) == interior["bytes"]

      cover = pack["cover_pdf"]
      assert cover["file_ref"] =~ "sha256:"
      assert {:ok, _cover_bytes} = Artefacts.fetch(cover["file_ref"])
      assert cover["note"] =~ "manual checklist step"

      sheet = pack["metadata_sheet"]
      assert sheet["disclosure"]["ai_generated_content"] == true
      assert sheet["disclosure"]["disclosure_required"] == true
      assert sheet["keywords"] == ["letter quest", "personalised alphabet adventure"]

      compliance = pack["compliance"]
      assert compliance["profile"] == "books"
      assert compliance["status"] == "pass"
      assert compliance["metadata_scan"]["status"] == "pass"
      assert compliance["reading_age"]["status"] == "pass"
      assert pack["checklist"] != []
    end

    test "pack files are written under the artefact directory when configured" do
      dir = Path.join(System.tmp_dir!(), "books-w5-pack-#{System.unique_integer([:positive])}")
      System.put_env("BOOKS_ARTEFACT_DIR", dir)

      on_exit(fn ->
        System.delete_env("BOOKS_ARTEFACT_DIR")
        File.rm_rf(dir)
      end)

      register_sample!()
      assert {:ok, pack} = Books.render_catalogue(%{"title_id" => "letter-quest-one"})

      files = pack["pack_files"]
      assert files["written"] == true

      interior_path = files["paths"]["interior.pdf"]
      assert File.read!(interior_path) |> Store.content_ref() == pack["render"]["pdf_ref"]
      assert File.exists?(files["paths"]["cover.pdf"])
      assert File.read!(files["paths"]["metadata_sheet.json"]) =~ "disclosure"
      assert File.read!(files["paths"]["checklist.txt"]) =~ "KDP"
    end
  end

  describe "catalogue sync" do
    test "sync runs the books compliance profile and degrades to an honest pending projection" do
      register_sample!()

      assert {:ok, projection} = Books.catalogue_sync(%{"title_id" => "letter-quest-one"})
      assert projection["state"] == "sibling_surface_pending"
      assert projection["reason"] =~ "recorded, not faked"

      requests = projection["vocabulary_requests"]

      assert requests["format"] == [
               "picture_book",
               "colouring_kids",
               "colouring_adult",
               "hardcover_gift"
             ]

      assert requests["personalisation"] == [
               "name_in_text",
               "letter_quest",
               "avatar",
               "dedication",
               "fixed_hero"
             ]

      assert requests["source_lane"] == ["own_catalogue"]

      compliance = projection["compliance"]
      assert compliance["profile"] == "books"
      assert compliance["status"] == "pass"
      assert compliance["metadata_scan"]["status"] == "pass"
      assert compliance["disclosure"]["disclosure_required"] == false
      assert compliance["reading_age"]["status"] == "pass"

      # The exact calls the projection will make ride in the record.
      tools = Enum.map(projection["calls"], & &1["tool"])
      assert "store_candidate_add" in tools
      assert "store_tags_set" in tools
      assert "store_compliance_check" in tools
    end

    test "sync compliance run refuses on a blocklisted metadata term" do
      register_sample!()

      assert {:ok, projection} =
               Books.catalogue_sync(%{
                 "title_id" => "letter-quest-one",
                 "metadata" => %{"title" => "A Bluey Adventure", "age_band" => "4-6"}
               })

      assert projection["compliance"]["status"] == "refused"
      assert projection["compliance"]["metadata_scan"]["hits"] == ["bluey"]
    end

    test "sync of an unknown title is a structured error" do
      assert {:error, msg} = Books.catalogue_sync(%{"title_id" => "nope"})
      assert msg =~ "unknown title"
    end
  end

  test "the session artefact cache is bounded: the oldest bytes are evicted past the cap" do
    refs =
      for i <- 1..129 do
        {:ok, record} = Artefacts.persist("%PDF-eviction-#{i}")
        record["ref"]
      end

    # The first artefact was evicted from the session cache and
    # no disk write-through is configured in this test: the fetch
    # reports it missing honestly instead of the host growing
    # without bound (review F-5).
    assert {:error, reason} = Artefacts.fetch(hd(refs))
    assert reason =~ "artefact_missing"
    assert {:ok, _} = Artefacts.fetch(List.last(refs))
  end

  test "Pack.build refuses a pack over a refused compliance profile (review F-1)" do
    register_sample!()
    render = render_ava!()
    {:ok, title} = Store.get_title("letter-quest-one")

    assert {:error, reason} =
             CosmoHost.Books.Pack.build(title, render, %{
               "metadata" => %{"title" => "A Bluey Adventure", "age_band" => "4-6"}
             })

    assert reason =~ "compliance profile refused the publishing pack"
  end

  test "book_status reports persisted artefacts" do
    register_sample!()
    _render = render_ava!()

    assert {:ok, status} = Books.status(%{})
    assert status["store"]["artefacts"] >= 1
    assert status["store"]["artefact_bytes"] > 0
  end
end
