defmodule CosmoHost.Agent.Provider.Scripted do
  @moduledoc """
  A test double that answers model requests from a list, one entry each:

    * `{:ok, response}` or `{:error, reason}` is sent back as it is;
    * `:hang` accepts the request and never answers.

  Start it with the script; `requests/0` gives what was asked, oldest first.
  """

  @behaviour CosmoHost.Agent.Provider

  use Agent

  @spec start_link(list()) :: Agent.on_start()
  def start_link(script) when is_list(script) do
    Agent.start_link(fn -> %{script: script, requests: []} end, name: __MODULE__)
  end

  @doc "The requests received, oldest first."
  @spec requests() :: [CosmoHost.Agent.Provider.request()]
  def requests, do: Agent.get(__MODULE__, &Enum.reverse(&1.requests))

  @impl true
  def request(request, reply_to, ref) do
    entry =
      Agent.get_and_update(__MODULE__, fn state ->
        {entry, script} = List.pop_at(state.script, 0, {:error, :script_exhausted})
        {entry, %{script: script, requests: [request | state.requests]}}
      end)

    if entry != :hang, do: send(reply_to, {:agent_model, ref, entry})
    :ok
  end
end
