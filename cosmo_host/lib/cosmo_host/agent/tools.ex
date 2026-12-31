defmodule CosmoHost.Agent.Tools do
  @moduledoc """
  The tool type of the agent engine: a plain map, validated once when a session
  opens, and the runner that executes one call under its timeout.
  """

  alias CosmoHost.Agent.{Frame, Verifier}
  alias CosmoHost.Agent.Tools.Builtin

  require Logger

  @type context :: %{
          session_id: String.t(),
          call_id: String.t() | nil,
          turn: pos_integer(),
          principal: String.t(),
          kind: String.t(),
          depth: non_neg_integer(),
          tools: [tool()],
          journal: module(),
          provider: module()
        }

  # `:call_id` is optional: when present, the shell and job tools give it to
  # `CosmoHost.Agent.ToolStream` so chunks key on the tool call; when absent
  # they fall back to the job id (ToolStream itself falls back to "anonymous").
  @type tool :: %{
          required(:name) => String.t(),
          required(:class) => String.t(),
          required(:decision) => String.t(),
          required(:interruptible) => boolean(),
          required(:ends_turn) => boolean(),
          required(:required) => [String.t()],
          required(:description) => String.t(),
          required(:schema) => map(),
          required(:timeout_ms) => pos_integer(),
          required(:run) => (map(), context() -> {:ok, binary()} | {:error, binary()}),
          optional(:verify) => String.t(),
          optional(:aliases) => [String.t()]
        }

  @classes ["read", "write", "execute", "external"]
  @decisions ["allow", "ask", "deny"]
  # The kernel's longest list.
  @max_tools 256
  @intent_description "Short intent for this call (optional)."

  @doc """
  The tool input schema as the model sees it: every object schema gains the
  optional string `i` intent field. The stored tool descriptor is unchanged;
  call arguments are stripped of the intent before verification and execution.
  """
  @spec intent_schema(map()) :: map()
  def intent_schema(%{} = schema) do
    properties =
      case Map.get(schema, "properties") do
        properties when is_map(properties) -> properties
        _other -> %{}
      end

    properties =
      Map.put_new(properties, "i", %{"type" => "string", "description" => @intent_description})

    schema
    |> Map.put_new("type", "object")
    |> Map.put("properties", properties)
  end

  def intent_schema(_schema) do
    %{
      "type" => "object",
      "properties" => %{"i" => %{"type" => "string", "description" => @intent_description}}
    }
  end

  @doc "The rendered schema of `tool` (or of a schema map) with the intent field."
  @spec schema(tool() | map()) :: map()
  def schema(%{schema: schema}), do: intent_schema(schema)
  def schema(schema) when is_map(schema), do: intent_schema(schema)

  @doc "The configured tool list, else the built-in one."
  @spec default() :: [tool()]
  def default do
    Application.get_env(:cosmo_host, :agent_tools) ||
      Builtin.tools() ++
        CosmoHost.Agent.Tools.Memory.tools() ++
        CosmoHost.Agent.Tools.Delegate.tools() ++
        CosmoHost.Agent.Tools.Superpose.tools() ++
        CosmoHost.Agent.Tools.SessionSearch.tools() ++
        CosmoHost.Agent.Tools.History.tools() ++
        CosmoHost.Agent.Tools.Plan.tools() ++
        CosmoHost.Agent.Tools.Ask.tools() ++
        CosmoHost.Agent.Tools.Workspace.tools() ++
        CosmoHost.Agent.Tools.Shell.tools() ++
        CosmoHost.Agent.Tools.Bridge.tools()
  end

  @doc """
  Check every tool and that no two share a name. Unless verification is off,
  the verifier loads each descriptor; under `:record` a refusal is only logged.
  """
  @spec validate(term()) :: {:ok, [tool()]} | {:error, term()}
  def validate(tools) when is_list(tools) and length(tools) <= @max_tools do
    case Enum.reject(tools, &valid?/1) do
      [] ->
        if unique_names?(tools),
          do: verify(tools, Verifier.mode()),
          else: {:error, :duplicate_tool_name}

      [invalid | _] ->
        {:error, {:invalid_tool, invalid}}
    end
  end

  def validate(_tools), do: {:error, :invalid_tools}

  defp verify(tools, :off), do: {:ok, tools}

  defp verify(tools, mode) do
    refused =
      Enum.find_value(tools, fn tool ->
        case Verifier.tool_load(tool) do
          %{verdict: :failed, reason: reason} -> {tool, reason}
          _ -> nil
        end
      end)

    case refused do
      nil ->
        {:ok, tools}

      {tool, _reason} when mode == :enforce ->
        {:error, {:invalid_tool, tool}}

      {tool, reason} ->
        Logger.warning("agent tool #{tool.name} fails verification: #{reason}")
        {:ok, tools}
    end
  end

  @doc "The tool of that name or alias, or nil."
  @spec lookup([tool()], String.t()) :: tool() | nil
  def lookup(tools, name) do
    Enum.find(tools, &(&1.name == name)) ||
      Enum.find(tools, &(name in List.wrap(&1[:aliases])))
  end

  @doc """
  Prepend the per-model rule aliases to the tools' own aliases list. The first
  alias is the name the catalog renders; canonical names still resolve.
  """
  @spec apply_aliases([tool()], %{String.t() => String.t()}) :: [tool()]
  def apply_aliases(tools, aliases) when is_map(aliases) do
    Enum.map(tools, fn tool ->
      case Map.get(aliases, tool.name) do
        name when is_binary(name) and name != "" ->
          own = tool |> Map.get(:aliases, []) |> List.wrap()
          if name in own, do: tool, else: Map.put(tool, :aliases, [name | own])

        _ ->
          tool
      end
    end)
  end

  defp unique_names?(tools) do
    names = Enum.flat_map(tools, fn tool -> [tool.name | List.wrap(tool[:aliases])] end)
    length(Enum.uniq(names)) == length(names)
  end

  @doc """
  Run one call. Meant to be the body of a supervised task: the work runs in a
  linked child, which is stopped when it passes `timeout_ms` or when `owner`
  (the session) dies, so no call outlives the session that asked for it.

  Arguments that were cut (`"_truncated"`, see `Frame.cap_args/1`) are refused
  for every tool but a read: nothing is written or run on part of a request.
  """
  @spec run(tool(), map(), context(), pid()) :: {boolean(), binary()}
  def run(%{class: class}, %{"_truncated" => true}, _context, _owner) when class != "read",
    do: {false, "refused: the arguments were too large and were cut; nothing was done"}

  def run(tool, args, context, owner) do
    args = Map.delete(args, "_truncated")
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

  defp valid?(
         %{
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
         } = tool
       ) do
    is_binary(name) and name != "" and Frame.name(name, "") == name and
      class in @classes and decision in @decisions and is_boolean(interruptible) and
      is_boolean(ends_turn) and is_list(required) and Enum.all?(required, &is_binary/1) and
      is_binary(description) and is_map(schema) and is_integer(timeout_ms) and timeout_ms > 0 and
      is_function(run, 2) and aliases?(tool)
  end

  defp valid?(_tool), do: false

  defp aliases?(tool) do
    case Map.get(tool, :aliases, []) do
      aliases when is_list(aliases) ->
        Enum.all?(aliases, fn alias_name ->
          is_binary(alias_name) and alias_name != "" and
            Frame.name(alias_name, "") == alias_name
        end)

      _other ->
        false
    end
  end
end
