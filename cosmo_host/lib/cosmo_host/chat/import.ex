defmodule CosmoHost.Chat.Import do
  @moduledoc """
  Imports Claude Code conversations from its JSONL transcript files into chats.

  Each `*.jsonl` file under the Claude projects directory (up to depth 2, at
  most 200 files) is parsed line by line. User and assistant text, tool calls
  and their results are kept; sidechains, meta lines and malformed lines are
  ignored. The conversation keeps a deterministic session id derived from its
  `sessionId` (or file name), and is journalled as a completed session so the
  chat's transcript, status, revival and continuation work like a native one.
  Importing is idempotent: an existing chat or journal is skipped.
  """

  require Logger

  alias CosmoHost.Agent.Journal
  alias CosmoHost.Chat
  alias CosmoHost.Chat.Import.Records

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

    if importable?(parsed.events) do
      key = parsed.session || Path.rootname(Path.basename(path))
      import_conversation(path, session_id(key), parsed, journal, acc)
    else
      bump(acc, :skipped)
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
            records = Records.build(id, title, parsed.events)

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
    initial = %{events: [], names: %{}, cwd: nil, session: nil}

    parsed =
      Enum.reduce(lines, initial, fn line, acc ->
        case Jason.decode(line) do
          {:ok, %{} = data} -> parse_record(data, acc)
          _other -> acc
        end
      end)

    %{
      events: Enum.reverse(parsed.events),
      names: parsed.names,
      cwd: parsed.cwd,
      session: parsed.session
    }
  end

  defp parse_record(data, acc) do
    acc = remember(acc, data, "sessionId", :session)
    acc = remember(acc, data, "cwd", :cwd)

    if conversation_record?(data) do
      at = time(data["timestamp"])

      case data["type"] do
        "user" -> parse_user(data["message"], at, acc)
        "assistant" -> parse_assistant(data["message"], at, acc)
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

  defp conversation_record?(%{"type" => type} = data) when type in ["user", "assistant"] do
    Map.get(data, "isSidechain") != true and Map.get(data, "isMeta") != true
  end

  defp conversation_record?(_data), do: false

  defp parse_user(%{"content" => content}, at, acc) when is_binary(content) do
    if text_valid?(content) do
      add_event(acc, %{role: :user, text: cap(content), at: at})
    else
      acc
    end
  end

  defp parse_user(%{"content" => blocks}, at, acc) when is_list(blocks) do
    text = blocks |> text_blocks() |> Enum.join("\n")

    acc =
      if text_valid?(text) do
        add_event(acc, %{role: :user, text: cap(text), at: at})
      else
        acc
      end

    Enum.reduce(blocks, acc, fn
      %{"type" => "tool_result", "tool_use_id" => tool_use_id} = block, acc ->
        content = tool_content(block["content"])
        status = tool_status(block["is_error"], content)

        add_event(acc, %{
          role: :tool_result,
          id: tool_use_id,
          name: Map.get(acc.names, tool_use_id),
          status: status,
          content: cap(content),
          at: at
        })

      _other, acc ->
        acc
    end)
  end

  defp parse_user(_message, _at, acc), do: acc

  defp parse_assistant(%{"content" => content}, at, acc) when is_binary(content) do
    if text_valid?(content) do
      add_event(acc, %{role: :assistant, text: cap(content), calls: [], at: at})
    else
      acc
    end
  end

  defp parse_assistant(%{"content" => blocks}, at, acc) when is_list(blocks) do
    text = blocks |> text_blocks() |> Enum.join("\n")
    {calls, names} = extract_calls(blocks, acc.names)
    acc = %{acc | names: names}

    cond do
      text_valid?(text) ->
        add_event(acc, %{role: :assistant, text: cap(text), calls: calls, at: at})

      calls != [] ->
        add_event(acc, %{role: :assistant, text: "", calls: calls, at: at})

      true ->
        acc
    end
  end

  defp parse_assistant(_message, _at, acc), do: acc

  defp add_event(acc, event), do: %{acc | events: [event | acc.events]}

  defp text_valid?(text) when is_binary(text),
    do: String.valid?(text) and String.trim(text) != ""

  defp text_valid?(_text), do: false

  defp text_blocks(blocks) do
    blocks
    |> Enum.filter(fn
      %{"type" => "text", "text" => text} when is_binary(text) -> true
      _other -> false
    end)
    |> Enum.map(& &1["text"])
  end

  defp extract_calls(blocks, names) do
    {reversed, names} =
      Enum.reduce(blocks, {[], names}, fn
        %{"type" => "tool_use"} = block, {calls, names} ->
          id = block["id"]
          name = block["name"]
          input = block["input"]
          args = if is_map(input), do: input, else: %{}

          names =
            if is_binary(id) and is_binary(name), do: Map.put(names, id, name), else: names

          {[%{"id" => id, "name" => name, "args" => args} | calls], names}

        _other, acc ->
          acc
      end)

    {Enum.reverse(reversed), names}
  end

  defp tool_content(content) when is_binary(content), do: content
  defp tool_content(nil), do: ""
  defp tool_content(content) when is_map(content), do: encode_content(content)

  defp tool_content(content) when is_list(content) do
    if text_block_list?(content) do
      content |> Enum.map(& &1["text"]) |> Enum.join("\n")
    else
      encode_content(content)
    end
  end

  defp tool_content(content), do: inspect(content)

  defp text_block_list?(blocks) do
    Enum.all?(blocks, fn
      %{"type" => "text", "text" => text} when is_binary(text) -> true
      _other -> false
    end)
  end

  defp encode_content(content) do
    Jason.encode!(content)
  rescue
    _error -> inspect(content)
  end

  defp tool_status(is_error, content) do
    if is_error == true or error_content?(content), do: "failed", else: "ok"
  end

  defp error_content?(content) do
    Regex.match?(~r/^\s*(error|exception|failed|failure|traceback)\b/i, content)
  end

  defp time(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, time, _offset} -> DateTime.to_iso8601(time)
      _error -> nil
    end
  end

  defp time(_value), do: nil

  defp importable?(events) do
    Enum.any?(events, fn
      %{role: role, text: text} when role in [:user, :assistant] -> text_valid?(text)
      _event -> false
    end)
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
      Enum.find(parsed.events, &(&1.role == :user and text_valid?(&1[:text]))) ||
        Enum.find(parsed.events, &text_valid?(&1[:text]))

    {title((first && first[:text]) || ""), project(parsed.cwd)}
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

  # Callers pass binaries; keep the guard to avoid a dead is_binary branch.
  defp project_name?(name) when is_binary(name) do
    name != "" and String.valid?(name) and
      String.length(name) <= 120 and not Regex.match?(~r/\p{Cc}/u, name)
  end

  defp bump(acc, key), do: Map.update!(acc, key, &(&1 + 1))
end
