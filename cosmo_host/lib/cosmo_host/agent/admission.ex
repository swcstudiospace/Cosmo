defmodule CosmoHost.Agent.Admission do
  @moduledoc """
  The explicit rules for admitting a queued input to a turn:

    * steering (and aside) is admitted immediately, even while a turn runs;
    * follow_up is admitted only at turn end, before the turn would end;
    * continuation is admitted only when the ready set is empty, meaning no
      steering/aside and no follow_up is ready ahead of it.

  `opening/2` is the admission used by a newly opened turn (and by the reply
  that would end a turn): steering/aside first, else follow_up, else
  continuation. `admit_during_turn?/3` is the live admission of an input that
  arrives while a turn is running.
  """

  @immediate ["steering", "aside"]
  @waiting ["follow_up", "continuation"]

  @doc "Whether the lane is admitted immediately during a turn."
  @spec immediate?(String.t()) :: boolean()
  def immediate?(lane), do: lane in @immediate

  @doc "Whether the lane waits for a turn boundary."
  @spec waiting?(String.t()) :: boolean()
  def waiting?(lane), do: lane in @waiting

  @doc "Whether an input arriving during a running turn is admitted now."
  @spec admit_during_turn?(map(), non_neg_integer(), [map()]) :: boolean()
  def admit_during_turn?(%{"lane" => lane}, calls, ready) do
    cond do
      immediate?(lane) ->
        true

      lane == "follow_up" ->
        false

      lane == "continuation" ->
        calls == 0 and ready_set_empty?(ready)

      true ->
        false
    end
  end

  @doc "The inputs a newly opened (or ending) turn admits, in rule order."
  @spec opening([map()], boolean()) :: [map()]
  def opening(items, resume) do
    {waiting, now} = Enum.split_with(items, &waiting?(&1["lane"]))

    cond do
      resume or now != [] ->
        now

      (follow = Enum.filter(waiting, &(&1["lane"] == "follow_up"))) != [] ->
        follow

      true ->
        waiting
    end
  end

  # A continuation is admitted only when nothing but continuations is ready.
  defp ready_set_empty?(ready), do: Enum.all?(ready, &(&1["lane"] == "continuation"))
end
