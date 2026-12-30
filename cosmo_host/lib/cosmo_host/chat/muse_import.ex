defmodule CosmoHost.Chat.MuseImport do
  @moduledoc """
  Imports Muse conversations from its session logs into chats.

  Each session log lives at
  `~/.local/share/muse/sessions/YYYY/MM/DD/<session-uuid>/session.jsonl`. A line
  is either a plain JSON record or a retained frame whose children carry their
  records as JSON strings. The records are flattened, ordered by `sequence` and
  turned into a flat list of events for `CosmoHost.Chat.Import.Records`: user
  messages, assistant text, tool calls and tool results. The tool calls and
  results render with the chat's existing tool cards.

  Importing is idempotent: an existing chat or journal is skipped.
  """

  require Logger

  alias CosmoHost.Agent.Journal
  alias CosmoHost.Chat
  alias CosmoHost.Chat.Import.Records

  @default_dir "~/.local/share/muse/sessions"
  @default_limit 200
  @max_bytes 20_000
  @title_limit 120
  @default_project "Muse"
  @generic_project_names ~w(tmp repos src)
  @fallback_title "Muse conversation"

  # A raw line can only contribute records for these payload kinds, and the
  # substrings survive JSON string escaping in retained-frame children.
  @relevant_markers [
    "runtime.user_intent.accepted",
    "assistant_message_committed",
    "assistant_tool_calls_committed",
    "tool_result_batch_committed",
    "runtime.session.metadata",
    "session.name.changed",
    "session_start",
    "runtime.command_intake.received"
  ]

  @type result :: %{
          imported: non_neg_integer(),
          skipped: non_neg_integer(),
          failed: non_neg_integer(),
          chats: [%{id: String.t(), title: String.t()}]
        }

  @doc """
  Import Muse sessions from `dir`, defaulting to the configured
  `:muse_sessions_dir` or `~/.local/share/muse/sessions`. At most `:limit`
  sessions (newest first, default 200) are considered. A missing directory is
  an empty result, not an error.
  """
  @spec muse(Path.t() | nil, keyword()) :: {:ok, result()} | {:error, term()}
  def muse(dir \\ nil, opts \\ []) do
    dir =
      dir || Application.get_env(:cosmo_host, :muse_sessions_dir) ||
        Path.expand(@default_dir)

    journal = Keyword.get(opts, :journal, Journal.default())
    limit = normalize_limit(Keyword.get(opts, :limit, @default_limit))

    if directory?(dir) do
      acc =
        dir
        |> discover(limit)
        |> Enum.reduce(zero(), &import_file(&1, journal, &2))

      {:ok, acc}
    else
      {:ok, zero()}
    end
  end

  defp zero, do: %{imported: 0, skipped: 0, failed: 0, chats: []}

  defp directory?(dir), do: is_binary(dir) and File.dir?(dir)

  defp normalize_limit(limit) when is_integer(limit) and limit >= 0, do: limit
  defp normalize_limit(_limit), do: @default_limit

  # -- discovery --------------------------------------------------------------

  # Walk the YYYY/MM/DD/<session>/session.jsonl tree newest first: years, months
  # and days descending, and sessions within a day by session.jsonl mtime
  # descending. Stop once `limit` files are collected so the cost is bounded by
  # the imported sessions rather than the whole sessions directory. Unreadable
  # or missing directories contribute nothing.
  defp discover(_dir, limit) when limit <= 0, do: []

  defp discover(dir, limit) do
    {_remaining, reversed} =
      Enum.reduce_while(numbered_dirs(dir, ~r/^\d{4}$/), {limit, []}, fn year, {remaining, acc} ->
        {remaining, acc} = collect_months(year, remaining, acc)

        if remaining == 0 do
          {:halt, {remaining, acc}}
        else
          {:cont, {remaining, acc}}
        end
      end)

    Enum.reverse(reversed)
  end

  defp collect_months(year_dir, remaining, acc) do
    Enum.reduce_while(numbered_dirs(year_dir, ~r/^\d{2}$/), {remaining, acc}, fn month,
                                                                                 {remaining, acc} ->
      {remaining, acc} = collect_days(month, remaining, acc)

      if remaining == 0 do
        {:halt, {remaining, acc}}
      else
        {:cont, {remaining, acc}}
      end
    end)
  end

  defp collect_days(month_dir, remaining, acc) do
    Enum.reduce_while(numbered_dirs(month_dir, ~r/^\d{2}$/), {remaining, acc}, fn day,
                                                                                  {remaining, acc} ->
      {remaining, acc} = collect_sessions(day, remaining, acc)

      if remaining == 0 do
        {:halt, {remaining, acc}}
      else
        {:cont, {remaining, acc}}
      end
    end)
  end

  defp collect_sessions(day_dir, remaining, acc) do
    candidates =
      day_dir
      |> entries()
      |> Enum.filter(&File.dir?/1)
      |> Enum.flat_map(fn session_dir ->
        path = Path.join(session_dir, "session.jsonl")

        case File.stat(path, time: :posix) do
          {:ok, %{type: :regular, mtime: mtime}} -> [{path, mtime}]
          _other -> []
        end
      end)
      |> Enum.sort_by(fn {path, mtime} -> {mtime, path} end, :desc)

    taken = Enum.take(candidates, remaining)
    paths = Enum.map(taken, &elem(&1, 0))
    {remaining - length(taken), Enum.reverse(paths) ++ acc}
  end

  defp numbered_dirs(parent, pattern) do
    parent
    |> entries()
    |> Enum.filter(&Regex.match?(pattern, Path.basename(&1)))
    |> Enum.sort(:desc)
    |> Enum.filter(&File.dir?/1)
  end

  defp entries(dir) do
    case File.ls(dir) do
      {:ok, entries} -> Enum.map(entries, &Path.join(dir, &1))
      {:error, _reason} -> []
    end
  end

  # -- files ------------------------------------------------------------------

  defp import_file(path, journal, acc) do
    case read_lines(path) do
      {:error, reason} ->
        Logger.warning("muse import: cannot read #{path}: #{inspect(reason)}")
        bump(acc, :failed)

      {:ok, lines} ->
        import_lines(path, lines, journal, acc)
    end
  end

  defp import_lines(path, lines, journal, acc) do
    session = parse_session(lines)

    if not session.has_user_text and not session.has_assistant_text do
      bump(acc, :skipped)
    else
      key = session.stream_id || Path.basename(Path.dirname(path))
      import_conversation(path, session_id(key), session, journal, acc)
    end
  end

  defp import_conversation(path, id, session, journal, acc) do
    case Chat.get(id) do
      {:ok, _chat} ->
        bump(acc, :skipped)

      _not_found ->
        case safe_load(journal, id) do
          {:ok, [_ | _]} ->
            bump(acc, :skipped)

          {:ok, []} ->
            {title, project} = metadata(session)
            records = Records.build(id, title, session.events)

            case journal.append(id, records) do
              :ok ->
                create_chat(path, id, title, project, acc)

              {:error, reason} ->
                Logger.warning(
                  "muse import: cannot journal #{id} for #{path}: #{inspect(reason)}"
                )

                bump(acc, :failed)

              other ->
                Logger.warning(
                  "muse import: unexpected journal reply for #{id}: #{inspect(other)}"
                )

                bump(acc, :failed)
            end

          {:error, reason} ->
            Logger.warning(
              "muse import: cannot read journal #{id} for #{path}: #{inspect(reason)}"
            )

            bump(acc, :failed)

          other ->
            Logger.warning("muse import: unexpected journal load for #{id}: #{inspect(other)}")
            bump(acc, :failed)
        end
    end
  end

  defp create_chat(path, id, title, project, acc) do
    case Chat.create(id, title: title, project: project) do
      {:ok, _chat} ->
        %{
          acc
          | imported: acc.imported + 1,
            chats: acc.chats ++ [%{id: id, title: title}]
        }

      {:error, :exists} ->
        bump(acc, :skipped)

      {:error, reason} ->
        Logger.warning("muse import: cannot create chat #{id} for #{path}: #{inspect(reason)}")
        bump(acc, :failed)
    end
  end

  defp safe_load(journal, id) do
    journal.load(id)
  rescue
    error -> {:error, error}
  catch
    kind, reason -> {:error, {kind, reason}}
  end

  defp read_lines(path) do
    try do
      case File.read(path) do
        {:ok, data} -> {:ok, String.split(data, "\n")}
        {:error, reason} -> {:error, reason}
      end
    rescue
      _error -> {:error, :unreadable}
    catch
      _kind, _reason -> {:error, :unreadable}
    end
  end

  # -- parsing ----------------------------------------------------------------

  defp parse_session(lines) do
    records =
      lines
      |> Enum.filter(&relevant_line?/1)
      |> Enum.flat_map(&decode_line/1)
      |> Enum.sort_by(&sequence/1)

    acc = Enum.reduce(records, initial(), &apply_record/2)

    %{
      stream_id: acc.stream_id,
      workspace_root: acc.workspace_root,
      session_name: acc.session_name,
      events: Enum.reverse(acc.events),
      has_user_text: acc.has_user_text,
      has_assistant_text: acc.has_assistant_text
    }
  end

  defp relevant_line?(line) when is_binary(line) do
    Enum.any?(@relevant_markers, &String.contains?(line, &1))
  end

  defp relevant_line?(_line), do: false

  defp decode_line(line) do
    case Jason.decode(line) do
      {:ok, %{} = data} -> records_from(data)
      _other -> []
    end
  end

  # A retained frame wraps its records as JSON strings in children.
  defp records_from(%{"retained_frame" => _, "children" => children}) when is_list(children) do
    Enum.flat_map(children, fn
      %{"record_json" => json} when is_binary(json) ->
        case Jason.decode(json) do
          {:ok, %{} = record} -> records_from(record)
          _other -> []
        end

      _other ->
        []
    end)
  end

  defp records_from(%{"payload_type" => _} = record), do: [record]
  defp records_from(_data), do: []

  defp sequence(%{"sequence" => sequence}) when is_integer(sequence), do: sequence
  defp sequence(_record), do: 0

  defp initial do
    %{
      stream_id: nil,
      workspace_root: nil,
      session_name: nil,
      events: [],
      calls: %{},
      has_user_text: false,
      has_assistant_text: false,
      last_role: nil,
      last_user_text: nil
    }
  end

  defp apply_record(record, acc) do
    acc = remember_stream(acc, record)
    at = time(record["recorded_at"])
    payload_type = record["payload_type"]
    payload = if is_map(record["payload"]), do: record["payload"], else: %{}

    case payload_type do
      "runtime.session.metadata" ->
        workspace_root(payload, at, acc)

      "runtime.command_intake.received" ->
        command_intake(payload, acc)

      "session.name.changed" ->
        session_name(payload, acc)

      "runtime.user_intent.accepted" ->
        user_intent(payload, at, acc)

      "runtime.session" ->
        session_run(payload, at, acc)

      _other ->
        acc
    end
  end

  defp remember_stream(acc, record) do
    id = dig(record, ["stream", "id"])

    case {acc.stream_id, id} do
      {nil, id} when is_binary(id) and id != "" -> %{acc | stream_id: id}
      _other -> acc
    end
  end

  defp workspace_root(payload, _at, acc) do
    root = dig(payload, ["record", "workspace_root"])

    case {acc.workspace_root, root} do
      {nil, root} when is_binary(root) and root != "" -> %{acc | workspace_root: root}
      _other -> acc
    end
  end

  defp command_intake(payload, acc) do
    command = dig(payload, ["record", "command"])

    if is_map(command) and command["kind"] == "session_start" do
      root = dig(command, ["session_metadata", "workspace_root"])

      case {acc.workspace_root, root} do
        {nil, root} when is_binary(root) and root != "" -> %{acc | workspace_root: root}
        _other -> acc
      end
    else
      acc
    end
  end

  defp session_name(payload, acc) do
    name = payload["new_name"]

    if is_binary(name) and String.trim(name) != "" do
      %{acc | session_name: name}
    else
      acc
    end
  end

  defp user_intent(payload, at, acc) do
    text = payload |> user_intent_text() |> normalize_user_text()

    cond do
      not is_binary(text) or String.trim(text) == "" ->
        acc

      acc.last_role == :user and acc.last_user_text == text ->
        acc

      true ->
        event = %{role: :user, text: text, at: at}

        %{
          acc
          | events: [event | acc.events],
            has_user_text: true,
            last_role: :user,
            last_user_text: text
        }
    end
  end

  defp user_intent_text(payload) do
    blocks_text =
      case payload["refill_blocks"] do
        blocks when is_list(blocks) ->
          blocks
          |> Enum.map(fn
            %{"text" => text} when is_binary(text) -> text
            _block -> nil
          end)
          |> Enum.reject(&is_nil/1)
          |> Enum.join("\n")

        _other ->
          ""
      end

    if String.trim(blocks_text) == "" do
      model_messages_text(payload["model_messages"])
    else
      blocks_text
    end
  end

  defp model_messages_text(messages) when is_list(messages) do
    messages
    |> Enum.flat_map(fn
      %{"content" => content} when is_binary(content) ->
        [content]

      %{"content" => content} when is_list(content) ->
        content
        |> Enum.map(fn
          %{"text" => text} when is_binary(text) -> text
          _part -> nil
        end)
        |> Enum.reject(&is_nil/1)

      _message ->
        []
    end)
    |> Enum.join("\n")
  end

  defp model_messages_text(_messages), do: ""

  # A text-protocol prompt carries the system text and a prior transcript before
  # the operator's words. Keep only what follows the last "\nUser:\n" marker,
  # up to the next section boundary.
  defp normalize_user_text(text) do
    text =
      if String.starts_with?(text, "System:") or String.contains?(text, "\nUser:\n") do
        case String.split(text, "\nUser:\n") do
          [_only] ->
            text

          parts ->
            parts
            |> List.last()
            |> String.split("\n---\n", parts: 2)
            |> List.first()
        end
      else
        text
      end

    text = String.trim(text)
    stripped = strip_system_reminds(text)
    if stripped == "", do: text, else: stripped
  end

  defp strip_system_reminds(text) do
    text = String.trim_leading(text)

    if String.starts_with?(text, "<system-remind>") do
      case String.split(text, "</system-remind>", parts: 2) do
        [_, rest] -> strip_system_reminds(rest)
        [_unclosed] -> text
      end
    else
      text
    end
  end

  defp session_run(payload, at, acc) do
    if payload["kind"] == "run" and is_map(payload["event"]) do
      handle_run_event(payload["event"], at, acc)
    else
      acc
    end
  end

  defp handle_run_event(event, at, acc) do
    case event["kind"] do
      "assistant_message_committed" ->
        assistant_message(event["text"], at, acc)

      "assistant_tool_calls_committed" ->
        assistant_tool_calls(event["tool_calls"], at, acc)

      "tool_result_batch_committed" ->
        tool_results(event["results"], at, acc)

      _other ->
        acc
    end
  end

  defp assistant_message(text, at, acc) do
    case clean_assistant_text(text) do
      nil ->
        acc

      text ->
        event = %{role: :assistant, text: text, calls: [], at: at}

        %{
          acc
          | events: [event | acc.events],
            has_assistant_text: true,
            last_role: :assistant,
            last_user_text: nil
        }
    end
  end

  defp clean_assistant_text(text) when is_binary(text) do
    cond do
      not String.valid?(text) -> nil
      String.trim(text) == "" -> nil
      tool_calls_json?(text) -> nil
      true -> text
    end
  end

  defp clean_assistant_text(_text), do: nil

  # The structured assistant_tool_calls_committed record carries the same calls,
  # so a message that is only that JSON is not assistant prose.
  defp tool_calls_json?(text) do
    case Jason.decode(text) do
      {:ok, %{"tool_calls" => calls}} when is_list(calls) -> true
      _other -> false
    end
  end

  defp assistant_tool_calls(tool_calls, at, acc) do
    calls =
      case tool_calls do
        calls when is_list(calls) ->
          calls
          |> Enum.filter(&is_map/1)
          |> Enum.map(&normalize_call/1)
          |> Enum.filter(&valid_call?/1)

        _other ->
          []
      end

    case calls do
      [] ->
        acc

      calls ->
        names =
          Enum.reduce(calls, acc.calls, fn call, names ->
            if is_binary(call["name"]) and call["name"] != "" do
              Map.put(names, call["id"], call["name"])
            else
              names
            end
          end)

        event = %{role: :assistant, text: "", calls: calls, at: at}

        %{
          acc
          | events: [event | acc.events],
            calls: names,
            last_role: :assistant,
            last_user_text: nil
        }
    end
  end

  defp normalize_call(call) do
    %{
      "id" => call["call_id"] || call["id"],
      "name" => call["name"],
      "args" => decode_args(call["args"])
    }
  end

  defp valid_call?(%{"id" => id, "name" => name}) when is_binary(id) and id != "" do
    is_binary(name) and name != ""
  end

  defp valid_call?(_call), do: false

  defp decode_args(args) when is_binary(args) do
    case Jason.decode(args) do
      {:ok, value} -> value
      _error -> args
    end
  end

  defp decode_args(args), do: args

  defp tool_results(results, at, acc) when is_list(results) do
    Enum.reduce(results, acc, &tool_result(&1, at, &2))
  end

  defp tool_results(_results, _at, acc), do: acc

  defp tool_result(%{} = result, at, acc) do
    call_id = result["tool_call_id"] || result["id"]

    if is_binary(call_id) and call_id != "" do
      text = if is_binary(result["text"]), do: result["text"], else: ""
      name = Map.get(acc.calls, call_id)

      event = %{
        role: :tool_result,
        id: call_id,
        name: name,
        status: if(failed_result?(text), do: "failed", else: "ok"),
        content: cap(text),
        at: at
      }

      %{acc | events: [event | acc.events], last_role: :tool_result, last_user_text: nil}
    else
      acc
    end
  end

  defp tool_result(_result, _at, acc), do: acc

  defp failed_result?(text) when is_binary(text) do
    String.starts_with?(text, "ERROR") or
      Regex.match?(~r/status\s*=\s*["']?(?:error|failed)\b/, text) or
      Regex.match?(~r/"status"\s*:\s*"(?:error|failed)"/, text) or
      Regex.match?(~r/"is_error"\s*:\s*true\b/, text)
  end

  defp failed_result?(_text), do: false

  defp dig(value, []), do: value
  defp dig(%{} = map, [key | rest]), do: dig(Map.get(map, key), rest)
  defp dig(_value, _keys), do: nil

  defp time(value) when is_integer(value) and value > 0 do
    case DateTime.from_unix(value, :microsecond) do
      {:ok, time} -> DateTime.to_iso8601(time)
      _error -> nil
    end
  end

  defp time(_value), do: nil

  defp cap(text) do
    if byte_size(text) <= @max_bytes do
      text
    else
      limit = @max_bytes - byte_size("…")
      trim_to_utf8(binary_part(text, 0, limit)) <> "…"
    end
  end

  defp trim_to_utf8(binary) do
    if String.valid?(binary) do
      binary
    else
      trim_to_utf8(binary_part(binary, 0, byte_size(binary) - 1))
    end
  end

  # -- conversation metadata and records --------------------------------------

  defp session_id(key) do
    digest = :crypto.hash(:md5, "muse:" <> key)
    "agt-" <> Base.encode16(binary_part(digest, 0, 8), case: :lower)
  end

  defp metadata(session) do
    first_user =
      Enum.find_value(session.events, fn
        %{role: :user, text: text} -> text
        _event -> nil
      end)

    title =
      title_from(first_user) || title_from(session.session_name) || @fallback_title

    {title, project(session.workspace_root)}
  end

  defp title_from(text) when is_binary(text) do
    if String.valid?(text) do
      line =
        text
        |> String.split(["\r\n", "\n", "\r"])
        |> Enum.find_value(fn line ->
          line =
            line
            |> String.replace(~r/\s+/u, " ")
            |> String.replace(~r/\p{Cc}/u, "")
            |> String.trim()

          if line == "", do: nil, else: line
        end)

      case line do
        nil ->
          nil

        line ->
          if String.length(line) <= @title_limit do
            line
          else
            String.trim_trailing(String.slice(line, 0, @title_limit - 1)) <> "…"
          end
      end
    end
  end

  defp title_from(_text), do: nil

  defp project(workspace_root) when is_binary(workspace_root) do
    root = String.trim(workspace_root)

    if root != "" do
      name = Path.basename(root)

      if meaningful_project_name?(name) do
        name
      else
        case last_two_segments(root) do
          nil -> @default_project
          joined -> if project_name?(joined), do: joined, else: @default_project
        end
      end
    else
      @default_project
    end
  end

  defp project(_workspace_root), do: @default_project

  defp meaningful_project_name?(name) do
    project_name?(name) and not String.starts_with?(name, "-") and
      name not in @generic_project_names
  end

  defp last_two_segments(path) do
    segments =
      path
      |> Path.split()
      |> Enum.reject(&(&1 in ["/", "", "."]))

    case segments do
      [_, _ | _] -> Enum.join(Enum.take(segments, -2), "/")
      _other -> nil
    end
  end

  # Callers pass binaries; keep the guard to avoid a dead is_binary branch.
  defp project_name?(name) when is_binary(name) do
    name != "" and String.valid?(name) and
      String.length(name) <= 120 and not Regex.match?(~r/\p{Cc}/u, name)
  end

  defp bump(acc, key), do: Map.update!(acc, key, &(&1 + 1))
end
