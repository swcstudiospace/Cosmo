defmodule CosmoHost.SysLspDiagnosticsAliasTest do
  @moduledoc """
  `sys_lsp_diagnostics` (Wave 5 remainder): the desk name from
  the shelved roster (tag `python-build-final-2026-12-23`: roster
  YAML line 93, catalogue entry of its own) served by the one
  `lsp_diagnostics` build (SCOPE P5 / TRIAGE §5.2 — one build,
  two names). The same fixture file must return the same
  diagnostics under both names, through the served surface.
  """
  use ExUnit.Case, async: false

  alias CosmoHost.KeptTools
  alias CosmoHost.Lsp.Cache

  @server_id "fake-rust-analyzer"

  setup do
    workspace =
      Path.join(
        System.tmp_dir!(),
        "sys-lsp-alias-#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(workspace)
    File.write!(Path.join(workspace, "Cargo.toml"), "[package]\nname = \"fixture\"\n")
    fixture = Path.join(workspace, "fixture.rs")
    File.write!(fixture, "fn main() { let x: i32 = TYPE_ERROR; }\n")

    previous_servers = Application.get_env(:cosmo_host, :lsp_servers)
    previous_debounce = Application.get_env(:cosmo_host, :lsp_debounce_ms)

    Application.put_env(:cosmo_host, :lsp_servers, [
      %{
        id: @server_id,
        command: "elixir",
        args: fake_server_args(),
        file_types: [".rs"],
        root_markers: ["Cargo.toml"],
        env: %{},
        enabled: true
      }
    ])

    Application.put_env(:cosmo_host, :lsp_debounce_ms, 10)
    Application.put_env(:cosmo_host, :lsp_roots, [workspace])

    on_exit(fn ->
      stop_all_sessions()
      Cache.clear_server(@server_id)
      restore_env(:lsp_servers, previous_servers)
      restore_env(:lsp_debounce_ms, previous_debounce)
      Application.delete_env(:cosmo_host, :lsp_roots)
      File.rm_rf!(workspace)
    end)

    %{workspace: workspace, fixture: fixture}
  end

  test "the alias is served", do: assert("sys_lsp_diagnostics" in KeptTools.tools())

  test "both names return the same diagnostics for the same file", %{fixture: fixture} do
    assert eventually(fn ->
             case KeptTools.run("sys_lsp_diagnostics", %{"path" => fixture}) do
               {:ok, %{"result" => %{"diagnostics" => [_ | _]}}} -> true
               _ -> false
             end
           end)

    assert {:ok, %{"result" => %{"diagnostics" => via_alias}}} =
             KeptTools.run("sys_lsp_diagnostics", %{"path" => fixture})

    assert {:ok, %{"result" => %{"diagnostics" => via_primary}}} =
             KeptTools.run("lsp_diagnostics", %{"path" => fixture})

    assert via_alias == via_primary
    assert [%{"message" => "planted type error"} | _] = via_alias
  end

  # ---------------------------------------------------------------

  defp fake_server_args do
    paths =
      Mix.Project.build_path()
      |> Path.expand()
      |> Path.join("lib/*/ebin")
      |> Path.wildcard()

    Enum.flat_map(paths, &["-pa", &1]) ++
      [Path.expand("../support/fake_lsp_server.exs", __DIR__)]
  end

  defp stop_all_sessions do
    CosmoHost.Lsp.ServerSupervisor
    |> DynamicSupervisor.which_children()
    |> Enum.each(fn {_id, pid, _type, _modules} ->
      DynamicSupervisor.terminate_child(CosmoHost.Lsp.ServerSupervisor, pid)
    end)
  end

  defp restore_env(key, nil), do: Application.delete_env(:cosmo_host, key)
  defp restore_env(key, value), do: Application.put_env(:cosmo_host, key, value)

  defp eventually(fun, timeout \\ 15_000) do
    deadline = System.monotonic_time(:millisecond) + timeout
    poll(fun, deadline)
  end

  defp poll(fun, deadline) do
    cond do
      fun.() -> true
      System.monotonic_time(:millisecond) >= deadline -> false
      true -> Process.sleep(100) && poll(fun, deadline)
    end
  end
end
