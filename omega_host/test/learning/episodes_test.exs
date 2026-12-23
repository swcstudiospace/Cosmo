defmodule OmegaHost.Learning.EpisodesTest do
  use ExUnit.Case, async: false

  alias OmegaHost.Learning
  alias OmegaHost.Learning.Episodes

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
  end

  test "closing an unknown episode is an error, not a crash" do
    assert {:error, _} = Learning.close_episode("lc-no-such-episode")
  end
end
