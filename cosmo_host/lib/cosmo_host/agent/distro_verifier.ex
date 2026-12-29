defmodule CosmoHost.Agent.DistroVerifier do
  @moduledoc """
  Judges image manifests and deployment requests through the distro port
  (`cosmo_distro_port`), which keeps no state between requests: `CHUNK` and
  `SEAL` for the image judge, `GATE` for the rollout gate
  (`kernel/core/image`, `kernel/core/deploy`, `kernel/core/distro_port`).

  `config :cosmo_host, :agent_distro_verify` is `:enforce` (default),
  `:record` or `:off`. A request the verifier cannot answer is a failed
  verdict with reason `"distro_verifier_unavailable"`: in `:enforce` the
  judge call fails closed, never silently allows.
  """

  use GenServer

  require Logger

  @max_frame 4_194_304
  @timeout_ms 30_000
  # A caller waits past one exchange, so its own request can time out in the server first;
  # waiting longer than that means the queue is stuck, and the call fails closed.
  @call_timeout_ms @timeout_ms + 5_000
  @verdicts %{"verified" => :verified, "allowed" => :allowed, "failed" => :failed}

  @type verdict :: %{
          verdict: :verified | :allowed | :failed,
          reason: String.t(),
          sha256: String.t() | nil
        }

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @spec mode() :: :enforce | :record | :off
  def mode do
    case Application.get_env(:cosmo_host, :agent_distro_verify, :enforce) do
      mode when mode in [:record, :off] -> mode
      _ -> :enforce
    end
  end

  @doc "The distro verifier binary: `:agent_distro_binary`, else the one built into `priv/native`."
  @spec binary() :: String.t()
  def binary do
    Application.get_env(:cosmo_host, :agent_distro_binary) ||
      Application.app_dir(:cosmo_host, "priv/native/cosmo_distro_port")
  end

  @doc "Is the measured chunk the definition chunk, entry for entry? `Ok` carries the chunk digest."
  @spec image_chunk(map(), map()) :: verdict()
  def image_chunk(definition, measured) do
    request(%{machine: "image", event: "CHUNK", definition: definition, measured: measured})
  end

  @doc "Is the measured chunk-digest list the definition list? `Ok` carries the image digest."
  @spec image_seal([String.t()], [String.t()]) :: verdict()
  def image_seal(definition, measured) do
    request(%{machine: "image", event: "SEAL", definition: definition, measured: measured})
  end

  @doc """
  May this deployment proceed: the policy, the target, the image judge's
  verdict for the image (`"verified"` is the only one that can allow), the
  image digest and the principal, checked in that order.
  """
  @spec deploy_gate(map(), String.t(), String.t(), String.t(), String.t()) :: verdict()
  def deploy_gate(policy, target, image, verdict, principal) do
    request(%{
      machine: "deploy",
      event: "GATE",
      policy: policy,
      target: target,
      image: image,
      verdict: verdict,
      principal: principal
    })
  end

  @doc """
  The verdict as the journal keeps it. Total over verdict-shaped maps:
  a hand-built verdict missing its reason or its digest still records —
  the reason as `"unknown"`, the digest as nil — rather than raising,
  and a digest that is not a string is not a digest the journal keeps.
  """
  @spec record(map()) :: %{String.t() => String.t() | nil}
  def record(%{} = verdict) do
    %{
      "verdict" => record_word(Map.get(verdict, :verdict)),
      "reason" => record_reason(Map.get(verdict, :reason)),
      "sha256" => record_digest(Map.get(verdict, :sha256))
    }
  end

  defp record_word(verdict) when is_atom(verdict) and not is_nil(verdict),
    do: Atom.to_string(verdict)

  defp record_word(verdict) when is_binary(verdict), do: verdict
  defp record_word(_verdict), do: "unknown"

  defp record_reason(reason) when is_binary(reason), do: reason
  defp record_reason(_reason), do: "unknown"

  defp record_digest(sha256) when is_binary(sha256) or is_nil(sha256), do: sha256
  defp record_digest(_sha256), do: nil

  defp request(body) do
    case encode(body) do
      {:ok, payload} ->
        if IO.iodata_length(payload) > @max_frame do
          unavailable()
        else
          GenServer.call(__MODULE__, {:request, payload}, @call_timeout_ms)
        end

      :error ->
        unavailable()
    end
  catch
    :exit, _ -> unavailable()
  end

  # A term Jason cannot encode (a tuple in a manifest, an invalid-UTF-8
  # binary, ...) is a request the verifier cannot answer: it fails closed
  # like any other unavailability, never a raise in the caller.
  defp encode(body) do
    {:ok, Jason.encode_to_iodata!(body)}
  rescue
    _ -> :error
  end

  defp unavailable, do: %{verdict: :failed, reason: "distro_verifier_unavailable", sha256: nil}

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
        Logger.warning("agent distro verifier: no answer from #{state.path}")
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
    # The protocol is one reply per request and the port is reused
    # across calls: a frame still queued from an earlier exchange (a
    # second frame, a late reply) is stale by construction and must not
    # be read as this request's answer.
    flush(port)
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

  defp flush(port) do
    receive do
      {^port, {:data, _stale}} -> flush(port)
      {^port, {:exit_status, _status}} -> flush(port)
      {:EXIT, ^port, _reason} -> flush(port)
    after
      0 -> :ok
    end
  end

  defp verdict(reply) do
    case Jason.decode(reply) do
      {:ok, %{"verdict" => verdict, "reason" => reason} = answer}
      when is_map_key(@verdicts, verdict) and is_binary(reason) ->
        case digest(answer["sha256"]) do
          {:ok, sha256} -> {:ok, %{verdict: @verdicts[verdict], reason: reason, sha256: sha256}}
          :error -> :error
        end

      _ ->
        :error
    end
  end

  # A reply's digest is a digest the judge measured: 64 lowercase hex
  # characters, or nil when the reply carries none. Anything else — a
  # number, an object, a short or uppercase string — is not a digest
  # this host names, so the reply is malformed and fails closed.
  defp digest(nil), do: {:ok, nil}

  defp digest(sha256) when is_binary(sha256) do
    if Regex.match?(~r/\A[0-9a-f]{64}\z/, sha256), do: {:ok, sha256}, else: :error
  end

  defp digest(_other), do: :error
end
