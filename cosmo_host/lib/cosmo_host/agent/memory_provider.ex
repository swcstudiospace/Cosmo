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
      Every write is gated by `refusal/1`: text that carries a
      secret or reads like an instruction to the model is refused
      by every provider, so the seam can never become a way around
      the gate.
    * **recall** — `snapshot/0` renders every scope as the prompt
      text a session reads; it is `""` when there is nothing or no
      provider is running, never an error.

  The built-in memory is the first provider and the default. A
  second provider is chosen with the `:agent_memory_provider`
  config, the same selection discipline as the agent journal
  (`CosmoHost.Agent.Journal.default/0`) and graph
  (`CosmoHost.Agent.Graph.default/0`). The facade functions here
  delegate to the configured provider, so callers name the
  contract, not the implementation.
  """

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
  def default,
    do: Application.get_env(:cosmo_host, :agent_memory_provider) || CosmoHost.Agent.Memory

  @doc "Add an entry to `store` through the configured provider."
  @spec add(store(), String.t(), String.t()) :: write_result()
  def add(store, content, source \\ "unknown"), do: default().add(store, content, source)

  @doc "Replace the entry containing `old` through the configured provider."
  @spec replace(store(), String.t(), String.t(), String.t()) :: write_result()
  def replace(store, old, content, source \\ "unknown"),
    do: default().replace(store, old, content, source)

  @doc "Remove the entry containing `old` through the configured provider."
  @spec remove(store(), String.t()) :: write_result()
  def remove(store, old), do: default().remove(store, old)

  @doc "Every scope as prompt text, through the configured provider."
  @spec snapshot() :: String.t()
  def snapshot, do: default().snapshot()

  @doc "Why `text` may not be kept, per the configured provider, or nil."
  @spec refusal(String.t()) :: String.t() | nil
  def refusal(text), do: default().refusal(text)
end
