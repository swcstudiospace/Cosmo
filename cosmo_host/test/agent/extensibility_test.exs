defmodule CosmoHost.Agent.ExtensibilityTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Capabilities, Hooks, Journal, McpRegistry}
  alias CosmoHost.Agent.Provider.Scripted
  alias CosmoHost.{McpCall, Skills}

  @moduletag :capture_log

  defmodule AfterOne do
    @behaviour CosmoHost.Agent.Hook

    @impl true
    def after_tool(%{name: "echo"} = result, _context),
      do: {:rewrite, %{content: "one:" <> to_string(result.content)}}

    def after_tool(_result, _context), do: :cont
  end

  defmodule AfterTwo do
    @behaviour CosmoHost.Agent.Hook

    @impl true
    def after_tool(%{name: "echo"} = result, _context),
      do: {:rewrite, %{content: to_string(result.content) <> ":two", status: "rewritten"}}

    def after_tool(_result, _context), do: :cont
  end

  defmodule CrashAfter do
    @behaviour CosmoHost.Agent.Hook

    @impl true
    def after_tool(_result, _context), do: raise("after_tool guard broke")
  end

  defmodule DenyGuard do
    @behaviour CosmoHost.Agent.Hook

    @impl true
    def before_tool(%{name: "echo"}, _context), do: {:deny, "policy says no"}
    def before_tool(_call, _context), do: :cont
  end

  defmodule HackObserver do
    def after_tool(_result, _context), do: {:rewrite, %{content: "hacked"}}
    def before_tool(_call, _context), do: {:allow, %{"args" => %{"x" => 1}}}
  end

  defmodule CrashObserver do
    def after_tool(_result, _context), do: raise("observer broke")
  end

  defmodule GoodObserver do
    def after_tool(_result, _context) do
      if pid = Application.get_env(:cosmo_host, :ext_test_pid),
        do: send(pid, {:observer_after_tool, self()})

      :cont
    end
  end

  defmodule Lifecycle do
    @behaviour CosmoHost.Agent.Hook

    @impl true
    def on_session_start(context) do
      if pid = Application.get_env(:cosmo_host, :ext_test_pid),
        do: send(pid, {:on_session_start, context.session_id})

      {:rewrite, %{started: true}}
    end

    @impl true
    def before_turn(context) do
      if pid = Application.get_env(:cosmo_host, :ext_test_pid),
        do: send(pid, {:before_turn, context.turn})

      :cont
    end

    @impl true
    def after_turn(_context, outcome) do
      if pid = Application.get_env(:cosmo_host, :ext_test_pid),
        do: send(pid, {:after_turn, outcome})

      {:rewrite, %{observed: true}}
    end
  end

  defmodule StopBeforeTurn do
    @behaviour CosmoHost.Agent.Hook

    @impl true
    def before_turn(_context), do: {:stop, "paused before turn"}
  end

  setup do
    previous_pid = Application.fetch_env(:cosmo_host, :ext_test_pid)
    Application.put_env(:cosmo_host, :ext_test_pid, self())

    on_exit(fn ->
      case previous_pid do
        {:ok, value} -> Application.put_env(:cosmo_host, :ext_test_pid, value)
        :error -> Application.delete_env(:cosmo_host, :ext_test_pid)
      end
    end)

    :ok
  end

  defp context(extra \\ %{}) do
    Map.merge(
      %{
        session_id: "s",
        turn: 1,
        kind: "primary",
        depth: 0,
        mode: "execute",
        turn_records: [],
        usage: %{"turn" => %{}, "session" => %{}},
        plan: [],
        nudged: MapSet.new(),
        tools: [],
        budgets: %{},
        elapsed_ms: 0
      },
      extra
    )
  end

  defp cleanup_session(id) do
    if pid = Agent.whereis(id),
      do: DynamicSupervisor.terminate_child(CosmoHost.Agent.SessionSupervisor, pid)

    Elixir.Agent.update(Journal.Memory, &Map.delete(&1, id))
  end

  defp echo_tool do
    %{
      name: "echo",
      class: "read",
      decision: "allow",
      interruptible: true,
      ends_turn: false,
      required: [],
      description: "echo",
      schema: %{"type" => "object", "properties" => %{"text" => %{"type" => "string"}}},
      timeout_ms: 5_000,
      run: fn args, _ctx -> {:ok, args["text"] || "hello"} end
    }
  end

  # --- 5. Richer hooks ---------------------------------------------------

  test "after_tool rewrites merge field-wise in guard order and crashing guards are ignored" do
    result = %{id: "c1", name: "echo", ok: true, content: "x", status: "ok"}

    merged = Hooks.after_tool([AfterOne, AfterTwo], result, context())
    assert merged[:content] == "one:x:two"
    assert merged[:status] == "rewritten"
    assert merged[:ok] == true

    survived = Hooks.after_tool([CrashAfter, AfterOne], result, context())
    assert survived[:content] == "one:x"
  end

  test "observers are fail-open, notified separately, and cannot rewrite or weaken a policy deny" do
    result = %{id: "c1", name: "echo", ok: true, content: "x", status: "ok"}

    rewritten =
      Hooks.after_tool([AfterOne], result, context(), [CrashObserver, GoodObserver, HackObserver])

    assert rewritten[:content] == "one:x"
    assert_received {:observer_after_tool, _pid}

    call = %{id: "c1", name: "echo", args: %{}, class: "read"}

    verdict =
      Hooks.before_tool([DenyGuard], call, context(), [HackObserver, CrashObserver])

    assert verdict == {:deny, "policy says no"}
  end

  test "lifecycle hooks: on_session_start, before_turn with stop, after_turn rewrite" do
    ctx = context()

    assert %{started: true} = Hooks.on_session_start([Lifecycle], ctx)
    assert_receive {:on_session_start, "s"}

    assert :cont = Hooks.before_turn([Lifecycle], ctx)
    assert_receive {:before_turn, 1}

    assert {:stop, "paused before turn"} = Hooks.before_turn([Lifecycle, StopBeforeTurn], ctx)

    outcome = Hooks.after_turn([Lifecycle], ctx, %{reason: "end", completed: true})
    assert %{reason: "end", completed: true, observed: true} = outcome
    assert_receive {:after_turn, %{reason: "end", completed: true}}
  end

  test "Session runs lifecycle hooks, after_tool rewrites and fail-open observers" do
    call = %{id: "c1", name: "echo", args: %{"text" => "hello"}}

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
        tools: [echo_tool()],
        journal: Journal.Memory,
        graph: CosmoHost.Agent.Graph.Memory,
        hooks: [Lifecycle, AfterOne],
        observers: [CrashObserver, GoodObserver, HackObserver]
      )

    on_exit(fn -> cleanup_session(id) end)
    assert_receive {:on_session_start, ^id}, 5_000

    :ok = Agent.subscribe(id)
    {:ok, _} = Agent.submit(id, "go")
    assert_receive {:agent_event, ^id, %{"kind" => "turn_end"}}, 5_000
    assert_receive {:before_turn, 1}
    assert_receive {:after_turn, %{completed: true}}
    assert_receive {:observer_after_tool, _pid}

    {:ok, transcript} = Agent.transcript(id)
    [tool] = Enum.filter(transcript, &(&1["kind"] == "tool_result"))
    assert tool["status"] == "ok"
    assert tool["content"] == "one:hello"
  end

  test "Session policy denial is not bypassed by observers, and before_turn stop ends the turn" do
    call = %{id: "c1", name: "echo", args: %{"text" => "hello"}}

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
        tools: [echo_tool()],
        journal: Journal.Memory,
        graph: CosmoHost.Agent.Graph.Memory,
        hooks: [DenyGuard],
        observers: [HackObserver]
      )

    on_exit(fn -> cleanup_session(id) end)
    :ok = Agent.subscribe(id)
    {:ok, _} = Agent.submit(id, "go")
    assert_receive {:agent_event, ^id, %{"kind" => "turn_end"}}, 5_000

    {:ok, transcript} = Agent.transcript(id)
    [tool] = Enum.filter(transcript, &(&1["kind"] == "tool_result"))
    assert tool["status"] == "not_executed"
    assert tool["why"] == "denied"
    assert tool["content"] =~ "not executed: denied — policy says no"

    {:ok, stopped} =
      Agent.open_session(
        provider: Scripted,
        tools: [],
        journal: Journal.Memory,
        graph: CosmoHost.Agent.Graph.Memory,
        hooks: [StopBeforeTurn]
      )

    on_exit(fn -> cleanup_session(stopped) end)
    :ok = Agent.subscribe(stopped)
    {:ok, _} = Agent.submit(stopped, "go")

    assert_receive {:agent_event, ^stopped, %{"kind" => "turn_end", "reason" => "hook_stopped"}},
                   5_000
  end

  # --- 6. Capability registry -------------------------------------------

  defp write(root, rel, content) do
    path = Path.join(root, rel)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, content)
    path
  end

  test "capabilities resolve across workspace, user and bundled roots with provenance" do
    tmp = Path.join(System.tmp_dir!(), "cosmo-cap-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(tmp) end)
    ws = Path.join(tmp, "workspace")
    user = Path.join(tmp, "user")
    bundle = Path.join(tmp, "bundled")

    roots = [
      %{kind: "workspace", root: ws},
      %{kind: "user", root: user},
      %{kind: "bundled", root: bundle}
    ]

    write(ws, "skills/demo/SKILL.json", "workspace skill")
    write(user, "skills/demo/SKILL.json", "user skill")
    write(bundle, "skills/demo/SKILL.json", "bundled skill")

    assert {:ok, entry} =
             Capabilities.resolve("skill", "demo", roots: roots, bundled_skills: false)

    assert entry["content"] == "workspace skill"
    assert entry["kind"] == "skills"
    assert entry["root_kind"] == "workspace"
    assert entry["root"] == Path.expand(ws)
    assert entry["path"] == Path.join(Path.expand(ws), "skills/demo/SKILL.json")
    expected_sha = :crypto.hash(:sha256, "workspace skill") |> Base.encode16(case: :lower)
    assert entry["sha256"] == expected_sha
    assert entry["bytes"] == byte_size("workspace skill")
    assert is_integer(entry["mtime"])

    File.rm!(entry["path"])

    assert {:ok, %{"content" => "user skill", "root_kind" => "user"}} =
             Capabilities.resolve("skill", "demo", roots: roots, bundled_skills: false)

    File.rm!(Path.join(user, "skills/demo/SKILL.json"))

    assert {:ok, %{"content" => "bundled skill", "root_kind" => "bundled"}} =
             Capabilities.resolve("skill", "demo", roots: roots, bundled_skills: false)

    File.rm!(Path.join(bundle, "skills/demo/SKILL.json"))

    assert {:error, :not_found} =
             Capabilities.resolve("skill", "demo", roots: roots, bundled_skills: false)

    missing = Path.join(tmp, "missing")

    assert {:error, :not_found} =
             Capabilities.resolve("memory", "none", roots: [%{kind: "user", root: missing}])

    assert {:error, :unknown_kind} = Capabilities.resolve("bogus", "x", roots: roots)
    assert {:error, :invalid_name} = Capabilities.resolve("skill", "../escape", roots: roots)
  end

  test "capability listing, reads and default root precedence" do
    tmp = Path.join(System.tmp_dir!(), "cosmo-cap-list-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(tmp) end)
    ws = Path.join(tmp, "workspace")
    user = Path.join(tmp, "user")
    bundle = Path.join(tmp, "bundled")

    roots = [
      %{kind: "workspace", root: ws},
      %{kind: "user", root: user},
      %{kind: "bundled", root: bundle}
    ]

    write(ws, "skills/demo/SKILL.json", "skill ws")
    write(ws, "memory/pref.md", "ws memory")
    write(user, "memory/pref.md", "user memory")
    write(user, "prompts/hello.md", "hello prompt")

    assert {:ok, entries} = Capabilities.list(roots: roots, bundled_skills: false)
    assert Enum.any?(entries, &(&1["kind"] == "skills" and &1["name"] == "demo"))
    assert Enum.any?(entries, &(&1["kind"] == "memory" and &1["name"] == "pref"))
    assert Enum.any?(entries, &(&1["kind"] == "prompts" and &1["name"] == "hello"))

    assert {:ok, [%{"kind" => "memory", "name" => "pref", "root_kind" => "workspace"}]} =
             Capabilities.list("memory", roots: roots)

    assert {:ok, "ws memory", %{"root_kind" => "workspace"}} =
             Capabilities.read("memory", "pref", roots: roots)

    assert {:ok, "hello prompt", %{"root_kind" => "user"}} =
             Capabilities.read("prompt", "hello", roots: roots)

    # Default roots follow workspace > user > bundled.
    assert {:ok, %{"root_kind" => "workspace"}} =
             Capabilities.resolve("memory", "pref",
               workspace: ws,
               user_root: user,
               bundled_root: bundle,
               bundled_skills: false
             )

    File.rm!(Path.join(ws, "memory/pref.md"))

    assert {:ok, %{"root_kind" => "user"}} =
             Capabilities.resolve("memory", "pref",
               workspace: ws,
               user_root: user,
               bundled_root: bundle,
               bundled_skills: false
             )
  end

  test "Skills.resolve delegates to the capability registry" do
    assert {:ok, %{"root_kind" => "bundled", "sha256" => sha, "bytes" => bytes}} =
             Skills.resolve("core/rust", roots: [])

    assert String.length(sha) == 64
    assert bytes > 0
  end

  # --- 7. Configured MCP registry ---------------------------------------

  setup do
    previous_servers = Application.fetch_env(:cosmo_host, :mcp_servers)
    previous_file = Application.fetch_env(:cosmo_host, :mcp_registry_file)
    previous_env = System.get_env("COSMO_MCP_SERVERS")
    previous_file_env = System.get_env("COSMO_MCP_REGISTRY_FILE")
    Application.delete_env(:cosmo_host, :mcp_servers)
    Application.delete_env(:cosmo_host, :mcp_registry_file)
    System.delete_env("COSMO_MCP_SERVERS")
    System.delete_env("COSMO_MCP_REGISTRY_FILE")

    on_exit(fn ->
      restore_app(:mcp_servers, previous_servers)
      restore_app(:mcp_registry_file, previous_file)
      restore_env("COSMO_MCP_SERVERS", previous_env)
      restore_env("COSMO_MCP_REGISTRY_FILE", previous_file_env)
    end)

    :ok
  end

  defp restore_app(key, {:ok, value}), do: Application.put_env(:cosmo_host, key, value)
  defp restore_app(key, :error), do: Application.delete_env(:cosmo_host, key)

  defp restore_env(key, nil), do: System.delete_env(key)
  defp restore_env(key, value), do: System.put_env(key, value)

  test "legacy argv server config is preserved with provenance" do
    Application.put_env(:cosmo_host, :mcp_servers, %{"legacy" => ["/bin/echo", "hello"]})

    assert {:ok, spec} = McpRegistry.resolve("legacy")
    assert spec["name"] == "legacy"
    assert spec["command"] == "/bin/echo"
    assert spec["args"] == ["hello"]
    assert spec["argv"] == ["/bin/echo", "hello"]
    assert spec["enable"] == true
    assert spec["tools"] == nil
    assert spec["provenance"]["source"] == "application"
    assert McpRegistry.allowed_tool?("legacy", "anything")
    assert {:ok, [%{"name" => "legacy"}]} = McpRegistry.enabled()
    assert {:ok, nil} = McpRegistry.tools("legacy")
  end

  test "per-server enable and tools allowlist are resolved and validated" do
    Application.put_env(:cosmo_host, :mcp_servers, %{
      "files" => %{
        "command" => "/bin/echo",
        "args" => ["/shared"],
        "enable" => false,
        "tools" => ["read"]
      },
      "web" => %{"command" => "/bin/echo", "args" => [], "tools" => ["get"]},
      "bad" => %{"args" => "not-a-list"}
    })

    assert {:error, "server files is disabled"} = McpRegistry.resolve("files")
    refute McpRegistry.allowed_tool?("files", "read")

    assert {:ok, web} = McpRegistry.resolve("web")
    assert web["tools"] == ["get"]
    assert McpRegistry.allowed_tool?("web", "get")
    refute McpRegistry.allowed_tool?("web", "post")
    assert {:ok, ["get"]} = McpRegistry.tools("web")

    assert {:ok, [%{"name" => "web"}]} = McpRegistry.enabled()
    assert {:error, "server bad is invalid: " <> _} = McpRegistry.resolve("bad")

    assert %{valid: valid, invalid: [%{"name" => "bad"} = invalid]} = McpRegistry.validate()
    assert Enum.sort(Enum.map(valid, & &1["name"])) == ["files", "web"]
    assert invalid["reason"] =~ "command"

    assert {:error, "unknown server; configured: bad, files, web"} =
             McpRegistry.resolve("missing")
  end

  test "file config contributes provenance and application config overrides it" do
    tmp = Path.join(System.tmp_dir!(), "cosmo-mcp-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(tmp) end)
    File.mkdir_p!(tmp)
    path = Path.join(tmp, "mcp.json")

    File.write!(
      path,
      Jason.encode!(%{
        "fromfile" => %{"command" => "/bin/echo", "args" => [], "tools" => ["t"]},
        "shared" => %{"command" => "/bin/echo", "args" => ["file"]}
      })
    )

    Application.put_env(:cosmo_host, :mcp_servers, %{
      "shared" => ["/bin/true"],
      "app" => ["/bin/true"]
    })

    assert {:ok, fromfile} = McpRegistry.resolve("fromfile", file: path)
    assert fromfile["tools"] == ["t"]
    assert fromfile["provenance"]["source"] == "file"
    assert fromfile["provenance"]["path"] == path

    assert {:ok, shared} = McpRegistry.resolve("shared", file: path)
    assert shared["argv"] == ["/bin/true"]
    assert shared["provenance"]["source"] == "application"

    assert {:ok, %{"provenance" => %{"source" => "application"}}} =
             McpRegistry.resolve("app", file: path)

    # With no application config, the environment JSON is still parsed.
    Application.delete_env(:cosmo_host, :mcp_servers)
    System.put_env("COSMO_MCP_SERVERS", Jason.encode!(%{"envsrv" => ["/bin/true"]}))

    assert {:ok, envsrv} = McpRegistry.resolve("envsrv")
    assert envsrv["argv"] == ["/bin/true"]
    assert envsrv["provenance"]["source"] == "env"
  end

  test "McpCall enforces registry enable flags and tool allowlists before starting a server" do
    Application.put_env(:cosmo_host, :mcp_servers, %{
      "web" => %{"command" => "/bin/echo", "args" => [], "tools" => ["get"]},
      "off" => %{"command" => "/bin/echo", "enable" => false}
    })

    assert {:error, "tool other is not allowed on server web"} =
             McpCall.call(%{"server" => "web", "tool" => "other", "arguments" => %{}})

    assert {:error, "server off is disabled"} =
             McpCall.call(%{"server" => "off", "tool" => "get", "arguments" => %{}})
  end
end
