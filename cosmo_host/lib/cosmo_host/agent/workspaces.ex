defmodule CosmoHost.Agent.Workspaces do
  @moduledoc """
  Which allowed workspace a session works in. A tiny ETS table holds
  `{session_id, path}` pairs; a session records its workspace when it loads
  and the workspace and shell tools read it for the calling session.
  """

  @table __MODULE__

  @doc "Creates the registry table if it is not there yet."
  @spec ensure() :: atom()
  def ensure do
    case :ets.whereis(@table) do
      :undefined ->
        try do
          :ets.new(@table, [:named_table, :set, :public, {:read_concurrency, true}])
        rescue
          ArgumentError -> @table
        end

      _tid ->
        @table
    end
  end

  @doc "Records the workspace a session works in."
  @spec put(String.t(), String.t()) :: :ok
  def put(session_id, path) when is_binary(session_id) and is_binary(path) do
    ensure()
    true = :ets.insert(@table, {session_id, path})
    :ok
  end

  @doc "The workspace recorded for a session, or nil when none is."
  @spec get(String.t()) :: String.t() | nil
  def get(session_id) when is_binary(session_id) do
    ensure()

    case :ets.lookup(@table, session_id) do
      [{^session_id, path}] -> path
      [] -> nil
    end
  end

  def get(_session_id), do: nil

  @doc "Forgets a session's workspace."
  @spec delete(String.t()) :: :ok
  def delete(session_id) do
    ensure()
    :ets.delete(@table, session_id)
    :ok
  rescue
    ArgumentError -> :ok
  end
end
