defmodule CosmoHost.DapStopTest do
  @moduledoc """
  `dap_stop` (Wave 5 PORT stdio remainder): a fixture debug
  adapter (`test/support/fake_dap_adapter.exs`, Content-Length
  framed DAP over stdio) and a fixture program. The adapter stops
  on the requested breakpoint line and answers stackTrace with
  frames on that line.

  The fixture's behaviour switches (hang / child / marker) are set
  by a generated shell wrapper, because `CosmoHost.StdioPort`
  scrubs the spawned process's environment to HOME and PATH.
  """
  use ExUnit.Case, async: false

  alias CosmoHost.KeptTools

  @adapter Path.expand("support/fake_dap_adapter.exs", __DIR__)

  setup do
    dir = Path.join(System.tmp_dir!(), "dap-stop-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    program = Path.join(dir, "fixture_program.txt")
    File.write!(program, "line one\nline two\nBREAK HERE\nline four\n")
    on_exit(fn -> File.rm_rf!(dir) end)
    %{dir: dir, program: program}
  end

  # A wrapper that bakes the fixture's behaviour switches in as
  # environment for the adapter process, then execs it.
  defp adapter(dir, env \\ %{}) do
    path = Path.join(dir, "adapter-#{System.unique_integer([:positive])}")

    exports =
      Enum.map_join(env, "\n", fn {name, value} -> "#{name}=#{value} export #{name}" end)

    File.write!(path, """
    #!/bin/sh
    #{exports}
    exec elixir #{ebin_args()} #{@adapter}
    """)

    File.chmod!(path, 0o755)
    [path]
  end

  defp run(args), do: KeptTools.run("dap_stop", args)

  # The fixture script uses Jason, which lives in the test build's
  # ebin paths (the same trick as the LSP broker's fake server).
  defp ebin_args do
    Mix.Project.build_path()
    |> Path.expand()
    |> Path.join("lib/*/ebin")
    |> Path.wildcard()
    |> Enum.map_join(" ", &"-pa #{&1}")
  end

  defp approved(dir, program, extra \\ %{}) do
    Map.merge(
      %{
        "command" => adapter(dir),
        "path" => program,
        "line" => 3,
        "approved" => true
      },
      extra
    )
  end

  test "an unapproved call starts nothing", %{dir: dir, program: program} do
    marker = Path.join(dir, "launched")
    command = adapter(dir, %{"FAKE_DAP_MARKER" => marker})

    assert {:error, %{"error" => "approval_required: " <> _}} =
             run(%{"command" => command, "path" => program, "line" => 3})

    refute File.exists?(marker)
  end

  test "stops on the breakpoint line and reports stack frames", %{
    dir: dir,
    program: program
  } do
    assert {:ok, %{"result" => result}} = run(approved(dir, program))

    assert result["stopped"]["reason"] == "breakpoint"
    assert result["stopped"]["thread_id"] == 1
    assert result["stopped"]["line"] == 3
    assert result["frame_count"] == 2

    assert [%{"name" => "main", "line" => 3, "source" => source} | _] = result["frames"]
    assert source == program
  end

  test "a hung adapter is reaped, not leaked", %{dir: dir, program: program} do
    pid_file = Path.join(dir, "adapter-pid")
    command = adapter(dir, %{"FAKE_DAP_HANG" => "1", "FAKE_DAP_PID_FILE" => pid_file})

    args =
      approved(dir, program, %{"command" => command, "timeout_ms" => 8_000})

    assert {:error, %{"error" => "the process did not answer in time"}} = run(args)

    pid = pid_file |> File.read!() |> String.trim()

    assert Enum.any?(1..50, fn _ ->
             Process.sleep(20)
             not alive?(pid)
           end)
  end

  test "bad arguments are structured errors", %{dir: dir, program: program} do
    assert {:error, %{"error" => _}} =
             run(%{"command" => "not-a-list", "path" => program, "line" => 3, "approved" => true})

    assert {:error, %{"error" => _}} =
             run(%{
               "command" => adapter(dir),
               "path" => Path.join(dir, "missing"),
               "line" => 3,
               "approved" => true
             })

    assert {:error, %{"error" => _}} =
             run(%{
               "command" => adapter(dir),
               "path" => program,
               "line" => 0,
               "approved" => true
             })

    assert {:error, %{"error" => _}} =
             run(%{
               "command" => ["/nonexistent/adapter"],
               "path" => program,
               "line" => 3,
               "approved" => true
             })
  end

  # A killed process may linger as a zombie until it is reaped.
  defp alive?(pid) do
    case File.read("/proc/#{pid}/stat") do
      {:ok, stat} -> not String.contains?(stat, ") Z ")
      {:error, _} -> false
    end
  end
end
