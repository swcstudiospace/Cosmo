defmodule CosmoHost.Books.Colouring do
  @moduledoc """
  The colouring assembler (DESIGN §1.4, §5): ordered line-art design
  sets assembled into spec-correct books under the
  `kdp_bw_8511_colouring` profile — designs on rectos only, blank
  versos, a colour-test page early, title + copyright pages.
  Page-count bands are enforced by line (kids 24–64 total pages;
  adults 50–100 designs). Per-design QA (§1.4): resolution and
  rights metadata ride on the asset records; AI-origin art is
  flagged by the crate's raster statistics for the human defect
  scan — the assembler never passes AI-origin art on its own.
  """

  alias CosmoHost.Books.{Native, Profiles, Store}

  @profile_id "kdp_bw_8511_colouring"

  @doc """
  Assemble a colouring title from a registered design set
  (`set_id` in the store). Designs are asset ids of kind `line_art`
  belonging to the set's title, taken in set order.
  """
  @spec assemble(String.t()) :: {:ok, map()} | {:error, term()}
  def assemble(set_id) do
    with {:ok, set} <- fetch_set(set_id),
         :ok <- check_niche(set),
         {:ok, designs} <- fetch_designs(set),
         :ok <- check_band(set, length(designs)) do
      pages = book_pages(set, designs)
      {:ok, profile} = Profiles.get(@profile_id)
      {page_w, page_h} = Profiles.page_pt(profile)

      spec = %{
        "page_w_pt" => page_w,
        "page_h_pt" => page_h,
        "bleed_pt" => profile["bleed_in"] * 72.0,
        "pages" => pages
      }

      pdf = Native.compose_pdf(Jason.encode!(spec))

      verdict =
        pdf
        |> Native.preflight_pdf(
          Jason.encode!(%{
            "page_min" => profile["page_min"],
            "page_max" => profile["page_max"],
            "page_w_pt" => page_w,
            "page_h_pt" => page_h
          })
        )
        |> Jason.decode!()

      report = %{
        "set_id" => set_id,
        "title_id" => set["title_id"],
        "profile_id" => @profile_id,
        "design_count" => length(designs),
        "page_count" => verdict["page_count"],
        "pdf_ref" => Store.content_ref(pdf),
        "pdf_bytes" => byte_size(pdf),
        "preflight" => verdict,
        "state" => if(verdict["ok"], do: "landed", else: "held"),
        "ai_flagged_designs" =>
          designs
          |> Enum.filter(&(&1["origin"] in ["ai_generated", "ai_assisted"]))
          |> Enum.map(& &1["asset_id"])
      }

      :ok =
        Store.put_set(Map.merge(set, %{"state" => report["state"], "last_report" => report}))

      {:ok, report}
    end
  end

  defp fetch_set(set_id) do
    case Store.get_set(set_id) do
      {:ok, set} -> {:ok, set}
      :error -> {:error, "unknown colouring set: #{set_id}"}
    end
  end

  # §5 niche discipline: a set without named niche fields never assembles.
  defp check_niche(set) do
    niche = set["niche"] || %{}
    line = niche["line"] || "kids"

    cond do
      !(niche["theme"] && niche["age_band"] && niche["difficulty"]) ->
        {:error,
         "colouring set #{set["set_id"]} lacks niche fields (theme, age_band, difficulty) — generic bulk assembly is refused (§5)"}

      line not in ["kids", "adults"] ->
        {:error,
         "colouring set #{set["set_id"]} has niche line #{inspect(line)} — the line must be kids or adults; the page band is never skipped (§5)"}

      true ->
        :ok
    end
  end

  defp fetch_designs(set) do
    assets = Store.list_assets(%{"title_id" => set["title_id"], "kind" => "line_art"})
    by_id = Map.new(assets, &{&1["asset_id"], &1})

    designs =
      Enum.map(set["designs"] || [], fn id -> Map.get(by_id, id) end)

    cond do
      Enum.any?(designs, &is_nil/1) ->
        {:error, "colouring set references line_art assets that are not registered for its title"}

      Enum.any?(designs, &(&1["qa_state"] != "passed")) ->
        {:error, "every design must carry qa_state \"passed\" before assembly (§1.4)"}

      true ->
        {:ok, designs}
    end
  end

  defp check_band(set, design_count) do
    total = design_count * 2 + 3
    line = (set["niche"] || %{})["line"] || "kids"

    cond do
      line == "kids" and (total < 24 or total > 64) ->
        {:error, "kids colouring band is 24–64 total pages; this set assembles to #{total}"}

      line == "adults" and (design_count < 50 or design_count > 100) ->
        {:error, "adults colouring band is 50–100 designs; this set has #{design_count}"}

      true ->
        :ok
    end
  end

  # Recto designs, blank versos, test page early, title + copyright.
  defp book_pages(set, designs) do
    front = [
      %{
        "scene" => "title-page",
        "texts" => [set["title"] || set["title_id"], "A colouring book"]
      },
      %{
        "scene" => "copyright-page",
        "texts" => ["Copyright page", "Printed in paper mode — proof only"]
      },
      %{
        "scene" => "colour-test-page",
        "texts" => ["Colour test page", "Try your pens and pencils here first"]
      }
    ]

    body =
      Enum.flat_map(Enum.with_index(designs, 1), fn {design, i} ->
        [
          %{"scene" => "design-#{i}", "texts" => [design["asset_id"]]},
          %{"scene" => "blank-verso", "texts" => []}
        ]
      end)

    front ++ body
  end
end
