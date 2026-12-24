defmodule CosmoHost.Forge.SandboxTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Forge.Sandbox
  alias CosmoHost.Forge.Verifier

  setup do
    unique = "#{System.pid()}-#{System.unique_integer([:positive])}"
    dir = Path.join(System.tmp_dir!(), "forge-sandbox-#{unique}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir, unique: unique}
  end

  # Runs `body` as the candidate's one test; its assertions are made inside the jail.
  defp run_candidate(dir, body) do
    File.write!(Path.join(dir, "probe_test.exs"), """
    defmodule ProbeTest do
      use ExUnit.Case

      test "probe" do
        #{body}
      end
    end
    """)

    Verifier.candidate_tests(dir)
  end

  # Every entry under `dir`: relative path => file bytes, or the entry's type.
  defp snapshot(dir) do
    for path <- Path.wildcard(Path.join(dir, "**"), match_dot: true), into: %{} do
      value =
        case File.lstat!(path) do
          %File.Stat{type: :regular} -> File.read!(path)
          %File.Stat{type: type} -> type
        end

      {Path.relative_to(path, dir), value}
    end
  end

  test "a candidate cannot read a file under the host's HOME", %{dir: dir, unique: unique} do
    secret = Path.join(System.user_home!(), ".forge-sandbox-test-#{unique}")
    File.write!(secret, "host secret")
    on_exit(fn -> File.rm(secret) end)

    assert {:ok, %{"tests" => 1, "failures" => 0}} =
             run_candidate(dir, "assert {:error, :enoent} = File.read(#{inspect(secret)})")
  end

  test "a candidate cannot reach a listener on the host's loopback", %{dir: dir} do
    {:ok, listener} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    on_exit(fn -> :gen_tcp.close(listener) end)
    {:ok, port} = :inet.port(listener)

    body =
      "assert {:error, _} = :gen_tcp.connect({127, 0, 0, 1}, #{port}, [], 2_000)"

    assert {:ok, %{"tests" => 1, "failures" => 0}} = run_candidate(dir, body)
    assert {:error, :timeout} = :gen_tcp.accept(listener, 0)
  end

  test "a candidate cannot see the host's environment", %{dir: dir, unique: unique} do
    name = "FORGE_SANDBOX_TEST_SECRET"
    System.put_env(name, "secret-#{unique}")
    on_exit(fn -> System.delete_env(name) end)

    body = """
    assert System.get_env(#{inspect(name)}) == nil

    case File.read("/proc/1/environ") do
      {:ok, environ} -> refute environ =~ #{inspect("secret-#{unique}")}
      {:error, _} -> :ok
    end
    """

    assert {:ok, %{"tests" => 1, "failures" => 0}} = run_candidate(dir, body)
  end

  test "nothing a candidate writes reaches its real directory", %{dir: dir} do
    File.mkdir_p!(Path.join(dir, ".git"))
    File.write!(Path.join(dir, ".git/config"), "host config")
    File.write!(Path.join(dir, "data.txt"), "original")

    # The second root is the real directory's path, as a candidate would guess it.
    body = """
    refute File.exists?(Path.join(__DIR__, ".git"))

    for root <- [__DIR__, #{inspect(dir)}] do
      File.mkdir_p!(Path.join(root, ".git/hooks"))
      File.write!(Path.join(root, ".git/hooks/pre-commit"), "#!/bin/sh")
      File.write!(Path.join(root, "data.txt"), "tampered")
      File.write!(Path.join(root, "planted.txt"), "new")
      File.ln_s!("/etc/passwd", Path.join(root, "planted-link"))
    end
    """

    assert {:ok, %{"tests" => 1, "failures" => 0}} = run_candidate(dir, body)

    # The probe is `run_candidate/2`'s own file; everything else is as staged.
    {probe, rest} = Map.pop(snapshot(dir), "probe_test.exs")
    assert probe =~ "defmodule ProbeTest"

    assert rest == %{
             ".git" => :directory,
             ".git/config" => "host config",
             "data.txt" => "original"
           }
  end

  test "nothing runs when bwrap is missing or cannot start", %{dir: dir} do
    for bwrap <- [nil, Path.join(dir, "no-such-bwrap"), "/usr/bin/false"] do
      assert {:error, :unavailable} =
               Sandbox.run("/usr/bin/touch", ["ran"], dir, 10, bwrap: bwrap)
    end

    refute File.exists?(Path.join(dir, "ran"))
  end

  test "a command failing inside a working jail is not reported as unavailable", %{dir: dir} do
    assert {:error, %{exit: 1}} = Sandbox.run("/usr/bin/false", [], dir, 30)
  end
end
