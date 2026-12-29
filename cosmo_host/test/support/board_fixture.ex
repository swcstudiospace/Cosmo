defmodule CosmoHost.BoardFixture do
  @moduledoc """
  `exportSpaceData` payload builders, including chained threads. The hash
  construction is the console's (actions.ts), written out independently
  of the code under test.
  """

  @at "2026-12-01T10:00:00.250Z"

  @doc "The stamp every built row and export carries by default."
  def at, do: @at

  def entry(id, task_id, kind, body, extra \\ %{}) do
    Map.merge(
      %{
        "id" => id,
        "taskId" => task_id,
        "kind" => kind,
        "author" => "agent",
        "body" => body,
        "toolName" => nil,
        "toolStatus" => nil,
        "callSummary" => nil,
        "seat" => nil,
        "sessionId" => nil,
        "model" => nil,
        "startedAt" => nil,
        "completedAt" => nil,
        "durationMs" => nil,
        "heartbeatAt" => nil,
        "prevHash" => nil,
        "entryHash" => nil,
        "createdAt" => @at
      },
      extra
    )
  end

  def task(id, extra \\ %{}) do
    Map.merge(
      %{
        "id" => id,
        "title" => "Task #{id}",
        "prompt" => "do it",
        "upliftedPrompt" => nil,
        "statusOverride" => nil,
        "slaLimitMinutes" => nil,
        "chainHeadHash" => nil,
        "chainHeadEntryId" => nil,
        "chainGenesisEntryId" => nil,
        "chainCheckpoint" => nil,
        "trackerSync" => nil,
        "createdAt" => @at,
        "updatedAt" => @at
      },
      extra
    )
  end

  def wave(id, task_id, position, status) do
    %{
      "id" => id,
      "taskId" => task_id,
      "position" => position,
      "title" => "W#{position}",
      "detail" => "",
      "status" => status,
      "createdAt" => @at,
      "updatedAt" => @at,
      "statusChangedAt" => @at
    }
  end

  @doc """
  Chain one task's thread: `pre` stays unhashed under the checkpoint, the
  first of `chained` is the genesis entry. Returns the task's chain fields
  (merge them with `task/2`) and all the entries.
  """
  def chain_thread(pre, [genesis | _] = chained) do
    checkpoint =
      pre
      |> Enum.map_join("\u001E", fn e ->
        Enum.join([e["id"], e["kind"], e["author"], epoch_ms(e), e["body"]], "\u001F")
      end)
      |> sha()

    {linked, head} = Enum.map_reduce(chained, checkpoint, &link/2)

    fields = %{
      "chainHeadHash" => head,
      "chainHeadEntryId" => List.last(chained)["id"],
      "chainGenesisEntryId" => genesis["id"],
      "chainCheckpoint" => checkpoint
    }

    {fields, pre ++ linked}
  end

  def export(tasks, waves, entries, exported_at \\ @at) do
    %{
      "exportedAt" => exported_at,
      "tasks" => tasks,
      "waves" => waves,
      "entries" => entries,
      "searchFilters" => [],
      "trackerSyncs" => [],
      "evidence" => []
    }
  end

  @doc """
  Task 1: chained thread (entries 1-2 pre-chain, genesis 3, call 4), a
  blocked wave. Task 2: status override. Task 3: empty.
  """
  def payload do
    pre = [entry(1, 1, "prompt", "do it 'now' \\ → ok"), entry(2, 1, "note", "n")]
    call = entry(4, 1, "tool_call", "ran tests", %{"toolName" => "bash", "toolStatus" => "ok"})
    {chain, entries} = chain_thread(pre, [entry(3, 1, "chain_genesis", "chain started"), call])

    export(
      [
        task(1, Map.put(chain, "trackerSync", %{"verdict" => "unknown"})),
        task(2, %{"statusOverride" => "done"}),
        task(3)
      ],
      [
        wave(1, 1, 1, "done"),
        wave(2, 1, 2, "blocked"),
        wave(3, 1, 3, "pending"),
        wave(4, 2, 1, "running")
      ],
      entries
    )
  end

  defp link(entry, prev) do
    hash =
      [
        prev,
        entry["id"],
        entry["kind"],
        entry["author"],
        epoch_ms(entry),
        entry["body"],
        entry["toolName"] || "",
        entry["toolStatus"] || ""
      ]
      |> Enum.join("\u001F")
      |> sha()

    {%{entry | "prevHash" => prev, "entryHash" => hash}, hash}
  end

  defp epoch_ms(%{"createdAt" => iso}) do
    {:ok, at, _offset} = DateTime.from_iso8601(iso)
    DateTime.to_unix(at, :millisecond)
  end

  defp sha(string), do: :sha256 |> :crypto.hash(string) |> Base.encode16(case: :lower)
end
