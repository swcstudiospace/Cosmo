defmodule CosmoHost.Agent.Family do
  @moduledoc """
  Journal-backed messaging scoped to one parent/sibling family.

  A family is the subtree rooted at the topmost ancestor session. A message is
  a `family_message` record appended to that root session's journal, with its
  sender, sender's parent, depth and optional recipient. Every member of the
  family (the root, its children and their descendants) reads the same journal,
  so a parent and siblings see one another's messages while an unrelated
  session (whose root is another journal) sees none of them.

  Reads are pure journal reads; read receipts are `family_read` records.
  Sending is rate limited per sender within a sliding window
  (`:agent_family_rate_limit`, default `{30, 60_000}`).
  """

  alias CosmoHost.Agent
  alias CosmoHost.Agent.Journal
  alias CosmoHost.Agent.Tools

  @max_content 4_000
  @default_rate {30, 60_000}
  @max_to_bytes 200

  @doc "The family root of `session_id`: its topmost ancestor session, or itself."
  @spec root(String.t()) :: String.t()
  def root(session_id) when is_binary(session_id),
    do: resolve_root(session_id, MapSet.new([session_id]))

  def root(session_id), do: session_id

  # `root/1` under an explicit name for callers that read it as a value.
  @spec root_for(String.t()) :: String.t()
  def root_for(session_id), do: root(session_id)

  defp resolve_root(id, seen) do
    case safe_status(id) do
      {:ok, %{"parent" => parent}} when is_binary(parent) and parent != "" ->
        if MapSet.member?(seen, parent),
          do: id,
          else: resolve_root(parent, MapSet.put(seen, parent))

      _other ->
        id
    end
  end

  @doc """
  Send `content` from `session_id` to its family. Options: `:to` (recipient
  session id; default broadcasts to parent and siblings, never back to the
  sender), `:rate_limit`, `:journal`.
  """
  @spec send(String.t(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def send(session_id, content, opts \\ []) do
    journal = Keyword.get(opts, :journal, Journal.default())
    recipient = opts[:to] || opts[:recipient]
    root = opts[:root] || root(session_id)

    with :ok <- check_content(content),
         :ok <- check_recipient(recipient, root),
         {:ok, records} <- journal.load(root),
         :ok <- check_rate(records, session_id, "family_message", opts, :agent_family_rate_limit) do
      parent = parent_of(session_id)
      depth = depth_of(session_id)
      now = now_ms()

      entry = %{
        "kind" => "family_message",
        "id" => new_id("msg-"),
        "family" => root,
        "sender" => session_id,
        "parent_id" => parent,
        "depth" => depth,
        "recipient" => recipient,
        "content" => content,
        "at" => iso(),
        "at_ms" => now
      }

      case append_journal(journal, root, [entry]) do
        :ok -> {:ok, view(entry)}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  @doc """
  The messages visible to `session_id`, oldest first. Options: `:unread`
  (only messages not yet read by it), `:journal`, `:root`.
  """
  @spec inbox(String.t(), keyword()) :: {:ok, [map()]} | {:error, term()}
  def inbox(session_id, opts \\ []) do
    journal = Keyword.get(opts, :journal, Journal.default())
    root = opts[:root] || root(session_id)

    with {:ok, records} <- journal.load(root) do
      read = read_ids(records, session_id) |> MapSet.new()

      messages =
        records
        |> Enum.filter(fn
          %{"kind" => "family_message", "family" => family} = message ->
            family == root and visible?(message, session_id)

          _entry ->
            false
        end)
        |> then(fn messages ->
          if opts[:unread] == true,
            do: Enum.reject(messages, &MapSet.member?(read, &1["id"])),
            else: messages
        end)
        |> Enum.sort_by(&(&1["seq"] || 0))
        |> Enum.map(&view(&1, read))

      {:ok, messages}
    end
  end

  @doc "Alias of `inbox/2`."
  @spec messages(String.t(), keyword()) :: {:ok, [map()]} | {:error, term()}
  def messages(session_id, opts \\ []), do: inbox(session_id, opts)

  @doc """
  Read one visible message by id and record a durable read receipt. An
  unrelated session or unknown id is `{:error, :not_found}`.
  """
  @spec read(String.t(), String.t()) :: {:ok, map()} | {:error, term()}
  def read(session_id, message_id) when is_binary(message_id) do
    journal = Journal.default()
    root = root(session_id)

    with {:ok, records} <- journal.load(root) do
      read = read_ids(records, session_id) |> MapSet.new()

      case Enum.find(records, fn
             %{"kind" => "family_message", "family" => family, "id" => ^message_id} = message ->
               family == root and visible?(message, session_id)

             _entry ->
               false
           end) do
        nil ->
          {:error, :not_found}

        message ->
          read =
            if MapSet.member?(read, message_id) do
              read
            else
              receipt = %{
                "kind" => "family_read",
                "id" => "read-" <> session_id <> "-" <> message_id,
                "family" => root,
                "reader" => session_id,
                "message_id" => message_id,
                "at" => iso()
              }

              _ = append_journal(journal, root, [receipt])
              MapSet.put(read, message_id)
            end

          {:ok, view(message, read)}
      end
    end
  end

  # Drain unread visible messages (marking each read) and return them, oldest
  # first. Pass `mark: false` to read them without recording receipts.
  @spec read(String.t(), keyword()) :: {:ok, [map()]} | {:error, term()}
  def read(session_id, opts) when is_list(opts) do
    journal = Keyword.get(opts, :journal, Journal.default())
    root = opts[:root] || root(session_id)

    with {:ok, unread} <- inbox(session_id, journal: journal, root: root, unread: true) do
      if opts[:mark] == false or unread == [] do
        {:ok, unread}
      else
        receipts =
          for message <- unread do
            %{
              "kind" => "family_read",
              "id" => "read-" <> session_id <> "-" <> message["id"],
              "family" => root,
              "reader" => session_id,
              "message_id" => message["id"],
              "at" => iso()
            }
          end

        with :ok <- append_journal(journal, root, receipts) do
          read = read_ids_for(unread, receipts) |> MapSet.new()
          {:ok, Enum.map(unread, &view(&1, read))}
        end
      end
    end
  end

  @doc "Drain unread visible messages."
  @spec read(String.t()) :: {:ok, [map()]} | {:error, term()}
  def read(session_id), do: read(session_id, [])

  @doc false
  # Shared journal append used by Family, Board and ChildRegistry helpers.
  @spec append_journal(module(), String.t(), [map()]) :: :ok | {:error, term()}
  def append_journal(journal, root, entries) do
    with {:ok, loaded} <- journal.load(root) do
      first = Enum.reduce(loaded, 0, &max(&1["seq"] || 0, &2)) + 1

      stamp = %{
        "turn" => (loaded |> Enum.sort_by(& &1["seq"]) |> List.last() || %{})["turn"] || 0,
        "at" => iso()
      }

      stamped =
        Enum.with_index(entries, fn entry, at ->
          stamp |> Map.merge(entry) |> Map.put("seq", first + at)
        end)

      result = journal.append(root, stamped)
      if journal in [Journal.File, Journal.Tee], do: Journal.File.close(root)
      result
    end
  rescue
    _error -> {:error, :corrupt_journal}
  catch
    _, _ -> {:error, :corrupt_journal}
  end

  @doc false
  @spec load(String.t(), module()) :: {:ok, [map()]} | {:error, term()}
  def load(root, journal \\ Journal.default()), do: journal.load(root)

  @doc false
  @spec check_rate([map()], String.t(), String.t(), keyword(), atom()) ::
          :ok | {:error, :rate_limited}
  def check_rate(records, sender, kind, opts, env_key) do
    {limit, window} = rate_config(opts, env_key)

    if limit <= 0 do
      :ok
    else
      now = now_ms()

      count =
        Enum.count(records, fn
          %{"kind" => ^kind, "sender" => ^sender, "at_ms" => at} when is_integer(at) ->
            now - at < window

          _entry ->
            false
        end)

      if count >= limit, do: {:error, :rate_limited}, else: :ok
    end
  end

  @doc false
  @spec rate_config(keyword(), atom()) :: {integer(), pos_integer()}
  def rate_config(opts, env_key \\ :agent_family_rate_limit) do
    config =
      opts[:rate_limit] ||
        Application.get_env(:cosmo_host, env_key) ||
        Application.get_env(:cosmo_host, :agent_family_rate_limit, @default_rate)

    case config do
      {limit, window} when is_integer(limit) and is_integer(window) and window > 0 ->
        {limit, window}

      limit when is_integer(limit) ->
        {limit, 60_000}

      _other ->
        @default_rate
    end
  end

  @doc false
  @spec now_ms() :: integer()
  def now_ms, do: System.os_time(:millisecond)

  @doc false
  @spec iso() :: String.t()
  def iso, do: DateTime.to_iso8601(DateTime.utc_now())

  @doc false
  @spec new_id(String.t()) :: String.t()
  def new_id(prefix), do: prefix <> (:crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower))

  @doc false
  @spec stringify(map()) :: map()
  def stringify(map) when is_map(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)

  @doc "Tool descriptors for family messaging, for a session given them."
  @spec tools() :: [Tools.tool()]
  def tools do
    [
      %{
        name: "family_send",
        class: "write",
        decision: "allow",
        interruptible: false,
        ends_turn: false,
        required: ["content"],
        description: "Send a message to your parent and sibling agents (or one of them with to).",
        schema: %{
          "type" => "object",
          "properties" => %{
            "content" => %{"type" => "string"},
            "to" => %{"type" => "string"}
          },
          "required" => ["content"]
        },
        timeout_ms: 30_000,
        run: &tool_send/2
      },
      %{
        name: "family_inbox",
        class: "read",
        decision: "allow",
        interruptible: false,
        ends_turn: false,
        required: [],
        description: "Read messages from your parent and sibling agents.",
        schema: %{
          "type" => "object",
          "properties" => %{"unread" => %{"type" => "boolean"}}
        },
        timeout_ms: 30_000,
        run: &tool_inbox/2
      },
      %{
        name: "family_read",
        class: "write",
        decision: "allow",
        interruptible: false,
        ends_turn: false,
        required: [],
        description: "Read one family message by id, or drain unread messages.",
        schema: %{
          "type" => "object",
          "properties" => %{"id" => %{"type" => "string"}}
        },
        timeout_ms: 30_000,
        run: &tool_read/2
      }
    ]
  end

  defp tool_send(%{"content" => content} = args, context) do
    opts = if is_binary(args["to"]), do: [to: args["to"]], else: []

    case send(context.session_id, content, opts) do
      {:ok, message} -> {:ok, Jason.encode!(message)}
      {:error, reason} -> {:error, "family_send failed: #{inspect(reason)}"}
    end
  end

  defp tool_send(_args, _context), do: {:error, "content is required"}

  defp tool_inbox(args, context) do
    opts = if args["unread"] == true, do: [unread: true], else: []

    case inbox(context.session_id, opts) do
      {:ok, messages} -> {:ok, Jason.encode!(messages)}
      {:error, reason} -> {:error, "family_inbox failed: #{inspect(reason)}"}
    end
  end

  defp tool_read(%{"id" => id}, context) when is_binary(id) do
    case read(context.session_id, id) do
      {:ok, message} -> {:ok, Jason.encode!(message)}
      {:error, reason} -> {:error, "family_read failed: #{inspect(reason)}"}
    end
  end

  defp tool_read(_args, context) do
    case read(context.session_id) do
      {:ok, messages} -> {:ok, Jason.encode!(messages)}
      {:error, reason} -> {:error, "family_read failed: #{inspect(reason)}"}
    end
  end

  defp visible?(%{"sender" => sender, "recipient" => nil}, session) when sender != session,
    do: true

  defp visible?(%{"recipient" => recipient}, session) when is_binary(recipient),
    do: recipient == session

  defp visible?(_message, _session), do: false

  defp read_ids(records, session_id) do
    for %{"kind" => "family_read", "reader" => ^session_id, "message_id" => id} <- records,
        do: id
  end

  defp read_ids_for(messages, receipts) do
    ids = for %{"message_id" => id} <- receipts, do: id
    ids ++ Enum.map(messages, & &1["id"])
  end

  defp view(message, read \\ MapSet.new()) do
    Map.put(message, "read", MapSet.member?(read, message["id"]))
  end

  defp check_content(content) when is_binary(content) do
    cond do
      not String.valid?(content) -> {:error, :invalid_content}
      String.trim(content) == "" -> {:error, :invalid_content}
      byte_size(content) > @max_content -> {:error, :invalid_content}
      true -> :ok
    end
  end

  defp check_content(_content), do: {:error, :invalid_content}

  defp check_recipient(nil, _root), do: :ok

  defp check_recipient(recipient, family_root)
       when is_binary(recipient) and byte_size(recipient) <= @max_to_bytes do
    if root(recipient) == family_root, do: :ok, else: {:error, :not_family}
  end

  defp check_recipient(_recipient, _root), do: {:error, :invalid_recipient}

  defp parent_of(session_id) do
    case safe_status(session_id) do
      {:ok, %{"parent" => parent}} -> parent
      _other -> nil
    end
  end

  defp depth_of(session_id) do
    case safe_status(session_id) do
      {:ok, %{"depth" => depth}} when is_integer(depth) -> depth
      _other -> 0
    end
  end

  defp safe_status(id) do
    Agent.status(id)
  catch
    :exit, _reason -> {:error, :unavailable}
  end
end
