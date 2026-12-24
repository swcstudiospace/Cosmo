defmodule CosmoHost.Forge.RunsTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Forge.Runs

  defp run(verdict, value) do
    {:ok, run} =
      Runs.new_run(%{
        "graph_id" => "lc-forge-tool-x",
        "artefact" => "x",
        "candidate_ref" => "abc123",
        "metric_name" => "candidate_tests_passing",
        "metric_value" => value,
        "verdict" => verdict
      })
      |> Runs.validate()

    run
  end

  test "a run record validates with its defaults filled" do
    run = run("keep", 3)
    assert run["direction"] == "higher"
    assert run["recorded_at"] =~ "T"
  end

  test "invalid runs are rejected: unknown verdict, string metric, missing candidate" do
    base = %{
      "graph_id" => "g",
      "artefact" => "a",
      "candidate_ref" => "abc",
      "metric_name" => "m",
      "metric_value" => 1,
      "verdict" => "keep"
    }

    assert {:error, _} = base |> Map.put("verdict", "shrug") |> Runs.new_run() |> Runs.validate()

    assert {:error, _} =
             base |> Map.put("metric_value", "three") |> Runs.new_run() |> Runs.validate()

    assert {:error, _} = base |> Map.delete("candidate_ref") |> Runs.new_run() |> Runs.validate()
  end

  test "kept runs are the kept candidates; best_kept honours direction" do
    runs = [run("keep", 3), run("discard", 9), run("keep", 5), run("proposed-keep", 7)]
    assert Runs.kept(runs) |> Enum.map(& &1["metric_value"]) |> Enum.sort() == [3, 5]
    assert Runs.best_kept(runs)["metric_value"] == 5

    lower =
      Enum.map(runs, &Map.put(&1, "direction", "lower"))

    assert Runs.best_kept(lower)["metric_value"] == 3
  end

  test "median and MAD are the autoresearch summary statistics" do
    assert Runs.median([1, 2, 3, 4]) == 2.5
    assert Runs.median([5]) == 5
    assert Runs.mad([1, 2, 3]) == 1
    assert Runs.mad([]) == nil
    assert Runs.median([]) == nil
  end

  test "summary counts verdicts and reports the kept spread" do
    summary = Runs.summary([run("keep", 3), run("keep", 5), run("discard", 1)])
    assert summary["runs"] == 3
    assert summary["kept"] == 2
    assert summary["discarded"] == 1
    assert summary["best_kept"]["metric_value"] == 5
    assert summary["kept_mad"] == 1.0
  end
end
