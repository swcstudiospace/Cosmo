defmodule CosmoHost.Web.Extract do
  @moduledoc """
  Readable text from an HTML page: the article or main part when there is one,
  without scripts, styles, navigation or forms, and the links it holds.
  """

  @skip ~w(script style noscript template svg canvas iframe nav footer aside form button)
  @blocks ~w(address article blockquote br dd div dl dt figcaption figure h1 h2 h3 h4 h5 h6
             header hr li main ol p pre section table td th tr ul)
  @max_links 100

  @doc "The title, text and links of a page."
  @spec readable(String.t(), URI.t()) :: %{String.t() => term()}
  def readable(html, %URI{} = base) do
    document = LazyHTML.from_document(html)
    tree = LazyHTML.to_tree(document)
    title = document |> LazyHTML.query("title") |> LazyHTML.text() |> squeeze_spaces()

    main =
      case find(tree, "article") || find(tree, "main") do
        nil -> tree
        node -> [node]
      end

    %{
      "title" => title,
      "text" => main |> text() |> IO.iodata_to_binary() |> tidy(),
      "links" => main |> links(base) |> Enum.uniq() |> Enum.take(@max_links)
    }
  end

  defp find(nodes, tag) when is_list(nodes), do: Enum.find_value(nodes, &find(&1, tag))
  defp find({tag, _attrs, _children} = node, tag), do: node
  defp find({_other, _attrs, children}, tag), do: find(children, tag)
  defp find(_text, _tag), do: nil

  defp text(nodes) when is_list(nodes), do: Enum.map(nodes, &text/1)
  defp text(value) when is_binary(value), do: String.replace(value, ~r/\s+/u, " ")
  defp text({tag, _attrs, _children}) when tag in @skip or tag == "head", do: []
  defp text({tag, _attrs, children}) when tag in @blocks, do: ["\n", text(children), "\n"]
  defp text({_tag, _attrs, children}), do: text(children)
  defp text(_comment), do: []

  defp links(nodes, base) when is_list(nodes), do: Enum.flat_map(nodes, &links(&1, base))
  defp links({tag, _attrs, _children}, _base) when tag in @skip, do: []

  defp links({"a", attrs, children}, base) do
    case List.keyfind(attrs, "href", 0) do
      {"href", href} -> absolute(href, base) ++ links(children, base)
      nil -> links(children, base)
    end
  end

  defp links({_tag, _attrs, children}, base), do: links(children, base)
  defp links(_other, _base), do: []

  defp absolute(href, base) do
    case URI.new(String.trim(href)) do
      {:ok, uri} ->
        merged = URI.merge(base, uri)
        if merged.scheme in ["http", "https"], do: [URI.to_string(merged)], else: []

      {:error, _} ->
        []
    end
  end

  defp squeeze_spaces(value), do: value |> String.replace(~r/\s+/u, " ") |> String.trim()

  defp tidy(value) do
    value
    |> String.split("\n")
    |> Enum.map(&squeeze_spaces/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("\n")
  end
end
