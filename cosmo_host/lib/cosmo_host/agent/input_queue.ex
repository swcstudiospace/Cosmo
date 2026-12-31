defmodule CosmoHost.Agent.InputQueue do
  @moduledoc """
  The versioned, lossless input queue replayed from journal records. Every
  queued entry carries an integer `version` starting at 1 and incremented by
  each mutation (`input_updated`, `input_reordered`, `input_promoted`,
  `withdrawn`). A `requeued` record puts unadmitted entries back at the front
  in their recorded order without changing their ids or versions.

  `replay/1` takes records oldest first and gives the queue entries in order.
  `apply_record/2` is the same fold used live by the session.
  """

  @doc "Replay the queue entries of `records` (oldest first)."
  @spec replay([map()]) :: [map()]
  def replay(records), do: Enum.reduce(records, [], &apply_record(&2, &1))

  @doc "Normalize a queued record into a queue entry."
  @spec item(map()) :: map()
  def item(entry) do
    version =
      case entry["version"] do
        version when is_integer(version) and version > 0 -> version
        _other -> 1
      end

    entry
    |> Map.take([
      "id",
      "lane",
      "source",
      "content",
      "effort",
      "key",
      "original",
      "meta",
      "prepare",
      "guard"
    ])
    |> Map.merge(%{
      "version" => version,
      "original" => entry["original"] || entry["content"],
      "prepare" => entry["prepare"] == true
    })
  end

  @doc "Apply one journal record to a queue."
  @spec apply_record([map()], map()) :: [map()]
  def apply_record(queue, %{"kind" => "queued"} = entry), do: queue ++ [item(entry)]

  def apply_record(queue, %{"kind" => "input_updated", "id" => id} = record) do
    update(queue, id, record["changes"] || %{}, record["version"])
  end

  def apply_record(queue, %{"kind" => kind, "id" => id} = record)
      when kind in ["input_reordered", "input_promoted"] do
    position = record["position"] || 0
    reorder(queue, id, position, record["version"])
  end

  def apply_record(queue, %{"kind" => "requeued"} = record) do
    ids = requeued_ids(record)
    requeue(queue, ids)
  end

  def apply_record(queue, %{"kind" => "input", "id" => id}), do: reject(queue, id)
  def apply_record(queue, %{"kind" => "withdrawn", "id" => id}), do: reject(queue, id)
  def apply_record(queue, _record), do: queue

  @doc "Update a queued entry's content/effort/meta/other fields and version."
  @spec update([map()], String.t(), map(), integer() | nil) :: [map()]
  def update(queue, id, changes, version) do
    case Enum.find_index(queue, &(&1["id"] == id)) do
      nil ->
        queue

      index ->
        entry =
          queue
          |> Enum.at(index)
          |> apply_changes(changes)
          |> put_version(version)

        List.replace_at(queue, index, entry)
    end
  end

  @doc "Move a queued entry to a 0-based position, incrementing its version."
  @spec reorder([map()], String.t(), non_neg_integer(), integer() | nil) :: [map()]
  def reorder(queue, id, position, version) do
    case Enum.find_index(queue, &(&1["id"] == id)) do
      nil ->
        queue

      index ->
        entry =
          queue
          |> Enum.at(index)
          |> put_version(version)

        rest = List.delete_at(queue, index)
        position = position |> max(0) |> min(length(rest))
        List.insert_at(rest, position, entry)
    end
  end

  @doc "Move the listed ids to the front in the order given, preserving entries."
  @spec requeue([map()], [String.t()]) :: [map()]
  def requeue(queue, ids) do
    listed =
      for id <- ids, entry <- [Enum.find(queue, &(&1["id"] == id))], entry != nil, do: entry

    rest = Enum.reject(queue, &(&1["id"] in ids))
    listed ++ rest
  end

  @doc "The order of the queue after cancellation: unadmitted (sent) entries first."
  @spec requeue_order([map()], MapSet.t(String.t())) :: [map()]
  def requeue_order(queue, sent) do
    {sent_items, rest} = Enum.split_with(queue, &MapSet.member?(sent, &1["id"]))
    sent_items ++ rest
  end

  @doc "The `requeued` record entries, preserving each entry's id and version."
  @spec requeue_entries([map()]) :: [map()]
  def requeue_entries(queue) do
    Enum.map(queue, fn entry ->
      %{"id" => entry["id"], "version" => entry["version"] || 1}
    end)
  end

  defp reject(queue, id), do: Enum.reject(queue, &(&1["id"] == id))

  defp apply_changes(entry, changes) do
    Enum.reduce(["content", "effort", "meta", "original", "prepare"], entry, fn key, acc ->
      if Map.has_key?(changes, key) do
        case {key, changes[key]} do
          {"effort", nil} -> Map.delete(acc, "effort")
          {"meta", nil} -> Map.delete(acc, "meta")
          {"prepare", value} -> Map.put(acc, "prepare", value == true)
          {_key, value} -> Map.put(acc, key, value)
        end
      else
        acc
      end
    end)
  end

  defp put_version(entry, version) when is_integer(version) and version > 0,
    do: Map.put(entry, "version", version)

  defp put_version(entry, _version), do: entry

  defp requeued_ids(%{"entries" => entries}) when is_list(entries) do
    Enum.flat_map(entries, fn
      %{"id" => id} when is_binary(id) -> [id]
      id when is_binary(id) -> [id]
      _other -> []
    end)
  end

  defp requeued_ids(%{"ids" => ids}) when is_list(ids), do: Enum.filter(ids, &is_binary/1)
  defp requeued_ids(%{"id" => id}) when is_binary(id), do: [id]
  defp requeued_ids(_record), do: []
end
