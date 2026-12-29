# A fixture debug adapter for the dap_stop tests and workflow checks.
#
# Speaks Content-Length-framed DAP over stdio, just well enough to
# exercise CosmoHost.DapStop honestly:
#
#   * `initialize` / `launch` / `setBreakpoints` /
#     `configurationDone` are answered successfully; setBreakpoints
#     remembers the requested line and the launch remembers the
#     program path.
#   * After `configurationDone` it sends a `stopped` event with
#     reason "breakpoint" on thread 1.
#   * `stackTrace` returns two frames: the top frame sits on the
#     breakpoint line in the launched program.
#   * With FAKE_DAP_HANG=1 it never answers `initialize` (timeout /
#     reaping tests); with FAKE_DAP_PID_FILE set it writes its own
#     OS pid there first, so a test can prove the hung adapter
#     process itself was reaped. (A child spawned from inside the
#     fixture would go through the fixture VM's own port layer and
#     land in a process group of its own — not the group the host
#     kills — so the reaping proof is taken on the adapter's own
#     pid, which is the process the tool spawned.)
#   * With FAKE_DAP_MARKER set, `launch` writes that file (proves
#     the session actually ran — the approval-gate test asserts it
#     was NOT written).

defmodule FakeDap do
  def run do
    maybe_pid_file()
    loop(%{seq: 100, program: nil, line: nil})
  end

  defp maybe_pid_file do
    case System.get_env("FAKE_DAP_PID_FILE") do
      nil -> :ok
      "" -> :ok
      file -> File.write!(file, :os.getpid())
    end
  end

  defp loop(state) do
    case read_message() do
      :eof -> :ok
      message -> loop(handle(message, state))
    end
  end

  defp handle(%{"command" => "initialize", "seq" => seq}, state) do
    if System.get_env("FAKE_DAP_HANG") == "1" do
      Process.sleep(:infinity)
    end

    respond(seq, "initialize", %{"supportsConfigurationDoneRequest" => true})
    state
  end

  defp handle(%{"command" => "launch", "seq" => seq, "arguments" => args}, state) do
    case System.get_env("FAKE_DAP_MARKER") do
      nil -> :ok
      "" -> :ok
      file -> File.write!(file, "launched")
    end

    respond(seq, "launch", %{})
    %{state | program: args["program"]}
  end

  defp handle(%{"command" => "setBreakpoints", "seq" => seq, "arguments" => args}, state) do
    [%{"line" => line}] = args["breakpoints"]

    respond(seq, "setBreakpoints", %{
      "breakpoints" => [%{"verified" => true, "line" => line}]
    })

    %{state | line: line}
  end

  defp handle(%{"command" => "configurationDone", "seq" => seq} = _msg, state) do
    respond(seq, "configurationDone", %{})

    send_message(%{
      "seq" => state.seq,
      "type" => "event",
      "event" => "stopped",
      "body" => %{
        "reason" => "breakpoint",
        "threadId" => 1,
        "allThreadsStopped" => true
      }
    })

    %{state | seq: state.seq + 1}
  end

  defp handle(%{"command" => "stackTrace", "seq" => seq}, state) do
    respond(seq, "stackTrace", %{
      "stackFrames" => [
        %{
          "id" => 1,
          "name" => "main",
          "line" => state.line,
          "column" => 1,
          "source" => %{"name" => Path.basename(state.program || ""), "path" => state.program}
        },
        %{
          "id" => 2,
          "name" => "<entry>",
          "line" => 1,
          "column" => 1,
          "source" => %{"name" => Path.basename(state.program || ""), "path" => state.program}
        }
      ],
      "totalFrames" => 2
    })

    state
  end

  defp handle(%{"command" => "disconnect", "seq" => seq}, state) do
    respond(seq, "disconnect", %{})
    state
  end

  defp handle(_message, state), do: state

  defp respond(request_seq, command, body) do
    send_message(%{
      "seq" => request_seq + 1000,
      "type" => "response",
      "request_seq" => request_seq,
      "command" => command,
      "success" => true,
      "body" => body
    })
  end

  # ---------------------------------------------------------------
  # Framing (same shape as test/support/fake_lsp_server.exs)

  defp read_message do
    case read_headers("") do
      :eof ->
        :eof

      headers ->
        length =
          headers
          |> String.split("\r\n")
          |> Enum.find_value(fn line ->
            case String.split(line, ":", parts: 2) do
              ["Content-Length", value] -> String.trim(value) |> String.to_integer()
              _ -> nil
            end
          end)

        body = IO.binread(:stdio, length)
        Jason.decode!(body)
    end
  end

  defp read_headers(acc) do
    case IO.binread(:stdio, 1) do
      :eof ->
        :eof

      byte ->
        acc = acc <> byte

        if String.ends_with?(acc, "\r\n\r\n") do
          acc
        else
          read_headers(acc)
        end
    end
  end

  defp send_message(message) do
    body = Jason.encode!(message)
    IO.binwrite(:stdio, "Content-Length: #{byte_size(body)}\r\n\r\n" <> body)
  end
end

FakeDap.run()
