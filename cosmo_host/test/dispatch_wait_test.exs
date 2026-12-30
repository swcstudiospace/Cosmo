defmodule CosmoHost.DispatchWaitTest do
  use ExUnit.Case, async: false

  alias CosmoHost.DispatchWait

  @moduletag :capture_log
  @server :dispatch_wait_under_test

  defmodule World do
    def start_link(_) do
      Agent.start_link(
        fn ->
          %{
            receipts: %{},
            ledger: :ok,
            harness: :ok,
            meta: %{"status" => "QUEUED"},
            submitted: false
          }
        end,
        name: __MODULE__
      )
    end

    def child_spec(arg), do: %{id: __MODULE__, start: {__MODULE__, :start_link, [arg]}}
    def get(key), do: Agent.get(__MODULE__, &Map.fetch!(&1, key))
    def put(key, value), do: Agent.update(__MODULE__, &Map.put(&1, key, value))
  end

  defmodule FakeLedger do
    def enabled?, do: true

    def seed_receipt(id, tool, outcome, detail, correlation) do
      with :ok <- World.get(:ledger) do
        receipt = %{
          "tool" => tool,
          "outcome" => outcome,
          "detail" => detail,
          "correlation_id" => correlation
        }

        World.put(:receipts, Map.put(World.get(:receipts), id, receipt))
      end
    end

    def receipts_for_correlation(correlation, _limit) do
      with :ok <- World.get(:ledger) do
        {:ok, for({_, r} <- World.get(:receipts), r["correlation_id"] == correlation, do: r)}
      end
    end
  end

  defmodule FakeHarness do
    def propose(_graph, _node, _title, _owner), do: answer()
    def activate(_node_id), do: answer()
    def hold(_node_id, _reason), do: answer()
    def land(_node_id, _ref), do: answer()

    defp answer do
      case World.get(:harness) do
        :ok -> {:ok, %{}}
        :raise -> raise "harness down"
        {:error, _} = error -> error
      end
    end
  end

  defmodule FakeProvider do
    def submit(prompt, _opts) do
      World.put(:submitted, true)
      {:ok, "dsp-" <> prompt}
    end

    def fetch(_id), do: {:ok, World.get(:meta)}
    def fetch_events(_id), do: []
    def extract_reply(meta, _events), do: meta["reply"] || "hello"
  end

  setup do
    start_supervised!(World)
    :ok
  end

  defp start_watcher(opts \\ []) do
    start_supervised!(
      {DispatchWait,
       [
         name: @server,
         tick_ms: 60_000,
         provider: FakeProvider,
         harness: FakeHarness,
         ledger: FakeLedger
       ] ++ opts}
    )
  end

  defp tick(node_id) do
    send(@server, {:tick, node_id})
    DispatchWait.status(node_id, @server)
  end

  test "classify: the bridge's dispatch states map to the wait's phases" do
    assert DispatchWait.classify(%{"status" => "QUEUED", "claimed_by" => ""}) == :queued
    assert DispatchWait.classify(%{"status" => "QUEUED", "claimed_by" => "seat-1"}) == :claimed
    assert DispatchWait.classify(%{"status" => "in_progress", "claimed_by" => ""}) == :claimed

    assert DispatchWait.classify(%{"status" => "completed", "claimed_by" => "seat-1"}) ==
             :completed

    assert DispatchWait.classify(%{"status" => "failed"}) == :failed
    assert DispatchWait.classify(%{"status" => "cancelled"}) == :failed
    assert DispatchWait.classify(%{}) == :queued

    # The Muse Session Provider answers in capitals.
    assert DispatchWait.classify(%{"status" => "COMPLETED"}) == :completed
    assert DispatchWait.classify(%{"status" => "FAILED"}) == :failed
    assert DispatchWait.classify(%{"status" => "CANCELLED"}) == :failed
    assert DispatchWait.classify(%{"status" => "CLAIMED"}) == :claimed
  end

  test "a ledger error keeps the wait open and the next tick finishes it" do
    pid = start_watcher()

    assert {:ok, %{"node_id" => node_id}} =
             DispatchWait.start_wait("hi", server: @server)

    World.put(:meta, %{"status" => "completed"})
    World.put(:ledger, {:error, :unavailable})

    assert %{"phase" => "queued"} = tick(node_id)
    assert Process.whereis(@server) == pid

    World.put(:ledger, :ok)
    assert %{"phase" => "landed", "reply" => "hello"} = tick(node_id)
  end

  test "a reply that is not text lands and is kept as JSON" do
    start_watcher()
    {:ok, %{"node_id" => node_id}} = DispatchWait.start_wait("hi", server: @server)
    World.put(:meta, %{"status" => "completed", "reply" => %{"answer" => 42}})

    assert %{"phase" => "landed", "reply" => ~s({"answer":42})} = tick(node_id)
  end

  test "a harness error or raise does not crash the watcher" do
    World.put(:harness, {:error, :unavailable})
    pid = start_watcher()

    assert {:ok, %{"node_id" => node_id}} =
             DispatchWait.start_wait("hi", server: @server)

    World.put(:harness, :raise)
    assert %{"phase" => "queued"} = tick(node_id)
    assert Process.whereis(@server) == pid

    World.put(:harness, :ok)
    World.put(:meta, %{"status" => "failed"})
    # One tick activates the node, the next observes the dispatch.
    tick(node_id)
    assert %{"phase" => "held"} = tick(node_id)
  end

  test "open waits are rebuilt after a restart, closed ones are not" do
    start_watcher()

    assert {:ok, %{"node_id" => node_id}} =
             DispatchWait.start_wait("hi", server: @server)

    :ok = stop_supervised(DispatchWait)
    start_watcher()

    assert [%{"node_id" => ^node_id, "phase" => "queued"}] = DispatchWait.waits(@server)

    World.put(:meta, %{"status" => "completed"})
    assert %{"phase" => "landed"} = tick(node_id)

    :ok = stop_supervised(DispatchWait)
    start_watcher()
    assert DispatchWait.waits(@server) == []
  end

  test "a bad window is refused before anything is submitted" do
    pid = start_watcher()

    for window <- ["600000", 1.5, 0, -1, 86_400_001] do
      assert {:error, why} = DispatchWait.start_wait("hi", window_ms: window, server: @server)
      assert why =~ "window_ms"
    end

    refute World.get(:submitted)
    assert DispatchWait.waits(@server) == []
    assert Process.whereis(@server) == pid
  end

  test "only the newest closed waits are kept, with bounded replies" do
    start_watcher(max_closed: 1)
    {:ok, %{"node_id" => first}} = DispatchWait.start_wait("one", server: @server)
    {:ok, %{"node_id" => second}} = DispatchWait.start_wait("two", server: @server)
    World.put(:meta, %{"status" => "completed", "reply" => String.duplicate("x", 20_000)})

    assert %{"phase" => "landed", "reply" => reply, "reply_truncated" => true} = tick(first)
    assert String.length(reply) == 16_000
    assert %{"phase" => "landed"} = tick(second)
    assert DispatchWait.status(first, @server) == nil
  end
end
