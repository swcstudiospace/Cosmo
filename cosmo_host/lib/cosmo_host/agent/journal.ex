defmodule CosmoHost.Agent.Journal do
  @moduledoc """
  The durable record of agent sessions. An entry is a JSON-shaped map with
  string keys and a `"seq"` that is unique in its session; appending an entry
  with a `"seq"` already stored replaces it, so a retried append is safe.
  """

  alias CosmoHost.Continuum.Ledger

  @type entry :: %{String.t() => term()}

  @callback append(session_id :: String.t(), [entry()]) :: :ok | {:error, term()}
  @callback load(session_id :: String.t()) :: {:ok, [entry()]} | {:error, term()}
  @callback sessions() :: {:ok, [String.t()]} | {:error, term()}

  @doc "The configured journal, else the ledger when it is enabled, else memory."
  @spec default() :: module()
  def default do
    Application.get_env(:cosmo_host, :agent_journal) ||
      if(Ledger.enabled?(), do: __MODULE__.Ledger, else: __MODULE__.Memory)
  end
end
