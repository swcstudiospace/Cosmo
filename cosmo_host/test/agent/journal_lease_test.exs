# Origin: wanda
defmodule CosmoHost.Agent.Journal.LeaseTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Agent.Journal.Lease

  setup do
    dir =
      Path.join(
        System.get_env("TEST_TMPDIR", System.tmp_dir!()),
        "lease-#{System.unique_integer([:positive])}"
      )

    on_exit(fn -> File.rm_rf!(dir) end)
    %{dir: dir}
  end

  test "a live holder keeps the lease, and a dead one loses it", %{dir: dir} do
    test = self()

    holder =
      spawn(fn ->
        send(test, {:acquired, Lease.acquire(dir)})
        Process.sleep(:infinity)
      end)

    assert_receive {:acquired, {:ok, first}}, 30_000
    assert Lease.acquire(dir) == {:error, :locked}
    assert Lease.held?(first)

    monitor = Process.monitor(holder)
    Process.exit(holder, :kill)
    assert_receive {:DOWN, ^monitor, :process, ^holder, :killed}, 30_000

    assert {:ok, %{epoch: 2}} = Lease.acquire(dir)
    refute Lease.held?(first)
  end

  test "the start time and the boot each tell a holder from another process", %{dir: dir} do
    assert {:ok, %{epoch: 1}} = Lease.acquire(dir)

    for {field, epoch} <- [{"started", 1}, {"boot", 2}] do
      assert Lease.acquire(dir) == {:error, :locked}

      # The claim of this process, with only one of its two marks changed.
      file = Path.join(dir, "lease.#{epoch}")
      claim = file |> File.read!() |> Jason.decode!()
      File.write!(file, Jason.encode!(Map.update!(claim, field, &(&1 <> "0"))))

      assert {:ok, %{epoch: next}} = Lease.acquire(dir)
      assert next == epoch + 1
    end
  end

  test "a released lease is free, and its epoch is not used again", %{dir: dir} do
    {:ok, first} = Lease.acquire(dir)
    Lease.release(first)
    refute Lease.held?(first)

    assert {:ok, %{epoch: 2}} = Lease.acquire(dir)
    refute Lease.held?(first)
  end

  test "a process id that now belongs to another process does not hold the lease", %{dir: dir} do
    File.mkdir_p!(dir)

    File.write!(
      Path.join(dir, "lease.7"),
      Jason.encode!(%{
        "os_pid" => "1",
        "started" => "0",
        "boot" => "other",
        "process" => "<0.1.0>"
      })
    )

    assert {:ok, %{epoch: 8}} = Lease.acquire(dir)
  end

  test "a lease file that names no process of this node holds nothing", %{dir: dir} do
    {:ok, first} = Lease.acquire(dir)
    file = Path.join(dir, "lease.#{first.epoch}")
    holder = file |> File.read!() |> Jason.decode!()
    File.write!(file, Jason.encode!(%{holder | "process" => "nonsense"}))

    assert {:ok, %{epoch: 2}} = Lease.acquire(dir)
  end

  test "a lease of another OS process holds as long as that process lives", %{dir: dir} do
    port = Port.open({:spawn_executable, "/bin/sleep"}, [:exit_status, args: ["600"]])
    {:os_pid, os_pid} = Port.info(port, :os_pid)
    on_exit(fn -> System.cmd("/bin/sh", ["-c", "kill -9 #{os_pid} 2>/dev/null"]) end)

    File.mkdir_p!(dir)
    stat = File.read!("/proc/#{os_pid}/stat")

    File.write!(
      Path.join(dir, "lease.1"),
      Jason.encode!(%{
        "os_pid" => Integer.to_string(os_pid),
        "started" => stat |> String.split(")") |> List.last() |> String.split() |> Enum.at(19),
        "boot" => String.trim(File.read!("/proc/sys/kernel/random/boot_id")),
        "process" => "<0.1.0>"
      })
    )

    assert Lease.acquire(dir) == {:error, :locked}

    {_output, 0} = System.cmd("/bin/sh", ["-c", "kill -9 #{os_pid}"])
    assert_receive {^port, {:exit_status, _status}}, 30_000

    assert {:ok, %{epoch: 2}} = Lease.acquire(dir)
  end

  # The claimant is held, by a `stat` that is a pipe, between reading the newest epoch and claiming
  # the next, while a later one is taken.
  test "a claimant that another has overtaken is not given the lease", %{dir: dir} do
    proc = Path.join(dir, "proc")
    boot = Path.join(proc, "sys/kernel/random")
    File.mkdir_p!(boot)
    File.write!(Path.join(boot, "boot_id"), "boot")
    File.mkdir_p!(Path.join(proc, System.pid()))
    stat = "1 (x) " <> String.duplicate("0 ", 30)
    File.write!(Path.join([proc, System.pid(), "stat"]), stat)

    holder = %{"os_pid" => "holder", "started" => "1", "boot" => "boot", "process" => "<0.1.0>"}
    File.write!(Path.join(dir, "lease.1"), Jason.encode!(holder))
    File.mkdir_p!(Path.join(proc, "holder"))
    pipe = Path.join([proc, "holder", "stat"])
    {_output, 0} = System.cmd("mkfifo", [pipe])

    claimant = Task.async(fn -> Lease.acquire(dir, proc) end)

    # The shell can open the pipe only once the claimant reads it.
    script = ~s(exec 3>"$0" && : >"$1" && printf '%s' "$2" >&3)
    args = ["-c", script, pipe, Path.join(dir, "lease.3"), stat]
    {_output, 0} = System.cmd("/bin/sh", args)

    assert Task.await(claimant, 30_000) == {:error, :locked}
    refute File.exists?(Path.join(dir, "lease.2"))
  end

  test "without /proc no lease is given", %{dir: dir} do
    assert Lease.acquire(dir, Path.join(dir, "no-proc")) == {:error, :no_proc}
    refute File.exists?(dir)
  end

  test "directories that are missing are made", %{dir: dir} do
    nested = Path.join([dir, "sessions", "one"])

    assert {:ok, lease} = Lease.acquire(nested)
    assert Lease.held?(lease)
  end

  test "a lease whose directory is gone is not held", %{dir: dir} do
    {:ok, lease} = Lease.acquire(dir)
    File.rm_rf!(dir)

    refute Lease.held?(lease)
  end

  test "no epoch is ever free again, and an old lease stays lost", %{dir: dir} do
    {:ok, first} = Lease.acquire(dir)

    # Each gives its lease up, so that the next may claim.
    Enum.reduce(1..3, first, fn _later, previous ->
      Lease.release(previous)
      {:ok, next} = Lease.acquire(dir)
      next
    end)

    # A claimant that read an epoch long ago cannot be given one that was held.
    for epoch <- 1..4 do
      draft = Path.join(dir, "draft")
      File.write!(draft, "")
      assert File.ln(draft, Path.join(dir, "lease.#{epoch}")) == {:error, :eexist}
    end

    refute Lease.held?(first)
  end

  test "a release is synced to the directory", %{dir: dir} do
    {:ok, lease} = Lease.acquire(dir)
    test = self()
    tracer = spawn(fn -> forward(test) end)
    session = :trace.session_create(:lease_release, tracer, [])
    on_exit(fn -> Process.exit(tracer, :kill) end)

    :trace.process(session, self(), true, [:call])
    :trace.function(session, {:file, :open, 2}, true, [])
    :trace.function(session, {:file, :sync, 1}, true, [])
    :ok = Lease.release(lease)
    :trace.session_destroy(session)

    assert_receive {:trace, ^test, :call, {:file, :open, [^dir, modes]}}, 5_000
    assert :directory in modes
    assert_receive {:trace, ^test, :call, {:file, :sync, [_fd]}}, 5_000
  end

  test "a later epoch supersedes, though the next one is gone", %{dir: dir} do
    {:ok, lease} = Lease.acquire(dir)
    # What a refused claimant of epoch 2 leaves beside the holder of epoch 3.
    File.write!(Path.join(dir, "lease.3"), "{}")

    refute Lease.held?(lease)
  end

  test "a directory that is gone has no live holder", %{dir: dir} do
    {:ok, _lease} = Lease.acquire(dir)
    File.rm_rf!(dir)

    refute Lease.live?(dir)
  end

  test "a symlinked directory is refused", %{dir: dir} do
    target = Path.join(dir, "target")
    File.mkdir_p!(target)
    link = Path.join(dir, "link")
    File.ln_s!(target, link)

    assert Lease.acquire(link) == {:error, :unsafe_path}
    assert File.ls!(target) == []
  end

  test "a lease file that does not say who holds it is held", %{dir: dir} do
    file = Path.join(dir, "lease.1")
    File.mkdir_p!(dir)

    for bytes <- ["", "not json", "{}", ~s({"os_pid":1})] do
      File.write!(file, bytes)
      assert Lease.acquire(dir) == {:error, :locked}
    end

    File.rm!(file)
    File.mkdir!(file)
    assert Lease.acquire(dir) == {:error, :locked}

    File.write!(file <> ".released", "")
    assert {:ok, %{epoch: 2}} = Lease.acquire(dir)
  end

  test "a release never writes through what is already there", %{dir: dir} do
    {:ok, lease} = Lease.acquire(dir)
    target = Path.join(dir, "target")
    File.write!(target, "kept")
    marker = Path.join(dir, "lease.1.released")
    File.ln_s!(target, marker)

    assert Lease.release(lease) == {:error, :eexist}
    assert File.read!(target) == "kept"

    File.rm!(marker)
    assert Lease.release(lease) == :ok
    assert Lease.release(lease) == :ok
  end

  test "a release that cannot be written says so", %{dir: dir} do
    {:ok, lease} = Lease.acquire(Path.join(dir, "gone"))
    File.rm_rf!(dir)

    assert Lease.release(lease) == {:error, :enoent}
  end

  defp forward(test) do
    receive do: (message -> send(test, message))
    forward(test)
  end

  test "only one of many claimants gets it", %{dir: dir} do
    File.mkdir_p!(dir)
    test = self()

    claimants =
      for _number <- 1..20 do
        spawn(fn ->
          receive do: (:go -> send(test, {:claim, Lease.acquire(dir)}))
          Process.sleep(:infinity)
        end)
      end

    Enum.each(claimants, &send(&1, :go))
    claims = for _number <- 1..20, do: receive(do: ({:claim, claim} -> claim))

    assert Enum.count(claims, &match?({:ok, _lease}, &1)) == 1
    Enum.each(claimants, &Process.exit(&1, :kill))
  end
end
