defmodule CosmoHost.Agent.RedactWiringTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Graph, Jobs, Journal, Shown, Tools, Workspace}
  alias CosmoHost.Agent.Provider.Scripted

  @moduletag :tmp_dir

  # Built at run time, so that no secret scanner trips over this file.
  @body "a1B2c3D4" |> String.duplicate(5)
  @token "ghp" <> "_" <> @body
  @key_line_1 "MIIEowIBAAKCAQEA0Z3VS5JJcds3xfnygPkD1uE9Qr7s"
  @key_line_2 "q9XvTn2LmYb4HcJ8RwKd5ZaPf6UeGo1SiNt3VxMl7Qr0"
  @begin "-----BEGIN " <> "RSA PRIVATE KEY-----"
  @key Enum.join([@begin, @key_line_1, @key_line_2, "-----END RSA PRIVATE KEY-----"], "\n")

  setup %{tmp_dir: tmp} do
    root = Path.join(tmp, "root")
    File.mkdir_p!(root)
    put_env(:agent_workspace, root)
    put_env(:agent_journal_dir, Path.join(tmp, "journal"))
    put_env(:agent_journal, Journal.Memory)
    put_env(:agent_graph, Graph.Memory)
    %{root: root, session: "agt-redact-#{System.unique_integer([:positive])}"}
  end

  describe "tool results" do
    test "a printed secret reaches neither journal, provider nor transcript", %{tmp_dir: tmp} do
      put_env(:agent_verify_calls, :enforce)
      id = open([tool("echo", "token #{@token}\n#{@key}\n")], "echo", %{}, Journal.File)
      result = run(id)

      assert %{"status" => "ok", "verify" => %{"verdict" => "verified"}} = result

      assert result["content"] =~
               "token ghp_" <> String.duplicate("*", byte_size(@body)) <> "\n"

      # What a subscriber was sent, still in the mailbox.
      {:messages, events} = Process.info(self(), :messages)
      assert Enum.any?(events, &match?({:agent_event, ^id, %{"kind" => "tool_result"}}, &1))
      {:ok, transcript} = Agent.transcript(id)

      seen = [
        File.read!(Path.join([tmp, "journal", id, "journal.log"])),
        inspect(Scripted.requests(), limit: :infinity, printable_limit: :infinity),
        inspect(transcript, limit: :infinity, printable_limit: :infinity),
        inspect(events, limit: :infinity, printable_limit: :infinity)
      ]

      for text <- seen, secret <- [@body, @key_line_1, @key_line_2] do
        refute text =~ secret
      end
    end

    test "a carried skill file is delivered byte for byte" do
      {:ok, _entry, file} = CosmoHost.Skills.carried("commands/audit")
      tools = Enum.filter(Tools.default(), &(&1.name == "skill_read"))
      id = open(tools, "skill_read", %{"id" => "commands/audit"})

      assert %{"content" => content, "verify" => %{"verdict" => "verified"}} = run(id)
      assert Jason.decode!(content)["content"] == file
    end

    test "the model gets what a skill tool returns byte for byte; the transcript masks it" do
      put_env(:agent_verify_calls, :record)
      output = "Authorization: Bearer #{@body}\n"
      skill = Map.put(tool("echo", output), :verify, "skill")
      id = open([skill], "echo", %{"id" => "commands/audit"})

      assert %{"content" => shown} = run(id)
      refute shown =~ @body
      assert [_, request] = Scripted.requests()
      assert Enum.any?(request.messages, &(Map.get(&1, :content) == output))
    end
  end

  describe "jobs" do
    test "shell output cut inside a token or a key shows neither", %{
      root: root,
      session: session
    } do
      # The last 30,000 bytes start ten bytes before the end of the secret.
      for {secret, hidden} <- [{@token, binary_part(@body, 30, 10)}, {@key, @key_line_2}] do
        filler = String.duplicate(".", 30_000 - byte_size(hidden) - 40)
        tail = if secret == @key, do: "\n-----END RSA PRIVATE KEY-----\n", else: "\n"
        head = String.replace_suffix(secret, "\n-----END RSA PRIVATE KEY-----", "")
        File.write!(Path.join(root, "out"), [head, tail, filler, String.duplicate("\n", 20)])

        assert {:ok, %{stdout: %{data: data, lost: lost}}} =
                 Jobs.run(session, root, "cat out", 20_000)

        assert lost > 0
        refute data =~ binary_part(hidden, byte_size(hidden) - 6, 6)
      end
    end

    test "a notice cut inside a token shows none of it, also next to non-UTF-8 bytes", %{
      root: root
    } do
      reply = {:ok, %{stop: "end", text: "noted", calls: [], usage: nil}}
      start_supervised!({Scripted, [reply]})
      {:ok, session} = Agent.open_session(provider: Scripted, tools: [])
      :ok = Agent.subscribe_turns()

      # The last 4,000 bytes start inside the token.
      filler = String.duplicate(".", 3_980)
      File.write!(Path.join(root, "out"), [@token, "\n", <<0xFF, 0xFE>>, filler, "\n"])

      assert {:ok, id} = Jobs.start(session, root, "cat out # #{@token}", 20_000)
      assert_receive {:agent_turn, ^session, %{"completed" => true}}, 20_000

      assert [request] = Scripted.requests()
      assert %{content: content} = List.last(request.messages)
      assert content =~ id
      assert content =~ "exit status 0"
      assert content =~ filler
      refute content =~ binary_part(@body, 30, 10)
      refute content =~ @body
    end
  end

  describe "workspace" do
    setup %{root: root} do
      data = "a = 1\n#{@key}\nb = 2\n"
      file = Path.join(root, "key.txt")
      File.write!(file, data)
      %{key_file: file, data: data, hash: sha(data)}
    end

    test "a read that starts inside a key block shows no key byte", %{
      session: session,
      hash: hash
    } do
      assert {:ok, text} = Workspace.read(session, "key.txt", 4, 2)
      assert text =~ "sha256: #{hash}\n"
      assert text =~ "4|" <> String.duplicate("*", byte_size(@key_line_2)) <> "\n"
      refute text =~ @key_line_2
    end

    test "a search cannot find a key body line", %{session: session} do
      assert {:ok, "no matches"} =
               Workspace.search(Regex.escape(@key_line_1), ".", nil, session)
    end

    test "masked lines cannot be replaced, the others can", %{
      session: session,
      key_file: file,
      data: data,
      hash: hash
    } do
      shown = shown(session, "key.txt")

      assert {:error, message} =
               Workspace.edit(session, "key.txt", hash, [[3, 3, "x"]], shown)

      assert message =~ "masked"

      assert {:error, message} = Workspace.write(session, "key.txt", hash, "x\n", shown)
      assert message =~ "masked"
      assert File.read!(file) == data

      assert {:ok, _} =
               Workspace.edit(session, "key.txt", hash, [[1, 1, "a = 3"], [6, 6, "b = 4"]], shown)

      assert File.read!(file) == "a = 3\n#{@key}\nb = 4\n"
    end

    # Lines 3 and 4 are masked. Only the edited range tells these apart from an
    # allowed edit: what replaces them leaves the rest of the key masked.
    test "a range that ends on a masked line is refused", %{
      session: session,
      key_file: file,
      data: data,
      hash: hash
    } do
      shown = shown(session, "key.txt")

      for edit <- [[4, 4, "#"], [3, 3, "#"], [3, 4, "#"], [2, 3, "#"]] do
        assert {:error, message} = Workspace.edit(session, "key.txt", hash, [edit], shown)
        assert message =~ "masked"
        assert File.read!(file) == data
      end
    end

    test "no edit around a key may leave its body unmasked", %{
      session: session,
      key_file: file,
      data: data,
      hash: hash
    } do
      shown = shown(session, "key.txt")

      # Lines inserted inside both markers, then both marker lines replaced.
      for edits <- [[[3, 2, "#"], [5, 4, "#"]], [[2, 2, "#"], [5, 5, "#"]]] do
        assert {:error, message} = Workspace.edit(session, "key.txt", hash, edits, shown)
        assert message =~ "masked"
        assert File.read!(file) == data
      end
    end
  end

  # What the model has been shown after reading the whole file.
  defp shown(session, path) do
    {:ok, text} = Workspace.read(session, path, 1, nil)
    row = %{"kind" => "tool_result", "name" => "workspace_read", "status" => "ok"}
    row = Map.merge(row, %{"seq" => 0, "content" => text})
    Shown.versions([%{"kind" => "assistant"}, row])
  end

  defp tool(name, output) do
    %{
      name: name,
      class: "read",
      decision: "allow",
      interruptible: false,
      ends_turn: false,
      required: [],
      description: name,
      schema: %{"type" => "object"},
      timeout_ms: 5_000,
      run: fn _args, _ctx -> {:ok, output} end
    }
  end

  # A session whose model calls `name` once and then ends its turn.
  defp open(tools, name, args, journal \\ Journal.Memory) do
    call = %{id: "c1", name: name, args: args}

    start_supervised!(
      {Scripted,
       [
         {:ok, %{stop: "tool_use", text: nil, calls: [call], usage: nil}},
         {:ok, %{stop: "end", text: "done", calls: [], usage: nil}}
       ]}
    )

    {:ok, id} =
      Agent.open_session(
        provider: Scripted,
        tools: tools,
        journal: journal,
        graph: Graph.Memory
      )

    :ok = Agent.subscribe(id)
    id
  end

  defp run(id) do
    {:ok, _input} = Agent.submit(id, "go")
    assert_receive {:agent_event, ^id, %{"kind" => "turn_end"}}, 5_000
    {:ok, transcript} = Agent.transcript(id)
    Enum.find(transcript, &(&1["kind"] == "tool_result"))
  end

  defp sha(data), do: :crypto.hash(:sha256, data) |> Base.encode16(case: :lower)

  defp put_env(key, value) do
    previous = Application.fetch_env(:cosmo_host, key)
    Application.put_env(:cosmo_host, key, value)

    on_exit(fn ->
      case previous do
        {:ok, old} -> Application.put_env(:cosmo_host, key, old)
        :error -> Application.delete_env(:cosmo_host, key)
      end
    end)
  end
end
