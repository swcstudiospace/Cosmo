defmodule OmegaHost.Connections.UltrathinkKeyTest do
  @moduledoc """
  The connector key must reach curl without ever being a command-line
  argument: `sudo` logs arguments to the system journal and `/proc`
  shows them to local users. These tests run the real shell pipeline
  with stand-ins for `sudo` and `curl` on PATH that record what they
  were given.
  """

  # Rewrites PATH and application env, both global.
  use ExUnit.Case, async: false

  alias OmegaHost.Connections
  alias OmegaHost.Connections.Ultrathink

  @key "test-only-connector-key-0123456789abcdef"

  @reply ~s({"jsonrpc":"2.0","id":1,"result":{"structuredContent":{"sessions":[]}}})

  setup do
    dir = Path.join(System.tmp_dir!(), "ut-key-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)

    argv_log = Path.join(dir, "argv.log")
    stdin_log = Path.join(dir, "stdin.log")
    env_file = Path.join(dir, "ultrathink.env")
    File.write!(env_file, "OTHER=1\nULTRATHINK_CONNECTOR_KEY=#{@key}\n")

    # `sudo` records its arguments, then runs the command unprivileged.
    stub!(dir, "sudo", """
    printf '%s\\n' "$*" >> '#{argv_log}'
    [ "$1" = "-n" ] && shift
    exec "$@"
    """)

    # `curl` reads stdin only when asked to (`-H @-`), as the real one does.
    stub!(dir, "curl", """
    printf '%s\\n' "$*" >> '#{argv_log}'
    case "$*" in *"-H @-"*) cat > '#{stdin_log}' ;; esac
    printf '%s' '#{@reply}'
    """)

    path = System.get_env("PATH")
    config = Application.get_env(:omega_host, Connections, [])
    System.put_env("PATH", dir <> ":" <> path)

    Application.put_env(
      :omega_host,
      Connections,
      Keyword.put(config, :ultrathink_env_file, env_file)
    )

    on_exit(fn ->
      System.put_env("PATH", path)
      Application.put_env(:omega_host, Connections, config)
      File.rm_rf!(dir)
    end)

    %{argv_log: argv_log, stdin_log: stdin_log}
  end

  test "read/0 sends the key on stdin and never as an argument", context do
    assert {:ok, %{"sessions" => 0}} = Ultrathink.read()
    assert_key_only_on_stdin(context)
  end

  test "call_tool/2 sends the key on stdin and never as an argument", context do
    assert {:ok, %{"tool" => "ultrathink_status"}} =
             Ultrathink.call_tool("ultrathink_status", %{"sessionId" => "s-1"})

    assert_key_only_on_stdin(context)
  end

  defp assert_key_only_on_stdin(%{argv_log: argv_log, stdin_log: stdin_log}) do
    argv = File.read!(argv_log)
    refute argv =~ @key
    assert argv =~ "-H @-"
    assert File.read!(stdin_log) == "x-connector-key: #{@key}\n"
  end

  defp stub!(dir, name, body) do
    file = Path.join(dir, name)
    File.write!(file, "#!/bin/sh\n" <> body)
    File.chmod!(file, 0o755)
  end
end
