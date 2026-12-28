defmodule CosmoHost.Agent.Guards.PlanMode do
  @moduledoc """
  In plan mode only reading, the plan and questions to the operator run. The
  core enforces the same line; this guard says why.
  """
  @behaviour CosmoHost.Agent.Hook

  alias CosmoHost.Agent.Policy

  @impl true
  def before_tool(%{name: name, class: class}, %{mode: "plan"}) do
    if Policy.runs_in_plan?(class, name),
      do: :cont,
      else:
        {:deny, "plan mode is read-only; #{name} runs once the operator switches to execute mode"}
  end

  def before_tool(_call, _context), do: :cont
end
