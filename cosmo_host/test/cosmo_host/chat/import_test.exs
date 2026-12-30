defmodule CosmoHost.Chat.ImportTest do
  # async: false — the store and projects directories come from Application env.
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.Journal
  alias CosmoHost.Chat
  alias CosmoHost.Chat.{Import, Transcript}

  setup do
    base =
      Path.join(System.tmp_dir!(), "cosmo-claude-import-#{System.unique_integer([:positive])}")

    dir = Path.join(base, "projects")
    chats = Path.join(base, "chats")
    File.mkdir_p!(dir)

    previous_projects = Application.fetch_env(:cosmo_host, :claude_projects_dir)
    previous_chats = Application.fetch_env(:cosmo_host, :chat_dir)
    Application.put_env(:cosmo_host, :claude_projects_dir, dir)
    Application.put_env(:cosmo_host, :chat_dir, chats)

    on_exit(fn ->
      restore_env(:claude_projects_dir, previous_projects)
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
    digest = :crypto.hash(:md5, "claude:" <> key)
    "agt-" <> Base.encode16(binary_part(digest, 0, 8), case: :lower)
  end

  test "imports conversations, skips empty and malformed files, and is idempotent", %{dir: dir} do
    unique = System.unique_integer([:positive])
    session = "normal-#{unique}"
    id = session_id(session)
    flat_session = "flat-#{unique}"
    flat_id = session_id(flat_session)
    cwd = "/home/operator/code/cosmo"

    normal =
      jsonl([
        line(%{
          "type" => "user",
          "isMeta" => true,
          "message" => %{"role" => "user", "content" => "meta note"},
          "sessionId" => session,
          "cwd" => cwd,
          "timestamp" => "2026-01-02T10:00:00Z"
        }),
        line(%{
          "type" => "user",
          "message" => %{"role" => "user", "content" => "Fix the parser"},
          "sessionId" => session,
          "cwd" => cwd,
          "timestamp" => "2026-01-02T10:00:01Z"
        }),
        "not json at all\n",
        line(%{
          "type" => "assistant",
          "message" => %{
            "role" => "assistant",
            "content" => [
              %{"type" => "tool_use", "id" => "c1", "name" => "Read", "input" => %{}},
              %{"type" => "text", "text" => "Inspecting the parser."},
              %{"type" => "text", "text" => "Found the bug."}
            ]
          },
          "sessionId" => session,
          "cwd" => cwd,
          "timestamp" => "2026-01-02T10:00:02Z"
        }),
        line(%{
          "type" => "assistant",
          "isSidechain" => true,
          "message" => %{"role" => "assistant", "content" => "sidechain note"},
          "sessionId" => session,
          "cwd" => cwd,
          "timestamp" => "2026-01-02T10:00:03Z"
        }),
        line(%{
          "type" => "user",
          "message" => %{"role" => "user", "content" => "Follow up please"},
          "sessionId" => session,
          "cwd" => cwd,
          "timestamp" => "2026-01-02T10:00:04Z"
        }),
        line(%{
          "type" => "assistant",
          "message" => %{"role" => "assistant", "content" => "All done."},
          "sessionId" => session,
          "cwd" => cwd,
          "timestamp" => "2026-01-02T10:00:05Z"
        })
      ])

    write!(dir, "proj-alpha/#{session}.jsonl", normal)

    malformed =
      jsonl([
        "not json\n",
        line(%{
          "type" => "user",
          "isMeta" => true,
          "message" => %{"role" => "user", "content" => "ignored meta"},
          "sessionId" => "malformed-#{unique}"
        }),
        line(%{
          "type" => "assistant",
          "isSidechain" => true,
          "message" => %{"role" => "assistant", "content" => "ignored sidechain"},
          "sessionId" => "malformed-#{unique}"
        }),
        line(%{
          "type" => "assistant",
          "message" => %{
            "role" => "assistant",
            "content" => [
              %{"type" => "tool_use", "id" => "c1", "name" => "Read", "input" => %{}}
            ]
          },
          "sessionId" => "malformed-#{unique}"
        })
      ])

    write!(dir, "proj-beta/malformed.jsonl", malformed)
    write!(dir, "proj-beta/empty.jsonl", "")

    flat =
      jsonl([
        line(%{
          "type" => "user",
          "message" => %{"role" => "user", "content" => "Flat chat"}
        }),
        line(%{
          "type" => "assistant",
          "message" => %{"role" => "assistant", "content" => "Flat reply"}
        })
      ])

    write!(dir, "#{flat_session}.jsonl", flat)

    assert {:ok, %{imported: 2, skipped: 2, failed: 0, chats: chats}} = Import.claude()
    assert length(chats) == 2
    assert %{id: id, title: "Fix the parser"} in chats
    assert %{id: flat_id, title: "Flat chat"} in chats

    assert {:ok, chat} = Chat.get(id)
    assert chat.title == "Fix the parser"
    assert chat.project == "cosmo"

    assert {:ok, flat_chat} = Chat.get(flat_id)
    assert flat_chat.title == "Flat chat"
    assert flat_chat.project == "Claude Code"

    assert {:ok, entries} = Agent.transcript(id)

    inputs =
      for %{"kind" => "input", "content" => content} <- entries, do: content

    assert inputs == ["Fix the parser", "Follow up please"]

    replies =
      for %{"kind" => "assistant", "text" => text} <- entries, do: text

    assert replies == ["Inspecting the parser.\nFound the bug.", "All done."]

    texts = Enum.map(entries, &(&1["content"] || &1["text"] || ""))
    refute Enum.any?(texts, &String.contains?(&1, "meta note"))
    refute Enum.any?(texts, &String.contains?(&1, "sidechain note"))
    refute Enum.any?(texts, &String.contains?(&1, "ignored meta"))
    refute Enum.any?(texts, &String.contains?(&1, "ignored sidechain"))

    {:ok, records} = Journal.Memory.load(id)
    assert Enum.map(records, & &1["seq"]) == Enum.to_list(1..length(records))
    assert List.first(records)["kind"] == "session"
    assert List.last(records)["kind"] == "turn_end"

    items = Transcript.items(entries)
    assert for(%{kind: :user, text: text} <- items, do: text) == inputs
    assert for(%{kind: :assistant, text: text} <- items, do: text) == replies

    assert Enum.any?(items, fn item ->
             item.kind == :tool and item.call_id == "c1" and item.name == "Read" and
               item.status == "not_executed"
           end)

    assert {:ok, %{"state" => "idle", "title" => "Fix the parser", "turn" => 2}} =
             Agent.status(id)

    assert {:ok, %{"state" => "idle", "title" => "Flat chat"}} = Agent.status(flat_id)

    # A second run imports nothing, skips the existing chats, and adds no records.
    assert {:ok, %{imported: 0, skipped: skipped, failed: 0}} = Import.claude()
    assert skipped >= 2

    assert {:ok, reloaded} = Journal.Memory.load(id)
    assert length(reloaded) == length(records)

    assert {:ok, entries_again} = Agent.transcript(id)
    assert length(entries_again) == length(entries)
  end

  test "imports tool calls and tool results as tool cards", %{dir: dir} do
    unique = System.unique_integer([:positive])
    ok_session = "tools-ok-#{unique}"
    ok_id = session_id(ok_session)
    failed_session = "tools-failed-#{unique}"
    failed_id = session_id(failed_session)
    cwd = "/home/operator/code/cosmo"

    ok_conversation =
      jsonl([
        line(%{
          "type" => "user",
          "message" => %{"role" => "user", "content" => "List files"},
          "sessionId" => ok_session,
          "cwd" => cwd,
          "timestamp" => "2026-01-02T13:00:00Z"
        }),
        line(%{
          "type" => "assistant",
          "message" => %{
            "role" => "assistant",
            "content" => [
              %{"type" => "text", "text" => "Checking."},
              %{
                "type" => "tool_use",
                "id" => "call_1",
                "name" => "Bash",
                "input" => %{"command" => "ls"}
              }
            ]
          },
          "sessionId" => ok_session,
          "cwd" => cwd,
          "timestamp" => "2026-01-02T13:00:01Z"
        }),
        line(%{
          "type" => "user",
          "message" => %{
            "role" => "user",
            "content" => [
              %{
                "type" => "tool_result",
                "tool_use_id" => "call_1",
                "content" => "a.txt\nb.txt",
                "is_error" => false
              }
            ]
          },
          "sessionId" => ok_session,
          "cwd" => cwd,
          "timestamp" => "2026-01-02T13:00:02Z"
        }),
        line(%{
          "type" => "assistant",
          "message" => %{"role" => "assistant", "content" => "Done."},
          "sessionId" => ok_session,
          "cwd" => cwd,
          "timestamp" => "2026-01-02T13:00:03Z"
        })
      ])

    failed_conversation =
      jsonl([
        line(%{
          "type" => "user",
          "message" => %{"role" => "user", "content" => "Fail"},
          "sessionId" => failed_session,
          "cwd" => cwd,
          "timestamp" => "2026-01-02T13:01:00Z"
        }),
        line(%{
          "type" => "assistant",
          "message" => %{
            "role" => "assistant",
            "content" => [
              %{
                "type" => "tool_use",
                "id" => "call_2",
                "name" => "Bash",
                "input" => %{"command" => "false"}
              }
            ]
          },
          "sessionId" => failed_session,
          "cwd" => cwd,
          "timestamp" => "2026-01-02T13:01:01Z"
        }),
        line(%{
          "type" => "user",
          "message" => %{
            "role" => "user",
            "content" => [
              %{
                "type" => "tool_result",
                "tool_use_id" => "call_2",
                "content" => "boom",
                "is_error" => true
              }
            ]
          },
          "sessionId" => failed_session,
          "cwd" => cwd,
          "timestamp" => "2026-01-02T13:01:02Z"
        }),
        line(%{
          "type" => "assistant",
          "message" => %{"role" => "assistant", "content" => "Done."},
          "sessionId" => failed_session,
          "cwd" => cwd,
          "timestamp" => "2026-01-02T13:01:03Z"
        })
      ])

    write!(dir, "tools/#{ok_session}.jsonl", ok_conversation)
    write!(dir, "tools/#{failed_session}.jsonl", failed_conversation)

    assert {:ok, %{imported: 2, skipped: 0, failed: 0}} = Import.claude()

    assert {:ok, entries} = Agent.transcript(ok_id)

    assert Enum.any?(entries, fn entry ->
             entry["kind"] == "assistant" and
               entry["calls"] == [
                 %{"id" => "call_1", "name" => "Bash", "args" => %{"command" => "ls"}}
               ]
           end)

    assert Enum.any?(entries, fn entry ->
             entry["kind"] == "tool_result" and entry["id"] == "call_1" and
               entry["name"] == "Bash" and entry["status"] == "ok" and
               entry["content"] == "a.txt\nb.txt"
           end)

    items = Transcript.items(entries)

    assert Enum.any?(items, fn item ->
             item.kind == :tool and item.name == "Bash" and item.status == "ok" and
               item.output == "a.txt\nb.txt"
           end)

    assert {:ok, failed_entries} = Agent.transcript(failed_id)

    assert Enum.any?(failed_entries, fn entry ->
             entry["kind"] == "tool_result" and entry["id"] == "call_2" and
               entry["name"] == "Bash" and entry["status"] == "failed"
           end)
  end

  test "caps a long message at 20_000 bytes on a UTF-8 boundary", %{dir: dir} do
    unique = System.unique_integer([:positive])
    session = "long-#{unique}"
    id = session_id(session)
    long = String.duplicate("é", 11_000)

    contents =
      jsonl([
        line(%{
          "type" => "user",
          "message" => %{"role" => "user", "content" => long},
          "sessionId" => session,
          "cwd" => "/tmp/import-cap",
          "timestamp" => "2026-01-02T11:00:00Z"
        }),
        line(%{
          "type" => "assistant",
          "message" => %{"role" => "assistant", "content" => "ok"},
          "sessionId" => session,
          "cwd" => "/tmp/import-cap",
          "timestamp" => "2026-01-02T11:00:01Z"
        })
      ])

    write!(dir, "cap/#{session}.jsonl", contents)

    assert {:ok, %{imported: 1, skipped: 0, failed: 0, chats: [%{id: ^id}]}} = Import.claude()

    assert %{"kind" => "input", "content" => text} =
             Agent.transcript(id) |> elem(1) |> Enum.find(&(&1["kind"] == "input"))

    assert String.valid?(text)
    assert byte_size(text) <= 20_000
    assert String.ends_with?(text, "…")

    assert {:ok, %{title: title}} = Chat.get(id)
    assert String.length(title) <= 120
  end

  test "labels imported chats with a readable project name", %{dir: dir} do
    unique = System.unique_integer([:positive])

    fixtures = [
      {"/home/operator/code/cosmo", "cosmo"},
      {"/root/src/repos/agent-substrate", "agent-substrate"},
      {"/home/administrator/claude-mem-smoke", "claude-mem-smoke"},
      {"/root/src/worktrees/ut-kb-main", "ut-kb-main"},
      {"/home/administrator/.claude-mem/observer-sessions/-51", "observer-sessions/-51"},
      {"/root/src/repos", "src/repos"},
      {"/tmp", "Claude Code"},
      {"", "Claude Code"}
    ]

    expected =
      for {{cwd, label}, index} <- Enum.with_index(fixtures) do
        session = "project-#{unique}-#{index}"
        id = session_id(session)

        contents =
          jsonl([
            line(%{
              "type" => "user",
              "message" => %{"role" => "user", "content" => "Hello #{index}"},
              "sessionId" => session,
              "cwd" => cwd,
              "timestamp" => "2026-01-02T12:00:0#{index}Z"
            }),
            line(%{
              "type" => "assistant",
              "message" => %{"role" => "assistant", "content" => "Hi"},
              "sessionId" => session,
              "cwd" => cwd,
              "timestamp" => "2026-01-02T12:01:00Z"
            })
          ])

        write!(dir, "projects-label/#{session}.jsonl", contents)
        {id, label}
      end

    assert {:ok, %{imported: count, failed: 0}} = Import.claude()
    assert count == length(expected)

    for {id, label} <- expected do
      assert {:ok, %{project: ^label}} = Chat.get(id)
    end
  end

  test "a missing directory is an empty result", %{base: base} do
    assert {:ok, %{imported: 0, skipped: 0, failed: 0, chats: []}} =
             Import.claude(Path.join(base, "does-not-exist"))
  end
end
