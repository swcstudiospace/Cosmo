defmodule CosmoHost.Agent.SessionModelTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{BlobStore, Compaction, History, Journal, SessionIndex}
  alias CosmoHost.Agent.Provider.Scripted

  @moduletag :capture_log

  setup do
    previous_journal = Application.fetch_env(:cosmo_host, :agent_journal)
    previous_blob_dir = Application.fetch_env(:cosmo_host, :agent_blob_dir)
    previous_threshold = Application.fetch_env(:cosmo_host, :agent_blob_threshold_bytes)
    Application.put_env(:cosmo_host, :agent_journal, Journal.Memory)

    blob_dir =
      Path.join(
        System.tmp_dir!(),
        "cosmo-blobs-#{System.pid()}-#{System.unique_integer([:positive])}"
      )

    Application.put_env(:cosmo_host, :agent_blob_dir, blob_dir)

    on_exit(fn ->
      restore(:agent_journal, previous_journal)
      restore(:agent_blob_dir, previous_blob_dir)
      restore(:agent_blob_threshold_bytes, previous_threshold)
      File.rm_rf!(blob_dir)
    end)

    %{blob_dir: blob_dir}
  end

  defp restore(key, {:ok, value}), do: Application.put_env(:cosmo_host, key, value)
  defp restore(key, :error), do: Application.delete_env(:cosmo_host, key)

  defp session_id(prefix) do
    id = "agt-#{prefix}-#{System.unique_integer([:positive])}"
    on_exit(fn -> Elixir.Agent.update(Journal.Memory, &Map.delete(&1, id)) end)
    id
  end

  defp append(id, entries) do
    stamped =
      entries
      |> Enum.with_index(1)
      |> Enum.map(fn {entry, seq} ->
        Map.merge(entry, %{
          "seq" => entry["seq"] || seq,
          "at" => "2026-01-01T00:00:0#{seq}Z",
          "turn" => entry["turn"] || 1
        })
      end)

    :ok = Journal.Memory.append(id, stamped)
    stamped
  end

  defp input(content, extra \\ %{}),
    do: Map.merge(%{"kind" => "input", "content" => content}, extra)

  defp assistant(text, calls \\ []),
    do: %{"kind" => "assistant", "text" => text, "calls" => calls}

  defp tool_result(id, content),
    do: %{
      "kind" => "tool_result",
      "id" => id,
      "name" => "read",
      "status" => "ok",
      "content" => content
    }

  defp load(id) do
    {:ok, records} = Journal.Memory.load(id)
    records
  end

  # --- 1. Branched session model -----------------------------------------

  test "a flat journal is the default branch and stays compatible" do
    id = session_id("flat")
    records = append(id, [input("hello"), assistant("hi there")])

    assert Journal.default_branch() == "main"
    assert Enum.all?(records, &(Journal.branch_of(&1) == "main"))
    assert Journal.records_on(records) == records
    assert Journal.records_on(records, nil) == records
    assert Journal.records_on(records, "main") == records

    messages = Compaction.messages(records)
    assert Enum.map(messages, & &1.content) == ["hello", "hi there"]
    assert Compaction.messages(records, branch: "main") == messages

    assert {:ok, [%{"branch" => "main", "parent" => nil, "records" => 2}]} =
             Journal.branches(Journal.Memory, id)
  end

  test "a fork sees its parent up to its fork point and only its own records after" do
    id = session_id("fork")

    append(id, [
      input("base question"),
      assistant("base answer")
    ])

    assert {:ok, %{"branch" => "fork", "parent" => "main", "from_seq" => 2}} =
             Journal.create_branch(Journal.Memory, id, "fork")

    append(id, [
      input("fork only", %{"seq" => 4, "branch" => "fork"}),
      input("main only", %{"seq" => 5})
    ])

    records = load(id)

    main_contents =
      records |> Journal.records_on("main") |> Compaction.messages() |> Enum.map(& &1.content)

    fork_contents = records |> Compaction.messages(branch: "fork") |> Enum.map(& &1.content)

    assert "main only" in main_contents
    refute "fork only" in main_contents
    assert "fork only" in fork_contents
    refute "main only" in fork_contents
    assert "base question" in fork_contents

    assert {:ok, branches} = Journal.branches(Journal.Memory, id)
    assert Enum.map(branches, & &1["branch"]) == ["main", "fork"]

    assert {:error, :branch_exists} = Journal.create_branch(Journal.Memory, id, "fork")
    assert {:error, :invalid_branch} = Journal.create_branch(Journal.Memory, id, "../bad")

    assert {:error, :unknown_branch} =
             Journal.create_branch(Journal.Memory, id, "child", parent: "nope")
  end

  test "a rewind marker hides later records without deleting them and is branch-local" do
    id = session_id("rewind")
    append(id, [input("one"), input("two"), input("three")])

    assert {:ok, %{"kind" => "rewind", "branch" => "main", "to_seq" => 1, "seq" => 4}} =
             Journal.rewind(Journal.Memory, id, 1)

    records = load(id)
    assert length(records) == 4
    assert Enum.map(records, & &1["seq"]) == [1, 2, 3, 4]

    main = Journal.records_on(records, "main")
    contents = main |> Compaction.messages() |> Enum.map(& &1.content)
    assert contents == ["one"]

    append(id, [input("after rewind", %{"seq" => 5, "turn" => 2})])
    records = load(id)
    contents = records |> Compaction.messages(branch: "main") |> Enum.map(& &1.content)
    assert contents == ["one", "after rewind"]

    assert {:ok, %{"branch" => "side", "parent" => "main", "from_seq" => 5}} =
             Journal.create_branch(Journal.Memory, id, "side")

    assert {:ok, %{"kind" => "rewind", "branch" => "side", "to_seq" => 1}} =
             Journal.rewind(Journal.Memory, id, 1, branch: "side")

    records = load(id)
    side_contents = records |> Compaction.messages(branch: "side") |> Enum.map(& &1.content)
    assert side_contents == ["one"]
    # The main branch keeps its post-rewind record.
    assert "after rewind" in (records
                              |> Compaction.messages(branch: "main")
                              |> Enum.map(& &1.content))

    # No record was ever deleted.
    assert length(records) == 7

    assert {:error, :unknown_seq} = Journal.rewind(Journal.Memory, id, 999)
    assert {:error, :invalid_seq} = Journal.rewind(Journal.Memory, id, -1)
    assert {:error, :unknown_branch} = Journal.rewind(Journal.Memory, id, 1, branch: "missing")
  end

  # --- 2. Windowed reads --------------------------------------------------

  test "Agent.transcript is branch-aware and windowed and Agent.rewind records a marker" do
    id = session_id("transcript")
    append(id, [input("alpha"), input("beta"), input("gamma")])

    assert {:ok, [%{"content" => "beta"}, %{"content" => "gamma"}]} =
             Agent.transcript(id, tail: 2)

    assert {:ok, [%{"content" => "beta"}]} =
             Agent.transcript(id, tail: 2, offset: 0, limit: 1)

    assert {:ok, %{"kind" => "rewind"}} = Agent.rewind(id, 1)
    assert {:ok, [%{"content" => "alpha"}]} = Agent.transcript(id)
    assert {:ok, [%{"content" => "alpha"}]} = Agent.transcript(id, branch: "main")

    assert {:ok, %{"branch" => "exp", "parent" => "main", "from_seq" => 1}} =
             Agent.create_branch(id, "exp", from_seq: 1)

    append(id, [input("experiment", %{"seq" => 6, "branch" => "exp"})])

    assert {:ok, exp} = Agent.transcript(id, branch: "exp")
    assert Enum.map(exp, & &1["content"]) == ["alpha", "experiment"]

    assert {:ok, branches} = Agent.branches(id)
    assert Enum.map(branches, & &1["branch"]) == ["main", "exp"]
  end

  test "History lists and queries windows with absolute rows and cursors" do
    id = session_id("history")

    append(id, [
      input("first needle"),
      input("second"),
      assistant("third needle"),
      tool_result("c1", "fourth")
    ])

    assert {:ok, %{"messages" => page1, "total" => 2} = first} =
             History.run(%{"tail" => 2, "limit" => 1}, Journal.Memory, id)

    assert [%{"row" => 2, "role" => "assistant", "preview" => preview}] = page1
    assert preview =~ "third needle"
    assert first["next_cursor"] == "offset:1"

    assert {:ok, %{"messages" => [%{"row" => 3, "role" => "tool"}]}} =
             History.run(%{"tail" => 2, "limit" => 1, "cursor" => "offset:1"}, Journal.Memory, id)

    # Query windows return at most `limit` matches and a cursor for the rest.
    assert {:ok, %{"matches" => [%{"row" => 0}], "total" => 2, "next_cursor" => "offset:1"}} =
             History.run(%{"query" => "needle", "limit" => 1}, Journal.Memory, id)

    assert {:ok, %{"matches" => [%{"row" => 2}], "total" => 2}} =
             History.run(
               %{"query" => "needle", "limit" => 1, "cursor" => "offset:1"},
               Journal.Memory,
               id
             )

    # Tail limits the query window too: only the last two messages.
    assert {:ok, %{"matches" => [%{"row" => 2}], "total" => 1}} =
             History.run(%{"query" => "needle", "tail" => 2}, Journal.Memory, id)
  end

  # --- 3. Full-text session index ----------------------------------------

  test "SessionIndex rebuilds from the journal, ranks hits and carries snippets and matches" do
    id = session_id("index")

    append(id, [
      input("alpha beta together"),
      input("alpha alpha alpha"),
      %{"kind" => "summary", "text" => "summary alpha beta", "through" => 2, "input" => nil}
    ])

    assert {:ok, index} = SessionIndex.rebuild(Journal.Memory, sessions: [id])
    assert {:ok, hits} = SessionIndex.search(index, "alpha beta", limit: 10)

    # All query tokens must match; the newer summary wins the tie.
    assert Enum.map(hits, & &1["kind"]) == ["summary", "input"]
    assert Enum.all?(hits, &(&1["snippet"] =~ "alpha"))
    assert Enum.all?(hits, &(is_list(&1["matches"]) and &1["matches"] != []))
    assert Enum.all?(hits, &(&1["score"] > 0))

    assert {:ok, [top, second]} = SessionIndex.search(index, "alpha", limit: 2)
    # Higher term frequency ranks first; the newer summary wins the tie below it.
    assert top["text"] == "alpha alpha alpha"
    assert second["text"] == "summary alpha beta"

    # The index is a query snapshot; rebuilding picks up new records.
    append(id, [input("fresh unique-marker", %{"seq" => 4})])
    assert {:ok, []} = SessionIndex.search(index, "unique-marker")

    assert {:ok, new_index} = SessionIndex.rebuild(Journal.Memory, sessions: [id])

    assert {:ok, [%{"kind" => "input", "text" => "fresh unique-marker"}]} =
             SessionIndex.search(new_index, "unique-marker")

    # Substring matching with high frequency ranks first.
    {docs, terms} = {index.docs, index.terms}
    assert is_list(docs) and is_map(terms)

    assert {:ok, [%{"session_id" => ^id, "branch" => "main"}]} =
             SessionIndex.query(Journal.Memory, "unique-marker", sessions: [id])
  end

  test "SessionIndex search is branch aware" do
    id = session_id("index-branch")
    append(id, [input("main branchmark", %{"seq" => 1})])

    :ok =
      Journal.Memory.append(id, [
        %{
          "seq" => 2,
          "at" => "t",
          "turn" => 1,
          "kind" => "branch",
          "branch" => "fork",
          "parent" => "main",
          "from_seq" => 1
        }
      ])

    :ok =
      Journal.Memory.append(id, [
        %{
          "seq" => 3,
          "at" => "t",
          "turn" => 1,
          "kind" => "input",
          "branch" => "fork",
          "content" => "fork branchmark"
        }
      ])

    :ok =
      Journal.Memory.append(id, [
        %{
          "seq" => 4,
          "at" => "t",
          "turn" => 2,
          "kind" => "input",
          "content" => "main later branchmark"
        }
      ])

    # Main sees its own later record, not the fork's; the fork inherits the
    # parent's record at its fork point but not later main records.
    assert {:ok, main_hits} =
             SessionIndex.query(Journal.Memory, "branchmark", sessions: [id])

    assert Enum.sort(Enum.map(main_hits, & &1["text"])) ==
             ["main branchmark", "main later branchmark"]

    assert {:ok, fork_hits} =
             SessionIndex.query(Journal.Memory, "branchmark", sessions: [id], branch: "fork")

    assert Enum.sort(Enum.map(fork_hits, & &1["text"])) ==
             ["fork branchmark", "main branchmark"]

    assert {:ok, hits} =
             SessionIndex.query(Journal.Memory, "branchmark", sessions: [id], branch: :all)

    assert Enum.sort(Enum.map(hits, & &1["text"])) ==
             ["fork branchmark", "main branchmark", "main later branchmark"]
  end

  # --- 4. Blob externalisation -------------------------------------------

  test "BlobStore deduplicates content by sha256 and reads it back", %{blob_dir: dir} do
    data = "oversized tool output " <> String.duplicate("x", 200)
    digest = BlobStore.digest(data)
    assert digest =~ ~r/\A[0-9a-f]{64}\z/
    assert BlobStore.digest?(digest)

    assert {:ok, %{"sha256" => ^digest, "bytes" => bytes}} = BlobStore.put(data)
    assert bytes == byte_size(data)
    path = BlobStore.path(digest)
    assert String.starts_with?(path, dir)
    assert File.regular?(path)
    assert BlobStore.exists?(digest)

    # A second identical put reuses the same file (no rewrite).
    before = File.stat!(path)
    assert {:ok, %{"sha256" => ^digest}} = BlobStore.put(data)
    assert File.stat!(path).inode == before.inode

    assert {:ok, ^data} = BlobStore.get(digest)
    assert {:error, :invalid_digest} = BlobStore.get("not-hex")
    refute BlobStore.exists?("not-hex")

    record = %{"kind" => "tool_result", "content" => data}

    externalized =
      BlobStore.maybe_externalize(record, threshold: 10)

    assert %{
             "blob" => %{"sha256" => ^digest, "bytes" => ^bytes},
             "content" => marker
           } = externalized

    assert marker =~ digest
    assert BlobStore.digest_of(externalized) == digest
    assert BlobStore.content(externalized) == data
    assert BlobStore.restore(externalized)["content"] == data
  end

  test "History and Compaction read externalized tool results back, and a session externalizes its tool result" do
    id = session_id("blob-history")
    data = "blobbed payload secret-needle " <> String.duplicate("y", 100)
    externalized = BlobStore.maybe_externalize(tool_result("c1", data), threshold: 5)
    assert is_map(externalized["blob"])
    append(id, [input("question"), externalized])

    assert {:ok, %{"matches" => [%{"row" => 1, "snippet" => snippet}]}} =
             History.run(%{"query" => "secret-needle"}, Journal.Memory, id)

    assert snippet =~ "secret-needle"

    assert {:ok, %{"text" => text}} =
             History.run(%{"id" => "c1"}, Journal.Memory, id)

    assert text =~ "secret-needle"

    [%{role: "tool", content: content}] =
      Compaction.messages(load(id)) |> Enum.filter(&(&1.role == "tool"))

    assert content == data

    # A real session run externalizes an oversized tool_result at journalling.
    Application.put_env(:cosmo_host, :agent_blob_threshold_bytes, 5)

    echo = %{
      name: "echo",
      class: "read",
      decision: "allow",
      interruptible: true,
      ends_turn: false,
      required: [],
      description: "echo",
      schema: %{"type" => "object", "properties" => %{"text" => %{"type" => "string"}}},
      timeout_ms: 5_000,
      run: fn args, _context -> {:ok, "echoed:" <> (args["text"] || "x")} end
    }

    call = %{id: "c1", name: "echo", args: %{"text" => "big"}}

    start_supervised!(
      {Scripted,
       [
         {:ok, %{stop: "tool_use", text: nil, calls: [call], usage: nil}},
         {:ok, %{stop: "end", text: "done", calls: [], usage: nil}}
       ]}
    )

    {:ok, run} =
      Agent.open_session(
        provider: Scripted,
        tools: [echo],
        journal: Journal.Memory,
        graph: CosmoHost.Agent.Graph.Memory
      )

    on_exit(fn ->
      if pid = Agent.whereis(run),
        do: DynamicSupervisor.terminate_child(CosmoHost.Agent.SessionSupervisor, pid)

      Elixir.Agent.update(Journal.Memory, &Map.delete(&1, run))
    end)

    :ok = Agent.subscribe(run)
    {:ok, _} = Agent.submit(run, "go")
    assert_receive {:agent_event, ^run, %{"kind" => "turn_end"}}, 5_000

    {:ok, records} = Journal.Memory.load(run)
    [tool] = Enum.filter(records, &(&1["kind"] == "tool_result"))
    assert %{"blob" => %{"sha256" => sha, "bytes" => bytes}} = tool
    assert bytes == byte_size("echoed:big")
    assert {:ok, "echoed:big"} = BlobStore.get(sha)
    assert tool["content"] =~ "externalized blob"
  end
end
