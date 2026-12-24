defmodule CosmoHost.Connections.UltrathinkKeyTest do
  @moduledoc """
  The connector key must reach curl without ever being a command-line
  argument: `sudo` logs arguments to the system journal and `/proc`
  shows them to local users. These tests run the real shell pipeline
  with stand-ins for `sudo` and `curl` on PATH that record what they
  were given.
  """

  # Rewrites PATH and application env, both global.
  use ExUnit.Case, async: false

  alias CosmoHost.Connections
  alias CosmoHost.Connections.Ultrathink

  @key "test-only-connector-key-0123456789abcdef"

  @reply ~s({"jsonrpc":"2.0","id":1,"result":{"structuredContent":{"sessions":[]}}})

  setup do
    dir = Path.join(System.tmp_dir!(), "ut-key-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)

    argv_log = Path.join(dir, "argv.log")
    stdin_log = Path.join(dir, "stdin.log")
    stdin_reads_log = Path.join(dir, "stdin-reads.log")
    env_file = Path.join(dir, "ultrathink.env")
    File.write!(env_file, "OTHER=1\nULTRATHINK_CONNECTOR_KEY=#{@key}\n")

    # `sudo` records its arguments, one per line, then runs the command
    # unprivileged.
    stub!(dir, "sudo", """
    printf '%s\\n' "$@" >> '#{argv_log}'
    [ "$1" = "-n" ] && shift
    exec "$@"
    """)

    # `curl` reads stdin only when asked to (`-H @-`), as the real one
    # does, and fails when it is not asked to.
    stub!(dir, "curl", """
    printf '%s\\n' "$@" >> '#{argv_log}'
    # The reads log is per invocation: one request, one curl run.
    printf '' > '#{stdin_reads_log}'
    previous=''
    seen=''
    for argument in "$@"; do
      if [ "$previous" = '-d' ]; then
        case "$argument" in
          @*) stat -c %a "${argument#@}" >> '#{argv_log}' ;;
        esac
      fi
      if [ "$previous" = '-H' ] && [ "$argument" = '@-' ]; then
        # A second read of stdin would mean a second header source.
        [ -n "$seen" ] && exit 65
        printf 'read\\n' >> '#{stdin_reads_log}'
        cat > '#{stdin_log}'
        seen=1
      fi
      previous="$argument"
    done
    if [ -n "$seen" ]; then
      printf '%s' '#{@reply}'
      exit 0
    fi
    exit 64
    """)

    path = System.get_env("PATH")
    config = Application.get_env(:cosmo_host, Connections, [])
    System.put_env("PATH", dir <> ":" <> path)
    configure(config, ultrathink_env_file: env_file)

    on_exit(fn ->
      System.put_env("PATH", path)
      Application.put_env(:cosmo_host, Connections, config)
      File.rm_rf!(dir)
    end)

    %{
      dir: dir,
      config: config,
      env_file: env_file,
      argv_log: argv_log,
      stdin_log: stdin_log,
      stdin_reads_log: stdin_reads_log
    }
  end

  test "read/0 sends the key on stdin and never as an argument", context do
    result = Ultrathink.read()

    assert_key_only_on_stdin(context)
    assert {:ok, %{"sessions" => 0}} = result
  end

  test "call_tool/2 sends the key on stdin and never as an argument", context do
    result = Ultrathink.call_tool("ultrathink_status", %{"sessionId" => "s-1"})

    assert_key_only_on_stdin(context)
    assert {:ok, %{"tool" => "ultrathink_status"}} = result
  end

  test "the last key assignment wins, as it does for the service", context do
    File.write!(
      context.env_file,
      "ULTRATHINK_CONNECTOR_KEY=superseded\nULTRATHINK_CONNECTOR_KEY=#{@key}\n"
    )

    assert {:ok, _} = Ultrathink.read()
    assert_key_only_on_stdin(context)
  end

  test "quoted or whitespace-padded key values are unquoted like the service loader", context do
    for contents <- [
          "ULTRATHINK_CONNECTOR_KEY=\"#{@key}\"\n",
          "ULTRATHINK_CONNECTOR_KEY='#{@key}'\n",
          "ULTRATHINK_CONNECTOR_KEY=  #{@key}  \n",
          "ULTRATHINK_CONNECTOR_KEY=\"#{@key}\" \r\n"
        ] do
      File.write!(context.env_file, contents)

      assert {:ok, _} = Ultrathink.read()
      assert_key_only_on_stdin(context)
    end
  end

  test "a key with interior whitespace or control chars is rejected, no request made", context do
    for contents <- [
          "ULTRATHINK_CONNECTOR_KEY=#{@key} extra\n",
          "ULTRATHINK_CONNECTOR_KEY=abc\rdef\n",
          "ULTRATHINK_CONNECTOR_KEY=abc\tdef\n",
          "ULTRATHINK_CONNECTOR_KEY=abcédef\n"
        ] do
      File.write!(context.env_file, contents)

      assert {:error, reason} = Ultrathink.read()
      assert reason =~ "exec exit 3"
      assert reason =~ "not a single token of visible ASCII"
      refute File.exists?(context.stdin_log)
      refute File.read!(context.argv_log) =~ "curl"
    end
  end

  test "CRLF line endings do not reach the header", context do
    File.write!(context.env_file, "ULTRATHINK_CONNECTOR_KEY=#{@key}\r\n")

    assert {:ok, _} = Ultrathink.read()
    assert_key_only_on_stdin(context)
  end

  test "a URL that is not the loopback endpoint never gets the key", context do
    for url <- [
          "https://evil.example/mcp",
          "https://127.0.0.1:8795@evil.example/mcp",
          "http://127.0.0.1:8795/mcp",
          "-K/tmp/curlrc",
          "https://127.0.0.1/mcp",
          "https://127.0.0.1:443/mcp",
          "https://127.0.0.1:8795/other",
          "https://127.0.0.1:8795/mcp/",
          "https://127.0.0.1:8795/mcp?x=1",
          "https://127.0.0.1:8795/mcp#frag",
          "https://user@127.0.0.1:8795/mcp"
        ] do
      configure(context.config,
        ultrathink_env_file: context.env_file,
        ultrathink_url: url
      )

      assert {:error, reason} = Ultrathink.read()
      assert reason =~ "not a loopback https URL"
      refute File.exists?(context.argv_log)
      refute File.exists?(context.stdin_log)
    end
  end

  test "a missing or empty key is named as such and no request is made", context do
    for contents <- ["OTHER=1\n", "ULTRATHINK_CONNECTOR_KEY=\n"] do
      File.write!(context.env_file, contents)

      assert {:error, reason} = Ultrathink.read()
      assert reason =~ "exec exit 3: no Ultrathink connector key readable"
      refute File.exists?(context.stdin_log)
      refute File.read!(context.argv_log) =~ "curl"
      refute File.read!(context.argv_log) =~ "-X"
    end
  end

  test "configured values are passed as data, never run by the shell", context do
    env_file = Path.join(context.dir, "odd name; $(exit 9) `exit 9`.env")
    File.cp!(context.env_file, env_file)
    url = "https://127.0.0.1:8795/mcp"
    configure(context.config, ultrathink_env_file: env_file, ultrathink_url: url)

    assert {:ok, _} = Ultrathink.read()
    lines = context.argv_log |> File.read!() |> String.split("\n")
    assert url in lines
    assert env_file in lines
    assert_key_only_on_stdin(context)
  end

  test "an unreadable env file is a named failure and no request is made", context do
    File.rm!(context.env_file)

    assert {:error, reason} = Ultrathink.read()
    assert reason =~ "exec exit 3"
    assert reason =~ "no Ultrathink connector key readable"
    refute File.exists?(context.stdin_log)
    refute File.read!(context.argv_log) =~ "curl"
  end

  defp assert_key_only_on_stdin(%{
         argv_log: argv_log,
         stdin_log: stdin_log,
         stdin_reads_log: stdin_reads_log
       }) do
    argv = File.read!(argv_log)
    refute argv =~ @key
    assert argv =~ "-H\n@-\n"
    assert argv =~ "\n600\n"
    assert File.read!(stdin_log) == "x-connector-key: #{@key}\n"
    # Exactly one read of stdin: one header source, one header line.
    assert File.read!(stdin_reads_log) == "read\n"
  end

  defp configure(config, overrides) do
    Application.put_env(:cosmo_host, Connections, Keyword.merge(config, overrides))
  end

  defp stub!(dir, name, body) do
    file = Path.join(dir, name)
    File.write!(file, "#!/bin/sh\n" <> body)
    File.chmod!(file, 0o755)
  end
end
