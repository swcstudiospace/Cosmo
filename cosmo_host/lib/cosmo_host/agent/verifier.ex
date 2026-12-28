defmodule CosmoHost.Agent.Verifier do
  @moduledoc """
  Checks tool calls and skill loads byte for byte (`docs/verification.md`)
  through the verify port (`cosmo_verify_port`), which keeps no state between
  requests. Each check carries its descriptor, taken from the running tool map
  or the skill manifest entry.

  `config :cosmo_host, :agent_verify_calls` is `:enforce` (default), `:record`
  or `:off`. A request the verifier cannot answer is a failed verdict with
  reason `"verifier_unavailable"`.
  """

  use GenServer

  alias CosmoHost.Agent.Frame

  require Logger

  @max_frame 4_194_304
  @timeout_ms 30_000
  # A caller waits past one exchange, so its own request can time out in the server first;
  # waiting longer than that means the queue is stuck, and the call fails closed.
  @call_timeout_ms @timeout_ms + 5_000
  @types ["string", "integer", "number", "boolean", "object", "array", "null", "any"]
  @verdicts %{"verified" => :verified, "truncated" => :truncated, "failed" => :failed}

  @type verdict :: %{
          verdict: :verified | :truncated | :failed,
          reason: String.t(),
          sha256: String.t() | nil
        }

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @spec mode() :: :enforce | :record | :off
  def mode do
    case Application.get_env(:cosmo_host, :agent_verify_calls, :enforce) do
      mode when mode in [:record, :off] -> mode
      _ -> :enforce
    end
  end

  @doc "The verifier binary: `:agent_verify_binary`, else the one built into `priv/native`."
  @spec binary() :: String.t()
  def binary do
    Application.get_env(:cosmo_host, :agent_verify_binary) ||
      Application.app_dir(:cosmo_host, "priv/native/cosmo_verify_port")
  end

  @doc "Is the tool's descriptor valid?"
  @spec tool_load(map()) :: verdict()
  def tool_load(tool), do: request(%{machine: "tool", event: "LOAD", tool: descriptor(tool)})

  @doc "Before a call runs: may it, on these argument bytes?"
  @spec tool_gate(map(), %{name: String.t(), approved: boolean()}, map(), map()) :: verdict()
  def tool_gate(tool, call, decided, executed) do
    request(%{
      machine: "tool",
      event: "GATE",
      tool: descriptor(tool),
      call: call,
      decided: hex(Jason.encode!(decided)),
      executed: hex(Jason.encode!(executed))
    })
  end

  @doc "After a call ran: the gate checks, its arguments and what is kept of its output."
  @spec tool_call(
          map(),
          %{name: String.t(), approved: boolean(), ok: boolean()},
          map(),
          map(),
          binary(),
          binary()
        ) :: verdict()
  def tool_call(tool, call, decided, executed, output, delivered) do
    # The verifier asks for no more of a cut output than the cap.
    head = binary_part(output, 0, min(byte_size(output), Frame.result_cap()))

    request(
      Map.merge(delivery(byte_size(output), head, delivered), %{
        machine: "tool",
        event: "CALL",
        tool: descriptor(tool),
        call: call,
        decided: hex(Jason.encode!(decided)),
        executed: hex(Jason.encode!(executed))
      })
    )
  end

  @doc "Is what was read back what was meant to be written?"
  @spec effect(binary(), binary()) :: verdict()
  def effect(expected, observed) do
    request(%{machine: "tool", event: "EFFECT", expected: hex(expected), observed: hex(observed)})
  end

  @doc "Is this carried file the one the manifest entry names?"
  @spec skill_load(map(), binary()) :: verdict()
  def skill_load(entry, file),
    do: request(%{machine: "skill", event: "LOAD", skill: entry, file: hex(file)})

  @doc "After `skill_read` ran: the whole result holds that file, and what is kept of it."
  @spec skill_call(map(), binary(), binary(), binary()) :: verdict()
  def skill_call(entry, file, output, delivered) do
    request(
      Map.merge(delivery(byte_size(output), output, delivered), %{
        machine: "skill",
        event: "CALL",
        skill: entry,
        file: hex(file)
      })
    )
  end

  @doc "The verdict as the journal keeps it."
  @spec record(verdict()) :: %{String.t() => String.t() | nil}
  def record(%{verdict: verdict, reason: reason, sha256: sha256}),
    do: %{"verdict" => Atom.to_string(verdict), "reason" => reason, "sha256" => sha256}

  defp delivery(output_len, output, delivered) do
    %{
      cap: Frame.result_cap(),
      marker: hex(Frame.result_marker()),
      output_len: output_len,
      output: hex(output),
      delivered: hex(delivered)
    }
  end

  # No such tool: an empty descriptor, which fails as `descriptor`.
  defp descriptor(nil), do: %{}

  defp descriptor(tool) do
    types =
      Map.new(tool.schema["properties"] || %{}, fn
        {name, %{"type" => type}} when type in @types -> {name, type}
        {name, _property} -> {name, "any"}
      end)

    tool |> Map.take([:name, :class, :decision, :required]) |> Map.put(:types, types)
  end

  defp hex(bytes), do: Base.encode16(bytes, case: :lower)

  defp request(body) do
    payload = Jason.encode_to_iodata!(body)

    if IO.iodata_length(payload) > @max_frame do
      unavailable()
    else
      GenServer.call(__MODULE__, {:request, payload}, @call_timeout_ms)
    end
  catch
    :exit, _ -> unavailable()
  end

  defp unavailable, do: %{verdict: :failed, reason: "verifier_unavailable", sha256: nil}

  @impl true
  def init(_opts) do
    # A write to a port that has just ended must not take this process with it.
    Process.flag(:trap_exit, true)
    {:ok, %{port: nil, path: nil}}
  end

  @impl true
  def handle_call({:request, payload}, _from, state) do
    state = open(state, binary())

    with %{port: port} when port != nil <- state,
         {:ok, reply} <- exchange(port, payload),
         {:ok, verdict} <- verdict(reply) do
      {:reply, verdict, state}
    else
      _ ->
        Logger.warning("agent verifier: no answer from #{state.path}")
        {:reply, unavailable(), close(state)}
    end
  end

  @impl true
  def handle_info({port, {:exit_status, _status}}, %{port: port} = state),
    do: {:noreply, close(state)}

  def handle_info({:EXIT, port, _reason}, %{port: port} = state), do: {:noreply, close(state)}
  # Left over from a port that was closed.
  def handle_info(_stale, state), do: {:noreply, state}

  defp open(%{port: port, path: path} = state, path) when port != nil, do: state

  defp open(state, path) do
    state = close(state)
    unset = for {name, _value} <- System.get_env(), do: {String.to_charlist(name), false}
    options = [:binary, :exit_status, :use_stdio, packet: 4, env: unset]
    %{state | port: Port.open({:spawn_executable, path}, options), path: path}
  rescue
    # A missing or unrunnable binary raises ErlangError, an empty path ArgumentError.
    _ in [ErlangError, ArgumentError] -> %{state | port: nil, path: path}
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
      @timeout_ms -> :error
    end
  rescue
    ArgumentError -> :error
  end

  # `LOAD` of a tool answers without a digest.
  defp verdict(reply) do
    case Jason.decode(reply) do
      {:ok, %{"verdict" => verdict, "reason" => reason} = answer}
      when is_map_key(@verdicts, verdict) and is_binary(reason) ->
        {:ok, %{verdict: @verdicts[verdict], reason: reason, sha256: answer["sha256"]}}

      _ ->
        :error
    end
  end
end
