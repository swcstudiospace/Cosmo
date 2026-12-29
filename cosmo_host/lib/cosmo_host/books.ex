defmodule CosmoHost.Books do
  @moduledoc """
  The Personalised Books toolset surface (DESIGN §7): the 15
  `book_*` tools — 6 reads, 8 paper-writes, 1 approval-write
  (`book_fulfil_submit`). Paper mode is the default operating mode:
  renders, proofs, preflight verdicts and fulfilment *plans* are
  produced; nothing is submitted to KDP, a POD partner, or Amazon
  until the W5 owner Decision and an explicit mode flip.

  W3 scope (DESIGN §10): the personalisation engine + print-ready
  composer land here — story registration with the §2.2 structural
  variation rule, `books_compose` layout + preflight, seeded print
  profiles, and one sample title rendered end-to-end in paper mode.
  The colouring assembler (§1.4/§5) and the catalogue consumer
  (§1.6) are present at their design contracts; their deepening is
  W4/W5 work.

  W4 scope (DESIGN §10): design sets are first-class versioned
  ledger objects behind `book_colouring_assemble` (create/revise/
  get/list actions), the Rust `books_colour_scan` heuristics feed a
  human QA queue behind the same tool (scan/qa_list/qa_resolve
  actions — the scanner flags, never passes), the assembler
  surfaces price-floor awareness, and the store replays/rehydrates
  operational state from the ledger event tables. The tool count
  is unchanged: still the §7 fifteen.

  W5 scope (DESIGN §10): composed PDF bytes are persisted
  content-addressed (`CosmoHost.Books.Artefacts`) and retrievable
  by `pdf_ref` with hash verification — fulfilment plans now
  verify the print file they reference; `book_render_catalogue`
  emits the full KDP publishing pack from the persisted bytes
  (interior + cover + metadata sheet with the §6 compliance run +
  checklist, `CosmoHost.Books.Pack`); `book_catalogue_sync` runs
  the §6 compliance profile on every sync and projects into the
  sibling Storefront layer against its real arg contracts when
  its vocabulary takes the requested facets and source lane —
  otherwise an honest pending projection, and a sibling probe
  that raises degrades to pending, never a crash. The tool count
  is unchanged: still the §7 fifteen.

  W6 scope (DESIGN §10): the §1.2 hard rule now binds the story
  render path — assets declare the scene (or avatar variant)
  they provide art for via `scene_id` at ingest, and
  `CosmoHost.Books.RenderGate` refuses any story render
  (personalised, catalogue, or via order intake) whose entering
  assets are unpassed or lack a rights basis. The tool count is
  unchanged: still the §7 fifteen.
  """

  alias CosmoHost.Books.{
    Catalogue,
    Colouring,
    Compliance,
    Compose,
    Orders,
    Pack,
    Profiles,
    RenderGate,
    Store,
    Story
  }

  # §7 counts the get/list pairs as one tool each (one table row):
  # book_title_get lists when no title_id is given; book_order_get
  # lists when no order_id is given. 6 reads, 8 paper-writes,
  # 1 approval-write — 15 tools.
  @reads ~w(book_title_get book_asset_list book_profile_list
            book_preflight_get book_order_get book_status)
  @paper_writes ~w(book_title_register book_asset_ingest book_render_personalised
                   book_render_catalogue book_colouring_assemble book_order_intake
                   book_fulfil_plan book_catalogue_sync)
  @tools @reads ++ @paper_writes ++ ["book_fulfil_submit"]

  def tools, do: @tools
  def read_tools, do: @reads

  # ------------------------------------------------------------------
  # Titles (§1.1, §2)

  @doc "Register a title + story source version; validates budgets and slot schema."
  def title_register(args) do
    title_id = args["title_id"]
    source = args["story_source"] || %{}

    cond do
      not is_binary(title_id) or title_id == "" ->
        {:error, "title_id is required"}

      true ->
        case Story.validate_source(source) do
          {:error, reasons} ->
            {:error, "invalid story source: #{Enum.join(reasons, "; ")}"}

          {:ok, source} ->
            case Store.get_title(title_id) do
              {:ok, existing} ->
                if is_binary(args["catalogue_sku"]) and
                     args["catalogue_sku"] != existing["catalogue_sku"] do
                  {:error,
                   "title #{title_id} is already registered under catalogue_sku #{existing["catalogue_sku"]} — re-registration may not move a title to a different SKU (§1.6)"}
                else
                  register_title(title_id, source, args)
                end

              :error ->
                register_title(title_id, source, args)
            end
        end
    end
  end

  defp register_title(title_id, source, args) do
    version =
      case Store.get_title(title_id) do
        {:ok, existing} -> (existing["story_source_version"] || 0) + 1
        :error -> 1
      end

    title = %{
      "title_id" => title_id,
      "node_id" => Store.new_id("node"),
      "format_class" => source["format_class"],
      "age_band" => source["age_band"],
      "story_source" => source,
      "story_source_version" => version,
      "catalogue_sku" => args["catalogue_sku"] || "BK-#{String.upcase(title_id)}",
      "state" => "proposed"
    }

    :ok = Store.put_title(title)
    {:ok, public_title(title)}
  end

  @doc "One title with its render history; without a title_id, lists all titles (§7 get/list pair)."
  def title_get(args) do
    case args["title_id"] do
      nil ->
        {:ok, %{"titles" => Enum.map(Store.list_titles(), &public_title/1)}}

      title_id ->
        case Store.get_title(title_id) do
          {:ok, title} ->
            renders =
              Store.list_renders()
              |> Enum.filter(&(&1["title_id"] == title["title_id"]))
              |> Enum.map(&Compose.public/1)

            {:ok, public_title(title) |> Map.put("renders", renders)}

          :error ->
            {:error, "unknown title: #{title_id}"}
        end
    end
  end

  # ------------------------------------------------------------------
  # Assets (§1.2, §4)

  @doc """
  Register an illustration/line-art asset with origin + rights basis
  + QA state. Refuses §4 violations: missing rights basis, a
  licensed character property without a licence record, stock packs
  without resale-end-product permission.
  """
  def asset_ingest(args) do
    asset = %{
      "asset_id" => args["asset_id"] || Store.new_id("asset"),
      "title_id" => args["title_id"],
      "kind" => args["kind"],
      "origin" => args["origin"],
      "rights_basis" => args["rights_basis"],
      "qa_state" => args["qa_state"] || "pending",
      "file_ref" => args["file_ref"],
      # W6 (§1.2 render gate): the scene id — or, for an
      # avatar_layer, the avatar variant id — this asset
      # provides art for. Declaring it is what makes the asset
      # enter renders of that scene; see Books.RenderGate.
      "scene_id" => args["scene_id"],
      "supersedes_id" => args["supersedes_id"],
      # W4 per-design metadata (§5): raster geometry for the
      # effective-DPI check and the set's style reference.
      "width_px" => args["width_px"],
      "height_px" => args["height_px"],
      "placed_w_in" => args["placed_w_in"],
      "placed_h_in" => args["placed_h_in"],
      "style_ref" => args["style_ref"]
    }

    with :ok <- check_asset(asset),
         {:ok, title} <- fetch_title(asset["title_id"]),
         :ok <- check_scene_binding(asset, title) do
      asset =
        Map.put(asset, "disclosure_flag", asset["origin"] in ["ai_generated", "ai_assisted"])

      :ok = Store.put_asset(asset)
      {:ok, asset}
    end
  end

  defp check_asset(asset) do
    cond do
      asset["title_id"] in [nil, ""] ->
        {:error, "title_id is required"}

      asset["kind"] not in ["character_sheet", "scene", "avatar_layer", "line_art", "cover"] ->
        {:error, "kind must be one of character_sheet, scene, avatar_layer, line_art, cover"}

      asset["origin"] not in ["commissioned", "licensed", "ai_generated", "ai_assisted"] ->
        {:error, "origin must be one of commissioned, licensed, ai_generated, ai_assisted"}

      asset["rights_basis"] in [nil, ""] ->
        {:error,
         "rights_basis is required — an asset without a rights basis cannot enter a render (§1.2)"}

      not is_binary(asset["rights_basis"]) ->
        {:error, "rights_basis must be a string naming the rights basis"}

      not is_nil(asset["scene_id"]) and
          not (is_binary(asset["scene_id"]) and asset["scene_id"] != "") ->
        {:error,
         "scene_id must be a non-empty string naming the scene (or avatar variant) the asset provides art for — an empty scene_id would silently never enter a render"}

      licensed_character_without_licence?(asset) ->
        {:error,
         "no licensed characters, ever: the rights basis names a third-party character property without a licence record (§4)"}

      stock_without_resale?(asset) ->
        {:error,
         "stock packs are inadmissible unless the licence explicitly permits resale end-products (§4)"}

      true ->
        check_geometry(asset)
    end
  end

  # W4 geometry fields (§5): when present they must be positive
  # numbers. A non-numeric value (a string width, say) would
  # otherwise slip past the assembly DPI gate's is_number guard
  # and silently disable the 300 DPI floor (review F-4).
  @geometry_fields ~w(width_px height_px placed_w_in placed_h_in)
  defp check_geometry(asset) do
    bad =
      Enum.find(@geometry_fields, fn field ->
        v = asset[field]
        not is_nil(v) and not (is_number(v) and v > 0)
      end)

    if bad do
      {:error,
       "#{bad} must be a positive number when present — asset geometry is validated at ingest (§5)"}
    else
      :ok
    end
  end

  # A declared scene binding must name a scene the title's
  # story source can actually select (review F-9): a typo'd
  # binding would otherwise never enter any render and the
  # §1.2 gate would silently never apply to that asset. Avatar
  # layers are exempt — variant ids are named by the
  # personalisation payload, not enumerated in the source. When
  # the source names no scenes at all there is nothing to judge
  # against and the binding is accepted as declared.
  defp check_scene_binding(asset, title) do
    scene_id = asset["scene_id"]

    cond do
      is_nil(scene_id) or asset["kind"] == "avatar_layer" ->
        :ok

      true ->
        known = known_scenes(title["story_source"])

        if known == [] or scene_id in known do
          :ok
        else
          {:error,
           "scene_id #{inspect(scene_id)} names no scene in title #{title["title_id"]}'s story source — a binding that can never enter a render cannot be gated (§1.2); known scenes: #{inspect(known)}"}
        end
    end
  end

  defp known_scenes(source) do
    page_scenes = Enum.map(source["pages"] || [], & &1["scene"])
    letter_scenes = (source["letter_scenes"] || %{}) |> Map.values() |> List.flatten()

    (page_scenes ++
       letter_scenes ++
       (source["journey_scenes"] || []) ++
       (source["setting_pool"] || []) ++ (source["companion_pool"] || []))
    |> Enum.filter(&is_binary/1)
    |> Enum.uniq()
  end

  defp licensed_character_without_licence?(asset) do
    basis = String.downcase(asset["rights_basis"] || "")
    names_property = Compliance.scan_text(basis) != []
    names_property and not licence_recorded?(basis)
  end

  # A licence record is an AFFIRMATIVE grant. Negations —
  # "unlicensed", "no licence held", "not licensed", "without a
  # licence" — contain the substring but record the opposite, and
  # must never satisfy the check.
  defp licence_recorded?(basis) do
    (String.contains?(basis, "licence") or String.contains?(basis, "license")) and
      not String.contains?(basis, "unlicen") and
      not Regex.match?(~r/\b(no|not|without|never)\s+(a\s+)?(licence|license)\b/, basis)
  end

  defp stock_without_resale?(asset) do
    basis = String.downcase(asset["rights_basis"] || "")

    String.contains?(basis, "stock") and not resale_permitted?(basis)
  end

  # Same negation rule for the resale grant: "no resale
  # end-products permitted" and "resale end-products not
  # permitted" record a prohibition, not a permission.
  defp resale_permitted?(basis) do
    String.contains?(basis, "resale end-products permitted") and
      not Regex.match?(~r/\b(no|not|never)\s+resale end-products permitted/, basis) and
      not String.contains?(basis, "resale end-products not permitted")
  end

  def asset_list(args) do
    filter = %{"title_id" => args["title_id"], "kind" => args["kind"]}
    {:ok, %{"assets" => Store.list_assets(filter)}}
  end

  # ------------------------------------------------------------------
  # Profiles (§3)

  def profile_list(_args) do
    {:ok, %{"profiles" => Profiles.list()}}
  end

  # ------------------------------------------------------------------
  # Renders (§1.1, §1.3)

  @doc "Render one personalised order payload → print PDF + preflight verdict (paper mode: proof only)."
  def render_personalised(args) do
    payload = args["personalisation"] || %{}
    profile_id = args["profile_id"] || "bookvault_au_pb_85x85"

    with {:ok, title} <- fetch_title(args["title_id"]),
         {:ok, scan} <- Story.validate_payload(payload),
         {:ok, editions} <- Story.resolve_editions(title["story_source"], payload),
         :ok <- RenderGate.check(title, editions.personalised, payload["avatar_variant"]),
         {:ok, render} <-
           Compose.render(editions.personalised, title, profile_id, nil, editions.distance) do
      {:ok,
       %{
         "render" => Compose.public(render),
         "variation_distance" => editions.distance,
         "variation_threshold" => title["story_source"]["variation_threshold"],
         "review_flags" => scan["flags"]
       }}
    else
      {:error, {:variation_too_shallow, distance, threshold}} ->
        {:error,
         "variation_too_shallow: personalised interior distance #{Float.round(distance, 3)} is below the title threshold #{threshold} — string-swap personalisation is refused (§2.2)"}

      {:error, reasons} when is_list(reasons) ->
        {:error, Enum.join(reasons, "; ")}

      {:error, _} = error ->
        error
    end
  end

  @doc "Render a catalogue edition → KDP publishing pack (interior + cover PDFs from persisted bytes, metadata sheet with §6 compliance, checklist)."
  def render_catalogue(args) do
    profile_id = args["profile_id"] || "kdp_premium_85x85"

    resolution = fn title ->
      Story.resolve(title["story_source"], catalogue_payload(title), "catalogue")
    end

    # The resolution is computed once (review F-6): the gate
    # judges exactly the edition the composer renders.
    with {:ok, title} <- fetch_title(args["title_id"]),
         {:ok, resolved} <- {:ok, resolution.(title)},
         :ok <- check_catalogue_metadata(title, args),
         :ok <- check_duplicate_catalogue(title, resolved),
         :ok <-
           RenderGate.check(title, resolved, title["story_source"]["catalogue_avatar"]),
         {:ok, render} <- Compose.render(resolved, title, profile_id),
         {:ok, pack} <- Pack.build(title, render, args) do
      {:ok, pack}
    else
      {:error, _} = error ->
        error
    end
  end

  defp check_catalogue_metadata(title, args) do
    if not is_nil(args["metadata"]) and not is_map(args["metadata"]) do
      {:error, "metadata must be a map of title, keywords and description fields"}
    else
      check_catalogue_metadata_map(title, args)
    end
  end

  defp check_catalogue_metadata_map(title, args) do
    metadata =
      args["metadata"] || %{"title" => title["title_id"], "age_band" => title["age_band"]}

    with {:ok, []} <- Compliance.scan_metadata(metadata),
         :ok <-
           Compliance.check_age_band(title["age_band"], metadata["age_band"] || title["age_band"]) do
      :ok
    else
      {:error, hits} when is_list(hits) ->
        {:error, "metadata scan refused the pack — blocklist hits: #{inspect(hits)} (§6.1)"}

      {:error, _} = error ->
        error
    end
  end

  # §6.4: the same story source may not spawn two catalogue editions
  # with identical interiors. Checked on the resolved fingerprint
  # BEFORE rendering, so a refused edition is never persisted.
  defp check_duplicate_catalogue(_title, resolution) do
    duplicate? =
      Store.list_renders()
      |> Enum.filter(&(&1["edition_class"] == "catalogue"))
      |> Enum.any?(&(&1["variation_fingerprint"] == resolution.fingerprint))

    if duplicate? do
      {:error,
       "duplicate-content guard: this story source already has a catalogue edition with an identical interior (§6.4)"}
    else
      :ok
    end
  end

  def preflight_get(args) do
    case Store.get_render(args["render_id"]) do
      {:ok, render} ->
        {:ok,
         %{
           "render_id" => render["render_id"],
           "profile_id" => render["profile_id"],
           "preflight" => render["preflight"],
           "state" => render["state"]
         }}

      :error ->
        {:error, "unknown render: #{args["render_id"]}"}
    end
  end

  # ------------------------------------------------------------------
  # Colouring (§1.4, §5)

  @doc """
  Assemble a colouring title. Accepts a `set_id` for a set already
  on record, or a full set definition (`set_id`, `title_id`,
  `designs`, `niche`) which is registered first — set registration
  is part of this tool, not a sixteenth tool (§7's count is exact).
  """
  def colouring_assemble(args) do
    # W4: the same tool carries the design-set lifecycle, the
    # colour scan and the QA queue behind its §7 surface — no new
    # tools, the roster count is unchanged. `action` selects:
    # assemble (default) | create_set | revise_set | get_set |
    # list_sets | scan | qa_list | qa_resolve.
    case args["action"] || "assemble" do
      "create_set" ->
        colouring_register(args)

      "revise_set" ->
        colouring_register(args)

      "get_set" ->
        Colouring.get_set(args)

      "list_sets" ->
        Colouring.get_set(%{})

      "scan" ->
        with {:ok, raster} <- decode_raster(args),
             {:ok, report} <-
               CosmoHost.Books.ColourScan.scan_asset(args["asset_id"], raster, args) do
          {:ok, %{"scan" => report}}
        end

      "qa_list" ->
        {:ok,
         %{
           "qa_queue" => CosmoHost.Books.ColourScan.queue(%{"state" => args["state"]})
         }}

      "qa_resolve" ->
        case CosmoHost.Books.ColourScan.resolve(args["qa_id"], args) do
          {:ok, entry} -> {:ok, %{"qa_entry" => entry}}
          error -> error
        end

      "assemble" ->
        colouring_assemble_default(args)

      other ->
        {:error, "unknown colouring action: #{inspect(other)}"}
    end
  end

  # Base64 of the scan cap (25 MP in ColourScan) plus slack: an
  # oversized payload is refused before it is decoded into the
  # host (review F-13); the scanner enforces the exact pixel cap.
  @max_raster_base64_bytes 34_000_000
  defp decode_raster(args) do
    cond do
      is_binary(args["raster_base64"]) and
          byte_size(args["raster_base64"]) > @max_raster_base64_bytes ->
        {:error,
         "raster_base64 is over the scan size cap — the QA scanner's raster is bounded (F-13)"}

      is_binary(args["raster_base64"]) ->
        case Base.decode64(args["raster_base64"]) do
          {:ok, raster} -> {:ok, raster}
          :error -> {:error, "raster_base64 is not valid base64"}
        end

      is_binary(args["raster"]) and byte_size(args["raster"]) > 25_000_000 ->
        {:error, "raster is over the scan size cap — the QA scanner's raster is bounded (F-13)"}

      is_binary(args["raster"]) ->
        {:ok, args["raster"]}

      true ->
        {:error, "scan requires the design raster as raster_base64"}
    end
  end

  defp colouring_register(args) do
    cond do
      not is_nil(args["niche"]) and not is_map(args["niche"]) ->
        {:error, "niche must be a map of theme, age_band, difficulty and line"}

      not is_nil(args["designs"]) and
          not (is_list(args["designs"]) and Enum.all?(args["designs"], &is_binary/1)) ->
        {:error, "designs must be a list of asset id strings"}

      true ->
        case Colouring.register_set(args) do
          {:ok, set} -> {:ok, %{"set" => set}}
          error -> error
        end
    end
  end

  defp colouring_assemble_default(args) do
    cond do
      not is_nil(args["niche"]) and not is_map(args["niche"]) ->
        {:error, "niche must be a map of theme, age_band, difficulty and line"}

      not is_nil(args["designs"]) and
          not (is_list(args["designs"]) and Enum.all?(args["designs"], &is_binary/1)) ->
        {:error, "designs must be a list of asset id strings"}

      args["designs"] || args["niche"] ->
        case Colouring.register_set(args) do
          {:ok, set} -> Colouring.assemble(set["set_id"])
          error -> error
        end

      true ->
        Colouring.assemble(args["set_id"])
    end
  end

  # ------------------------------------------------------------------
  # Orders (§1.5)

  def order_intake(args), do: Orders.intake(args)

  @doc "One order; without an order_id, lists all orders (§7 get/list pair)."
  def order_get(args) do
    case args["order_id"] do
      nil ->
        {:ok, %{"orders" => Enum.map(Store.list_orders(), &public_order/1)}}

      order_id ->
        case Store.get_order(order_id) do
          {:ok, order} -> {:ok, order}
          :error -> {:error, "unknown order: #{order_id}"}
        end
    end
  end

  def fulfil_plan(args), do: Orders.fulfil_plan(args["order_id"], args)
  def fulfil_submit(args), do: Orders.fulfil_submit(args["order_id"], args)

  # ------------------------------------------------------------------
  # Catalogue (§1.6) + status (§7)

  def catalogue_sync(args), do: Catalogue.sync(args["title_id"], args)

  def status(_args) do
    {:ok,
     %{
       "mode" => Orders.mode(),
       "tools" => length(@tools),
       "reads" => length(@reads),
       "paper_writes" => length(@paper_writes),
       "approval_writes" => 1,
       "profiles" =>
         Enum.map(Profiles.list(), fn p ->
           %{"profile_id" => p["profile_id"], "verified_against" => p["verified_against"]}
         end),
       "pod_credentials" =>
         if(Orders.pod_decision_landed?(),
           do: "present",
           else: "absent — W5 Decision outstanding"
         ),
       "open_gates" => [
         "w5_pod_partner_credentials",
         "amazon_custom_au_verification",
         "live_au_print_quotes"
       ],
       "store" => Store.status()
     }}
  end

  # The list view of an order never carries the personalisation
  # payload (§6.5 data minimisation): a child's name and dedication
  # are visible only on the single-order read the fulfilment flow
  # uses, never in bulk.
  defp public_order(order) do
    personalisation = order["personalisation"] || %{}

    Map.put(order, "personalisation", %{
      "child_name_present" => is_binary(personalisation["child_name"]),
      "dedication_present" => is_binary(personalisation["dedication"]),
      "avatar_variant" => personalisation["avatar_variant"],
      "fields" => personalisation |> Map.keys() |> Enum.sort()
    })
  end

  # ------------------------------------------------------------------

  defp catalogue_payload(title) do
    %{
      "child_name" => title["story_source"]["catalogue_hero"],
      "avatar_variant" => title["story_source"]["catalogue_avatar"],
      "dedication" => ""
    }
  end

  defp fetch_title(nil), do: {:error, "title_id is required"}

  defp fetch_title(title_id) do
    case Store.get_title(title_id) do
      {:ok, title} -> {:ok, title}
      :error -> {:error, "unknown title: #{title_id}"}
    end
  end

  defp public_title(title),
    do:
      Map.drop(title, ["story_source"])
      |> Map.put("story_source_version", title["story_source_version"])
end
