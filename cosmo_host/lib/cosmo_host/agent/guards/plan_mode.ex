defmodule CosmoHost.Agent.Guards.PlanMode do
  @moduledoc "In plan mode only reading, the plan and questions to the operator run."
  @behaviour CosmoHost.Agent.Hook

  @allowed ["plan_write", "ask_operator"]

  @impl true
  def before_tool(%{class: "read"}, _context), do: :cont
  def before_tool(%{name: name}, _context) when name in @allowed, do: :cont

  def before_tool(%{name: name}, %{mode: "plan"}),
    do: {:deny, "plan mode is read-only; #{name} runs once the operator switches to execute mode"}

  def before_tool(_call, _context), do: :cont
end
