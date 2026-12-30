defmodule CosmoHost.LspBrokerTest do
  @moduledoc """
  The LSP broker core (Cosmo LSP B1) against a fixture language
  server (`test/support/fake_lsp_server.exs`): registry adoption,
  warmup gating, the server→client answer the design turns on,
  version-keyed diagnostics, crash → restart + open-set replay,
  and the served tool surface.

  The fixture plays the pyright trap by default
  (FAKE_LSP_ASK_CONFIG=1): it will not answer `initialize` until
  the broker answers its `workspace/configuration` request, so
  every test here that reaches `ready` proves the broker answers
  server→client requests.
  """

  use ExUnit.Case, async: false

  alias CosmoHost.KeptTools
  alias CosmoHost.Lsp.{Broker, Cache, Servers, Session}

  @server_id "fake-rust"

  setup do
    workspace =
      Path.join(
        System.tmp_dir!(),
        "cosmo-lsp-test-#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(workspace)
    fixture = Path.join(workspace, "fixture.rs")
    File.write!(fixture, "fn main() { let x: i32 = TYPE_ERROR; }\n")

    previous_servers = Application.get_env(:cosmo_host, :lsp_servers)
    previous_debounce = Application.get_env(:cosmo_host, :lsp_debounce_ms)
    Application.put_env(:cosmo_host, :lsp_roots, [workspace])

    Application.put_env(:cosmo_host, :lsp_servers, [
      %{
        id: @server_id,
        command: "elixir",
        args: fake_server_args(),
        file_types: [".rs"],
        root_markers: ["Cargo.toml"],
        env: %{"FAKE_LSP_ASK_CONFIG" => "1"},
        enabled: true
      }
    ])

    Application.put_env(:cosmo_host, :lsp_debounce_ms, 10)

    on_exit(fn ->
      stop_all_sessions()
      Cache.clear_server(@server_id)
      restore_env(:lsp_servers, previous_servers)
      restore_env(:lsp_debounce_ms, previous_debounce)
      Application.delete_env(:cosmo_host, :lsp_roots)
      File.rm_rf!(workspace)
    end)

    {:ok, workspace: workspace, fixture: fixture}
  end

  # ---------------------------------------------------------------
  # Registry

  test "the registry adopts the omp-polyglot rows 1:1" do
    Application.delete_env(:cosmo_host, :lsp_servers)
    rows = Servers.all()
    assert length(rows) == 9

    by_id = Map.new(rows, &{&1.id, &1})
    assert by_id["pyright"].command == "pyright-langserver"
    assert by_id["typescript-language-server"].args == ["--stdio"]
    assert by_id["elp"].warmup_timeout_ms == 30_000
    assert by_id["elixirls"].warmup_timeout_ms == 60_000
    assert by_id["rust-analyzer"].env == %{"RUSTUP_TOOLCHAIN" => "nightly-2026-12-14"}
    assert by_id["intelephense"].enabled == false
    assert by_id["csharp-ls"].enabled == false
    assert Servers.for_path("/x/y.php") == nil
    assert Servers.for_path("/x/y.rs").id == "rust-analyzer"
  end

  # ---------------------------------------------------------------
  # Diagnostics: the version-keyed acceptance shape

  test "diagnostics arrive for the exact version, and track edits", %{
    workspace: workspace,
    fixture: fixture
  } do
    server = Servers.get(@server_id)

    assert {:ok, result} = Broker.diagnostics(workspace, server, fixture, wait_ms: 30_000)
    assert result["status"] == "ok"
    assert result["version"] == 1
    assert [%{"severity" => 1, "message" => "planted type error"}] = result["diagnostics"]

    # Fix the error: version 2, empty diagnostics — and the cache
    # must not serve version 1's findings for version 2.
    File.write!(fixture, "fn main() { let x: i32 = 1; }\n")
    assert {:ok, result2} = Broker.diagnostics(workspace, server, fixture, wait_ms: 15_000)
    assert result2["version"] == 2
    assert result2["diagnostics"] == []

    # Break it again: version 3, the error is back.
    File.write!(fixture, "fn main() { let y: bool = TYPE_ERROR; }\n")
    assert {:ok, result3} = Broker.diagnostics(workspace, server, fixture, wait_ms: 15_000)
    assert result3["version"] == 3
    assert [%{"message" => "planted type error"}] = result3["diagnostics"]
  end

  test "a diagnostics read settles through a same-version republish", %{
    workspace: workspace,
    fixture: fixture
  } do
    # The rust-analyzer pattern: an empty set for version 1 while
    # the server is still working, the real findings for the same
    # version shortly after. The read must return the findings,
    # not the early empty set.
    Application.put_env(:cosmo_host, :lsp_servers, [
      %{
        id: @server_id,
        command: "elixir",
        args: fake_server_args(),
        file_types: [".rs"],
        root_markers: ["Cargo.toml"],
        env: %{"FAKE_LSP_REPUBLISH_MS" => "300"},
        enabled: true
      }
    ])

    server = Servers.get(@server_id)

    assert {:ok, %{"version" => 1, "diagnostics" => [%{"message" => "planted type error"}]}} =
             Broker.diagnostics(workspace, server, fixture, wait_ms: 15_000)
  end

  test "definition, references, hover and symbols route to the server", %{
    workspace: workspace,
    fixture: fixture
  } do
    # Requests are warmup-gated by design, so drive the session to
    # ready first: diagnostics awaits the handshake.
    assert {:ok, %{"status" => "ok"}} =
             CosmoHost.Lsp.diagnostics(%{"path" => fixture, "workspace" => workspace})

    assert {:ok, %{"status" => "ok", "result" => [%{"range" => %{"start" => %{"line" => 0}}}]}} =
             CosmoHost.Lsp.definition(%{
               "path" => fixture,
               "workspace" => workspace,
               "line" => 0,
               "character" => 5
             })

    assert {:ok, %{"status" => "ok", "result" => [%{"range" => %{"start" => %{"line" => 1}}}]}} =
             CosmoHost.Lsp.references(%{"path" => fixture, "workspace" => workspace})

    assert {:ok, %{"status" => "ok", "result" => %{"contents" => %{"value" => "fake hover"}}}} =
             CosmoHost.Lsp.hover(%{"path" => fixture, "workspace" => workspace})

    assert {:ok, %{"status" => "ok", "result" => [%{"name" => "fake_symbol"}]}} =
             CosmoHost.Lsp.symbols(%{"path" => fixture, "workspace" => workspace})
  end

  # ---------------------------------------------------------------
  # Warmup gating

  test "a request during warmup returns the structured warming_up result", %{
    workspace: workspace,
    fixture: fixture
  } do
    Application.put_env(:cosmo_host, :lsp_servers, [
      %{
        id: @server_id,
        command: "elixir",
        args: fake_server_args(),
        file_types: [".rs"],
        root_markers: ["Cargo.toml"],
        env: %{"FAKE_LSP_DELAY_INIT_MS" => "1500"},
        enabled: true
      }
    ])

    server = Servers.get(@server_id)
    {:ok, pid} = Broker.ensure_session(workspace, server)

    # The handshake is still sleeping: the request is gated, not hung.
    assert {:ok, %{"status" => "warming_up", "server" => @server_id}} =
             Broker.request(workspace, server, fixture, "textDocument/hover", %{
               "textDocument" => %{"uri" => Session.file_uri(fixture)},
               "position" => %{"line" => 0, "character" => 0}
             })

    # And once the handshake lands, the same session serves. The
    # budget is generous: the fixture is a bare `elixir` VM boot,
    # which is slow on a loaded host.
    assert eventually(
             fn -> Session.status(pid)["status"] == "ready" end,
             60_000
           )
  end

  # ---------------------------------------------------------------
  # Crash → restart + replay

  test "killing the server mid-flight restarts it and replays the open set", %{
    workspace: workspace,
    fixture: fixture
  } do
    server = Servers.get(@server_id)

    assert {:ok, %{"version" => 1, "diagnostics" => [%{"message" => "planted type error"}]}} =
             Broker.diagnostics(workspace, server, fixture, wait_ms: 15_000)

    {:ok, pid} = Broker.ensure_session(workspace, server)
    os_pid = Session.status(pid)["os_pid"]
    assert is_integer(os_pid)

    System.cmd("kill", ["-9", Integer.to_string(os_pid)])

    # Edit while the server is down. The cache holds no version 2
    # entry, so diagnostics for it can only be published by the
    # restarted server after it replays the open set — a stale
    # cache read cannot fake this.
    File.write!(fixture, "fn main() {\n  let y: bool = TYPE_ERROR;\n}\n")

    assert {:ok, %{"version" => 2, "diagnostics" => [%{"message" => "planted type error"}]}} =
             Broker.diagnostics(workspace, server, fixture, wait_ms: 30_000)

    new_os_pid = Session.status(pid)["os_pid"]
    assert is_integer(new_os_pid)
    assert new_os_pid != os_pid
  end

  # ---------------------------------------------------------------
  # Idle timeout

  test "an idle session stops inside its window", %{workspace: workspace} do
    Application.put_env(:cosmo_host, :lsp_idle_timeout_ms, 300)
    on_exit(fn -> Application.delete_env(:cosmo_host, :lsp_idle_timeout_ms) end)

    server = Servers.get(@server_id)
    {:ok, _pid} = Broker.ensure_session(workspace, server)
    assert Session.whereis(workspace, @server_id) != nil

    assert eventually(fn -> Session.whereis(workspace, @server_id) == nil end, 3_000)

    # And it stays stopped: the child is :transient, so the
    # supervisor does not respawn what the idle stop put down.
    Process.sleep(800)
    assert Session.whereis(workspace, @server_id) == nil
  end

  # ---------------------------------------------------------------
  # Review fix-ups (PR #355, round 1)

  test "root resolution prefers a specific marker up-tree over a glob in the file's own directory",
       %{workspace: workspace} do
    proj = Path.join(workspace, "proj")
    deep = Path.join([proj, "src", "deep"])
    File.mkdir_p!(deep)
    File.write!(Path.join(proj, "Cargo.toml"), "[package]\n")
    file = Path.join(deep, "x.rs")
    File.write!(file, "fn main() {}\n")

    server = %{root_markers: ["*.rs", "Cargo.toml"]}
    assert {:ok, ^proj} = Broker.resolve_workspace(file, nil, server)
  end

  test "an explicit workspace must be an existing directory holding the file", %{
    workspace: workspace,
    fixture: fixture
  } do
    assert {:error, why} =
             CosmoHost.Lsp.diagnostics(%{"path" => fixture, "workspace" => fixture})

    assert why =~ "not an existing directory"

    assert {:error, why} =
             CosmoHost.Lsp.diagnostics(%{
               "path" => fixture,
               "workspace" => Path.join(workspace, "no-such-dir")
             })

    assert why =~ "not an existing directory"

    other = Path.join(workspace, "elsewhere")
    File.mkdir_p!(other)

    assert {:error, why} =
             CosmoHost.Lsp.diagnostics(%{"path" => fixture, "workspace" => other})

    assert why =~ "not inside the workspace"
  end

  test "registry rows keep a present enabled: false, string- or atom-keyed" do
    Application.put_env(:cosmo_host, :lsp_servers, [
      %{"id" => "str-off", "command" => "x", "enabled" => false},
      %{id: "atom-off", command: "x", enabled: false},
      %{id: "atom-on", command: "x", enabled: true}
    ])

    assert Servers.get("str-off").enabled == false
    assert Servers.get("atom-off").enabled == false
    assert Servers.get("atom-on").enabled == true
  end

  test "diagnostics are keyed by workspace and pruned to the newest version" do
    uri = "file:///tmp/cache-keying.rs"
    Cache.put_diagnostics("ws-a", "cache-srv", uri, 1, [%{"message" => "a"}])
    Cache.put_diagnostics("ws-b", "cache-srv", uri, 1, [%{"message" => "b"}])

    assert Cache.diagnostics("ws-a", "cache-srv", uri, 1) == {:ok, [%{"message" => "a"}]}
    assert Cache.diagnostics("ws-b", "cache-srv", uri, 1) == {:ok, [%{"message" => "b"}]}

    Cache.put_diagnostics("ws-a", "cache-srv", uri, 2, [])
    assert Cache.diagnostics("ws-a", "cache-srv", uri, 1) == :none
    assert Cache.latest_diagnostics_version("ws-a", "cache-srv", uri) == {:ok, 2}

    Cache.clear_server("cache-srv")
  end

  test "version-less publishes are attributed to the last version sent", %{
    workspace: workspace,
    fixture: fixture
  } do
    Application.put_env(:cosmo_host, :lsp_servers, [
      %{
        id: @server_id,
        command: "elixir",
        args: fake_server_args(),
        file_types: [".rs"],
        root_markers: ["Cargo.toml"],
        env: %{"FAKE_LSP_OMIT_VERSION" => "1"},
        enabled: true
      }
    ])

    server = Servers.get(@server_id)

    assert {:ok, %{"version" => 1, "diagnostics" => [%{"message" => "planted type error"}]}} =
             Broker.diagnostics(workspace, server, fixture, wait_ms: 15_000)

    File.write!(fixture, "fn main() { let z: i32 = TYPE_ERROR; }\n")

    assert {:ok, %{"version" => 2, "diagnostics" => [%{"message" => "planted type error"}]}} =
             Broker.diagnostics(workspace, server, fixture, wait_ms: 15_000)
  end

  test "a server that exits on startup is unavailable after bounded respawns, not a churn loop",
       %{workspace: workspace, fixture: fixture} do
    Application.put_env(:cosmo_host, :lsp_respawn_base_ms, 10)
    Application.put_env(:cosmo_host, :lsp_respawn_cap, 3)
    on_exit(fn -> Application.delete_env(:cosmo_host, :lsp_respawn_base_ms) end)
    on_exit(fn -> Application.delete_env(:cosmo_host, :lsp_respawn_cap) end)

    Application.put_env(:cosmo_host, :lsp_servers, [
      %{
        id: @server_id,
        command: "false",
        args: [],
        file_types: [".rs"],
        root_markers: ["Cargo.toml"],
        env: %{},
        enabled: true
      }
    ])

    server = Servers.get(@server_id)

    assert {:error, why} = Broker.diagnostics(workspace, server, fixture, wait_ms: 15_000)
    assert why =~ "unavailable"

    {:ok, pid} = Broker.ensure_session(workspace, server)
    assert Session.status(pid)["status"] == "unavailable"
  end

  test "a server that refuses the handshake is unavailable after bounded respawns", %{
    workspace: workspace,
    fixture: fixture
  } do
    Application.put_env(:cosmo_host, :lsp_respawn_base_ms, 10)
    Application.put_env(:cosmo_host, :lsp_respawn_cap, 3)
    on_exit(fn -> Application.delete_env(:cosmo_host, :lsp_respawn_base_ms) end)
    on_exit(fn -> Application.delete_env(:cosmo_host, :lsp_respawn_cap) end)

    Application.put_env(:cosmo_host, :lsp_servers, [
      %{
        id: @server_id,
        command: "elixir",
        args: fake_server_args(),
        file_types: [".rs"],
        root_markers: ["Cargo.toml"],
        env: %{"FAKE_LSP_FAIL_INIT" => "1"},
        enabled: true
      }
    ])

    server = Servers.get(@server_id)

    assert {:error, why} = Broker.diagnostics(workspace, server, fixture, wait_ms: 90_000)
    assert why =~ "unavailable"
  end

  test "a diagnostics read over the cap says so, with the total", %{
    workspace: workspace
  } do
    big = Path.join(workspace, "big.rs")

    lines =
      Enum.map_join(1..250, "\n", fn i -> "let v#{i}: i32 = TYPE_ERROR;" end)

    File.write!(big, lines <> "\n")

    assert {:ok, result} =
             CosmoHost.Lsp.diagnostics(%{"path" => big, "workspace" => workspace})

    assert result["diagnostics_total"] == 250
    assert result["truncated"] == true
    assert length(result["diagnostics"]) == 200
  end

  # ---------------------------------------------------------------
  # Round 2 fix-ups

  test "a request against an unavailable server says unavailable, not warming up", %{
    workspace: workspace,
    fixture: fixture
  } do
    Application.put_env(:cosmo_host, :lsp_respawn_base_ms, 10)
    Application.put_env(:cosmo_host, :lsp_respawn_cap, 3)
    on_exit(fn -> Application.delete_env(:cosmo_host, :lsp_respawn_base_ms) end)
    on_exit(fn -> Application.delete_env(:cosmo_host, :lsp_respawn_cap) end)

    Application.put_env(:cosmo_host, :lsp_servers, [
      %{
        id: @server_id,
        command: "false",
        args: [],
        file_types: [".rs"],
        root_markers: ["Cargo.toml"],
        env: %{},
        enabled: true
      }
    ])

    server = Servers.get(@server_id)
    {:ok, pid} = Broker.ensure_session(workspace, server)
    assert eventually(fn -> Session.status(pid)["status"] == "unavailable" end, 30_000)

    assert {:error, why} =
             Broker.request(workspace, server, fixture, "textDocument/hover", %{
               "position" => %{"line" => 0, "character" => 1}
             })

    assert why =~ "unavailable"
  end

  test "an out-of-order diagnostics publish never prunes the current version" do
    workspace = "/tmp/lsp-cache-order"
    uri = "file:///tmp/lsp-cache-order/a.rs"

    assert :ok = Cache.put_diagnostics(workspace, @server_id, uri, 2, [%{"message" => "v2"}])
    assert :ok = Cache.put_diagnostics(workspace, @server_id, uri, 1, [%{"message" => "v1"}])

    assert {:ok, [%{"message" => "v2"}]} = Cache.diagnostics(workspace, @server_id, uri, 2)
    assert {:ok, 2} = Cache.latest_diagnostics_version(workspace, @server_id, uri)
    assert :none = Cache.diagnostics(workspace, @server_id, uri, 1)

    # A republish for the current version still replaces it.
    assert :ok = Cache.put_diagnostics(workspace, @server_id, uri, 2, [%{"message" => "v2b"}])
    assert {:ok, [%{"message" => "v2b"}]} = Cache.diagnostics(workspace, @server_id, uri, 2)
  end

  test "a non-string workspace argument is a structured error, not a crash", %{
    fixture: fixture
  } do
    assert {:error, why} =
             CosmoHost.Lsp.hover(%{
               "path" => fixture,
               "workspace" => 42,
               "line" => 0,
               "character" => 1
             })

    assert why =~ "must be a string"
  end

  test "file_uri percent-encodes reserved characters per segment" do
    assert CosmoHost.Lsp.Session.file_uri("/x/a?b#c d.rs") ==
             "file:///x/a%3Fb%23c%20d.rs"

    assert CosmoHost.Lsp.Session.file_uri("/plain/dir/file.rs") ==
             "file:///plain/dir/file.rs"
  end

  test "a symlink out of the named workspace breaks containment", %{
    workspace: workspace
  } do
    outside = Path.join(System.tmp_dir!(), "lsp-outside-#{System.unique_integer([:positive])}")
    File.mkdir_p!(outside)
    secret = Path.join(outside, "secret.rs")
    File.write!(secret, "fn main() {}\n")
    link = Path.join(workspace, "link.rs")
    File.ln_s!(secret, link)
    on_exit(fn -> File.rm_rf(outside) end)

    assert {:error, why} =
             CosmoHost.Lsp.diagnostics(%{"path" => link, "workspace" => workspace})

    assert why =~ "not inside the workspace"
  end

  test "a document over the size limit is refused at sync", %{workspace: workspace} do
    Application.put_env(:cosmo_host, :lsp_max_file_bytes, 16)
    on_exit(fn -> Application.delete_env(:cosmo_host, :lsp_max_file_bytes) end)

    big = Path.join(workspace, "big.rs")
    File.write!(big, "fn main() { let x: i32 = TYPE_ERROR; }\n")

    server = Servers.get(@server_id)

    assert {:error, why} = Broker.diagnostics(workspace, server, big)
    assert why =~ "over the broker's"

    # Refused on the stat, before any read: nothing was mirrored.
    uri = CosmoHost.Lsp.Session.file_uri(big)
    assert Cache.document(workspace, @server_id, uri) == nil
  end

  test "containment resolves a deep path under a symlinked ancestor", %{
    workspace: workspace
  } do
    base = Path.join(System.tmp_dir!(), "lsp-deep-#{System.unique_integer([:positive])}")
    real_root = Path.join(base, "real")
    deep = Enum.reduce(1..12, real_root, fn i, acc -> Path.join(acc, "d#{i}") end)
    File.mkdir_p!(deep)
    file = Path.join(deep, "x.rs")
    File.write!(file, "fn main() {}\n")
    link = Path.join(workspace, "linkroot")
    File.ln_s!(real_root, link)
    on_exit(fn -> File.rm_rf(base) end)

    through_link = Path.join([link] ++ Enum.map(1..12, &"d#{&1}") ++ ["x.rs"])

    # Resolution follows the link even past ten components, so
    # the file lands outside the named workspace and is refused.
    assert {:error, why} =
             CosmoHost.Lsp.diagnostics(%{"path" => through_link, "workspace" => workspace})

    assert why =~ "not inside the workspace"
  end

  # ---------------------------------------------------------------
  # The served surface

  test "the lsp tools serve through KeptTools and rename stays refused", %{
    fixture: fixture,
    workspace: workspace
  } do
    assert {:ok, %{"ok" => true, "result" => %{"servers" => servers}}} =
             KeptTools.run("lsp_status", %{})

    assert Enum.any?(servers, &(&1["id"] == @server_id))

    assert {:ok, %{"ok" => true, "result" => %{"status" => "ok", "version" => 1}}} =
             KeptTools.run("lsp_diagnostics", %{"path" => fixture, "workspace" => workspace})

    assert {:error, why} = KeptTools.run("lsp_rename", %{"path" => fixture})
    assert why =~ "kept surface is closed"
  end

  test "an unserved extension and a missing path are structured errors" do
    assert {:error, why} = CosmoHost.Lsp.diagnostics(%{"path" => "/tmp/nope.rs"})
    assert why =~ "not a regular file"
    assert {:error, _} = CosmoHost.Lsp.diagnostics(%{})
  end

  # ---------------------------------------------------------------
  # Confinement

  test "a server does not get the host's secrets", %{workspace: workspace} do
    put_host_secret()
    server = shell_server("env > seen.tmp; mv seen.tmp seen; exec cat > /dev/null")
    {:ok, _} = Broker.ensure_session(workspace, server)

    seen = Path.join(workspace, "seen")
    assert eventually(fn -> File.exists?(seen) end)
    refute File.read!(seen) =~ "SECRET_KEY_BASE"
    assert File.read!(seen) =~ "FIXTURE_ROW=1"
  end

  test "a jailed server gets no secrets and cannot write outside its workspace", %{
    workspace: workspace
  } do
    put_host_secret()
    Application.put_env(:cosmo_host, :lsp_sandbox, true)
    on_exit(fn -> Application.put_env(:cosmo_host, :lsp_sandbox, false) end)

    escape = workspace <> "-escape"
    on_exit(fn -> File.rm(escape) end)

    server =
      shell_server("echo x > '#{escape}'; env > seen.tmp; mv seen.tmp seen; exec cat > /dev/null")

    {:ok, _} = Broker.ensure_session(workspace, server)

    seen = Path.join(workspace, "seen")
    assert eventually(fn -> File.exists?(seen) end, 30_000)
    refute File.read!(seen) =~ "SECRET_KEY_BASE"
    refute File.exists?(escape)
  end

  test "a file outside the allowed roots is refused and no server starts", %{
    workspace: workspace
  } do
    outside = workspace <> "-outside"
    File.mkdir_p!(outside)
    on_exit(fn -> File.rm_rf!(outside) end)
    secret = Path.join(outside, "secret.rs")
    File.write!(secret, "fn main() {}\n")
    link = Path.join(workspace, "link.rs")
    File.ln_s!(secret, link)

    for args <- [%{"path" => secret}, %{"path" => link}] do
      assert {:error, why} = CosmoHost.Lsp.hover(args)
      assert why =~ "not inside an allowed root"
    end

    assert {:error, why} = CosmoHost.Lsp.hover(%{"path" => secret, "workspace" => outside})
    assert why =~ "not inside an allowed root"

    assert DynamicSupervisor.which_children(CosmoHost.Lsp.ServerSupervisor) == []
  end

  test "a link chain longer than the hop budget is refused", %{workspace: workspace} do
    outside = workspace <> "-chain"
    File.mkdir_p!(outside)
    on_exit(fn -> File.rm_rf!(outside) end)
    secret = Path.join(outside, "secret.rs")
    File.write!(secret, "fn main() {}\n")

    head =
      Enum.reduce(12..1//-1, secret, fn i, target ->
        link = Path.join(workspace, "l#{i}.rs")
        File.ln_s!(target, link)
        link
      end)

    assert {:error, why} = CosmoHost.Lsp.hover(%{"path" => head})
    assert why =~ "too many symbolic links"
    assert DynamicSupervisor.which_children(CosmoHost.Lsp.ServerSupervisor) == []
  end

  test "a jailed server reads its root and its linked launcher, writes only its workspace", %{
    workspace: workspace
  } do
    Application.put_env(:cosmo_host, :lsp_sandbox, true)
    on_exit(fn -> Application.put_env(:cosmo_host, :lsp_sandbox, false) end)

    # A sibling dependency inside the root, and a launcher install outside it.
    app = Path.join(workspace, "app")
    dep = Path.join(workspace, "dep")
    install = workspace <> "-install"
    on_exit(fn -> File.rm_rf!(install) end)
    Enum.each([app, dep, "#{install}/bin", "#{install}/lib"], &File.mkdir_p!/1)
    File.write!(Path.join(dep, "data"), "sibling\n")
    File.write!(Path.join(install, "lib/data"), "library\n")
    real = Path.join(install, "bin/launcher")

    File.write!(real, """
    #!/bin/sh
    lib="$(dirname "$(dirname "$(readlink -f "$0")")")/lib"
    { cat ../dep/data "$lib/data"; echo x > ../dep/new || echo read-only; } > seen.tmp 2>/dev/null
    mv seen.tmp seen
    exec cat > /dev/null
    """)

    File.chmod!(real, 0o755)
    link = Path.join(app, "launcher")
    File.ln_s!(real, link)

    shell_server("true")
    [row] = Application.get_env(:cosmo_host, :lsp_servers)
    Application.put_env(:cosmo_host, :lsp_servers, [%{row | command: link, args: []}])

    {:ok, _} = Broker.ensure_session(app, Servers.get(@server_id))

    seen = Path.join(app, "seen")
    assert eventually(fn -> File.exists?(seen) end, 30_000)
    assert File.read!(seen) == "sibling\nlibrary\nread-only\n"
  end

  test "ElixirLS gets its Mix.install cache in the jail", %{workspace: workspace} do
    Application.put_env(:cosmo_host, :lsp_sandbox, true)
    on_exit(fn -> Application.put_env(:cosmo_host, :lsp_sandbox, false) end)

    installs = workspace <> "-installs"
    File.mkdir_p!(installs)
    on_exit(fn -> File.rm_rf!(installs) end)
    File.write!(Path.join(installs, "cached"), "build\n")

    shell_server(
      ~S(cat "$MIX_INSTALL_DIR/cached" > seen.tmp; mv seen.tmp seen; exec cat >/dev/null)
    )

    [row] = Application.get_env(:cosmo_host, :lsp_servers)

    Application.put_env(:cosmo_host, :lsp_servers, [
      %{row | id: "elixirls", env: %{"MIX_INSTALL_DIR" => installs}}
    ])

    {:ok, _} = Broker.ensure_session(workspace, Servers.get("elixirls"))

    seen = Path.join(workspace, "seen")
    assert eventually(fn -> File.exists?(seen) end, 30_000)
    assert File.read!(seen) == "build\n"
  end

  test "a derived workspace does not climb above its ceiling", %{workspace: workspace} do
    root = Path.join(workspace, "root")
    File.mkdir_p!(Path.join(root, "src"))
    File.write!(Path.join(workspace, "Cargo.toml"), "[package]\n")
    file = Path.join(root, "src/x.rs")
    File.write!(file, "fn main() {}\n")

    server = %{root_markers: ["Cargo.toml"]}
    src = Path.dirname(file)
    assert {:ok, ^src} = Broker.resolve_workspace(file, nil, server, root)
  end

  # ---------------------------------------------------------------

  defp put_host_secret do
    previous = System.get_env("SECRET_KEY_BASE")
    System.put_env("SECRET_KEY_BASE", "host-only")

    on_exit(fn ->
      if previous,
        do: System.put_env("SECRET_KEY_BASE", previous),
        else: System.delete_env("SECRET_KEY_BASE")
    end)
  end

  defp shell_server(script) do
    Application.put_env(:cosmo_host, :lsp_servers, [
      %{
        id: @server_id,
        command: "sh",
        args: ["-c", script],
        file_types: [".rs"],
        root_markers: ["Cargo.toml"],
        env: %{"FIXTURE_ROW" => "1"},
        enabled: true
      }
    ])

    Servers.get(@server_id)
  end

  # The fixture runs as a bare `elixir` script over a Port, outside
  # the test VM: prepend the test build's ebin paths so the script
  # can use Jason. Paths are absolute because the session spawns the
  # server with the workspace as its working directory.
  defp fake_server_args do
    paths =
      Mix.Project.build_path()
      |> Path.expand()
      |> Path.join("lib/*/ebin")
      |> Path.wildcard()

    Enum.flat_map(paths, &["-pa", &1]) ++ [fake_server_path()]
  end

  defp fake_server_path do
    Path.expand("../support/fake_lsp_server.exs", __DIR__)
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

  defp eventually(fun, timeout \\ 10_000) do
    deadline = System.monotonic_time(:millisecond) + timeout
    poll_eventually(fun, deadline)
  end

  defp poll_eventually(fun, deadline) do
    cond do
      fun.() -> true
      System.monotonic_time(:millisecond) >= deadline -> false
      true -> Process.sleep(100) && poll_eventually(fun, deadline)
    end
  end
end
