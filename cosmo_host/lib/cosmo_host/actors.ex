defmodule CosmoHost.Actors do
  @moduledoc """
  Cosmo's Rivet Actors: durable shared state for bots, held by a rivet engine
  on this host and reached through the `cosmo_actors` port (one JSON request
  and one reply per `packet: 4` frame). The engine and the actor host are
  services of their own (`deploy/rivet.sh`).

  Off unless configured:

      config :cosmo_host, :actors,
        endpoint: "http://127.0.0.1:6520",
        token: "the engine's admin token"

  The port is opened on the first request and reused. A request it cannot
  answer is an error and closes the port, so the next one starts clean.
  """

  use GenServer

  alias CosmoHost.Continuum.Ledger
  alias CosmoHost.{FramedPort, SafeText, Telemetry}

  require Logger

  @max_frame 1_048_576
  # Longer than the port's own request limit (25 s).
  @reply_timeout_ms 30_000
  @call_timeout_ms @reply_timeout_ms + 5_000

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Are an engine endpoint and its token configured?"
  @spec configured?() :: boolean()
  def configured?, do: match?({:ok, _}, config())

  @doc "The port binary: `:binary` in the config, else the one built into `priv/native`."
  @spec binary() :: String.t()
  def binary do
    Application.get_env(:cosmo_host, :actors, [])[:binary] ||
      Application.app_dir(:cosmo_host, "priv/native/cosmo_actors")
  end

  @doc "Send one request and return its reply without the `\"ok\"` flag."
  @spec request(%{String.t() => term()}) :: {:ok, map()} | {:error, String.t()}
  def request(%{"op" => op} = body) when is_binary(op) do
    with {:ok, config} <- config(),
         {:ok, payload} <- encode(body) do
      GenServer.call(__MODULE__, {:request, config, payload}, @call_timeout_ms)
    end
  catch
    :exit, _ -> {:error, "actors_unavailable: the actor engine did not answer"}
  end

  @doc """
  File a receipt for a change: the scope, the key and the digest of what was
  written. Stored values are never recorded. Reads file none.
  """
  @spec receipt(map(), {:ok, map()} | {:error, String.t()}, String.t()) :: :ok
  def receipt(%{"op" => op} = request, result, correlation) when op in ["put", "delete"] do
    if Ledger.enabled?() do
      outcome = if match?({:ok, _}, result), do: "ok", else: "error"

      with {:error, reason} <-
             Telemetry.record("actors." <> op, outcome, detail(request), correlation) do
        Logger.warning("actors: receipt not filed: #{SafeText.reason(reason)}")
      end
    end

    :ok
  end

  def receipt(_request, _result, _correlation), do: :ok

  @doc "The receipt text for one change."
  @spec detail(map()) :: String.t()
  def detail(%{"op" => "put"} = request) do
    value = text(request, "value")
    digest = :sha256 |> :crypto.hash(value) |> Base.encode16(case: :lower)
    "#{detail(Map.put(request, "op", "delete"))} sha256=#{digest} bytes=#{byte_size(value)}"
  end

  def detail(request),
    do:
      "scope=#{SafeText.bounded_binary(text(request, "scope"))} " <>
        "key=#{SafeText.bounded_binary(text(request, "key"))}"

  defp text(request, name) do
    case request[name] do
      value when is_binary(value) -> value
      _ -> ""
    end
  end

  defp config do
    options = Application.get_env(:cosmo_host, :actors, [])

    case {options[:endpoint], options[:token]} do
      {endpoint, token}
      when is_binary(endpoint) and endpoint != "" and is_binary(token) and token != "" ->
        {:ok,
         %{
           binary: binary(),
           args: ["port", "--endpoint", endpoint],
           env: [{"RIVET_TOKEN", token}]
         }}

      _ ->
        {:error, "actors_not_configured: this host names no actor engine (deploy/rivet.sh)"}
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
         {:ok, raw} <- FramedPort.exchange(port, payload, @reply_timeout_ms),
         {:ok, reply} <- FramedPort.decode(raw) do
      {:reply, reply, state}
    else
      _ ->
        Logger.warning("actors: no answer from #{config.binary}")
        {:reply, {:error, "actors_unavailable: the actor engine did not answer"}, close(state)}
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
    %{state | port: FramedPort.open(config.binary, config.args, config.env), config: config}
  end

  defp close(state) do
    FramedPort.close(state.port)
    %{state | port: nil}
  end
end
