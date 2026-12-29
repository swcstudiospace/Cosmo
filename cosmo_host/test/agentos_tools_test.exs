defmodule CosmoHost.AgentOsToolsTest do
  use ExUnit.Case, async: false

  alias CosmoHost.KeptTools

  @reads ~w(agentos_fs_list agentos_fs_read agentos_fs_stat)
  @writes ~w(agentos_fs_write agentos_fs_move agentos_fs_remove agentos_exec)

  setup do
    previous = Application.get_env(:cosmo_host, :agentos)
    dir = Path.join(System.tmp_dir!(), "agentos-tools-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)

    on_exit(fn ->
      File.rm_rf!(dir)

      if previous,
        do: Application.put_env(:cosmo_host, :agentos, previous),
        else: Application.delete_env(:cosmo_host, :agentos)
    end)

    %{dir: dir}
  end

  # A port program that keeps the request it was sent and replies {"ok":true}.
  defp recording_port(dir) do
    request = Path.join(dir, "request.json")
    path = Path.join(dir, "port")

    File.write!(path, """
    #!/bin/sh
    len=$(head -c 4 | od -An -tu1 | awk '{print $1*16777216+$2*65536+$3*256+$4}')
    head -c "$len" > #{request}
    printf '\\000\\000\\000\\013{"ok":true}'
    cat > /dev/null
    """)

    File.chmod!(path, 0o755)
    Application.put_env(:cosmo_host, :agentos, shared: dir, sidecar: "/unused", binary: path)
    fn -> request |> File.read!() |> Jason.decode!() end
  end

  test "reads are sensitive and changes need approval" do
    for tool <- @reads ++ @writes, do: assert(tool in KeptTools.tools())
    for tool <- @reads, do: assert(tool in KeptTools.sensitive_tools())
    for tool <- @writes, do: assert(tool in KeptTools.approval_required_tools())
    for tool <- @reads ++ @writes, do: refute(tool in KeptTools.read_tools())
  end

  test "an unapproved change never reaches the side machine", %{dir: dir} do
    recording_port(dir)

    for tool <- @writes do
      assert {:error, %{"error" => "approval_required: " <> _}} =
               KeptTools.run(tool, %{"path" => "a", "command" => "true"})
    end

    refute File.exists?(Path.join(dir, "request.json"))
  end

  test "only the operation's own arguments reach the port", %{dir: dir} do
    sent = recording_port(dir)

    assert {:ok, %{"ok" => true}} =
             KeptTools.run("agentos_fs_write", %{
               "path" => "notes/a.txt",
               "content" => "hi",
               "approved" => true,
               "op" => "exec",
               "command" => "rm -rf /"
             })

    assert sent.() == %{"op" => "write", "path" => "notes/a.txt", "content" => "hi"}
  end

  test "a receipt names the path and digest, never the content or command" do
    write = %{"op" => "write", "path" => "a.txt", "content" => "aGk=", "encoding" => "base64"}

    assert CosmoHost.AgentOs.detail(write, {:ok, %{}}) ==
             "path=a.txt sha256=8f434346648f6b96df89dda901c5176b10a6d83961dd3c1ac88b59b2dc327aa4 bytes=2"

    exec = %{"op" => "exec", "command" => "echo secret"}
    detail = CosmoHost.AgentOs.detail(exec, {:ok, %{"exit_code" => 0}})
    assert detail =~ ~r/^command_sha256=[0-9a-f]{64} exit=0$/
    refute detail =~ "secret"

    assert CosmoHost.AgentOs.detail(%{"op" => "move", "from" => "a", "to" => "b"}, {:error, "x"}) ==
             "from=a to=b"
  end

  test "an unconfigured host refuses by name" do
    Application.delete_env(:cosmo_host, :agentos)

    assert {:error, %{"error" => "agentos_not_configured" <> _}} =
             KeptTools.run("agentos_fs_list", %{})
  end
end
