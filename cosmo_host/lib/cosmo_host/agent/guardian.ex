defmodule CosmoHost.Agent.Guardian do
  @moduledoc """
  An optional model guardian for risky or ask-worthy tool calls.

  `config :cosmo_host, :agent_guardian` (or a session's `:guardian` option)
  names a module implementing `decide/2`, `{module, opts}`, or a two-argument
  function. The guardian is given a tool-less prompt map on `context.prompt`
  (built from redacted and vault-protected call data, so it carries no raw
  secrets) and returns `{:allow, reason}`, `{:ask, reason}` or
  `{:deny, reason}`. It is bounded by `:agent_guardian_timeout_ms` (default
  5000 ms). Any crash, timeout, missing module or malformed verdict fails
  closed as a deny and never becomes an allow.
  """

  alias CosmoHost.Agent.{Redact, SecretVault}

  @type verdict :: {:allow, String.t()} | {:ask, String.t()} | {:deny, String.t()}

  @callback decide(call :: map(), context :: map()) :: verdict()

  @default_timeout_ms 5_000

  @doc "The configured guardian source, or nil."
  @spec configured(term()) :: term()
  def configured(source \\ nil) do
    case source || Application.get_env(:cosmo_host, :agent_guardian) do
      nil -> nil
      "" -> nil
      source -> source
    end
  end

  @doc "The guardian timeout in milliseconds."
  @spec timeout_ms() :: pos_integer()
  def timeout_ms do
    case Application.get_env(:cosmo_host, :agent_guardian_timeout_ms) do
      ms when is_integer(ms) and ms > 0 -> ms
      _other -> @default_timeout_ms
    end
  end

  @doc "A tool-less prompt map for the guardian, with no raw secrets."
  @spec prompt(map(), map()) :: map()
  def prompt(call, context \\ %{}) do
    name = call[:name] || call["name"]
    args = call[:args] || call["args"] || %{}
    class = call[:class] || call["class"] || "unknown"
    reason = context[:reason] || context["reason"]
    mode = context[:mode] || context["mode"]

    content =
      [
        "Judge whether this tool call is safe to run.",
        "tool: #{name}",
        "class: #{class}",
        "mode: #{mode}",
        if(reason, do: "reason: #{reason}", else: nil),
        "arguments: " <> inspect(args, limit: 20, printable_limit: 2_000)
      ]
      |> Enum.reject(&is_nil/1)
      |> Enum.join("\n")

    %{
      purpose: :guardian,
      session_id: context[:session_id],
      turn: context[:turn],
      messages: [%{role: "user", content: String.slice(content, 0, 4_000)}],
      tools: [],
      nudge: false
    }
    |> sanitize()
  end

  @doc """
  Ask the guardian `source` about `call`. Returns a verdict; every failure is
  `{:deny, reason}` (fail closed).
  """
  @spec check(term(), map(), map(), keyword()) :: verdict()
  def check(source, call, context \\ %{}, opts \\ []) do
    timeout = Keyword.get(opts, :timeout_ms, timeout_ms())
    clean_call = sanitize(call)
    clean_context = context |> sanitize() |> Map.put(:prompt, prompt(call, context))

    case resolve(source) do
      :none ->
        {:deny, "no guardian is configured"}

      {:error, reason} ->
        {:deny, "guardian is unavailable: " <> describe(reason)}

      {:ok, source} ->
        task =
          if Process.whereis(CosmoHost.Agent.TaskSupervisor) do
            Task.Supervisor.async_nolink(CosmoHost.Agent.TaskSupervisor, fn ->
              guarded(source, clean_call, clean_context)
            end)
          else
            Task.async(fn -> guarded(source, clean_call, clean_context) end)
          end

        case Task.yield(task, timeout) do
          {:ok, {:allow, reason}} when is_binary(reason) ->
            {:allow, reason}

          {:ok, {:ask, reason}} when is_binary(reason) ->
            {:ask, reason}

          {:ok, {:deny, reason}} when is_binary(reason) ->
            {:deny, reason}

          {:ok, _other} ->
            {:deny, "guardian returned an invalid verdict"}

          nil ->
            Task.shutdown(task, :brutal_kill)
            {:deny, "guardian timed out"}

          {:exit, reason} ->
            {:deny, "guardian failed: " <> describe(reason)}
        end
    end
  end

  defp resolve(nil), do: :none
  defp resolve(flag) when flag in [true, false], do: {:error, :invalid_guardian}

  defp resolve({module, opts}) when is_atom(module), do: {:ok, {:module, module, opts}}

  defp resolve(module) when is_atom(module), do: {:ok, {:module, module, []}}

  defp resolve(fun) when is_function(fun, 2), do: {:ok, {:fun, fun}}
  defp resolve(other), do: {:error, {:invalid_guardian, other}}

  defp guarded({:module, module, opts}, call, context) do
    try do
      normalize(module.decide(call, Map.put(context, :opts, opts)))
    rescue
      error -> {:deny, "guardian error: " <> Exception.message(error)}
    catch
      kind, reason -> {:deny, "guardian failed: " <> describe({kind, reason})}
    end
  end

  defp guarded({:fun, fun}, call, context) do
    try do
      normalize(fun.(call, context))
    rescue
      error -> {:deny, "guardian error: " <> Exception.message(error)}
    catch
      kind, reason -> {:deny, "guardian failed: " <> describe({kind, reason})}
    end
  end

  defp normalize({verdict, reason}) when verdict in [:allow, :ask, :deny] and is_binary(reason),
    do: {verdict, reason}

  defp normalize(other), do: {:deny, "guardian returned an invalid verdict: " <> describe(other)}

  defp sanitize(term) do
    vault = SecretVault.configured()
    term |> Redact.deep() |> then(&SecretVault.protect(vault, &1))
  end

  defp describe(reason),
    do: reason |> inspect(limit: 10, printable_limit: 200) |> String.slice(0, 300)
end
