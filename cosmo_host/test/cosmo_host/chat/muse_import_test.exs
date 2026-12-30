defmodule CosmoHost.Chat.MuseImportTest do
  # async: false — the store and sessions directories come from Application env.
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.Journal
  alias CosmoHost.Chat
  alias CosmoHost.Chat.{MuseImport, Transcript}

  @t0 1_797_000_000_000_000

  setup do
    base =
      Path.join(System.tmp_dir!(), "cosmo-muse-import-#{System.unique_integer([:positive])}")

    dir = Path.join(base, "sessions")
    chats = Path.join(base, "chats")
    File.mkdir_p!(dir)

    previous_sessions = Application.fetch_env(:cosmo_host, :muse_sessions_dir)
    previous_chats = Application.fetch_env(:cosmo_host, :chat_dir)
    Application.put_env(:cosmo_host, :muse_sessions_dir, dir)
    Application.put_env(:cosmo_host, :chat_dir, chats)

    on_exit(fn ->
      restore_env(:muse_sessions_dir, previous_sessions)
      restore_env(:chat_dir, previous_chats)
      File.rm_rf!(base)
    end)

    %{base: base, dir: dir, chats: chats}
  end

  defp restore_env(key, previous) do
    case previous do
      {:ok, value} -> Application.put_env(:cosmo_host, key, value)
      :error -> Application.delete_env(:cosmo_host, key)
    end
  end

  defp write!(dir, relative, contents) do
    path = Path.join(dir, relative)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, contents)
    path
  end

  defp line(map), do: Jason.encode!(map) <> "\n"
  defp jsonl(lines), do: Enum.join(lines, "")

  defp session_id(key) do
    digest = :crypto.hash(:md5, "muse:" <> key)
    "agt-" <> Base.encode16(binary_part(digest, 0, 8), case: :lower)
  end

  defp rec(sequence, payload_type, payload, opts \\ []) do
    record = %{
      "schema_version" => 1,
      "sequence" => sequence,
      "recorded_at" => @t0 + sequence * 1_000_000,
      "payload_type" => payload_type,
      "payload" => payload
    }

    case opts[:stream] do
      nil -> record
      id -> Map.put(record, "stream", %{"kind" => "session", "id" => id})
    end
  end

  defp frame(records) do
    %{
      "retained_frame" => "session_permission_transaction",
      "frame_schema_version" => 1,
      "children" =>
        records
        |> Enum.with_index()
        |> Enum.map(fn {record, index} ->
          %{"child_index" => index, "record_json" => Jason.encode!(record)}
        end)
    }
  end

  defp run_event(sequence, event, opts \\ []) do
    rec(sequence, "runtime.session", %{"kind" => "run", "event" => event}, opts)
  end

  defp user_record(sequence, text, opts \\ []) do
    rec(
      sequence,
      "runtime.user_intent.accepted",
      %{"refill_blocks" => [%{"kind" => "text", "text" => text}]},
      opts
    )
  end

  defp assistant_record(sequence, text, opts \\ []) do
    run_event(
      sequence,
      %{"kind" => "assistant_message_committed", "text" => text},
      opts
    )
  end

  test "imports retained-frame sessions with tool calls and results, and is idempotent", %{
    dir: dir
  } do
    unique = System.unique_integer([:positive])
    stream = "muse-stream-#{unique}"
    id = session_id(stream)

    records = [
      rec(
        1,
        "runtime.session.metadata",
        %{"kind" => "metadata", "record" => %{"workspace_root" => "/home/operator/code/cosmo"}},
        stream: stream
      ),
      user_record(2, "Fix the parser", stream: stream),
      assistant_record(3, "Checking the file.", stream: stream),
      run_event(
        4,
        %{
          "kind" => "assistant_tool_calls_committed",
          "tool_calls" => [
            %{
              "id" => "fc_1",
              "call_id" => "call_1",
              "name" => "Bash",
              "args" => "{\"command\":\"ls\"}"
            }
          ]
        },
        stream: stream
      ),
      run_event(
        5,
        %{
          "kind" => "tool_result_batch_committed",
          "results" => [
            %{"tool_call_id" => "call_1", "text" => "{\"exit_code\":0,\"output\":\"a.txt\"}"}
          ]
        },
        stream: stream
      ),
      assistant_record(6, "Done.", stream: stream),
      user_record(7, "Now test", stream: stream),
      assistant_record(8, "Tests pass.", stream: stream)
    ]

    contents =
      records
      |> Enum.chunk_every(3)
      |> Enum.map(fn chunk -> line(frame(chunk)) end)
      |> jsonl()

    write!(dir, "2026/12/30/meta-#{unique}/session.jsonl", contents)

    assert {:ok,
            %{imported: 1, skipped: 0, failed: 0, chats: [%{id: ^id, title: "Fix the parser"}]}} =
             MuseImport.muse()

    assert {:ok, chat} = Chat.get(id)
    assert chat.title == "Fix the parser"
    assert chat.project == "cosmo"

    assert {:ok, entries} = Agent.transcript(id)

    inputs = for %{"kind" => "input", "content" => content} <- entries, do: content
    assert inputs == ["Fix the parser", "Now test"]

    calls =
      for %{"kind" => "assistant", "calls" => calls} <- entries, call <- calls, do: call

    assert %{"id" => "call_1", "name" => "Bash", "args" => %{"command" => "ls"}} in calls

    result = Enum.find(entries, &(&1["kind"] == "tool_result"))
    assert result["name"] == "Bash"
    assert result["status"] == "ok"
    assert result["content"] =~ "exit_code"

    tool =
      entries
      |> Transcript.items()
      |> Enum.find(&(&1.kind == :tool and &1.name == "Bash"))

    assert tool.status == "ok"
    assert tool.output =~ "exit_code"
    assert tool.args == %{"command" => "ls"}

    assert {:ok, journal_records} = Journal.Memory.load(id)
    assert Enum.map(journal_records, & &1["seq"]) == Enum.to_list(1..length(journal_records))

    assert {:ok, %{imported: 0, skipped: skipped, failed: 0}} = MuseImport.muse()
    assert skipped >= 1
  end

  test "extracts the text-protocol prompt and skips JSON tool-call assistant text", %{dir: dir} do
    unique = System.unique_integer([:positive])
    session = "text-#{unique}"
    id = session_id(session)

    prompt =
      "System:\nYou are Muse.\nUser:\nActual ask\n\n---\nAssistant:\nPrevious answer"

    tool_calls_text =
      Jason.encode!(%{
        "tool_calls" => [
          %{"id" => "call_ok", "name" => "Read", "args" => %{"path" => "README.md"}}
        ]
      })

    records = [
      user_record(1, prompt),
      assistant_record(2, tool_calls_text),
      run_event(3, %{
        "kind" => "assistant_tool_calls_committed",
        "tool_calls" => [
          %{
            "id" => "fc_ok",
            "call_id" => "call_ok",
            "name" => "Read",
            "args" => %{"path" => "README.md"}
          },
          %{
            "id" => "fc_bad",
            "call_id" => "call_bad",
            "name" => "Write",
            "args" => "not-json"
          }
        ]
      }),
      run_event(4, %{
        "kind" => "tool_result_batch_committed",
        "results" => [
          %{"tool_call_id" => "call_ok", "text" => "{\"output\":\"hi\"}"},
          %{"tool_call_id" => "call_bad", "text" => "ERROR: permission denied"}
        ]
      })
    ]

    write!(dir, "2026/12/30/#{session}/session.jsonl", jsonl(Enum.map(records, &line/1)))

    assert {:ok, %{imported: 1, skipped: 0, failed: 0, chats: [%{id: ^id, title: "Actual ask"}]}} =
             MuseImport.muse()

    assert {:ok, %{project: "Muse"}} = Chat.get(id)

    assert {:ok, entries} = Agent.transcript(id)
    inputs = for %{"kind" => "input", "content" => content} <- entries, do: content
    assert inputs == ["Actual ask"]

    assistant_texts = for %{"kind" => "assistant", "text" => text} <- entries, do: text
    refute Enum.any?(assistant_texts, &String.contains?(&1, "tool_calls"))

    calls =
      for %{"kind" => "assistant", "calls" => calls} <- entries, call <- calls, do: call

    assert %{"id" => "call_ok", "name" => "Read", "args" => %{"path" => "README.md"}} in calls
    assert %{"id" => "call_bad", "name" => "Write", "args" => "not-json"} in calls

    results =
      for result <- entries,
          result["kind"] == "tool_result",
          into: %{},
          do: {result["id"], result}

    assert results["call_ok"]["name"] == "Read"
    assert results["call_ok"]["status"] == "ok"
    assert results["call_bad"]["name"] == "Write"
    assert results["call_bad"]["status"] == "failed"
  end

  test "strips a leading system-remind wrapper from the text-protocol prompt", %{dir: dir} do
    unique = System.unique_integer([:positive])
    session = "remind-#{unique}"
    id = session_id(session)

    prompt =
      "System:\nYou are Muse.\nUser:\n<system-remind>\nIMPORTANT REMINDERS:\nBe careful.\n</system-remind>\nActual ask\n\n---\nAssistant:\nPrevious answer"

    records = [user_record(1, prompt)]
    write!(dir, "2026/12/30/#{session}/session.jsonl", jsonl(Enum.map(records, &line/1)))

    assert {:ok, %{imported: 1, skipped: 0, failed: 0, chats: [%{id: ^id, title: "Actual ask"}]}} =
             MuseImport.muse()

    assert {:ok, entries} = Agent.transcript(id)
    inputs = for %{"kind" => "input", "content" => content} <- entries, do: content
    assert inputs == ["Actual ask"]
  end

  test "keeps the original user text when it is only a system-remind block", %{dir: dir} do
    unique = System.unique_integer([:positive])
    session = "remind-only-#{unique}"
    id = session_id(session)

    prompt =
      "System:\nYou are Muse.\nUser:\n<system-remind>\nIMPORTANT REMINDERS:\nBe careful.\n</system-remind>\n\n---\nAssistant:\nPrevious answer"

    reminder = "<system-remind>\nIMPORTANT REMINDERS:\nBe careful.\n</system-remind>"

    records = [user_record(1, prompt)]
    write!(dir, "2026/12/30/#{session}/session.jsonl", jsonl(Enum.map(records, &line/1)))

    assert {:ok, %{imported: 1, skipped: 0, failed: 0, chats: [%{id: ^id, title: title}]}} =
             MuseImport.muse()

    assert title == "<system-remind>"

    assert {:ok, entries} = Agent.transcript(id)
    inputs = for %{"kind" => "input", "content" => content} <- entries, do: content
    assert inputs == [reminder]
  end

  test "skips empty and malformed sessions, limits to the newest, and handles a missing directory",
       %{base: base, dir: dir} do
    unique = System.unique_integer([:positive])

    empty_path = "2026/12/28/empty-#{unique}/session.jsonl"
    write!(dir, empty_path, "")

    malformed =
      jsonl([
        "not json at all\n",
        line(
          run_event(1, %{
            "kind" => "assistant_tool_calls_committed",
            "tool_calls" => [%{"call_id" => "call_x", "name" => "Bash", "args" => "{}"}]
          })
        ),
        line(
          run_event(2, %{
            "kind" => "tool_result_batch_committed",
            "results" => [%{"tool_call_id" => "call_x", "text" => "ok"}]
          })
        )
      ])

    write!(dir, "2026/12/28/malformed-#{unique}/session.jsonl", malformed)

    older = "older-#{unique}"
    older_id = session_id(older)

    write!(
      dir,
      "2026/12/29/#{older}/session.jsonl",
      jsonl([
        line(user_record(1, "Older chat")),
        line(assistant_record(2, "Old reply"))
      ])
    )

    newer = "newer-#{unique}"
    newer_id = session_id(newer)

    write!(
      dir,
      "2026/12/30/#{newer}/session.jsonl",
      jsonl([
        line(
          rec(
            1,
            "runtime.session.metadata",
            %{"kind" => "metadata", "record" => %{"workspace_root" => "/tmp"}}
          )
        ),
        line(user_record(2, "Newer chat")),
        line(assistant_record(3, "New reply"))
      ])
    )

    assert {:ok,
            %{imported: 1, skipped: 0, failed: 0, chats: [%{id: ^newer_id, title: "Newer chat"}]}} =
             MuseImport.muse(dir, limit: 1)

    assert {:error, :not_found} = Chat.get(older_id)
    assert {:ok, %{project: "Muse"}} = Chat.get(newer_id)

    assert {:ok, %{imported: 0, skipped: 0, failed: 0, chats: []}} =
             MuseImport.muse(dir, limit: 0)

    assert {:ok,
            %{
              imported: 1,
              skipped: skipped,
              failed: 0,
              chats: [%{id: ^older_id, title: "Older chat"}]
            }} =
             MuseImport.muse()

    assert skipped >= 3

    assert {:ok, %{imported: 0, skipped: 0, failed: 0, chats: []}} =
             MuseImport.muse(Path.join(base, "does-not-exist"))
  end
end
