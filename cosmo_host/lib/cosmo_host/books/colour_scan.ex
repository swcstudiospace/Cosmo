defmodule CosmoHost.Books.ColourScan do
  @moduledoc """
  The W4 colouring QA queue (DESIGN §1.4, §5, §8): the Rust
  `books_colour_scan` heuristics (`Native.colour_scan/5`) run over
  one line-art design's grayscale raster — effective DPI at placed
  size (300 floor), grey-wash, line-continuity and gibberish-text
  suspects. The scanner FLAGS; it never passes art. A scan of an
  AI-origin design, or of any design carrying a flag, lands in the
  human QA queue held by the store, and the design's `qa_state`
  becomes `flagged` until a human resolves the queue entry through
  `resolve/2` — only that human decision can set `passed` (or
  `rejected`). An asset whose QA state is not `passed`, or whose
  rights basis is missing, cannot enter an assembly (§1.2).
  """

  alias CosmoHost.Books.{Native, Store}

  # Scan rasters are bounded: the scanner allocates several
  # per-pixel buffers, so an unbounded caller-supplied raster is a
  # resource-exhaustion path (review F-13). 25 MP covers a
  # 300-DPI full-page design (2550x3300 = 8.4 MP) three times over.
  @max_raster_pixels 25_000_000

  @doc """
  Scan one registered line-art asset. `raster` is the design's
  grayscale raster (exactly `width_px * height_px` bytes) and
  `placed_w_in`/`placed_h_in` its size in the assembled book.
  Returns the scan report; when the design is queued, the report
  carries the `qa_id` and the asset's qa_state is `flagged`.
  """
  @spec scan_asset(String.t(), binary(), map()) :: {:ok, map()} | {:error, String.t()}
  def scan_asset(asset_id, raster, dims)
      when is_binary(raster) and is_map(dims) do
    with {:ok, asset} <- fetch_asset(asset_id),
         {:ok, w} <- pos_int(dims["width_px"], "width_px"),
         {:ok, h} <- pos_int(dims["height_px"], "height_px"),
         {:ok, pw} <- pos_num(dims["placed_w_in"], "placed_w_in"),
         {:ok, ph} <- pos_num(dims["placed_h_in"], "placed_h_in"),
         :ok <- check_raster(byte_size(raster), w, h),
         {:ok, report} <- run_scan(raster, w, h, pw, ph) do
      report =
        Map.merge(report, %{
          "asset_id" => asset_id,
          "origin" => asset["origin"],
          "disclosure_flag" => asset["disclosure_flag"]
        })

      # The scan's measured geometry is persisted onto the asset
      # (review F-5): the assembly DPI gate recomputes from the
      # asset record, so a design scanned below the floor stays
      # below it even if it was ingested without geometry, and a
      # human pass in the queue cannot launder a low-DPI scan.
      asset =
        Map.merge(asset, %{
          "width_px" => w,
          "height_px" => h,
          "placed_w_in" => dims["placed_w_in"] * 1.0,
          "placed_h_in" => dims["placed_h_in"] * 1.0
        })

      if queue?(asset, report) do
        # One open queue entry per asset (review F-8), created or
        # refreshed atomically inside the store (review F-15): a
        # rescan refreshes the existing flagged entry's scan record
        # instead of piling up duplicates that could later be
        # resolved against each other.
        template = %{
          "qa_id" => Store.new_id("qa"),
          "asset_id" => asset_id,
          "title_id" => asset["title_id"],
          "state" => "flagged",
          "flags" => report["flags"],
          "scan" => report,
          "origin" => asset["origin"],
          "reviewer" => nil,
          "note" => nil
        }

        entry = Store.queue_flagged(template, asset)

        {:ok, Map.merge(report, %{"queued" => true, "qa_id" => entry["qa_id"]})}
      else
        :ok = Store.put_asset(asset)
        {:ok, Map.put(report, "queued", false)}
      end
    end
  end

  # The NIF's report is decoded without a bang (review F-21): a
  # malformed or error result is a structured tool error, never a
  # raise through the surface.
  defp run_scan(raster, w, h, pw, ph) do
    # Native.colour_scan/5 is specced to return a JSON string; the
    # decode is checked, and a NIF that is not loaded raises
    # ErlangError, rescued below (review F-21). (No catch-all
    # clause: dialyzer proves it dead against the NIF spec.)
    case Jason.decode(Native.colour_scan(raster, w, h, pw * 1.0, ph * 1.0)) do
      {:ok, report} -> {:ok, report}
      {:error, _} -> {:error, "colour scan returned a malformed report"}
    end
  rescue
    e in ErlangError -> {:error, "colour scan unavailable: #{inspect(e.original)}"}
  end

  defp check_raster(size, w, h) do
    cond do
      size != w * h ->
        {:error, "raster length #{size} does not equal width_px*height_px #{w * h}"}

      size > @max_raster_pixels ->
        {:error,
         "raster is #{size} pixels, over the #{@max_raster_pixels}-pixel scan cap — the scanner's per-pixel buffers are bounded (F-13)"}

      true ->
        :ok
    end
  end

  # AI-origin art is queued on every scan (the human defect scan of
  # §1.4 is mandatory for it); any design carrying a flag is queued
  # whatever its origin.
  defp queue?(asset, report) do
    asset["origin"] in ["ai_generated", "ai_assisted"] or report["flags"] != []
  end

  @doc "The QA queue, optionally filtered (e.g. `%{\"state\" => \"flagged\"}`)."
  def queue(filter \\ %{}), do: Store.list_qa(filter)

  @doc """
  The human QA decision for one queue entry: `passed` or
  `rejected`, with the reviewer's name recorded. This — never the
  scanner — is what can move a design's qa_state to `passed`.
  """
  @spec resolve(String.t(), map()) :: {:ok, map()} | {:error, String.t()}
  def resolve(qa_id, args) do
    decision = args["decision"]
    reviewer = args["reviewer"]

    cond do
      decision not in ["passed", "rejected"] ->
        {:error, "decision must be \"passed\" or \"rejected\" — a human QA decision (§1.4)"}

      not is_binary(reviewer) or reviewer == "" ->
        {:error, "reviewer is required — a QA resolution names the human who decided"}

      true ->
        case Store.get_qa(qa_id) do
          :error ->
            {:error, "unknown QA entry: #{qa_id}"}

          {:ok, entry} ->
            if entry["state"] != "flagged" do
              {:error, "QA entry #{qa_id} is already #{entry["state"]}"}
            else
              entry = %{
                entry
                | "state" => decision,
                  "reviewer" => reviewer,
                  "note" => args["note"]
              }

              :ok = Store.put_qa(entry)

              # Any other still-flagged entry for the same asset
              # (a duplicate from before the one-open-entry rule)
              # takes the same decision in the same call, so a
              # stale entry resolved later cannot flip the asset
              # against this decision (review F-8).
              Store.list_qa(%{"state" => "flagged"})
              |> Enum.filter(&(&1["asset_id"] == entry["asset_id"] and &1["qa_id"] != qa_id))
              |> Enum.each(fn dup ->
                :ok =
                  Store.put_qa(%{
                    dup
                    | "state" => decision,
                      "reviewer" => reviewer,
                      "note" => "superseded by #{qa_id}"
                  })
              end)

              case Store.list_assets(%{"title_id" => nil, "kind" => nil})
                   |> Enum.find(&(&1["asset_id"] == entry["asset_id"])) do
                nil -> :ok
                asset -> Store.put_asset(%{asset | "qa_state" => decision})
              end

              {:ok, entry}
            end
        end
    end
  end

  defp fetch_asset(asset_id) do
    case Store.list_assets(%{"title_id" => nil, "kind" => nil})
         |> Enum.find(&(&1["asset_id"] == asset_id)) do
      nil -> {:error, "unknown asset: #{asset_id}"}
      asset -> {:ok, asset}
    end
  end

  defp pos_int(v, _name) when is_integer(v) and v > 0, do: {:ok, v}

  # JSON callers legitimately encode integral dimensions as floats
  # (300.0); accept them when they are exactly integral (F-27).
  defp pos_int(v, name) when is_float(v) do
    if v > 0 and v == Float.floor(v), do: {:ok, trunc(v)}, else: pos_int(nil, name)
  end

  defp pos_int(_, name), do: {:error, "#{name} must be a positive integer"}

  defp pos_num(v, _name) when is_number(v) and v > 0, do: {:ok, v}
  defp pos_num(_, name), do: {:error, "#{name} must be a positive number"}
end
