defmodule CosmoHostWeb.StructuredComponents do
  @moduledoc """
  Renders structured tool output for chat tool cards: JSON objects as key/value
  rows, arrays of objects as tables, arrays of scalars as lists, XML sections
  with a tag header and readable body, and plain text as a preformatted block.

  Every value goes through HEEx interpolation (never `Phoenix.HTML.raw/1`), and
  rendering is bounded in depth, list length and string size.
  """
  use CosmoHostWeb, :html

  alias CosmoHost.Chat.Structured

  @max_depth 6
  @max_list 50
  @max_string_bytes 4_000
  @max_columns 8
  @inline_string 120

  attr :output, :string, default: nil

  @spec structured_output(map()) :: Phoenix.LiveView.Rendered.t()
  def structured_output(assigns) do
    assigns = assign(assigns, :output, assigns.output || "")

    case Structured.parse(assigns.output) do
      :text ->
        ~H"""
        <pre :if={@output != ""} class="cc-tool-output" phx-no-format>{@output}</pre>
        """

      {:json, term} ->
        assigns = assign(assigns, :value, term)

        ~H"""
        <div class="cc-structured cc-structured-json">
          <.json_value value={@value} depth={0} />
        </div>
        """

      {:xml, sections} ->
        assigns = assign(assigns, :sections, sections)

        ~H"""
        <div class="cc-structured cc-structured-xml">
          <.xml_section :for={section <- @sections} section={section} />
        </div>
        """
    end
  end

  # --- XML -------------------------------------------------------------------

  attr :section, :map, required: true

  def xml_section(assigns) do
    body = assigns.section.body |> String.trim()

    assigns =
      assigns
      |> assign(:body, body)
      |> assign(:multiline, String.contains?(body, "\n"))

    ~H"""
    <div class="cc-xml-section">
      <h4 class="cc-xml-tag">{@section.tag}</h4>
      <pre :if={@multiline} class="cc-xml-body" phx-no-format>{@body}</pre>
      <p :if={!@multiline} class="cc-xml-line">{@body}</p>
    </div>
    """
  end

  # --- JSON ------------------------------------------------------------------

  attr :value, :any, required: true
  attr :depth, :integer, required: true

  def json_value(%{value: value, depth: depth} = assigns) when is_map(value) do
    if depth >= @max_depth do
      assigns = assign(assigns, :encoded, encode_pre(value))

      ~H"""
      <pre class="cc-json-code" phx-no-format>{@encoded}</pre>
      """
    else
      rows = value |> Enum.to_list() |> Enum.sort_by(fn {key, _val} -> key_text(key) end)

      assigns = assign(assigns, :rows, rows)

      ~H"""
      <div class="cc-json-node">
        <dl class="cc-kv">
          <div :for={{key, val} <- @rows} class="cc-kv-row">
            <dt class="cc-kv-key">{key_text(key)}</dt>
            <dd class="cc-kv-val"><.json_value value={val} depth={@depth + 1} /></dd>
          </div>
        </dl>
      </div>
      """
    end
  end

  def json_value(%{value: [], depth: _depth} = assigns) do
    ~H"""
    <span class="cc-json-scalar cc-json-empty">[]</span>
    """
  end

  def json_value(%{value: list, depth: depth} = assigns) when is_list(list) do
    if depth >= @max_depth do
      assigns = assign(assigns, :encoded, encode_pre(list))

      ~H"""
      <pre class="cc-json-code" phx-no-format>{@encoded}</pre>
      """
    else
      total = length(list)
      items = Enum.take(list, @max_list)
      more = total - length(items)

      case table_keys(items) do
        {:ok, all_keys} ->
          keys = Enum.take(all_keys, @max_columns)

          assigns =
            assigns
            |> assign(:keys, keys)
            |> assign(:rows, items)
            |> assign(:more, more)
            |> assign(:hidden_columns, length(all_keys) - length(keys))

          ~H"""
          <div class="cc-json-node">
            <table class="cc-json-table">
              <thead>
                <tr>
                  <th :for={key <- @keys}>{key_text(key)}</th>
                </tr>
              </thead>
              <tbody>
                <tr :for={row <- @rows}>
                  <td :for={key <- @keys}>
                    <.json_value
                      :if={Map.has_key?(row, key)}
                      value={Map.get(row, key)}
                      depth={@depth + 1}
                    />
                    <span :if={!Map.has_key?(row, key)} class="cc-json-missing">—</span>
                  </td>
                </tr>
              </tbody>
            </table>
            <p :if={@hidden_columns > 0} class="cc-muted cc-json-more">
              … {@hidden_columns} more keys
            </p>
            <p :if={@more > 0} class="cc-muted cc-json-more">… {@more} more</p>
          </div>
          """

        :error ->
          assigns = assigns |> assign(:items, items) |> assign(:more, more)

          ~H"""
          <div class="cc-json-node">
            <ul class="cc-json-list">
              <li :for={item <- @items}><.json_value value={item} depth={@depth + 1} /></li>
            </ul>
            <p :if={@more > 0} class="cc-muted cc-json-more">… {@more} more</p>
          </div>
          """
      end
    end
  end

  def json_value(%{value: value, depth: depth} = assigns) when is_binary(value) do
    trimmed = String.trim(value)

    if container_candidate?(trimmed) do
      case Jason.decode(trimmed) do
        {:ok, term} when is_map(term) or is_list(term) ->
          json_value(assigns |> assign(:value, term) |> assign(:depth, depth + 1))

        _other ->
          render_string(assigns, value)
      end
    else
      render_string(assigns, value)
    end
  end

  def json_value(%{value: value} = assigns)
      when is_nil(value) or is_boolean(value) or is_number(value) do
    {text, class} =
      cond do
        is_nil(value) -> {"null", "cc-json-null"}
        is_boolean(value) -> {to_string(value), "cc-json-bool"}
        true -> {to_string(value), "cc-json-number"}
      end

    assigns = assigns |> assign(:text, text) |> assign(:class, class)

    ~H"""
    <span class={["cc-json-scalar", @class]}>{@text}</span>
    """
  end

  def json_value(%{value: value} = assigns) do
    assigns = assign(assigns, :text, clip_bytes(inspect(value), @max_string_bytes))

    ~H"""
    <pre class="cc-json-code" phx-no-format>{@text}</pre>
    """
  end

  defp render_string(assigns, value) do
    clipped = clip_bytes(value, @max_string_bytes)
    assigns = assign(assigns, :text, clipped)

    if String.contains?(clipped, "\n") or byte_size(clipped) > @inline_string do
      ~H"""
      <pre class="cc-json-code" phx-no-format>{@text}</pre>
      """
    else
      ~H"""
      <span class="cc-json-scalar cc-json-string">{@text}</span>
      """
    end
  end

  defp container_candidate?(text) do
    String.starts_with?(text, "{") or String.starts_with?(text, "[")
  end

  defp table_keys([]), do: :error

  defp table_keys(items) do
    if Enum.all?(items, &is_map/1) do
      keys =
        items
        |> Enum.flat_map(fn row -> Enum.map(row, fn {key, _val} -> key end) end)
        |> Enum.uniq()
        |> Enum.sort_by(&key_text/1)

      if keys == [], do: :error, else: {:ok, keys}
    else
      :error
    end
  end

  defp key_text(key) when is_binary(key), do: key
  defp key_text(key) when is_atom(key), do: Atom.to_string(key)
  defp key_text(key) when is_integer(key) or is_float(key), do: to_string(key)
  defp key_text(key), do: inspect(key)

  defp encode_pre(term) do
    encoded =
      try do
        Jason.encode!(term, pretty: true)
      rescue
        _error -> inspect(term)
      end

    clip_bytes(encoded, @max_string_bytes)
  end

  defp clip_bytes(text, max) when is_binary(text) do
    if byte_size(text) <= max do
      text
    else
      <<prefix::binary-size(^max), _rest::binary>> = text
      valid_prefix(prefix) <> "…"
    end
  end

  defp valid_prefix(bin) do
    case :unicode.characters_to_binary(bin) do
      valid when is_binary(valid) -> valid
      {_error, valid, _rest} when is_binary(valid) -> valid
      _other -> ""
    end
  end
end
