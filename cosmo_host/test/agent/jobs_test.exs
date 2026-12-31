defmodule CosmoHost.Agent.JobsTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.Graph
  alias CosmoHost.Agent.Journal
  alias CosmoHost.Agent.Jobs
  alias CosmoHost.Agent.Provider.Scripted
  alias CosmoHost.Agent.Tools

  # A scope needs the user's systemd, which not every test host has.
  @user_systemd System.find_executable("systemd-run") != nil and
                  match?(
                    {_, 0},
                    System.cmd("systemd-run", ~w(--user --scope --quiet --collect true),
                      stderr_to_stdout: true
                    )
                  )

  # The memory journal, taking no job's end while `:refused_job_end` is set.
  defmodule RefusingEnd do
    @moduledoc false
    @behaviour CosmoHost.Agent.Journal

    alias CosmoHost.Agent.Journal.Memory

    @impl true
    def append(id, entries) do
      if Application.get_env(:cosmo_host, :refused_job_end) &&
           Enum.any?(entries, &(&1["kind"] == "job_end")),
         do: {:error, :unavailable},
         else: Memory.append(id, entries)
    end

    @impl true
    defdelegate load(id), to: Memory
    @impl true
    defdelegate sessions(), to: Memory
    @impl true
    defdelegate search(query, limit), to: Memory
  end

  setup do
    root = Path.join(System.tmp_dir!(), "cosmo-jobs-test-#{System.unique_integer([:positive])}")
    File.mkdir_p!(root)
    put_env(:agent_workspace, root)
    on_exit(fn -> File.rm_rf!(root) end)
    %{root: root, session: "agt-job-#{System.unique_integer([:positive])}"}
  end

  test "without a working sandbox nothing runs and the tools are absent", %{
    root: root,
    session: session
  } do
    put_env(:agent_bwrap, "/usr/bin/false")

    assert Tools.Shell.tools() == []
    assert {:error, message} = Jobs.run(session, root, "touch ran", 1_000)
    assert message =~ "sandbox"
    refute File.exists?(Path.join(root, "ran"))
  end

  test "offering the tools leaves the workspace alone", %{root: root} do
    assert {:ok, _} = Jobs.sandbox(root)
    assert File.ls!(root) == []
  end

  test "the Kata-guest jail binds /proc and still probes cleanly", %{root: root} do
    previous = System.get_env("COSMO_JOB_JAIL_PROC_BIND")

    on_exit(fn ->
      if previous,
        do: System.put_env("COSMO_JOB_JAIL_PROC_BIND", previous),
        else: System.delete_env("COSMO_JOB_JAIL_PROC_BIND")
    end)

    System.put_env("COSMO_JOB_JAIL_PROC_BIND", "1")
    put_env(:agent_bwrap, System.find_executable("bwrap"))
    assert {:ok, _} = Jobs.sandbox(root)
  end

  test "a host without systemd-run still probes the jail", %{root: root} do
    previous_path = System.get_env("PATH")
    on_exit(fn -> System.put_env("PATH", previous_path) end)
    put_env(:agent_bwrap, System.find_executable("bwrap"))
    bin = Path.join(root, "no-systemd-bin")
    File.mkdir!(bin)
    File.ln_s!("/usr/bin/env", Path.join(bin, "env"))
    File.ln_s!(System.find_executable("timeout"), Path.join(bin, "timeout"))
    System.put_env("PATH", bin)
    assert System.find_executable("systemd-run") == nil
    assert {:ok, _} = Jobs.sandbox(root)
  end

  test "a workspace that holds the temp directory gets no shell", %{session: session} do
    root = Path.expand(System.tmp_dir!())

    assert Jobs.sandbox(root) == :error
    assert {:error, message} = Jobs.run(session, root, "true", 1_000)
    assert message =~ "sandbox"
  end

  test "a symlink to the temp directory gets no shell either", %{root: root} do
    link = Path.join(root, "link")
    File.ln_s!(Path.expand(System.tmp_dir!()), link)

    assert Jobs.sandbox(link) == :error
  end

  test "kills without a `kill` program on the PATH", %{root: root, session: session} do
    put_env(:agent_bwrap, System.find_executable("bwrap"))
    assert {:ok, _} = Jobs.sandbox(root)

    bin = Path.join(root, "bin")
    File.mkdir!(bin)

    for name <- ["mkfifo", "cat"],
        do: File.ln_s!(System.find_executable(name), Path.join(bin, name))

    path = System.get_env("PATH")
    on_exit(fn -> System.put_env("PATH", path) end)
    System.put_env("PATH", bin)

    assert {:ok, id} = Jobs.start(session, root, "sleep 30", 60_000)
    assert :ok = Jobs.kill(session, id)
    assert {:ok, %{status: :killed}} = Jobs.wait(session, id, 5_000)
  end

  test "the crash of a revived session ends the jobs it kept", %{root: root} do
    put_env(:agent_journal, Journal.Memory)
    put_env(:agent_graph, Graph.Memory)
    {:ok, session} = Agent.open_session(provider: Scripted, tools: [])
    assert {:ok, id} = Jobs.start(session, root, "sleep 30", 60_000)

    :ok = GenServer.stop(Agent.whereis(session))

    # The runner is busy while the session comes back and dies at once.
    :ok = :sys.suspend(Jobs)

    {:ok, _} =
      Task.start(fn ->
        Process.sleep(200)
        :sys.resume(Jobs)
      end)

    assert {:ok, revived} = Agent.revive(session, provider: Scripted)
    Process.exit(revived, :kill)

    assert {:ok, %{status: :killed}} = Jobs.wait(session, id, 5_000)
  end

  test "runs in the workspace, jailed, with both streams", %{root: root, session: session} do
    System.put_env("COSMO_JOB_TEST_SECRET", "leak")
    on_exit(fn -> System.delete_env("COSMO_JOB_TEST_SECRET") end)

    command = "echo hi > made; echo out; echo err >&2; echo [$COSMO_JOB_TEST_SECRET]; ls /home"

    assert {:ok, result} = Jobs.run(session, root, command, 20_000)
    assert result.status == {:exit, 0}
    assert result.stdout.data =~ "out\n[]\n"
    assert result.stderr.data == "err\n"
    assert File.read!(Path.join(root, "made")) == "hi\n"
  end

  test "cannot change the workspace's .git", %{root: root, session: session} do
    File.mkdir_p!(Path.join(root, ".git/hooks"))
    command = "echo evil > .git/hooks/pre-commit; echo evil > .git/config; mv .git moved"

    assert {:ok, result} = Jobs.run(session, root, command, 20_000)
    assert result.status != {:exit, 0}
    assert File.ls!(Path.join(root, ".git")) == ["hooks"]
    assert File.ls!(Path.join(root, ".git/hooks")) == []
  end

  test "cannot make a .git where there was none", %{root: root, session: session} do
    command = "mkdir -p .git/hooks; echo evil > .git/config; mv .git moved; rmdir .git"

    assert {:ok, result} = Jobs.run(session, root, command, 20_000)
    assert result.status != {:exit, 0}
    assert File.ls!(Path.join(root, ".git")) == []
    refute File.exists?(Path.join(root, "moved"))
  end

  test "a symlinked .git stops every command", %{root: root, session: session} do
    File.ln_s!("elsewhere", Path.join(root, ".git"))

    assert {:error, message} = Jobs.run(session, root, "touch ran", 20_000)
    assert message =~ "symlink"
    refute File.exists?(Path.join(root, "ran"))
  end

  test "a command that cannot be launched leaves nothing behind", %{
    root: root,
    session: session
  } do
    before = job_dirs()

    # A NUL cannot be passed to a program, so opening the second port fails.
    assert {:error, message} = Jobs.start(session, root, "a\0b", 20_000)
    assert message =~ "could not start"
    assert job_dirs() -- before == []
  end

  test "a job whose error reader cannot start leaves nothing behind", %{
    root: root,
    session: session
  } do
    put_env(:agent_bwrap, System.find_executable("bwrap"))
    assert {:ok, _} = Jobs.sandbox(root)

    # A PATH with `mkfifo` but no `cat`.
    bin = Path.join(root, "bin")
    File.mkdir!(bin)
    File.ln_s!(System.find_executable("mkfifo"), Path.join(bin, "mkfifo"))
    path = System.get_env("PATH")
    on_exit(fn -> System.put_env("PATH", path) end)
    System.put_env("PATH", bin)
    before = job_dirs()

    assert {:error, message} = Jobs.start(session, root, "true", 20_000)
    assert message =~ "could not start"
    assert job_dirs() -- before == []
  end

  test "has no network", %{root: root, session: session} do
    assert {:ok, result} = Jobs.run(session, root, "cat /proc/net/dev | grep -c :", 20_000)
    assert result.stdout.data == "1\n"
  end

  test "kills a command at its timeout", %{root: root, session: session} do
    assert {:ok, %{status: :timeout}} = Jobs.run(session, root, "sleep 30", 300)
  end

  test "keeps the last 256 KiB and counts what it dropped", %{root: root, session: session} do
    command = "head -c 300000 /dev/zero | tr '\\0' a"

    assert {:ok, id} = Jobs.start(session, root, command, 20_000)
    assert {:ok, result} = Jobs.wait(session, id, 20_000)
    assert result.status == {:exit, 0}
    assert result.stdout.lost == 300_000 - 262_144
    assert result.stdout.offset == 300_000 - 262_144
    assert byte_size(result.stdout.data) + result.stdout.more == 262_144

    # The next wait goes on where this one stopped.
    assert {:ok, next} = Jobs.wait(session, id, 0)
    assert next.stdout.offset == result.stdout.offset + byte_size(result.stdout.data)
    assert next.stdout.lost == 0
  end

  test "a job belongs to its session, is capped at eight and can be killed", %{
    root: root,
    session: session
  } do
    ids =
      for _ <- 1..8 do
        assert {:ok, id} = Jobs.start(session, root, "sleep 30", 60_000)
        id
      end

    assert {:error, message} = Jobs.start(session, root, "true", 60_000)
    assert message =~ "8 jobs"
    assert {:error, _} = Jobs.kill("agt-other", hd(ids))

    for id <- ids, do: assert(:ok = Jobs.kill(session, id))
    for id <- ids, do: assert({:ok, %{status: :killed}} = Jobs.wait(session, id, 10_000))
  end

  test "a long job is still known after sixteen newer ones ended before it", %{
    root: root,
    session: session
  } do
    assert {:ok, old} = Jobs.start(session, root, "sleep 30", 60_000)

    for _ <- 1..16 do
      assert {:ok, id} = Jobs.start(session, root, "true", 20_000)
      assert {:ok, %{status: {:exit, 0}}} = Jobs.wait(session, id, 20_000)
    end

    assert :ok = Jobs.kill(session, old)
    assert {:ok, %{status: :killed}} = Jobs.wait(session, old, 10_000)
    assert {:ok, %{status: :killed}} = Jobs.wait(session, old, 0)
  end

  # The sandbox is still being set up: killing it must not leave its first process behind.
  # Forty kills can each take seconds on a loaded host.
  @tag timeout: 600_000
  test "a job killed right after it starts never stays running", %{root: root} do
    for i <- 1..40 do
      session = "agt-race-#{i}-#{System.unique_integer([:positive])}"
      # A process that got away holds the output open for as long as it sleeps, far longer
      # than the wait, so the job would still be running then.
      {:ok, id} = Jobs.start(session, root, "sleep 300", 600_000)
      Process.sleep(rem(i, 20))
      :ok = Jobs.kill(session, id)
      assert {:ok, %{status: :killed}} = Jobs.wait(session, id, 60_000)
    end
  end

  test "the end of a background job reaches its session", %{root: root} do
    put_env(:agent_journal, Journal.Memory)
    put_env(:agent_graph, Graph.Memory)
    reply = {:ok, %{stop: "end", text: "noted", calls: [], usage: nil}}
    start_supervised!({Scripted, [reply]})

    {:ok, session} = Agent.open_session(provider: Scripted, tools: [])
    :ok = Agent.subscribe_turns()

    assert {:ok, id} = Jobs.start(session, root, "echo finished-work\nexit 3", 20_000)
    assert_receive {:agent_turn, ^session, %{"completed" => true}}, 20_000

    assert [request] = Scripted.requests()
    assert %{role: "user", content: content} = List.last(request.messages)
    assert content =~ id
    assert content =~ "exit status 3"
    # Outside the fence the command stays on its own line.
    assert content =~ ~S(command: "echo finished-work\nexit 3")

    assert [_, _mark, output] =
             Regex.run(~r/<(job-output-[0-9a-f]{16})>\n(.*)<\/\1>/s, content)

    assert output =~ "finished-work"
  end

  test "a job the runner no longer holds is told to its session exactly once", %{root: root} do
    put_env(:agent_journal, Journal.Memory)
    put_env(:agent_graph, Graph.Memory)
    reply = {:ok, %{stop: "end", text: "noted", calls: [], usage: nil}}
    start_supervised!({Scripted, [reply]})
    {:ok, session} = Agent.open_session(provider: Scripted, tools: [])
    :ok = Agent.subscribe_turns()

    # One still running, and one the runner never heard of, as after a restart.
    assert {:ok, running} = Jobs.start(session, root, "sleep 30", 60_000)
    :ok = Agent.job_started(session, running, "sleep 30")
    :ok = Agent.job_started(session, "job-lost", "sleep 30")

    :ok = Agent.reconcile_jobs(session)
    :ok = Agent.reconcile_jobs(session)
    assert_receive {:agent_turn, ^session, %{"completed" => true}}, 20_000

    assert [%{"content" => content}] = records_of(session, "queued")
    assert content =~ "job-lost"
    assert :ok = Jobs.kill(session, running)
  end

  test "a job whose end is journalled is not reported after a restart" do
    put_env(:agent_journal, Journal.Memory)
    put_env(:agent_graph, Graph.Memory)
    {:ok, session} = Agent.open_session(provider: Scripted, tools: [])

    :ok = Agent.job_started(session, "job-done", "true")
    :ok = Agent.job_ended(session, "job-done", nil)
    :ok = GenServer.stop(Agent.whereis(session))
    assert {:ok, _} = Agent.revive(session, provider: Scripted)
    :ok = Agent.reconcile_jobs(session)

    assert records_of(session, "queued") == []
  end

  # Its five tries take some six seconds of backoff.
  @tag :capture_log
  test "an end that could not be delivered is told once when the session is next recovered", %{
    root: root
  } do
    put_env(:agent_graph, Graph.Memory)
    put_env(:refused_job_end, true)
    reply = {:ok, %{stop: "end", text: "noted", calls: [], usage: nil}}
    start_supervised!({Scripted, [reply]})
    opts = [provider: Scripted, journal: RefusingEnd, tools: []]
    {:ok, session} = Agent.open_session(opts)

    assert {:ok, id} = Jobs.start(session, root, "true", 20_000)
    :ok = Agent.job_started(session, id, "true")
    await_undelivered(id, 300)
    assert records_of(session, "queued") == []

    Application.delete_env(:cosmo_host, :refused_job_end)
    :ok = GenServer.stop(Agent.whereis(session))
    :ok = Agent.subscribe_turns()
    assert {:ok, _} = Agent.revive(session, opts)
    assert_receive {:agent_turn, ^session, %{"completed" => true}}, 20_000
    :ok = Agent.reconcile_jobs(session)

    assert [%{"content" => content}] = records_of(session, "queued")
    assert content =~ id
    assert content =~ "was lost"
  end

  defp await_undelivered(id, tries) when tries > 0 do
    unless match?(%{undelivered: true}, :sys.get_state(Jobs).jobs[id]) do
      Process.sleep(50)
      await_undelivered(id, tries - 1)
    end
  end

  defp await_undelivered(id, 0), do: flunk("#{id} was never given up as undelivered")

  defp records_of(session, kind) do
    {:ok, records} = Journal.Memory.load(session)
    Enum.filter(records, &(&1["kind"] == kind))
  end

  defp receipts(tmp_dir) do
    test = self()

    CosmoHost.TestDatabend.start!(tmp_dir, fn sql ->
      if sql =~ "'agent.job'", do: send(test, {:receipt, sql})
      []
    end)
  end

  @tag :tmp_dir
  test "a job killed with its session leaves a receipt", %{
    root: root,
    session: session,
    tmp_dir: tmp_dir
  } do
    receipts(tmp_dir)
    {:ok, id} = Jobs.start(session, root, "sleep 30", 60_000)

    # The end of a child's turn ends its jobs.
    send(Jobs, {:agent_turn, session, %{"kind" => "child"}})

    assert_receive {:receipt, sql}, 5_000
    assert sql =~ "#{id} killed with its session"
    assert {:ok, %{status: :killed}} = Jobs.wait(session, id, 5_000)
  end

  @tag :tmp_dir
  test "a result with no session to take it leaves a receipt", %{
    root: root,
    session: session,
    tmp_dir: tmp_dir
  } do
    receipts(tmp_dir)
    {:ok, id} = Jobs.start(session, root, "true", 20_000)

    assert_receive {:receipt, sql}, 20_000
    assert sql =~ "result of #{id} not delivered"
  end

  test "a command cannot write past the tmpfs limit", %{root: root, session: session} do
    put_env(:agent_job_limits, tmpfs_bytes: 1_048_576)

    assert {:ok, result} =
             Jobs.run(session, root, "head -c 4000000 /dev/zero > /tmp/big", 20_000)

    assert result.status != {:exit, 0}
    assert result.stderr.data =~ "No space"
  end

  test "a command cannot write a file past the size limit", %{root: root, session: session} do
    put_env(:agent_job_limits, file_size_bytes: 1_048_576)

    assert {:ok, result} = Jobs.run(session, root, "head -c 4000000 /dev/zero > big", 20_000)

    assert result.status != {:exit, 0}
    assert File.stat!(Path.join(root, "big")).size == 1_048_576
  end

  @tag skip: if(@user_systemd, do: false, else: "needs a user systemd")
  test "a command over its memory limit is killed alone", %{root: root, session: session} do
    put_env(:agent_job_limits, memory_max: "64M", tasks_max: 64)

    # `tail` holds a line until it ends, and /dev/zero never ends one.
    assert {:ok, result} =
             Jobs.run(session, root, "head -c 400000000 /dev/zero | tail | wc -c", 60_000)

    assert result.status != {:exit, 0}
    refute result.stdout.data =~ "400000000"
    assert {:ok, %{status: {:exit, 0}}} = Jobs.run(session, root, "true", 20_000)
  end

  @tag skip: if(@user_systemd, do: false, else: "needs a user systemd")
  test "a command past its process limit cannot fork, alone", %{root: root, session: session} do
    put_env(:agent_job_limits, tasks_max: 64)

    command = "i=0; while [ $i -lt 500 ]; do sleep 10 & i=$((i+1)); done"

    assert {:ok, result} = Jobs.run(session, root, command, 60_000)
    assert result.status != {:exit, 0}
    assert result.stderr.data =~ "fork"
    assert {:ok, %{status: {:exit, 0}}} = Jobs.run(session, root, "true", 20_000)
  end

  @tag skip: if(@user_systemd, do: false, else: "needs a user systemd")
  test "a command in a scope keeps its dollar signs", %{root: root, session: session} do
    put_env(:agent_job_limits, memory_max: "256M", tasks_max: 64)

    # Quoted from the shell, so only the wrapper could change them.
    command = ~S(printf '%s\n' '$var ${f%.txt} $$')

    assert {:ok, result} = Jobs.run(session, root, command, 20_000)
    assert result.status == {:exit, 0}
    assert result.stdout.data == ~S($var ${f%.txt} $$) <> "\n"
  end

  test "a failed probe is not remembered", %{root: root, session: session} do
    up = Path.join(root, "up")
    bwrap = Path.join(root, "bwrap")
    real = System.find_executable("bwrap")
    File.write!(bwrap, "#!/bin/sh\n[ -e '#{up}' ] && exec '#{real}' \"$@\"\nexit 1\n")
    File.chmod!(bwrap, 0o755)
    put_env(:agent_bwrap, bwrap)

    assert {:error, _} = Jobs.run(session, root, "true", 1_000)
    File.write!(up, "")
    assert {:ok, %{status: {:exit, 0}}} = Jobs.run(session, root, "true", 20_000)
  end

  test "a limiter that does not work means no shell tools", %{root: root, session: session} do
    put_env(:agent_job_limits, memory_max: "not-a-size")

    assert Tools.Shell.tools() == []
    assert {:error, message} = Jobs.run(session, root, "touch ran", 1_000)
    assert message =~ "sandbox"
    refute File.exists?(Path.join(root, "ran"))
  end

  test "the host's cap on running jobs refuses the next one", %{root: root, session: session} do
    # Earlier tests may have left jobs running.
    running = Enum.count(:sys.get_state(Jobs).jobs, fn {_, job} -> job.status == :running end)
    put_env(:agent_job_limits, max_running_total: running + 1)

    assert {:ok, id} = Jobs.start(session, root, "sleep 30", 60_000)
    assert {:error, message} = Jobs.start("agt-job-other", root, "true", 20_000)
    assert message =~ "on this host"
    assert :ok = Jobs.kill(session, id)
  end

  defp job_dirs, do: Path.wildcard(Path.join(System.tmp_dir!(), "cosmo-job-*"))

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
