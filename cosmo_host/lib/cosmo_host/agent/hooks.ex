defmodule CosmoHost.Agent.Hooks do
  @moduledoc """
  The composition of `CosmoHost.Agent.Hook` guards, in order: the first deny
  wins, any ask asks, and each rewrite is what the next guard sees. The list is
  the `:agent_hooks` application env, `default_guards/0` when it is not set.

  Observers are a separate list (`:agent_observers` or a session's `:observers`):
  they are told about hook points and results, but their return values are
  ignored and their crashes logged, so they can never weaken a policy verdict.
  """

  alias CosmoHost.Agent.{Frame, Guards, Hook}

  require Logger

  @points [
    {"before_model", :before_model, 1},
    {"before_tool", :before_tool, 2},
    {"stop", :stop, 1}
  ]

  # What an `after_tool` rewrite may change. A rewritten content is still
  # capped and masked by the session; status/why/ok describe the outcome.
  @result_fields [:content, :status, :why, :ok]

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

  @doc "The configured observer modules (fail-open, never policy guards)."
  @spec observers() :: [module()]
  def observers, do: Application.get_env(:cosmo_host, :agent_observers, [])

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

  @spec before_model([module()], Hook.context(), [module()]) :: :cont | {:stop, String.t()}
  def before_model(hooks, context, observers \\ []) do
    verdict =
      Enum.find_value(hooks, :cont, fn hook ->
        with true <- exports?(hook, :before_model, 1),
             {:ok, {:stop, reason}} when is_binary(reason) <-
               guarded(hook, fn -> hook.before_model(context) end) do
          {:stop, reason}
        else
          other -> ignored(hook, :before_model, other)
        end
      end)

    notify(observers, :before_model, [context], context)
    verdict
  end

  @spec before_tool([module()], Hook.call(), Hook.context(), [module()]) ::
          {:allow, map()} | {:ask, String.t(), map()} | {:deny, String.t()}
  def before_tool(hooks, call, context, observers \\ []) do
    verdict =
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

    notify(observers, :before_tool, [call, context], context)
    verdict
  end

  @doc "The first guard not yet in `context.nudged` that wants the turn to go on."
  @spec stop([module()], Hook.context(), [module()]) ::
          :cont | {:continue, String.t(), String.t()}
  def stop(hooks, context, observers \\ []) do
    verdict =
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

    notify(observers, :stop, [context], context)
    verdict
  end

  @doc """
  Compose `after_tool` guard rewrites in order, then notify observers. Allowed
  rewrite fields are `:content`, `:status`, `:why` and `:ok`; guard crashes and
  malformed verdicts are logged and ignored. Observers cannot rewrite results.
  """
  @spec after_tool([module()], Hook.result(), Hook.context(), [module()]) :: Hook.result()
  def after_tool(hooks, result, context, observers \\ []) do
    rewritten =
      Enum.reduce(hooks, result, fn hook, result ->
        if exports?(hook, :after_tool, 2) do
          case guarded(hook, fn -> hook.after_tool(result, context) end) do
            {:ok, :cont} ->
              result

            {:ok, {:rewrite, updates}} when is_map(updates) ->
              apply_rewrite(hook, result, updates)

            other ->
              ignored(hook, :after_tool, other)
              result
          end
        else
          result
        end
      end)

    notify(observers, :after_tool, [rewritten, context], context)
    rewritten
  end

  @doc "Run `before_turn` guards; the first `{:stop, reason}` stops the turn."
  @spec before_turn([module()], Hook.context(), [module()]) :: :cont | {:stop, String.t()}
  def before_turn(hooks, context, observers \\ []) do
    verdict =
      Enum.find_value(hooks, :cont, fn hook ->
        if exports?(hook, :before_turn, 1) do
          case guarded(hook, fn -> hook.before_turn(context) end) do
            {:ok, :cont} -> nil
            {:ok, {:stop, reason}} when is_binary(reason) -> {:stop, reason}
            other -> ignored(hook, :before_turn, other)
          end
        end
      end)

    notify(observers, :before_turn, [context], context)
    verdict
  end

  @doc """
  Run `after_turn` guards; field-wise `{:rewrite, updates}` merges into the
  outcome map. Observers are notified but never decide.
  """
  @spec after_turn([module()], Hook.context(), map(), [module()]) :: map()
  def after_turn(hooks, context, outcome \\ %{}, observers \\ []) do
    rewritten =
      Enum.reduce(hooks, outcome, fn hook, outcome ->
        if exports?(hook, :after_turn, 2) do
          case guarded(hook, fn -> hook.after_turn(context, outcome) end) do
            {:ok, :cont} ->
              outcome

            {:ok, {:rewrite, updates}} when is_map(updates) ->
              Map.merge(outcome, updates)

            other ->
              ignored(hook, :after_turn, other)
              outcome
          end
        else
          outcome
        end
      end)

    notify(observers, :after_turn, [context, rewritten], context)
    rewritten
  end

  @doc """
  Run `on_session_start` guards and observers, returning the merged metadata
  updates (empty when none). Failures are logged and ignored.
  """
  @spec on_session_start([module()], Hook.context(), [module()]) :: map()
  def on_session_start(hooks, context, observers \\ []) do
    updates =
      Enum.reduce(hooks, %{}, fn hook, updates ->
        if exports?(hook, :on_session_start, 1) do
          case guarded(hook, fn -> hook.on_session_start(context) end) do
            {:ok, :cont} ->
              updates

            {:ok, {:rewrite, more}} when is_map(more) ->
              Map.merge(updates, more)

            other ->
              ignored(hook, :on_session_start, other)
              updates
          end
        else
          updates
        end
      end)

    notify(observers, :on_session_start, [context], context)
    updates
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

  defp apply_rewrite(hook, result, updates) do
    Enum.reduce(updates, result, fn {key, value}, acc ->
      if key in @result_fields or (is_binary(key) and atom_key(key) in @result_fields) do
        Map.put(acc, atom_key(key), value)
      else
        Logger.error(
          "agent guard #{inspect(hook)} after_tool rewrite field ignored: #{inspect(key)}"
        )

        acc
      end
    end)
  end

  defp atom_key(key) when is_atom(key), do: key

  defp atom_key(key) when is_binary(key) do
    case key do
      "content" -> :content
      "status" -> :status
      "why" -> :why
      "ok" -> :ok
      _other -> nil
    end
  end

  defp atom_key(_key), do: nil

  defp notify(observers, point, args, context) do
    Enum.each(List.wrap(observers), fn observer ->
      value =
        try do
          cond do
            exports?(observer, point, length(args)) ->
              apply(observer, point, args)

            exports?(observer, :observe, 2) ->
              observer.observe(point, %{args: args, context: context})

            true ->
              :skip
          end
        catch
          kind, reason ->
            Logger.warning(
              "agent observer #{inspect(observer)} #{point} failed (ignored): " <>
                Exception.format(kind, reason, __STACKTRACE__)
            )

            :error
        end

      _ = value
      :ok
    end)
  end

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
