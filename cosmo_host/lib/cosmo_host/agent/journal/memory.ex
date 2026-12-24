defmodule CosmoHost.Agent.Journal.Memory do
  @moduledoc """
  The journal in memory, held outside the session processes so that it survives
  a session crash. It does not survive the node.
  """

  @behaviour CosmoHost.Agent.Journal

  use Agent

  @spec start_link(term()) :: Agent.on_start()
  def start_link(_arg), do: Agent.start_link(fn -> %{} end, name: __MODULE__)

  @impl true
  def append(session_id, entries) do
    by_seq = Map.new(entries, &{&1["seq"], &1})

    Agent.update(__MODULE__, fn sessions ->
      Map.update(sessions, session_id, by_seq, &Map.merge(&1, by_seq))
    end)
  end

  @impl true
  def load(session_id) do
    stored = Agent.get(__MODULE__, &Map.get(&1, session_id, %{}))
    {:ok, stored |> Map.values() |> Enum.sort_by(& &1["seq"])}
  end

  @impl true
  def sessions, do: {:ok, Agent.get(__MODULE__, &Map.keys/1)}

  # Derived here so listing never copies a whole journal to the caller.
  @impl true
  def summary(session_id) do
    stored = Agent.get(__MODULE__, &Map.get(&1, session_id, %{}))
    {:ok, CosmoHost.Agent.Journal.summarize(session_id, Map.values(stored))}
  end
end
