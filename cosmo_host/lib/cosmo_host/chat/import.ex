defmodule CosmoHost.Chat.Import do
  @moduledoc """
  Imports Claude Code conversations from its JSONL transcript files into chats.

  Each `*.jsonl` file under the Claude projects directory (up to depth 2, at
  most 200 files) is parsed line by line. Only the text of user and assistant
  messages is kept; tool calls, sidechains, meta lines and malformed lines are
  ignored. The conversation keeps a deterministic session id derived from its
  `sessionId` (or file name), and is journalled as a completed session so the
  chat's transcript, status, revival and continuation work like a native one.
  Importing is idempotent: an existing chat or journal is skipped.
  """

  require Logger

  alias CosmoHost.Agent.Journal
  alias CosmoHost.Chat

  @max_files 200
  @max_lines 20_000
  @max_bytes 20_000
  @title_limit 120
  @default_project "Claude Code"
  @generic_project_names ~w(tmp repos src)
  @fallback_title "Claude Code conversation"

  @type result :: %{
          imported: non_neg_integer(),
          skipped: non_neg_integer(),
          failed: non_neg_integer(),
          chats: [%{id: String.t(), title: String.t()}]
        }

  @doc """
  Import Claude Code conversations from `dir`, defaulting to the configured
  `:claude_projects_dir` or `~/.claude/projects`. A missing directory is an
  empty result, not an error.
  """
  @spec claude(Path.t() | nil, keyword()) :: {:ok, result()} | {:error, term()}
  def claude(dir \\ nil, opts \\ []) do
    dir =
      dir || Application.get_env(:cosmo_host, :claude_projects_dir) ||
        Path.expand("~/.claude/projects")

    journal = Keyword.get(opts, :journal, Journal.default())

    if directory?(dir) do
      acc =
        dir
        |> discover()
        |> Enum.reduce(
          %{imported: 0, skipped: 0, failed: 0, chats: []},
          &import_file(&1, journal, &2)
        )

      {:ok, acc}
    else
      {:ok, %{imported: 0, skipped: 0, failed: 0, chats: []}}
    end
  end

  defp directory?(dir), do: is_binary(dir) and File.dir?(dir)

  # -- discovery --------------------------------------------------------------

  defp discover(dir) do
    case File.ls(dir) do
      {:ok, names} ->
        names
        |> Enum.sort()
        |> Enum.flat_map(&children(dir, &1))
        |> Enum.uniq()
        |> Enum.sort()
        |> Enum.take(@max_files)

      {:error, _reason} ->
        []
    end
  end

  # Flat `<dir>/*.jsonl` files, and `<dir>/<project>/*.jsonl` up to depth 2.
  defp children(dir, name) do
    path = Path.join(dir, name)

    cond do
      File.dir?(path) ->
        case File.ls(path) do
          {:ok, names} ->
            names
            |> Enum.sort()
            |> Enum.filter(&String.ends_with?(&1, ".jsonl"))
            |> Enum.map(&Path.join(path, &1))
            |> Enum.filter(&File.regular?/1)

          {:error, _reason} ->
            []
        end

      String.ends_with?(name, ".jsonl") and File.regular?(path) ->
        [path]

      true ->
        []
    end
  end

  # -- files ------------------------------------------------------------------

  defp import_file(path, journal, acc) do
    case read_lines(path) do
      {:error, reason} ->
        Logger.warning("claude import: cannot read #{path}: #{inspect(reason)}")
        bump(acc, :failed)

      {:ok, lines} ->
        import_lines(path, lines, journal, acc)
    end
  end

  defp import_lines(path, lines, journal, acc) do
    parsed = parse_lines(lines)

    if parsed.messages == [] do
      bump(acc, :skipped)
    else
      key = parsed.session || Path.rootname(Path.basename(path))
      import_conversation(path, session_id(key), parsed, journal, acc)
    end
  end

  defp import_conversation(path, id, parsed, journal, acc) do
    case Chat.get(id) do
      {:ok, _chat} ->
        bump(acc, :skipped)

      _not_found ->
        case safe_load(journal, id) do
          {:ok, [_ | _]} ->
            bump(acc, :skipped)

          {:ok, []} ->
            {title, project} = metadata(parsed)
            records = records(id, title, parsed)

            case journal.append(id, records) do
              :ok ->
                create_chat(path, id, title, project, acc)

              {:error, reason} ->
                Logger.warning(
                  "claude import: cannot journal #{id} for #{path}: #{inspect(reason)}"
                )

                bump(acc, :failed)

              other ->
                Logger.warning(
                  "claude import: unexpected journal reply for #{id}: #{inspect(other)}"
                )

                bump(acc, :failed)
            end

          {:error, reason} ->
            Logger.warning(
              "claude import: cannot read journal #{id} for #{path}: #{inspect(reason)}"
            )

            bump(acc, :failed)

          other ->
            Logger.warning("claude import: unexpected journal load for #{id}: #{inspect(other)}")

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
        Logger.warning("claude import: cannot create chat #{id} for #{path}: #{inspect(reason)}")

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
      case File.open(path, [:read, :binary]) do
        {:ok, io} ->
          try do
            {:ok, read_into(io, 0, [])}
          after
            File.close(io)
          end

        {:error, reason} ->
          {:error, reason}
      end
    rescue
      _error -> {:error, :unreadable}
    catch
      _kind, _reason -> {:error, :unreadable}
    end
  end

  defp read_into(_io, @max_lines, acc), do: Enum.reverse(acc)

  defp read_into(io, count, acc) do
    case IO.binread(io, :line) do
      :eof ->
        Enum.reverse(acc)

      {:error, reason} ->
        throw({:read_error, reason})

      line when is_binary(line) ->
        read_into(io, count + 1, [line | acc])
    end
  end

  # -- parsing ----------------------------------------------------------------

  defp parse_lines(lines) do
    initial = %{messages: [], cwd: nil, session: nil}

    parsed =
      Enum.reduce(lines, initial, fn line, acc ->
        case Jason.decode(line) do
          {:ok, %{} = data} -> parse_record(data, acc)
          _other -> acc
        end
      end)

    messages =
      parsed.messages
      |> Enum.reverse()
      |> with_times(DateTime.to_iso8601(DateTime.utc_now()))

    %{messages: messages, cwd: parsed.cwd, session: parsed.session}
  end

  defp parse_record(data, acc) do
    acc = remember(acc, data, "sessionId", :session)
    acc = remember(acc, data, "cwd", :cwd)

    if text_message?(data) do
      case message_text(data["message"]) do
        text when is_binary(text) ->
          if String.valid?(text) and String.trim(text) != "" do
            message = %{role: data["type"], text: cap(text), at: time(data["timestamp"])}
            %{acc | messages: [message | acc.messages]}
          else
            acc
          end

        _other ->
          acc
      end
    else
      acc
    end
  end

  defp remember(acc, data, field, key) do
    case {acc[key], data[field]} do
      {nil, value} when is_binary(value) and value != "" -> Map.put(acc, key, value)
      _other -> acc
    end
  end

  defp text_message?(%{"type" => type} = data) when type in ["user", "assistant"] do
    Map.get(data, "isSidechain") != true and Map.get(data, "isMeta") != true
  end

  defp text_message?(_data), do: false

  defp message_text(%{"content" => content}) when is_binary(content), do: content

  defp message_text(%{"content" => blocks}) when is_list(blocks) do
    blocks
    |> Enum.filter(fn
      %{"type" => "text", "text" => text} when is_binary(text) -> true
      _other -> false
    end)
    |> Enum.map(& &1["text"])
    |> Enum.join("\n")
  end

  defp message_text(_message), do: nil

  defp time(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, time, _offset} -> DateTime.to_iso8601(time)
      _error -> nil
    end
  end

  defp time(_value), do: nil

  # A message without its own timestamp takes the next message's, else now.
  defp with_times(messages, now) do
    {messages, _next} =
      Enum.reduce(Enum.reverse(messages), {[], now}, fn message, {acc, next} ->
        at = message.at || next
        {[%{message | at: at} | acc], at}
      end)

    messages
  end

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
    digest = :crypto.hash(:md5, "claude:" <> key)
    "agt-" <> Base.encode16(binary_part(digest, 0, 8), case: :lower)
  end

  defp metadata(parsed) do
    first =
      Enum.find(parsed.messages, &(&1.role == "user")) || List.first(parsed.messages)

    {title(first.text), project(parsed.cwd)}
  end

  defp title(text) do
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
      end) || @fallback_title

    if String.length(line) <= @title_limit do
      line
    else
      String.trim_trailing(String.slice(line, 0, @title_limit - 1)) <> "…"
    end
  end

  defp project(cwd) when is_binary(cwd) do
    cwd = String.trim(cwd)

    if cwd != "" do
      name = Path.basename(cwd)

      if meaningful_project_name?(name) do
        name
      else
        case last_two_segments(cwd) do
          nil -> @default_project
          joined -> if project_name?(joined), do: joined, else: @default_project
        end
      end
    else
      @default_project
    end
  end

  defp project(_cwd), do: @default_project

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
      _ -> nil
    end
  end

  defp project_name?(name) do
    is_binary(name) and name != "" and String.valid?(name) and
      String.length(name) <= 120 and not Regex.match?(~r/\p{Cc}/u, name)
  end

  defp records(id, title, parsed) do
    messages = parsed.messages
    turns = group_turns(messages)
    first_at = messages |> List.first() |> Map.fetch!(:at)

    session = %{
      "kind" => "session",
      "title" => title,
      "owner" => "operator",
      "kind_of" => "primary",
      "depth" => 0,
      "parent" => nil,
      "provider" => nil,
      "max_model_calls" => 32,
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
      turns
      |> Enum.with_index(1)
      |> Enum.reduce({[], 2}, fn {turn, n}, {acc, seq} ->
        {entries, seq} = turn_records(id, turn, n, seq)
        {Enum.reverse(entries) ++ acc, seq}
      end)

    [session | Enum.reverse(reversed)]
  end

  # Groups messages into turns of at most one user input and one assistant reply.
  defp group_turns(messages) do
    {done, current} =
      Enum.reduce(messages, {[], nil}, fn message, {done, current} ->
        case {message.role, current} do
          {"user", nil} ->
            {done, %{user: message, assistant: nil}}

          {"user", %{user: nil, assistant: nil}} ->
            {done, %{user: message, assistant: nil}}

          {"user", turn} ->
            {[turn | done], %{user: message, assistant: nil}}

          {"assistant", nil} ->
            {done, %{user: nil, assistant: message}}

          {"assistant", %{assistant: nil} = turn} ->
            {done, %{turn | assistant: message}}

          {"assistant", turn} ->
            {[turn | done], %{user: nil, assistant: message}}
        end
      end)

    done = if current, do: [current | done], else: done
    Enum.reverse(done)
  end

  defp turn_records(id, turn, n, seq) do
    start_at = user_at(turn) || assistant_at(turn)
    end_at = assistant_at(turn) || user_at(turn) || start_at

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
      case turn.assistant do
        nil ->
          {entries, seq}

        assistant ->
          record = %{
            "kind" => "assistant",
            "turn" => n,
            "text" => assistant.text,
            "calls" => [],
            "seq" => seq,
            "at" => assistant.at
          }

          {entries ++ [record], seq + 1}
      end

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

  defp user_at(%{user: %{at: at}}), do: at
  defp user_at(_turn), do: nil
  defp assistant_at(%{assistant: %{at: at}}), do: at
  defp assistant_at(_turn), do: nil

  defp input_id(id, n) do
    digest = :crypto.hash(:md5, id <> ":turn:" <> Integer.to_string(n))
    "in-" <> Base.encode16(binary_part(digest, 0, 8), case: :lower)
  end

  defp bump(acc, key), do: Map.update!(acc, key, &(&1 + 1))
end
