defmodule CosmoHost.Agent.Graph do
  @moduledoc """
  Where the lifecycle of a turn lives: one continuum node per turn. It is
  active while the turn runs, gated while it waits for the operator, held while
  it cannot go on, and landed when it completes.
  """

  alias CosmoHost.Continuum.Ledger

  @callback open_turn(
              session_id :: String.t(),
              turn :: pos_integer(),
              title :: String.t(),
              owner :: String.t()
            ) :: {:ok, String.t()} | {:error, term()}
  @callback gate(node_id :: String.t(), question :: String.t()) :: :ok | {:error, term()}
  @callback answer_gate(node_id :: String.t(), decision :: String.t()) :: :ok | {:error, term()}
  @callback land(node_id :: String.t(), entries :: [map()]) :: :ok | {:error, term()}
  @callback hold(node_id :: String.t(), reason :: String.t()) :: :ok | {:error, term()}
  @callback resume(node_id :: String.t()) :: :ok | {:error, term()}

  @doc "The configured graph, else the harness when the ledger is enabled, else memory."
  @spec default() :: module()
  def default do
    Application.get_env(:cosmo_host, :agent_graph) ||
      if(Ledger.enabled?(), do: __MODULE__.Harness, else: __MODULE__.Memory)
  end
end
