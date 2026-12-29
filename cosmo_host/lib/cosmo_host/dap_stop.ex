defmodule CosmoHost.DapStop do
  @moduledoc """
  `dap_stop`: run one program from the agent workspace under a debug adapter,
  stop at one breakpoint line and report the stack there. The adapter speaks DAP
  over stdio; it and the program are killed afterwards.

  Only adapters the operator names can be started:

      config :cosmo_host, :dap_adapters, %{"lldb" => ["/usr/bin/lldb-dap"]}

  The program and the breakpoint file must be regular files inside the
  workspace, reached through no symlink.
  """

  alias CosmoHost.Agent.Workspace
  alias CosmoHost.CheckpointPolicy
  alias CosmoHost.StdioProcess

  @default_ms 30_000
  @max_ms 120_000
  @max_bytes 4_194_304
  @max_frames 50
  @max_file_bytes 100_000_000

  @doc "Stop `program` at `line` of `file` (default: the program) and report the stack."
  @spec run(map()) :: {:ok, map()} | {:error, String.t()}
  def run(%{"adapter" => adapter, "program" => program, "line" => line} = args)
      when is_binary(adapter) and is_binary(program) and is_integer(line) and line > 0 do
    file = Map.get(args, "file", program)
    program_args = Map.get(args, "args", [])
    timeout = args |> Map.get("timeout_ms", @default_ms) |> clamp()

    with true <- strings?(program_args) || {:error, "args must be a list of strings"},
         {:ok, argv} <- argv(adapter),
         {:ok, root} <- root(),
         {:ok, program_path} <- confined(root, program),
         {:ok, file_path} <- confined(root, file) do
      target = %{
        program: program_path,
        args: program_args,
        file: file_path,
        line: line,
        cwd: root
      }

      # Its own process: the port and any late output die with it.
      task = Task.async(fn -> session(argv, target, timeout) end)

      case Task.yield(task, timeout + 5_000) || Task.shutdown(task, :brutal_kill) do
        {:ok, result} -> result
        _ -> {:error, "the breakpoint was not reached in time"}
      end
    end
  end

  def run(_args), do: {:error, "adapter and program must be strings and line a positive number"}

  defp clamp(value) when is_integer(value), do: value |> max(1) |> min(@max_ms)
  defp clamp(_value), do: @default_ms

  defp strings?(list), do: is_list(list) and Enum.all?(list, &is_binary/1)

  defp argv(adapter) do
    case Application.get_env(:cosmo_host, :dap_adapters, %{}) do
      adapters when map_size(adapters) == 0 ->
        {:error, "dap_stop_not_configured: no debug adapter is set on this host"}

      %{^adapter => [command | rest]} when is_binary(command) ->
        case System.find_executable(command) do
          nil -> {:error, "the adapter's command was not found"}
          path -> {:ok, [path | rest]}
        end

      adapters ->
        names = adapters |> Map.keys() |> Enum.sort() |> Enum.join(", ")
        {:error, "unknown adapter; configured: " <> names}
    end
  end

  defp root do
    case Workspace.root() do
      nil -> {:error, "no agent workspace is set on this host"}
      root -> {:ok, root}
    end
  end

  defp confined(root, relative) when is_binary(relative) do
    parts = String.split(relative, "/", trim: true)

    cond do
      Path.type(relative) != :relative or parts == [] or ".." in parts or ".git" in parts ->
        {:error, "paths must be relative to the workspace and stay inside it"}

      true ->
        with {:ok, _content} <- CheckpointPolicy.confined_read(root, relative, @max_file_bytes) do
          {:ok, Path.join([root | parts])}
        end
    end
  end

  defp confined(_root, _relative), do: {:error, "file must be a string"}

  defp session(argv, target, timeout) do
    StdioProcess.with_port(argv, [cd: target.cwd], fn port ->
      state = %{
        port: port,
        buffer: "",
        read: 0,
        seq: 0,
        deadline: System.monotonic_time(:millisecond) + timeout
      }

      drive(state, target)
    end)
  rescue
    ErlangError -> {:error, "the adapter could not be started"}
    ArgumentError -> {:error, "the adapter ended early"}
  end

  # initialize, launch, then on `initialized` set the breakpoint and release the
  # program; wait for it to stop and ask for the stack.
  defp drive(state, target) do
    with {:ok, state, id} <- send_request(state, "initialize", %{"adapterID" => "cosmo"}),
         {:ok, state, _} <- await(state, &response?(&1, id)),
         {:ok, state, _id} <-
           send_request(state, "launch", %{
             "program" => target.program,
             "args" => target.args,
             "cwd" => target.cwd
           }),
         {:ok, state, _} <- await(state, &event?(&1, "initialized")),
         {:ok, state, id} <-
           send_request(state, "setBreakpoints", %{
             "source" => %{"path" => target.file},
             "breakpoints" => [%{"line" => target.line}]
           }),
         {:ok, state, _} <- await(state, &response?(&1, id)),
         {:ok, state, _id} <- send_request(state, "configurationDone", %{}),
         {:ok, state, stop} <- await(state, &(event?(&1, "stopped") or ended?(&1))) do
      stack(state, stop)
    end
  end

  defp stack(_state, %{"event" => event}) when event != "stopped",
    do: {:error, "the program ended without reaching the breakpoint"}

  defp stack(state, %{"body" => body}) do
    thread = body["threadId"] || 1

    with {:ok, state, id} <-
           send_request(state, "stackTrace", %{"threadId" => thread, "levels" => @max_frames}),
         {:ok, _state, %{"body" => %{"stackFrames" => frames}}} <-
           await(state, &response?(&1, id)) do
      {:ok,
       %{
         "reason" => body["reason"],
         "thread_id" => thread,
         "frames" => frames |> Enum.take(@max_frames) |> Enum.map(&frame/1)
       }}
    end
  end

  defp frame(frame) do
    %{
      "name" => frame["name"],
      "path" => get_in(frame, ["source", "path"]),
      "line" => frame["line"],
      "column" => frame["column"]
    }
  end

  defp response?(message, id),
    do: message["type"] == "response" and message["request_seq"] == id

  defp event?(message, name), do: message["type"] == "event" and message["event"] == name
  defp ended?(message), do: event?(message, "terminated") or event?(message, "exited")

  defp send_request(state, command, arguments) do
    seq = state.seq + 1
    message = %{"seq" => seq, "type" => "request", "command" => command, "arguments" => arguments}

    case Jason.encode(message) do
      {:ok, body} ->
        Port.command(state.port, "Content-Length: #{byte_size(body)}\r\n\r\n" <> body)
        {:ok, %{state | seq: seq}, seq}

      {:error, _} ->
        {:error, "arguments are not valid JSON"}
    end
  end

  # Read frames until one matches. A failed response ends the call.
  defp await(state, match) do
    case next_frame(state.buffer) do
      {:ok, message, rest} ->
        state = %{state | buffer: rest}

        cond do
          message["type"] == "response" and message["success"] == false ->
            reason = String.slice(to_string(message["message"]), 0, 500)
            {:error, "the adapter refused #{message["command"]}: #{reason}"}

          match.(message) ->
            {:ok, state, message}

          true ->
            await(state, match)
        end

      :more ->
        receive_more(state, match)

      :bad ->
        {:error, "the adapter sent a frame that is not DAP"}
    end
  end

  defp receive_more(%{port: port} = state, match) do
    receive do
      {^port, {:data, data}} ->
        read = state.read + byte_size(data)

        if read > @max_bytes,
          do: {:error, "the adapter sent more than #{@max_bytes} bytes"},
          else: await(%{state | buffer: state.buffer <> data, read: read}, match)

      {^port, {:exit_status, status}} ->
        {:error, "the adapter ended early (exit #{status})"}
    after
      max(state.deadline - System.monotonic_time(:millisecond), 0) ->
        {:error, "the breakpoint was not reached in time"}
    end
  end

  defp next_frame(buffer) do
    with [headers, rest] <- :binary.split(buffer, "\r\n\r\n"),
         {:ok, length} <- content_length(headers) do
      case rest do
        <<body::binary-size(^length), tail::binary>> ->
          case Jason.decode(body) do
            {:ok, %{} = message} -> {:ok, message, tail}
            _ -> :bad
          end

        _ ->
          :more
      end
    else
      [_incomplete] -> :more
      :error -> :bad
    end
  end

  defp content_length(headers) do
    case Regex.run(~r/content-length:[ \t]*(\d{1,9})/i, headers) do
      [_, digits] -> {:ok, String.to_integer(digits)}
      nil -> :error
    end
  end
end
