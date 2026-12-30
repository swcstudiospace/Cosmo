defmodule CosmoHost.Agent.Tools.Delegate do
  @moduledoc """
  The `delegate` tool: one task run by a child session, whose final reply is the
  result. A child gets no tool its parent does not hold and none that writes
  persistent memory, children go two deep, and a parent has at most four
  running. `superpose` runs its children through `with_slot/3` and `run_child/3`,
  under the same limits.
  """

  alias CosmoHost.Agent
  alias CosmoHost.Agent.Tools

  @name "delegate"
  @max_depth 2
  @max_children 4
  @max_model_calls 8
  # Persistent notes and lessons reach later sessions: never a child's to write.
  # A child's question to the operator would outlive the turn its parent awaits.
  @parent_only ["memory", "lesson_mint", "ask_operator"]
  # The tools that open child sessions: withheld from the deepest children.
  @spawning [@name, "superpose"]
  @slot_poll_ms 50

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
    content = content(task, args["context"])

    case with_slot(context.session_id, :refuse, fn ->
           run_child(content, context, title: "delegated: " <> one_line(content))
         end) do
      :full -> {:error, "delegation refused: #{@max_children} children are already running"}
      result -> result
    end
  end

  defp run(_args, _context), do: {:error, "task must be a non-empty string"}

  @doc "The depth at which a session may no longer open children."
  @spec max_depth() :: pos_integer()
  def max_depth, do: @max_depth

  @doc "How many children one parent may have running."
  @spec max_children() :: pos_integer()
  def max_children, do: @max_children

  @doc """
  Run `fun` while holding one of the parent's child slots. When all are taken,
  `:refuse` returns `:full` and `:wait` waits for one to be freed.
  """
  @spec with_slot(String.t(), :refuse | :wait, (-> result)) :: result | :full when result: var
  def with_slot(parent, on_full, fun) do
    case claim(parent) do
      {:ok, slot} ->
        try do
          fun.()
        after
          :global.unregister_name(slot)
        end

      :full when on_full == :wait ->
        Process.sleep(@slot_poll_ms)
        with_slot(parent, on_full, fun)

      :full ->
        :full
    end
  end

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

  @doc """
  Run `content` in a child of the session in `context` and return its final
  reply. Options: `:title`; `:tools`, the parent's tools the child may be given
  (all of them by default); and `:timeout`, after which the child is cancelled.
  The child is also cancelled when the calling process dies.
  """
  @spec run_child(String.t(), Tools.context(), keyword()) ::
          {:ok, String.t()} | {:error, String.t()}
  def run_child(content, context, opts) do
    depth = context.depth + 1

    # The limits and guards the parent was opened with bind each child too, and
    # the child asks the parent's model.
    inherited = Map.merge(Map.get(context, :budgets, %{}), Map.take(context, [:hooks, :provider]))

    session = [
      kind: "child",
      depth: depth,
      parent: context.session_id,
      owner: context.principal,
      title: Keyword.fetch!(opts, :title),
      tools: child_tools(Keyword.get(opts, :tools, context.tools), depth),
      max_model_calls: @max_model_calls
    ]

    with {:ok, child} <- Agent.open_session(session ++ Map.to_list(inherited)) do
      :ok = Agent.subscribe_turns()
      watcher = watch(child)

      try do
        with {:ok, _input} <- Agent.submit(child, content, lane: "follow_up", source: "runtime") do
          await(child, Keyword.get(opts, :timeout, :infinity))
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
    withheld = if depth >= @max_depth, do: @parent_only ++ @spawning, else: @parent_only
    Enum.reject(granted, &(&1.name in withheld))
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

  defp await(child, timeout) do
    receive do
      {:agent_turn, ^child, %{"completed" => true, "turn" => turn}} ->
        {:ok, final_text(child, turn) || "(the child returned no text)"}

      {:agent_turn, ^child, %{"reason" => reason}} ->
        {:error, "the child session #{child} failed: #{reason}"}
    after
      timeout ->
        _ = Agent.cancel(child)
        {:error, "the child session #{child} did not finish in time"}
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
