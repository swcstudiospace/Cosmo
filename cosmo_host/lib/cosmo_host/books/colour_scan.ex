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
         :ok <- check_raster(byte_size(raster), w, h) do
      report =
        Native.colour_scan(raster, w, h, pw * 1.0, ph * 1.0) |> Jason.decode!()

      report =
        Map.merge(report, %{
          "asset_id" => asset_id,
          "origin" => asset["origin"],
          "disclosure_flag" => asset["disclosure_flag"]
        })

      if queue?(asset, report) do
        entry = %{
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

        :ok = Store.put_qa(entry)
        :ok = Store.put_asset(%{asset | "qa_state" => "flagged"})

        {:ok, Map.merge(report, %{"queued" => true, "qa_id" => entry["qa_id"]})}
      else
        {:ok, Map.put(report, "queued", false)}
      end
    end
  end

  defp check_raster(size, w, h) do
    if size == w * h do
      :ok
    else
      {:error, "raster length #{size} does not equal width_px*height_px #{w * h}"}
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
  defp pos_int(_, name), do: {:error, "#{name} must be a positive integer"}

  defp pos_num(v, _name) when is_number(v) and v > 0, do: {:ok, v}
  defp pos_num(_, name), do: {:error, "#{name} must be a positive number"}
end
