defmodule CosmoHost.Agent.DelegationReceipts do
  @moduledoc """
  Delegation receipts for the host agent layer (A-04).

  Every delegated child carries a receipt in its parent session's journal:
  a `delegation_receipt` record naming the child, its parent and the work
  order it was given, followed by a second record under the same child id
  once the child settles. The receipt set of a session is derived from its
  journal records alone, the way `CosmoHost.Agent.Session` derives pending
  approvals from theirs — nothing is kept anywhere else.

  A child that never settled — its waiter was killed, it timed out, it
  failed — leaves a receipt that is *resumable*: the work order is still in
  the journal, so a successor child can be continued from the receipt.
  Continuation is recorded as a `delegation_continuation` record whose id
  is derived from the child id (`continuation_id/1`), so a retried
  continuation is asked for under the same id and is not recorded twice —
  the same id discipline as an approval re-ask in the session layer.

  Appends follow the warden's pattern: the next `seq` is one past the
  journal's last, entries are stamped with the last record's turn, and a
  journal that refuses (a live session holding the file lease) answers
  with that error rather than being forced. The journal is only ever
  appended to; a receipt is never rewritten.
  """

  alias CosmoHost.Agent.Journal

  @started "started"
  @settled ["completed", "failed", "interrupted", "timed_out"]

  @typedoc "A receipt derived from a child's journal records: see `receipts/1` for its fields."
  @type receipt :: %{String.t() => term()}

  # ------------------------------------------------------------------
  # Entries

  @doc "The receipt record that a child has been opened and given its work order."
  @spec started_entry(String.t(), String.t(), String.t(), keyword()) :: map()
  def started_entry(parent_id, child_id, work_order, opts \\ []) do
    %{
      "kind" => "delegation_receipt",
      "child_id" => child_id,
      "parent_id" => parent_id,
      "work_order" => work_order,
      "title" => Keyword.get(opts, :title),
      "continues" => Keyword.get(opts, :continues),
      "status" => @started,
      "outcome" => nil
    }
  end

  @doc "The receipt record that a child settled, with its outcome text or error."
  @spec settled_entry(String.t(), String.t(), String.t(), String.t() | nil) :: map()
  def settled_entry(parent_id, child_id, status, outcome)
      when status in @settled do
    %{
      "kind" => "delegation_receipt",
      "child_id" => child_id,
      "parent_id" => parent_id,
      "status" => status,
      "outcome" => outcome
    }
  end

  @doc "The deterministic id a continuation of `child_id` is recorded under."
  @spec continuation_id(String.t()) :: String.t()
  def continuation_id(child_id), do: "cont-" <> child_id

  @doc "The record that a successor took up an interrupted child's work order."
  @spec continuation_entry(String.t(), String.t(), String.t()) :: map()
  def continuation_entry(parent_id, child_id, successor_id) do
    %{
      "kind" => "delegation_continuation",
      "id" => continuation_id(child_id),
      "child_id" => child_id,
      "parent_id" => parent_id,
      "successor_id" => successor_id
    }
  end

  # ------------------------------------------------------------------
  # Derivation from journal records

  @doc """
  The receipts of a session, one per child, oldest first. A child's later
  receipt records fold into its first: the work order comes from the
  started record, the status and outcome from the latest one. A receipt is
  resumable while the child has not completed and no continuation of it
  has been recorded.
  """
  @spec receipts([map()]) :: [receipt()]
  def receipts(records) do
    continued = continued_ids(records)

    records
    |> Enum.sort_by(& &1["seq"])
    |> Enum.reduce([], fn
      %{"kind" => "delegation_receipt", "child_id" => child} = entry, acc ->
        case Enum.find_index(acc, &(&1["child_id"] == child)) do
          nil ->
            acc ++
              [
                %{
                  "child_id" => child,
                  "parent_id" => entry["parent_id"],
                  "work_order" => entry["work_order"],
                  "title" => entry["title"],
                  "continues" => entry["continues"],
                  "status" => entry["status"],
                  "outcome" => entry["outcome"]
                }
              ]

          index ->
            List.update_at(acc, index, fn receipt ->
              receipt
              |> Map.put("status", entry["status"] || receipt["status"])
              |> Map.put("outcome", entry["outcome"] || receipt["outcome"])
              |> Map.put("work_order", entry["work_order"] || receipt["work_order"])
            end)
        end

      _entry, acc ->
        acc
    end)
    |> Enum.map(fn receipt ->
      Map.put(
        receipt,
        "resumable",
        receipt["status"] != "completed" and receipt["child_id"] not in continued
      )
    end)
  end

  @doc "The receipts a successor may still continue from."
  @spec resumable([map()]) :: [receipt()]
  def resumable(records), do: Enum.filter(receipts(records), & &1["resumable"])

  @doc """
  The recorded continuations of a session, oldest first, one per child:
  a continuation is claimed with a record whose successor is not yet
  known (`nil`) and completed by a second record under the same id naming
  the successor; the latest record per id is the continuation's state.
  """
  @spec continuations([map()]) :: [map()]
  def continuations(records) do
    records
    |> Enum.sort_by(& &1["seq"])
    |> Enum.reduce([], fn
      %{"kind" => "delegation_continuation", "id" => id} = entry, acc ->
        case Enum.find_index(acc, &(&1["id"] == id)) do
          nil -> acc ++ [entry]
          index -> List.replace_at(acc, index, entry)
        end

      _entry, acc ->
        acc
    end)
  end

  # A child counts as continued once its continuation names a successor.
  # A claim without one was a continuation that never opened its child;
  # the receipt stays resumable so the work can be taken up again.
  defp continued_ids(records) do
    records
    |> continuations()
    |> Enum.filter(&is_binary(&1["successor_id"]))
    |> MapSet.new(& &1["child_id"])
  end

  @doc """
  Take up `child_id`'s receipt: `{:ok, receipt}` when it is resumable,
  `{:error, :not_found}`, `{:error, :already_continued}` or
  `{:error, :not_resumable}` (a completed child) otherwise.
  """
  @spec take_up([map()], String.t()) ::
          {:ok, receipt()} | {:error, :not_found | :already_continued | :not_resumable}
  def take_up(records, child_id) do
    cond do
      child_id in continued_ids(records) ->
        {:error, :already_continued}

      true ->
        case Enum.find(receipts(records), &(&1["child_id"] == child_id)) do
          nil -> {:error, :not_found}
          %{"resumable" => true} = receipt -> {:ok, receipt}
          _receipt -> {:error, :not_resumable}
        end
    end
  end

  # ------------------------------------------------------------------
  # Journal writes

  @doc "Append a started receipt to the parent's journal."
  @spec record_started(String.t(), String.t(), String.t(), keyword(), module()) ::
          :ok | {:error, term()}
  def record_started(parent_id, child_id, work_order, opts \\ [], journal \\ Journal.default()) do
    append(journal, parent_id, [started_entry(parent_id, child_id, work_order, opts)])
  end

  @doc "Append a settled receipt to the parent's journal."
  @spec record_settled(String.t(), String.t(), String.t(), String.t() | nil, module()) ::
          :ok | {:error, term()}
  def record_settled(parent_id, child_id, status, outcome, journal \\ Journal.default()) do
    append(journal, parent_id, [settled_entry(parent_id, child_id, status, outcome)])
  end

  @doc """
  Append the continuation record for `child_id` under its deterministic
  id. Called first with `successor_id` nil to claim the continuation
  before the successor runs, and again with the successor's id once it
  is known. Once a continuation names a successor, further calls record
  nothing.
  """
  @spec record_continuation(String.t(), String.t(), String.t() | nil, module()) ::
          :ok | {:error, term()}
  def record_continuation(parent_id, child_id, successor_id, journal \\ Journal.default()) do
    with {:ok, records} <- journal.load(parent_id) do
      if child_id in continued_ids(records) do
        :ok
      else
        append(
          journal,
          parent_id,
          [continuation_entry(parent_id, child_id, successor_id)],
          records
        )
      end
    end
  end

  # The warden's append pattern: seq continues from the journal's last
  # record, and the file lease is released after an out-of-session write.
  defp append(journal, session_id, entries, records \\ nil) do
    with {:ok, loaded} <- load_records(journal, session_id, records) do
      first = Enum.reduce(loaded, 0, &max(&1["seq"] || 0, &2)) + 1

      stamp = %{
        "turn" => (loaded |> Enum.sort_by(& &1["seq"]) |> List.last() || %{})["turn"] || 0,
        "at" => now()
      }

      stamped =
        Enum.with_index(entries, fn entry, at ->
          stamp |> Map.merge(entry) |> Map.put("seq", first + at)
        end)

      result = journal.append(session_id, stamped)
      if journal in [Journal.File, Journal.Tee], do: Journal.File.close(session_id)
      result
    end
  rescue
    _ -> {:error, :corrupt_journal}
  end

  defp load_records(_journal, _session_id, records) when is_list(records),
    do: {:ok, records}

  defp load_records(journal, session_id, _records), do: journal.load(session_id)

  defp now, do: DateTime.to_iso8601(DateTime.utc_now())
end
