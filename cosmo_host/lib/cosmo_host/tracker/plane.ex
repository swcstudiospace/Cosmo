defmodule CosmoHost.Tracker.Plane do
  @moduledoc """
  One sub-issue per session under the linked Plane issue, found again by its
  external id. Plane has no blocked state group, so "blocked" is in the name
  and text and the column is `started` until the work completes.
  Config: `:token`, `:workspace`, `:api_url`.

  The REST API is used: the Ultrathink loopback endpoint serves no Plane tools.
  """

  @behaviour CosmoHost.Tracker

  alias CosmoHost.Tracker
  alias CosmoHost.VendorApi

  @source "cosmo"

  @impl true
  def upsert(%{"key" => key}, view, config) do
    if Regex.match?(~r/\A\w{1,12}-\d{1,9}\z/, key),
      do: sub_issue(String.upcase(key), view, config),
      else: :ok
  end

  defp sub_issue(key, view, config) do
    root =
      Keyword.get(config, :api_url, "https://api.plane.so") <>
        "/api/v1/workspaces/" <> URI.encode(config[:workspace], &URI.char_unreserved?/1) <> "/"

    with {:ok, %{"id" => parent, "project" => project}} <-
           get(root <> "work-items/#{key}/", config),
         items = root <> "projects/#{id_of(project)}/work-items/",
         {:ok, states} <- get(root <> "projects/#{id_of(project)}/states/", config),
         {:ok, state} <- state_in(states, column(view)),
         {:ok, existing} <- find(items, view["id"], config) do
      row = %{
        name: "#{view["id"]}: #{Tracker.state_text(view)}",
        # A comment reaches the session on the linked issue, not on this sub-issue.
        description_html: html(view, Tracker.heard(:plane_actors, "on #{key}")),
        state: state,
        parent: parent,
        external_source: @source,
        external_id: view["id"]
      }

      case existing do
        nil -> write(:post, items, row, config)
        id -> write(:patch, items <> "#{id}/", row, config)
      end
    else
      {:ok, _unexpected} -> {:error, "Plane sent an unexpected reply for #{key}"}
      {:error, _} = error -> error
    end
  end

  defp column(view), do: if(Tracker.completed?(view), do: "completed", else: "started")

  defp html(view, place) do
    Enum.map_join(Tracker.lines(view, place), &("<p>" <> Plug.HTML.html_escape(&1) <> "</p>"))
  end

  defp id_of(%{"id" => id}), do: id
  defp id_of(id), do: id

  defp state_in(%{"results" => states}, group), do: state_in(states, group)

  defp state_in(states, group) when is_list(states) do
    case states |> Enum.filter(&(&1["group"] == group)) |> Enum.sort_by(& &1["sequence"]) do
      [%{"id" => id} | _] -> {:ok, id}
      [] -> {:error, "Plane project has no #{group} state"}
    end
  end

  defp state_in(_reply, _group), do: {:error, "Plane sent no state list"}

  # Plane answers the lookup with the one item, or 404; rows are checked anyway.
  defp find(items, session_id, config) do
    url = items <> "?" <> URI.encode_query(external_source: @source, external_id: session_id)

    case VendorApi.exchange("Plane", :get, url, auth(config)) do
      {:ok, 404, _} ->
        {:ok, nil}

      {:ok, status, reply} when status in 200..299 ->
        rows =
          case reply do
            %{"results" => rows} -> rows
            row -> [row]
          end

        row = Enum.find(rows, &(&1["external_id"] == session_id))
        {:ok, row && row["id"]}

      {:ok, status, reply} ->
        {:error, VendorApi.refusal("Plane", status, reply)}

      {:error, _} = error ->
        error
    end
  end

  defp get(url, config), do: call(:get, url, nil, config)

  defp write(method, url, row, config) do
    with {:ok, _} <- call(method, url, row, config), do: :ok
  end

  defp call(method, url, body, config) do
    case VendorApi.exchange("Plane", method, url, auth(config), body) do
      {:ok, status, reply} when status in 200..299 -> {:ok, reply}
      {:ok, status, reply} -> {:error, VendorApi.refusal("Plane", status, reply)}
      {:error, _} = error -> error
    end
  end

  defp auth(config), do: {"x-api-key", config[:token]}
end
