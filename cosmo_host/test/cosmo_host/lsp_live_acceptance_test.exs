defmodule CosmoHost.LspLiveAcceptanceTest do
  @moduledoc """
  The B1 acceptance behaviours against the REAL rust-analyzer
  (Cosmo LSP B1): a planted Rust type error observed in the
  diagnostics cache at the correct document version, then the
  server killed mid-test — restart and open-set replay recover
  the diagnostics.

  Tagged `:lsp_live`: excluded from the default suite (it needs
  rust-analyzer and the pinned `nightly-2026-12-14` toolchain,
  which the registry's env pin selects) and run by name:

      mix test --include lsp_live test/cosmo_host/lsp_live_acceptance_test.exs

  The registry is the production one — no fixture server — so
  this exercises the exact path the `lsp_*` tools serve.
  """

  use ExUnit.Case, async: false

  @moduletag :lsp_live
  # Three bounded diagnostics waits (240 s each) against a real
  # server indexing on a possibly loaded host: the default 60 s
  # test timeout is not the bound that matters here.
  @moduletag timeout: 600_000

  alias CosmoHost.Lsp.{Broker, Servers, Session}

  @wait_ms 240_000

  setup do
    workspace =
      Path.join(System.tmp_dir!(), "cosmo-lsp-live-#{System.unique_integer([:positive])}")

    File.mkdir_p!(Path.join(workspace, "src"))

    File.write!(Path.join(workspace, "Cargo.toml"), """
    [package]
    name = "lsp_fixture"
    version = "0.1.0"
    edition = "2021"

    [dependencies]
    """)

    lib = Path.join(workspace, "src/lib.rs")
    File.write!(lib, "pub fn answer() -> i32 {\n    \"not a number\"\n}\n")

    # The production path: jailed, within an allowed root.
    Application.put_env(:cosmo_host, :lsp_roots, [workspace])
    Application.put_env(:cosmo_host, :lsp_sandbox, true)

    on_exit(fn ->
      Application.delete_env(:cosmo_host, :lsp_roots)
      Application.put_env(:cosmo_host, :lsp_sandbox, false)

      CosmoHost.Lsp.ServerSupervisor
      |> DynamicSupervisor.which_children()
      |> Enum.each(fn {_id, pid, _type, _modules} ->
        DynamicSupervisor.terminate_child(CosmoHost.Lsp.ServerSupervisor, pid)
      end)

      CosmoHost.Lsp.Cache.clear_server("rust-analyzer")
      File.rm_rf!(workspace)
    end)

    {:ok, workspace: workspace, lib: lib}
  end

  test "planted Rust type error lands in the cache at the right version; kill + replay recovers it",
       %{workspace: workspace, lib: lib} do
    server = Servers.get("rust-analyzer")
    assert server != nil and server.enabled
    assert Servers.executable_available?(server)

    # Version 1: the planted type error, observed at version 1.
    assert {:ok, result} = Broker.diagnostics(workspace, server, lib, wait_ms: @wait_ms)
    assert result["status"] == "ok"
    assert result["version"] == 1

    assert Enum.any?(result["diagnostics"], fn d ->
             d["severity"] == 1 and is_binary(d["message"])
           end),
           "expected a severity-1 type error from rust-analyzer, got: #{inspect(result["diagnostics"])}"

    # Version 2: a different type error (and a different file
    # size, so the stat guard cannot mistake it for unchanged).
    File.write!(lib, "pub fn truth() -> bool {\n    42 + 7\n}\n")

    assert {:ok, result2} = Broker.diagnostics(workspace, server, lib, wait_ms: @wait_ms)
    assert result2["version"] == 2
    assert Enum.any?(result2["diagnostics"], fn d -> d["severity"] == 1 end)

    # Kill the server mid-test. The cache holds no version 3, so
    # what comes back after the edit below can only have been
    # published by the restarted server after open-set replay.
    {:ok, pid} = Broker.ensure_session(workspace, server)
    os_pid = Session.status(pid)["os_pid"]
    assert is_integer(os_pid)
    System.cmd("kill", ["-9", Integer.to_string(os_pid)])

    File.write!(lib, "pub fn label() -> String {\n    3.5\n}\n")

    assert {:ok, result3} = Broker.diagnostics(workspace, server, lib, wait_ms: @wait_ms)
    assert result3["version"] == 3
    assert Enum.any?(result3["diagnostics"], fn d -> d["severity"] == 1 end)

    new_os_pid = Session.status(pid)["os_pid"]
    assert is_integer(new_os_pid)
    assert new_os_pid != os_pid

    # The tool surface serves the same state.
    assert {:ok, %{"status" => "ok", "version" => 3}} =
             CosmoHost.Lsp.diagnostics(%{"path" => lib, "workspace" => workspace})
  end
end
