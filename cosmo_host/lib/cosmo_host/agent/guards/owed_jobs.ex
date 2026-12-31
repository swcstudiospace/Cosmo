defmodule CosmoHost.Agent.Guards.OwedJobs do
  @moduledoc """
  Stops a turn from ending as final while background work the session started
  is still owed (a job the runner no longer holds without a reported end, or a
  pending job notice; a job the runner still holds is live, not owed). It sends
  the model back once per turn, like the other stop guards; the session also
  bounds the total stop nudges per turn.
  """
  @behaviour CosmoHost.Agent.Hook

  @impl true
  def stop(%{jobs: [_ | _] = jobs}) do
    listed = Enum.join(jobs, ", ")

    {:continue,
     "Background work is still owed before this turn can end: #{listed} have not " <>
       "reported their end. Wait for them or check their status, then report the result."}
  end

  def stop(_context), do: :cont
end
