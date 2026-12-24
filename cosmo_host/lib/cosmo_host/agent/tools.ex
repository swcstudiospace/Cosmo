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
  # The open frame is capped at 1 MiB and carries every tool's metadata, so
  # per-tool and aggregate sizes are bounded at validation time.
  @max_description 8_192
  @max_schema 65_536
  @max_required 256
  @max_required_name 128
  @max_metadata 524_288

  @doc "The configured tool list, else the built-in one."
  @spec default() :: [tool()]
  def default, do: Application.get_env(:cosmo_host, :agent_tools) || Builtin.tools()

  @doc "Check every tool and that no two share a name."
  @spec validate(term()) :: {:ok, [tool()]} | {:error, term()}
  def validate(tools) when is_list(tools) and length(tools) <= @max_tools do
    case Enum.reject(tools, &valid?/1) do
      [] ->
        total =
          Enum.reduce(tools, 0, fn tool, acc ->
            acc + byte_size(tool.description) + schema_size(tool.schema)
          end)

        cond do
          length(Enum.uniq_by(tools, & &1.name)) != length(tools) ->
            {:error, :duplicate_tool_name}

          total > @max_metadata ->
            {:error, :tools_too_large}

          true ->
            {:ok, tools}
        end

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
    %Task{ref: ref} = task = Task.async(fn -> tool.run.(args, context) end)

    receive do
      {^ref, result} ->
        outcome(result)

      {:DOWN, ^owner_ref, :process, _pid, _reason} ->
        Task.shutdown(task, :brutal_kill)
        {false, "the session stopped"}
    after
      tool.timeout_ms ->
        Task.shutdown(task, :brutal_kill)
        {false, "tool timed out after #{tool.timeout_ms} ms"}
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
      is_boolean(ends_turn) and is_list(required) and length(required) <= @max_required and
      Enum.all?(required, &(is_binary(&1) and byte_size(&1) <= @max_required_name)) and
      is_binary(description) and byte_size(description) <= @max_description and
      is_map(schema) and schema_size(schema) <= @max_schema and is_integer(timeout_ms) and
      timeout_ms > 0 and is_function(run, 2)
  end

  defp schema_size(schema) do
    case Jason.encode(schema) do
      {:ok, json} -> byte_size(json)
      _ -> @max_schema + 1
    end
  end

  defp valid?(_tool), do: false
end
