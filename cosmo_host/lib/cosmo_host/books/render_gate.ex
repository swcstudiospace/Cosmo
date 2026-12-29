defmodule CosmoHost.Books.RenderGate do
  @moduledoc """
  The §1.2 hard rule on the story render path (W6 — W3 workflow
  proof, observation 3).

  DESIGN §1.2: "an asset with `qa_state != passed` or a missing
  rights basis cannot enter a render." The colouring path always
  enforced this, because a design set names asset ids directly.
  The story path could not: pages name *scenes*, and the asset
  registry carried no binding from an asset to the scene (or
  avatar variant) it provides art for — so a story render never
  consulted the registry at all, and the gate could never fire.

  The binding is now explicit and declared at ingest:
  `book_asset_ingest` accepts `scene_id` — for kinds
  `scene` / `cover` / `character_sheet`, the story-source scene
  id the asset provides art for; for `avatar_layer`, the avatar
  variant id it provides. An asset with a `scene_id` *enters* a
  render when the resolved edition selects that scene (or that
  avatar variant on the cover), and this gate refuses the render
  unless every entering asset is renderable: `qa_state` is
  `"passed"` and a rights basis is present. Assets superseded by
  a later asset no longer enter — the superseding record is the
  one judged. Registry records without a `scene_id` declare no
  scene art and do not enter a render (the W5 posture: a pending
  disclosure-source asset on a title does not block its renders).

  The composer itself draws scene geometry and text (paper-mode
  proof composition); this gate governs the registry discipline
  the design makes a precondition of rendering, on every story
  render entry point: `book_render_personalised`,
  `book_render_catalogue` and `book_order_intake`.
  """

  alias CosmoHost.Books.Store

  @doc """
  Check the resolved edition about to be rendered for `title`
  (with cover avatar variant `avatar_variant`). `:ok`, or
  `{:error, reason}` naming every entering asset that fails
  §1.2 — the render is refused, never partially gated.
  """
  @spec check(map(), map(), String.t() | nil) :: :ok | {:error, String.t()}
  def check(title, resolution, avatar_variant) do
    scenes = resolution.pages |> Enum.map(& &1.scene) |> Enum.uniq()
    assets = Store.list_assets(%{"title_id" => title["title_id"]})

    keys = superseded_keys(assets)

    blockers =
      assets
      |> Enum.reject(&superseded?(&1, keys))
      |> Enum.filter(&enters_render?(&1, scenes, avatar_variant))
      |> Enum.reject(&renderable?/1)

    if blockers == [] do
      :ok
    else
      details =
        Enum.map_join(blockers, "; ", fn a ->
          "#{a["asset_id"]} (#{a["kind"]} for #{inspect(a["scene_id"])}) " <>
            "qa_state=#{inspect(a["qa_state"])}, rights_basis #{rights_state(a)}"
        end)

      {:error,
       "render refused: asset(s) entering this render fail the §1.2 hard rule " <>
         "(qa_state must be \"passed\" and a rights basis must be present): #{details}"}
    end
  end

  # Supersession is same-binding only (review F-1/F-5): asset A
  # is retired only when another asset on the same title
  # supersedes it AND declares the same scene_id and kind. The
  # superseding asset is itself judged by this gate, so retiring
  # a pending asset behind a pending replacement still blocks.
  # Computed as a set of {scene_id, kind, superseded asset_id}
  # triples (review F-11) — one pass over the title's assets,
  # not a pairwise scan on the render path.
  defp superseded_keys(assets) do
    MapSet.new(
      assets,
      &{&1["scene_id"], &1["kind"], &1["supersedes_id"]}
    )
  end

  defp superseded?(asset, keys) do
    not is_nil(asset["scene_id"]) and
      MapSet.member?(keys, {asset["scene_id"], asset["kind"], asset["asset_id"]})
  end

  # An asset enters a render through exactly one namespace
  # (review F-2): scene/cover/character-sheet assets through the
  # resolved pages' scene selection; avatar layers only through
  # the render's cover avatar variant — a variant id that
  # happens to equal a scene name does not enter via the scene.
  defp enters_render?(asset, scenes, avatar_variant) do
    case asset["scene_id"] do
      id when is_binary(id) ->
        if asset["kind"] == "avatar_layer" do
          not is_nil(avatar_variant) and id == avatar_variant
        else
          id in scenes
        end

      _ ->
        false
    end
  end

  defp renderable?(asset) do
    asset["qa_state"] == "passed" and is_binary(asset["rights_basis"]) and
      asset["rights_basis"] != ""
  end

  defp rights_state(asset) do
    if is_binary(asset["rights_basis"]) and asset["rights_basis"] != "" do
      "present"
    else
      "MISSING"
    end
  end
end
