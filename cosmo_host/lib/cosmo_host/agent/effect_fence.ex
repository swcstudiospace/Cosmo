defmodule CosmoHost.Agent.EffectFence do
  @moduledoc """
  Digest fence for calls whose outcome is unknown.

  When a restart recovers a call that was journalled `started` without an
  outcome, the journal records an `effect_fence` row holding only a 24-hex
  SHA-256 prefix of the tool name and canonicalized arguments. No raw
  arguments are kept in the fence. An identical call is refused before it is
  dispatched; a different name or arguments digest runs normally.

  A fence is cleared by an `effect_fence_clear` row, either through
  `CosmoHost.Agent.approve_fence/2` or through a successful read-only result on
  one of the same canonical paths. Pending digests are exposed in session
  status.
  """

  alias CosmoHost.Agent.ToolPlanner

  @digest ~r/\A[0-9a-f]{24}\z/

  @doc "Whether `digest` has the 24 lowercase hex form of a fence digest."
  @spec valid_digest?(term()) :: boolean()
  def valid_digest?(digest) when is_binary(digest), do: Regex.match?(@digest, digest)
  def valid_digest?(_digest), do: false

  @doc "A journal fence row carrying only the 24-hex digest."
  @spec fence_entry(String.t()) :: map()
  def fence_entry(digest) when is_binary(digest),
    do: %{"kind" => "effect_fence", "digest" => digest}

  @doc false
  @spec fence_entry(String.t() | nil, String.t()) :: map()
  def fence_entry(_id, digest) when is_binary(digest), do: fence_entry(digest)

  @doc "A journal row resolving one fence digest."
  @spec clear_entry(String.t(), String.t() | atom(), String.t() | nil) :: map()
  def clear_entry(digest, via \\ "approval", id \\ nil) when is_binary(digest) do
    entry = %{
      "kind" => "effect_fence_clear",
      "digest" => digest,
      "via" => to_string(via)
    }

    if is_binary(id), do: Map.put(entry, "id", id), else: entry
  end

  @doc "Pending fence rows, oldest fence first."
  @spec pending_records([map()]) :: [map()]
  def pending_records(records) do
    records
    |> ordered()
    |> Enum.with_index()
    |> Enum.reduce(%{}, fn {record, index}, acc ->
      digest = record["digest"]

      cond do
        not valid_digest?(digest) ->
          acc

        record["kind"] == "effect_fence" ->
          Map.update(acc, digest, %{fence: {index, record}, clear: nil}, fn state ->
            %{state | fence: {index, record}}
          end)

        record["kind"] == "effect_fence_clear" ->
          Map.update(acc, digest, %{fence: nil, clear: {index, record}}, fn state ->
            %{state | clear: {index, record}}
          end)

        true ->
          acc
      end
    end)
    |> Enum.filter(fn {_digest, %{fence: fence, clear: clear}} ->
      fence != nil and (clear == nil or elem(fence, 0) > elem(clear, 0))
    end)
    |> Enum.sort_by(fn {_digest, %{fence: {index, _record}}} -> index end)
    |> Enum.map(fn {_digest, %{fence: {_index, record}}} -> record end)
  end

  @doc "The pending fence row for `digest`, if one is unresolved."
  @spec pending_for_digest([map()], String.t()) :: map() | nil
  def pending_for_digest(records, digest) do
    Enum.find(pending_records(records), &(&1["digest"] == digest))
  end

  @doc "Whether `digest` is currently fenced."
  @spec pending_digest?([map()], String.t(), map()) :: boolean()
  def pending_digest?(records, digest, _context \\ %{}) do
    valid_digest?(digest) and pending_for_digest(records, digest) != nil
  end

  @doc """
  Pending fences with their recovered call information and canonical paths.
  The journal only stores digests; the paths are derived from the call's
  assistant/started rows in `records` for readback matching.
  """
  @spec pending([map()], map()) :: [map()]
  def pending(records, context \\ %{}) do
    records = ordered(records)
    calls = call_index(records)

    for fence <- pending_records(records) do
      digest = fence["digest"]
      info = lookup_call(fence["id"], digest, calls, context)

      %{
        digest: digest,
        id: info["id"] || fence["id"],
        name: info["name"],
        paths: ToolPlanner.canonical_paths(info["args"], context),
        record: fence
      }
    end
  end

  @doc "Pending fence digests in journal order."
  @spec pending_digests([map()], map()) :: [String.t()]
  def pending_digests(records, context \\ %{}),
    do: records |> pending(context) |> Enum.map(& &1.digest)

  @doc """
  Fence rows to add for calls whose outcome is unknown. A digest already
  pending, or a call already resolved for the same digest and id, is skipped.
  """
  @spec ensure_entries([map()], [map()], map()) :: [map()]
  def ensure_entries(records, calls, context \\ %{}) when is_list(calls) do
    records = ordered(records)

    Enum.reduce(calls, [], fn call, entries ->
      id = field(call, :id)
      name = field(call, :name)
      args = field(call, :args)
      digest = ToolPlanner.digest(name || "", args, context)

      cond do
        not valid_digest?(digest) ->
          entries

        pending_digest?(records, digest, context) ->
          entries

        resolved_for?(records, digest, id) ->
          entries

        Enum.any?(entries, &(&1["digest"] == digest)) ->
          entries

        true ->
          entries ++ [fence_entry(id, digest)]
      end
    end)
  end

  @doc """
  Whether `id` with `digest` was already resolved (approved or read back)
  after its fence was recorded.
  """
  @spec resolved_for?([map()], String.t(), String.t() | nil) :: boolean()
  def resolved_for?(records, digest, id) do
    records = records |> ordered() |> Enum.with_index()

    fences =
      for {record, index} <- records,
          record["kind"] == "effect_fence",
          record["digest"] == digest,
          id_match?(record, id),
          do: index

    clears =
      for {record, index} <- records,
          record["kind"] == "effect_fence_clear",
          record["digest"] == digest,
          id_match?(record, id),
          do: index

    case {List.last(fences), List.last(clears)} do
      {nil, _clear} -> false
      {_fence, nil} -> false
      {fence, clear} -> clear > fence
    end
  end

  @doc """
  Clear rows earned by a successful read-only call: every pending fence whose
  canonical path intersects the read call's canonical paths is resolved.
  """
  @spec readback_clears([map()], map(), map()) :: [map()]
  def readback_clears(records, call, context \\ %{}) do
    ok = field(call, :ok)
    class = field(call, :class)
    args = field(call, :args)

    if ok == true and class in ["read", :read] do
      read_paths = ToolPlanner.canonical_paths(args, context)

      if read_paths == [] do
        []
      else
        read_set = MapSet.new(read_paths)

        records
        |> pending(context)
        |> Enum.filter(fn fence ->
          Enum.any?(fence.paths, &MapSet.member?(read_set, &1))
        end)
        |> Enum.map(fn fence -> clear_entry(fence.digest, "readback", fence.id) end)
        |> Enum.uniq_by(& &1["digest"])
      end
    else
      []
    end
  end

  # ------------------------------------------------------------------
  # Helpers

  # Journal records carry ascending `seq`; with none, the list order is read
  # as oldest first.
  defp ordered(records) do
    records = Enum.filter(records, &is_map/1)

    if Enum.all?(records, &is_integer(&1["seq"])) do
      Enum.sort_by(records, & &1["seq"])
    else
      records
    end
  end

  defp call_index(records) do
    base =
      for %{"kind" => "assistant", "calls" => calls} <- records,
          is_list(calls),
          call <- calls,
          is_map(call),
          id <- [call["id"]],
          is_binary(id),
          reduce: %{} do
        acc ->
          Map.put(acc, id, %{
            "id" => id,
            "name" => call["name"],
            "args" => call["args"] |> ToolPlanner.strip_intent()
          })
      end

    overrides =
      for %{"kind" => "started", "id" => id, "args" => args} <- records,
          is_binary(id),
          reduce: %{} do
        acc -> Map.put(acc, id, ToolPlanner.strip_intent(args))
      end

    base
    |> Enum.map(fn {id, call} ->
      Map.put(call, "args", Map.get(overrides, id, call["args"]))
    end)
    |> Enum.sort_by(& &1["id"])
  end

  defp lookup_call(id, digest, calls, context) do
    by_id = if is_binary(id), do: Enum.find(calls, &(&1["id"] == id)), else: nil

    by_id ||
      Enum.find(calls, fn call ->
        ToolPlanner.digest(call["name"] || "", call["args"], context) == digest
      end) ||
      %{"id" => id, "name" => nil, "args" => nil}
  end

  defp id_match?(_record, nil), do: true
  defp id_match?(record, id), do: record["id"] == id or is_nil(record["id"])

  defp field(map, key) when is_map(map) do
    case Map.fetch(map, key) do
      {:ok, value} -> value
      :error -> Map.get(map, Atom.to_string(key))
    end
  end

  defp field(_map, _key), do: nil
end
