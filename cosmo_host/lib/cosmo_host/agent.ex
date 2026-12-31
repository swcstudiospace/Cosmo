defmodule CosmoHost.Agent do
  @moduledoc """
  The agent engine's API. A session is a process driven by the proved turn
  kernel; its turns are continuum graph nodes and its history is journalled, so
  a session that is not running is started again from the journal by the first
  write to it. Reading one starts nothing.
  """

  alias CosmoHost.Agent.{
    Board,
    Checkpoints,
    ChildRegistry,
    DelegationReceipts,
    Family,
    GateRunner,
    Goals,
    Graph,
    Inbox,
    Journal,
    Provider,
    Redact,
    Scheduler,
    Session,
    SessionRescue,
    Tools,
    Warden,
    Workspace
  }

  @type status :: %{String.t() => term()}
  @type link :: %{String.t() => String.t()}

  @link_fields ~w(system key url repo branch project issue pr)
  @max_links 10

  @lanes ["steering", "aside", "follow_up", "continuation"]
  @sources ["operator", "runtime"]
  @efforts ["low", "medium", "high"]
  @timeout 60_000

  @doc """
  Open a session. Options: `:title`, `:owner` (default `"operator"`), `:kind`
  (`"primary"` by default; `"review"`, `"child"` and `"scheduled"` mark sessions
  the engine opens itself), `:depth` and `:parent` for child sessions, `:tools`,
  `:max_model_calls` (without it the turn's budget follows the request's
  effort), the `:max_turn_tokens`, `:max_session_tokens` and `:max_turn_ms`
  budgets, `:hooks` (guard modules), `:observers` (fail-open observer modules,
  default `:agent_observers`), `:branch` (branch identifier, default `"main"`),
  `:provider`, `:journal` and `:graph`
  modules, `:backoff_ms` (`{first, longest}`), `:links` (`normalize_link/1`),
  `:inbox_threshold` (inline notice limit), `:max_stop_nudges` (per-turn stop
  gate nudges), `:denial_breaker` (consecutive denial threshold for a hard
  stop; default 3), `:guardian` (module, `{module, opts}` or a 2-arity
  function for optional ask-call guardian checks), `:secrets` (registered
  secret values replaced by placeholders in model requests and restored in
  tool arguments; defaults to `:agent_secret_values`), `:workspace` (one of
  `Workspace.allowed/0`'s paths for this session's file and shell tools; nil
  keeps the default root), `:keep_alive_children` / `:child_pool_size` /
  `:child_pool_ttl_ms` (keep-alive delegated children), `:gates` (quality-gate
  commands run after settled turns) and `:family_tools` (add the family
  messaging and claim-board tools).
  """
  @spec open_session(keyword()) :: {:ok, String.t()} | {:error, term()}
  def open_session(opts \\ []) do
    id = "agt-" <> (:crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower))
    tools = Keyword.get_lazy(opts, :tools, &Tools.default/0)
    tools = if opts[:family_tools] == true, do: add_family_tools(tools), else: tools

    with :ok <- check_limit(Keyword.get(opts, :max_model_calls, 32)),
         :ok <- check_title(opts[:title]),
         {:ok, links} <- normalize_links(Keyword.get(opts, :links, [])),
         {:ok, workspace} <- check_workspace(opts[:workspace]),
         {:ok, tools} <- Tools.validate(tools),
         opts =
           Keyword.merge(defaults(opts),
             tools: tools,
             links: links,
             workspace: workspace,
             new: true
           ),
         {:ok, _pid} <- start(id, opts) do
      {:ok, id}
    end
  end

  defp check_workspace(nil), do: {:ok, nil}
  defp check_workspace(workspace), do: Workspace.resolve_workspace(workspace)

  defp add_family_tools(tools) when is_list(tools) do
    names = MapSet.new(tools, & &1.name)
    tools ++ Enum.reject(Family.tools() ++ Board.tools(), &MapSet.member?(names, &1.name))
  end

  defp add_family_tools(tools), do: tools

  @doc """
  Queue an input. Options: `:lane` (`"follow_up"` by default), `:source`
  (`"operator"` by default), `:key` (1..200 bytes): an input already recorded
  under the key is not recorded again, and its id is returned; `:original`,
  what the operator typed when `content` was made from it (a command's
  instructions): planning, magic words and the turn's effort go by it; and
  `:effort` (`"low"`, `"medium"` or `"high"`, nil by default), which overrides
  the effort the input's words would be classified as.
  """
  @spec submit(String.t(), String.t(), keyword()) :: {:ok, String.t()} | {:error, term()}
  def submit(session_id, content, opts \\ []) do
    lane = Keyword.get(opts, :lane, "follow_up")
    source = Keyword.get(opts, :source, "operator")
    key = opts[:key]
    original = opts[:original]
    effort = opts[:effort]

    cond do
      not is_binary(content) or content == "" -> {:error, :invalid_content}
      lane not in @lanes -> {:error, :invalid_lane}
      source not in @sources -> {:error, :invalid_source}
      not key?(key) -> {:error, :invalid_key}
      not original?(original) -> {:error, :invalid_original}
      not effort?(effort) -> {:error, :invalid_effort}
      true -> call(session_id, {:submit, content, lane, source, key, original, effort})
    end
  end

  defp original?(nil), do: true
  defp original?(text), do: is_binary(text) and text != "" and String.valid?(text)

  defp effort?(nil), do: true
  defp effort?(effort), do: effort in @efforts

  defp key?(nil), do: true
  defp key?(key), do: is_binary(key) and byte_size(key) in 1..200

  @doc "Answer a pending approval. Only the operator may (`:principal`)."
  @spec answer_approval(String.t(), String.t(), boolean(), keyword()) :: :ok | {:error, term()}
  def answer_approval(session_id, call_id, approved, opts \\ []) when is_boolean(approved) do
    case Keyword.get(opts, :principal) do
      "operator" -> call(session_id, {:answer_approval, call_id, approved})
      _other -> {:error, :operator_only}
    end
  end

  @doc """
  Approve one pending effect fence, identifying it by its 24-hex digest from
  session status. Records the resolution durably; operator only when a
  `:principal` is given. `clear_fence/3` is the same operation under its
  fence-clearing name.
  """
  @spec approve_fence(String.t(), String.t(), keyword()) :: :ok | {:error, term()}
  def approve_fence(session_id, digest, opts \\ []) do
    cond do
      opts[:principal] not in [nil, "operator"] -> {:error, :operator_only}
      not CosmoHost.Agent.EffectFence.valid_digest?(digest) -> {:error, :invalid_fence_digest}
      true -> call(session_id, {:approve_fence, digest})
    end
  end

  @doc "Resolve one pending effect fence by digest."
  @spec clear_fence(String.t(), String.t(), keyword()) :: :ok | {:error, term()}
  def clear_fence(session_id, digest, opts \\ []), do: approve_fence(session_id, digest, opts)

  @doc "The session's pending effect-fence digests."
  @spec pending_fences(String.t()) :: {:ok, [String.t()]} | {:error, term()}
  def pending_fences(session_id) do
    case status(session_id) do
      {:ok, %{"pending_fences" => digests}} when is_list(digests) -> {:ok, digests}
      {:ok, _status} -> {:ok, []}
      {:error, _reason} = error -> error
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

  @doc """
  End the running turn. Queued inputs stay queued. A given-up session's turn is
  ended in its journal, and the session stays down.
  """
  @spec cancel(String.t()) :: :ok | {:error, term()}
  def cancel(session_id) do
    case call(session_id, :cancel) do
      {:error, :gave_up} -> Warden.cancel(session_id)
      result -> result
    end
  end

  @doc """
  Take up again what did not complete: queued inputs that did not start, else
  a turn that ended without completing. `"input_id"` is the runtime's new input,
  nil when only queued ones were started.
  """
  @spec retry(String.t()) :: {:ok, %{String.t() => String.t() | nil}} | {:error, term()}
  def retry(session_id), do: call(session_id, {:retry_turn})

  @doc """
  Move a session to the provider named `"muse"` or `"grokbot"`, across
  restarts. A parked turn asks it at once; a request in flight finishes on the
  old one. Operator only.
  """
  @spec set_provider(String.t(), String.t(), keyword()) :: :ok | {:error, term()}
  def set_provider(session_id, name, opts \\ []) do
    cond do
      opts[:principal] != "operator" -> {:error, :operator_only}
      not is_binary(name) -> {:error, :invalid_provider}
      true -> switch_provider(session_id, Provider.resolve(name))
    end
  end

  # A name resolves only to a built-in module, which has a canonical name.
  defp switch_provider(session_id, {:ok, module}),
    do: call(session_id, {:set_provider, Provider.name(module), module})

  defp switch_provider(_session_id, error), do: error

  @doc """
  Take back a queued input, the one being planned included. When the running
  turn already holds it, the turn is cancelled with it.
  """
  @spec withdraw(String.t(), String.t()) :: :ok | {:error, term()}
  def withdraw(session_id, input_id), do: call(session_id, {:withdraw, input_id})

  @doc """
  Update a queued input's content and/or effort/meta, under its expected
  `version`. A stale version answers `{:error, {:stale_version, current}}`;
  success returns the updated entry with its new version.
  """
  @spec update_input(String.t(), String.t(), pos_integer(), map() | keyword()) ::
          {:ok, map()} | {:error, term()}
  def update_input(session_id, input_id, version, changes) do
    cond do
      not is_binary(input_id) or input_id == "" -> {:error, :invalid_input_id}
      not (is_integer(version) and version >= 1) -> {:error, :invalid_version}
      not (is_map(changes) or is_list(changes)) -> {:error, :invalid_changes}
      true -> call(session_id, {:update_input, input_id, version, changes})
    end
  end

  @doc """
  Move a queued input to a 0-based queue position under its expected
  `version`, returning the moved entry with its new version.
  """
  @spec reorder_input(String.t(), String.t(), pos_integer(), non_neg_integer()) ::
          {:ok, map()} | {:error, term()}
  def reorder_input(session_id, input_id, version, position) do
    cond do
      not is_binary(input_id) or input_id == "" -> {:error, :invalid_input_id}
      not (is_integer(version) and version >= 1) -> {:error, :invalid_version}
      not (is_integer(position) and position >= 0) -> {:error, :invalid_position}
      true -> call(session_id, {:reorder_input, input_id, version, position})
    end
  end

  @doc "Move a queued input to the front under its expected `version`."
  @spec promote_input(String.t(), String.t(), pos_integer()) :: {:ok, map()} | {:error, term()}
  def promote_input(session_id, input_id, version) do
    cond do
      not is_binary(input_id) or input_id == "" -> {:error, :invalid_input_id}
      not (is_integer(version) and version >= 1) -> {:error, :invalid_version}
      true -> call(session_id, {:promote_input, input_id, version})
    end
  end

  @doc """
  Withdraw a queued input under its expected `version`, returning the
  withdrawn entry with its new version.
  """
  @spec withdraw_input(String.t(), String.t(), pos_integer()) ::
          {:ok, map()} | {:error, term()}
  def withdraw_input(session_id, input_id, version) do
    cond do
      not is_binary(input_id) or input_id == "" -> {:error, :invalid_input_id}
      not (is_integer(version) and version >= 1) -> {:error, :invalid_version}
      true -> call(session_id, {:withdraw_input, input_id, version})
    end
  end

  @doc """
  Add a durable notice (type, content and optional lane/source/key/effort/meta)
  to the session's inbox and deliver pending notices. Delivery is inline below
  the configured threshold and one coalesced continuation row above it.
  """
  @spec inbox_notice(String.t(), map() | keyword()) ::
          {:ok, %{String.t() => [String.t()]}} | {:error, term()}
  def inbox_notice(session_id, notice) do
    case Inbox.normalize(notice) do
      {:ok, _attrs} -> call(session_id, {:inbox_notice, notice})
      {:error, reason} -> {:error, reason}
    end
  end

  @doc "The session's pending inbox notices (oldest first). A stopped session is read from its journal."
  @spec inbox(String.t()) :: {:ok, [map()]} | {:error, term()}
  def inbox(session_id) do
    read(
      session_id,
      :inbox,
      fn records -> {:ok, Inbox.pending(records)} end,
      fn reason -> {:error, cause(reason)} end
    )
  end

  @doc "Deliver any pending inbox notices of the session now."
  @spec inbox_flush(String.t()) ::
          {:ok, %{String.t() => [String.t()]}} | {:error, term()}
  def inbox_flush(session_id), do: call(session_id, {:inbox_flush})

  @doc "How many inbox notices are pending."
  @spec inbox_pending(String.t()) :: {:ok, non_neg_integer()} | {:error, term()}
  def inbox_pending(session_id) do
    case inbox(session_id) do
      {:ok, notices} -> {:ok, length(notices)}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  End the running turn and start nothing until `resume/1`, across restarts.
  Option `:drop_queued` withdraws the queued inputs.
  """
  @spec halt(String.t(), keyword()) :: :ok | {:error, term()}
  def halt(session_id, opts \\ []) do
    drop? = opts[:drop_queued] == true

    Warden.locked(session_id, fn ->
      case whereis(session_id) do
        nil -> Warden.halt(session_id, drop?)
        pid -> call_pid(pid, {:halt, drop?})
      end
    end)
  end

  @doc "Let a halted session start its queued inputs again."
  @spec resume(String.t()) :: :ok | {:error, term()}
  def resume(session_id), do: call(session_id, {:resume})

  @doc "The session's state. A stopped session is read from its journal, not started."
  @spec status(String.t()) :: {:ok, status()} | {:error, term()}
  def status(session_id) do
    read(session_id, :status, &{:ok, Session.summary(session_id, &1)}, fn reason ->
      {:ok, unreadable(session_id, reason)}
    end)
  end

  @doc """
  Every session that is running or in the default journal. Listing is a
  read side: a stopped session is reported from its journal and is not
  revived. One whose journal cannot be read has the state `"unreadable"`.
  """
  @spec list() :: [status()]
  def list, do: %{} |> list_cached() |> elem(0)

  @doc """
  `list/0` for a caller that lists repeatedly: also returns the statuses of
  the stopped sessions, to pass to the next call so that their journals are
  not loaded again, and why the journal could not be listed, if it could not
  (then only the running sessions are there). Drop a session's entry when one
  of its turns ends (`subscribe_turns/0`) and when its journal is written while
  it is stopped (`subscribe_writes/0`).
  """
  @spec list_cached(%{String.t() => status()}) ::
          {[status()], %{String.t() => status()}, String.t() | nil}
  def list_cached(cache) do
    journal = Journal.default()

    {journalled, listing_error} =
      try do
        case journal.sessions() do
          {:ok, ids} -> {ids, nil}
          {:error, reason} -> {[], describe(reason)}
        end
      rescue
        error -> {[], describe(error)}
      catch
        kind, reason -> {[], describe({kind, reason})}
      end

    running = Registry.select(CosmoHost.Agent.Registry, [{{:"$1", :_, :_}, [], [:"$1"]}])

    {statuses, stopped} =
      (journalled ++ running)
      |> Enum.uniq()
      |> Enum.sort()
      |> read_statuses(journal, cache)

    {statuses, stopped, listing_error}
  end

  @doc """
  `list_cached/1` for the named sessions only, without listing the journal: the
  statuses of those that exist, and of the stopped ones among them to pass to
  the next call. Like a listing it starts nothing.
  """
  @spec statuses_cached([String.t()], %{String.t() => status()}) ::
          {[status()], %{String.t() => status()}}
  def statuses_cached(ids, cache), do: read_statuses(ids, Journal.default(), cache)

  defp read_statuses(ids, journal, cache) do
    {statuses, stopped} = Enum.map_reduce(ids, %{}, &current(&1, &2, journal, cache))
    {Enum.reject(statuses, &is_nil/1), stopped}
  end

  @doc """
  The sessions that wait for something, one entry each. `statuses` is what
  `list/0` gave. Child sessions are their parents' concern.
  """
  @spec attention([status()]) :: [
          %{
            id: String.t(),
            kind: atom(),
            reason: String.t() | nil,
            since: String.t() | nil,
            links: [link()]
          }
        ]
  def attention(statuses \\ list()) do
    needs = Map.new(Goals.needs_user(), &{&1["session_id"], &1["reason"]})

    for %{"id" => id} = status <- statuses,
        status["kind"] != "child",
        {kind, reason} <- [waits_for(status, needs)] do
      %{
        id: id,
        kind: kind,
        reason: reason,
        since: status["held_since"] || status["updated_at"],
        links: status["links"] || []
      }
    end
  end

  defp waits_for(%{"state" => "unreadable", "error" => error}, _needs), do: {:unreadable, error}

  defp waits_for(%{"state" => "gave_up"} = status, _needs),
    do: {:given_up, status["give_up_reason"]}

  defp waits_for(%{"pending_approvals" => [_ | _] = pending}, _needs),
    do: {:waiting_approval, Enum.map_join(pending, ", ", & &1["name"])}

  defp waits_for(%{"questions" => [question | _]}, _needs),
    do: {:waiting_question, question["question"]}

  defp waits_for(%{"id" => id} = status, needs) do
    cond do
      is_map_key(needs, id) ->
        {:needs_user, needs[id]}

      status["state"] == "held" ->
        {:held, status["held_reason"]}

      status["state"] == "idle" ->
        failed_turn(status["last_reason"], status["last_error"])

      true ->
        nil
    end
  end

  # `last_error` is set by a turn that did not complete; a cancel was asked for.
  defp failed_turn(reason, error) when error == nil or reason == "cancelled", do: nil
  defp failed_turn("provider_failed", error), do: {:provider_failed, error}
  defp failed_turn(reason, reason), do: {:turn_failed, reason}
  defp failed_turn(reason, error), do: {:turn_failed, "#{reason}: #{error}"}

  @doc """
  A link names the work a session serves: `"system"` (`"github"`, `"plane"`,
  `"board"` or `"session-fork"` — the fork relation of
  `CosmoHost.Agent.SessionRegistry`, whose key is the parent session's id and
  whose branch is the fork's journal seq) and `"key"` (`"owner/repo#12"`, `"CORE-12"`), and optionally `"url"` (https),
  `"repo"`, `"branch"`, `"project"`, `"issue"` and `"pr"`. Without a key it is
  made of the issue, or of the repository with the PR, issue or branch. Atom
  keys and integer numbers are taken too.
  """
  @spec normalize_link(term()) :: {:ok, link()} | {:error, :invalid_link}
  def normalize_link(%{} = link) do
    link =
      for {key, value} <- link, value != nil, into: %{} do
        {to_string(key), if(is_integer(value), do: Integer.to_string(value), else: value)}
      end

    with true <- Enum.all?(link, fn {key, value} -> key in @link_fields and text?(value) end),
         %{"system" => system} when system in ["github", "plane", "board", "session-fork"] <-
           link,
         true <- String.starts_with?(link["url"] || "https://", "https://"),
         key when is_binary(key) <- link["key"] || derived_key(link),
         true <- text?(key) do
      {:ok, Map.put(link, "key", key)}
    else
      _ -> {:error, :invalid_link}
    end
  end

  def normalize_link(_link), do: {:error, :invalid_link}

  @doc "What two links to the same work have in common: `\"<system>:<key>\"`."
  @spec link_key(link()) :: String.t()
  def link_key(%{"system" => system, "key" => key}), do: system <> ":" <> key

  @doc "Link a session to the work it serves."
  @spec add_link(String.t(), map()) :: :ok | {:error, term()}
  def add_link(session_id, link) do
    with {:ok, link} <- normalize_link(link), do: call(session_id, {:add_link, link})
  end

  @doc """
  The sessions linked to the work, the last active first. Child sessions are left
  out. GitHub repositories and Plane keys are matched whatever their case.
  """
  @spec find_by_link(String.t() | map()) :: [String.t()]
  def find_by_link(key) when is_binary(key) do
    key = fold_key(key)

    list()
    |> Enum.filter(fn status ->
      status["kind"] != "child" and
        Enum.any?(status["links"] || [], &(fold_key(link_key(&1)) == key))
    end)
    |> Enum.sort_by(&(&1["updated_at"] || ""), :desc)
    |> Enum.map(& &1["id"])
  end

  def find_by_link(link) do
    case normalize_link(link) do
      {:ok, link} -> find_by_link(link_key(link))
      {:error, _} -> []
    end
  end

  @doc """
  The session that serves the linked work, revived; else a new one linked to it.
  Takes the options of `open_session/1` and `:seed`, the first input of a new
  session.
  """
  @spec open_or_resume(map(), keyword()) :: {:ok, String.t()} | {:error, term()}
  def open_or_resume(link, opts \\ []) do
    with {:ok, link} <- normalize_link(link) do
      key = fold_key(link_key(link))

      # One at a time for the same work, so that two callers get one session.
      :global.trans(
        {{__MODULE__, key}, self()},
        fn ->
          case find_by_link(key) do
            [id | _] -> with {:ok, _pid} <- Warden.revive(id), do: {:ok, id}
            [] -> open_linked(link, opts)
          end
        end,
        [node()]
      )
    end
  end

  # Trackers ignore case in these; a branch name after `@` does not.
  defp fold_key("github:" <> key) do
    case String.split(key, "@", parts: 2) do
      [repo, branch] -> "github:" <> String.downcase(repo) <> "@" <> branch
      [key] -> "github:" <> String.downcase(key)
    end
  end

  defp fold_key("plane:" <> key), do: "plane:" <> String.downcase(key)
  defp fold_key(key), do: key

  defp open_linked(link, opts) do
    {seed, opts} = Keyword.pop(opts, :seed)
    opts = Keyword.update(opts, :links, [link], &[link | &1])

    with {:ok, id} <- open_session(opts),
         {:ok, _input} <- if(seed, do: submit(id, seed), else: {:ok, nil}) do
      {:ok, id}
    end
  end

  defp normalize_links(links) when is_list(links) and length(links) <= @max_links do
    Enum.reduce_while(links, {:ok, []}, fn link, {:ok, done} ->
      case normalize_link(link) do
        {:ok, link} -> {:cont, {:ok, done ++ [link]}}
        error -> {:halt, error}
      end
    end)
  end

  defp normalize_links(_links), do: {:error, :invalid_link}

  defp text?(value) do
    is_binary(value) and byte_size(value) in 1..200 and String.valid?(value) and
      not String.match?(value, ~r/[\x00-\x1F\x7F]/)
  end

  defp derived_key(%{"system" => "plane"} = link), do: link["issue"]

  defp derived_key(%{"repo" => repo} = link) do
    cond do
      number = link["pr"] || link["issue"] -> repo <> "#" <> number
      branch = link["branch"] -> repo <> "@" <> branch
      true -> nil
    end
  end

  defp derived_key(_link), do: nil

  @doc false
  # For the `job_start` tool.
  def job_started(session_id, job_id, command) do
    command = command |> Redact.scrub() |> String.slice(0, 500)
    call(session_id, {:job_started, job_id, command})
  end

  @doc false
  # A job's end, told to the session once; `content` is its input, nil for none.
  def job_ended(session_id, job_id, content),
    do: call(session_id, {:job_ended, job_id, content})

  @doc false
  # Tell the session of the jobs its journal holds that the runner does not.
  def reconcile_jobs(session_id), do: call(session_id, {:reconcile_jobs})

  # A running session answers for itself; a stopped one is reported from its
  # journal, so that listing never starts a process.
  defp current(id, stopped, journal, cache) do
    case whereis(id) do
      nil ->
        case Map.get(cache, id) || stopped_status(journal, id) do
          nil -> {nil, stopped}
          # Asked again next time: the journal may answer then.
          %{"state" => "unreadable"} = status -> {status, stopped}
          status -> {status, Map.put(stopped, id, status)}
        end

      pid ->
        {live_status(journal, id, pid), stopped}
    end
  end

  @doc """
  The session's transcript. A stopped session's is read from its journal.

  Options: `:branch` (defaults to the session's branch), and a window:
  `:tail` keeps the last N entries, `:offset` skips entries and `:limit` bounds
  the result. A branch's rewind markers hide the entries they rewound without
  removing them from the journal.
  """
  @spec transcript(String.t(), keyword()) :: {:ok, [map()]} | {:error, term()}
  def transcript(session_id, opts \\ []) do
    window = Keyword.take(opts, [:tail, :offset, :limit])

    from_records = fn records ->
      branch = Keyword.get(opts, :branch) || stored_branch(records)

      entries =
        records
        |> Journal.records_on(branch)
        |> Session.public()
        |> Journal.window(window)

      {:ok, entries}
    end

    read(session_id, {:transcript, opts}, from_records, &{:error, cause(&1)})
  end

  @doc """
  Record a rewind marker on a session's journal (never deleting records),
  hiding records after `to_seq` from that branch's transcript and model
  messages. Options: `:branch` (default: the session's current branch).
  """
  @spec rewind(String.t(), non_neg_integer(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def rewind(session_id, to_seq, opts \\ []) do
    case whereis(session_id) do
      nil -> Journal.rewind(Journal.default(), session_id, to_seq, opts)
      pid -> call_pid(pid, {:rewind, to_seq, opts})
    end
  end

  @doc """
  Create (fork) a branch in a session's journal from a point (`:from_seq`,
  default the parent's head; `:parent`, default the session's branch).
  """
  @spec create_branch(String.t(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def create_branch(session_id, branch, opts \\ []) do
    case whereis(session_id) do
      nil -> Journal.create_branch(Journal.default(), session_id, branch, opts)
      pid -> call_pid(pid, {:create_branch, branch, opts})
    end
  end

  @doc "Alias of `create_branch/3`."
  @spec fork_branch(String.t(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def fork_branch(session_id, branch, opts \\ []), do: create_branch(session_id, branch, opts)

  @doc "The branches recorded in a session's journal."
  @spec branches(String.t()) :: {:ok, [map()]} | {:error, term()}
  def branches(session_id) do
    case whereis(session_id) do
      nil ->
        Journal.branches(Journal.default(), session_id)

      pid ->
        case call_pid(pid, :branches) do
          list when is_list(list) -> {:ok, list}
          {:error, _} = error -> error
        end
    end
  end

  defp stored_branch(records) do
    case Enum.find(records, &(&1["kind"] == "session")) do
      %{"branch" => branch} when is_binary(branch) -> branch
      _other -> Journal.default_branch()
    end
  end

  @doc """
  The delegation receipts of a session (A-04): one per delegated child,
  with its work order, status, outcome and resumability, derived from the
  journal. Reading one starts nothing.
  """
  @spec delegation_receipts(String.t()) ::
          {:ok, [DelegationReceipts.receipt()]} | {:error, term()}
  def delegation_receipts(session_id) do
    with {:ok, records} <- Journal.default().load(session_id) do
      {:ok, DelegationReceipts.receipts(records)}
    end
  end

  @doc """
  The durable child registry of a parent session: parent, role, status and
  pooled state for every delegated child, folded from child registry records
  and existing delegation receipts. Reading one starts nothing.
  """
  @spec child_registry(String.t()) :: {:ok, [map()]} | {:error, term()}
  def child_registry(parent_id), do: ChildRegistry.list(parent_id)

  @doc "Alias of `child_registry/1`."
  @spec children(String.t()) :: {:ok, [map()]} | {:error, term()}
  def children(parent_id), do: child_registry(parent_id)

  @doc "One child's registry entry under its parent `parent_id`."
  @spec child_status(String.t(), String.t()) :: {:ok, map()} | {:error, :not_found}
  def child_status(parent_id, child_id), do: ChildRegistry.get(parent_id, child_id)

  @doc "One child's registry entry by child id alone (its parent is read from its status)."
  @spec child_status(String.t()) :: {:ok, map()} | {:error, :not_found}
  def child_status(child_id) do
    with {:ok, %{"parent" => parent}} when is_binary(parent) <- status(child_id),
         {:ok, entry} <- ChildRegistry.get(parent, child_id) do
      {:ok, entry}
    else
      _other -> {:error, :not_found}
    end
  end

  @doc "Send a message to `session_id`'s parent and sibling family."
  @spec family_send(String.t(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def family_send(session_id, content, opts \\ []), do: Family.send(session_id, content, opts)

  @doc "Messages visible to `session_id` from its parent and siblings."
  @spec family_inbox(String.t(), keyword()) :: {:ok, [map()]} | {:error, term()}
  def family_inbox(session_id, opts \\ []), do: Family.inbox(session_id, opts)

  @doc "Read one family message by id, or drain unread messages."
  @spec family_read(String.t(), String.t() | keyword()) ::
          {:ok, map() | [map()]} | {:error, term()}
  def family_read(session_id), do: Family.read(session_id)

  def family_read(session_id, message_id) when is_binary(message_id),
    do: Family.read(session_id, message_id)

  def family_read(session_id, opts) when is_list(opts), do: Family.read(session_id, opts)

  @doc "Claim a shared board item for `session_id`'s family, with a TTL."
  @spec board_claim(String.t(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def board_claim(session_id, item, opts \\ []), do: Board.claim(session_id, item, opts)

  @doc "Active claims on `session_id`'s family board."
  @spec board_list(String.t(), keyword()) :: {:ok, [map()]} | {:error, term()}
  def board_list(session_id, opts \\ []), do: Board.list(session_id, opts)

  @doc "Release `session_id`'s claim on a board item."
  @spec board_release(String.t(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def board_release(session_id, item, opts \\ []), do: Board.release(session_id, item, opts)

  @doc "Run the bounded quality gates configured for `session_id`."
  @spec run_gates(String.t(), keyword()) :: map()
  def run_gates(session_id, opts \\ []), do: GateRunner.run(session_id, opts)

  @doc "The last recorded quality-gate state of `session_id`."
  @spec gate_status(String.t()) :: {:ok, map()} | {:error, :not_found}
  def gate_status(session_id), do: GateRunner.status(session_id)

  @doc "Forget the recorded quality-gate state of `session_id`."
  @spec reset_gates(String.t()) :: :ok
  def reset_gates(session_id), do: GateRunner.reset(session_id)

  @doc """
  Add a schedule for `session_id`. Accepts the specs of `Scheduler.add/4`
  (`{:every, ms}`, `{:at, DateTime.t()}` and the 5-field cron forms
  `{:cron, expression, timezone}` / `{:cron, expression}`) and its options
  (`:tag`, `:timezone`, `:catch_up`).
  """
  @spec schedule(String.t(), term(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def schedule(session_id, spec, prompt, opts \\ []),
    do: Scheduler.add(session_id, spec, prompt, opts)

  @doc "Add a 5-field cron schedule for `session_id` in `timezone`."
  @spec schedule_cron(String.t(), String.t(), String.t(), String.t(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def schedule_cron(session_id, expression, timezone, prompt, opts \\ []),
    do: Scheduler.add(session_id, {:cron, expression, timezone}, prompt, opts)

  @doc "The schedules of one session, or of all with `nil`."
  @spec schedules(String.t() | nil) :: {:ok, [map()]} | {:error, term()}
  def schedules(session_id \\ nil), do: Scheduler.list(session_id)

  @doc "Pause a schedule."
  @spec pause_schedule(String.t()) :: {:ok, map()} | {:error, term()}
  def pause_schedule(id), do: Scheduler.pause(id)

  @doc "Resume a schedule."
  @spec resume_schedule(String.t()) :: {:ok, map()} | {:error, term()}
  def resume_schedule(id), do: Scheduler.resume(id)

  @doc "Remove a schedule."
  @spec remove_schedule(String.t()) :: :ok | {:error, term()}
  def remove_schedule(id), do: Scheduler.remove(id)

  @doc """
  Take a conversation checkpoint of a session's journal under `name`
  (A-12) and return its id. A journal-level mark: it copies nothing, and
  a running session picks the mark up from its journal on revive.
  """
  @spec checkpoint(String.t(), String.t() | nil) :: {:ok, String.t()} | {:error, term()}
  def checkpoint(session_id, name \\ nil), do: Checkpoints.create(session_id, name)

  @doc "A session's live conversation checkpoints (A-12)."
  @spec checkpoints(String.t()) :: {:ok, [map()]} | {:error, term()}
  def checkpoints(session_id), do: Checkpoints.list(session_id)

  @doc """
  Undo a session to a conversation checkpoint (A-12): appends the undo
  record to the journal — history is never rewritten — and returns the
  conversation state at the mark.
  """
  @spec undo_checkpoint(String.t(), String.t()) :: {:ok, [map()]} | {:error, term()}
  def undo_checkpoint(session_id, checkpoint_id),
    do: Checkpoints.undo(session_id, checkpoint_id)

  @doc "Receive `{:agent_turn, session_id, summary}` whenever any session's turn ends."
  @spec subscribe_turns() :: :ok
  def subscribe_turns, do: :ok = Phoenix.PubSub.subscribe(CosmoHost.PubSub, "agent:turns")

  @doc "Receive `{:agent_written, session_id}` when a stopped session's journal is written."
  @spec subscribe_writes() :: :ok
  def subscribe_writes, do: :ok = Phoenix.PubSub.subscribe(CosmoHost.PubSub, "agent:writes")

  @doc false
  def written(session_id) do
    message = {:agent_written, session_id}
    Phoenix.PubSub.broadcast(CosmoHost.PubSub, "agent:writes", message)
  end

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
    :exit, {{:shutdown, :gave_up}, _} -> {:error, :gave_up}
    :exit, _reason -> {:error, :unavailable}
  end

  # A running session answers; a stopped one is read and stays stopped.
  defp read(id, message, from_records, unreadable) do
    case whereis(id) do
      nil ->
        read_journal(id, from_records, unreadable)

      pid ->
        case call_pid(pid, message) do
          {:error, reason} = error ->
            if reason == :gave_up or not Process.alive?(pid),
              do: read_journal(id, from_records, unreadable),
              else: error

          ok ->
            ok
        end
    end
  end

  defp read_journal(id, from_records, unreadable) do
    case load(Journal.default(), id) do
      {:ok, []} -> {:error, :not_found}
      {:ok, records} -> from_records.(records)
      {:error, :invalid_session} -> {:error, :not_found}
      {:error, reason} -> unreadable.(reason)
    end
  end

  # What a journal raises says where it is damaged: kept for the operator.
  defp load(journal, id) do
    journal.load(id)
  rescue
    error -> {:error, {:corrupt_journal, Exception.message(error)}}
  catch
    kind, reason -> {:error, {:corrupt_journal, describe({kind, reason})}}
  end

  defp cause({:corrupt_journal, _message}), do: :corrupt_journal
  defp cause(reason), do: reason

  defp unreadable(id, reason) do
    error =
      case reason do
        {:corrupt_journal, message} -> Redact.scrub(message)
        reason -> describe(reason)
      end

    %{"id" => id, "state" => "unreadable", "error" => error, "held_reason" => error}
  end

  defp describe(reason),
    do: reason |> inspect(limit: 20, printable_limit: 500) |> Redact.scrub()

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
    case load(journal, id) do
      {:ok, [_ | _] = records} -> Session.summary(id, records)
      {:error, reason} when reason != :invalid_session -> unreadable(id, reason)
      _none -> nil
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
      # Not beside a write to the stopped session: the started one would number
      # its records over it.
      nil -> Warden.locked(session_id, fn -> start_stopped(session_id, opts) end)
      pid -> {:ok, pid}
    end
  end

  @doc false
  # `revive/2` for a caller that holds `Warden.locked/2`: taken again by the same
  # process, the lock would be given up early.
  def start_stopped(session_id, opts) do
    case whereis(session_id) do
      nil -> start_from_journal(session_id, opts)
      pid -> {:ok, pid}
    end
  end

  defp start_from_journal(session_id, opts) do
    journal = Keyword.get_lazy(opts, :journal, &Journal.default/0)

    loaded =
      case load(journal, session_id) do
        {:ok, []} ->
          # A-09: a session whose store was replaced is unknown to the
          # new store (an empty or missing journal), but its diverted
          # entries survive in the rescue file. Reconcile them in —
          # creating the session in this store — and read again. No
          # rescue file, no session.
          if SessionRescue.rescued?(session_id) do
            {:ok, _records} = SessionRescue.reconcile(session_id, journal, [])
            load(journal, session_id)
          else
            {:ok, []}
          end

        {:error, :not_found} ->
          if SessionRescue.rescued?(session_id) do
            {:ok, _records} = SessionRescue.reconcile(session_id, journal, [])
            load(journal, session_id)
          else
            {:error, :not_found}
          end

        other ->
          other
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

      {:error, reason} ->
        {:error, cause(reason)}
    end
  end

  # The provider the caller still knows, else the journalled one: the last
  # switched to, or the session's. A name this host does not know starts
  # nothing: the transcript goes to no other model.
  defp journalled_provider(opts, records) do
    if Keyword.has_key?(opts, :provider) do
      {:ok, opts}
    else
      session =
        records |> Enum.reverse() |> Enum.find(%{}, &(&1["kind"] in ["session", "provider"]))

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

  # The supervisor only spawns: the journal is loaded by the session, which says
  # how that went, so that a slow one holds up no other start.
  defp start(session_id, opts) do
    ref = make_ref()

    spec = %{
      id: Session,
      start: {Session, :start_link, [{session_id, Keyword.put(opts, :ready, {self(), ref})}]},
      restart: :temporary
    }

    case DynamicSupervisor.start_child(CosmoHost.Agent.SessionSupervisor, spec) do
      {:ok, pid} -> await_ready(pid, ref)
      # Another caller's start: this waits for its load.
      {:error, {:already_started, pid}} -> ready(pid)
      {:error, _} = error -> error
    end
  end

  defp await_ready(pid, ref) do
    monitor = Process.monitor(pid)

    receive do
      {^ref, :ok} ->
        Process.demonitor(monitor, [:flush])
        {:ok, pid}

      {^ref, {:error, _} = error} ->
        # Gone before the answer, so that a next start does not find it.
        receive do
          {:DOWN, ^monitor, :process, _, _} -> error
        end

      {:DOWN, ^monitor, :process, _, reason} ->
        {:error, reason}
    after
      @timeout ->
        Process.demonitor(monitor, [:flush])
        {:error, :unavailable}
    end
  end

  defp ready(pid) do
    :ok = GenServer.call(pid, :ready, @timeout)
    {:ok, pid}
  catch
    :exit, {{:shutdown, reason}, _} -> {:error, reason}
    :exit, {reason, _} when reason not in [:noproc, :timeout, :normal] -> {:error, reason}
    :exit, _ -> {:error, :unavailable}
  end
end
