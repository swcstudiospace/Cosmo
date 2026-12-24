defmodule CosmoHost.Agent.Tools.Delegate do
  @moduledoc """
  The `delegate` tool: one task run by a child session, whose final reply is the
  result. A child gets no tool its parent does not hold and none that writes
  persistent memory, children go two deep, and a parent has at most four
  running.
  """

  alias CosmoHost.Agent
  alias CosmoHost.Agent.Tools

  @name "delegate"
  @max_depth 2
  @max_children 4
  @max_model_calls 8
  # Persistent notes and lessons reach later sessions: never a child's to write.
  @parent_only ["memory", "lesson_mint"]

  @spec tools() :: [Tools.tool()]
  def tools do
    [
      %{
        name: @name,
        class: "execute",
        # A child can never do more than its parent may.
        decision: "allow",
        interruptible: true,
        ends_turn: false,
        required: ["task"],
        description:
          "Hand a self-contained task to a child agent session and get its final reply. " <>
            "The child sees only the task and the context given here.",
        schema: %{
          "type" => "object",
          "properties" => %{
            "task" => %{"type" => "string"},
            "context" => %{"type" => "string"}
          },
          "required" => ["task"]
        },
        timeout_ms: 30 * 60_000,
        run: &run/2
      }
    ]
  end

  defp run(_args, %{depth: depth}) when depth >= @max_depth,
    do: {:error, "delegation refused: a session at depth #{depth} cannot delegate"}

  defp run(%{"task" => task} = args, context) when is_binary(task) and task != "" do
    case claim(context.session_id) do
      {:ok, slot} ->
        try do
          delegate(content(task, args["context"]), context)
        after
          :global.unregister_name(slot)
        end

      :full ->
        {:error, "delegation refused: #{@max_children} children are already running"}
    end
  end

  defp run(_args, _context), do: {:error, "task must be a non-empty string"}

  # Each running child holds one of the parent's numbered names. Registration is
  # atomic, and the name is freed if this process is killed.
  defp claim(parent) do
    Enum.find_value(1..@max_children, :full, fn n ->
      slot = {__MODULE__, parent, n}
      if :global.register_name(slot, self()) == :yes, do: {:ok, slot}
    end)
  end

  defp content(task, context) when is_binary(context) and context != "",
    do: task <> "\n\nContext:\n" <> context

  defp content(task, _context), do: task

  defp delegate(content, context) do
    depth = context.depth + 1

    # The limits the parent was opened with bound each child too.
    opts = [
      kind: "child",
      depth: depth,
      parent: context.session_id,
      owner: context.principal,
      title: "delegated: " <> one_line(content),
      tools: child_tools(context.tools, depth),
      max_model_calls: @max_model_calls
    ]

    opts = opts ++ Map.to_list(Map.get(context, :budgets, %{}))

    with {:ok, child} <- Agent.open_session(opts) do
      :ok = Agent.subscribe_turns()
      watcher = watch(child)

      try do
        with {:ok, _input} <- Agent.submit(child, content, lane: "follow_up", source: "runtime") do
          await(child)
        else
          {:error, reason} -> {:error, "the child did not accept the task: #{inspect(reason)}"}
        end
      after
        send(watcher, :done)
      end
    else
      {:error, reason} ->
        {:error, "could not open a child session: #{inspect(reason, limit: 20)}"}
    end
  end

  # The parent's own definitions, so a child never gets a looser one.
  defp child_tools(granted, depth) do
    Enum.reject(granted, &(&1.name in @parent_only or (depth >= @max_depth and &1.name == @name)))
  end

  # This process is killed on timeout and cancellation, so another one has to
  # cancel the child.
  defp watch(child) do
    waiter = self()

    {:ok, watcher} =
      Task.Supervisor.start_child(CosmoHost.Agent.TaskSupervisor, fn ->
        monitor = Process.monitor(waiter)

        receive do
          :done -> :ok
          {:DOWN, ^monitor, :process, _pid, _reason} -> Agent.cancel(child)
        end
      end)

    watcher
  end

  defp await(child) do
    receive do
      {:agent_turn, ^child, %{"completed" => true, "turn" => turn}} ->
        {:ok, final_text(child, turn) || "(the child returned no text)"}

      {:agent_turn, ^child, %{"reason" => reason}} ->
        {:error, "the child session #{child} failed: #{reason}"}
    end
  end

  defp final_text(child, turn) do
    with {:ok, entries} <- Agent.transcript(child) do
      entries
      |> Enum.reverse()
      |> Enum.find_value(fn
        %{"kind" => "assistant", "turn" => ^turn, "text" => text}
        when is_binary(text) and text != "" ->
          text

        _entry ->
          nil
      end)
    else
      {:error, _} -> nil
    end
  end

  # The child's title is the start of its task, on one line.
  defp one_line(content),
    do: content |> String.replace(~r/[\x00-\x20\x7F]+/, " ") |> String.slice(0, 60)
end
