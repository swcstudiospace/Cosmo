defmodule CosmoHost.Learning.EpisodesTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Learning
  alias CosmoHost.Learning.Episodes

  test "episode open/close over the live registry (ledger disabled in test env)" do
    id = "lc-test-episode-#{:os.system_time(:millisecond)}"

    assert {:ok, ep} =
             Learning.open_episode(%{
               "episode_id" => id,
               "task_class" => "ops",
               "surface" => "omega-host",
               "principal" => "test-seat",
               "task_shape" => %{"capability_tags" => ["kept-tools.read"]}
             })

    assert ep["state"] == "open"
    assert Episodes.companion_graph(id) in ep["graph_ids"]

    Learning.note_invocation(id, "qua_secret_scan", "ok")
    Learning.note_invocation(id, "qua_secret_scan", "ok")
    Learning.note_invocation(id, "lead_roster_status", "ok")

    assert {:ok, result} = Learning.close_episode(id)
    closed = result["episode"]
    assert closed["state"] == "closed"

    inv = Map.new(closed["invocations"], &{&1["tool"], &1})
    assert inv["qua_secret_scan"]["count"] == 2
    assert inv["lead_roster_status"]["outcomes"] == %{"ok" => 1}

    assert {:ok, fetched} = Episodes.get_episode(id)
    assert fetched["state"] == "closed"

    assert {:error, _} = Learning.close_episode(id)
  end

  @tag :tmp_dir
  @tag :capture_log
  test "a close that cannot be written is an error and can be retried", %{tmp_dir: tmp} do
    {:ok, down} = Agent.start_link(fn -> true end)

    CosmoHost.TestDatabend.start!(tmp, fn sql ->
      if sql =~ "INSERT INTO continuum_episodes" and sql =~ "'closed'" and Agent.get(down, & &1),
        do: {:error, "ledger down"},
        else: []
    end)

    id = "lc-test-write-#{System.unique_integer([:positive])}"
    assert {:ok, _} = Learning.open_episode(%{"episode_id" => id, "task_class" => "ops"})

    assert {:error, {:close_not_written, "ledger down"}} = Learning.close_episode(id)

    Agent.update(down, fn _ -> false end)
    assert {:ok, _} = Learning.close_episode(id)

    # Written, so dropped from the process.
    refute Map.has_key?(:sys.get_state(Episodes), id)
  end

  test "closing an unknown episode is an error, not a crash" do
    assert {:error, _} = Learning.close_episode("lc-no-such-episode")
  end
end
