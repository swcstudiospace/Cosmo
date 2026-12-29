defmodule CosmoHost.DapStop do
  @moduledoc """
  `dap_stop`: launch one file under a spawned debug adapter, stop
  on one breakpoint line, and report the stop with its stack
  frames (catalogue, tag `python-build-final-2026-12-23`: required
  params `command`, `path`, `line`; the command is an argv list
  that speaks DAP over stdio).

  The session rides the shared framed-JSON stdio machinery
  (`CosmoHost.StdioPort`): initialize → launch → setBreakpoints →
  configurationDone → the adapter's `stopped` event → stackTrace
  → disconnect, all against one deadline, and the adapter's whole
  process group is killed afterwards — a hung adapter is reaped,
  not leaked.

  Deviation from the catalogue, recorded: the catalogue marks
  `dap_stop` approval not-required, but it spawns an arbitrary
  argv, and the host's standing posture for arbitrary-argv spawns
  is the approval gate (the `mcp_call` build, PR #361, is
  approval-required on exactly this reasoning). The gate lives in
  `CosmoHost.KeptTools` dispatch, in the same arg-carried form as
  every other gated tool; this module is the session itself.
  """

  alias CosmoHost.StdioPort

  @default_ms 30_000
  @max_ms 120_000

  @doc """
  Run one debug session from the tool's args: `\"command\"` (argv
  list), `\"path\"` (the program file), `\"line\"` (the 1-based
  breakpoint line), optional `\"timeout_ms\"`.
  """
  @spec stop(map()) :: {:ok, map()} | {:error, String.t()}
  def stop(%{"command" => command, "path" => path, "line" => line} = args) do
    timeout = args |> Map.get("timeout_ms", @default_ms) |> clamp()

    with :ok <- check_command(command),
         :ok <- check_path(path),
         :ok <- check_line(line) do
      # Its own process: the port and any late output die with it.
      task = Task.async(fn -> session(command, path, line, timeout) end)

      case Task.yield(task, timeout + 5_000) || Task.shutdown(task, :brutal_kill) do
        {:ok, result} -> result
        _ -> {:error, "the adapter did not answer in time"}
      end
    end
  end

  def stop(_args),
    do: {:error, "command (argv list), path and line are required"}

  defp clamp(value) when is_integer(value), do: value |> max(1) |> min(@max_ms)
  defp clamp(_value), do: @default_ms

  defp check_command(command) do
    if is_list(command) and command != [] and Enum.all?(command, &is_binary/1) do
      :ok
    else
      {:error, "command must be a non-empty argv list of strings"}
    end
  end

  defp check_path(path) do
    cond do
      not is_binary(path) or path == "" ->
        {:error, "path must name the program file"}

      not File.regular?(path) ->
        {:error, "dap_stop: #{path} is not a regular file"}

      true ->
        :ok
    end
  end

  defp check_line(line) do
    if is_integer(line) and line >= 1 do
      :ok
    else
      {:error, "line must be a positive integer (1-based)"}
    end
  end

  # ---------------------------------------------------------------

  defp session(command, path, line, timeout) do
    deadline = System.monotonic_time(:millisecond) + timeout

    case StdioPort.spawn(command) do
      {:error, reason} ->
        {:error, reason}

      {:ok, port, os_pid} ->
        try do
          run(port, path, line, deadline)
        after
          StdioPort.kill_group(os_pid)
        end
    end
  end

  defp run(port, path, line, deadline) do
    state = StdioPort.new_state()

    with {:ok, state} <-
           request(port, deadline, state, 1, "initialize", %{
             "adapterID" => "cosmo-dap-fixture",
             "pathFormat" => "path",
             "linesStartAt1" => true,
             "columnsStartAt1" => true,
             "supportsRunInTerminalRequest" => false
           }),
         {:ok, state} <-
           request(port, deadline, state, 2, "launch", %{"program" => path}),
         {:ok, state} <-
           request(port, deadline, state, 3, "setBreakpoints", %{
             "source" => %{"path" => path},
             "breakpoints" => [%{"line" => line}]
           }),
         {:ok, state} <-
           request(port, deadline, state, 4, "configurationDone", %{}),
         {:ok, stopped, state} <- await_stopped(port, deadline, state),
         {:ok, frames, state} <-
           stack_trace(port, deadline, state, stopped["threadId"]),
         :ok <- disconnect(port) do
      _ = state

      {:ok,
       %{
         "stopped" => %{
           "reason" => stopped["reason"],
           "thread_id" => stopped["threadId"],
           "line" => line,
           "path" => path
         },
         "frames" => frames,
         "frame_count" => length(frames)
       }}
    end
  end

  # Send one request and read until its successful response;
  # events and adapter→client requests pass by.
  defp request(port, deadline, state, seq, command, arguments) do
    message = %{
      "seq" => seq,
      "type" => "request",
      "command" => command,
      "arguments" => arguments
    }

    with :ok <- StdioPort.send_msg(port, message) do
      case await_response(port, deadline, state, seq, command) do
        {:ok, _response, state} -> {:ok, state}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  defp await_response(port, deadline, state, seq, command) do
    result =
      StdioPort.await(
        port,
        deadline,
        state,
        fn msg, _acc ->
          cond do
            msg["type"] == "response" and msg["request_seq"] == seq and
                msg["success"] == true ->
              {:done, {:ok, msg}}

            msg["type"] == "response" and msg["request_seq"] == seq ->
              {:done, {:error, msg["message"] || "the adapter refused #{command}"}}

            true ->
              {:cont, nil}
          end
        end,
        nil
      )

    case result do
      {:ok, {:ok, response}, state} -> {:ok, response, state}
      {:ok, {:error, reason}, _state} -> {:error, reason}
      {:error, reason, _state} -> {:error, reason}
    end
  end

  defp await_stopped(port, deadline, state) do
    case StdioPort.await(
           port,
           deadline,
           state,
           fn msg, _acc ->
             if msg["type"] == "event" and msg["event"] == "stopped" do
               {:done, msg["body"] || %{}}
             else
               {:cont, nil}
             end
           end,
           nil
         ) do
      {:ok, body, state} -> {:ok, body, state}
      {:error, reason, _state} -> {:error, reason}
    end
  end

  defp stack_trace(port, deadline, state, thread_id) do
    message = %{
      "seq" => 5,
      "type" => "request",
      "command" => "stackTrace",
      "arguments" => %{"threadId" => thread_id, "startFrame" => 0, "levels" => 20}
    }

    with :ok <- StdioPort.send_msg(port, message) do
      case await_response(port, deadline, state, 5, "stackTrace") do
        {:ok, %{"body" => %{"stackFrames" => frames}}, state} when is_list(frames) ->
          {:ok, Enum.map(frames, &frame/1), state}

        {:ok, _response, _state} ->
          {:error, "the adapter answered stackTrace without stack frames"}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  defp frame(frame) do
    %{
      "id" => frame["id"],
      "name" => frame["name"],
      "line" => frame["line"],
      "column" => frame["column"],
      "source" => get_in(frame, ["source", "path"])
    }
  end

  defp disconnect(port) do
    _ =
      StdioPort.send_msg(port, %{
        "seq" => 6,
        "type" => "request",
        "command" => "disconnect",
        "arguments" => %{"terminateDebuggee" => true}
      })

    :ok
  end
end
