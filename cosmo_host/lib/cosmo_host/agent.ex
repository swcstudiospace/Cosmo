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
  `:max_model_calls` (without it the turn's budget follows the request's
  effort), the `:max_turn_tokens`, `:max_session_tokens` and `:max_turn_ms`
  budgets, `:hooks` (guard modules), the `:provider`, `:journal` and `:graph`
  modules, and `:backoff_ms` (`{first, longest}`).
  """
  @spec open_session(keyword()) :: {:ok, String.t()} | {:error, term()}
  def open_session(opts \\ []) do
    id = "agt-" <> (:crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower))
    tools = Keyword.get_lazy(opts, :tools, &Tools.default/0)

    with :ok <- check_limit(Keyword.get(opts, :max_model_calls, 32)),
         :ok <- check_title(opts[:title]),
         {:ok, tools} <- Tools.validate(tools),
         {:ok, _pid} <- start(id, Keyword.merge(defaults(opts), tools: tools, new: true)) do
      {:ok, id}
    end
  end

  @doc """
  Queue an input. Options: `:lane` (`"follow_up"` by default) and `:source`
  (`"operator"` by default).
  """
  @spec submit(String.t(), String.t(), keyword()) :: {:ok, String.t()} | {:error, term()}
  def submit(session_id, content, opts \\ []) do
    lane = Keyword.get(opts, :lane, "follow_up")
    source = Keyword.get(opts, :source, "operator")

    cond do
      not is_binary(content) or content == "" -> {:error, :invalid_content}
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

  @doc "Switch between `\"execute\"` and the read-only `\"plan\"` mode. Operator only."
  @spec set_mode(String.t(), String.t(), keyword()) :: :ok | {:error, term()}
  def set_mode(session_id, mode, opts \\ []) do
    cond do
      opts[:principal] != "operator" -> {:error, :operator_only}
      mode not in ["execute", "plan"] -> {:error, :invalid_mode}
      true -> call(session_id, {:set_mode, mode})
    end
  end

  @doc "Answer a question of `ask_operator`; the answer becomes an operator input. Operator only."
  @spec answer_question(String.t(), String.t(), String.t(), keyword()) ::
          {:ok, String.t()} | {:error, term()}
  def answer_question(session_id, question_id, answer, opts \\ []) do
    cond do
      opts[:principal] != "operator" -> {:error, :operator_only}
      not is_binary(answer) or not String.valid?(answer) -> {:error, :invalid_content}
      String.trim(answer) == "" or String.length(answer) > 100_000 -> {:error, :invalid_content}
      true -> call(session_id, {:answer_question, question_id, answer})
    end
  end

  @doc false
  # For the `ask_operator` tool.
  def ask_question(session_id, question, choices),
    do: call(session_id, {:ask_question, question, choices})

  @doc false
  # For the `plan_write` tool.
  def write_plan(session_id, items), do: call(session_id, {:write_plan, items})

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
  def list, do: %{} |> list_cached() |> elem(0)

  @doc """
  `list/0` for a caller that lists repeatedly: also returns the statuses of
  the stopped sessions, to pass to the next call so that their journals are
  not loaded again. A stopped session's journal only changes once it runs
  again, so drop its entry when one of its turns ends (`subscribe_turns/0`).
  """
  @spec list_cached(%{String.t() => status()}) :: {[status()], %{String.t() => status()}}
  def list_cached(cache) do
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

    {statuses, stopped} =
      (journalled ++ running)
      |> Enum.uniq()
      |> Enum.sort()
      |> Enum.map_reduce(%{}, &current(&1, &2, journal, cache))

    {Enum.reject(statuses, &is_nil/1), stopped}
  end

  # A running session answers for itself; a stopped one is reported from its
  # journal, so that listing never starts a process.
  defp current(id, stopped, journal, cache) do
    case whereis(id) do
      nil ->
        case Map.get(cache, id) || stopped_status(journal, id) do
          nil -> {nil, stopped}
          status -> {status, Map.put(stopped, id, status)}
        end

      pid ->
        {live_status(journal, id, pid), stopped}
    end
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
      {:ok, status} -> status
      _ -> stopped_status(journal, id)
    end
  end

  defp stopped_status(journal, id) do
    loaded =
      try do
        journal.load(id)
      rescue
        _ -> {:error, :corrupt_journal}
      catch
        _, _ -> {:error, :corrupt_journal}
      end

    case loaded do
      {:ok, [_ | _] = records} -> Session.summary(id, records)
      _other -> nil
    end
  end

  @doc false
  # Start a stopped session from its journal. `opts` are the modules and tools it
  # was opened with when they are still known (crash revival); at boot they are
  # the defaults, with the provider the session was opened with and the tools
  # limited to those it was granted.
  @spec revive(String.t(), keyword()) :: {:ok, pid()} | {:error, term()}
  def revive(session_id, opts \\ []) do
    case whereis(session_id) do
      nil -> start_from_journal(session_id, opts)
      pid -> {:ok, pid}
    end
  end

  defp start_from_journal(session_id, opts) do
    journal = Keyword.get_lazy(opts, :journal, &Journal.default/0)

    loaded =
      try do
        journal.load(session_id)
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

        with {:ok, opts} <- journalled_provider(opts, records),
             {:ok, tools} <- Tools.validate(tools) do
          opts = opts |> defaults() |> Keyword.delete(:new) |> Keyword.put(:tools, tools)
          start(session_id, opts)
        end

      {:error, _} = error ->
        error
    end
  end

  # The provider the caller still knows, else the journalled one. A name this
  # host does not know starts nothing: the transcript goes to no other model.
  defp journalled_provider(opts, records) do
    if Keyword.has_key?(opts, :provider) do
      {:ok, opts}
    else
      session = Enum.find(records, %{}, &(&1["kind"] == "session"))

      with {:ok, provider} <- Provider.resolve(session["provider"]),
           do: {:ok, Keyword.put(opts, :provider, provider)}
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
