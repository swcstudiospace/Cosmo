defmodule CosmoHost.BooksW6Test do
  @moduledoc """
  Books W6 — the §1.2 hard rule on the story render path
  (W3 workflow proof, observation 3): an asset that *enters* a
  story render — declared at ingest via `scene_id`, the scene
  (or avatar variant) it provides art for — must carry
  `qa_state == "passed"` and a rights basis, or every story
  render entry point refuses: personalised render, catalogue
  render, and order intake. Superseded assets no longer enter;
  unbound registry records (no `scene_id`) do not enter and do
  not block (the W5 posture).
  """
  use ExUnit.Case, async: false

  alias CosmoHost.Books
  alias CosmoHost.Books.Store

  setup do
    :ok = Store.reset()
    :ok
  end

  # A bedtime source whose authored pages name their scenes
  # directly (no pool axes), so the entering scene set is exact.
  defp bedtime_source do
    %{
      "format_class" => "bedtime",
      "age_band" => "4-6",
      "page_target" => 24,
      "catalogue_hero" => "Milo",
      "catalogue_avatar" => "catalogue-default",
      "variation_threshold" => 0.2,
      "slot_schema" => ["child_name", "avatar_variant", "dedication"],
      "pages" => [
        %{"text" => "{child_name} and the Quiet Moon", "scene" => "cover"},
        %{"text" => "For {child_name}. {dedication}", "scene" => "dedication"},
        %{"text" => "{child_name} brushes their teeth.", "scene" => "bathroom"},
        %{"text" => "{child_name} climbs into bed.", "scene" => "room"},
        %{"text" => "{child_name} dreams of the sea.", "scene" => "dream"}
      ],
      "setting_pool" => ["room"],
      "companion_pool" => ["cat"]
    }
  end

  defp register! do
    {:ok, _} =
      Books.title_register(%{"title_id" => "bedtime-w6", "story_source" => bedtime_source()})
  end

  defp ingest_scene!(scene_id, qa_state, extra \\ %{}) do
    Books.asset_ingest(
      Map.merge(
        %{
          "title_id" => "bedtime-w6",
          "kind" => "scene",
          "origin" => "commissioned",
          "rights_basis" => "commissioned from the studio illustrator, copyright assigned",
          "qa_state" => qa_state,
          "scene_id" => scene_id
        },
        extra
      )
    )
  end

  defp render_ava do
    Books.render_personalised(%{
      "title_id" => "bedtime-w6",
      "personalisation" => %{
        "child_name" => "Ava",
        "avatar_variant" => "ava-variant-1",
        "dedication" => "For Ava"
      }
    })
  end

  test "a pending asset bound to an entering scene refuses the personalised render (§1.2)" do
    register!()
    assert {:ok, _} = ingest_scene!("room", "pending")

    assert {:error, msg} = render_ava()
    assert msg =~ "§1.2"
    assert msg =~ "room"
    assert Store.list_renders() == []
  end

  test "a passed asset bound to an entering scene lets the render proceed" do
    register!()
    assert {:ok, _} = ingest_scene!("room", "passed")
    assert {:ok, personalised} = render_ava()
    assert personalised["render"]["state"] in ["landed", "held"]
  end

  test "superseding a pending bound asset with a passed one unblocks the render" do
    register!()
    assert {:ok, pending} = ingest_scene!("room", "pending")
    assert {:error, _} = render_ava()

    assert {:ok, _} =
             ingest_scene!("room", "passed", %{"supersedes_id" => pending["asset_id"]})

    assert {:ok, _} = render_ava()
  end

  test "a pending avatar layer bound to the render's variant refuses the render" do
    register!()

    assert {:ok, _} =
             Books.asset_ingest(%{
               "title_id" => "bedtime-w6",
               "kind" => "avatar_layer",
               "origin" => "commissioned",
               "rights_basis" => "commissioned from the studio illustrator, copyright assigned",
               "qa_state" => "pending",
               "scene_id" => "ava-variant-1"
             })

    assert {:error, msg} = render_ava()
    assert msg =~ "§1.2"
    assert msg =~ "ava-variant-1"
  end

  test "an unbound pending asset does not block the render (W5 posture preserved)" do
    register!()

    assert {:ok, _} =
             Books.asset_ingest(%{
               "title_id" => "bedtime-w6",
               "kind" => "scene",
               "origin" => "ai_generated",
               "rights_basis" => "generated in-house, all rights held",
               "qa_state" => "pending"
             })

    assert {:ok, _} = render_ava()
  end

  test "a bound asset with a missing rights basis refuses, even when qa passed (registry-level row)" do
    register!()

    # Ingest refuses a missing rights basis, so this row can only
    # exist via replay/legacy state — the gate is the second line
    # of §1.2 defence and must still refuse it.
    :ok =
      Store.put_asset(%{
        "asset_id" => "asset-legacy-norights",
        "title_id" => "bedtime-w6",
        "kind" => "scene",
        "origin" => "commissioned",
        "rights_basis" => nil,
        "qa_state" => "passed",
        "scene_id" => "room",
        "file_ref" => "asset://room-v1",
        "supersedes_id" => nil,
        "disclosure_flag" => false
      })

    assert {:error, msg} = render_ava()
    assert msg =~ "§1.2"
    assert msg =~ "rights_basis MISSING"
  end

  test "the gate binds order intake and the catalogue render too" do
    register!()
    assert {:ok, _} = ingest_scene!("room", "pending")

    assert {:error, msg} =
             Books.order_intake(%{
               "title_id" => "bedtime-w6",
               "personalisation" => %{
                 "child_name" => "Ava",
                 "avatar_variant" => "ava-variant-1",
                 "dedication" => "For Ava"
               }
             })

    assert msg =~ "§1.2"

    assert {:error, msg} = Books.render_catalogue(%{"title_id" => "bedtime-w6"})
    assert msg =~ "§1.2"
    assert Store.list_renders() == []
    assert Store.list_orders() == []
  end

  test "ingest refuses a non-string scene_id" do
    register!()

    assert {:error, msg} =
             Books.asset_ingest(%{
               "title_id" => "bedtime-w6",
               "kind" => "scene",
               "origin" => "commissioned",
               "rights_basis" => "commissioned from the studio illustrator, copyright assigned",
               "qa_state" => "passed",
               "scene_id" => 42
             })

    assert msg =~ "scene_id must be a non-empty string"
  end

  test "cross-scene supersession does not retire a pending bound asset (review F-1/F-5)" do
    register!()
    assert {:ok, pending} = ingest_scene!("room", "pending")

    # A passed asset for a DIFFERENT scene superseding it must
    # not unblock the room render — supersession is same-binding.
    assert {:ok, _} =
             ingest_scene!("dream", "passed", %{"supersedes_id" => pending["asset_id"]})

    assert {:error, msg} = render_ava()
    assert msg =~ "§1.2"
    assert msg =~ "room"
  end

  test "a pending superseding asset for the same scene still blocks (review F-5)" do
    register!()
    assert {:ok, first} = ingest_scene!("room", "passed")

    assert {:ok, _} =
             ingest_scene!("room", "pending", %{"supersedes_id" => first["asset_id"]})

    assert {:error, msg} = render_ava()
    assert msg =~ "§1.2"
  end

  test "an avatar layer enters only via its variant, never via a scene name (review F-2)" do
    register!()

    # Variant id "room" collides with a selected scene name, but
    # the render's cover avatar is ava-variant-1 — no entry.
    assert {:ok, _} =
             Books.asset_ingest(%{
               "title_id" => "bedtime-w6",
               "kind" => "avatar_layer",
               "origin" => "commissioned",
               "rights_basis" => "commissioned from the studio illustrator, copyright assigned",
               "qa_state" => "pending",
               "scene_id" => "room"
             })

    assert {:ok, _} = render_ava()
  end

  test "ingest refuses an empty scene_id (review F-3)" do
    register!()

    assert {:error, msg} =
             Books.asset_ingest(%{
               "title_id" => "bedtime-w6",
               "kind" => "scene",
               "origin" => "commissioned",
               "rights_basis" => "commissioned from the studio illustrator, copyright assigned",
               "qa_state" => "passed",
               "scene_id" => ""
             })

    assert msg =~ "scene_id must be a non-empty string"
  end

  test "a scene binding naming no scene in the source is refused at ingest (review F-9)" do
    register!()

    assert {:error, msg} = ingest_scene!("rom", "passed")
    assert msg =~ "names no scene"
    assert msg =~ "§1.2"

    # Pool scenes are real selectable scenes too.
    assert {:ok, _} = ingest_scene!("cat", "passed")
  end

  test "a supersession chain is judged by its latest record (review F-8)" do
    register!()
    assert {:ok, a} = ingest_scene!("room", "passed")
    assert {:ok, b} = ingest_scene!("room", "pending", %{"supersedes_id" => a["asset_id"]})
    assert {:error, _} = render_ava()

    assert {:ok, _} = ingest_scene!("room", "passed", %{"supersedes_id" => b["asset_id"]})
    assert {:ok, _} = render_ava()
  end
end
