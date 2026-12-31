defmodule CosmoHost.Agent.SpillTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent.{BlobStore, Compaction, Journal, Spill}

  setup do
    dir =
      Path.join(
        System.tmp_dir!(),
        "spill-test-#{System.unique_integer([:positive])}"
      )

    previous = Application.get_env(:cosmo_host, :agent_blob_dir)
    Application.put_env(:cosmo_host, :agent_blob_dir, dir)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:cosmo_host, :agent_blob_dir, previous),
        else: Application.delete_env(:cosmo_host, :agent_blob_dir)

      File.rm_rf!(dir)
    end)

    {:ok, dir: dir}
  end

  defp big, do: String.duplicate("abcdefghij", 400)

  defp entry(content, fields \\ []) do
    Map.merge(
      %{
        "kind" => "tool_result",
        "id" => "c1",
        "name" => "dump",
        "status" => "ok",
        "content" => content
      },
      Map.new(fields, fn {key, value} -> {to_string(key), value} end)
    )
  end

  test "a small result is left inline" do
    assert {same, nil} = Spill.maybe_spill(entry("small"), [])
    assert same["content"] == "small"
  end

  test "a large result is spilled to a bounded reference plus a spill record" do
    content = big()
    assert {spilled, record} = Spill.maybe_spill(entry(content), threshold: 1_000)

    assert record["kind"] == "spill"
    assert record["ref"] == BlobStore.digest(content)
    assert record["bytes"] == byte_size(content)
    assert record["name"] == "dump"
    assert record["call_id"] == "c1"
    assert record["kept_bytes"] == byte_size(spilled["content"])

    assert spilled["spill"]["sha256"] == record["ref"]
    assert spilled["spill"]["bytes"] == byte_size(content)
    assert byte_size(spilled["content"]) <= 512 + 200

    assert spilled["content"] =~
             "[spilled tool output: 4000 bytes in the spill store, ref sha256:"

    assert String.starts_with?(spilled["content"], "abcdefghij")

    # The reference resolves back to the full body, both ways.
    assert Spill.fetch(record["ref"]) == {:ok, content}
    assert BlobStore.content(spilled) == content
    assert Spill.context_content(spilled) == spilled["content"]
  end

  test "an already-spilled entry is a no-op" do
    assert {spilled, _record} = Spill.maybe_spill(entry(big()), threshold: 1_000)
    assert {^spilled, nil} = Spill.maybe_spill(spilled, [])
  end

  test "a blobbed entry reuses its digest instead of re-storing" do
    content = big()
    assert {:ok, blobbed} = BlobStore.externalize(entry(content))
    assert blobbed["blob"]

    assert {spilled, record} = Spill.maybe_spill(blobbed, threshold: 1_000)
    assert record["ref"] == blobbed["blob"]["sha256"]
    refute Map.has_key?(spilled, "blob")
    assert BlobStore.content(spilled) == content
  end

  test "the threshold is configurable" do
    assert {_spilled, nil} = Spill.maybe_spill(entry("x"), threshold: 1)
    assert {_spilled, record} = Spill.maybe_spill(entry("xy"), threshold: 1)
    assert record["bytes"] == 2
  end

  test "references/1 enumerates the spills of a session" do
    {one, record_one} = Spill.maybe_spill(entry(big()), threshold: 1_000)
    {two, record_two} = Spill.maybe_spill(entry(big(), id: "c2"), threshold: 1_000)
    records = [one, record_one, two, record_two, %{"kind" => "input", "content" => "hi"}]

    assert Enum.map(Spill.references(records), & &1["ref"]) == [record_one["ref"]]
  end

  test "without a recall the provider sees the bounded reference" do
    {spilled, record} = Spill.maybe_spill(entry(big()), threshold: 1_000)
    records = [%{"kind" => "input", "content" => "q"}] ++ [spilled, record]

    assert [tool] = Compaction.messages(records) |> Enum.filter(&(&1.role == "tool"))
    assert tool.content == spilled["content"]
  end

  test "a recall re-injects the full body at assembly" do
    session = "agt-spill-#{System.unique_integer([:positive])}"
    {spilled, record} = Spill.maybe_spill(entry(big()), threshold: 1_000)

    base = [
      %{"kind" => "input", "content" => "q", "seq" => 1},
      Map.put(spilled, "seq", 2),
      Map.put(record, "seq", 3)
    ]

    :ok = Journal.Memory.append(session, base)

    assert :ok = Spill.recall(session, record["ref"], Journal.Memory)

    assert {:ok, stored} = Journal.Memory.load(session)
    assert Enum.any?(stored, &(&1["kind"] == "spill_recall" and &1["ref"] == record["ref"]))
    assert [tool] = Compaction.messages(stored) |> Enum.filter(&(&1.role == "tool"))
    assert tool.content == big()

    assembled = Enum.find(Spill.assemble(stored), &(&1["kind"] == "tool_result"))
    assert assembled["content"] == big()
    assert assembled["recalled"] == record["ref"]
    refute Map.has_key?(assembled, "spill")
  end

  test "an unknown reference cannot be recalled" do
    session = "agt-spill-#{System.unique_integer([:positive])}"
    :ok = Journal.Memory.append(session, [%{"kind" => "input", "content" => "q"}])

    assert {:error, :unknown_ref} =
             Spill.recall(session, String.duplicate("0", 64), Journal.Memory)
  end

  test "the re-injection budget is shared across spills in journal order" do
    {one, record_one} = Spill.maybe_spill(entry(big(), id: "c1"), threshold: 1_000)

    {two, record_two} =
      Spill.maybe_spill(entry(String.duplicate("klmnopqrst", 400), id: "c2"),
        threshold: 1_000
      )

    recall = fn ref, seq -> %{"kind" => "spill_recall", "ref" => ref, "seq" => seq} end

    records = [
      Map.put(one, "seq", 1),
      Map.put(record_one, "seq", 2),
      Map.put(two, "seq", 3),
      Map.put(record_two, "seq", 4),
      recall.(record_one["ref"], 5),
      recall.(record_two["ref"], 6)
    ]

    assembled = Spill.assemble(records, reinject_budget: 4_000)
    by_seq = Map.new(assembled, &{&1["seq"], &1})

    assert by_seq[1]["content"] == big()
    assert by_seq[3]["spill"]["sha256"] == record_two["ref"]
  end

  test "a budget smaller than the clip marker still bounds the injection" do
    # F-7: the injected body never exceeds the budget, marker included.
    {spilled, record} = Spill.maybe_spill(entry(big()), threshold: 1_000)

    records = [
      Map.put(spilled, "seq", 1),
      Map.put(record, "seq", 2),
      %{"kind" => "spill_recall", "ref" => record["ref"], "seq" => 3}
    ]

    assembled = Spill.assemble(records, reinject_budget: 10)
    entry = Enum.find(assembled, &(&1["kind"] == "tool_result"))
    assert byte_size(entry["content"]) <= 10
  end

  test "duplicate spills of one digest are charged to the budget once" do
    # F-8: two records of the same spilled body both re-enter in full
    # under a budget that holds the body once.
    {one, record_one} = Spill.maybe_spill(entry(big(), id: "c1"), threshold: 1_000)
    {two, record_two} = Spill.maybe_spill(entry(big(), id: "c2"), threshold: 1_000)
    assert record_one["ref"] == record_two["ref"]

    records = [
      Map.put(one, "seq", 1),
      Map.put(record_one, "seq", 2),
      Map.put(two, "seq", 3),
      Map.put(record_two, "seq", 4),
      %{"kind" => "spill_recall", "ref" => record_one["ref"], "seq" => 5}
    ]

    assembled = Spill.assemble(records, reinject_budget: 4_000)
    bodies = for r <- assembled, r["kind"] == "tool_result", do: r["content"]
    assert bodies == [big(), big()]
  end

  test "an oversized re-injection is clipped to the budget, not dropped" do
    {spilled, record} = Spill.maybe_spill(entry(big()), threshold: 1_000)

    records = [
      Map.put(spilled, "seq", 1),
      Map.put(record, "seq", 2),
      %{"kind" => "spill_recall", "ref" => record["ref"], "seq" => 3}
    ]

    assembled = Spill.assemble(records, reinject_budget: 100)
    entry = Enum.find(assembled, &(&1["kind"] == "tool_result"))
    assert byte_size(entry["content"]) == 100
    assert entry["content"] =~ "[re-injection clipped to the assembly budget]"
  end
end
