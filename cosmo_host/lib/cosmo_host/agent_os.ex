defmodule CosmoHost.AgentOs do
  @moduledoc """
  Cosmo's agentOS side machine: one VM over a persistent shared folder,
  reached through the `cosmo_agentos_port` process (one JSON request and
  one reply per `packet: 4` frame).

  Off unless configured:

      config :cosmo_host, :agentos,
        shared: "/data/cosmo/agentos/shared",
        sidecar: "/path/to/agentos-sidecar",
        software: ["/path/to/coreutils.aospkg"]

  The port is opened on the first request and reused. A request it cannot
  answer is an error and closes the port, so the next one starts clean.
  """

  use GenServer

  alias CosmoHost.Continuum.Ledger
  alias CosmoHost.{SafeText, Telemetry}

  require Logger

  @max_frame 4_194_304
  # Longer than the port's own exec limit (120 s) plus a cold boot.
  @reply_timeout_ms 150_000
  @call_timeout_ms @reply_timeout_ms + 5_000

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Is a shared folder and a sidecar configured?"
  @spec configured?() :: boolean()
  def configured?, do: match?({:ok, _}, config())

  @doc "The port binary: `:binary` in the config, else the one built into `priv/native`."
  @spec binary() :: String.t()
  def binary do
    Application.get_env(:cosmo_host, :agentos, [])[:binary] ||
      Application.app_dir(:cosmo_host, "priv/native/cosmo_agentos_port")
  end

  @doc "Send one request and return its reply without the `\"ok\"` flag."
  @spec request(%{String.t() => term()}) :: {:ok, map()} | {:error, String.t()}
  def request(%{"op" => op} = body) when is_binary(op) do
    with {:ok, config} <- config(),
         {:ok, payload} <- encode(body) do
      GenServer.call(__MODULE__, {:request, config, payload}, @call_timeout_ms)
    end
  catch
    :exit, _ -> {:error, "agentos_unavailable: the side machine did not answer"}
  end

  @doc """
  File a receipt for a change or a command: what was done, to which path, and
  the digest of what was written. File contents and command text are never
  stored. Reads file none.
  """
  @spec receipt(map(), {:ok, map()} | {:error, String.t()}, String.t()) :: :ok
  def receipt(%{"op" => op} = request, result, correlation)
      when op in ["write", "move", "remove", "exec"] do
    if Ledger.enabled?() do
      outcome = if match?({:ok, _}, result), do: "ok", else: "error"

      with {:error, reason} <-
             Telemetry.record("agentos." <> op, outcome, detail(request, result), correlation) do
        Logger.warning("agentos: receipt not filed: #{SafeText.reason(reason)}")
      end
    end

    :ok
  end

  def receipt(_request, _result, _correlation), do: :ok

  @doc "The receipt text for one request and its result."
  @spec detail(map(), {:ok, map()} | {:error, String.t()}) :: String.t()
  def detail(%{"op" => "write"} = request, _result) do
    bytes = written(request)
    "path=#{field(request, "path")} sha256=#{digest(bytes)} bytes=#{byte_size(bytes)}"
  end

  def detail(%{"op" => "move"} = request, _result),
    do: "from=#{field(request, "from")} to=#{field(request, "to")}"

  def detail(%{"op" => "remove"} = request, _result),
    do: "path=#{field(request, "path")} recursive=#{request["recursive"] == true}"

  def detail(%{"op" => "exec"} = request, result) do
    exit_code =
      case result do
        {:ok, %{"exit_code" => code}} -> to_string(code)
        _ -> "none"
      end

    "command_sha256=#{digest(field(request, "command"))} exit=#{exit_code}"
  end

  # The bytes the port writes: the content, decoded when it came as base64.
  defp written(%{"encoding" => "base64", "content" => content}) when is_binary(content) do
    case Base.decode64(content) do
      {:ok, bytes} -> bytes
      :error -> content
    end
  end

  defp written(%{"content" => content}) when is_binary(content), do: content
  defp written(_request), do: ""

  defp field(request, name) do
    case request[name] do
      value when is_binary(value) -> SafeText.bounded_binary(value)
      _ -> ""
    end
  end

  defp digest(bytes), do: :sha256 |> :crypto.hash(bytes) |> Base.encode16(case: :lower)

  defp config do
    options = Application.get_env(:cosmo_host, :agentos, [])

    case {options[:shared], options[:sidecar]} do
      {shared, sidecar} when is_binary(shared) and is_binary(sidecar) ->
        software = Enum.flat_map(List.wrap(options[:software]), &["--software", &1])
        {:ok, %{binary: binary(), args: ["--shared", shared, "--sidecar", sidecar | software]}}

      _ ->
        {:error, "agentos_not_configured: no shared folder and sidecar are set on this host"}
    end
  end

  defp encode(body) do
    case Jason.encode(body) do
      {:ok, payload} when byte_size(payload) <= @max_frame -> {:ok, payload}
      {:ok, _payload} -> {:error, "request is larger than #{@max_frame} bytes"}
      {:error, _reason} -> {:error, "request is not valid JSON text"}
    end
  end

  @impl true
  def init(_opts) do
    # A write to a port that has just ended must not take this process with it.
    Process.flag(:trap_exit, true)
    {:ok, %{port: nil, config: nil}}
  end

  @impl true
  def handle_call({:request, config, payload}, _from, state) do
    state = open(state, config)

    with %{port: port} when port != nil <- state,
         {:ok, raw} <- exchange(port, payload),
         {:ok, reply} <- decode(raw) do
      {:reply, reply, state}
    else
      _ ->
        Logger.warning("agentos: no answer from #{config.binary}")
        {:reply, {:error, "agentos_unavailable: the side machine did not answer"}, close(state)}
    end
  end

  @impl true
  def handle_info({port, {:exit_status, _status}}, %{port: port} = state),
    do: {:noreply, close(state)}

  def handle_info({:EXIT, port, _reason}, %{port: port} = state), do: {:noreply, close(state)}
  # Left over from a port that was closed.
  def handle_info(_stale, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state), do: close(state)

  defp open(%{port: port, config: config} = state, config) when port != nil, do: state

  defp open(state, config) do
    state = close(state)

    unset =
      for {name, _value} <- System.get_env(),
          name != "HOME",
          do: {String.to_charlist(name), false}

    options = [:binary, :exit_status, :use_stdio, packet: 4, env: unset, args: config.args]
    %{state | port: Port.open({:spawn_executable, config.binary}, options), config: config}
  rescue
    # A missing or unrunnable binary raises ErlangError, an empty path ArgumentError.
    _ in [ErlangError, ArgumentError] -> %{state | port: nil, config: config}
  end

  defp close(%{port: nil} = state), do: state

  defp close(%{port: port} = state) do
    try do
      Port.close(port)
    rescue
      # It ended by itself.
      ArgumentError -> true
    end

    %{state | port: nil}
  end

  defp exchange(port, payload) do
    Port.command(port, payload)

    receive do
      {^port, {:data, reply}} -> {:ok, reply}
      {^port, {:exit_status, _status}} -> :error
      {:EXIT, ^port, _reason} -> :error
    after
      @reply_timeout_ms -> :error
    end
  rescue
    ArgumentError -> :error
  end

  defp decode(raw) do
    case Jason.decode(raw) do
      {:ok, %{"ok" => true} = reply} ->
        {:ok, {:ok, Map.delete(reply, "ok")}}

      {:ok, %{"ok" => false, "error" => reason}} when is_binary(reason) ->
        {:ok, {:error, reason}}

      _ ->
        :error
    end
  end
end
