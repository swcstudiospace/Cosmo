defmodule CosmoHost.Agent.Planning do
  @moduledoc """
  Ultrathink planning of an operator input before its turn starts.

  Planning runs the client-answered loop of the Ultrathink connection:
  `ultrathink_plan`, then each pending prompt is shown, answered by the host
  model and stored with `ultrathink_answer`, until the plan is ready and read
  with `ultrathink_result`. Nothing but the connection's admitted tools is used.

  The model is asked through the session's provider with requests marked
  `purpose: :planning`: the prompt's own system and user text, no tools, the
  reply taken as it is; at most three at once.

  `plan/3` blocks and receives the provider's replies, so call it from a
  process of its own. It is bounded by `:agent_planning_timeout_ms` (default 15
  minutes) and `:agent_planning_max_prompts` (default 60 model requests); when a
  bound ends it, an accepted uplift is returned as `:partial`, labelled as
  incomplete planning. `:max_tokens` bounds it the same way, and a prompt whose
  estimated size no longer fits it is not sent.
  """

  alias CosmoHost.Agent.Provider
  alias CosmoHost.Connections.Ultrathink

  @timeout_ms 15 * 60 * 1_000
  @max_prompts 60
  @concurrency 3
  # How long a request refused for capacity waits before it is made again.
  @retry_ms 5_000
  # Rounds in a row without one accepted answer before planning gives up.
  @idle_rounds 2

  @hash ~r/(?<![\w\/&#=?])#[A-Za-z][A-Za-z0-9_-]*/
  @command ~r/\A\s*\/ultrathink(?![\w-])/

  @doc "Whether an input asks for planning: a `#word`, or a leading `/ultrathink`."
  @spec needed?(String.t()) :: boolean()
  def needed?(content) when is_binary(content),
    do: Regex.match?(@hash, content) or Regex.match?(@command, content)

  @doc """
  Plan `content`. Options: `:session_id` and `:turn` (they label the model
  requests), `:timeout_ms`, `:max_prompts`, `:max_tokens` (no request is made
  once the replies have used that many), `:on_usage` (given the usage record of
  every reply), `:retry_ms` and `:ultrathink` (the connection module).
  """
  @spec plan(String.t(), module(), keyword()) ::
          {:ok, :planned | :partial, String.t()} | {:error, term()}
  def plan(content, provider, opts \\ []) when is_binary(content) do
    timeout =
      opts[:timeout_ms] ||
        Application.get_env(:cosmo_host, :agent_planning_timeout_ms, @timeout_ms)

    config = %{
      content: content,
      provider: provider,
      ultrathink: opts[:ultrathink] || Ultrathink,
      session_id: opts[:session_id] || "planning",
      turn: opts[:turn] || 0,
      retry_ms: opts[:retry_ms] || @retry_ms,
      deadline: now() + timeout,
      max_prompts:
        opts[:max_prompts] ||
          Application.get_env(:cosmo_host, :agent_planning_max_prompts, @max_prompts),
      max_tokens: opts[:max_tokens],
      on_usage: opts[:on_usage] || fn _used -> :ok end,
      plan_id: nil
    }

    acc = %{used: 0, tokens: 0, accepted: 0, idle: 0, uplift: nil}

    case call(config, "ultrathink_plan", %{"prompt" => content}) do
      {:ok, %{"sessionId" => id} = reply} when is_binary(id) ->
        advance(reply, %{config | plan_id: id}, acc)

      {:ok, _other} ->
        {:error, "ultrathink_plan: no session id in the reply"}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # ------------------------------------------------------------------
  # The loop

  defp advance(%{"status" => "planned"}, config, acc) do
    case call(config, "ultrathink_result", %{"sessionId" => config.plan_id}) do
      {:ok, %{"status" => "planned", "text" => text}} when is_binary(text) and text != "" ->
        {:ok, :planned, text}

      {:ok, _other} ->
        {:error, "ultrathink_result: no finished plan"}

      {:error, :timeout} ->
        partial(acc, :timeout)

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp advance(%{"status" => "needs-model"} = reply, config, acc) do
    with {:ok, keys} <- pending_keys(reply, config),
         {:done, answered} <- round_of(config, keys, %{}, acc) do
      idle = if answered.accepted > acc.accepted, do: 0, else: acc.idle + 1

      if idle >= @idle_rounds do
        partial(answered, :no_accepted_answer)
      else
        replan(config, %{answered | idle: idle})
      end
    else
      {:bounded, why, answered} -> partial(answered, why)
      {:error, :timeout} -> partial(acc, :timeout)
      {:error, reason} -> {:error, reason}
    end
  end

  defp advance(%{"status" => status}, _config, _acc),
    do: {:error, "ultrathink planning ended with status #{status}"}

  defp advance(_reply, _config, _acc), do: {:error, "ultrathink_plan: unexpected reply"}

  defp replan(config, acc) do
    arguments = %{"prompt" => config.content, "sessionId" => config.plan_id}

    case call(config, "ultrathink_plan", arguments) do
      {:ok, reply} -> advance(reply, config, acc)
      {:error, :timeout} -> partial(acc, :timeout)
      {:error, reason} -> {:error, reason}
    end
  end

  defp pending_keys(%{"pending" => [_ | _] = pending}, _config), do: {:ok, keys(pending)}

  defp pending_keys(_reply, config) do
    case call(config, "ultrathink_pending", %{"sessionId" => config.plan_id}) do
      {:ok, %{"pending" => pending}} when is_list(pending) -> {:ok, keys(pending)}
      {:ok, _other} -> {:error, "ultrathink_pending: unexpected reply"}
      {:error, reason} -> {:error, reason}
    end
  end

  defp keys(pending), do: for(%{"key" => key} <- pending, is_binary(key), do: key)

  # One round: every key of `queue` is shown, answered by the model and
  # stored, with at most `@concurrency` model requests in `flight`.
  defp round_of(_config, [], flight, acc) when map_size(flight) == 0, do: {:done, acc}

  defp round_of(config, queue, flight, acc) do
    cond do
      remaining(config) == 0 ->
        stop(flight)
        {:bounded, :timeout, acc}

      queue != [] and map_size(flight) < @concurrency and acc.used < config.max_prompts and
          affordable?(config, acc) ->
        ask(config, queue, flight, acc)

      map_size(flight) == 0 ->
        why = if affordable?(config, acc), do: :max_prompts, else: :max_tokens
        {:bounded, why, acc}

      true ->
        await(config, queue, flight, acc)
    end
  end

  defp affordable?(%{max_tokens: nil}, _acc), do: true
  defp affordable?(%{max_tokens: max}, acc), do: acc.tokens < max

  defp ask(config, [key | queue], flight, acc) do
    arguments = %{"sessionId" => config.plan_id, "key" => key}

    case call(config, "ultrathink_show", arguments) do
      {:ok, %{"system" => system, "user" => user} = shown}
      when is_binary(system) and is_binary(user) ->
        cond do
          fits?(config, byte_size(system) + byte_size(user), flight, acc) ->
            request(config, key, shown, queue, flight, acc)

          map_size(flight) == 0 ->
            {:bounded, :max_tokens, acc}

          true ->
            await(config, [key | queue], flight, acc)
        end

      {:error, :timeout} ->
        stop(flight)
        {:bounded, :timeout, acc}

      # A prompt that cannot be shown stays pending for the next round.
      _other ->
        round_of(config, queue, flight, acc)
    end
  end

  # Whether a prompt, with those in flight, is within what is left of the budget,
  # at the four bytes a token of `Provider.usage_record/3`.
  defp fits?(%{max_tokens: nil}, _bytes, _flight, _acc), do: true

  defp fits?(%{max_tokens: max}, bytes, flight, acc) do
    pending = Enum.reduce(flight, bytes, fn {_ref, entry}, sum -> sum + entry.bytes end)
    acc.tokens + div(pending, 4) <= max
  end

  defp request(config, key, %{"system" => system, "user" => user} = shown, queue, flight, acc) do
    ref = make_ref()

    request = %{
      purpose: :planning,
      system: system,
      user: user,
      session_id: config.session_id,
      turn: config.turn,
      messages: [],
      tools: [],
      nudge: false
    }

    bytes = byte_size(system) + byte_size(user)
    entry = %{key: key, stage: shown["stage"], bytes: bytes, pid: nil, monitor: nil}

    case config.provider.request(request, self(), ref) do
      :ok ->
        round_of(config, queue, Map.put(flight, ref, entry), %{acc | used: acc.used + 1})

      {:started, pid} ->
        entry = %{entry | pid: pid, monitor: Process.monitor(pid)}
        round_of(config, queue, Map.put(flight, ref, entry), %{acc | used: acc.used + 1})

      {:error, {:capacity, _}} ->
        queue = [key | queue]

        if map_size(flight) == 0 do
          back_off(config)
          round_of(config, queue, flight, acc)
        else
          await(config, queue, flight, acc)
        end

      {:error, _reason} ->
        round_of(config, queue, flight, %{acc | used: acc.used + 1})
    end
  end

  defp await(config, queue, flight, acc) do
    receive do
      {:agent_model, ref, result} when is_map_key(flight, ref) ->
        {entry, flight} = Map.pop(flight, ref)
        if entry.monitor, do: Process.demonitor(entry.monitor, [:flush])
        replied(config, entry, result, queue, flight, spend(config, entry, result, acc))

      {:DOWN, monitor, :process, pid, _reason} ->
        case Enum.find(flight, fn {_ref, entry} -> entry.monitor == monitor end) do
          {ref, %{pid: ^pid}} -> round_of(config, queue, Map.delete(flight, ref), acc)
          nil -> await(config, queue, flight, acc)
        end
    after
      remaining(config) ->
        stop(flight)
        {:bounded, :timeout, acc}
    end
  end

  defp spend(config, entry, {:ok, response}, acc) do
    text = response[:text]
    reply_bytes = if is_binary(text), do: byte_size(text), else: 0
    used = Provider.usage_record(response, entry.bytes, reply_bytes)
    config.on_usage.(used)
    %{acc | tokens: acc.tokens + used["input"] + used["output"]}
  end

  defp spend(_config, _entry, _failed, acc), do: acc

  defp replied(config, entry, {:ok, %{text: text}}, queue, flight, acc)
       when is_binary(text) and text != "" do
    arguments = %{"sessionId" => config.plan_id, "key" => entry.key, "answer" => text}

    case call(config, "ultrathink_answer", arguments) do
      {:ok, _accepted} ->
        uplift = if entry.stage == "uplift", do: text, else: acc.uplift
        round_of(config, queue, flight, %{acc | accepted: acc.accepted + 1, uplift: uplift})

      {:error, :timeout} ->
        stop(flight)
        {:bounded, :timeout, acc}

      # Rejected: the prompt stays pending for the next round.
      {:error, _reason} ->
        round_of(config, queue, flight, acc)
    end
  end

  defp replied(config, entry, {:error, {:capacity, _}}, queue, flight, acc) do
    back_off(config)
    round_of(config, [entry.key | queue], flight, %{acc | used: acc.used - 1})
  end

  defp replied(config, _entry, _failed, queue, flight, acc),
    do: round_of(config, queue, flight, acc)

  defp stop(flight) do
    Enum.each(flight, fn
      {_ref, %{pid: nil}} ->
        :ok

      {_ref, %{pid: pid, monitor: monitor}} ->
        Process.demonitor(monitor, [:flush])
        # Asked, not killed, so that it can cancel its dispatch.
        send(pid, :agent_cancel)
    end)
  end

  defp partial(%{uplift: nil}, why), do: {:error, "planning not finished: #{describe(why)}"}

  defp partial(%{uplift: uplift}, why) do
    text =
      "INCOMPLETE PLANNING (#{describe(why)}). This is not a finished plan: only the " <>
        "uplifted request below was accepted.\n\n" <> uplift

    {:ok, :partial, text}
  end

  defp describe(:timeout), do: "the time limit was reached"
  defp describe(:max_prompts), do: "the model request limit was reached"
  defp describe(:max_tokens), do: "the token budget was reached"
  defp describe(:no_accepted_answer), do: "no model answer was accepted"

  # A connection call runs beside the caller, so the deadline holds during it.
  defp call(config, name, arguments) do
    task = Task.async(fn -> config.ultrathink.call_tool_full(name, arguments) end)

    case Task.yield(task, remaining(config)) || Task.shutdown(task, :brutal_kill) do
      {:ok, result} -> result
      _ -> {:error, :timeout}
    end
  end

  defp back_off(config) do
    Process.sleep(min(config.retry_ms, remaining(config)))
  end

  defp remaining(config), do: max(config.deadline - now(), 0)

  defp now, do: System.monotonic_time(:millisecond)
end
