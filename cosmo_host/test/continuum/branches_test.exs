defmodule CosmoHost.Continuum.BranchesTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Continuum.Branches

  @cases Path.expand("../../../kernel/conformance/cases/continuums.jsonl", __DIR__)

  defp unhex(hex), do: Base.decode16!(hex, case: :mixed)

  test "kernel correspondence: continuums.jsonl replays green against the host twin" do
    cases =
      @cases
      |> File.read!()
      |> String.split("\n", trim: true)
      |> Enum.map(&Jason.decode!/1)

    assert cases != []

    for %{"function" => function, "inputs" => inputs, "expected" => expected} = case <- cases do
      actual =
        case function do
          "branch_well_formed" ->
            [child, parent, fork_seq, parent_last_seq] = inputs
            Branches.branch_well_formed(child, parent, fork_seq, parent_last_seq)

          "confluent" ->
            [digests_a, digests_b] = inputs
            Branches.confluent(Enum.map(digests_a, &unhex/1), Enum.map(digests_b, &unhex/1))
        end

      assert actual == expected,
             "case #{case["id"]}: expected #{inspect(expected)}, got #{inspect(actual)}"
    end
  end

  test "outcome_digest ignores annotations (at, note) and binds the outcome" do
    row = %{
      "event" => "ACTIVATE",
      "from" => "proposed",
      "to" => "active",
      "origin" => "test",
      "evidence_ref" => nil,
      "at" => "t1",
      "note" => "first"
    }

    same_outcome = %{row | "at" => "t9", "note" => "annotated later"}
    other_outcome = %{row | "to" => "gated"}

    assert Branches.outcome_digest(row) == Branches.outcome_digest(same_outcome)
    refute Branches.outcome_digest(row) == Branches.outcome_digest(other_outcome)
    assert byte_size(Branches.outcome_digest(row)) == 32
  end

  test "outcome_digest binds a GATE row's question (its note is the payload) but not other notes" do
    gate = %{
      "event" => "GATE",
      "from" => "active",
      "to" => "gated",
      "origin" => "test",
      "evidence_ref" => nil,
      "at" => "t1",
      "note" => "ship it?"
    }

    other_question = %{gate | "note" => "hold off?"}
    refute Branches.outcome_digest(gate) == Branches.outcome_digest(other_question)

    hold = %{gate | "event" => "HOLD", "to" => "held", "note" => "first reason"}
    reworded = %{hold | "note" => "same stop, reworded"}
    assert Branches.outcome_digest(hold) == Branches.outcome_digest(reworded)
  end

  # -- record_branch over an injected seam --------------------------

  defp seam(overrides \\ %{}) do
    Map.merge(
      %{
        record_length: fn _parent -> {:ok, 5} end,
        insert_branch: fn child, parent, fork_seq, by, note ->
          {:ok,
           %{
             "graph_id" => child,
             "parent_graph_id" => parent,
             "fork_seq" => fork_seq,
             "recorded_by" => by,
             "note" => note
           }}
        end,
        transitions: fn _graph -> {:ok, []} end
      },
      overrides
    )
  end

  test "record_branch records a well-formed branch" do
    assert {:ok, record} =
             Branches.record_branch("child-g", "parent-g", 3, ledger: seam(), recorded_by: "test")

    assert record["parent_graph_id"] == "parent-g"
    assert record["fork_seq"] == 3
  end

  test "record_branch refuses a fork past the parent's end and a self-branch" do
    assert {:error, {:branch_not_well_formed, _}} =
             Branches.record_branch("child-g", "parent-g", 6, ledger: seam())

    assert {:error, {:branch_not_well_formed, _}} =
             Branches.record_branch("same-g", "same-g", 1, ledger: seam())

    assert {:error, {:branch_not_well_formed, _}} =
             Branches.record_branch("child-g", "parent-g", 0, ledger: seam())
  end

  test "record_branch is idempotent for the same relation and surfaces a conflict" do
    existing = %{"graph_id" => "child-g", "parent_graph_id" => "parent-g", "fork_seq" => 3}

    idempotent = seam(%{insert_branch: fn _, _, _, _, _ -> {:ok, existing} end})
    assert {:ok, ^existing} = Branches.record_branch("child-g", "parent-g", 3, ledger: idempotent)

    conflicting =
      seam(%{insert_branch: fn _, _, _, _, _ -> {:error, {:branch_conflict, existing}} end})

    assert {:error, {:branch_conflict, ^existing}} =
             Branches.record_branch("child-g", "parent-g", 3, ledger: conflicting)
  end

  test "record_branch validates graph ids before any seam call" do
    assert {:error, :invalid_input} =
             Branches.record_branch("bad id!", "parent-g", 1, ledger: seam())

    assert {:error, :invalid_input} = Branches.record_branch("child-g", "", 1, ledger: seam())
  end

  # -- check_confluence over an injected seam -----------------------

  defp row(node, seq, to, extra \\ %{}) do
    Map.merge(
      %{
        "node_id" => node,
        "seq" => seq,
        "event" => "ACTIVATE",
        "from" => "proposed",
        "to" => to,
        "origin" => "test",
        "evidence_ref" => nil,
        "at" => "t",
        "note" => ""
      },
      extra
    )
  end

  defp confluence_seam(rows_a, rows_b) do
    seam(%{
      transitions: fn
        "graph-a" -> {:ok, rows_a}
        "graph-b" -> {:ok, rows_b}
      end
    })
  end

  test "check_confluence: identical shared outcomes are confluent" do
    rows = [row("g/n", 1, "active"), row("g/m", 1, "active")]

    assert {:ok, report} =
             Branches.check_confluence("graph-a", "graph-b", ledger: confluence_seam(rows, rows))

    assert report["confluent"]
    assert report["shared_positions"] == 2
    assert report["conflicts"] == []
  end

  test "check_confluence: a divergent shared position is a named conflict" do
    a = [row("g/n", 1, "active")]
    b = [row("g/n", 1, "gated")]

    assert {:ok, report} =
             Branches.check_confluence("graph-a", "graph-b", ledger: confluence_seam(a, b))

    refute report["confluent"]
    assert report["shared_positions"] == 1
    assert [%{"node_id" => "g/n", "seq" => 1}] = report["conflicts"]
  end

  test "check_confluence validates graph ids like record_branch does" do
    assert {:error, :invalid_input} =
             Branches.check_confluence("bad/graph", "graph-b", ledger: confluence_seam([], []))

    assert {:error, :invalid_input} =
             Branches.check_confluence("graph-a", "", ledger: confluence_seam([], []))
  end

  test "check_confluence: the report is plain JSON-encodable data (digests as hex citations)" do
    a = [row("g/n", 1, "active")]
    b = [row("g/n", 1, "gated")]

    assert {:ok, report} =
             Branches.check_confluence("graph-a", "graph-b", ledger: confluence_seam(a, b))

    assert {:ok, _json} = Jason.encode(report)

    assert [%{"a" => %{"digest" => "sha256:" <> _}, "b" => %{"digest" => "sha256:" <> _}}] =
             report["conflicts"]
  end

  test "check_confluence: a GATE question divergence is a conflict and the report shows the questions" do
    a = [row("g/n", 1, "gated", %{"event" => "GATE", "from" => "active", "note" => "ship it?"})]
    b = [row("g/n", 1, "gated", %{"event" => "GATE", "from" => "active", "note" => "hold off?"})]

    assert {:ok, report} =
             Branches.check_confluence("graph-a", "graph-b", ledger: confluence_seam(a, b))

    refute report["confluent"]

    assert [
             %{
               "a" => %{"outcome" => %{"question" => "ship it?"}},
               "b" => %{"outcome" => %{"question" => "hold off?"}}
             }
           ] =
             report["conflicts"]
  end

  test "check_confluence: disjoint records are trivially confluent and say so" do
    a = [row("g/n", 1, "active")]
    b = [row("h/n", 1, "active")]

    assert {:ok, report} =
             Branches.check_confluence("graph-a", "graph-b", ledger: confluence_seam(a, b))

    assert report["confluent"]
    assert report["shared_positions"] == 0
  end

  test "check_confluence: post-fork positions are not shared positions" do
    # Same node and seq, but the graphs agree there; divergence at a
    # position only one graph holds is the branch's own business.
    a = [row("g/n", 1, "active"), row("g/n", 2, "gated")]
    b = [row("g/n", 1, "active")]

    assert {:ok, report} =
             Branches.check_confluence("graph-a", "graph-b", ledger: confluence_seam(a, b))

    assert report["confluent"]
    assert report["shared_positions"] == 1
  end
end
