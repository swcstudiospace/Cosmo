defmodule CosmoHost.McpCallTest do
  use ExUnit.Case, async: false

  alias CosmoHost.KeptTools

  setup do
    previous = Application.get_env(:cosmo_host, :mcp_servers)
    dir = Path.join(System.tmp_dir!(), "mcp-call-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)

    on_exit(fn ->
      File.rm_rf!(dir)

      if previous,
        do: Application.put_env(:cosmo_host, :mcp_servers, previous),
        else: Application.delete_env(:cosmo_host, :mcp_servers)
    end)

    %{dir: dir}
  end

  # A shell stand-in for an MCP server: it answers each request by its id.
  defp server(dir, on_call) do
    path = Path.join(dir, "server")

    File.write!(path, """
    #!/bin/sh
    while IFS= read -r line; do
      case "$line" in
        *'"method":"initialize"'*)
          echo '{"jsonrpc":"2.0","method":"notifications/message","params":{}}'
          echo '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-06-18"}}' ;;
        *'"method":"tools/call"'*)
          #{on_call} ;;
      esac
    done
    """)

    File.chmod!(path, 0o755)
    Application.put_env(:cosmo_host, :mcp_servers, %{"fixture" => [path]})
  end

  defp call(args) do
    KeptTools.run(
      "mcp_call",
      Map.merge(%{"server" => "fixture", "tool" => "echo", "approved" => true}, args)
    )
  end

  defp refused(args) do
    assert {:error, %{"error" => error}} = call(args)
    error
  end

  test "an unapproved call starts nothing", %{dir: dir} do
    marker = Path.join(dir, "ran")
    server(dir, "touch #{marker}")
    assert "approval_required: " <> _ = refused(%{"approved" => false})
    refute File.exists?(marker)
  end

  test "a call returns the tool's content", %{dir: dir} do
    server(
      dir,
      ~s(echo '{"jsonrpc":"2.0","id":2,"result":{"content":[{"type":"text","text":"hi"}]}}')
    )

    assert {:ok, %{"result" => result}} = call(%{"arguments" => %{"a" => 1}})
    assert result["content"] == [%{"type" => "text", "text" => "hi"}]
    assert result["is_error"] == false
  end

  test "the server's refusal, its death and silence are errors", %{dir: dir} do
    server(dir, ~s(echo '{"jsonrpc":"2.0","id":2,"error":{"code":-1,"message":"no tool"}}'))
    assert refused(%{}) == "the server refused: no tool"

    server(dir, "exit 4")
    assert refused(%{}) == "the server ended before it answered (exit 4)"

    server(dir, "sleep 30")
    assert refused(%{"timeout_ms" => 500}) == "the server did not answer in time"
  end

  test "what the server started is killed with it", %{dir: dir} do
    pid_file = Path.join(dir, "child")
    server(dir, "sleep 30 & echo $! > #{pid_file}; wait")
    assert refused(%{"timeout_ms" => 1_000}) == "the server did not answer in time"

    pid = pid_file |> File.read!() |> String.trim()

    assert Enum.any?(1..50, fn _ ->
             Process.sleep(20)
             not alive?(pid)
           end)
  end

  test "killing the caller kills the server tree", %{dir: dir} do
    pid_file = Path.join(dir, "child")
    server(dir, "sleep 60 & echo $! > #{pid_file}; wait")

    {caller, ref} = spawn_monitor(fn -> call(%{"timeout_ms" => 30_000}) end)

    assert Enum.any?(1..500, fn _ ->
             Process.sleep(20)
             match?({:ok, <<_, _::binary>>}, File.read(pid_file))
           end)

    pid = pid_file |> File.read!() |> String.trim()
    Process.exit(caller, :kill)
    assert_receive {:DOWN, ^ref, :process, ^caller, :killed}, 5_000

    assert Enum.any?(1..500, fn _ ->
             Process.sleep(20)
             not alive?(pid)
           end)
  end

  test "the server inherits no host secret", %{dir: dir} do
    secret = "COSMO_TEST_SECRET_#{System.unique_integer([:positive])}"
    System.put_env(secret, "hunter2")
    on_exit(fn -> System.delete_env(secret) end)
    env_file = Path.join(dir, "env")
    server(dir, "env > #{env_file}; exit 0")

    refused(%{})
    env = File.read!(env_file)
    assert env =~ ~r/^PATH=/m
    refute env =~ secret
  end

  # A killed process may linger as a zombie until it is reaped.
  defp alive?(pid) do
    case File.read("/proc/#{pid}/stat") do
      {:ok, stat} -> not String.contains?(stat, ") Z ")
      {:error, _} -> false
    end
  end

  test "only a configured name can be started", %{dir: dir} do
    server(dir, "true")
    assert refused(%{"server" => "/bin/sh"}) == "unknown server; configured: fixture"

    Application.delete_env(:cosmo_host, :mcp_servers)
    assert "mcp_call_not_configured" <> _ = refused(%{})
  end

  test "mcp_tools lists a configured server's tools, once approved", %{dir: dir} do
    path = Path.join(dir, "lister")

    File.write!(path, """
    #!/bin/sh
    while IFS= read -r line; do
      case "$line" in
        *'"method":"initialize"'*) echo '{"jsonrpc":"2.0","id":1,"result":{}}' ;;
        *'"method":"tools/list"'*)
          echo '{"jsonrpc":"2.0","id":2,"result":{"tools":[{"name":"echo","extra":1}]}}' ;;
      esac
    done
    """)

    File.chmod!(path, 0o755)
    Application.put_env(:cosmo_host, :mcp_servers, %{"fixture" => [path]})

    assert {:error, %{"error" => "approval_required: " <> _}} =
             KeptTools.run("mcp_tools", %{"server" => "fixture"})

    assert {:ok, %{"result" => result}} =
             KeptTools.run("mcp_tools", %{"server" => "fixture", "approved" => true})

    assert result["tools"] == [%{"name" => "echo"}]
    refute result["more"]
  end
end
