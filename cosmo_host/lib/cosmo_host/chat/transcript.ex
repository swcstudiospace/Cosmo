defmodule CosmoHost.Chat.Transcript do
  @moduledoc """
  What the chat shows of an agent session: its transcript entries
  (`CosmoHost.Agent.transcript/1`) as items, its status as an activity, and the
  title of a chat from its first message.
  """

  alias CosmoHost.Chat.Commands

  @title_limit 60

  # The engine ends a turn the operator stopped or paused as "interrupted".
  @stopped ["interrupted", "cancelled"]

  # How `CosmoHost.Agent.answer_question/4` words the input it records.
  @answer_prefix "Answer to a question the model asked (quoted model text): "
  @answer_marker "\nThe operator's answer: "

  @typedoc """
  One thing in the transcript. Every item has `:id` (unique), `:kind`, `:seq`
  and `:at`; the other keys depend on the kind:

    * `:user` — `:text`, `:input_id`, `:command` (the expanded command, or nil),
      `:attachments` (`[%{path: String.t()}]`, empty when none)
    * `:system`, `:assistant`, `:note` — `:text`
    * `:tool` — `:call_id`, `:name`, `:args`, `:status`, `:output`
    * `:error` — `:reason`, `:detail`
  """
  @type item :: %{
          required(:id) => String.t(),
          required(:kind) => :user | :system | :assistant | :tool | :note | :error,
          required(:seq) => integer(),
          required(:at) => String.t() | nil,
          optional(atom()) => term()
        }

  @type activity ::
          :new
          | :idle
          | :running
          | :planning
          | :awaiting_approval
          | :awaiting_answer
          | :held
          | :paused
          | :failed

  # `order` holds the item ids newest first; `open` the calls without a result,
  # by call id (ids repeat from one turn to another).
  @typep acc :: %{
           order: [String.t()],
           items: %{String.t() => item()},
           open: %{String.t() => String.t()}
         }

  @doc "The items of a transcript, oldest first. A tool call and its result are one item."
  @spec items([map()]) :: [item()]
  def items(entries) do
    acc = Enum.reduce(entries, %{order: [], items: %{}, open: %{}}, &entry/2)
    Enum.reduce(acc.order, [], &[Map.fetch!(acc.items, &1) | &2])
  end

  @doc "What a session is doing, from `CosmoHost.Agent.status/1` (nil: not started)."
  @spec activity(map() | nil) :: activity()
  def activity(nil), do: :new
  def activity(%{"state" => "running"}), do: :running
  def activity(%{"state" => "planning"}), do: :planning
  def activity(%{"state" => "awaiting_approval"}), do: :awaiting_approval
  def activity(%{"state" => "held"}), do: :held
  def activity(%{"state" => "halted"}), do: :paused
  def activity(%{"state" => state}) when state in ["gave_up", "unreadable"], do: :failed
  def activity(%{"state" => "idle", "questions" => [_ | _]}), do: :awaiting_answer

  def activity(%{"state" => "idle"} = status) do
    if status["last_error"] && status["last_reason"] not in @stopped, do: :failed, else: :idle
  end

  def activity(%{}), do: :held

  @doc "The words shown for an activity."
  @spec activity_label(activity()) :: String.t()
  def activity_label(:new), do: "New"
  def activity_label(:idle), do: "Ready"
  def activity_label(:running), do: "Thinking…"
  def activity_label(:planning), do: "Planning…"
  def activity_label(:awaiting_approval), do: "Needs approval"
  def activity_label(:awaiting_answer), do: "Needs your answer"
  def activity_label(:held), do: "Held"
  def activity_label(:paused), do: "Paused"
  def activity_label(:failed), do: "Failed"

  @doc "A chat's title, from the content of its first message."
  @spec title(String.t()) :: String.t()
  def title(content) do
    content
    |> typed()
    |> String.split(["\r\n", "\n", "\r"])
    |> Enum.find_value("New chat", &title_line/1)
  end

  # An expanded command is titled by what was typed, not by its instructions.
  defp typed(content) do
    case Commands.parse_expanded(content) do
      {:ok, %{token: token, args: args}} -> "/" <> token <> " " <> args
      :error -> content
    end
  end

  defp title_line(line) do
    line =
      line
      |> String.replace(~r/\s+/u, " ")
      |> String.replace(~r/\p{Cc}/u, "")
      |> String.trim()

    cond do
      line == "" -> nil
      String.length(line) <= @title_limit -> line
      true -> String.trim_trailing(String.slice(line, 0, @title_limit - 1)) <> "…"
    end
  end

  @spec entry(map(), acc()) :: acc()
  defp entry(%{"kind" => "input", "source" => "runtime"} = entry, acc),
    do: put(acc, item(entry, "m", :system, %{text: entry["content"] || ""}))

  defp entry(%{"kind" => "input"} = entry, acc) do
    {text, attachments} = attached(answered(entry["content"] || ""))

    command =
      case Commands.parse_expanded(text) do
        {:ok, command} -> command
        :error -> nil
      end

    fields = %{text: text, input_id: entry["id"], command: command, attachments: attachments}
    put(acc, item(entry, "m", :user, fields))
  end

  defp entry(%{"kind" => "assistant"} = entry, acc) do
    text = entry["text"] || ""

    acc =
      if String.trim(text) == "",
        do: acc,
        else: put(acc, item(entry, "a", :assistant, %{text: text}))

    Enum.reduce(entry["calls"] || [], acc, &call(&2, entry, &1))
  end

  defp entry(%{"kind" => "tool_result", "id" => call_id} = entry, acc) do
    result = %{status: status(entry["status"]), output: entry["content"]}

    case Map.pop(acc.open, call_id) do
      {nil, _open} ->
        tool = tool(entry, call_id, entry["name"], %{})
        put(acc, Map.merge(tool, result))

      {id, open} ->
        %{acc | open: open, items: Map.update!(acc.items, id, &Map.merge(&1, result))}
    end
  end

  # A "note" is the kernel's reason to end a turn; the turn_end after it says it.
  defp entry(%{"kind" => "turn_end"} = entry, acc) do
    acc = %{acc | items: Enum.reduce(acc.open, acc.items, &not_executed/2), open: %{}}

    case entry do
      %{"completed" => false, "reason" => reason} when reason in @stopped ->
        put(acc, note(entry, "Stopped"))

      %{"completed" => false} ->
        fields = %{reason: entry["reason"], detail: entry["detail"]}
        put(acc, item(entry, "e", :error, fields))

      _completed ->
        acc
    end
  end

  defp entry(_entry, acc), do: acc

  # An answer is shown as what the operator wrote, without the quoted question
  # (encoded, so it holds no newline that could pass for the marker).
  defp answered(@answer_prefix <> rest = text) do
    case String.split(rest, @answer_marker, parts: 2) do
      [_question, answer] -> answer
      [_other] -> text
    end
  end

  defp answered(text), do: text

  # The console wraps files sent with a message in an envelope; the bubble shows
  # the typed text and names the files beside it.
  defp attached(text) do
    case Regex.run(~r/\A<cosmo_attachments>\n(.*?)\n<\/cosmo_attachments>\n\n(.*)\z/s, text) do
      [_whole, block, rest] ->
        attachments =
          Regex.scan(~r/<attachment path="([^"]+)"/, block)
          |> Enum.map(fn [_tag, path] -> %{path: path} end)

        {rest, attachments}

      _other ->
        {text, []}
    end
  end

  defp call(acc, entry, %{"id" => call_id} = call) do
    tool = tool(entry, call_id, call["name"], call["args"] || %{})

    # A call put to the model again under its id: the earlier one never ran.
    items =
      case acc.open do
        %{^call_id => earlier} -> not_executed({call_id, earlier}, acc.items)
        _ -> acc.items
      end

    put(%{acc | items: items, open: Map.put(acc.open, call_id, tool.id)}, tool)
  end

  defp not_executed({_call_id, id}, items),
    do: Map.update!(items, id, &%{&1 | status: "not_executed"})

  defp tool(entry, call_id, name, args) do
    fields = %{call_id: call_id, name: name, args: args, status: "running", output: nil}
    %{item(entry, "t", :tool, fields) | id: "t-#{entry["seq"]}-#{call_id}"}
  end

  # "may_have_had_effects" and "unknown" are calls that did not succeed.
  defp status(status) when status in ["ok", "not_executed"], do: status
  defp status(_status), do: "failed"

  defp note(entry, text), do: item(entry, "n", :note, %{text: text})

  defp item(entry, prefix, kind, fields) do
    seq = entry["seq"]
    Map.merge(fields, %{id: "#{prefix}-#{seq}", kind: kind, seq: seq, at: entry["at"]})
  end

  # An id met again replaces its item where it stands, so ids stay unique.
  defp put(%{items: items} = acc, %{id: id} = item) do
    order = if is_map_key(items, id), do: acc.order, else: [id | acc.order]
    %{acc | order: order, items: Map.put(items, id, item)}
  end
end
