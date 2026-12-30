defmodule CosmoHost.Chat.Import.Records do
  @moduledoc """
  Builds journal records for an imported conversation.

  Importers normalise what they read (Claude Code JSONL, Muse session logs) into
  a flat list of events and this module turns them into the same journal shape
  a native session writes: a `session` record, then one turn per user message
  (`turn_start`, `input`, the assistant and tool_result records of the turn, and
  `turn_end`). The chat's transcript, status and continuation then work like a
  native session's.

  Event shapes (maps with atom keys):

    * `%{role: :user, text: String.t(), at: String.t() | nil}` — a user message;
      starts a new turn.
    * `%{role: :assistant, text: String.t() | nil, calls: [call()], at: ...}` —
      assistant text and/or tool calls. An event with neither text nor calls is
      skipped.
    * `%{role: :tool_result, id: String.t(), name: String.t() | nil,
       status: String.t(), content: String.t(), at: ...}` — the result of one
      tool call. A result without a matching call still renders as its own tool
      item, so `name` is kept.

  `call()` is `%{"id" => String.t(), "name" => String.t(), "args" => term()}`
  with plain maps as args. Timestamps are ISO 8601 strings; an event without
  one takes the previous event's timestamp, else the session's first, else now.
  """

  @max_model_calls 32

  @type call :: %{required(String.t()) => term()}

  @type event :: %{
          required(:role) => :user | :assistant | :tool_result,
          optional(:text) => String.t() | nil,
          optional(:calls) => [call()],
          optional(:id) => String.t(),
          optional(:name) => String.t() | nil,
          optional(:status) => String.t(),
          optional(:content) => String.t(),
          optional(:at) => String.t() | nil
        }

  @doc """
  The journal records for a conversation: `[session | records]`, numbered from
  `seq` 1 and turn 1.
  """
  @spec build(String.t(), String.t(), [event()]) :: [map()]
  def build(id, title, events) when is_binary(id) and is_binary(title) and is_list(events) do
    events = events |> Enum.reject(&blank?/1) |> with_times(now())

    first_at =
      case events do
        [%{at: at} | _] -> at
        [] -> now()
      end

    session = %{
      "kind" => "session",
      "title" => title,
      "owner" => "operator",
      "kind_of" => "primary",
      "depth" => 0,
      "parent" => nil,
      "provider" => nil,
      "max_model_calls" => @max_model_calls,
      "fixed_calls" => false,
      "budgets" => %{},
      "tools" => [],
      "decisions" => %{},
      "links" => [],
      "seq" => 1,
      "turn" => 0,
      "at" => first_at
    }

    {reversed, _seq} =
      events
      |> turns()
      |> Enum.with_index(1)
      |> Enum.reduce({[], 2}, fn {turn, n}, {acc, seq} ->
        {entries, seq} = turn_records(id, turn, n, seq)
        {Enum.reverse(entries) ++ acc, seq}
      end)

    [session | Enum.reverse(reversed)]
  end

  @doc "The input id of turn `n` of the imported session `id`."
  @spec input_id(String.t(), pos_integer()) :: String.t()
  def input_id(id, turn) do
    digest = :crypto.hash(:md5, id <> ":turn:" <> Integer.to_string(turn))
    "in-" <> Base.encode16(binary_part(digest, 0, 8), case: :lower)
  end

  # -- turns ------------------------------------------------------------------

  defp blank?(%{role: :assistant} = event) do
    text_blank?(event[:text]) and event[:calls] in [nil, []]
  end

  defp blank?(%{role: :user} = event), do: text_blank?(event[:text])
  defp blank?(_event), do: false

  defp text_blank?(text) when is_binary(text), do: String.trim(text) == ""
  defp text_blank?(_text), do: true

  # A new user message closes the current turn; everything else joins it.
  defp turns(events) do
    {done, current} =
      Enum.reduce(events, {[], nil}, fn
        %{role: :user} = event, {done, nil} ->
          {done, %{user: event, body: []}}

        %{role: :user} = event, {done, current} ->
          {[finish(current) | done], %{user: event, body: []}}

        event, {done, nil} ->
          {done, %{user: nil, body: [event]}}

        event, {done, current} ->
          {done, %{current | body: [event | current.body]}}
      end)

    done = if current, do: [finish(current) | done], else: done
    Enum.reverse(done)
  end

  defp finish(current), do: %{user: current.user, body: Enum.reverse(current.body)}

  defp turn_records(id, turn, n, seq) do
    events = [turn.user | turn.body] |> Enum.reject(&is_nil/1)
    start_at = events |> List.first() |> Map.get(:at)
    end_at = events |> List.last() |> Map.get(:at) || start_at

    start = %{
      "kind" => "turn_start",
      "turn" => n,
      "node_id" => "agent-#{id}/turn-#{n}",
      "effort" => nil,
      "seq" => seq,
      "at" => start_at
    }

    {entries, seq} =
      case turn.user do
        nil ->
          {[start], seq + 1}

        user ->
          input = %{
            "kind" => "input",
            "id" => input_id(id, n),
            "content" => user.text,
            "source" => "operator",
            "lane" => "follow_up",
            "turn" => n,
            "seq" => seq + 1,
            "at" => user.at
          }

          {[start, input], seq + 2}
      end

    {entries, seq} =
      Enum.reduce(turn.body, {entries, seq}, fn event, {entries, seq} ->
        record = body_record(event, n, seq)
        {entries ++ [record], seq + 1}
      end)

    ending = %{
      "kind" => "turn_end",
      "turn" => n,
      "completed" => true,
      "reason" => "text_response",
      "seq" => seq,
      "at" => end_at
    }

    {entries ++ [ending], seq + 1}
  end

  defp body_record(%{role: :assistant} = event, turn, seq) do
    %{
      "kind" => "assistant",
      "turn" => turn,
      "text" => event[:text] || "",
      "calls" => event[:calls] || [],
      "seq" => seq,
      "at" => event[:at]
    }
  end

  defp body_record(%{role: :tool_result} = event, turn, seq) do
    %{
      "kind" => "tool_result",
      "turn" => turn,
      "id" => event[:id],
      "name" => event[:name] || "",
      "status" => event[:status] || "ok",
      "content" => event[:content] || "",
      "seq" => seq,
      "at" => event[:at]
    }
  end

  # -- timestamps -------------------------------------------------------------

  # Events arrive oldest first. A missing timestamp inherits the previous one;
  # leading events without one inherit the first timestamp that follows.
  defp with_times(events, fallback) do
    {filled, _last} =
      Enum.map_reduce(Enum.reverse(events), fallback, fn event, next ->
        at = event[:at] || next
        {Map.put(event, :at, at), at}
      end)

    filled |> Enum.reverse() |> Enum.map(&Map.put(&1, :at, &1[:at] || fallback))
  end

  defp now, do: DateTime.to_iso8601(DateTime.utc_now())
end
