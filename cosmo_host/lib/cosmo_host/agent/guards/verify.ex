defmodule CosmoHost.Agent.Guards.Verify do
  @moduledoc """
  Sends a primary session back once when it is about to stop after changing
  something it has not looked at since. Off with `config :cosmo_host, agent_verify: false`.
  """
  @behaviour CosmoHost.Agent.Hook

  # Bookkeeping and questions: neither a change to verify nor a check of one.
  @neutral ["plan_write", "plan_read", "ask_operator"]
  @checks ["qua_gates_run"]
  @changes ["write", "execute", "external"]

  @note "Before finishing: verify the changes made in this turn (read the result back or run " <>
          "the relevant check) and report the evidence. If they cannot be verified, say so."

  @impl true
  def stop(%{kind: "primary"} = context) do
    if Application.get_env(:cosmo_host, :agent_verify, true) and unverified?(context),
      do: {:continue, @note},
      else: :cont
  end

  def stop(_context), do: :cont

  defp unverified?(%{turn_records: records, tools: tools}) do
    classes = Map.new(tools, &{&1.name, &1.class})

    Enum.reduce(records, false, fn
      %{"kind" => "tool_result", "status" => "ok", "name" => name}, unverified
      when name not in @neutral ->
        cond do
          name in @checks or classes[name] == "read" -> false
          classes[name] in @changes -> true
          true -> unverified
        end

      _record, unverified ->
        unverified
    end)
  end
end
