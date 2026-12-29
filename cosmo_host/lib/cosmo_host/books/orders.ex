defmodule CosmoHost.Books.Orders do
  @moduledoc """
  Orders and the fulfilment boundary (DESIGN §1.5): personalisation
  order intake creates the order node and its render job; the
  fulfilment plan is a per-order print file + manifest handed to a
  POD partner adapter — in paper mode the adapter produces the
  manifest and stops. Live submission (`book_fulfil_submit`) is the
  toolset's one approval-write: it requires `"approved" => true`, a
  non-paper mode, and the W5 owner Decision (POD partner account +
  credentials); until that Decision lands it refuses structurally,
  naming the gate.

  Returns posture encoded in the order record (§1.5): custom goods
  are non-returnable for change of mind, but Australian Consumer
  Law guarantees cannot be excluded — the confirmation copy carries
  the compliant wording, never a blanket "no refunds".
  """

  alias CosmoHost.Books.{Artefacts, Compose, RenderGate, Store, Story}

  @returns_copy "This is a personalised, made-to-order item: we don't accept returns for change of mind. Nothing in this policy excludes your rights under Australian Consumer Law — if the item has a major failure you are entitled to a replacement or refund."

  @doc "The mode the toolset operates in: paper until the W5 Decision flips it."
  def mode, do: Application.get_env(:cosmo_host, :books_mode, "paper")

  @doc "Whether the W5 POD credential Decision has landed (placeholder presence only)."
  def pod_decision_landed?,
    do: Application.get_env(:cosmo_host, :books_pod_decision, false)

  @doc """
  Intake one personalisation order: validate the payload, resolve +
  render the personalised edition under the order's profile
  (default `bookvault_au_pb_85x85`), and record the order.
  """
  @spec intake(map()) :: {:ok, map()} | {:error, term()}
  def intake(args) do
    title_id = args["title_id"]
    payload = args["personalisation"] || %{}
    profile_id = args["profile_id"] || "bookvault_au_pb_85x85"
    channel = args["channel"] || "own_checkout"

    order_id = Store.new_id("order")

    with {:ok, title} <- fetch_title(title_id),
         {:ok, scan} <- Story.validate_payload(payload),
         {:ok, editions} <- Story.resolve_editions(title["story_source"], payload),
         :ok <- RenderGate.check(title, editions.personalised, payload["avatar_variant"]),
         {:ok, render} <-
           Compose.render(editions.personalised, title, profile_id, order_id, editions.distance) do
      order = %{
        "order_id" => order_id,
        "node_id" => Store.new_id("node"),
        "title_id" => title_id,
        "channel" => channel,
        "personalisation" => payload,
        "render_id" => render["render_id"],
        "fulfil_state" =>
          if(render["state"] == "landed", do: "rendered", else: "preflight_failed"),
        "partner" => nil,
        "partner_ref" => nil,
        "returns_copy" => @returns_copy,
        "review_flags" => scan["flags"],
        "last_event" => "intaken"
      }

      :ok = Store.put_order(order)

      {:ok,
       %{
         "order" => order,
         "render" => Compose.public(render),
         "variation_distance" => editions.distance
       }}
    end
  end

  @doc """
  Produce the POD submission manifest for an order (paper-write):
  partner, print-file ref, and the cost basis labelled
  sourced/assumed. Live AU print quotes are a W5 gate — the cost
  basis here is `assumed` until then.
  """
  @spec fulfil_plan(String.t(), map()) :: {:ok, map()} | {:error, term()}
  def fulfil_plan(order_id, args \\ %{}) do
    with {:ok, order} <- fetch_order(order_id),
         {:ok, render} <- fetch_render(order["render_id"]),
         :ok <- check_plannable(order, render),
         {:ok, print_bytes} <- fetch_print_file(render) do
      partner = args["partner"] || "bookvault"

      manifest = %{
        "order_id" => order_id,
        "partner" => partner,
        "file_ref" => render["pdf_ref"],
        "file_bytes" => byte_size(print_bytes),
        "file_verified" => true,
        "artefact_path" => Artefacts.path_for(render["pdf_ref"]),
        "profile_id" => render["profile_id"],
        "page_count" => render["page_count"],
        "cost_basis" => "assumed — live AU print quote is a W5 gate",
        "mode" => mode(),
        "state" => "plan_made"
      }

      :ok =
        Store.put_order(
          Map.merge(order, %{
            "fulfil_state" => "plan_made",
            "partner" => partner,
            "last_event" => "plan_made",
            "manifest" => manifest
          })
        )

      {:ok, manifest}
    end
  end

  @doc """
  Submit a planned order to the POD partner — the approval-write.
  Refuses, in order: without `"approved" => true`; in paper mode;
  while the W5 credential Decision is outstanding. Each refusal is
  structured and names its gate.
  """
  @spec fulfil_submit(String.t(), map()) :: {:error, String.t()} | {:ok, map()}
  def fulfil_submit(order_id, args) do
    cond do
      args["approved"] != true ->
        {:error,
         "approval_required: book_fulfil_submit requires approval — re-run with \"approved\" => true once the operator has approved; nothing was submitted"}

      mode() == "paper" ->
        {:error,
         "paper_mode: book_fulfil_submit is refused in paper mode — live submission waits on the W5 owner Decision (POD partner account + credentials) and an explicit mode flip; nothing was submitted"}

      not pod_decision_landed?() ->
        {:error,
         "w5_decision_outstanding: no POD partner credentials are configured — the W5 owner Decision (BookVault first) must land before any live submission; nothing was submitted"}

      true ->
        case fetch_order(order_id) do
          {:ok, order} ->
            if order["fulfil_state"] == "plan_made" do
              {:error,
               "no_pod_adapter: no POD partner adapter is configured in this build, so no partner reference exists to record — a submitted state is never fabricated. Live submission lands with the W5 partner adapter; nothing was submitted"}
            else
              {:error, "order #{order_id} has no fulfilment plan — run book_fulfil_plan first"}
            end

          {:error, _} = error ->
            error
        end
    end
  end

  # A held render (failed preflight) can never be planned, and an
  # order can only be planned from rendered / plan_made — planning
  # must not launder a held render or rewind a submitted order.
  defp check_plannable(order, render) do
    cond do
      render["state"] != "landed" ->
        {:error,
         "render #{render["render_id"]} is #{render["state"]} (preflight did not pass) — a held render cannot be planned for fulfilment"}

      order["fulfil_state"] not in ["rendered", "plan_made"] ->
        {:error,
         "order #{order["order_id"]} cannot be planned from fulfil_state #{order["fulfil_state"]}"}

      true ->
        :ok
    end
  end

  defp fetch_title(nil), do: {:error, "title_id is required"}

  defp fetch_title(title_id) do
    case Store.get_title(title_id) do
      {:ok, title} -> {:ok, title}
      :error -> {:error, "unknown title: #{title_id}"}
    end
  end

  defp fetch_order(order_id) do
    case Store.get_order(order_id) do
      {:ok, order} -> {:ok, order}
      :error -> {:error, "unknown order: #{order_id}"}
    end
  end

  # W5: a fulfilment plan may only reference a print file whose
  # bytes are actually held and hash-verified under the render's
  # content ref — a manifest pointing at dropped bytes is the
  # runtime-proven W3 gap, and planning against it is refused.
  defp fetch_print_file(render) do
    case Artefacts.fetch(render["pdf_ref"]) do
      {:ok, bytes} ->
        {:ok, bytes}

      {:error, reason} ->
        {:error, "cannot plan fulfilment for render #{render["render_id"]}: #{reason}"}
    end
  end

  defp fetch_render(render_id) do
    case Store.get_render(render_id) do
      {:ok, render} -> {:ok, render}
      :error -> {:error, "order has no render on record"}
    end
  end
end
