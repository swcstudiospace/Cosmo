defmodule CosmoHost.Agent.Guards.OwedSubagents do
  @moduledoc """
  Stops a turn from ending as final while delegated subagent work is still
  unsettled (a started receipt without a settled one, or a pending child
  notice). It sends the model back once per turn, like the other stop guards;
  the session also bounds the total stop nudges per turn.
  """
  @behaviour CosmoHost.Agent.Hook

  @impl true
  def stop(%{subagents: [_ | _] = subagents}) do
    listed = Enum.join(subagents, ", ")

    {:continue,
     "Subagent work is still owed before this turn can end: #{listed} have not " <>
       "settled. Collect or settle their work, then report the result."}
  end

  def stop(_context), do: :cont
end
