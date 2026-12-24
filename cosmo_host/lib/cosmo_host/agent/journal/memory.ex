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

  # Filtered inside the agent, so that only the hits are copied out.
  @impl true
  def search(query, limit) do
    needle = String.downcase(query)

    hits =
      Agent.get(__MODULE__, fn sessions ->
        for {session_id, by_seq} <- sessions,
            {_seq, entry} <- by_seq,
            hit <- [CosmoHost.Agent.Journal.hit(session_id, entry, needle)],
            hit != nil do
          hit
        end
      end)

    {:ok, hits |> Enum.sort_by(&{&1["at"], &1["seq"]}, :desc) |> Enum.take(limit)}
  end
end
