defmodule CosmoHost.StdioPort do
  @moduledoc """
  The shared framed-JSON stdio machinery for spawned third-party
  processes (the PORT vessel's session core, Wave 5 of the tool
  re-port).

  One spawn discipline for every tool that rides it:

  * the child is spawned by executable path (`:spawn_executable`),
    never through a shell, from an argv list;
  * its environment is scrubbed to `HOME` and `PATH` only, and its
    working directory is the system temp dir;
  * messages are JSON carried in `Content-Length` frames (the
    LSP/DAP framing; MCP's newline framing is a different wire and
    `CosmoHost.McpCall` keeps its own landed reader);
  * every exchange runs against one deadline, inbound bytes are
    capped, and the child's whole process group is killed when the
    session ends — a hung adapter is reaped, never leaked.

  The LSP broker (`CosmoHost.Lsp.Session`) is a sibling
  implementation of the same framing for long-lived sessions; this
  module is the one-shot session shape `dap_stop` rides. The turn
  kernel's port (`CosmoHost.Agent.Core.Port`) frames with
  `packet: 4` for a different wire again and is untouched.
  """

  @max_frame 1_048_576
  @max_bytes 4_194_304

  @doc "The largest single framed message, either way."
  def max_frame, do: @max_frame

  @doc """
  Spawn `argv` (executable first) as a framed stdio session.

  Returns `{:ok, port, os_pid}` or `{:error, reason}`.
  """
  @spec spawn([String.t()]) :: {:ok, port(), non_neg_integer() | nil} | {:error, String.t()}
  def spawn([command | rest]) when is_binary(command) do
    case System.find_executable(command) do
      nil ->
        {:error, "the command was not found: #{command}"}

      path ->
        keep = ["HOME", "PATH"]

        unset =
          for {name, _value} <- System.get_env(), name not in keep, do: {to_charlist(name), false}

        try do
          port =
            Port.open({:spawn_executable, path}, [
              :binary,
              :exit_status,
              :use_stdio,
              env: unset,
              args: rest,
              cd: System.tmp_dir!()
            ])

          {:os_pid, os_pid} = Port.info(port, :os_pid)
          {:ok, port, os_pid}
        rescue
          ErlangError -> {:error, "the process could not be started"}
        end
    end
  end

  def spawn(_argv), do: {:error, "command must be a non-empty argv list of strings"}

  @doc "Send one JSON message as a Content-Length frame."
  @spec send_msg(port(), map()) :: :ok | {:error, String.t()}
  def send_msg(port, message) do
    case Jason.encode(message) do
      {:ok, body} when byte_size(body) <= @max_frame ->
        Port.command(port, "Content-Length: #{byte_size(body)}\r\n\r\n" <> body)
        :ok

      {:ok, _} ->
        {:error, "the message is too large"}

      {:error, _} ->
        {:error, "the message is not valid JSON"}
    end
  rescue
    ArgumentError -> {:error, "the process ended before the message could be sent"}
  end

  @doc """
  Read framed messages until `fun.(message)` returns
  `{:done, value}`; `{:cont, state}` keeps reading. Server
  notifications and requests pass through the same fun — the
  caller decides what answers the session.

  `state` is `%{buffer: binary, seen: non_neg_integer}` threaded
  by this module; start with `new_state/0`. Returns
  `{:ok, value, state}`, `{:error, reason, state}` on a dead or
  silent peer, an oversized frame, or the byte cap.
  """
  @spec await(
          port(),
          integer(),
          map(),
          (map(), term() -> {:done, term()} | {:cont, term()}),
          term()
        ) ::
          {:ok, term(), map()} | {:error, String.t(), map()}
  def await(port, deadline, state, fun, acc) do
    case next_message(port, deadline, state) do
      {:ok, message, state} ->
        case fun.(message, acc) do
          {:done, value} -> {:ok, value, state}
          {:cont, acc} -> await(port, deadline, state, fun, acc)
        end

      {:error, reason, state} ->
        {:error, reason, state}
    end
  end

  @doc "Fresh receive state for `await/5`."
  def new_state, do: %{buffer: "", seen: 0}

  @doc "Kill the child's whole process group (it leads its own group)."
  @spec kill_group(non_neg_integer() | nil) :: :ok
  def kill_group(pid) when is_integer(pid) do
    _ = System.cmd("kill", ["-KILL", "--", "-#{pid}"], stderr_to_stdout: true)
    :ok
  end

  def kill_group(_pid), do: :ok

  # ---------------------------------------------------------------

  defp next_message(port, deadline, %{buffer: buffer} = state) do
    case take_frame(buffer) do
      {:ok, body, rest} ->
        state = %{state | buffer: rest, seen: state.seen + byte_size(body)}

        cond do
          state.seen > @max_bytes ->
            {:error, "the process sent more than #{@max_bytes} bytes", state}

          true ->
            case Jason.decode(body) do
              {:ok, message} when is_map(message) -> {:ok, message, state}
              _ -> next_message(port, deadline, state)
            end
        end

      :incomplete ->
        receive do
          {^port, {:data, chunk}} ->
            next_message(port, deadline, %{state | buffer: buffer <> chunk})

          {^port, {:exit_status, status}} ->
            {:error, "the process ended before it answered (exit #{status})", state}
        after
          max(deadline - System.monotonic_time(:millisecond), 0) ->
            {:error, "the process did not answer in time", state}
        end
    end
  end

  # One complete frame out of the buffer, if it is all here yet.
  defp take_frame(buffer) do
    case :binary.split(buffer, "\r\n\r\n") do
      [headers, rest] ->
        case content_length(headers) do
          {:ok, length} when length <= @max_frame and byte_size(rest) >= length ->
            <<body::binary-size(length), tail::binary>> = rest
            {:ok, body, tail}

          {:ok, _length} ->
            :incomplete

          :error ->
            :incomplete
        end

      _ ->
        :incomplete
    end
  end

  defp content_length(headers) do
    headers
    |> :binary.split("\r\n", [:global])
    |> Enum.find_value(:error, fn line ->
      case :binary.split(line, ":") do
        [name, value] ->
          if String.downcase(String.trim(name)) == "content-length" do
            case Integer.parse(String.trim(value)) do
              {length, ""} when length >= 0 -> {:ok, length}
              _ -> nil
            end
          end

        _ ->
          nil
      end
    end)
  end
end
