defmodule CosmoHost.McpCall do
  @moduledoc """
  `mcp_call` and `mcp_tools`: one tool call, or one tool listing, on an MCP
  server over stdio. The server is started for the request, given the
  initialize handshake and one request, and its whole process group is killed
  afterwards.

  Only servers the operator names can be started, so a caller chooses a name and
  never a command:

      config :cosmo_host, :mcp_servers, %{"files" => ["/usr/local/bin/mcp-files", "/data/shared"]}

  A server sees `HOME` and `PATH` from the host's environment and nothing else.
  """

  alias CosmoHost.Agent.McpRegistry
  alias CosmoHost.StdioProcess

  @protocol "2025-06-18"
  @default_ms 30_000
  @max_ms 120_000
  @max_line 1_048_576
  @max_bytes 4_194_304

  @doc "Call `tool` with `arguments` on the configured server `server`."
  @spec call(map()) :: {:ok, map()} | {:error, String.t()}
  def call(%{"server" => server, "tool" => tool} = args)
      when is_binary(server) and is_binary(tool) and tool != "" do
    arguments = Map.get(args, "arguments", %{})
    timeout = args |> Map.get("timeout_ms", @default_ms) |> clamp()

    with true <- is_map(arguments) || {:error, "arguments must be a map"},
         {:ok, result} <-
           run(server, tool, "tools/call", %{"name" => tool, "arguments" => arguments}, timeout) do
      {:ok,
       %{
         "content" => result["content"] || [],
         "structured" => result["structuredContent"],
         "is_error" => result["isError"] == true
       }}
    end
  end

  def call(_args), do: {:error, "server and tool must be strings"}

  @doc "The tools the configured server `server` offers (the first page)."
  @spec list(map()) :: {:ok, map()} | {:error, String.t()}
  def list(%{"server" => server} = args) when is_binary(server) do
    timeout = args |> Map.get("timeout_ms", @default_ms) |> clamp()

    with {:ok, result} <- run(server, nil, "tools/list", %{}, timeout),
         {:ok, allowed} <- McpRegistry.tools(server) do
      tools =
        for %{"name" => name} = tool when is_binary(name) <- List.wrap(result["tools"]),
            allowed == nil or name in allowed do
          Map.take(tool, ["name", "description", "inputSchema"])
        end

      {:ok, %{"server" => server, "tools" => tools, "more" => result["nextCursor"] != nil}}
    end
  end

  def list(_args), do: {:error, "server must be a string"}

  defp run(server, tool, method, params, timeout) do
    with {:ok, spec} <- McpRegistry.resolve(server),
         :ok <- allowed(spec, tool),
         {:ok, argv} <- argv(spec),
         {:ok, request} <- request(2, method, params) do
      # Its own process: the port and any late output die with it.
      task = Task.async(fn -> session(argv, request, timeout) end)

      case Task.yield(task, timeout + 5_000) || Task.shutdown(task, :brutal_kill) do
        {:ok, result} -> result
        _ -> {:error, "the server did not answer in time"}
      end
    end
  end

  defp allowed(_spec, nil), do: :ok

  defp allowed(%{"name" => _server, "tools" => nil}, _tool), do: :ok

  defp allowed(%{"name" => server, "tools" => tools}, tool) do
    if tool in tools,
      do: :ok,
      else: {:error, "tool #{tool} is not allowed on server #{server}"}
  end

  defp clamp(value) when is_integer(value), do: value |> max(1) |> min(@max_ms)
  defp clamp(_value), do: @default_ms

  defp argv(spec) do
    case System.find_executable(spec["command"]) do
      nil -> {:error, "the server's command was not found"}
      path -> {:ok, [path | spec["args"]]}
    end
  end

  defp request(id, method, params) do
    case Jason.encode(%{"jsonrpc" => "2.0", "id" => id, "method" => method, "params" => params}) do
      {:ok, line} when byte_size(line) < @max_line -> {:ok, line <> "\n"}
      {:ok, _} -> {:error, "the request is too large"}
      {:error, _} -> {:error, "arguments are not valid JSON"}
    end
  end

  defp session(argv, call, timeout) do
    options = [{:line, @max_line}, cd: System.tmp_dir!()]

    StdioProcess.with_port(argv, options, fn port ->
      exchange(port, call, System.monotonic_time(:millisecond) + timeout)
    end)
  rescue
    ErlangError -> {:error, "the server could not be started"}
    ArgumentError -> {:error, "the server ended before it answered"}
  end

  defp exchange(port, call, deadline) do
    {:ok, hello} =
      request(1, "initialize", %{
        "protocolVersion" => @protocol,
        "capabilities" => %{},
        "clientInfo" => %{"name" => "cosmo-host", "version" => "1"}
      })

    Port.command(port, hello)

    with {:ok, _init, seen} <- await(port, 1, deadline, 0) do
      Port.command(port, ~s({"jsonrpc":"2.0","method":"notifications/initialized"}\n))
      Port.command(port, call)

      with {:ok, result, _seen} <- await(port, 2, deadline, seen) do
        {:ok, result}
      end
    end
  end

  # Read lines until the reply with `id`; notifications and logging pass by.
  defp await(port, id, deadline, seen) do
    receive do
      {^port, {:data, {:noeol, _part}}} ->
        {:error, "the server sent a line over #{@max_line} bytes"}

      {^port, {:data, {:eol, line}}} ->
        seen = seen + byte_size(line)

        case Jason.decode(line) do
          _ when seen > @max_bytes ->
            {:error, "the server sent more than #{@max_bytes} bytes"}

          {:ok, %{"id" => ^id, "result" => %{} = result}} ->
            {:ok, result, seen}

          {:ok, %{"id" => ^id, "error" => %{} = error}} ->
            message = String.slice(to_string(error["message"]), 0, 500)
            {:error, "the server refused: #{message}"}

          _ ->
            await(port, id, deadline, seen)
        end

      {^port, {:exit_status, status}} ->
        {:error, "the server ended before it answered (exit #{status})"}
    after
      max(deadline - System.monotonic_time(:millisecond), 0) ->
        {:error, "the server did not answer in time"}
    end
  end
end
