defmodule CosmoHost.Books.Compose do
  @moduledoc """
  The print composer (DESIGN §1.3): turns a resolved page sequence
  into a print-ready PDF under a named print profile via the
  `books_compose` crate, and preflights it. The preflight verdict is
  a ledger record; a failed preflight *holds* the render — the
  composer never emits a non-conforming PDF as final.
  """

  alias CosmoHost.Books.{Artefacts, Native, Profiles, Store}

  @doc """
  Compose + preflight one resolved edition. Returns
  `{:ok, render}` where render carries the pdf bytes, their content
  ref, the preflight verdict and state (`landed` on pass, `held` on
  a failed preflight).
  """
  @spec render(map(), map(), String.t(), String.t() | nil, float() | nil) ::
          {:ok, map()} | {:error, term()}
  def render(resolution, title, profile_id, order_id \\ nil, distance \\ nil) do
    with {:ok, profile} <- Profiles.get(profile_id) do
      {page_w, page_h} = Profiles.page_pt(profile)

      spec = %{
        "page_w_pt" => page_w,
        "page_h_pt" => page_h,
        "bleed_pt" => profile["bleed_in"] * 72.0,
        "pages" =>
          Enum.map(resolution.pages, fn p ->
            %{"scene" => p.scene, "texts" => p.texts}
          end)
      }

      pdf = Native.compose_pdf(Jason.encode!(spec))

      profile_json =
        Jason.encode!(%{
          "page_min" => profile["page_min"],
          "page_max" => profile["page_max"],
          "page_w_pt" => page_w,
          "page_h_pt" => page_h
        })

      verdict = pdf |> Native.preflight_pdf(profile_json) |> Jason.decode!()

      # W5: the composed bytes are persisted under their content
      # address before the render is recorded — a render record
      # whose pdf_ref retrieves nothing is the gap the W3 workflow
      # proof found, and it does not recur here.
      {:ok, persisted} = Artefacts.persist(pdf)

      render = %{
        "render_id" => Store.new_id("render"),
        "title_id" => title["title_id"],
        "edition_class" => resolution.edition_class,
        "order_id" => order_id,
        "profile_id" => profile_id,
        "profile_version" => profile["profile_version"],
        "variation_fingerprint" => resolution.fingerprint,
        "variation_distance" => distance || resolution[:distance],
        "page_count" => verdict["page_count"],
        "pdf_ref" => Store.content_ref(pdf),
        "pdf_bytes" => byte_size(pdf),
        "pdf_persisted" => persisted["session_copy"] or not is_nil(persisted["path"]),
        "artefact_path" => persisted["path"],
        "artefact_write_error" => persisted["write_error"],
        "preflight" => verdict,
        "state" => if(verdict["ok"], do: "landed", else: "held")
      }

      :ok = Store.put_render(render)
      {:ok, render}
    end
  end

  @doc "The public (byte-free) view of a render record."
  @spec public(map()) :: map()
  def public(render) do
    Map.drop(render, ["pdf"])
  end
end
