# Origin: wanda
defmodule CosmoHost.Agent.GuestsTest do
  @moduledoc """
  A guest for each session, with the real executor. Nomad is a stand-in that answers the calls of
  its API, and `nomad alloc exec` a script that runs the executor on a tree of its allocation.
  """
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.Graph
  alias CosmoHost.Agent.Guests
  alias CosmoHost.Agent.Guests.Nomad
  alias CosmoHost.Agent.Jobs
  alias CosmoHost.Agent.Journal
  alias CosmoHost.Agent.Provider.Scripted
  alias CosmoHost.Agent.Shown
  alias CosmoHost.Agent.Tools
  alias CosmoHost.FakeGuestNomad

  @moduletag timeout: 120_000
  @crate Path.expand("../../native/cosmo_executor", __DIR__)

  setup_all do
    {output, status} =
      System.cmd("cargo", ["build"], cd: @crate, stderr_to_stdout: true)

    assert status == 0, output
    %{executor: Path.join(@crate, "target/debug/cosmo-executor")}
  end

  setup context do
    base = Path.join(System.tmp_dir!(), "cosmo-guests-#{System.unique_integer([:positive])}")
    host = Path.join(base, "host-workspace")
    File.mkdir_p!(host)
    on_exit(fn -> File.rm_rf!(base) end)
    token = "secret-#{System.unique_integer([:positive])}"
    {address, nomad} = FakeGuestNomad.start(base, token)
    cli = FakeGuestNomad.cli(base, context.executor)

    put_env(:agent_workspace, host)

    put_env(:agent_guests,
      cli: cli,
      nomad: [address: address, token: token, plaintext: true]
    )

    start_supervised!(Guests)

    session = "agt-guest-#{System.unique_integer([:positive])}"
    %{base: base, host: host, token: token, nomad: nomad, session: session, address: address}
  end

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

  defp dispatched(context), do: Elixir.Agent.get(context.nomad, & &1.dispatched)
  defp calls(context), do: context.base |> Path.join("calls") |> File.read!()

  defp trees(context),
    do: context.base |> Path.join("alloc-*") |> Path.wildcard() |> Enum.filter(&File.dir?/1)

  defp run(session, command) do
    assert {:ok, result} = Jobs.run(session, "/unused", command, 20_000)
    result
  end

  # The reads of the test stand in for the journal a session would keep.
  defp tool(tools, name, session, args) do
    reads = Process.get({:reads, session}, [])
    shown = Shown.versions([%{"kind" => "assistant"} | reads])
    result = Tools.lookup(tools, name).run.(args, %{session_id: session, shown: shown})

    with "workspace_read" <- name, {:ok, text} <- result do
      row = %{
        "kind" => "tool_result",
        "name" => name,
        "status" => "ok",
        "seq" => 0,
        "content" => text
      }

      Process.put({:reads, session}, [row | reads])
    end

    result
  end

  defp eventually(check, tries \\ 500) do
    cond do
      check.() ->
        true

      tries == 0 ->
        false

      true ->
        receive do
        after
          20 -> eventually(check, tries - 1)
        end
    end
  end

  test "a command runs in the session's guest, which is dispatched once and used again",
       context do
    assert %{status: {:exit, 3}, stdout: %{data: "out\n"}, stderr: %{data: "err\n"}} =
             run(context.session, "echo out; echo err >&2; echo kept > kept.txt; exit 3")

    assert run(context.session, "cat kept.txt").stdout.data == "kept\n"
    assert run(context.session <> "-other", "ls -A").stdout.data == ""

    assert [first, second] = dispatched(context)
    assert first.meta == %{"kernel" => "linux", "session" => Guests.key(context.session)}
    assert first.once != second.once
    assert File.ls!(context.host) == []

    assert calls(context) =~
             "#{context.address} #{context.token} alloc exec -namespace cosmo-guest -i -t=false" <>
               " -e none -task guest alloc-"

    assert calls(context) =~ "cosmo-executor --token-frame --sole --root /alloc/data"
    refute run(context.session, "env").stdout.data =~ context.token
  end

  test "a background job streams its output, ends at its timeout and can be killed", context do
    assert {:ok, id} = Jobs.start(context.session, "/unused", "echo a; sleep 30", 60_000)
    assert eventually(fn -> job_output(context.session, id) =~ "a\n" end)
    assert :ok = Jobs.kill(context.session, id)
    assert {:ok, %{status: :killed}} = Jobs.wait(context.session, id, 20_000)

    assert %{status: :timeout} =
             elem(Jobs.run(context.session, "/unused", "sleep 30", 300), 1)

    assert {:ok, big} =
             Jobs.start(
               context.session,
               "/unused",
               "head -c 300000 /dev/zero | tr '\\0' a",
               20_000
             )

    assert {:ok, %{status: {:exit, 0}} = result} = Jobs.wait(context.session, big, 20_000)
    assert result.stdout.lost + byte_size(result.stdout.data) + result.stdout.more == 300_000
    assert [_only] = dispatched(context)
  end

  test "a command ended by a signal exits with 128 and the signal's number", context do
    assert run(context.session, "kill -TERM $$").status == {:exit, 143}
    assert run(context.session, "kill -KILL $$").status == {:exit, 137}
    assert run(context.session, "kill -HUP $$").status == {:exit, 129}
  end

  test "a job runner that is shut down leaves no job running in the guest", context do
    assert {:ok, _id} =
             Jobs.start(context.session, "/unused", "echo $$ > pid; exec sleep 60", 120_000)

    [tree] = trees(context)
    file = Path.join(tree, "pid")
    assert eventually(fn -> File.exists?(file) and File.read!(file) =~ "\n" end)
    stat = "/proc/#{String.trim(File.read!(file))}/stat"
    assert File.exists?(stat)

    :ok = Supervisor.terminate_child(CosmoHost.Agent.Supervisor, Jobs)

    on_exit(fn -> Supervisor.restart_child(CosmoHost.Agent.Supervisor, Jobs) end)
    assert eventually(fn -> not File.exists?(stat) end)
  end

  test "a job that can no longer be followed is killed before it is reported lost" do
    for answer <- [{:ok, %{}}, {:error, "busy", "try later"}] do
      test = self()
      guest = spawn_link(fn -> fake_guest(test, answer) end)

      assert :ok =
               CosmoHost.Agent.Guests.Runner.run(test, "j1", guest, "agt-1", "sleep 60", 60_000)

      assert_received {:guest_started, "j1", {:ok, "job-1"}}
      assert_received {:asked, "job_kill", %{"job" => "job-1", "owner" => "agt-1"}}
      assert_received {:guest_done, "j1", {:lost, _why}}
    end
  end

  test "a job whose end the guest does not know is reported lost" do
    test = self()

    # What the executor sends for a lost command: no signal, and -1 for the exit code.
    result = %{
      "state" => "exited",
      "more" => false,
      "stdout_next" => 0,
      "stderr_next" => 0,
      "stdout_lost" => 0,
      "stderr_lost" => 0,
      "exit_code" => -1,
      "timed_out" => false,
      "killed" => false
    }

    guest = spawn_link(fn -> fake_guest(test, {:ok, result}) end)

    assert :ok = CosmoHost.Agent.Guests.Runner.run(test, "j1", guest, "agt-1", "true", 60_000)
    assert_received {:guest_started, "j1", {:ok, "job-1"}}
    assert_received {:guest_done, "j1", {:lost, _why}}
  end

  # A guest client that takes a job and then answers the wait for it with `answer`.
  defp fake_guest(test, answer) do
    receive do
      {:"$gen_call", {caller, _} = from, {:request, op, fields}} ->
        send(test, {:asked, op, fields})
        GenServer.reply(from, {:ok, op})

        result =
          case op do
            "job_start" -> {:ok, %{"job" => "job-1"}}
            "job_wait" -> answer
            "job_kill" -> {:ok, %{"ended_it" => true}}
          end

        send(caller, {:cosmo_guest, self(), op, {:final, result}})
        fake_guest(test, answer)
    end
  end

  test "the file tools and the shell work on the same guest tree, not the host's", context do
    File.write!(Path.join(context.host, "a.txt"), "host\n")
    session = context.session
    files = Tools.Workspace.tools()

    assert {:ok, _} =
             tool(files, "workspace_write", session, %{
               "path" => "a.txt",
               "hash" => "absent",
               "content" => "one\ntwo\n"
             })

    hash = sha("one\ntwo\n")
    assert {:ok, read} = tool(files, "workspace_read", session, %{"path" => "a.txt"})
    assert read =~ "sha256: #{hash}\nlines 1-2 of 2\n1|one\n2|two\n"

    edit = %{"path" => "a.txt", "hash" => hash, "edits" => [[2, 2, "TWO"]]}
    assert {:ok, _} = tool(files, "workspace_edit", session, edit)
    assert run(session, "cat a.txt").stdout.data == "one\nTWO\n"

    # A file the shell changed is not written over with what was read before.
    run(session, "echo moved >> a.txt")
    stale = %{edit | "hash" => sha("one\nTWO\n")}
    assert {:error, message} = tool(files, "workspace_edit", session, stale)
    assert message =~ "changed"

    run(session, "mkdir lib && echo needle > lib/b.txt")
    assert {:ok, listing} = tool(files, "workspace_list", session, %{"path" => "."})
    assert listing == "a.txt (14 bytes)\nlib/"

    assert {:ok, "lib/b.txt:1: needle"} =
             tool(files, "workspace_search", session, %{"pattern" => "needle"})

    assert File.read!(Path.join(context.host, "a.txt")) == "host\n"
  end

  test "lines that were not shown cannot be changed in a guest either", context do
    run(context.session, "printf 'a\\nb\\n' > f")
    files = Tools.Workspace.tools()

    assert {:ok, _} =
             tool(files, "workspace_read", context.session, %{"path" => "f", "limit" => 1})

    edit = %{"path" => "f", "hash" => sha("a\nb\n"), "edits" => [[2, 2, "B"]]}
    assert {:error, message} = tool(files, "workspace_edit", context.session, edit)
    assert message =~ "edit check"
  end

  test "discarding empties the tree and ends the guest", context do
    run(context.session, "echo gone > gone.txt")
    [tree] = trees(context)

    assert Guests.discard(context.session) == :ok
    assert File.ls!(tree) == []
    assert File.exists?(tree <> ".ended")
    assert Guests.discard(context.session) == :ok
    assert Guests.discard("never-used") == :ok
    assert [_only] = dispatched(context)

    assert run(context.session, "ls -A").stdout.data == ""
    assert [_first, _second] = dispatched(context)
  end

  @tag :tmp_dir
  test "a dispatch and a discard leave receipts", context do
    test = self()

    CosmoHost.TestDatabend.start!(context.tmp_dir, fn sql ->
      if sql =~ "'agent.guest'", do: send(test, {:receipt, sql})
      []
    end)

    run(context.session, "true")
    assert_receive {:receipt, dispatched}, 5_000
    assert dispatched =~ "'dispatched'"
    assert dispatched =~ "guest/" <> Guests.key(context.session)

    assert Guests.discard(context.session) == :ok
    assert_receive {:receipt, discarded}, 5_000
    assert discarded =~ "'discarded'"
  end

  test "a child session's guest is discarded when its turn ends", context do
    put_env(:agent_provider, Scripted)
    :ok = Agent.subscribe_turns()

    start_supervised!(
      {Scripted,
       [
         {:ok,
          %{
            text: "",
            calls: [%{id: "c1", name: "shell", args: %{"command" => "echo x > x.txt"}}],
            usage: %{input: 1, output: 1},
            stop: :tool_use
          }},
         {:ok, %{text: "done", calls: [], usage: %{input: 1, output: 1}, stop: :end_turn}}
       ]}
    )

    tools = for tool <- Tools.Shell.tools(), do: %{tool | decision: "allow"}

    {:ok, id} =
      Agent.open_session(
        kind: "child",
        tools: tools,
        provider: Scripted,
        journal: Journal.Memory,
        graph: Graph.Memory
      )

    {:ok, _} = Agent.submit(id, "go")
    assert_receive {:agent_turn, ^id, _summary}, 20_000

    keepers = CosmoHost.Agent.Guests.Keepers

    assert eventually(fn ->
             Enum.any?(trees(context), &File.exists?(&1 <> ".ended")) and
               DynamicSupervisor.count_children(keepers).active == 0
           end)

    [tree] = trees(context)
    assert File.ls!(tree) == []
  end

  defp restart_with(options) do
    stop_supervised!(Guests)
    put_env(:agent_guests, Application.fetch_env!(:cosmo_host, :agent_guests) ++ options)
    start_supervised!(Guests)
  end

  defp discarded?(context) do
    Enum.any?(trees(context), &File.exists?(&1 <> ".ended")) and
      DynamicSupervisor.count_children(CosmoHost.Agent.Guests.Keepers).active == 0
  end

  test "an idle guest is discarded, and the next tool use makes a new one", context do
    restart_with(idle_timeout: 200)
    run(context.session, "echo gone > gone.txt")
    [tree] = trees(context)

    assert eventually(fn -> discarded?(context) end)
    assert File.ls!(tree) == []

    assert run(context.session, "ls -A").stdout.data == ""
    assert [_first, _second] = dispatched(context)
  end

  test "a running job keeps its guest from being idle", context do
    restart_with(idle_timeout: 300)
    assert {:ok, id} = Jobs.start(context.session, "/unused", "sleep 2; echo done", 20_000)

    assert {:ok, %{status: {:exit, 0}, stdout: %{data: "done\n"}}} =
             Jobs.wait(context.session, id, 20_000)

    assert [_only] = dispatched(context)
  end

  test "a guest left by an earlier pool is discarded once idle, without being used", context do
    run(context.session, "true")
    restart_with(idle_timeout: 200)
    assert eventually(fn -> discarded?(context) end)
    assert [_only] = dispatched(context)
  end

  test "a guest survives the pool that attached to it", context do
    run(context.session, "echo kept > kept.txt")
    stop_supervised!(Guests)
    start_supervised!(Guests)
    assert run(context.session, "cat kept.txt").stdout.data == "kept\n"
    assert [_only] = dispatched(context)
  end

  test "with guests configured and no guest, nothing runs on the host", context do
    stop_supervised!(Guests)
    marker = Path.join(context.host, "ran")

    assert {:error, message} = Jobs.run(context.session, context.host, "touch #{marker}", 5_000)
    assert message =~ "guest is not available"
    assert {:error, _} = Jobs.start(context.session, context.host, "touch #{marker}", 5_000)
    refute File.exists?(marker)

    files = Tools.Workspace.tools()
    args = %{"path" => "ran", "hash" => "absent", "content" => ""}
    assert {:error, _} = tool(files, "workspace_write", context.session, args)
    refute File.exists?(marker)
  end

  test "what Nomad refuses is said to the call, without the token", context do
    stop_supervised!(Guests)
    put_env(:agent_guests, nomad: [address: context.address, token: "wrong", plaintext: true])
    start_supervised!(Guests)

    assert {:error, message} = Guests.ensure(context.session)
    assert message =~ "403"
    refute message =~ "wrong"
    assert dispatched(context) == []
  end

  test "guests are off unless configured", context do
    stop_supervised!(Guests)
    Application.delete_env(:cosmo_host, :agent_guests)

    refute Guests.enabled?()
    assert Guests.start_link([]) == :ignore
    assert Guests.discard(context.session) == :ok
    assert Jobs.sandbox("/nonexistent-for-bwrap") == :error
  end

  test "the settings file of the installer is read, and Nomad is reached over TLS", context do
    stop_supervised!(Guests)
    dir = Path.join(context.base, "tls")
    File.mkdir_p!(dir)
    {address, _state, files} = FakeGuestNomad.start(dir, "tls-token", tls: true)
    env_file = Path.join(dir, "guests.env")

    File.write!(env_file, """
    COSMO_NOMAD_ADDR=#{address}
    COSMO_NOMAD_TOKEN=tls-token
    COSMO_NOMAD_CACERT=#{files.cacert}
    COSMO_NOMAD_CLIENT_CERT=#{files.cert}
    COSMO_NOMAD_CLIENT_KEY=#{files.key}
    """)

    put_env(:agent_guests, env_file: env_file, cli: FakeGuestNomad.cli(dir, context.executor))
    start_supervised!(Guests)
    assert {:ok, _guest} = Guests.ensure(context.session)
    assert Guests.discard(context.session) == :ok
  end

  test "the token goes to this machine only, over TLS, and is not in a printed client" do
    files = [token: "very-secret", cacert: "ca", cert: "cert", key: "key"]

    for address <- [
          "https://nomad.internal:4646",
          "https://localhost:4646",
          "https://[::1]:4646",
          "http://127.0.0.1"
        ] do
      assert_raise ArgumentError, fn -> Nomad.new([address: address] ++ files) end
    end

    assert_raise ArgumentError, fn -> Nomad.new(token: "t") end
    refute inspect(Nomad.new(files)) =~ "very-secret"
  end

  defp job_output(session, id) do
    {:ok, result} = Jobs.wait(session, id, 0)
    result.stdout.data
  end

  defp sha(data), do: :crypto.hash(:sha256, data) |> Base.encode16(case: :lower)
end
