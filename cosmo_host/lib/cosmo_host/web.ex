defmodule CosmoHost.Web do
  @moduledoc """
  The web tools: `web_fetch` (the body of a public page or file), `web_extract`
  (its readable text and links), `web_preview_check` (one address's status,
  latency and content hash) and `web_search`.

  Fetching reaches public addresses only (`CosmoHost.Web.Guard`). Search needs
  a provider the operator configures:

      config :cosmo_host, :web_search, searxng_url: "http://127.0.0.1:8888"
      config :cosmo_host, :web_search, brave_key: "..."

  Without one, `web_search` refuses by name.
  """

  alias CosmoHost.Web.{Client, Extract}

  @fetch_limit 2_000_000
  @text_limit 100_000
  @brave_url "https://api.search.brave.com/res/v1/web/search"

  @doc "The body of a public page as text."
  @spec fetch(map()) :: {:ok, map()} | {:error, String.t()}
  def fetch(args) do
    with {:ok, response} <- get(args) do
      {:ok, Map.merge(summary(response), text_field(response.body, response.truncated))}
    end
  end

  @doc "The readable text and links of a public page."
  @spec extract(map()) :: {:ok, map()} | {:error, String.t()}
  def extract(args) do
    with {:ok, response} <- get(args),
         :ok <- require_utf8(response) do
      page =
        if html?(response),
          do: Extract.readable(response.body, URI.parse(response.url)),
          else: %{"title" => "", "text" => response.body, "links" => []}

      {:ok,
       response
       |> summary()
       |> Map.merge(page)
       |> Map.merge(text_field(page["text"], response.truncated))}
    end
  end

  @doc "Check one address without following redirects."
  @spec preview_check(map()) :: {:ok, map()} | {:error, String.t()}
  def preview_check(%{"url" => url} = args) when is_binary(url) do
    expected = Map.get(args, "expect_status", 200)
    started = System.monotonic_time(:millisecond)

    with true <- is_integer(expected) || {:error, "expect_status must be an integer"},
         {:ok, response} <- Client.get(url, @fetch_limit, follow: false) do
      {:ok,
       %{
         "url" => response.url,
         "status" => response.status,
         "expect_status" => expected,
         "ok" => response.status == expected,
         "latency_ms" => System.monotonic_time(:millisecond) - started,
         "sha256" => :crypto.hash(:sha256, response.body) |> Base.encode16(case: :lower),
         "redirect" => response.headers["location"],
         "truncated" => response.truncated
       }}
    end
  end

  def preview_check(_args), do: {:error, "url must be a string"}

  @doc "Search the web with the configured provider."
  @spec search(map()) :: {:ok, map()} | {:error, String.t()}
  def search(%{"query" => query} = args) when is_binary(query) do
    limit = args |> Map.get("limit", 5) |> clamp(1, 20)

    cond do
      String.trim(query) == "" or byte_size(query) > 400 ->
        {:error, "query must be 1 to 400 bytes"}

      url = config(:searxng_url) ->
        searxng(url, query, limit)

      key = config(:brave_key) ->
        brave(key, query, limit)

      true ->
        {:error, "web_search_not_configured: no search provider is set on this host"}
    end
  end

  def search(_args), do: {:error, "query must be a string"}

  defp config(key), do: Application.get_env(:cosmo_host, :web_search, [])[key]

  defp get(%{"url" => url}), do: Client.get(url, @fetch_limit)
  defp get(_args), do: {:error, "url must be a string"}

  defp summary(response) do
    %{
      "url" => response.url,
      "status" => response.status,
      "content_type" => response.headers["content-type"] || ""
    }
  end

  # Text is cut on a character boundary; bytes that are not text are not returned.
  defp text_field(body, truncated) do
    case :unicode.characters_to_binary(binary_part(body, 0, min(byte_size(body), @text_limit))) do
      text when is_binary(text) ->
        %{"text" => text, "truncated" => truncated or byte_size(body) > @text_limit}

      {:incomplete, text, _rest} ->
        %{"text" => text, "truncated" => true}

      {:error, text, _rest} when byte_size(text) > 0 ->
        %{"text" => text, "truncated" => true}

      {:error, _, _} ->
        %{"text" => "", "truncated" => truncated, "binary" => true}
    end
  end

  # A page cut mid-character is still text.
  defp require_utf8(%{body: body}) do
    case :unicode.characters_to_binary(body) do
      text when is_binary(text) -> :ok
      {:incomplete, _, _} -> :ok
      {:error, _, _} -> {:error, "the page is not UTF-8 text"}
    end
  end

  defp html?(response) do
    String.contains?(String.downcase(response.headers["content-type"] || ""), "html")
  end

  defp clamp(value, low, high) when is_integer(value), do: value |> max(low) |> min(high)
  defp clamp(_value, low, _high), do: low

  # The SearXNG address is the operator's own setting, so it may be local.
  defp searxng(base, query, limit) do
    url = base <> "/search?" <> URI.encode_query(%{"q" => query, "format" => "json"})

    with {:ok, body} <- provider_get(url, []) do
      results(body["results"], limit, "content")
    end
  end

  defp brave(key, query, limit) do
    url = @brave_url <> "?" <> URI.encode_query(%{"q" => query, "count" => limit})

    with {:ok, body} <- provider_get(url, [{~c"x-subscription-token", String.to_charlist(key)}]) do
      results(get_in(body, ["web", "results"]), limit, "description")
    end
  end

  defp provider_get(url, headers) do
    request = {String.to_charlist(url), [{~c"accept", ~c"application/json"} | headers]}

    options = [
      autoredirect: false,
      timeout: 15_000,
      ssl: [verify: :verify_peer, cacerts: :public_key.cacerts_get(), depth: 5]
    ]

    case :httpc.request(:get, request, options, body_format: :binary) do
      {:ok, {{_, 200, _}, _, body}} when byte_size(body) <= @fetch_limit ->
        case Jason.decode(body) do
          {:ok, %{} = decoded} -> {:ok, decoded}
          _ -> {:error, "the search provider did not answer with JSON"}
        end

      {:ok, {{_, status, _}, _, _}} ->
        {:error, "the search provider answered #{status}"}

      {:error, _} ->
        {:error, "the search provider did not answer"}
    end
  end

  defp results(list, limit, snippet) when is_list(list) do
    results =
      list
      |> Enum.filter(&is_map/1)
      |> Enum.take(limit)
      |> Enum.map(fn item ->
        %{
          "title" => to_string(item["title"] || ""),
          "url" => to_string(item["url"] || ""),
          "snippet" => String.slice(to_string(item[snippet] || ""), 0, 500)
        }
      end)

    {:ok, %{"results" => results}}
  end

  defp results(_list, _limit, _snippet), do: {:error, "the search provider gave no result list"}
end
