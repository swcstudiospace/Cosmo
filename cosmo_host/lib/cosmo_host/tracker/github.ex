defmodule CosmoHost.Tracker.GitHub do
  @moduledoc """
  One comment per session on the linked issue or pull request, found again by
  a marker, so a retry or a restart edits it instead of adding another.
  Config: `:token`, `:api_url`.
  """

  @behaviour CosmoHost.Tracker

  alias CosmoHost.Tracker
  alias CosmoHost.VendorApi

  @per_page 100
  @max_pages 50

  @impl true
  def upsert(%{"key" => key}, view, config) do
    # A link to a branch only has no thread to write to.
    case Regex.run(~r/\A([\w.-]+\/[\w.-]+)#(\d+)\z/, key) do
      [_, repo, number] -> comment(repo, number, view, config)
      nil -> :ok
    end
  end

  defp comment(repo, number, view, config) do
    marker = "<!-- cosmo:#{view["id"]} -->"

    body =
      Enum.join([marker | Tracker.lines(view, Tracker.heard(:github_actors, "here"))], "\n\n")

    base =
      Keyword.get(config, :api_url, "https://api.github.com") <> "/repos/" <> repo <> "/issues"

    thread = "#{base}/#{number}/comments"

    case find(thread, marker, config, 1) do
      {:ok, nil} -> write(:post, thread, body, config)
      {:ok, %{"body" => ^body}} -> :ok
      {:ok, %{"id" => id}} -> write(:patch, "#{base}/comments/#{id}", body, config)
      {:error, _} = error -> error
    end
  end

  # A truncated search must not end in a second comment.
  defp find(_thread, _marker, _config, page) when page > @max_pages,
    do: {:error, "GitHub thread has too many comments to search"}

  defp find(thread, marker, config, page) do
    url = "#{thread}?per_page=#{@per_page}&page=#{page}"

    case VendorApi.request("GitHub", :get, url, config[:token]) do
      {:ok, comments} when is_list(comments) ->
        found = Enum.find(comments, &String.starts_with?(&1["body"] || "", marker))

        cond do
          found -> {:ok, found}
          length(comments) < @per_page -> {:ok, nil}
          true -> find(thread, marker, config, page + 1)
        end

      {:ok, _other} ->
        {:error, "GitHub sent no comment list"}

      {:error, _} = error ->
        error
    end
  end

  defp write(method, url, body, config) do
    with {:ok, _} <- VendorApi.request("GitHub", method, url, config[:token], %{body: body}),
         do: :ok
  end
end
