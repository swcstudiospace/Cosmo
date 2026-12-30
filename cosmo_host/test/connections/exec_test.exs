defmodule CosmoHost.Connections.ExecTest do
  @moduledoc """
  Pins the positional-parameter contract of `Exec.shell/3`: `:args`
  values arrive as `"$1"`, `"$2"`, ... and nothing shifts for callers
  that pass no `:args`. `$0` is `sh` — exactly as it is for any
  `sh -c` invocation — so a script written for the pre-`:args` form
  reads the same `$0` and the same (empty) `$1` it always did.
  """

  use ExUnit.Case, async: true

  alias CosmoHost.Connections.Exec

  test "without :args, $0 is sh and $1 is empty, as for any sh -c call" do
    assert {:ok, "sh||\n"} =
             Exec.shell(~S(printf '%s|%s|\n' "$0" "$1"), 10)
  end

  test ":args values arrive in order as $1, $2, with $0 still sh" do
    assert {:ok, "sh|one|two\n"} =
             Exec.shell(~S(printf '%s|%s|%s\n' "$0" "$1" "$2"), 10, args: ["one", "two"])
  end

  test ":args values are data, never parsed by the shell" do
    payload = "$(printf PWNED); `printf PWNED`"

    assert {:ok, out} = Exec.shell(~S(printf '%s\n' "$1"), 10, args: [payload])
    assert out == payload <> "\n"
  end

  test "a failing script returns its exit code and output tail" do
    assert {:error, %{exit: 7, output: "boom"}} =
             Exec.shell("echo boom; exit 7", 10)
  end

  test "cmd/4 keeps a 400-byte tail unless :tail_bytes says otherwise" do
    out = String.duplicate("a", 600) <> String.duplicate("b", 400)
    args = ["-c", "printf %s #{out}; exit 3"]

    assert {:error, %{exit: 3, output: short}} = Exec.cmd("sh", args, 10)
    assert short == String.duplicate("b", 400)

    assert {:error, %{exit: 3, output: ^out}} = Exec.cmd("sh", args, 10, tail_bytes: 2_000)
  end

  test "open_files: :max gives the child the hard open-file limit" do
    hard = "ulimit -Hn" |> then(&System.cmd("sh", ["-c", &1])) |> elem(0) |> String.trim()

    assert {:ok, out} =
             CosmoHost.Connections.Exec.cmd("sh", ["-c", "ulimit -n"], 10, open_files: :max)

    assert String.trim(out) == hard
  end

  test "the child sees no host secret, only what it is given or asks to keep" do
    n = System.unique_integer([:positive])
    secret = "COSMO_TEST_SECRET_#{n}"
    kept = "COSMO_KEPT#{n}_A"
    System.put_env(%{secret => "hunter2", kept => "kept-value"})
    on_exit(fn -> Enum.each([secret, kept], &System.delete_env/1) end)

    assert {:ok, out} = Exec.cmd("env", [], 10, env: [{"MIX_ENV", "test"}])
    refute out =~ secret
    refute out =~ kept
    assert out =~ ~r/^MIX_ENV=test$/m
    assert out =~ ~r/^PATH=/m

    assert {:ok, out} = Exec.cmd("env", [], 10, keep: ["COSMO_KEPT#{n}_"])
    assert out =~ "#{kept}=kept-value"
    refute out =~ secret
  end

  @tag :tmp_dir
  test "killing the caller kills the command's process group", %{tmp_dir: dir} do
    script = "sleep 60 & echo $! > grandchild; echo $$ > child; wait"
    {caller, ref} = spawn_monitor(fn -> Exec.cmd("sh", ["-c", script], 60, cd: dir) end)

    pids =
      for name <- ["child", "grandchild"] do
        path = Path.join(dir, name)
        assert await(fn -> match?({:ok, <<_, _::binary>>}, File.read(path)) end)
        path |> File.read!() |> String.trim()
      end

    Process.exit(caller, :kill)
    assert_receive {:DOWN, ^ref, :process, ^caller, :killed}, 5_000

    for pid <- pids, do: assert(await(fn -> not alive?(pid) end))
  end

  test "a child that traps TERM is killed after the cap" do
    assert {:error, %{exit: 137}} = Exec.cmd("sh", ["-c", "trap '' TERM; sleep 30"], 1)
  end

  # A file or an OS process sends no message; wait up to ten seconds.
  defp await(fun, tries \\ 500) do
    cond do
      fun.() ->
        true

      tries == 0 ->
        false

      true ->
        Process.sleep(20)
        await(fun, tries - 1)
    end
  end

  # A killed process may linger as a zombie until it is reaped.
  defp alive?(pid) do
    case File.read("/proc/#{pid}/stat") do
      {:ok, stat} -> not String.contains?(stat, ") Z ")
      {:error, _} -> false
    end
  end
end
