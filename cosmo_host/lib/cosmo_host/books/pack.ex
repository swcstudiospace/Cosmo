defmodule CosmoHost.Books.Pack do
  @moduledoc """
  The KDP publishing pack (DESIGN §1.6, W5): a per-edition,
  human-executed publishing bundle — KDP itself is a manual
  boundary and no part of this pack automates it. The pack is
  emitted from the *persisted* artefact bytes (W5 persistence):
  the interior PDF is retrieved by its content ref and
  hash-verified before it enters the pack, so a pack can never
  ship a `file_ref` whose bytes the toolset no longer holds.

  Pack contents:

    * the final interior PDF (the catalogue render's persisted
      bytes, ref + size + verification state);
    * a cover PDF composed at the edition's print-profile trim
      and persisted under its own content ref (KDP's cover
      template verification stays a manual checklist step — the
      pack says so, it does not fake a cover preflight);
    * a metadata sheet carrying the §6 compliance results: the
      metadata blocklist scan, the AI-disclosure answers derived
      from asset origins, the reading-age match, and the
      duplicate-content guard state;
    * a step checklist for the human at the KDP console.

  When an artefact directory is configured (the
  `CosmoHost.Books.Artefacts` write-through), the pack files are
  also written under `<dir>/kdp-pack-<sku>/` — interior.pdf,
  cover.pdf, metadata_sheet.json, checklist.txt — atomically.
  Unset, the pack is returned as data with `written: false`.
  """

  alias CosmoHost.Books.{Artefacts, Compliance, Compose, Native, Profiles, Store}

  @checklist [
    "Upload interior.pdf and cover.pdf in KDP (manual boundary, §1.6 — no KDP automation)",
    "Answer the AI-content disclosure questions from metadata_sheet.disclosure",
    "Confirm the keyword set passed the §6 metadata scan (metadata_sheet.compliance)",
    "Verify the cover against the KDP cover template for the trim (the pack composes at profile trim; template verification is this manual step)",
    "Preview in KDP Print Previewer before publishing"
  ]

  def checklist, do: @checklist

  @doc """
  Build the publishing pack for a landed catalogue render.
  `{:error, reason}` when the render's persisted bytes cannot
  be retrieved and verified — the pack refuses rather than
  pointing at bytes that do not exist.
  """
  @spec build(map(), map(), map()) :: {:ok, map()} | {:error, String.t()}
  def build(title, render, args \\ %{}) do
    metadata =
      args["metadata"] ||
        %{"title" => title["title_id"], "age_band" => title["age_band"]}

    assets = Store.list_assets(%{"title_id" => title["title_id"], "kind" => nil})
    compliance = Compliance.profile_run(title, assets, metadata)

    with :ok <- check_compliance(compliance),
         {:ok, interior} <- Artefacts.fetch(render["pdf_ref"]),
         {:ok, cover} <- cover(title, render) do
      sheet = %{
        "title_id" => title["title_id"],
        "sku" => title["catalogue_sku"],
        "age_band" => title["age_band"],
        "profile_id" => render["profile_id"],
        "keywords" => metadata["keywords"] || [],
        "disclosure" => Compliance.disclosure(assets),
        "compliance" => compliance
      }

      interior_view = %{
        "file_ref" => render["pdf_ref"],
        "bytes" => byte_size(interior),
        "verified" => true,
        "path" => Artefacts.path_for(render["pdf_ref"])
      }

      files = write_pack_files(title, interior, cover.bytes, sheet)

      {:ok,
       %{
         "render" => Compose.public(render),
         "metadata_sheet" => sheet,
         "checklist" => @checklist,
         "interior_pdf" => interior_view,
         "cover_pdf" => Map.drop(cover, [:bytes]),
         "compliance" => compliance,
         "pack_files" => files
       }}
    end
  end

  # §6 enforcement at pack emission (review F-1): a refused
  # compliance run refuses the pack. render_catalogue pre-checks
  # the same metadata before rendering; this gate is the pack's
  # own, so no caller can emit a pack over a refused profile.
  defp check_compliance(compliance) do
    if compliance["status"] == "pass" do
      :ok
    else
      {:error,
       "compliance profile refused the publishing pack (§6): metadata_scan=#{compliance["metadata_scan"]["status"]} #{inspect(compliance["metadata_scan"]["hits"])}, reading_age=#{compliance["reading_age"]["status"]}"}
    end
  end

  # The cover is a single composed page at the edition's profile
  # geometry, persisted like every composed PDF. It carries no
  # preflight verdict: the interior page-count rules do not apply
  # to a cover, and claiming a pass would be fabrication — KDP
  # template verification is on the checklist instead.
  defp cover(title, render) do
    with {:ok, profile} <- Profiles.get(render["profile_id"]) do
      {page_w, page_h} = Profiles.page_pt(profile)

      spec = %{
        "page_w_pt" => page_w,
        "page_h_pt" => page_h,
        "bleed_pt" => profile["bleed_in"] * 72.0,
        "pages" => [
          %{
            "scene" => "cover",
            "texts" => [
              title["title_id"],
              "Catalogue edition #{title["catalogue_sku"]}"
            ]
          }
        ]
      }

      pdf = Native.compose_pdf(Jason.encode!(spec))

      case Artefacts.persist(pdf) do
        {:ok, persisted} ->
          {:ok,
           %{
             "file_ref" => persisted["ref"],
             "bytes" => persisted["bytes"],
             "path" => persisted["path"],
             "profile_id" => render["profile_id"],
             "note" =>
               "cover composed at the edition's profile trim and persisted by content ref; KDP cover-template verification is a manual checklist step (§1.6)",
             bytes: pdf
           }}
      end
    end
  end

  defp write_pack_files(title, interior, cover_bytes, sheet) do
    case Artefacts.dir() do
      nil ->
        %{
          "written" => false,
          "reason" => "no artefact directory configured — pack returned as data only"
        }

      dir ->
        pack_dir = Path.join(dir, "kdp-pack-#{safe_stem(title["catalogue_sku"])}")

        files = %{
          "interior.pdf" => interior,
          "cover.pdf" => cover_bytes,
          "metadata_sheet.json" => Jason.encode!(sheet, pretty: true),
          "checklist.txt" => Enum.join(@checklist, "\n") <> "\n"
        }

        results =
          Enum.map(files, fn {name, bytes} ->
            path = Path.join(pack_dir, name)
            {name, path, atomic_write(path, bytes)}
          end)

        failures =
          Enum.filter(results, fn {_n, _p, r} -> r != :ok end)
          |> Enum.map(fn {n, _p, {:error, reason}} -> "#{n}: #{inspect(reason)}" end)

        %{
          "written" => failures == [],
          "dir" => pack_dir,
          "paths" => Map.new(results, fn {n, p, _r} -> {n, p} end),
          "errors" => failures
        }
    end
  end

  # A SKU becomes a directory name (review F-6): an empty,
  # dot-only or over-long stem would collide distinct editions
  # onto one pack dir or fail the write — those fall back to a
  # hash-suffixed stem, unique per SKU.
  defp safe_stem(value) do
    original = to_string(value)

    stem =
      original
      |> String.replace(~r/\.\.+/, "_")
      |> String.replace(~r/[^A-Za-z0-9._-]/, "_")

    # The fallback is judged on the ORIGINAL value and on what
    # sanitisation leaves (review F-12): a dot-only or
    # punctuation-only SKU ("..", "...", "/") sanitises to "_"
    # or "" — a stem shared by every such SKU — so those take
    # the per-SKU hash stem, as do over-long stems.
    if String.trim(original, ".") == "" or stem == "" or
         String.trim(stem, "_") == "" or byte_size(stem) > 100 do
      hash =
        :crypto.hash(:sha256, original)
        |> Base.encode16(case: :lower)
        |> binary_part(0, 12)

      "sku-#{hash}"
    else
      stem
    end
  end

  defp atomic_write(path, bytes) do
    tmp = path <> ".tmp-#{System.unique_integer([:positive])}"

    with :ok <- File.mkdir_p(Path.dirname(path)),
         :ok <- File.write(tmp, bytes),
         :ok <- File.rename(tmp, path) do
      :ok
    else
      {:error, reason} ->
        File.rm(tmp)
        {:error, reason}
    end
  end
end
