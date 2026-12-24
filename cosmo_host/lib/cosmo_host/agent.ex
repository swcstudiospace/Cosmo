defmodule CosmoHost.Agent do
  @moduledoc """
  The agent engine's API. A session is a process driven by the proved turn
  kernel; its turns are continuum graph nodes and its history is journalled, so
  a session that is not running is started again from the journal on first use.
  """

  alias CosmoHost.Agent.{Graph, Journal, Provider, Session, Tools}

  @type status :: %{String.t() => term()}

  @lanes ["steering", "aside", "follow_up", "continuation"]
  @sources ["operator", "runtime"]
  @timeout 60_000

  @doc """
  Open a session. Options: `:title`, `:owner` (default `"operator"`), `:kind`
  (`"primary"` by default; `"review"`, `"child"` and `"scheduled"` mark sessions
  the engine opens itself), `:depth` and `:parent` for child sessions, `:tools`,
  `:max_model_calls` (default 32), the `:provider`, `:journal` and `:graph`
  modules, and `:backoff_ms` (`{first, longest}`).
  """
  @spec open_session(keyword()) :: {:ok, String.t()} | {:error, term()}
  def open_session(opts \\ []) do
    id = "agt-" <> (:crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower))
    tools = Keyword.get_lazy(opts, :tools, &Tools.default/0)

    with :ok <- check_limit(Keyword.get(opts, :max_model_calls, 32)),
         :ok <- check_title(opts[:title]),
         {:ok, tools} <- Tools.validate(tools),
         :ok <- check_owner_tools(Keyword.get(opts, :owner, "operator"), tools),
         {:ok, _pid} <- start(id, Keyword.merge(defaults(opts), tools: tools, new: true)) do
      {:ok, id}
    end
  end

  # Built-in tools refuse every non-operator principal at call time; refuse
  # that pairing at open time instead, before any turn can consume a call.
  defp check_owner_tools("operator", _tools), do: :ok

  defp check_owner_tools(owner, tools) when is_binary(owner) and owner != "" do
    builtin = MapSet.new(CosmoHost.Agent.Tools.Builtin.tools(), & &1.name)

    if Enum.any?(tools, &MapSet.member?(builtin, &1.name)),
      do: {:error, :operator_only},
      else: :ok
  end

  defp check_owner_tools(_owner, _tools), do: {:error, :invalid_owner}

  @doc """
  Queue an input. Options: `:lane` (`"follow_up"` by default) and `:source`
  (`"operator"` by default).
  """
  @spec submit(String.t(), String.t(), keyword()) :: {:ok, String.t()} | {:error, term()}
  def submit(session_id, content, opts \\ []) do
    lane = Keyword.get(opts, :lane, "follow_up")
    source = Keyword.get(opts, :source, "operator")

    cond do
      not is_binary(content) or String.trim(content) == "" -> {:error, :invalid_content}
      lane not in @lanes -> {:error, :invalid_lane}
      source not in @sources -> {:error, :invalid_source}
      true -> call(session_id, {:submit, content, lane, source})
    end
  end

  @doc "Answer a pending approval. Only the operator may (`:principal`)."
  @spec answer_approval(String.t(), String.t(), boolean(), keyword()) :: :ok | {:error, term()}
  def answer_approval(session_id, call_id, approved, opts \\ []) when is_boolean(approved) do
    case Keyword.get(opts, :principal) do
      "operator" -> call(session_id, {:answer_approval, call_id, approved})
      _other -> {:error, :operator_only}
    end
  end

  @doc "End the running turn. Queued inputs stay queued."
  @spec cancel(String.t()) :: :ok | {:error, term()}
  def cancel(session_id), do: call(session_id, :cancel)

  @spec status(String.t()) :: {:ok, status()} | {:error, term()}
  def status(session_id), do: call(session_id, :status)

  @doc """
  Every session that is running or in the default journal. Listing is a
  read side: a stopped session is reported from its journal and is not
  revived (revival happens on first direct use instead).
  """
  @spec list() :: [status()]
  def list do
    journal = Journal.default()

    journalled =
      try do
        case journal.sessions() do
          {:ok, ids} -> ids
          {:error, _} -> []
        end
      rescue
        _ -> []
      catch
        _, _ -> []
      end

    running = Registry.select(CosmoHost.Agent.Registry, [{{:"$1", :_, :_}, [], [:"$1"]}])

    (journalled ++ running)
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.flat_map(fn id ->
      case whereis(id) do
        nil -> stopped_status(journal, id)
        pid -> live_status(journal, id, pid)
      end
    end)
  end

  @spec transcript(String.t()) :: {:ok, [map()]} | {:error, term()}
  def transcript(session_id), do: call(session_id, :transcript)

  @doc "Receive `{:agent_turn, session_id, summary}` whenever any session's turn ends."
  @spec subscribe_turns() :: :ok
  def subscribe_turns, do: :ok = Phoenix.PubSub.subscribe(CosmoHost.PubSub, "agent:turns")

  @doc """
  Receive `{:agent_event, session_id, entry}` for each new transcript entry and
  engine event of the session.
  """
  @spec subscribe(String.t()) :: :ok
  def subscribe(session_id) do
    :ok = Phoenix.PubSub.subscribe(CosmoHost.PubSub, "agent:" <> session_id)
  end

  @doc "The session's process, when it is running."
  @spec whereis(String.t()) :: pid() | nil
  def whereis(session_id) do
    case Registry.lookup(CosmoHost.Agent.Registry, session_id) do
      [{pid, _}] -> if Process.alive?(pid), do: pid
      [] -> nil
    end
  end

  defp check_limit(limit) when is_integer(limit) and limit >= 1 and limit <= 1_000_000, do: :ok
  defp check_limit(_limit), do: {:error, :invalid_max_model_calls}

  # The title reaches the graph as written: no control characters.
  defp check_title(nil), do: :ok

  defp check_title(title) do
    if is_binary(title) and String.valid?(title) and String.length(title) <= 200 and
         not String.match?(title, ~r/[\x00-\x1F\x7F]/),
       do: :ok,
       else: {:error, :invalid_title}
  end

  defp call(session_id, message) do
    with {:ok, pid} <- revive(session_id), do: call_pid(pid, message)
  end

  # A session can die (or time out) between revive and the call, or while
  # handling it; that is an error tuple for the caller, never an exit.
  defp call_pid(pid, message) do
    GenServer.call(pid, message, @timeout)
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  defp live_status(journal, id, pid) do
    result =
      try do
        GenServer.call(pid, :status, 250)
      catch
        :exit, _ -> :timeout
      end

    case result do
      {:ok, status} -> [status]
      _ -> stopped_status(journal, id)
    end
  end

  # The same shape Session.status/1 reports, derived from the journal
  # alone so that listing never starts a process.
  defp stopped_status(journal, id) do
    if function_exported?(journal, :summary, 1) do
      case safe_summary(journal, id) do
        {:ok, %{} = summary} -> [summary]
        _other -> []
      end
    else
      loaded =
        try do
          journal.load(id)
        rescue
          _ -> {:error, :corrupt_journal}
        catch
          _, _ -> {:error, :corrupt_journal}
        end

      case loaded do
        {:ok, [_ | _] = records} -> [stopped(id, records)]
        _other -> []
      end
    end
  end

  defp safe_summary(journal, id) do
    journal.summary(id)
  rescue
    _ -> {:error, :corrupt_journal}
  catch
    _, _ -> {:error, :corrupt_journal}
  end

  defp stopped(id, records) do
    stored = Enum.find(records, %{}, &(&1["kind"] == "session"))
    last_start = records |> Enum.filter(&(&1["kind"] == "turn_start")) |> List.last()
    last_end = records |> Enum.filter(&(&1["kind"] == "turn_end")) |> List.last()

    %{
      "id" => id,
      "title" => stored["title"] || "session " <> id,
      "owner" => stored["owner"] || "operator",
      "kind" => stored["kind_of"] || "primary",
      "depth" => stored["depth"] || 0,
      "parent" => stored["parent"],
      "state" => if(unfinished_records?(records), do: "held", else: "idle"),
      "turn" => if(last_start, do: last_start["turn"] || 0, else: 0),
      "pending_approvals" => [],
      "last_reason" => if(last_end, do: last_end["reason"]),
      "node_id" => if(last_start, do: last_start["node_id"])
    }
  end

  defp unfinished_records?(records) do
    started = for %{"kind" => "turn_start", "turn" => n} <- records, into: MapSet.new(), do: n
    ended = for %{"kind" => "turn_end", "turn" => n} <- records, into: MapSet.new(), do: n
    admitted = for %{"kind" => "input", "id" => id} <- records, into: MapSet.new(), do: id

    not MapSet.subset?(started, ended) or
      Enum.any?(records, fn
        %{"kind" => "queued", "id" => id} -> not MapSet.member?(admitted, id)
        _ -> false
      end)
  end

  @doc false
  # Start a stopped session from its journal. `opts` are the modules and tools it
  # was opened with when they are still known (crash revival); at boot they are
  # the defaults, with the tools limited to those the session was granted.
  @spec revive(String.t(), keyword()) :: {:ok, pid()} | {:error, term()}
  def revive(session_id, opts \\ []) do
    case whereis(session_id) do
      nil -> start_from_journal(session_id, defaults(opts))
      pid -> {:ok, pid}
    end
  end

  defp start_from_journal(session_id, opts) do
    loaded =
      try do
        Keyword.fetch!(opts, :journal).load(session_id)
      rescue
        _ -> {:error, :corrupt_journal}
      catch
        _, _ -> {:error, :corrupt_journal}
      end

    case loaded do
      {:ok, []} ->
        {:error, :not_found}

      {:ok, records} ->
        tools = Keyword.get_lazy(opts, :tools, fn -> granted(records) end)

        with {:ok, tools} <- Tools.validate(tools) do
          start(session_id, opts |> Keyword.delete(:new) |> Keyword.put(:tools, tools))
        end

      {:error, _} = error ->
        error
    end
  end

  # A revived session gets the tools it was opened with, with the decisions it
  # was opened with, never more. Without that record it gets none.
  defp granted(records) do
    case Enum.find(records, &(&1["kind"] == "session")) do
      %{"tools" => names} = session when is_list(names) ->
        decisions = session["decisions"] || %{}

        for tool <- Tools.default(), tool.name in names do
          %{tool | decision: Map.get(decisions, tool.name, tool.decision)}
        end

      _ ->
        []
    end
  end

  # Resolved once, so that a restart by the supervisor gets the same modules.
  defp defaults(opts) do
    opts
    |> Keyword.put_new_lazy(:provider, &Provider.default/0)
    |> Keyword.put_new_lazy(:journal, &Journal.default/0)
    |> Keyword.put_new_lazy(:graph, &Graph.default/0)
  end

  defp start(session_id, opts) do
    spec = %{
      id: Session,
      start: {Session, :start_link, [{session_id, opts}]},
      restart: :temporary
    }

    case DynamicSupervisor.start_child(CosmoHost.Agent.SessionSupervisor, spec) do
      {:ok, pid} -> {:ok, pid}
      {:error, {:already_started, pid}} -> {:ok, pid}
      {:error, _} = error -> error
    end
  end
end
