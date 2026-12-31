defmodule CosmoHost.Agent.Journal do
  @moduledoc """
  The durable record of agent sessions. An entry is a JSON-shaped map with
  string keys and a `"seq"` that is unique in its session; appending an entry
  with a `"seq"` already stored replaces it, so a retried append is safe.
  """

  @type entry :: %{String.t() => term()}

  @typedoc ~s(A matching entry: `"session_id"`, `"turn"`, `"kind"`, `"text"`, `"at"` and `"seq"`.)
  @type hit :: %{String.t() => term()}

  @searched ["input", "assistant", "summary"]

  @callback append(session_id :: String.t(), [entry()]) :: :ok | {:error, term()}
  @callback load(session_id :: String.t()) :: {:ok, [entry()]} | {:error, term()}
  @callback sessions() :: {:ok, [String.t()]} | {:error, term()}
  @doc """
  At most `limit` inputs, assistant texts and summaries of any session that
  contain `query`, ignoring case, newest first. The query is plain text.
  """
  @callback search(query :: String.t(), limit :: pos_integer()) ::
              {:ok, [hit()]} | {:error, term()}

  @doc "The configured journal, else the disk journal copied to the ledger."
  @spec default() :: module()
  def default, do: Application.get_env(:cosmo_host, :agent_journal) || __MODULE__.Tee

  @doc "The entry kinds `search` looks in."
  @spec searched_kinds() :: [String.t()]
  def searched_kinds, do: @searched

  @doc "The implicit branch of a flat journal."
  @spec default_branch() :: String.t()
  def default_branch, do: "main"

  @type branch :: %{String.t() => term()}

  @branch_id ~r/\A[A-Za-z0-9_-][A-Za-z0-9._-]{0,100}\z/

  @doc "Whether `branch` is a valid branch identifier."
  @spec branch_id?(term()) :: boolean()
  def branch_id?(branch), do: is_binary(branch) and Regex.match?(@branch_id, branch)

  @doc "The branch a journal record belongs to (`\"main\"` when untagged)."
  @spec branch_of(entry()) :: String.t()
  def branch_of(%{"branch" => branch}) when is_binary(branch) and branch != "", do: branch
  def branch_of(_entry), do: default_branch()

  @doc "The branch definitions recorded in a journal, the implicit main first."
  @spec branch_defs([entry()]) :: [branch()]
  def branch_defs(records) do
    defined =
      records
      |> Enum.filter(&(&1["kind"] == "branch"))
      |> Enum.map(fn entry ->
        %{
          "branch" => entry["branch"],
          "parent" => entry["parent"] || default_branch(),
          "from_seq" => entry["from_seq"],
          "seq" => entry["seq"],
          "at" => entry["at"]
        }
      end)
      |> Enum.uniq_by(& &1["branch"])

    main = %{"branch" => default_branch(), "parent" => nil, "from_seq" => nil}
    [main | Enum.reject(defined, &(&1["branch"] == default_branch()))]
  end

  @doc """
  The records visible on `branch`, oldest first.

  A flat journal (no branch fields) is entirely on the default branch. A fork
  sees its parent's records up to its `from_seq` and its own records after
  that. `rewind` markers hide the records between the marker and its `to_seq`
  without deleting them; records recorded after the marker remain visible.
  """
  @spec records_on([entry()], String.t() | nil) :: [entry()]
  def records_on(records, branch \\ nil) do
    records = Enum.sort_by(records, &(&1["seq"] || 0))
    visible(records, branch || default_branch(), MapSet.new())
  end

  # The records visible on one branch, following parent links and rewinds.
  defp visible(records, branch, seen) do
    if MapSet.member?(seen, branch) do
      []
    else
      seen = MapSet.put(seen, branch)
      defs = branch_defs(records)
      own = Enum.filter(records, &(branch_of(&1) == branch))

      base =
        case Enum.find(defs, &(&1["branch"] == branch)) do
          nil ->
            if branch == default_branch(), do: own, else: []

          %{"parent" => nil} ->
            own

          %{"parent" => parent, "from_seq" => from_seq} ->
            parent_records =
              records
              |> visible(parent, seen)
              |> Enum.filter(fn entry ->
                seq = entry["seq"]
                not is_integer(from_seq) or not is_integer(seq) or seq <= from_seq
              end)

            parent_records ++ own
        end

      base
      |> Enum.filter(&(&1["kind"] == "rewind" and branch_of(&1) == branch))
      |> Enum.filter(&is_integer(&1["to_seq"]))
      |> Enum.sort_by(& &1["seq"])
      |> Enum.reduce(base, fn marker, acc ->
        to = marker["to_seq"]
        at = marker["seq"]

        Enum.filter(acc, fn entry ->
          seq = entry["seq"]
          not is_integer(seq) or seq <= to or seq > at
        end)
      end)
    end
  end

  @doc """
  A window of a record list: the last `:tail` records, then `:offset` skipped
  and at most `:limit` taken. Invalid window values are ignored.
  """
  @spec window([entry()], keyword()) :: [entry()]
  def window(records, opts \\ []) do
    offset = if is_integer(opts[:offset]) and opts[:offset] >= 0, do: opts[:offset], else: 0
    limit = if is_integer(opts[:limit]) and opts[:limit] >= 0, do: opts[:limit], else: nil
    tail = if is_integer(opts[:tail]) and opts[:tail] >= 0, do: opts[:tail], else: nil

    records =
      if tail,
        do: Enum.take(records, -tail),
        else: records

    records = Enum.drop(records, offset)
    if limit, do: Enum.take(records, limit), else: records
  end

  @doc "The records of `session_id` visible on `branch`."
  @spec load_branch(module(), String.t(), String.t()) :: {:ok, [entry()]} | {:error, term()}
  def load_branch(journal, session_id, branch \\ nil) do
    with {:ok, records} <- journal.load(session_id),
         do: {:ok, records_on(records, branch)}
  end

  @doc "The branches of a session's journal, oldest branch first."
  @spec branches(module(), String.t()) :: {:ok, [branch()]} | {:error, term()}
  def branches(journal, session_id) do
    with {:ok, records} <- journal.load(session_id) do
      defs =
        for branch <- branch_defs(records) do
          seen = records_on(records, branch["branch"])

          branch
          |> Map.put("records", length(seen))
          |> Map.put("head_seq", last_seq(seen))
        end

      {:ok, defs}
    end
  end

  @doc """
  Create (or fork) `branch` from `parent` at `from_seq` (default: the parent's
  current head). Only a marker record is appended; history is never rewritten.
  """
  @spec create_branch(module(), String.t(), String.t(), keyword()) ::
          {:ok, branch()} | {:error, term()}
  def create_branch(journal, session_id, branch, opts \\ []) do
    parent = Keyword.get(opts, :parent) || default_branch()
    from = Keyword.get(opts, :from_seq)

    cond do
      not branch_id?(branch) ->
        {:error, :invalid_branch}

      not branch_id?(parent) ->
        {:error, :invalid_parent}

      true ->
        locked(session_id, fn ->
          with {:ok, records} <- journal.load(session_id),
               :ok <- create_check(records, branch, parent),
               parent_records = records_on(records, parent),
               {:ok, from} <- fork_point(parent_records, from),
               :ok <-
                 append_marker(journal, session_id, records, %{
                   "kind" => "branch",
                   "branch" => branch,
                   "parent" => parent,
                   "from_seq" => from
                 }) do
            {:ok,
             %{
               "branch" => branch,
               "parent" => parent,
               "from_seq" => from,
               "records" => length(parent_records)
             }}
          end
        end)
    end
  end

  @doc "Alias of `create_branch/4`."
  @spec fork_branch(module(), String.t(), String.t(), keyword()) ::
          {:ok, branch()} | {:error, term()}
  def fork_branch(journal, session_id, branch, opts \\ []),
    do: create_branch(journal, session_id, branch, opts)

  @doc """
  Record a rewind marker on `branch` (default: the default branch) to
  `to_seq`: records after `to_seq` are hidden from that branch's transcript
  and model messages, while the journal keeps every record.
  """
  @spec rewind(module(), String.t(), non_neg_integer(), keyword()) ::
          {:ok, entry()} | {:error, term()}
  def rewind(journal, session_id, to_seq, opts \\ []) do
    branch = Keyword.get(opts, :branch) || default_branch()

    cond do
      not is_integer(to_seq) or to_seq < 0 ->
        {:error, :invalid_seq}

      not branch_id?(branch) ->
        {:error, :invalid_branch}

      true ->
        locked(session_id, fn ->
          with {:ok, records} <- journal.load(session_id),
               true <- branch_known?(records, branch) || {:error, :unknown_branch},
               visible = records_on(records, branch),
               :ok <- rewind_target(to_seq, visible),
               entry = %{"kind" => "rewind", "branch" => branch, "to_seq" => to_seq},
               :ok <- append_marker(journal, session_id, records, entry),
               {:ok, records} <- journal.load(session_id),
               stored =
                 records
                 |> Enum.filter(
                   &(&1["kind"] == "rewind" and &1["branch"] == branch and
                       &1["to_seq"] == to_seq)
                 )
                 |> List.last(),
               true <- stored != nil || {:error, :rewind_not_recorded},
               do: {:ok, stored}
        end)
    end
  end

  defp create_check(records, branch, parent) do
    cond do
      branch_known?(records, branch) -> {:error, :branch_exists}
      not branch_known?(records, parent) -> {:error, :unknown_branch}
      true -> :ok
    end
  end

  defp rewind_target(0, _visible), do: :ok

  defp rewind_target(to_seq, visible) do
    if Enum.any?(visible, &(&1["seq"] == to_seq)),
      do: :ok,
      else: {:error, :unknown_seq}
  end

  defp fork_point(_parent_records, from) when is_integer(from) and from >= 0, do: {:ok, from}
  defp fork_point(parent_records, nil), do: {:ok, last_seq(parent_records)}
  defp fork_point(_parent_records, _other), do: {:error, :invalid_seq}

  defp branch_known?(records, branch) do
    branch == default_branch() or
      Enum.any?(branch_defs(records), &(&1["branch"] == branch))
  end

  defp append_marker(journal, session_id, records, entry) do
    seq = Enum.reduce(records, 0, &max(&1["seq"] || 0, &2)) + 1
    at = DateTime.utc_now() |> DateTime.to_iso8601()

    turn =
      records |> Enum.map(& &1["turn"]) |> Enum.filter(&is_integer/1) |> Enum.max(fn -> 0 end)

    entry =
      entry
      |> Map.put("seq", seq)
      |> Map.put("at", at)
      |> Map.put("turn", turn)

    with :ok <- journal.append(session_id, [entry]), do: :ok
  end

  defp last_seq([]), do: 0
  defp last_seq(records), do: records |> Enum.map(&(&1["seq"] || 0)) |> Enum.max(fn -> 0 end)

  defp locked(session_id, fun),
    do: :global.trans({{__MODULE__, :branch, session_id}, self()}, fun, [node()])

  @doc false
  # The entry as a hit when its text contains `needle`, which is lower case.
  @spec hit(String.t(), entry(), String.t()) :: hit() | nil
  def hit(session_id, %{"kind" => kind} = entry, needle) when kind in @searched do
    text = entry["content"] || entry["text"]

    if is_binary(text) and String.contains?(String.downcase(text), needle) do
      %{
        "session_id" => session_id,
        "turn" => entry["turn"],
        "kind" => kind,
        "text" => text,
        "at" => entry["at"],
        "seq" => entry["seq"]
      }
    end
  end

  def hit(_session_id, _entry, _needle), do: nil
end
