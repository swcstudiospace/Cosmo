defmodule CosmoHost.Agent.ChildRegistry do
  @moduledoc """
  Durable child registry for delegated subagents.

  Every delegated child leaves `child_registry` records in its parent
  session's journal (alongside the existing `delegation_receipt` records), so
  parent, role, status and pooled state can be read without holding anything
  in memory. `list/2` folds those records and the existing delegation receipts
  together, and overlays what the keep-alive child pool currently holds idle.
  Reading starts nothing.
  """

  alias CosmoHost.Agent.{ChildPool, DelegationReceipts, Journal}

  @kind "child_registry"

  @doc """
  Record a child's state under its parent's journal. Best effort: a journal
  refusal answers with an error tuple and never rewrites history.
  """
  @spec record(String.t(), String.t(), map(), module()) :: :ok | {:error, term()}
  def record(parent_id, child_id, attrs, journal \\ Journal.default()) do
    entry =
      attrs
      |> normalize_attrs()
      |> Map.merge(%{
        "kind" => @kind,
        "child_id" => child_id,
        "parent_id" => parent_id
      })

    append(journal, parent_id, [entry])
  end

  @doc "The children of `parent_id`, from receipts and durable registry records."
  @spec list(String.t(), module()) :: {:ok, [map()]} | {:error, term()}
  def list(parent_id, journal \\ Journal.default()) do
    with {:ok, records} <- journal.load(parent_id) do
      receipts = DelegationReceipts.receipts(records)
      registry = derive(records)
      pooled = MapSet.new(ChildPool.idle_children(parent_id), & &1.child_id)

      receipt_by_id = Map.new(receipts, &{&1["child_id"], &1})

      ids =
        (Enum.map(receipts, & &1["child_id"]) ++ Map.keys(registry))
        |> Enum.uniq()

      entries =
        for child_id <- ids do
          receipt = Map.get(receipt_by_id, child_id, %{})
          reg = Map.get(registry, child_id, %{})

          entry = %{
            "child_id" => child_id,
            "parent_id" => parent_id,
            "role" => reg["role"],
            "depth" => reg["depth"],
            "status" => reg["status"] || receipt_status(receipt["status"]),
            "pooled" => reg["pooled"] == true,
            "work_order" => receipt["work_order"],
            "outcome" => reg["outcome"] || receipt["outcome"],
            "title" => receipt["title"] || reg["title"],
            "continues" => receipt["continues"],
            "resumable" => receipt["resumable"] == true
          }

          if MapSet.member?(pooled, child_id) do
            Map.merge(entry, %{"status" => "pooled", "pooled" => true})
          else
            entry
          end
        end

      {:ok, entries}
    end
  end

  @doc "One child's registry entry under `parent_id`."
  @spec get(String.t(), String.t(), module()) :: {:ok, map()} | {:error, :not_found}
  def get(parent_id, child_id, journal \\ Journal.default()) do
    with {:ok, entries} <- list(parent_id, journal),
         %{} = entry <- Enum.find(entries, &(&1["child_id"] == child_id)) do
      {:ok, entry}
    else
      _other -> {:error, :not_found}
    end
  end

  @doc "The registry records derived from a parent's journal entries."
  @spec derive([map()]) :: %{String.t() => map()}
  def derive(records) do
    records
    |> Enum.sort_by(&(&1["seq"] || 0))
    |> Enum.reduce(%{}, fn
      %{"kind" => @kind, "child_id" => child_id} = entry, acc ->
        fields = entry |> Map.drop(["kind", "seq", "turn", "at"]) |> stringify()
        Map.update(acc, child_id, fields, &Map.merge(&1, fields))

      _entry, acc ->
        acc
    end)
  end

  defp receipt_status("started"), do: "running"
  defp receipt_status(other), do: other

  defp normalize_attrs(%{} = attrs), do: stringify(attrs)
  defp normalize_attrs(_attrs), do: %{}

  defp stringify(map) do
    Map.new(map, fn {key, value} -> {to_string(key), value} end)
  end

  # Same journal append discipline as DelegationReceipts: next seq is one past
  # the journal's last, stamped with its turn, and out-of-session file leases
  # are released after the write.
  defp append(journal, session_id, entries) do
    with {:ok, loaded} <- journal.load(session_id) do
      first = Enum.reduce(loaded, 0, &max(&1["seq"] || 0, &2)) + 1

      stamp = %{
        "turn" => (loaded |> Enum.sort_by(& &1["seq"]) |> List.last() || %{})["turn"] || 0,
        "at" => DateTime.to_iso8601(DateTime.utc_now())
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
    _error -> {:error, :corrupt_journal}
  catch
    _, _ -> {:error, :corrupt_journal}
  end
end
