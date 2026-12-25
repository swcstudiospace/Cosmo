defmodule CosmoHost.Agent.Guards.PlanOpen do
  @moduledoc "Sends an executing session back once while its plan has open steps."
  @behaviour CosmoHost.Agent.Hook

  @impl true
  def stop(%{mode: "execute", plan: plan}) do
    case Enum.reject(plan, &(&1["status"] == "done")) do
      [] ->
        :cont

      open ->
        steps = Enum.map_join(open, "\n", &"- [#{&1["status"]}] #{&1["step"]}")

        {:continue,
         "The plan still has open steps:\n" <>
           steps <>
           "\nFinish them, or update the plan with plan_write and say why they stay open."}
    end
  end

  def stop(_context), do: :cont
end
