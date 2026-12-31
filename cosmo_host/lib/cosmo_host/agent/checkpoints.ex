defmodule CosmoHost.Agent.Checkpoints do
  @moduledoc """
  Conversation checkpoints with governed undo (A-12).

  A checkpoint is a mark in a session's journal: a `checkpoint` record
  carrying an id, an optional name and the `seq` the journal had reached
  when the mark was taken. Taking one copies nothing — the state at a
  checkpoint is derived from the journal whenever it is asked for.

  Undo never rewrites history. It appends a `checkpoint_undo` record
  naming the checkpoint it restores; the effective history of a session
  (`effective/1`) folds such a record in by returning to the mark and
  carrying the undo record itself, so the undo is part of the record it
  produces. The ledger is appended to, not rewritten.

  Checkpoint ids follow the approval re-ask discipline: a name determines
  its id (`id_for/1`), so re-taking a named checkpoint is asked for under
  the same id and the latest mark wins. Unnamed checkpoints get a fresh
  id each time.

  Pruning mirrors the source's candidates/pruning split: named
  checkpoints are pinned and never candidates; unnamed checkpoints past
  the most recent `keep` are candidates. Pruning is itself a journal
  record (`checkpoint_pruned`) listing the ids it retired — the marks
  stay in the journal, they stop being listed or undoable.

  This is conversation-level semantics over the session journal. It is
  not the bounded-compute `checkpoint` tool, which snapshots compute
  state and shares nothing with this module but the word.
  """

  alias CosmoHost.Agent.Journal

  @history_kinds ["input", "assistant", "tool_result", "note"]

  # ------------------------------------------------------------------
  # Entries and ids

  @doc "The deterministic id of the checkpoint taken under `name`."
  @spec id_for(String.t()) :: String.t()
  def id_for(name) when is_binary(name) and name != "" do
    slug =
      name
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/, "-")
      |> String.trim("-")

    "chk-" <> slug
  end

  @doc "The checkpoint record marking `mark_seq` in the journal."
  @spec checkpoint_entry(String.t(), String.t() | nil, non_neg_integer()) :: map()
  def checkpoint_entry(id, name, mark_seq) do
    %{
      "kind" => "checkpoint",
      "id" => id,
      "name" => name,
      "mark_seq" => mark_seq
    }
  end

  @doc "The record that undoing to `checkpoint` happened."
  @spec undo_entry(String.t(), non_neg_integer()) :: map()
  def undo_entry(checkpoint_id, mark_seq) do
    %{
      "kind" => "checkpoint_undo",
      "id" => "undo-" <> checkpoint_id,
      "checkpoint_id" => checkpoint_id,
      "restores_seq" => mark_seq
    }
  end

  @doc "The record that the given checkpoint ids were pruned."
  @spec pruned_entry([String.t()]) :: map()
  def pruned_entry(ids), do: %{"kind" => "checkpoint_pruned", "ids" => ids}

  # ------------------------------------------------------------------
  # Derivation from journal records

  @doc """
  The live checkpoints of a session, oldest first: the latest mark per
  id, minus any checkpoint a pruning record retired.
  """
  @spec checkpoints([map()]) :: [map()]
  def checkpoints(records) do
    pruned = pruned_ids(records)

    records
    |> Enum.sort_by(& &1["seq"])
    |> Enum.reduce([], fn
      %{"kind" => "checkpoint", "id" => id} = entry, acc ->
        case Enum.find_index(acc, &(&1["id"] == id)) do
          nil -> acc ++ [entry]
          index -> List.replace_at(acc, index, entry)
        end

      _entry, acc ->
        acc
    end)
    |> Enum.reject(&(&1["id"] in pruned))
  end

  @doc "The checkpoint with `id`, when it is live."
  @spec fetch([map()], String.t()) :: {:ok, map()} | {:error, :not_found}
  def fetch(records, id) do
    case Enum.find(checkpoints(records), &(&1["id"] == id)) do
      nil -> {:error, :not_found}
      checkpoint -> {:ok, checkpoint}
    end
  end

  @doc """
  The session's effective history: the journal in order, with each
  `checkpoint_undo` folded in — everything past the restored mark is
  left behind and the undo record itself takes the next place. Records
  after an undo are kept as they come.
  """
  @spec effective([map()]) :: [map()]
  def effective(records) do
    records
    |> Enum.sort_by(& &1["seq"])
    |> Enum.reduce([], fn
      %{"kind" => "checkpoint_undo", "restores_seq" => mark} = entry, acc ->
        Enum.filter(acc, &(&1["seq"] <= mark)) ++ [entry]

      entry, acc ->
        acc ++ [entry]
    end)
  end

  @doc """
  The conversation state at a checkpoint: the effective history's
  transcript entries (`input`, `assistant`, `tool_result`, `note`) up to
  the checkpoint's mark.
  """
  @spec state_at([map()], map()) :: [map()]
  def state_at(records, %{"mark_seq" => mark}) do
    records
    |> effective()
    |> Enum.filter(&(&1["seq"] <= mark and &1["kind"] in @history_kinds))
  end

  @doc "The transcript kinds a checkpoint's state is made of."
  @spec history_kinds() :: [String.t()]
  def history_kinds, do: @history_kinds

  # ------------------------------------------------------------------
  # Pruning: candidates first, then the pruning record

  @doc """
  The checkpoints eligible for pruning: unnamed ones beyond the `keep`
  most recent unnamed checkpoints. Named checkpoints are pinned and are
  never candidates.
  """
  @spec candidates([map()], non_neg_integer()) :: [map()]
  def candidates(records, keep \\ 3) do
    unnamed =
      records
      |> checkpoints()
      |> Enum.filter(&(is_nil(&1["name"]) or &1["name"] == ""))
      |> Enum.sort_by(& &1["seq"], :desc)

    unnamed |> Enum.drop(keep) |> Enum.reverse()
  end

  defp pruned_ids(records) do
    Enum.reduce(records, MapSet.new(), fn
      %{"kind" => "checkpoint_pruned", "ids" => ids}, acc ->
        MapSet.union(acc, MapSet.new(ids))

      _entry, acc ->
        acc
    end)
  end

  # ------------------------------------------------------------------
  # Journal writes

  @doc """
  Take a checkpoint of the session's journal under `name` (nil for an
  unnamed checkpoint) and return its id. The mark is the journal's last
  `seq` at the time of the call.
  """
  @spec create(String.t(), String.t() | nil, module()) ::
          {:ok, String.t()} | {:error, term()}
  def create(session_id, name \\ nil, journal \\ Journal.default()) do
    with {:ok, records} <- journal.load(session_id) do
      mark = Enum.reduce(records, 0, &max(&1["seq"] || 0, &2))

      id =
        if is_binary(name) and name != "" and id_for(name) != "chk-",
          do: id_for(name),
          else: "chk-" <> (:crypto.strong_rand_bytes(6) |> Base.encode16(case: :lower))

      case append(journal, session_id, [checkpoint_entry(id, name, mark)], records) do
        :ok -> {:ok, id}
        {:error, _} = error -> error
      end
    end
  end

  @doc "The session's live checkpoints, read from its journal."
  @spec list(String.t(), module()) :: {:ok, [map()]} | {:error, term()}
  def list(session_id, journal \\ Journal.default()) do
    with {:ok, records} <- journal.load(session_id), do: {:ok, checkpoints(records)}
  end

  @doc "The conversation state at the named checkpoint."
  @spec state_at(String.t(), String.t(), module()) ::
          {:ok, [map()]} | {:error, term()}
  def state_at(session_id, checkpoint_id, journal \\ Journal.default()) do
    with {:ok, records} <- journal.load(session_id),
         {:ok, checkpoint} <- fetch(records, checkpoint_id) do
      {:ok, state_at(records, checkpoint)}
    end
  end

  @doc """
  Undo the session to a checkpoint: appends the undo record and returns
  the state at the mark. The journal's existing records are untouched.
  """
  @spec undo(String.t(), String.t(), module()) ::
          {:ok, [map()]} | {:error, term()}
  def undo(session_id, checkpoint_id, journal \\ Journal.default()) do
    with {:ok, records} <- journal.load(session_id),
         {:ok, checkpoint} <- fetch(records, checkpoint_id),
         :ok <-
           append(
             journal,
             session_id,
             [undo_entry(checkpoint_id, checkpoint["mark_seq"])],
             records
           ),
         {:ok, after_undo} <- journal.load(session_id) do
      {:ok, state_at(after_undo, checkpoint)}
    end
  end

  @doc """
  Prune the candidate checkpoints (see `candidates/2`), recording the
  pruning in the journal. Returns the pruned ids; nothing is appended
  when there are no candidates.
  """
  @spec prune(String.t(), non_neg_integer(), module()) ::
          {:ok, [String.t()]} | {:error, term()}
  def prune(session_id, keep \\ 3, journal \\ Journal.default()) do
    with {:ok, records} <- journal.load(session_id) do
      case candidates(records, keep) do
        [] ->
          {:ok, []}

        found ->
          ids = Enum.map(found, & &1["id"])

          case append(journal, session_id, [pruned_entry(ids)], records) do
            :ok -> {:ok, ids}
            {:error, _} = error -> error
          end
      end
    end
  end

  # The warden's append pattern, as in DelegationReceipts: seq continues
  # from the journal's last record; the file lease is released after an
  # out-of-session write.
  defp append(journal, session_id, entries, records) do
    first = Enum.reduce(records, 0, &max(&1["seq"] || 0, &2)) + 1

    stamp = %{
      "turn" => (records |> Enum.sort_by(& &1["seq"]) |> List.last() || %{})["turn"] || 0,
      "at" => DateTime.to_iso8601(DateTime.utc_now())
    }

    stamped =
      Enum.with_index(entries, fn entry, at ->
        stamp |> Map.merge(entry) |> Map.put("seq", first + at)
      end)

    result = journal.append(session_id, stamped)
    if journal in [Journal.File, Journal.Tee], do: Journal.File.close(session_id)
    result
  rescue
    _ -> {:error, :corrupt_journal}
  end
end
