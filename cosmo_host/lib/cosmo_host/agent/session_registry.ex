defmodule CosmoHost.Agent.SessionRegistry do
  @moduledoc """
  The host session registry (50 Logic Upgrades, Wave 11 A-series:
  A-01 + A-08) — the operator surface over Cosmo's own agent
  sessions, after Hermes's `agent/runtime_session_store.py`, Prime's
  `session_catalog.rs` and Evot's `cli/src/session/resume.ts`.

  **A-01 — registry + resume-by-ID.** Every session the engine
  knows — live under `CosmoHost.Agent.SessionSupervisor` or stopped
  with a journal in the configured `CosmoHost.Agent.Journal` (the
  journal the Tee copies to the Databend ledger, which stays the
  store of record) — is listed by its unique ID and read by ID
  without starting anything (`CosmoHost.Agent.list/0` and
  `CosmoHost.Agent.status/1` already read that way; this module is
  the registry record built over them). Resuming by ID is the one
  write: a stopped session is started again from its journal
  through `CosmoHost.Agent.revive/2` — the same path the Reviver
  and Warden use, whose journal already carries `resumed` records —
  and a live but halted session is let go through
  `CosmoHost.Agent.resume/1`. The served `agent_session_resume`
  tool is approval-required; this module performs the work once
  KeptTools has taken the approval.

  **A-08 — session tree / fork navigation.** A fork is a journal
  branch point with a named parent session: the child is opened
  with the parent's ID and one more depth (the `parent` / `depth`
  the session record already carries), and the fork point — the
  parent's last journal seq at fork time — is judged with
  `CosmoHost.Continuum.Branches.branch_well_formed/4`, the
  continuum branch predicate, reused here rather than restated:
  a fork is well-formed exactly when the child is not its own
  parent and the fork position exists in the parent's record.
  The relation is stored on the child as a session link
  (`system: "session-fork"`, `key: <parent id>`, `branch: <fork
  seq>`) through the session process itself, so no writer ever
  appends to a live session's journal behind its back. Listings
  carry the tree: every record names its parent, its fork point
  and its children, and the listing also returns the nested roots.

  Records are structured maps with string keys in the kept-tool
  shape; `CosmoHost.KeptTools.run/2` wraps them in the structured
  envelope with its XML-tagged twin, as for every served tool.
  Every function takes the tool's args map and returns
  `{:ok, result}` or `{:error, reason}`; nothing here raises on a
  bad ID, and reading never starts a session.
  """

  alias CosmoHost.Agent
  alias CosmoHost.Agent.Journal
  alias CosmoHost.Continuum.Branches

  @fork_link_system "session-fork"
  # Fork bounds (review F-5 on PR #473): a fork chain stops at
  # this depth and a parent collects at most this many fork
  # children, so approved forks cannot spawn sessions without
  # limit.
  @max_fork_depth 10
  @max_forks_per_parent 25

  # ------------------------------------------------------------------
  # A-01 — list and read

  @doc """
  Every live and journalled session as a registry record, plus the
  session tree's nested roots (A-08). A read: nothing is started.
  """
  @spec list_sessions(map()) :: {:ok, map()}
  def list_sessions(_args \\ %{}) do
    records = registry_records(Agent.list())

    {:ok,
     %{
       "tool" => "agent_sessions_list",
       "count" => length(records),
       "sessions" => records,
       "tree" => tree(records)
     }}
  end

  @doc """
  One session's registry record by ID, with its journal facts
  (record count, last seq, how many `resumed` records the journal
  carries) and its place in the tree. Unknown IDs are
  `{:error, :not_found}`; a read starts nothing.
  """
  @spec get_session(map()) :: {:ok, map()} | {:error, term()}
  def get_session(args) do
    with {:ok, id} <- take_id(args),
         {:ok, status} <- Agent.status(id) do
      records = registry_records([status | sibling_statuses(status)])

      record =
        records
        |> Enum.find(&(&1["id"] == id))
        |> Map.put("journal", journal_facts(id))

      {:ok, %{"tool" => "agent_session_get", "session" => record}}
    end
  end

  # ------------------------------------------------------------------
  # A-01 — resume by ID (the write; approval is KeptTools' gate)

  @doc """
  Resume one session by ID. A stopped session is revived from its
  journal; a live halted one is released; a live running one is
  reported as already live, unchanged. Returns the session's
  registry record after the resume, with what was done.
  """
  @spec resume_session(map()) :: {:ok, map()} | {:error, term()}
  def resume_session(args) do
    with {:ok, id} <- take_id(args),
         {:ok, status} <- Agent.status(id) do
      was_live = Agent.whereis(id) != nil

      with {:ok, action} <- resume_action(id, status, was_live),
           {:ok, after_status} <- Agent.status(id) do
        record =
          [after_status | sibling_statuses(after_status)]
          |> registry_records()
          |> Enum.find(&(&1["id"] == id))

        {:ok,
         %{
           "tool" => "agent_session_resume",
           "session_id" => id,
           "resumed" => true,
           "action" => action,
           "was_live" => was_live,
           "session" => record
         }}
      end
    end
  end

  defp resume_action(id, status, was_live) do
    cond do
      was_live and status["halted"] == true ->
        with :ok <- Agent.resume(id), do: {:ok, "released"}

      was_live ->
        {:ok, "already_live"}

      true ->
        with {:ok, _pid} <- Agent.revive(id), do: {:ok, "revived"}
    end
  end

  # ------------------------------------------------------------------
  # A-08 — fork

  @doc """
  Fork the named parent session at a journal branch point: a new
  child session whose parent is the named session, at one more
  depth, with the fork point recorded as the child's
  `session-fork` link. `fork_seq` defaults to the parent's last
  journal seq; a supplied one is judged by
  `Branches.branch_well_formed/4` before anything is opened, and
  an ill-formed point opens nothing.
  """
  @spec fork_session(map()) :: {:ok, map()} | {:error, term()}
  def fork_session(args) do
    parent_id = args["parent_session_id"] || args["session_id"]

    case check_id(parent_id) do
      {:ok, parent_id} ->
        # One fork per parent at a time (F-9, F-14): the bounds
        # check and the opening must not interleave with another
        # fork of the same parent, or both would pass the bound.
        :global.trans(
          {{__MODULE__, parent_id}, self()},
          fn -> do_fork(args, parent_id) end,
          [node()]
        )

      {:error, _} = error ->
        error
    end
  end

  defp do_fork(args, parent_id) do
    with {:ok, parent_id} <- check_id(parent_id),
         {:ok, parent} <- Agent.status(parent_id),
         :ok <- check_fork_bounds(parent),
         {:ok, records} <- load_journal(parent_id),
         {:ok, fork_seq} <- take_fork_seq(args, records),
         :ok <- check_well_formed(parent_id, fork_seq, records),
         {:ok, child_id} <-
           Agent.open_session(
             parent: parent_id,
             depth: (parent["depth"] || 0) + 1,
             kind: "child",
             title: args["title"] || fork_title(parent)
           ) do
      finish_fork(child_id, parent_id, fork_seq, records)
    end
  end

  # The child exists from here: the branch predicate is judged
  # again with the child's real ID (F-6), the fork link recorded,
  # and the child's record read back. Any failure halts the child
  # before the error is returned, so a reported-failed fork never
  # leaves a live session behind (F-1); the halted child stays in
  # the journal, named in the error.
  defp finish_fork(child_id, parent_id, fork_seq, parent_records) do
    parent_last_seq = parent_records |> Enum.map(& &1["seq"]) |> Enum.max(fn -> 0 end)

    outcome =
      cond do
        not Branches.branch_well_formed(child_id, parent_id, fork_seq, parent_last_seq) ->
          {:error, "fork relation is not well-formed for child #{child_id}"}

        true ->
          with :ok <- record_fork(child_id, parent_id, fork_seq),
               {:ok, child} <- Agent.status(child_id) do
            {:ok,
             %{
               "tool" => "agent_session_fork",
               "session_id" => child_id,
               "fork" => %{
                 "parent" => parent_id,
                 "fork_seq" => fork_seq,
                 "well_formed" => true
               },
               "session" => registry_records_for_one(child)
             }}
          end
      end

    case outcome do
      {:ok, _} = ok ->
        ok

      {:error, reason} ->
        _ = Agent.halt(child_id)
        {:error, "agent_session_fork: #{describe(reason)} (child #{child_id} was halted)"}
    end
  end

  # Depth and fan-out bounds, judged on the parent's record and
  # the live registry before anything is opened (F-5).
  defp check_fork_bounds(parent) do
    depth = parent["depth"] || 0
    siblings = Agent.list() |> Enum.count(&(parent_of(&1) == parent["id"]))

    cond do
      depth >= @max_fork_depth ->
        {:error,
         "agent_session_fork: parent #{parent["id"]} is at depth #{depth}, " <>
           "the fork depth limit (#{@max_fork_depth})"}

      siblings >= @max_forks_per_parent ->
        {:error,
         "agent_session_fork: parent #{parent["id"]} already has " <>
           "#{siblings} fork children, the per-parent limit (#{@max_forks_per_parent})"}

      true ->
        :ok
    end
  end

  # ------------------------------------------------------------------
  # Registry records and the tree

  # The children index and fork facts of a set of statuses, so one
  # record can be built for any of them against the same set.
  defp registry_records(statuses) do
    children = children_index(statuses)
    Enum.map(statuses, &record(&1, children))
  end

  defp registry_records_for_one(status), do: [status] |> registry_records() |> hd()

  defp record(status, children) do
    id = status["id"]
    fork = fork_of(status)

    status
    |> Map.put("live", Agent.whereis(id) != nil)
    |> Map.put("fork", fork)
    |> Map.put("children", children |> Map.get(id, []) |> Enum.sort())
  end

  # A session's parent for tree purposes: its fork parent when it
  # was forked, else the parent its session record names (a child
  # the engine opened itself).
  defp parent_of(status) do
    case fork_of(status) do
      %{"parent" => parent} -> parent
      nil -> status["parent"]
    end
  end

  # A fork link is trusted only when the session record backs
  # it: the record's own parent field must be the link's key —
  # fork children always carry it, because fork/1 opens them with
  # it — and a session is never its own fork parent (F-3, F-6,
  # F-10, F-15). A link the record does not back (hand-added to a
  # parentless session, or naming another parent) names no fork;
  # the record's parent field still places the session in the
  # tree by itself.
  defp fork_of(status) do
    link =
      Enum.find(status["links"] || [], fn link ->
        link["system"] == @fork_link_system and is_binary(link["key"]) and
          link["key"] != status["id"] and status["parent"] == link["key"]
      end)

    case link do
      %{"key" => parent, "branch" => branch} ->
        case parse_seq(branch) do
          seq when is_integer(seq) -> %{"parent" => parent, "fork_seq" => seq}
          nil -> nil
        end

      _ ->
        nil
    end
  end

  defp parse_seq(branch) do
    case Integer.parse(to_string(branch || "")) do
      {seq, ""} -> seq
      _ -> nil
    end
  end

  defp children_index(statuses) do
    Enum.reduce(statuses, %{}, fn status, index ->
      parent = parent_of(status)

      if is_binary(parent) and parent != status["id"] do
        Map.update(index, parent, [status["id"]], &[status["id"] | &1])
      else
        index
      end
    end)
  end

  # The nested roots of the tree: records whose parent is absent
  # from the set (or names none), each carrying its descendants as
  # nested "children" records. A parent cycle — impossible through
  # fork/2, possible in a hand-written journal — is cut where it
  # closes, so the tree always terminates.
  defp tree(records) do
    by_id = Map.new(records, &{&1["id"], &1})
    children = children_index(records)

    roots =
      Enum.filter(records, fn record ->
        parent = parent_of(record)
        parent == nil or not Map.has_key?(by_id, parent)
      end)

    nested = Enum.map(roots, &nest(&1, children, by_id, MapSet.new([&1["id"]])))
    reached = MapSet.new(collect_ids(nested))

    # Records trapped in a parent cycle reach no root above; each
    # unreached one becomes a root of its own, with the cycle cut
    # where it closes, so no session vanishes from the tree (F-3).
    # The reached set grows as trapped records are nested, so two
    # members of one cycle do not both root it (F-12).
    {trapped, _reached} =
      Enum.map_reduce(records, reached, fn record, reached ->
        if MapSet.member?(reached, record["id"]) do
          {nil, reached}
        else
          nested = nest(record, children, by_id, MapSet.new([record["id"]]))
          {nested, MapSet.union(reached, MapSet.new(collect_ids([nested])))}
        end
      end)

    trapped = Enum.reject(trapped, &is_nil/1)

    # A descendant of a cycle member can be rooted before the
    # member itself (list order), and then appears again nested
    # under the member's root: keep only the nested occurrence
    # (F-17).
    counts =
      Enum.reduce(trapped, %{}, fn root, acc ->
        collect_ids([root]) |> Enum.reduce(acc, &Map.update(&2, &1, 1, fn n -> n + 1 end))
      end)

    trapped =
      Enum.reject(trapped, fn root ->
        Map.get(counts, root["id"], 0) > 1 and
          Enum.any?(trapped, fn other ->
            other["id"] != root["id"] and root["id"] in collect_ids([other])
          end)
      end)

    Enum.sort_by(nested ++ trapped, & &1["id"])
  end

  defp collect_ids(nodes) do
    Enum.flat_map(nodes, fn node -> [node["id"] | collect_ids(node["children"])] end)
  end

  defp nest(record, children, by_id, seen) do
    kids =
      children
      |> Map.get(record["id"], [])
      |> Enum.reject(&MapSet.member?(seen, &1))
      |> Enum.map(fn id -> nest(by_id[id], children, by_id, MapSet.put(seen, id)) end)
      |> Enum.sort_by(& &1["id"])

    Map.put(record, "children", kids)
  end

  # The statuses of a session's parent and children, so a single
  # read can place it in the tree without listing every session.
  defp sibling_statuses(status) do
    ids =
      [parent_of(status)] ++
        (Agent.list()
         |> Enum.filter(&(parent_of(&1) == status["id"]))
         |> Enum.map(& &1["id"]))

    ids
    |> Enum.reject(&(&1 == nil or &1 == status["id"]))
    |> Enum.uniq()
    |> Enum.flat_map(fn id ->
      case Agent.status(id) do
        {:ok, sibling} -> [sibling]
        _ -> []
      end
    end)
  end

  defp journal_facts(id) do
    case load_journal(id) do
      {:ok, records} ->
        %{
          "records" => length(records),
          "last_seq" => records |> Enum.map(& &1["seq"]) |> Enum.max(fn -> 0 end),
          "resumed" => Enum.count(records, &(&1["kind"] == "resumed")),
          "live" => Agent.whereis(id) != nil
        }

      {:error, reason} ->
        %{"records" => 0, "last_seq" => 0, "resumed" => 0, "error" => describe(reason)}
    end
  end

  # ------------------------------------------------------------------
  # Inputs

  defp take_id(args) do
    check_id(args["session_id"] || args["id"])
  end

  defp check_id(id) when is_binary(id) and id != "", do: {:ok, id}
  defp check_id(_id), do: {:error, "agent_session: a session_id is required"}

  defp take_fork_seq(args, records) do
    last_seq = records |> Enum.map(& &1["seq"]) |> Enum.max(fn -> 0 end)

    case args["fork_seq"] do
      nil -> {:ok, last_seq}
      seq when is_integer(seq) -> {:ok, seq}
      _ -> {:error, "agent_session_fork: fork_seq must be an integer"}
    end
  end

  # The continuum branch predicate, reused: a fork point is
  # well-formed when it exists in the parent's record. The child
  # does not exist yet, so the probe child is the parent's own id
  # suffixed — never the parent itself, which is the one relation
  # the predicate refuses on identity alone.
  defp check_well_formed(parent_id, fork_seq, records) do
    parent_last_seq = records |> Enum.map(& &1["seq"]) |> Enum.max(fn -> 0 end)

    if Branches.branch_well_formed(parent_id <> "-fork", parent_id, fork_seq, parent_last_seq) do
      :ok
    else
      {:error,
       "agent_session_fork: fork_seq #{inspect(fork_seq)} is not a branch point of " <>
         "#{parent_id} (its journal holds seq 1..#{parent_last_seq})"}
    end
  end

  defp record_fork(child_id, parent_id, fork_seq) do
    link = %{
      "system" => @fork_link_system,
      "key" => parent_id,
      "branch" => Integer.to_string(fork_seq)
    }

    case Agent.add_link(child_id, link) do
      :ok -> :ok
      {:error, reason} -> {:error, "agent_session_fork: fork link refused: #{describe(reason)}"}
    end
  end

  defp fork_title(parent) do
    case parent["title"] do
      title when is_binary(title) and title != "" -> title <> " (fork)"
      _ -> "fork of " <> parent["id"]
    end
  end

  defp load_journal(id) do
    Journal.default().load(id)
  rescue
    error -> {:error, {:corrupt_journal, Exception.message(error)}}
  catch
    kind, reason -> {:error, {:corrupt_journal, {kind, reason}}}
  end

  defp describe(reason), do: inspect(reason, limit: 20, printable_limit: 500)
end
