defmodule CosmoHost.Agent.Hooks do
  @moduledoc """
  The composition of `CosmoHost.Agent.Hook` guards, in order: the first deny
  wins, any ask asks, and each rewrite is what the next guard sees. The list is
  the `:agent_hooks` application env, `default_guards/0` when it is not set.
  """

  alias CosmoHost.Agent.{Frame, Guards, Hook}

  require Logger

  @points [
    {"before_model", :before_model, 1},
    {"before_tool", :before_tool, 2},
    {"stop", :stop, 1}
  ]

  @spec default_guards() :: [module()]
  def default_guards do
    [
      Guards.PlanMode,
      Guards.Policy,
      Guards.Stall,
      Guards.Budget,
      Guards.Verify,
      Guards.PlanOpen,
      Guards.OwedJobs,
      Guards.OwedSubagents
    ]
  end

  @spec configured() :: [module()]
  def configured, do: Application.get_env(:cosmo_host, :agent_hooks, default_guards())

  @doc "The kernel hook points the guards need. A guard that cannot be loaded needs `before_tool`."
  @spec points([module()]) :: [String.t()]
  def points(hooks) do
    for {point, function, arity} <- @points,
        Enum.any?(hooks, fn hook ->
          exports?(hook, function, arity) or
            (function == :before_tool and not Code.ensure_loaded?(hook))
        end),
        do: point
  end

  @spec before_model([module()], Hook.context()) :: :cont | {:stop, String.t()}
  def before_model(hooks, context) do
    Enum.find_value(hooks, :cont, fn hook ->
      with true <- exports?(hook, :before_model, 1),
           {:ok, {:stop, reason}} when is_binary(reason) <-
             guarded(hook, fn -> hook.before_model(context) end) do
        {:stop, reason}
      else
        other -> ignored(hook, :before_model, other)
      end
    end)
  end

  @spec before_tool([module()], Hook.call(), Hook.context()) ::
          {:allow, map()} | {:ask, String.t(), map()} | {:deny, String.t()}
  def before_tool(hooks, call, context) do
    hooks
    |> Enum.reduce_while({call, nil}, fn hook, {call, ask} ->
      case tool_verdict(hook, call, context) do
        :cont -> {:cont, {call, ask}}
        {:rewrite, args} -> {:cont, {%{call | args: Frame.cap_args(args)}, ask}}
        {:ask, reason} -> {:cont, {call, ask || reason}}
        {:deny, reason} -> {:halt, {:deny, reason}}
      end
    end)
    |> case do
      {:deny, reason} -> {:deny, reason}
      {call, nil} -> {:allow, call.args}
      {call, reason} -> {:ask, reason, call.args}
    end
  end

  @doc "The first guard not yet in `context.nudged` that wants the turn to go on."
  @spec stop([module()], Hook.context()) :: :cont | {:continue, String.t(), String.t()}
  def stop(hooks, context) do
    Enum.find_value(hooks, :cont, fn hook ->
      name = inspect(hook)

      with false <- MapSet.member?(context.nudged, name),
           true <- exports?(hook, :stop, 1),
           {:ok, {:continue, note}} when is_binary(note) and note != "" <-
             guarded(hook, fn -> hook.stop(context) end) do
        {:continue, note, name}
      else
        other -> ignored(hook, :stop, other)
      end
    end)
  end

  # A verdict of the wrong shape must not switch a guard off unnoticed.
  defp ignored(hook, function, {:ok, verdict}) when verdict != :cont do
    Logger.error(
      "agent guard #{inspect(hook)} #{function} verdict ignored: " <>
        inspect(verdict, limit: 5, printable_limit: 200)
    )

    nil
  end

  defp ignored(_hook, _function, _skipped), do: nil

  defp tool_verdict(hook, call, context) do
    cond do
      not Code.ensure_loaded?(hook) ->
        {:deny, "the guard #{inspect(hook)} is not available"}

      not function_exported?(hook, :before_tool, 2) ->
        :cont

      true ->
        case guarded(hook, fn -> hook.before_tool(call, context) end) do
          {:ok, :cont} ->
            :cont

          {:ok, {:rewrite, args}} when is_map(args) ->
            {:rewrite, args}

          {:ok, {verdict, reason}} when verdict in [:ask, :deny] and is_binary(reason) ->
            {verdict, reason}

          _ ->
            {:deny, "the guard #{inspect(hook)} failed"}
        end
    end
  end

  defp exports?(hook, function, arity),
    do: Code.ensure_loaded?(hook) and function_exported?(hook, function, arity)

  defp guarded(hook, call) do
    {:ok, call.()}
  catch
    kind, reason ->
      Logger.error(
        "agent guard #{inspect(hook)} crashed: " <>
          Exception.format(kind, reason, __STACKTRACE__)
      )

      :error
  end
end
