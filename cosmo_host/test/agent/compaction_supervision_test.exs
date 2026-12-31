defmodule CosmoHost.Agent.CompactionSupervisionTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent.{
    Compaction,
    CompactionSupervision,
    Journal,
    RefineGate
  }

  defp rec(seq, kind, fields \\ []) do
    Map.merge(
      %{"seq" => seq, "turn" => 1, "at" => "2026-01-01T00:00:00Z", "kind" => kind},
      Map.new(fields, fn {key, value} -> {to_string(key), value} end)
    )
  end

  defp journal do
    [
      rec(1, "input", content: "first question"),
      rec(2, "assistant", text: "first answer", calls: []),
      rec(3, "tool_result",
        id: "c1",
        name: "echo",
        status: "ok",
        content: String.duplicate("x", 300)
      ),
      rec(4, "input", content: "second question"),
      rec(5, "assistant", text: "second answer", calls: [])
    ]
  end

  defp plan(through \\ 3) do
    %{prompt: "summarise", through: through, input: nil, bytes: 5_000, limit: 4_000}
  end

  defp summary(through \\ 3, text \\ "the sum") do
    %{"kind" => "summary", "text" => text, "through" => through, "input" => nil}
  end

  test "a model summary is supervised as ok, with compacted and kept ranges" do
    entry = CompactionSupervision.entry(journal(), plan(), summary(), :model, arm: :threshold)

    assert entry["kind"] == "compaction_supervision"
    assert entry["through"] == 3
    assert entry["arm"] == "threshold"
    assert entry["outcome"] == "summarised"
    assert entry["verdict"] == "ok"
    assert entry["summary_bytes"] == byte_size("the sum")
    assert entry["compacted"]["records"] == 3
    assert entry["compacted"]["kinds"] == %{"input" => 1, "assistant" => 1, "tool_result" => 1}
    assert entry["compacted"]["from_seq"] == 1
    assert entry["compacted"]["to_seq"] == 3
    assert entry["compacted"]["bytes"] > 300
    assert entry["kept"]["records"] == 2
    assert entry["kept"]["bytes"] > 0
    assert entry["transcript_bytes"] == 5_000
    assert entry["limit"] == 4_000
  end

  test "a fallback digest is supervised as degraded" do
    entry = CompactionSupervision.entry(journal(), plan(), summary(), :fallback)

    assert entry["outcome"] == "digest"
    assert entry["verdict"] == "degraded"
    assert entry["arm"] == nil
  end

  test "the compacted range starts after the previous summary" do
    records = journal() ++ [summary(2, "older sum") |> Map.put("seq", 6)]

    entry = CompactionSupervision.entry(records, plan(3), summary(), :model)

    assert entry["compacted"]["records"] == 1
    assert entry["compacted"]["from_seq"] == 3
  end

  test "supervisions are read back from a journal in order" do
    first = CompactionSupervision.entry(journal(), plan(), summary(), :model)
    second = CompactionSupervision.entry(journal(), plan(), summary(), :fallback)

    records =
      journal() ++
        [Map.put(first, "seq", 6), Map.put(summary(), "seq", 7), Map.put(second, "seq", 8)]

    assert [one, two] = CompactionSupervision.supervisions(records)
    assert one["verdict"] == "ok"
    assert two["verdict"] == "degraded"
    assert CompactionSupervision.latest(records) == two
    assert CompactionSupervision.latest(journal()) == nil
  end

  test "record/7 appends the supervision beside the summary in a journal" do
    session = "agt-sup-#{System.unique_integer([:positive])}"
    records = journal()
    :ok = Journal.Memory.append(session, records)

    assert :ok =
             CompactionSupervision.record(
               session,
               records,
               plan(),
               summary(),
               :model,
               [arm: :requested],
               Journal.Memory
             )

    assert {:ok, stored} = Journal.Memory.load(session)
    assert [entry] = CompactionSupervision.supervisions(stored)
    assert entry["seq"] == 6
    assert entry["arm"] == "requested"
  end

  # ---------------------------------------------------------------
  # The refine gate over a supervised journal

  defp supervised_journal(kept_body, verdict \\ :model) do
    kept = [
      rec(6, "input", content: "second question", turn: 2),
      rec(7, "tool_result",
        id: "c2",
        name: "dump",
        status: "ok",
        content: kept_body,
        turn: 2
      ),
      rec(8, "input", content: "third question", turn: 3),
      rec(9, "assistant", text: "third answer", calls: [], turn: 3)
    ]

    records = journal() ++ kept
    supervision = CompactionSupervision.entry(records, plan(), summary(), verdict)

    records ++ [Map.merge(summary(), %{"seq" => 10}), Map.put(supervision, "seq", 11)]
  end

  test "the gate allows a large deterministic prune and the executor journals it" do
    records = supervised_journal(String.duplicate("y", 6_000))

    decision = RefineGate.decide(records)
    assert decision.verdict == :allow
    assert decision.reason == :deterministic_saving
    assert decision.candidate["action"] == "prune_kept_tool_results"
    assert decision.for_through == 3

    session = "agt-gate-#{System.unique_integer([:positive])}"
    :ok = Journal.Memory.append(session, records)

    assert {:ok, decision} = RefineGate.run(session, [], Journal.Memory)
    assert decision.verdict == :allow

    assert {:ok, stored} = Journal.Memory.load(session)
    assert [gate] = RefineGate.decisions(stored)
    assert gate["verdict"] == "allow"
    assert [refinement] = Enum.filter(stored, &(&1["kind"] == "refinement"))
    assert refinement["for_through"] == 3
    assert refinement["saving_bytes"] >= 4_000

    # One refinement per compaction: the gate now denies.
    assert RefineGate.decide(stored).reason == :already_refined

    # The executed prune takes effect at assembly: the kept body of the
    # older turn enters as a stub, the journal keeps the full body.
    messages = Compaction.messages(stored)
    tool = Enum.find(messages, &(&1.role == "tool"))
    assert tool.content =~ "[pruned tool result: dump (ok), 6000 bytes]"

    stored_tool = Enum.find(stored, &(&1["kind"] == "tool_result" and &1["seq"] == 7))
    assert byte_size(stored_tool["content"]) == 6_000
  end

  test "a degraded digest asks: the refinement costs a model call" do
    records = supervised_journal("small", :fallback)

    decision = RefineGate.decide(records)
    assert decision.verdict == :ask
    assert decision.reason == :model_cost_needs_operator
    assert decision.candidate["action"] == "resummarise"

    assert {:error, :not_allowed} = RefineGate.Executor.entries(decision)
  end

  test "a small prune saving is denied, not asked about" do
    records = supervised_journal(String.duplicate("y", 200))

    decision = RefineGate.decide(records)
    assert decision.verdict == :deny
    assert decision.reason in [:below_threshold, :nothing_to_refine]
  end

  test "a large body held only by the latest turn is not a prune saving" do
    # F-1: the prune keeps the latest turn intact, so a body in the
    # latest turn alone offers no saving — the planner must not
    # auto-allow a refinement that would prune nothing.
    kept = [
      rec(6, "input", content: "second question", turn: 2),
      rec(7, "assistant", text: "second answer", calls: [], turn: 2),
      rec(8, "input", content: "third question", turn: 3),
      rec(9, "tool_result",
        id: "c9",
        name: "dump",
        status: "ok",
        content: String.duplicate("z", 6_000),
        turn: 3
      )
    ]

    records = journal() ++ kept
    supervision = CompactionSupervision.entry(records, plan(), summary(), :model)

    records =
      records ++ [Map.merge(summary(), %{"seq" => 10}), Map.put(supervision, "seq", 11)]

    decision = RefineGate.decide(records)
    assert decision.verdict == :deny
    assert decision.reason == :nothing_to_refine
  end

  test "a below-threshold prune does not shadow the resummarise ask" do
    # F-2: degraded digest (model-cost candidate) plus a real but small
    # prune saving — the gate asks about the model call instead of
    # denying on the prune.
    records = supervised_journal(String.duplicate("y", 3_000), :fallback)

    decision = RefineGate.decide(records)
    assert decision.verdict == :ask
    assert decision.reason == :model_cost_needs_operator
    assert decision.candidate["action"] == "resummarise"
  end

  test "no supervision, no decision but a denial" do
    decision = RefineGate.decide(journal())
    assert decision.verdict == :deny
    assert decision.reason == :no_supervision
  end

  test "denials are not journalled by run/3 unless asked" do
    session = "agt-gate-#{System.unique_integer([:positive])}"
    :ok = Journal.Memory.append(session, journal())

    assert {:ok, %{verdict: :deny}} = RefineGate.run(session, [], Journal.Memory)
    assert {:ok, stored} = Journal.Memory.load(session)
    assert RefineGate.decisions(stored) == []

    assert {:ok, %{verdict: :deny}} =
             RefineGate.run(session, [record_denials: true], Journal.Memory)

    assert {:ok, stored} = Journal.Memory.load(session)
    assert [%{"verdict" => "deny"}] = RefineGate.decisions(stored)
  end
end
