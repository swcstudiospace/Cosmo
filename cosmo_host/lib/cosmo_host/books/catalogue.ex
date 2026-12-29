defmodule CosmoHost.Books.Catalogue do
  @moduledoc """
  Catalogue maintenance (DESIGN §1.6): Books owns production truth
  (story sources, editions, print profiles, render state); the
  sibling Storefront layer owns marketplace truth. This module is a
  *consumer* of the sibling's `store_*` tools — used, never
  reimplemented.

  The sibling surface is checked live against the host's served
  tool list. When it is not yet served (the sibling programme lands
  on its own schedule), the projection is recorded in the Books
  store as `sibling_surface_pending` with the exact calls it will
  make — an honest pending state, never a faked sync. The tag
  vocabulary additions this programme requests from the sibling
  (DESIGN §1.6: `format` and `personalisation` facets) ride in the
  same record.
  """

  alias CosmoHost.Books.Store

  @requested_vocabulary %{
    "format" => ["picture_book", "colouring_kids", "colouring_adult", "hardcover_gift"],
    "personalisation" => ["name_in_text", "letter_quest", "avatar", "dedication", "fixed_hero"]
  }

  @doc """
  Project a title's catalogue edition into the sibling layer:
  candidate add, tag set, compliance run — via `store_*` tools when
  served, else a recorded pending projection.
  """
  @spec sync(String.t()) :: {:ok, map()} | {:error, String.t()}
  def sync(title_id) do
    case Store.get_title(title_id) do
      :error ->
        {:error, "unknown title: #{title_id}"}

      {:ok, title} ->
        served = CosmoHost.KeptTools.tools()

        calls = [
          %{"tool" => "store_candidate_add", "sku" => title["catalogue_sku"]},
          %{
            "tool" => "store_tags_set",
            "sku" => title["catalogue_sku"],
            "vocabulary" => @requested_vocabulary
          },
          %{
            "tool" => "store_compliance_check",
            "sku" => title["catalogue_sku"],
            "profile" => "books"
          }
        ]

        if "store_candidate_add" in served and sibling_takes_vocabulary?() do
          results =
            Enum.map(calls, fn call ->
              args = Map.drop(call, ["tool"])
              %{"tool" => call["tool"], "result" => CosmoHost.KeptTools.run(call["tool"], args)}
            end)

          failed =
            Enum.filter(results, fn r -> match?({:error, _}, r["result"]) end)

          {:ok,
           %{
             "title_id" => title_id,
             "state" => if(failed == [], do: "synced", else: "sync_incomplete"),
             "failures" => Enum.map(failed, & &1["tool"]),
             "calls" => results,
             "vocabulary_requests" => @requested_vocabulary
           }}
        else
          projection = %{
            "title_id" => title_id,
            "state" => "sibling_surface_pending",
            "reason" =>
              "the sibling Storefront surface does not yet take this projection (the store_* tools and the format and personalisation facets) — recorded, not faked",
            "calls" => calls,
            "vocabulary_requests" => @requested_vocabulary
          }

          :ok = Store.put_projection(projection)

          {:ok, projection}
        end
    end
  end

  # The projection tags a title with facets this programme requested from the
  # sibling. Until its controlled vocabulary holds them, its tools would refuse.
  defp sibling_takes_vocabulary? do
    Enum.all?(@requested_vocabulary, fn {facet, tags} ->
      Enum.all?(tags, &CosmoHost.Storefront.Tags.in_vocabulary?(facet, &1))
    end)
  end
end
