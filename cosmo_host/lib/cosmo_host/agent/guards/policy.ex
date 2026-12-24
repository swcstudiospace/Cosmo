defmodule CosmoHost.Agent.Guards.Policy do
  @moduledoc "Applies `CosmoHost.Agent.Policy` to every call."
  @behaviour CosmoHost.Agent.Hook

  alias CosmoHost.Agent.Policy

  @impl true
  def before_tool(call, context) do
    case Policy.decide(call, context.mode) do
      :allow -> :cont
      verdict -> verdict
    end
  end
end
