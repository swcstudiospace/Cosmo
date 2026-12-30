defmodule CosmoHost.Agent.Provider.SlotsTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent.Provider.Slots

  setup do
    Application.put_env(:cosmo_host, :agent_model_slots, 1)
    on_exit(fn -> Application.delete_env(:cosmo_host, :agent_model_slots) end)
    %{pool: :"slots_test_#{System.unique_integer([:positive])}"}
  end

  # A request task: it holds its slot until told to release it, and exits when
  # it gets none.
  defp ask(pool, name, caller) do
    test = self()

    spawn(fn ->
      owner = Process.monitor(test)
      result = Slots.acquire(pool, caller, owner)
      send(test, {name, result})

      if result == :ok do
        receive do
          :release -> Slots.release()
        end

        receive do
          :stop -> :ok
        end
      end
    end)
  end

  defp eventually(check, tries \\ 200) do
    cond do
      check.() ->
        :ok

      tries == 0 ->
        flunk("condition never held")

      true ->
        receive do
        after
          10 -> eventually(check, tries - 1)
        end
    end
  end

  defp placed(pid, at), do: eventually(fn -> Slots.queued(pid) == at end)

  test "grants in arrival order, and a dead holder or waiter gives up its place", %{pool: pool} do
    holder = ask(pool, :holder, :h)
    assert_receive {:holder, :ok}, 2_000
    a = ask(pool, :a, :a)
    placed(a, 1)
    b = ask(pool, :b, :b)
    placed(b, 2)
    c = ask(pool, :c, :c)
    placed(c, 3)

    Process.exit(a, :kill)
    placed(b, 1)

    Process.exit(holder, :kill)
    assert_receive {:b, :ok}, 2_000
    placed(c, 1)

    send(b, :release)
    assert_receive {:c, :ok}, 2_000
  end

  test "a cancelled waiter leaves the line", %{pool: pool} do
    ask(pool, :holder, :h)
    assert_receive {:holder, :ok}, 2_000
    a = ask(pool, :a, :a)
    placed(a, 1)
    b = ask(pool, :b, :b)
    placed(b, 2)

    send(a, :agent_cancel)
    assert_receive {:a, :cancelled}, 2_000
    placed(b, 1)
  end

  test "a caller that holds a slot yields to one that holds none", %{pool: pool} do
    Application.put_env(:cosmo_host, :agent_model_slots, 2)
    first = ask(pool, :first, :planner)
    assert_receive {:first, :ok}, 2_000
    ask(pool, :second, :planner)
    assert_receive {:second, :ok}, 2_000
    more = ask(pool, :more, :planner)
    placed(more, 1)
    turn = ask(pool, :turn, :session)
    placed(turn, 1)

    send(first, :release)
    assert_receive {:turn, :ok}, 2_000
    refute_received {:more, _}
  end
end
