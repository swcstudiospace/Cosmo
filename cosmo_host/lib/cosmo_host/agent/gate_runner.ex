defmodule CosmoHost.Agent.GateRunner do
  @moduledoc """
  Bounded autonomous quality-gate driver (P1-4).

  Gates are shell commands run in the session's workspace jail through
  `CosmoHost.Agent.Jobs` (never raw shell). A run is evaluated after a settled
  turn, or explicitly through `run/2` / `Agent.run_gates/2`. Results are
  remembered per session in `CosmoHost.Agent.Scheduler.Store`:

    * a re-run is suppressed when the workspace state hash is unchanged;
    * an attempt that fails within budget submits one continuation reminder;
    * attempts, elapsed time and token/byte usage are bounded; reaching a limit
      yields `blocked` with `passed: false`, never a pass;
    * pass stops the driver.

  `:agent_gates` configures the commands (a list of command strings or maps, or
  a map of session id to such a list); `:agent_gate_runner` may replace the
  jail runner with a function `(command, context -> result)` for tests.
  """

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Jobs, Journal, Workspace}
  alias CosmoHost.Agent.Scheduler.Store

  require Logger

  @collection "gates"
  @default_max_attempts 3
  @default_max_ms 300_000
  @default_gate_timeout_ms 120_000
  @max_output 4_000
  @max_reminder_output 1_200
  @max_workspace_files 100_000

  @type result_map :: %{String.t() => term()}

  @doc "Whether at least one gate is configured for `session_id`."
  @spec configured?(String.t(), keyword()) :: boolean()
  def configured?(session_id, opts \\ []), do: resolve_gates(session_id, opts) != []

  @doc "The normalized gate list for `session_id`."
  @spec gates(String.t(), keyword()) :: [map()]
  def gates(session_id, opts \\ []), do: resolve_gates(session_id, opts)

  @doc """
  Run the bounded gate evaluation for `session_id`. Options: `:gates`,
  `:workspace`, `:runner`, `:max_attempts`, `:max_ms`, `:max_tokens`,
  `:continue` (submit a continuation reminder on a failed attempt within
  budget), `:fresh` (ignore stored attempts), `:store`, `:journal`.
  """
  @spec run(String.t(), keyword()) :: result_map()
  def run(session_id, opts \\ []) do
    result =
      :global.trans(
        {{__MODULE__, session_id}, self()},
        fn -> evaluate(session_id, opts) end,
        [node()]
      )

    result = if is_map(result), do: result, else: evaluate(session_id, opts)

    if opts[:continue] == true and result["status"] == "failed" do
      continued? = submit_reminder(session_id, result)
      Map.put(result, "continued", continued?)
    else
      result
    end
  end

  @doc "`run/2` with `continue: true`, for after a settled turn."
  @spec after_turn(String.t(), keyword()) :: result_map()
  def after_turn(session_id, opts \\ []), do: run(session_id, Keyword.put(opts, :continue, true))

  @doc "The last recorded gate state of `session_id`."
  @spec status(String.t()) :: {:ok, map()} | {:error, :not_found}
  def status(session_id) do
    case load_state(session_id, Store.default()) do
      %{} = state ->
        {:ok,
         %{
           "session_id" => session_id,
           "status" => state["last_status"],
           "passed" => state["last_passed"] == true,
           "attempts" => state["attempts"] || 0,
           "tokens" => state["tokens"] || 0,
           "elapsed_ms" => state["elapsed_ms"] || 0,
           "workspace_hash" => state["last_hash"],
           "reason" => state["last_reason"],
           "budget_exhausted" => state["budget_exhausted"] == true,
           "updated_at" => state["updated_at"]
         }}

      nil ->
        {:error, :not_found}
    end
  end

  @doc "Forget the recorded gate state of `session_id`."
  @spec reset(String.t()) :: :ok
  def reset(session_id) do
    _ = Store.delete(Store.default(), @collection, session_id)
    :ok
  end

  # ------------------------------------------------------------------
  # Evaluation

  defp evaluate(session_id, opts) do
    gates = resolve_gates(session_id, opts)
    budgets = budgets(opts)

    if gates == [] do
      result(
        session_id,
        "passed",
        true,
        0,
        budgets.max_attempts,
        "no gates configured",
        nil,
        [],
        false
      )
    else
      root = workspace_root(session_id, opts)

      if not is_binary(root) or not File.dir?(root) do
        result(
          session_id,
          "blocked",
          false,
          0,
          budgets.max_attempts,
          "no workspace is configured",
          nil,
          [],
          true
        )
      else
        hash = workspace_hash(root)

        with_state(session_id, opts, fn state ->
          evaluate_with_state(session_id, gates, budgets, root, hash, state, opts)
        end)
      end
    end
  end

  defp evaluate_with_state(session_id, gates, budgets, root, hash, state, opts) do
    attempts_used = state["attempts"] || 0
    elapsed_used = state["elapsed_ms"] || 0
    tokens_used = state["tokens"] || 0

    cond do
      opts[:fresh] != true and suppressible?(state, hash) and opts[:force] != true ->
        status =
          if state["last_passed"] == true, do: "passed", else: state["last_status"] || "failed"

        Map.merge(
          result(
            session_id,
            "suppressed",
            state["last_passed"] == true,
            attempts_used,
            budgets.max_attempts,
            "workspace unchanged since the last gate run",
            hash,
            state["last_results"] || [],
            false
          ),
          %{"previous_status" => status}
        )

      budget_exhausted?(attempts_used, elapsed_used, tokens_used, budgets) ->
        reason = budget_reason(attempts_used, elapsed_used, tokens_used, budgets)

        save_terminal(session_id, opts, state, %{
          "last_status" => "blocked",
          "last_passed" => false,
          "last_reason" => reason,
          "budget_exhausted" => true
        })

        result(
          session_id,
          "blocked",
          false,
          attempts_used,
          budgets.max_attempts,
          reason,
          hash,
          state["last_results"] || [],
          true
        )

      true ->
        attempt = attempts_used + 1
        runner = runner(opts)
        started = System.monotonic_time(:millisecond)

        {gate_results, spent_tokens} =
          Enum.map_reduce(gates, 0, fn gate, tokens ->
            ctx = %{
              workspace: root,
              session_id: session_id,
              timeout_ms: gate.timeout_ms,
              attempt: attempt
            }

            raw = call_runner(runner, gate.command, ctx)
            {passed, output, gate_tokens} = normalize_gate_result(raw)

            gate_result = %{
              "name" => gate.name,
              "command" => gate.command,
              "passed" => passed,
              "status" => if(passed, do: "passed", else: "failed"),
              "output" => clip(output, @max_output),
              "tokens" => gate_tokens
            }

            {gate_result, tokens + gate_tokens}
          end)

        duration = max(System.monotonic_time(:millisecond) - started, 0)
        attempts = attempt
        elapsed = elapsed_used + duration
        tokens = tokens_used + spent_tokens + extra_tokens(opts)
        all_passed? = Enum.all?(gate_results, & &1["passed"])
        time_exhausted? = budgets.max_ms != nil and elapsed >= budgets.max_ms
        tokens_exhausted? = budgets.max_tokens != nil and tokens >= budgets.max_tokens

        cond do
          all_passed? and not time_exhausted? and not tokens_exhausted? ->
            save_terminal(session_id, opts, state, %{
              "attempts" => attempts,
              "tokens" => tokens,
              "elapsed_ms" => elapsed,
              "last_hash" => hash,
              "last_status" => "passed",
              "last_passed" => true,
              "last_results" => gate_results,
              "last_reason" => nil,
              "budget_exhausted" => false
            })

            result(
              session_id,
              "passed",
              true,
              attempts,
              budgets.max_attempts,
              nil,
              hash,
              gate_results,
              false
            )

          true ->
            final_reason =
              cond do
                all_passed? and time_exhausted? -> "gate time budget exhausted"
                all_passed? and tokens_exhausted? -> "gate token budget exhausted"
                attempts >= budgets.max_attempts -> "gate attempt budget exhausted"
                time_exhausted? -> "gate time budget exhausted"
                tokens_exhausted? -> "gate token budget exhausted"
                true -> "gates failed"
              end

            blocked? =
              not all_passed? and
                (attempts >= budgets.max_attempts or time_exhausted? or tokens_exhausted?)

            blocked? = blocked? or (all_passed? and (time_exhausted? or tokens_exhausted?))
            status = if blocked?, do: "blocked", else: "failed"

            save_terminal(session_id, opts, state, %{
              "attempts" => attempts,
              "tokens" => tokens,
              "elapsed_ms" => elapsed,
              "last_hash" => hash,
              "last_status" => status,
              "last_passed" => false,
              "last_results" => gate_results,
              "last_reason" => final_reason,
              "budget_exhausted" => blocked?
            })

            result(
              session_id,
              status,
              false,
              attempts,
              budgets.max_attempts,
              final_reason,
              hash,
              gate_results,
              blocked?
            )
        end
    end
  end

  defp with_state(session_id, opts, fun) do
    state =
      if opts[:fresh] == true,
        do: %{},
        else: load_state(session_id, store(opts)) || %{}

    fun.(state)
  end

  defp save_terminal(session_id, opts, previous, updates) do
    record =
      previous
      |> Map.put_new("id", session_id)
      |> Map.put_new("session_id", session_id)
      |> Map.merge(updates)
      |> Map.put("id", session_id)
      |> Map.put("session_id", session_id)
      |> Map.put("updated_at", iso())

    case store(opts).put(@collection, session_id, record) do
      :ok ->
        :ok

      {:error, reason} ->
        Logger.warning("agent gates: state of #{session_id} not stored: #{inspect(reason)}")
        :ok
    end
  end

  defp load_state(session_id, store) do
    case store.all(@collection) do
      {:ok, records} ->
        Enum.find(records, &(&1["id"] == session_id or &1["session_id"] == session_id))

      {:error, _reason} ->
        nil
    end
  rescue
    _error -> nil
  catch
    _, _ -> nil
  end

  defp store(opts), do: opts[:store] || Store.default()

  defp suppressible?(state, hash) do
    is_binary(hash) and state["last_hash"] == hash and is_binary(state["last_status"]) and
      state["last_status"] in ["passed", "failed", "blocked"]
  end

  defp budget_exhausted?(attempts, elapsed, tokens, budgets) do
    attempts >= budgets.max_attempts or
      (budgets.max_ms != nil and elapsed >= budgets.max_ms) or
      (budgets.max_tokens != nil and tokens >= budgets.max_tokens)
  end

  defp budget_reason(attempts, elapsed, tokens, budgets) do
    cond do
      attempts >= budgets.max_attempts -> "gate attempt budget exhausted"
      budgets.max_ms != nil and elapsed >= budgets.max_ms -> "gate time budget exhausted"
      budgets.max_tokens != nil and tokens >= budgets.max_tokens -> "gate token budget exhausted"
      true -> "gate budget exhausted"
    end
  end

  defp result(
         session_id,
         status,
         passed,
         attempts,
         max_attempts,
         reason,
         hash,
         gates,
         budget_exhausted
       ) do
    %{
      "session_id" => session_id,
      "status" => status,
      "passed" => passed,
      "attempts" => attempts,
      "max_attempts" => max_attempts,
      "reason" => reason,
      "workspace_hash" => hash,
      "gates" => gates,
      "budget_exhausted" => budget_exhausted,
      "continued" => false
    }
  end

  # ------------------------------------------------------------------
  # Gates, budgets and runner

  defp resolve_gates(session_id, opts) do
    raw =
      case Keyword.get(opts, :gates) do
        nil -> config_gates(session_id)
        gates -> gates
      end

    case raw do
      list when is_list(list) ->
        normalize_gates(list)

      %{} = map ->
        cond do
          Map.has_key?(map, session_id) -> normalize_gates(map[session_id])
          Map.has_key?(map, "gates") -> normalize_gates(map["gates"])
          Map.has_key?(map, :gates) -> normalize_gates(map[:gates])
          true -> []
        end

      _other ->
        []
    end
  end

  defp config_gates(session_id) do
    session_gates =
      case Journal.default().load(session_id) do
        {:ok, records} ->
          case Enum.find(records, &(&1["kind"] == "session")) do
            %{"gates" => gates} -> gates
            _other -> nil
          end

        _other ->
          nil
      end

    session_gates || Application.get_env(:cosmo_host, :agent_gates)
  rescue
    _error -> Application.get_env(:cosmo_host, :agent_gates)
  catch
    _, _ -> Application.get_env(:cosmo_host, :agent_gates)
  end

  defp normalize_gates(list) do
    list
    |> Enum.with_index()
    |> Enum.flat_map(fn {item, index} ->
      case normalize_gate(item, index) do
        nil -> []
        gate -> [gate]
      end
    end)
  end

  defp normalize_gate(command, index) when is_binary(command) do
    if String.trim(command) == "" do
      nil
    else
      %{name: "gate-#{index + 1}", command: command, timeout_ms: @default_gate_timeout_ms}
    end
  end

  defp normalize_gate(%{"command" => command} = map, index) when is_binary(command) do
    if String.trim(command) == "" do
      nil
    else
      name =
        if is_binary(map["name"]) and map["name"] != "",
          do: map["name"],
          else: "gate-#{index + 1}"

      timeout = normalize_timeout(map["timeout_ms"])
      %{name: name, command: command, timeout_ms: timeout}
    end
  end

  defp normalize_gate(%{command: command} = map, index) when is_binary(command) do
    name =
      if is_binary(map[:name]) and map[:name] != "", do: map[:name], else: "gate-#{index + 1}"

    timeout = normalize_timeout(map[:timeout_ms])
    %{name: name, command: command, timeout_ms: timeout}
  end

  defp normalize_gate({name, command}, index) when is_binary(command) do
    %{
      name: if(is_binary(name), do: name, else: "gate-#{index + 1}"),
      command: command,
      timeout_ms: @default_gate_timeout_ms
    }
  end

  defp normalize_gate(_other, _index), do: nil

  defp normalize_timeout(value) when is_integer(value) and value > 0, do: value
  defp normalize_timeout(_value), do: @default_gate_timeout_ms

  defp budgets(opts) do
    config = Application.get_env(:cosmo_host, :agent_gate_budgets, %{})

    max_attempts =
      opts[:max_attempts] ||
        budget_from(config, :max_attempts) ||
        Application.get_env(:cosmo_host, :agent_gate_max_attempts, @default_max_attempts)

    max_ms =
      opts[:max_ms] ||
        budget_from(config, :max_ms) ||
        Application.get_env(:cosmo_host, :agent_gate_max_ms, @default_max_ms)

    max_tokens =
      opts[:max_tokens] ||
        budget_from(config, :max_tokens) ||
        Application.get_env(:cosmo_host, :agent_gate_max_tokens)

    %{
      max_attempts: positive_int(max_attempts, @default_max_attempts),
      max_ms: non_negative_int(max_ms, @default_max_ms),
      max_tokens: optional_non_negative_int(max_tokens)
    }
  end

  defp budget_from(config, key) when is_map(config) do
    Map.get(config, key) || Map.get(config, Atom.to_string(key))
  end

  defp budget_from(_config, _key), do: nil

  defp positive_int(value, _default) when is_integer(value) and value > 0, do: value
  defp positive_int(_value, default), do: default

  defp non_negative_int(value, _default) when is_integer(value) and value >= 0, do: value
  defp non_negative_int(_value, default), do: default

  defp optional_non_negative_int(value) when is_integer(value) and value >= 0, do: value
  defp optional_non_negative_int(_value), do: nil

  defp extra_tokens(opts) do
    case opts[:tokens] do
      n when is_integer(n) and n > 0 -> n
      _other -> 0
    end
  end

  defp workspace_root(session_id, opts) do
    Keyword.get(opts, :workspace) || Workspace.root_for(session_id) || Workspace.root()
  end

  defp runner(opts) do
    case Keyword.get(opts, :runner) || Application.get_env(:cosmo_host, :agent_gate_runner) do
      fun when is_function(fun) ->
        fun

      module when is_atom(module) and module not in [nil, true, false] ->
        fn command, ctx -> module.run(command, ctx) end

      _other ->
        &default_runner/2
    end
  end

  @doc false
  defp default_runner(command, %{workspace: root, session_id: session_id, timeout_ms: timeout_ms}) do
    case Jobs.run(session_id, root, command, max(timeout_ms, 1), []) do
      {:ok, snapshot} ->
        status = snapshot.status
        passed = status == {:exit, 0}

        output =
          Jobs.describe(status) <>
            "\n" <>
            Jobs.section("stdout", snapshot.stdout) <>
            Jobs.section("stderr", snapshot.stderr)

        {:ok,
         %{
           "passed" => passed,
           "output" => clip(output, @max_output),
           "tokens" => estimate_tokens(output)
         }}

      {:error, message} ->
        {:ok, %{"passed" => false, "output" => to_string(message), "tokens" => 0}}
    end
  end

  defp default_runner(_command, _ctx),
    do: {:ok, %{"passed" => false, "output" => "invalid gate context", "tokens" => 0}}

  defp call_runner(runner, command, ctx) do
    case Function.info(runner, :arity) do
      {:arity, 2} -> runner.(command, ctx)
      {:arity, 1} -> runner.(command)
      _other -> runner.(command, ctx)
    end
  rescue
    error -> {:error, Exception.message(error)}
  catch
    kind, reason -> {:error, "#{kind}: #{inspect(reason)}"}
  end

  defp normalize_gate_result({:ok, %{} = map}) do
    output = map["output"] || map[:output] || streams_output(map)
    tokens = map["tokens"] || map[:tokens] || estimate_tokens(to_string(output))

    passed =
      cond do
        is_boolean(map["passed"]) ->
          map["passed"]

        is_boolean(map[:passed]) ->
          map[:passed]

        true ->
          status = map["status"] || map[:status]
          exit = map["exit"] || map[:exit]

          cond do
            status != nil -> status_passed?(status)
            exit != nil -> exit == 0
            true -> false
          end
      end

    {passed, output_text(output), to_int(tokens)}
  end

  defp normalize_gate_result({:ok, output}) when is_binary(output),
    do: {true, output, estimate_tokens(output)}

  defp normalize_gate_result({:error, reason}) do
    text = describe(reason)
    {false, text, estimate_tokens(text)}
  end

  defp normalize_gate_result(:ok), do: {true, "", 0}
  defp normalize_gate_result({:exit, 0}), do: {true, "", 0}
  defp normalize_gate_result({:exit, code}), do: {false, "exit #{code}", 0}
  defp normalize_gate_result(true), do: {true, "", 0}
  defp normalize_gate_result(false), do: {false, "failed", 0}

  defp normalize_gate_result(other) do
    text = describe(other)
    {false, text, estimate_tokens(text)}
  end

  defp status_passed?(status) when status in ["ok", "passed", "success", "0"], do: true
  defp status_passed?({:exit, 0}), do: true
  defp status_passed?(0), do: true
  defp status_passed?(_status), do: false

  defp streams_output(map) do
    [map["stdout"] || map[:stdout], map["stderr"] || map[:stderr]]
    |> Enum.reject(&is_nil/1)
    |> Enum.map_join("\n", &stream_text/1)
  end

  defp output_text(text) when is_binary(text), do: text
  defp output_text(nil), do: ""
  defp output_text(other), do: inspect(other, limit: 20, printable_limit: 1_000)

  defp stream_text(%{data: data}) when is_binary(data), do: data
  defp stream_text(%{"data" => data}) when is_binary(data), do: data
  defp stream_text(text) when is_binary(text), do: text
  defp stream_text(other), do: inspect(other)

  defp to_int(value) when is_integer(value) and value >= 0, do: value
  defp to_int(value) when is_float(value) and value >= 0, do: trunc(value)
  defp to_int(_value), do: 0

  defp estimate_tokens(text) when is_binary(text), do: div(byte_size(text) + 3, 4)
  defp estimate_tokens(_text), do: 0

  defp describe(reason) when is_binary(reason), do: reason
  defp describe(reason), do: inspect(reason, limit: 20, printable_limit: 1_000)

  defp clip(text, max) when is_binary(text) and byte_size(text) <= max, do: text

  defp clip(text, max) when is_binary(text) do
    String.replace_invalid(binary_part(text, 0, max)) <> " …"
  end

  defp clip(other, _max), do: to_string(other)

  # ------------------------------------------------------------------
  # Continuation

  defp submit_reminder(session_id, result) do
    key =
      "gates:#{session_id}:#{result["attempts"]}:#{result["workspace_hash"] || "none"}"

    text = reminder_text(result)

    case Agent.submit(session_id, text, lane: "continuation", source: "runtime", key: key) do
      {:ok, _input} ->
        true

      {:error, reason} ->
        Logger.warning("agent gates: continuation for #{session_id} refused: #{inspect(reason)}")
        false
    end
  catch
    :exit, _reason -> false
  end

  defp reminder_text(result) do
    gates =
      result["gates"]
      |> Enum.map_join("\n", fn gate ->
        "- #{gate["name"]} (#{gate["status"]}): #{gate["command"]}\n" <>
          clip(gate["output"] || "", @max_reminder_output)
      end)

    """
    Quality gates failed (attempt #{result["attempts"]} of #{result["max_attempts"]}).
    #{gates}
    Fix the failing gates and report the result.
    """
  end

  # ------------------------------------------------------------------
  # Workspace state hash

  @doc "A content hash over the workspace tree (excluding `.git`), or nil."
  @spec workspace_hash(String.t() | nil) :: String.t() | nil
  def workspace_hash(root) when is_binary(root) do
    if File.dir?(root) do
      files = workspace_files(root)

      hash =
        Enum.reduce(files, :crypto.hash_init(:sha256), fn rel_path, acc ->
          full = Path.join(root, rel_path)
          acc = :crypto.hash_update(acc, [rel_path, <<0>>])

          case File.lstat(full) do
            {:ok, %{type: :regular}} ->
              case File.read(full) do
                {:ok, data} ->
                  :crypto.hash_update(acc, [<<byte_size(data)::64>>, data])

                {:error, _reason} ->
                  :crypto.hash_update(acc, "unreadable")
              end

            {:ok, %{type: :symlink}} ->
              target =
                case File.read_link(full) do
                  {:ok, link} -> link
                  {:error, _reason} -> ""
                end

              :crypto.hash_update(acc, ["link:", target])

            _other ->
              :crypto.hash_update(acc, "other")
          end
        end)
        |> :crypto.hash_final()
        |> Base.encode16(case: :lower)

      hash
    else
      nil
    end
  end

  def workspace_hash(_root), do: nil

  defp workspace_files(root) do
    walk(root, "", [], 0) |> Enum.sort()
  end

  defp walk(_root, _rel, acc, count) when count >= @max_workspace_files, do: acc

  defp walk(root, rel, acc, count) do
    dir = if rel == "", do: root, else: Path.join(root, rel)

    case File.ls(dir) do
      {:ok, names} ->
        Enum.reduce_while(names, {acc, count}, fn name, {acc, count} ->
          if count >= @max_workspace_files do
            {:halt, {acc, count}}
          else
            rel_path = if rel == "", do: name, else: Path.join(rel, name)
            full = Path.join(root, rel_path)

            case name do
              ".git" ->
                {:cont, {acc, count}}

              _other ->
                case File.lstat(full) do
                  {:ok, %{type: :directory}} ->
                    acc = walk(root, rel_path, acc, count + 1)
                    {:cont, {acc, count + 1}}

                  {:ok, _stat} ->
                    {:cont, {[rel_path | acc], count + 1}}

                  {:error, _reason} ->
                    {:cont, {acc, count}}
                end
            end
          end
        end)
        |> elem(0)

      {:error, _reason} ->
        acc
    end
  end

  defp iso, do: DateTime.to_iso8601(DateTime.utc_now())
end
