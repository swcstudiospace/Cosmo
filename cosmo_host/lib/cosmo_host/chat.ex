defmodule CosmoHost.Chat do
  @moduledoc """
  Metadata store for console chats. A chat has the same id as its agent session;
  the transcript stays with the agent, and this store keeps only what the chat
  list needs: title, pinned, archived and per-chat plugin overrides.

  One JSON file per chat (`<dir>/<id>.json`) plus `<dir>/settings.json` for the
  global plugin defaults and `<dir>/hidden.json` for sessions kept out of the
  sidebar. Writes are atomic and serialised on this node, and each successful
  one is announced to `subscribe/0` as `{:chats_changed}`.
  """

  require Logger

  @topic "chat:index"
  @max_title 200
  @max_project 120
  @max_workspace 500
  @max_plugin_id 200

  @type chat :: %{
          id: String.t(),
          title: String.t() | nil,
          project: String.t() | nil,
          workspace: String.t() | nil,
          pinned: boolean(),
          archived: boolean(),
          plugins: %{String.t() => boolean()},
          created_at: DateTime.t(),
          updated_at: DateTime.t()
        }

  @doc "True when `id` is an agent session id, the only ids this store touches."
  @spec valid_id?(term()) :: boolean()
  def valid_id?(id) when is_binary(id), do: Regex.match?(~r/\Aagt-[0-9a-f]{16}\z/, id)
  def valid_id?(_id), do: false

  @spec dir() :: Path.t()
  def dir do
    Application.get_env(:cosmo_host, :chat_dir) || Path.expand("~/.omega-host/chats")
  end

  @doc "Every readable chat, most recently updated first."
  @spec list() :: [chat()]
  def list do
    dir = dir()

    case File.ls(dir) do
      {:ok, names} ->
        names
        |> Enum.flat_map(&list_entry(dir, &1))
        |> Enum.sort_by(& &1.updated_at, {:desc, DateTime})

      {:error, :enoent} ->
        []

      {:error, reason} ->
        Logger.warning("chat store: cannot list #{dir}: #{inspect(reason)}")
        []
    end
  end

  @spec get(term()) :: {:ok, chat()} | {:error, :not_found | :invalid_id | :corrupt}
  def get(id) do
    if valid_id?(id), do: read_chat(dir(), id), else: {:error, :invalid_id}
  end

  @spec create(term(), keyword() | map()) ::
          {:ok, chat()}
          | {:error,
             :invalid_id
             | :invalid_title
             | :invalid_project
             | :invalid_workspace
             | :exists
             | term()}
  def create(id, attrs \\ []) do
    with :ok <- check_id(id),
         {:ok, changes} <- changes(attrs, [:title, :project, :workspace]) do
      now = DateTime.utc_now()

      chat =
        Map.merge(
          %{
            id: id,
            title: nil,
            project: nil,
            workspace: nil,
            pinned: false,
            archived: false,
            plugins: %{},
            created_at: now,
            updated_at: now
          },
          changes
        )

      write(fn dir ->
        if File.exists?(chat_path(dir, id)), do: {:error, :exists}, else: store(dir, chat)
      end)
    end
  end

  @doc "Changes `title`, `project`, `workspace`, `pinned` or `archived` and moves the chat to the top of `list/0`."
  @spec update(term(), keyword() | map()) ::
          {:ok, chat()}
          | {:error,
             :not_found
             | :invalid_id
             | :invalid_title
             | :invalid_project
             | :invalid_workspace
             | :invalid_attrs
             | term()}
  def update(id, attrs) do
    with :ok <- check_id(id),
         {:ok, changes} <- changes(attrs, [:title, :project, :workspace, :pinned, :archived]) do
      modify(id, &Map.merge(&1, changes))
    end
  end

  @doc "Overrides a plugin's enablement for one chat; `nil` goes back to the default."
  @spec set_plugin(term(), String.t(), boolean() | nil) :: {:ok, chat()} | {:error, term()}
  def set_plugin(id, plugin_id, enabled) when is_boolean(enabled) or is_nil(enabled) do
    with :ok <- check_id(id),
         :ok <- check_plugin_id(plugin_id) do
      modify(id, fn chat ->
        plugins =
          if is_nil(enabled),
            do: Map.delete(chat.plugins, plugin_id),
            else: Map.put(chat.plugins, plugin_id, enabled)

        %{chat | plugins: plugins}
      end)
    end
  end

  @spec delete(term()) :: :ok | {:error, :not_found | :invalid_id | term()}
  def delete(id) do
    with :ok <- check_id(id) do
      write(fn dir ->
        case File.rm(chat_path(dir, id)) do
          :ok -> :ok
          {:error, :enoent} -> {:error, :not_found}
          {:error, reason} -> {:error, reason}
        end
      end)
    end
  end

  @doc """
  The session ids kept out of the chat sidebar after a delete. A missing or
  malformed file hides nothing.
  """
  @spec hidden() :: MapSet.t(String.t())
  def hidden, do: read_hidden(hidden_path(dir()))

  @doc "Marks `id` as hidden from the sidebar."
  @spec hide(term()) :: :ok | {:error, term()}
  def hide(id) do
    with :ok <- check_id(id) do
      write(fn dir ->
        path = hidden_path(dir)
        hidden = path |> read_hidden() |> MapSet.put(id) |> Enum.sort()
        write_json(dir, path, %{"hidden" => hidden})
      end)
    end
  end

  @doc "Global plugin enablement overrides."
  @spec plugin_defaults() :: %{String.t() => boolean()}
  def plugin_defaults do
    case read_defaults(dir()) do
      {:ok, defaults} ->
        defaults

      {:error, reason} ->
        Logger.warning("chat store: unreadable plugin settings: #{inspect(reason)}")
        %{}
    end
  end

  @spec set_plugin_default(String.t(), boolean()) :: :ok | {:error, term()}
  def set_plugin_default(plugin_id, enabled) when is_boolean(enabled) do
    with :ok <- check_plugin_id(plugin_id) do
      write(fn dir ->
        # An unreadable file is reported, not replaced: it holds every other default.
        with {:ok, defaults} <- read_defaults(dir) do
          settings = %{"plugin_defaults" => Map.put(defaults, plugin_id, enabled)}
          write_json(dir, settings_path(dir), settings)
        end
      end)
    end
  end

  @spec subscribe() :: :ok
  def subscribe do
    :ok = Phoenix.PubSub.subscribe(CosmoHost.PubSub, @topic)
  end

  # -- writes ---------------------------------------------------------------

  # Runs `fun` alone on this node and announces a success once the lock is free.
  defp write(fun) do
    dir = dir()
    result = :global.trans({__MODULE__, self()}, fn -> fun.(dir) end, [node()])

    case result do
      {:error, _reason} ->
        result

      _ok ->
        :ok = Phoenix.PubSub.broadcast(CosmoHost.PubSub, @topic, {:chats_changed})
        result
    end
  end

  defp modify(id, fun) do
    write(fn dir ->
      with {:ok, chat} <- read_chat(dir, id) do
        store(dir, %{fun.(chat) | updated_at: DateTime.utc_now()})
      end
    end)
  end

  defp store(dir, chat) do
    record = %{
      chat
      | created_at: DateTime.to_iso8601(chat.created_at),
        updated_at: DateTime.to_iso8601(chat.updated_at)
    }

    with :ok <- write_json(dir, chat_path(dir, chat.id), record), do: {:ok, chat}
  end

  defp write_json(dir, path, data) do
    tmp = "#{path}.tmp-#{System.pid()}-#{System.unique_integer([:positive])}"

    with :ok <- File.mkdir_p(dir),
         :ok <- File.chmod(dir, 0o700),
         :ok <- File.write(tmp, Jason.encode_to_iodata!(data), [:exclusive]),
         :ok <- File.chmod(tmp, 0o600),
         :ok <- File.rename(tmp, path) do
      :ok
    else
      {:error, reason} ->
        _ = File.rm(tmp)
        {:error, reason}
    end
  end

  # -- reads ----------------------------------------------------------------

  defp list_entry(dir, name) do
    id = Path.rootname(name)

    if Path.extname(name) == ".json" and valid_id?(id) do
      case read_chat(dir, id) do
        {:ok, chat} ->
          [chat]

        # Deleted between the listing and the read.
        {:error, :not_found} ->
          []

        {:error, reason} ->
          Logger.warning("chat store: skipping #{name}: #{inspect(reason)}")
          []
      end
    else
      []
    end
  end

  defp read_chat(dir, id) do
    case File.read(chat_path(dir, id)) do
      {:ok, body} -> decode_chat(body, id)
      {:error, :enoent} -> {:error, :not_found}
      {:error, _reason} -> {:error, :corrupt}
    end
  end

  defp decode_chat(body, id) do
    with {:ok,
          %{
            "id" => ^id,
            "title" => title,
            "pinned" => pinned,
            "archived" => archived,
            "plugins" => plugins,
            "created_at" => created_at,
            "updated_at" => updated_at
          } = decoded}
         when (is_nil(title) or is_binary(title)) and is_boolean(pinned) and
                is_boolean(archived) <- Jason.decode(body),
         true <- boolean_map?(plugins),
         {:ok, created_at} <- decode_time(created_at),
         {:ok, updated_at} <- decode_time(updated_at),
         project = Map.get(decoded, "project"),
         workspace = Map.get(decoded, "workspace"),
         true <-
           (is_nil(project) or is_binary(project)) and
             (is_nil(workspace) or is_binary(workspace)) do
      {:ok,
       %{
         id: id,
         title: title,
         project: project,
         workspace: workspace,
         pinned: pinned,
         archived: archived,
         plugins: plugins,
         created_at: created_at,
         updated_at: updated_at
       }}
    else
      _invalid -> {:error, :corrupt}
    end
  end

  defp decode_time(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, time, _offset} -> {:ok, time}
      {:error, reason} -> {:error, reason}
    end
  end

  defp decode_time(_value), do: {:error, :invalid_format}

  defp read_defaults(dir) do
    case File.read(settings_path(dir)) do
      {:ok, body} ->
        with {:ok, %{"plugin_defaults" => defaults}} <- Jason.decode(body),
             true <- boolean_map?(defaults) do
          {:ok, defaults}
        else
          _invalid -> {:error, :corrupt}
        end

      {:error, :enoent} ->
        {:ok, %{}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp read_hidden(path) do
    case File.read(path) do
      {:ok, body} ->
        with {:ok, %{"hidden" => hidden}} <- Jason.decode(body),
             true <- is_list(hidden),
             true <- Enum.all?(hidden, &valid_id?/1) do
          MapSet.new(hidden)
        else
          _invalid -> MapSet.new()
        end

      {:error, _reason} ->
        MapSet.new()
    end
  end

  defp boolean_map?(map) do
    is_map(map) and Enum.all?(map, fn {_key, value} -> is_boolean(value) end)
  end

  # -- validation -----------------------------------------------------------

  defp check_id(id), do: if(valid_id?(id), do: :ok, else: {:error, :invalid_id})

  defp check_plugin_id(id) do
    if is_binary(id) and byte_size(id) in 1..@max_plugin_id and printable?(id),
      do: :ok,
      else: {:error, :invalid_plugin_id}
  end

  defp changes(attrs, allowed) do
    Enum.reduce_while(attrs, {:ok, %{}}, fn {key, value}, {:ok, acc} ->
      case change(key, value, key in allowed) do
        {:ok, value} -> {:cont, {:ok, Map.put(acc, key, value)}}
        error -> {:halt, error}
      end
    end)
  end

  defp change(_key, _value, false), do: {:error, :invalid_attrs}
  defp change(:title, nil, true), do: {:ok, nil}

  defp change(:title, title, true) when is_binary(title) do
    with true <- String.valid?(title),
         title = String.trim(title),
         true <- title != "" and printable?(title) and String.length(title) <= @max_title do
      {:ok, title}
    else
      false -> {:error, :invalid_title}
    end
  end

  defp change(:title, _title, true), do: {:error, :invalid_title}
  defp change(:project, nil, true), do: {:ok, nil}

  defp change(:project, project, true) when is_binary(project) do
    with true <- String.valid?(project),
         project = String.trim(project),
         true <- project != "" and printable?(project) and String.length(project) <= @max_project do
      {:ok, project}
    else
      false -> {:error, :invalid_project}
    end
  end

  defp change(:project, _project, true), do: {:error, :invalid_project}
  defp change(:workspace, nil, true), do: {:ok, nil}

  defp change(:workspace, workspace, true) when is_binary(workspace) do
    if valid_workspace?(workspace), do: {:ok, workspace}, else: {:error, :invalid_workspace}
  end

  defp change(:workspace, _workspace, true), do: {:error, :invalid_workspace}
  defp change(_flag, value, true) when is_boolean(value), do: {:ok, value}
  defp change(_flag, _value, true), do: {:error, :invalid_attrs}

  # Valid UTF-8 without control characters.
  defp printable?(text), do: String.valid?(text) and not Regex.match?(~r/\p{Cc}/u, text)

  # Non-empty UTF-8 without NUL or line breaks, within the byte cap.
  defp valid_workspace?(workspace) do
    String.valid?(workspace) and byte_size(workspace) in 1..@max_workspace and
      not String.contains?(workspace, <<0>>) and
      not String.contains?(workspace, ["\n", "\r"])
  end

  defp chat_path(dir, id), do: Path.join(dir, id <> ".json")
  defp settings_path(dir), do: Path.join(dir, "settings.json")
  defp hidden_path(dir), do: Path.join(dir, "hidden.json")
end
