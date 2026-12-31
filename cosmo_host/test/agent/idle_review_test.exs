defmodule CosmoHost.Agent.IdleReviewTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent.IdleReview

  defmodule StubStore do
    def start do
      case Agent.start_link(fn -> [] end, name: __MODULE__.Store) do
        {:ok, pid} ->
          {:ok, pid}

        {:error, {:already_started, pid}} ->
          Agent.update(__MODULE__.Store, fn _ -> [] end)
          {:ok, pid}
      end
    end

    def put(namespace, id, record) do
      Agent.update(__MODULE__.Store, &[%{"ns" => namespace, "id" => id, "record" => record} | &1])
      :ok
    end

    def records, do: Agent.get(__MODULE__.Store, & &1)
  end

  defp minutes_ago(minutes),
    do: DateTime.add(DateTime.utc_now(), -minutes * 60, :second)

  test "idle reads only on evidence: no live sessions and a quiet spell" do
    now = DateTime.utc_now()

    assert IdleReview.idle?(%{active_sessions: 0, last_activity_at: minutes_ago(10)}, now)
    refute IdleReview.idle?(%{active_sessions: 1, last_activity_at: minutes_ago(10)}, now)
    refute IdleReview.idle?(%{active_sessions: 0, last_activity_at: minutes_ago(1)}, now)
    refute IdleReview.idle?(%{active_sessions: 0, last_activity_at: nil}, now)
    refute IdleReview.idle?(%{active_sessions: :unknown, last_activity_at: minutes_ago(10)}, now)
  end

  test "one review pass per idle period, and activity re-arms the queue" do
    {:ok, _} = StubStore.start()
    test_pid = self()

    {:ok, pid} =
      IdleReview.start_link(
        name: nil,
        subscribe: false,
        idle_for_ms: 0,
        check_ms: 10,
        probe: fn -> %{active_sessions: 0} end,
        review: fn ->
          send(test_pid, :reviewed)
          {:ok, [%{"episode_id" => "ep-1"}, %{"episode_id" => "ep-2"}]}
        end,
        store: StubStore
      )

    assert_receive :reviewed, 500
    # The same idle period does not drain twice.
    Process.sleep(60)
    refute_received :reviewed

    assert [%{"ns" => "idle-review", "id" => "last-run", "record" => record}] =
             StubStore.records()

    assert record["records"] == 2

    # A turn ends the idle period; going quiet again re-arms it.
    send(pid, {:agent_turn, "agt-1", %{"kind" => "primary"}})
    assert_receive :reviewed, 500
    GenServer.stop(pid)
  end

  test "a busy host is never reviewed" do
    {:ok, _} = StubStore.start()
    test_pid = self()

    {:ok, pid} =
      IdleReview.start_link(
        name: nil,
        subscribe: false,
        idle_for_ms: 0,
        check_ms: 10,
        probe: fn -> %{active_sessions: 2} end,
        review: fn ->
          send(test_pid, :reviewed)
          {:ok, []}
        end,
        store: StubStore
      )

    Process.sleep(60)
    refute_received :reviewed
    assert StubStore.records() == []
    GenServer.stop(pid)
  end

  test "a review that raises is recorded as a failed pass, and the server lives" do
    {:ok, _} = StubStore.start()

    {:ok, pid} =
      IdleReview.start_link(
        name: nil,
        subscribe: false,
        idle_for_ms: 0,
        check_ms: 10,
        probe: fn -> %{active_sessions: 0} end,
        review: fn -> raise "boom" end,
        store: StubStore
      )

    Process.sleep(60)
    assert Process.alive?(pid)
    assert [%{"record" => record}] = StubStore.records()
    assert record["error"] =~ "review raised"
    GenServer.stop(pid)
  end

  test "a probe that raises reads as unknown activity, never idle" do
    {:ok, _} = StubStore.start()
    test_pid = self()

    {:ok, pid} =
      IdleReview.start_link(
        name: nil,
        subscribe: false,
        idle_for_ms: 0,
        check_ms: 10,
        probe: fn -> raise "no supervisor" end,
        review: fn ->
          send(test_pid, :reviewed)
          {:ok, []}
        end,
        store: StubStore
      )

    Process.sleep(60)
    assert Process.alive?(pid)
    refute_received :reviewed
    assert StubStore.records() == []
    GenServer.stop(pid)
  end

  test "a review that cannot run is recorded, not crashed on" do
    {:ok, _} = StubStore.start()

    {:ok, pid} =
      IdleReview.start_link(
        name: nil,
        subscribe: false,
        idle_for_ms: 0,
        check_ms: 10,
        probe: fn -> %{active_sessions: 0} end,
        review: fn -> {:error, :ledger_disabled} end,
        store: StubStore
      )

    Process.sleep(60)
    assert Process.alive?(pid)
    assert [%{"record" => record}] = StubStore.records()
    assert record["error"] =~ "ledger_disabled"
    GenServer.stop(pid)
  end
end
