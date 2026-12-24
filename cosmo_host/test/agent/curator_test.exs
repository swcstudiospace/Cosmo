defmodule CosmoHost.Agent.CuratorTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Agent.Curator
  alias CosmoHost.Learning.Efficacy

  @now ~U[2026-12-24 12:00:00Z]

  defp row(id, state, registered \\ "2026-12-01T00:00:00Z") do
    %{
      "artefact_kind" => "tool",
      "artefact_id" => id,
      "version" => "1",
      "state" => state,
      "graph_id" => "forge-" <> id,
      "registered_at" => registered
    }
  end

  defp record(alpha, beta, n, used) do
    Efficacy.new("tool", "x", "1", used)
    |> Map.merge(%{"alpha" => alpha, "beta" => beta, "n" => n})
  end

  defp deps(rows, records) do
    test = self()

    %{
      registry: fn -> {:ok, rows} end,
      efficacy: fn _kind, id, _version ->
        case records[id] do
          nil -> :none
          record -> {:ok, record}
        end
      end,
      retire: fn graph, opts ->
        send(test, {:retire, graph, opts[:reason]})
        {:ok, %{}}
      end
    }
  end

  test "proposes poor and long-unused artefacts, and leaves the rest" do
    rows = [
      row("poor", "promoted"),
      row("stale", "promoted", "2026-01-01T00:00:00Z"),
      row("good", "promoted"),
      row("fresh", "promoted"),
      row("gone", "archived", "2026-01-01T00:00:00Z")
    ]

    records = %{
      "poor" => record(2.0, 20.0, 20, "2026-12-20T00:00:00Z"),
      "good" => record(20.0, 2.0, 20, "2026-12-20T00:00:00Z")
    }

    proposed = Curator.curate(deps(rows, records), @now)

    assert Enum.map(proposed, fn {row, _} -> row["artefact_id"] end) == ["poor", "stale"]
    assert_received {:retire, "forge-poor", "curator: measured mean" <> _}
    assert_received {:retire, "forge-stale", "curator: unused for 90 days"}
    refute_received {:retire, _, _}
  end

  test "an unreadable registry proposes nothing" do
    deps = %{deps([], %{}) | registry: fn -> {:error, :disabled} end}
    assert Curator.curate(deps, @now) == []
  end

  test "a retirement waiting at its gate counts, and a refused row takes no place" do
    rows = for n <- 1..7, do: row("r#{n}", "promoted", "2026-01-01T00:00:00Z")

    deps = %{
      deps(rows, %{})
      | retire: fn
          "forge-r1", _opts -> {:refused, "already waiting at its gate"}
          _graph, _opts -> {:gated, %{}}
        end
    }

    proposed = Curator.curate(deps, @now)

    assert Enum.map(proposed, fn {row, _} -> row["artefact_id"] end) == ~w(r2 r3 r4 r5 r6)
  end
end
