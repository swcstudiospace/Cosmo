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

  alias CosmoHost.Books.{Artefacts, Native, Profiles, Store}

  @profile_id "kdp_bw_8511_colouring"
  @difficulties ~w(bold_easy standard intricate)
  # KDP royalty cliff (DESIGN §5, R1 §F.1): below this list price
  # the B&W royalty economics fall off — surfaced on every assembly
  # report and set record, never silently priced under.
  @price_floor_usd 9.99

  def price_floor_usd, do: @price_floor_usd
  def difficulties, do: @difficulties

  @doc """
  Register a colouring design set as a first-class, versioned
  ledger object (W4): a new `set_id` lands at version 1; an
  existing `set_id` is REVISED — the version increments, the prior
  version stays in the set's version history, and the set returns
  to `proposed` (a revised set is a new edition in the making,
  never an in-place edit, §1.4). Niche fields are validated here,
  before any assembly: theme, age_band, difficulty
  (`bold_easy|standard|intricate`) and line (`kids|adults`) are
  all required.
  """
  @spec register_set(map()) :: {:ok, map()} | {:error, String.t()}
  def register_set(args) do
    set_id = args["set_id"] || Store.new_id("set")

    base = %{
      "set_id" => set_id,
      "title_id" => args["title_id"],
      "title" => args["title"],
      "designs" => args["designs"],
      "niche" => args["niche"],
      "price_usd" => args["price_usd"],
      "state" => "proposed",
      "last_event" => if(args["revision_note"], do: "revised", else: "registered"),
      "revision_note" => args["revision_note"]
    }

    with :ok <- check_set_id(set_id), :ok <- check_price(args) do
      case Store.get_set(set_id) do
        :error ->
          with :ok <- check_niche(base) do
            set = base |> Map.put("version", 1) |> Map.update!("designs", &(&1 || []))
            :ok = Store.put_set(set)
            {:ok, public_set(set)}
          end

        {:ok, existing} ->
          # A revision replaces only the fields it carries
          # (review F-34/F-46): fields omitted from the revise
          # call keep the existing set's values instead of being
          # silently reset to nil/empty.
          base =
            Enum.reduce(~w(title_id title designs niche price_usd), base, fn field, acc ->
              if is_nil(acc[field]), do: Map.put(acc, field, existing[field]), else: acc
            end)

          with :ok <- check_niche(base) do
            set =
              base
              |> Map.merge(%{"version" => (existing["version"] || 1) + 1})
              |> Map.update!("designs", &(&1 || []))

            :ok = Store.put_set(set)
            {:ok, public_set(set)}
          end
      end
    end
  end

  @doc "One set with its version history; without a set_id, lists all sets."
  def get_set(args) do
    case args["set_id"] do
      nil ->
        {:ok, %{"sets" => Enum.map(Store.list_sets(), &public_set/1)}}

      set_id ->
        case Store.get_set(set_id) do
          {:ok, set} ->
            {:ok,
             public_set(set)
             |> Map.put("versions", Enum.map(Store.set_versions(set_id), &public_set/1))}

          :error ->
            {:error, "unknown colouring set: #{set_id}"}
        end
    end
  end

  @doc "The public view of a set record, with price-floor awareness attached."
  def public_set(set) do
    Map.put(set, "price_floor", price_floor(set))
  end

  @doc """
  Price-floor awareness for a set (DESIGN §5): the KDP B&W
  royalty cliff at US$9.99, surfaced to the catalogue record. A
  set with no price yet reports `price_usd: nil` — awareness, not
  a refusal; a priced set below the floor is flagged by name.
  """
  def price_floor(set) do
    price = set["price_usd"]

    %{
      "floor_usd" => @price_floor_usd,
      "price_usd" => price,
      "below_floor" => is_number(price) and price < @price_floor_usd,
      "warning" =>
        if is_number(price) and price < @price_floor_usd do
          "list price #{price} is below the US$#{@price_floor_usd} KDP royalty cliff for B&W colouring books (§5)"
        end
    }
  end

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

      # W5: persist the composed bytes under their content
      # address, like every composed PDF — retrievable by ref.
      {:ok, persisted} = Artefacts.persist(pdf)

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

      # Paper-mode export, AFTER preflight: when BOOKS_ARTEFACT_DIR
      # is set (the scratch/workflow-verification environment), a
      # preflight-PASSING PDF is written there under a sanitised
      # form of the set's id and version, so the artefact the tool
      # chain produced can be kept and hashed. A held (preflight-
      # failed) assembly leaves no artefact on disk, and an IO
      # failure is reported on the report, never raised through the
      # tool surface. Unset (production default) nothing is written.
      {artefact_path, artefact_error} =
        if verdict["ok"], do: export_artefact(set_id, set["version"], pdf), else: {nil, nil}

      report = %{
        "set_id" => set_id,
        "set_version" => set["version"],
        "title_id" => set["title_id"],
        "profile_id" => @profile_id,
        "design_count" => length(designs),
        "page_count" => verdict["page_count"],
        "pdf_ref" => Store.content_ref(pdf),
        "pdf_bytes" => byte_size(pdf),
        "pdf_persisted" => persisted["session_copy"] or not is_nil(persisted["path"]),
        "artefact_path" => artefact_path,
        "artefact_export_error" => artefact_error,
        "preflight" => verdict,
        "state" => if(verdict["ok"], do: "landed", else: "held"),
        "structure" => %{
          "recto_only_designs" => true,
          "blank_versos" => true,
          "colour_test_page" => "page 3, before the first design",
          "front_matter" => ["title-page", "copyright-page", "colour-test-page"],
          "design_pages" => Enum.map(Enum.with_index(designs, 1), fn {_, i} -> 3 + i * 2 - 1 end)
        },
        "niche" => set["niche"],
        "price_floor" => price_floor(set),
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

  # A set_id becomes a filename stem at export time; it is a
  # plain identifier from a fixed charset — no path separators, no
  # traversal segments, and no characters the export stem would
  # rewrite, so two distinct set_ids can never collide onto one
  # artefact filename (review F-1/F-11/F-25/F-33).
  defp check_set_id(set_id) do
    cond do
      not is_binary(set_id) or set_id == "" ->
        {:error, "set_id is required"}

      String.contains?(set_id, "..") or
          not Regex.match?(~r/^[A-Za-z0-9._-]+$/, set_id) ->
        {:error,
         "set_id #{inspect(set_id)} is not a plain identifier — only letters, digits, '.', '_' and '-' are allowed, and \"..\" is refused (the id names the exported artefact file)"}

      true ->
        :ok
    end
  end

  # price_usd, when present, must be a number (review F-19): a
  # string price would otherwise read as "not below the floor" in
  # price_floor/1 and silently suppress the §5 warning.
  defp check_price(args) do
    case args["price_usd"] do
      nil -> :ok
      v when is_number(v) and v > 0 -> :ok
      _ -> {:error, "price_usd must be a positive number when present (§5)"}
    end
  end

  # Defence in depth at the write site as well: the filename stem
  # is reduced to plain identifier characters whatever reaches here.
  defp safe_stem(set_id) do
    set_id
    |> String.replace(~r/\.\.+/, "_")
    |> String.replace(~r/[^A-Za-z0-9._-]/, "_")
  end

  defp export_artefact(set_id, version, pdf) do
    case System.get_env("BOOKS_ARTEFACT_DIR") do
      nil ->
        {nil, nil}

      "" ->
        {nil, nil}

      dir ->
        path = Path.join(dir, "#{safe_stem(set_id)}-v#{version}.pdf")
        # Write to a temp sibling and rename (review F-26): a crash
        # mid-write never leaves a truncated artefact at the final
        # path, and readers only ever see a complete file.
        tmp = path <> ".tmp-#{System.unique_integer([:positive])}"

        with :ok <- File.mkdir_p(dir),
             :ok <- File.write(tmp, pdf),
             :ok <- File.rename(tmp, path) do
          {path, nil}
        else
          {:error, reason} ->
            File.rm(tmp)
            {nil, "artefact export failed: #{inspect(reason)}"}
        end
    end
  end

  defp fetch_set(set_id) do
    case Store.get_set(set_id) do
      {:ok, set} -> {:ok, set}
      :error -> {:error, "unknown colouring set: #{set_id}"}
    end
  end

  # Min effective DPI across the axes whose geometry is recorded;
  # nil when no axis carries both pixel and placed dimensions.
  defp effective_dpi(design) do
    axes =
      [
        {design["width_px"], design["placed_w_in"]},
        {design["height_px"], design["placed_h_in"]}
      ]
      |> Enum.filter(fn {px, placed} -> is_number(px) and is_number(placed) and placed > 0 end)
      |> Enum.map(fn {px, placed} -> px / placed end)

    if axes == [], do: nil, else: Enum.min(axes)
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

      niche["difficulty"] not in @difficulties ->
        {:error,
         "colouring set #{set["set_id"]} has difficulty #{inspect(niche["difficulty"])} — difficulty must be one of #{Enum.join(@difficulties, ", ")} (§5)"}

      true ->
        :ok
    end
  end

  defp fetch_designs(set) do
    assets = Store.list_assets(%{"title_id" => set["title_id"], "kind" => "line_art"})
    by_id = Map.new(assets, &{&1["asset_id"], &1})

    designs =
      Enum.map(set["designs"] || [], fn id -> Map.get(by_id, id) end)

    # Effective DPI is the MINIMUM over both axes (the same rule
    # the Rust scan applies: min(dpi_x, dpi_y)) — a design sharp
    # horizontally but soft vertically is below the floor (F-3).
    low_dpi =
      Enum.find(designs, fn d ->
        is_map(d) and not is_nil(effective_dpi(d)) and effective_dpi(d) < 300
      end)

    cond do
      Enum.any?(designs, &is_nil/1) ->
        {:error, "colouring set references line_art assets that are not registered for its title"}

      Enum.any?(designs, &(&1["rights_basis"] in [nil, ""])) ->
        {:error,
         "every design must carry a rights basis before assembly — an asset without one cannot enter a render (§1.2)"}

      Enum.any?(designs, &(&1["qa_state"] != "passed")) ->
        {:error,
         "every design must carry qa_state \"passed\" before assembly (§1.4) — flagged designs wait in the QA queue for a human decision"}

      low_dpi ->
        {:error,
         "design #{low_dpi["asset_id"]} is below the 300 DPI floor at placed size (#{Float.round(effective_dpi(low_dpi), 1)} effective DPI, §1.4)"}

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
