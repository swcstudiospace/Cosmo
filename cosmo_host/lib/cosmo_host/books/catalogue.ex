defmodule CosmoHost.Books.Catalogue do
  @moduledoc """
  Catalogue maintenance (DESIGN §1.6): Books owns production truth
  (story sources, editions, print profiles, render state); the
  sibling Storefront layer owns marketplace truth. This module is a
  *consumer* of the sibling's `store_*` tools — used, never
  reimplemented.

  W5 wiring: the projection now runs against the sibling's real
  arg contracts (`store_candidate_add` with `source_lane` /
  `source_ref` / `title_claim`; one `store_tags_set` per
  facet+tag; `store_compliance_check` over the candidate the add
  returns), and every sync — projected or pending — carries the
  books compliance profile run (§6: metadata blocklist scan,
  AI-disclosure derivation, reading-age match, duplicate-content
  guard).

  Two sibling vocabulary gaps stand between this programme and a
  live projection, both filed as versioned addition requests for
  the sibling programme (never forked locally):

    * `source_lane`: the sibling's lanes are `alibaba`, `1688`,
      `amazon_us`, `wholesale_sheet` — there is no own-published
      lane; `own_catalogue` is requested.
    * facets `format` and `personalisation` with the DESIGN §1.6
      tag sets.

  Until the sibling takes them, the projection is recorded as
  `sibling_surface_pending` with the exact calls it will make —
  an honest pending state, never a faked sync.

  Degradation discipline (W5): a sibling availability probe that
  *raises* — an unprovisioned sibling ledger table, a seed
  failure — is treated as "sibling not ready" and lands in the
  same pending projection. A probe failure must never crash the
  sync; the F-3 crash (W3 workflow proof) was exactly that shape
  reaching the caller as a sanitized tool error. The sibling's
  own probe internals are the sibling programme's to fix; this
  module's contract is only that Books degrades honestly.
  """

  alias CosmoHost.Books.{Compliance, Store}

  @requested_vocabulary %{
    "format" => ["picture_book", "colouring_kids", "colouring_adult", "hardcover_gift"],
    "personalisation" => [
      "name_in_text",
      "letter_quest",
      "avatar",
      "dedication",
      "fixed_hero"
    ]
  }

  @requested_source_lane "own_catalogue"

  @doc "The vocabulary additions this programme requests from the sibling (DESIGN §1.6)."
  def vocabulary_requests do
    Map.put(@requested_vocabulary, "source_lane", [@requested_source_lane])
  end

  @doc """
  Project a title's catalogue edition into the sibling layer:
  compliance profile run first, then — when the sibling's served
  surface takes the projection — candidate add, tag sets and the
  sibling compliance run via `store_*` tools; otherwise a
  recorded pending projection naming what is missing.
  """
  @spec sync(String.t(), map()) :: {:ok, map()} | {:error, String.t()}
  def sync(title_id, args \\ %{}) do
    case Store.get_title(title_id) do
      :error ->
        {:error, "unknown title: #{title_id}"}

      {:ok, title} ->
        assets = Store.list_assets(%{"title_id" => title_id, "kind" => nil})
        compliance = Compliance.profile_run(title, assets, args["metadata"])

        case sibling_readiness() do
          {:ready, _} -> project(title, compliance)
          {:pending, reasons} -> pending(title, compliance, reasons)
        end
    end
  end

  # ------------------------------------------------------------------
  # Live projection

  defp project(title, compliance) do
    sku = title["catalogue_sku"]

    candidate =
      run_sibling("store_candidate_add", %{
        "source_lane" => @requested_source_lane,
        "source_ref" => sku,
        "title_claim" => title["title_id"],
        "classes" => ["books_catalogue_edition"]
      })

    results =
      case candidate do
        {:ok, %{"candidate_id" => candidate_id}} ->
          # The sibling's tag subject for a candidate is the
          # candidate_id (its own suite tags candidates by id);
          # the SKU stays the candidate's source_ref (review F-2).
          tag_calls =
            for {facet, tags} <- @requested_vocabulary, tag <- tags do
              %{
                "tool" => "store_tags_set",
                "result" =>
                  run_sibling("store_tags_set", %{
                    "subject" => candidate_id,
                    "facet" => facet,
                    "tag" => tag
                  })
              }
            end

          compliance_call = %{
            "tool" => "store_compliance_check",
            "result" =>
              run_sibling("store_compliance_check", %{
                "candidate_id" => candidate_id,
                "items" => compliance_items(compliance)
              })
          }

          [%{"tool" => "store_candidate_add", "result" => candidate}] ++
            tag_calls ++ [compliance_call]

        _ ->
          [%{"tool" => "store_candidate_add", "result" => candidate}]
      end

    failed =
      Enum.filter(results, fn r -> match?({:error, _}, r["result"]) end)

    projection = %{
      "title_id" => title["title_id"],
      "state" => if(failed == [], do: "synced", else: "sync_incomplete"),
      "failures" => Enum.map(failed, & &1["tool"]),
      "calls" =>
        Enum.map(results, fn r -> %{"tool" => r["tool"], "result" => unwrap(r["result"])} end),
      "compliance" => compliance,
      "vocabulary_requests" => vocabulary_requests()
    }

    :ok = Store.put_projection(projection)
    {:ok, projection}
  end

  # The books profile results as sibling compliance items: one
  # recorded check per §6 leg, with the books verdict as the
  # item result and the profile as the standard ref.
  defp compliance_items(compliance) do
    [
      %{
        "class" => "books_metadata_scan",
        "standard_ref" => "books_compliance_profile §6.1",
        "item" => "metadata blocklist scan",
        "result" => compliance["metadata_scan"]["status"]
      },
      %{
        "class" => "books_ai_disclosure",
        "standard_ref" => "books_compliance_profile §6.2",
        "item" => "AI-disclosure derivation",
        "result" =>
          if(compliance["disclosure"]["disclosure_required"],
            do: "disclosure_required",
            else: "pass"
          )
      },
      %{
        "class" => "books_reading_age",
        "standard_ref" => "books_compliance_profile §6.3",
        "item" => "reading-age metadata match",
        "result" => compliance["reading_age"]["status"]
      },
      %{
        "class" => "books_duplicate_guard",
        "standard_ref" => "books_compliance_profile §6.4",
        "item" => "duplicate-content guard",
        "result" => compliance["duplicate_guard"]["status"]
      }
    ]
  end

  # ------------------------------------------------------------------
  # Pending projection

  defp pending(title, compliance, reasons) do
    sku = title["catalogue_sku"]

    calls =
      [
        %{
          "tool" => "store_candidate_add",
          "source_lane" => @requested_source_lane,
          "source_ref" => sku,
          "title_claim" => title["title_id"]
        }
      ] ++
        for {facet, tags} <- @requested_vocabulary, tag <- tags do
          %{
            "tool" => "store_tags_set",
            "subject" => "<candidate_id from store_candidate_add>",
            "facet" => facet,
            "tag" => tag
          }
        end ++
        [
          %{
            "tool" => "store_compliance_check",
            "candidate_id" => "<candidate_id from store_candidate_add>",
            "profile" => "books"
          }
        ]

    projection = %{
      "title_id" => title["title_id"],
      "state" => "sibling_surface_pending",
      "reason" =>
        "the sibling Storefront surface does not yet take this projection — " <>
          Enum.join(reasons, "; ") <> " — recorded, not faked",
      "reasons" => reasons,
      "calls" => calls,
      "compliance" => compliance,
      "vocabulary_requests" => vocabulary_requests()
    }

    :ok = Store.put_projection(projection)
    {:ok, projection}
  end

  # ------------------------------------------------------------------
  # Sibling readiness — probes that can never raise out of here

  defp sibling_readiness do
    served =
      case safely(fn -> CosmoHost.KeptTools.tools() end) do
        {:ok, tools} -> tools
        :raised -> :raised
      end

    if served == :raised do
      {:pending, ["the host tool-listing probe raised — sibling surface unavailable"]}
    else
      sibling_readiness(served)
    end
  end

  defp sibling_readiness(served) do
    if "store_candidate_add" not in served do
      {:pending, ["the store_* tools are not served by this host"]}
    else
      lane_reasons =
        case safely(fn -> CosmoHost.Storefront.Scope.lanes() end) do
          {:ok, lanes} ->
            if @requested_source_lane in lanes,
              do: [],
              else: [
                "the sibling source_lane vocabulary lacks #{@requested_source_lane} (own-published editions) — a versioned addition is requested, not forked"
              ]

          :raised ->
            ["the sibling source_lane probe raised — sibling surface unavailable"]
        end

      vocab_reasons =
        case safely(fn -> sibling_takes_vocabulary?() end) do
          {:ok, true} ->
            []

          {:ok, false} ->
            [
              "the sibling tag vocabulary lacks the requested format/personalisation facets — versioned additions are requested, not forked"
            ]

          :raised ->
            [
              "the sibling tag-vocabulary probe raised (sibling ledger unavailable or unprovisioned) — pending, never a crash"
            ]
        end

      case lane_reasons ++ vocab_reasons do
        [] -> {:ready, []}
        reasons -> {:pending, reasons}
      end
    end
  end

  # The projection tags a title with facets this programme
  # requested from the sibling. Until its controlled vocabulary
  # holds them, its tools would refuse.
  defp sibling_takes_vocabulary? do
    Enum.all?(@requested_vocabulary, fn {facet, tags} ->
      Enum.all?(tags, &CosmoHost.Storefront.Tags.in_vocabulary?(facet, &1))
    end)
  end

  # Run a probe, containing any raise/throw/exit as `:raised` —
  # Books-side degradation: a sibling probe failure is a pending
  # projection, never a crash out of the sync (W5; F-3 shape).
  defp safely(fun) do
    {:ok, fun.()}
  rescue
    _ -> :raised
  catch
    _, _ -> :raised
  end

  # KeptTools.run wraps results in its served envelope; the
  # catalogue records the unwrapped tool result. A sibling call
  # that *raises* (the sibling-ledger failure class the readiness
  # probes degrade on) is contained the same way (review F-11):
  # it becomes a per-call error in the projection, landing in
  # sync_incomplete — never a crash out of the sync.
  defp run_sibling(tool, args) do
    case safely(fn -> CosmoHost.KeptTools.run(tool, args) end) do
      {:ok, {:ok, %{"result" => result}}} -> {:ok, result}
      {:ok, other} -> other
      :raised -> {:error, "sibling call #{tool} raised — contained as a failed call, not a crash"}
    end
  end

  defp unwrap({:ok, result}), do: %{"ok" => true, "result" => result}
  defp unwrap({:error, %{"error" => e}}), do: %{"ok" => false, "error" => e}
  defp unwrap({:error, reason}) when is_binary(reason), do: %{"ok" => false, "error" => reason}
  defp unwrap({:error, reason}), do: %{"ok" => false, "error" => inspect(reason)}
  defp unwrap(other), do: %{"ok" => false, "error" => inspect(other)}
end
