defmodule CosmoHost.Agent.Inbox do
  @moduledoc """
  The durable notice inbox of a session. Notices from background jobs,
  scheduler wakes and child completions are journalled as `"kind" => "inbox"`
  records and removed by `"kind" => "inbox_ack"` records only after the input
  row that delivers them is durable in the journal.

  Below the configured threshold (`:agent_inbox_threshold`, default 4) each
  pending notice is delivered inline as its own continuation input, as before.
  Above it the pending notices are delivered as ONE coalesced continuation row
  listing each notice. Notices stay pending across a restart until a delivery
  row and its ack are journalled.

  `records` are always oldest first for `pending/1` and `count/1`.
  """

  @default_threshold 4
  @fields [
    "type",
    "content",
    "source",
    "lane",
    "key",
    "effort",
    "original",
    "meta",
    "job_id",
    "child_id",
    "turn"
  ]
  @lanes ["steering", "aside", "follow_up", "continuation"]
  @sources ["operator", "runtime"]
  @efforts ["low", "medium", "high"]

  @type notice :: %{String.t() => term()}

  @doc "The coalesce threshold: inline at or below it, coalesced above it."
  @spec threshold(keyword()) :: pos_integer()
  def threshold(opts \\ []) do
    configured =
      Keyword.get(opts, :threshold) ||
        Keyword.get(opts, :inbox_threshold) ||
        Application.get_env(:cosmo_host, :agent_inbox_threshold, @default_threshold)

    if is_integer(configured) and configured > 0, do: configured, else: @default_threshold
  end

  @doc "A new notice record carrying a generated inbox id."
  @spec new(map()) :: map()
  def new(attrs) when is_map(attrs) do
    attrs =
      for {key, value} <- attrs, value != nil, into: %{} do
        {to_string(key), value}
      end

    Map.merge(attrs, %{
      "kind" => "inbox",
      "id" => new_id(),
      "type" => to_string(attrs["type"] || "notice"),
      "content" => attrs["content"],
      "at" => DateTime.to_iso8601(DateTime.utc_now())
    })
  end

  @doc "A notice record with the given type, content and optional metadata."
  @spec notice(term(), String.t(), keyword() | map()) :: map()
  def notice(type, content, opts \\ []) do
    attrs =
      opts
      |> stringify()
      |> Map.put("type", type)
      |> Map.put("content", content)

    new(attrs)
  end

  @doc "Push a notice for `session_id` through the agent host API."
  @spec push(String.t(), term(), String.t(), keyword() | map()) ::
          {:ok, %{String.t() => [String.t()]}} | {:error, term()}
  def push(session_id, type, content, opts \\ []) do
    attrs =
      opts
      |> stringify()
      |> Map.put("type", type)
      |> Map.put("content", content)

    CosmoHost.Agent.inbox_notice(session_id, attrs)
  end

  @doc "The pending notices of `session_id` (oldest first)."
  @spec list(String.t()) :: {:ok, [notice()]} | {:error, term()}
  def list(session_id), do: CosmoHost.Agent.inbox(session_id)

  @doc "Deliver any pending notices of `session_id` now."
  @spec flush(String.t()) :: {:ok, %{String.t() => [String.t()]}} | {:error, term()}
  def flush(session_id), do: CosmoHost.Agent.inbox_flush(session_id)

  @doc "Validate and normalize a notice map or keyword into string-keyed fields."
  @spec normalize(map() | keyword()) :: {:ok, map()} | {:error, atom()}
  def normalize(notice) when is_list(notice) do
    notice
    |> Enum.map(fn {key, value} -> {to_string(key), value} end)
    |> Map.new()
    |> normalize()
  end

  def normalize(notice) when is_map(notice) do
    attrs =
      for {key, value} <- notice, not is_nil(value), into: %{} do
        {to_string(key), value}
      end

    type =
      case attrs["type"] do
        nil -> "notice"
        atom when is_atom(atom) -> Atom.to_string(atom)
        type when is_binary(type) and type != "" -> type
        _other -> nil
      end

    content = attrs["content"]

    cond do
      type == nil ->
        {:error, :invalid_notice}

      not is_binary(content) or content == "" or not String.valid?(content) ->
        {:error, :invalid_notice}

      attrs["lane"] != nil and attrs["lane"] not in @lanes ->
        {:error, :invalid_lane}

      attrs["source"] != nil and attrs["source"] not in @sources ->
        {:error, :invalid_source}

      attrs["effort"] != nil and attrs["effort"] not in @efforts ->
        {:error, :invalid_effort}

      attrs["meta"] != nil and not is_map(attrs["meta"]) ->
        {:error, :invalid_notice}

      true ->
        {:ok,
         attrs
         |> Map.take(@fields)
         |> Map.put("type", type)}
    end
  end

  def normalize(_other), do: {:error, :invalid_notice}

  @doc "The pending notices of `records` (oldest first), with acked notices removed."
  @spec pending([map()]) :: [notice()]
  def pending(records) do
    Enum.reduce(records, [], fn
      %{"kind" => "inbox"} = notice, pending ->
        from = from_record(notice)
        if Enum.any?(pending, &(&1["id"] == from["id"])), do: pending, else: pending ++ [from]

      %{"kind" => "inbox_ack"} = ack, pending ->
        ids = ack_ids(ack)
        Enum.reject(pending, &(&1["id"] in ids))

      _record, pending ->
        pending
    end)
  end

  @doc "How many notices are pending."
  @spec count([map()]) :: non_neg_integer()
  def count(records), do: records |> pending() |> length()

  @doc "The inbox ack record that removes `notices` once their delivery is durable."
  @spec ack_entries([notice()] | [String.t()]) :: [map()]
  def ack_entries(notices) do
    ids =
      Enum.map(notices, fn
        %{"id" => id} -> id
        id when is_binary(id) -> id
      end)

    [%{"kind" => "inbox_ack", "ids" => ids}]
  end

  @doc "Whether pending notices are delivered inline or as one coalesced row."
  @spec delivery([notice()], pos_integer()) :: {:inline, [notice()]} | {:coalesced, [notice()]}
  def delivery(notices, threshold) do
    if length(notices) > threshold, do: {:coalesced, notices}, else: {:inline, notices}
  end

  @doc "One continuation text listing every pending notice."
  @spec coalesce([notice()]) :: String.t()
  def coalesce(notices) do
    lines =
      notices
      |> Enum.with_index(1)
      |> Enum.map(fn {notice, index} ->
        body = notice["content"] |> to_string() |> String.slice(0, 8_000)

        "#{index}. [#{notice["type"] || "notice"}] #{notice["id"]}\n#{body}"
      end)

    "Pending notices (#{length(notices)}):\n" <> Enum.join(lines, "\n\n")
  end

  @doc "The notice record as a plain map with stable fields."
  @spec from_record(map()) :: notice()
  def from_record(notice) do
    Map.put_new(notice, "type", "notice")
  end

  defp ack_ids(%{"ids" => ids}) when is_list(ids), do: ids
  defp ack_ids(%{"id" => id}) when is_binary(id), do: [id]
  defp ack_ids(_ack), do: []

  defp stringify(opts) do
    for {key, value} <- to_map(opts), into: %{}, do: {to_string(key), value}
  end

  defp to_map(opts) when is_map(opts), do: opts
  defp to_map(opts) when is_list(opts), do: Map.new(opts)

  defp new_id,
    do: "inbox-" <> (:crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower))
end
