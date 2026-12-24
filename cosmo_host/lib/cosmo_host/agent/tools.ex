defmodule CosmoHost.Agent.Tools do
  @moduledoc """
  The tool type of the agent engine: a plain map, validated once when a session
  opens, and the runner that executes one call under its timeout.
  """

  alias CosmoHost.Agent.Frame
  alias CosmoHost.Agent.Tools.Builtin

  @type context :: %{
          session_id: String.t(),
          turn: pos_integer(),
          principal: String.t(),
          kind: String.t(),
          depth: non_neg_integer(),
          tools: [String.t()]
        }

  @type tool :: %{
          name: String.t(),
          class: String.t(),
          decision: String.t(),
          interruptible: boolean(),
          ends_turn: boolean(),
          required: [String.t()],
          description: String.t(),
          schema: map(),
          timeout_ms: pos_integer(),
          run: (map(), context() -> {:ok, binary()} | {:error, binary()})
        }

  @classes ["read", "write", "execute", "external"]
  @decisions ["allow", "ask", "deny"]
  # The kernel's longest list.
  @max_tools 256

  @doc "The configured tool list, else the built-in one."
  @spec default() :: [tool()]
  def default, do: Application.get_env(:cosmo_host, :agent_tools) || Builtin.tools()

  @doc "Check every tool and that no two share a name."
  @spec validate(term()) :: {:ok, [tool()]} | {:error, term()}
  def validate(tools) when is_list(tools) and length(tools) <= @max_tools do
    case Enum.reject(tools, &valid?/1) do
      [] ->
        if length(Enum.uniq_by(tools, & &1.name)) == length(tools),
          do: {:ok, tools},
          else: {:error, :duplicate_tool_name}

      [invalid | _] ->
        {:error, {:invalid_tool, invalid}}
    end
  end

  def validate(_tools), do: {:error, :invalid_tools}

  @doc "The tool of that name, or nil."
  @spec lookup([tool()], String.t()) :: tool() | nil
  def lookup(tools, name), do: Enum.find(tools, &(&1.name == name))

  @doc """
  Run one call. Meant to be the body of a supervised task: the work runs in a
  linked child, which is stopped when it passes `timeout_ms` or when `owner`
  (the session) dies, so no call outlives the session that asked for it.
  """
  @spec run(tool(), map(), context(), pid()) :: {boolean(), binary()}
  def run(tool, args, context, owner) do
    owner_ref = Process.monitor(owner)
    parent = self()
    ref = make_ref()

    {pid, mon_ref} =
      spawn_monitor(fn ->
        # Linked to this wrapper (spawn_monitor links), but must not trap
        # exits: inheriting trap_exit would let the tool outlive a wrapper
        # terminated by the TaskSupervisor.
        Process.flag(:trap_exit, false)

        result =
          try do
            tool.run.(args, context)
          rescue
            e -> {:error, "tool crashed: #{inspect(e.__struct__)}"}
          catch
            kind, reason -> {:error, "tool crashed: #{inspect(kind)} #{inspect(reason, limit: 5)}"}
          end

        send(parent, {ref, result})
      end)

    receive do
      {^ref, result} ->
        Process.demonitor(mon_ref, [:flush])
        flush_down(mon_ref)
        outcome(result)

      {:DOWN, ^owner_ref, :process, _pid, _reason} ->
        Process.exit(pid, :kill)
        Process.demonitor(mon_ref, [:flush])
        {false, "the session stopped"}

      {:DOWN, ^mon_ref, :process, ^pid, reason} ->
        {false, "tool crashed: #{inspect(reason, limit: 20)}"}

      {:EXIT, ^pid, reason} when reason != :normal ->
        {false, "tool crashed: #{inspect(reason, limit: 20)}"}

      {:EXIT, from, :shutdown} when from != pid ->
        Process.exit(pid, :kill)
        Process.demonitor(mon_ref, [:flush])
        exit(:shutdown)
    after
      tool.timeout_ms ->
        Process.exit(pid, :kill)
        Process.demonitor(mon_ref, [:flush])
        flush_down(mon_ref)
        {false, "tool timed out after #{tool.timeout_ms} ms"}
    end
  end

  defp flush_down(mon_ref) do
    receive do
      {:DOWN, ^mon_ref, :process, _pid, _reason} -> :ok
    after
      0 -> :ok
    end
  end

  defp outcome({:ok, content}) when is_binary(content), do: {true, content}
  defp outcome({:error, content}) when is_binary(content), do: {false, content}
  defp outcome(other), do: {false, "tool returned #{inspect(other, limit: 20)}"}

  defp valid?(%{
         name: name,
         class: class,
         decision: decision,
         interruptible: interruptible,
         ends_turn: ends_turn,
         required: required,
         description: description,
         schema: schema,
         timeout_ms: timeout_ms,
         run: run
       }) do
    is_binary(name) and name != "" and Frame.name(name, "") == name and
      class in @classes and decision in @decisions and is_boolean(interruptible) and
      is_boolean(ends_turn) and is_list(required) and Enum.all?(required, &is_binary/1) and
      is_binary(description) and is_map(schema) and is_integer(timeout_ms) and timeout_ms > 0 and
      is_function(run, 2)
  end

  defp valid?(_tool), do: false
end
