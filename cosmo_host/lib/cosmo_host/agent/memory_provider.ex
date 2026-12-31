defmodule CosmoHost.Agent.MemoryProvider do
  @moduledoc """
  The provider contract for host memory (50 logic upgrades, A-03).

  Memory used to be one built-in module (`CosmoHost.Agent.Memory`)
  that callers named directly, so the store/recall/scope semantics
  lived in exactly one place and could not be substituted, tested
  against a second implementation, or carried to another backend.
  This behaviour states the contract the built-in already kept:

    * **scope** — memory is kept in named stores (scopes); the
      built-in's are `"user"` (facts about the operator) and
      `"memory"` (facts about the environment). A provider names
      its own scopes and refuses any other.
    * **store** — `add/3`, `replace/4` and `remove/2` write one
      entry in a scope, attributed to the session that wrote it.
    * **recall** — `snapshot/0` renders every scope as the prompt
      text a session reads; it is `""` when there is nothing or no
      provider is running, never an error.

  The refusal gate is enforced here, in the facade, not left to
  each provider: a write through this module first passes the
  built-in refusal (`CosmoHost.Agent.Memory.refusal/1` — secrets
  and instruction-shaped text) and the provider's own `refusal/1`,
  and is refused if either refuses. A configured provider can
  narrow what is kept, never widen it past the built-in gate.

  The built-in memory is the first provider and the default. A
  second provider is chosen with the `:agent_memory_provider`
  config, the same selection discipline as the agent journal
  (`CosmoHost.Agent.Journal.default/0`) and graph
  (`CosmoHost.Agent.Graph.default/0`); a configured module that
  does not implement the contract is a config error — it is
  logged and the built-in serves instead, never a crash at
  tool-call time. Callers name the facade, not the
  implementation: the memory tools, the prompt's live read and
  the session freeze all recall through here.
  """

  alias CosmoHost.Agent.Memory

  require Logger

  @typedoc "A memory scope (store) name."
  @type store :: String.t()

  @typedoc "A write outcome: the scope's usage line, or why it was refused."
  @type write_result :: {:ok, String.t()} | {:error, String.t()}

  @callback add(store(), content :: String.t(), source :: String.t()) :: write_result()
  @callback replace(store(), old :: String.t(), content :: String.t(), source :: String.t()) ::
              write_result()
  @callback remove(store(), old :: String.t()) :: write_result()
  @callback snapshot() :: String.t()
  @callback refusal(text :: String.t()) :: String.t() | nil

  @doc "The configured memory provider, else the built-in memory."
  @spec default() :: module()
  def default do
    case Application.get_env(:cosmo_host, :agent_memory_provider) do
      nil ->
        Memory

      provider ->
        if implements?(provider) do
          provider
        else
          Logger.warning(
            "agent memory: #{inspect(provider)} does not implement the memory provider " <>
              "contract; the built-in memory serves instead"
          )

          Memory
        end
    end
  end

  @doc "Add an entry to `store` through the configured provider, gate first."
  @spec add(store(), String.t(), String.t()) :: write_result()
  def add(store, content, source \\ "unknown") do
    with :ok <- gate(content), do: default().add(store, content, source)
  end

  @doc "Replace the entry containing `old` through the configured provider, gate first."
  @spec replace(store(), String.t(), String.t(), String.t()) :: write_result()
  def replace(store, old, content, source \\ "unknown") do
    with :ok <- gate(content), do: default().replace(store, old, content, source)
  end

  @doc "Remove the entry containing `old` through the configured provider."
  @spec remove(store(), String.t()) :: write_result()
  def remove(store, old), do: default().remove(store, old)

  @doc "Every scope as prompt text, through the configured provider."
  @spec snapshot() :: String.t()
  def snapshot, do: default().snapshot()

  @doc """
  Why `text` may not be kept, or nil: the built-in refusal or
  the configured provider's, whichever refuses first.
  """
  @spec refusal(String.t()) :: String.t() | nil
  def refusal(text), do: Memory.refusal(text) || default().refusal(text)

  # The gate every write passes before it reaches a provider:
  # the built-in refusal and the provider's own, either refuses.
  defp gate(content) when is_binary(content) do
    case refusal(content) do
      nil -> :ok
      why -> {:error, why}
    end
  end

  defp gate(_content), do: {:error, "content must be text"}

  defp implements?(provider) when is_atom(provider) do
    Code.ensure_loaded?(provider) and
      function_exported?(provider, :add, 3) and
      function_exported?(provider, :replace, 4) and
      function_exported?(provider, :remove, 2) and
      function_exported?(provider, :snapshot, 0) and
      function_exported?(provider, :refusal, 1)
  end

  defp implements?(_other), do: false
end
