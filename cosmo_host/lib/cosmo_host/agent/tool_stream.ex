defmodule CosmoHost.Agent.ToolStream do
  @moduledoc """
  Live output streams for the `shell` and `job_*` tools.

  `begin/3` opens one stream (`:stdout` or `:stderr`) of a tool call and returns
  a ref. `chunk/2` masks the bytes with `CosmoHost.Agent.Redact`, splits them at
  the configured chunk size, assigns a monotonic sequence number per call, and
  broadcasts `{:tool_chunk, chunk}` on `"tool_stream:<session>:<call>"` and on
  `"tool_stream:<session>"`. A call stops at the configured total byte limit
  after one `"... truncated ..."` chunk.

  Secrets split across reads are not leaked: an incomplete trailing line is
  held until it ends (or the stream finishes), and the redactor sees the tail
  of what was already emitted as context. Registered secrets
  (`:agent_secret_values`) are also held at a chunk boundary and emitted as
  their stable `SecretVault` placeholder, never as a raw prefix. The last
  `buffer_chunks` chunks of each call are kept for `chunks/3` so a subscriber
  can replay after a reconnect, even after the command ends. Nothing is
  written to the session journal; `finish/2` and `drop/2` only close or
  discard the in-memory state.

  Settings come from `Application.get_env(:cosmo_host, :tool_stream)`:
  `enabled`, `chunk_bytes`, `max_call_bytes`, and `buffer_chunks`.
  """

  use GenServer

  alias CosmoHost.Agent.{Redact, SecretVault}

  @defaults %{
    enabled: false,
    chunk_bytes: 16_384,
    max_call_bytes: 4_194_304,
    buffer_chunks: 256
  }

  # Retained context for the redactor and raw bytes of an unfinished line.
  @carry_bytes 4_096
  @max_hold 4_096
  # Bounds ended calls kept for replay; old ones are forgotten first.
  @max_calls 512
  @truncated "... truncated ..."

  @type stream :: :stdout | :stderr
  @type chunk :: %{
          session_id: String.t(),
          call_id: String.t(),
          stream: stream(),
          seq: pos_integer(),
          text: binary()
        }

  @doc "Start the named registry under a supervisor."
  @spec start_link(term()) :: GenServer.on_start()
  def start_link(_arg \\ []), do: GenServer.start_link(__MODULE__, :ok, name: __MODULE__)

  @doc "The configured tool stream settings with defaults applied."
  @spec config() :: map()
  def config do
    case Application.get_env(:cosmo_host, :tool_stream, %{}) do
      list when is_list(list) -> Map.merge(@defaults, Map.new(list))
      map when is_map(map) -> Map.merge(@defaults, map)
      _ -> @defaults
    end
  end

  @doc "Whether the shell and job tools stream their output."
  @spec enabled?() :: boolean()
  def enabled?, do: config().enabled == true

  @doc "Register the secret vault of a session, merged with the configured one."
  @spec register_vault(String.t(), SecretVault.t()) :: :ok
  def register_vault(session_id, %SecretVault{} = vault) when is_binary(session_id) do
    ensure_started()
    GenServer.call(__MODULE__, {:register_vault, session_id, vault})
  end

  @doc """
  Begin streaming one stream of a tool call. `call_id` may be nil, which falls
  back to `"anonymous"`. Returns a ref for `chunk/2` and `finish/2`.
  """
  @spec begin(String.t(), String.t() | nil, stream()) :: reference()
  def begin(session_id, call_id, stream) when stream in [:stdout, :stderr] do
    ensure_started()
    GenServer.call(__MODULE__, {:begin, session_id, call_id, stream})
  end

  @doc "Emit output for the stream of `ref`."
  @spec chunk(reference(), binary()) :: :ok
  def chunk(ref, binary) when is_reference(ref) and is_binary(binary) do
    ensure_started()
    GenServer.call(__MODULE__, {:chunk, ref, binary})
  end

  @doc "Close the stream of `ref` with how it ended; its buffer stays for replay."
  @spec finish(reference(), term()) :: :ok
  def finish(ref, status) when is_reference(ref) do
    ensure_started()
    GenServer.call(__MODULE__, {:finish, ref, status})
  end

  @doc "Forget a call's streams and replay buffer."
  @spec drop(String.t(), String.t() | nil) :: :ok
  def drop(session_id, call_id) do
    ensure_started()
    GenServer.call(__MODULE__, {:drop, session_id, call_id})
  end

  @doc """
  The buffered chunks of a call with `seq > after_seq`, in ascending sequence
  order. Empty when the call is unknown.
  """
  @spec chunks(String.t(), String.t() | nil, non_neg_integer()) :: [chunk()]
  def chunks(session_id, call_id, after_seq \\ 0) do
    ensure_started()
    GenServer.call(__MODULE__, {:chunks, session_id, call_id, after_seq})
  end

  defp ensure_started do
    if Process.whereis(__MODULE__) == nil do
      case GenServer.start(__MODULE__, :ok, name: __MODULE__) do
        {:ok, _pid} -> :ok
        {:error, {:already_started, _pid}} -> :ok
      end
    else
      :ok
    end
  end

  # ------------------------------------------------------------------
  # Callbacks

  @impl true
  def init(:ok), do: {:ok, %{calls: %{}, refs: %{}, vaults: %{}, order: 0}}

  @impl true
  def handle_call({:register_vault, session_id, vault}, _from, state) do
    vaults =
      if match?(%SecretVault{pairs: []}, vault),
        do: Map.delete(state.vaults, session_id),
        else: Map.put(state.vaults, session_id, vault)

    {:reply, :ok, %{state | vaults: vaults}}
  end

  def handle_call({:begin, session_id, call_id, stream}, _from, state) do
    call_id = normalize_call_id(call_id)
    key = {session_id, call_id}
    ref = make_ref()
    vault = vault_for(state, session_id)

    {call, state} =
      case state.calls do
        %{^key => call} ->
          {%{call | vault: vault}, state}

        _ ->
          state = prune(%{state | order: state.order + 1})
          call = new_call(session_id, call_id, state.order, vault)
          {%{call | streams: %{}}, state}
      end

    call = %{call | streams: Map.put(call.streams, stream, stream_state()), finished: false}

    state = %{
      state
      | calls: Map.put(state.calls, key, call),
        refs: Map.put(state.refs, ref, {key, stream})
    }

    {:reply, ref, state}
  end

  def handle_call({:chunk, ref, binary}, _from, state) do
    state =
      case Map.get(state.refs, ref) do
        nil ->
          state

        {key, stream} ->
          case state.calls do
            %{^key => call} ->
              call = process_chunk(call, stream, binary)
              %{state | calls: Map.put(state.calls, key, call)}

            _ ->
              state
          end
      end

    {:reply, :ok, state}
  end

  def handle_call({:finish, ref, status}, _from, state) do
    state =
      case Map.get(state.refs, ref) do
        nil ->
          state

        {key, stream} ->
          case state.calls do
            %{^key => call} ->
              call = finish_stream(call, stream, status)
              %{state | calls: Map.put(state.calls, key, call)}

            _ ->
              state
          end
      end

    {:reply, :ok, state}
  end

  def handle_call({:drop, session_id, call_id}, _from, state) do
    key = {session_id, normalize_call_id(call_id)}

    refs =
      for {ref, {k, stream}} <- state.refs, k != key, into: %{}, do: {ref, {k, stream}}

    {:reply, :ok, %{state | calls: Map.delete(state.calls, key), refs: refs}}
  end

  def handle_call({:chunks, session_id, call_id, after_seq}, _from, state) do
    key = {session_id, normalize_call_id(call_id)}

    chunks =
      case state.calls do
        %{^key => call} ->
          call.chunks
          |> Enum.reverse()
          |> Enum.filter(&(&1.seq > after_seq))

        _ ->
          []
      end

    {:reply, chunks, state}
  end

  # ------------------------------------------------------------------
  # Chunks

  defp vault_for(state, session_id) do
    session = Map.get(state.vaults, session_id, SecretVault.new([]))
    SecretVault.merge(SecretVault.configured(), session)
  end

  defp new_call(session_id, call_id, order, vault) do
    %{
      session_id: session_id,
      call_id: call_id,
      vault: vault,
      streams: %{},
      next_seq: 1,
      total: 0,
      stopped: false,
      truncated: false,
      finished: false,
      chunks: [],
      order: order
    }
  end

  defp stream_state, do: %{carry: "", pending: "", finished: false, status: nil}

  defp process_chunk(%{stopped: true} = call, _stream, _binary), do: call

  defp process_chunk(call, stream, binary) do
    case call.streams[stream] do
      %{finished: false} = stream_state ->
        {out, carry, pending} =
          scrub_segment(call.vault, stream_state.carry, stream_state.pending, binary)

        call = push_text(call, stream, out)
        pending = if call.stopped, do: "", else: pending
        stream_state = %{stream_state | carry: carry, pending: pending}
        %{call | streams: Map.put(call.streams, stream, stream_state)}

      _ ->
        call
    end
  end

  defp finish_stream(call, stream, status) do
    case call.streams[stream] do
      %{finished: false} = stream_state ->
        call =
          if call.stopped or stream_state.pending == "" do
            call
          else
            {protected, _incomplete} =
              SecretVault.stream_protect(call.vault, stream_state.pending, "")

            input = stream_state.carry <> protected
            scrubbed = Redact.scrub(input)

            out =
              binary_part(
                scrubbed,
                byte_size(stream_state.carry),
                byte_size(protected)
              )

            push_text(call, stream, out)
          end

        stream_state = %{stream_state | pending: "", finished: true, status: status}
        call = %{call | streams: Map.put(call.streams, stream, stream_state)}
        %{call | finished: Enum.all?(Map.values(call.streams), & &1.finished)}

      _ ->
        call
    end
  end

  # Emit completed lines whole; hold the unfinished tail so a secret split
  # across reads is masked in one pass. A trailing prefix of a registered
  # secret is held for the next chunk so the secret is replaced atomically by
  # its placeholder. Past the hold limit, emit the excess.
  defp scrub_segment(vault, carry, pending, binary) do
    combined = pending <> binary
    {raw, rest} = cut(combined, SecretVault.hold_suffix(vault, combined))

    if raw == "" do
      {"", carry, rest}
    else
      protected = SecretVault.protect(vault, raw)
      input = carry <> protected
      scrubbed = Redact.scrub(input)
      out = binary_part(scrubbed, byte_size(carry), byte_size(protected))
      {out, carry_tail(scrubbed), rest}
    end
  end

  defp cut(combined, secret_hold) do
    size = byte_size(combined)

    cut =
      case :binary.matches(combined, "\n") do
        [] -> max(size - @max_hold, 0)
        matches -> size - (size - elem(List.last(matches), 0) - 1)
      end

    cut = if size - cut > @max_hold, do: size - @max_hold, else: cut
    cut = min(cut, max(size - secret_hold, 0))
    cut = cut |> max(0) |> min(size)
    {binary_part(combined, 0, cut), binary_part(combined, cut, size - cut)}
  end

  defp carry_tail(binary) when byte_size(binary) <= @carry_bytes, do: binary

  defp carry_tail(binary),
    do: binary_part(binary, byte_size(binary) - @carry_bytes, @carry_bytes)

  # ------------------------------------------------------------------
  # Limits, sequence and broadcast

  defp push_text(call, _stream, ""), do: call

  defp push_text(call, stream, text) do
    %{chunk_bytes: chunk_bytes, max_call_bytes: max_bytes} = config()
    chunk_bytes = max(chunk_bytes, 1)
    remaining = max(max_bytes - call.total, 0)

    cond do
      byte_size(text) <= remaining ->
        call
        |> emit_split(stream, text, chunk_bytes)
        |> Map.update!(:total, &(&1 + byte_size(text)))

      remaining == 0 ->
        truncate(call, stream)

      true ->
        allowed = binary_part(text, 0, remaining)

        call
        |> emit_split(stream, allowed, chunk_bytes)
        |> Map.update!(:total, &(&1 + byte_size(allowed)))
        |> truncate(stream)
    end
  end

  defp emit_split(call, _stream, "", _chunk_bytes), do: call

  defp emit_split(call, stream, text, chunk_bytes) do
    size = byte_size(text)
    take = min(size, chunk_bytes)
    piece = binary_part(text, 0, take)
    rest = binary_part(text, take, size - take)
    call |> emit_chunk(stream, piece) |> emit_split(stream, rest, chunk_bytes)
  end

  defp emit_chunk(call, stream, text) do
    chunk = %{
      session_id: call.session_id,
      call_id: call.call_id,
      stream: stream,
      seq: call.next_seq,
      text: text
    }

    Phoenix.PubSub.broadcast(
      CosmoHost.PubSub,
      "tool_stream:" <> call.session_id <> ":" <> call.call_id,
      {:tool_chunk, chunk}
    )

    Phoenix.PubSub.broadcast(
      CosmoHost.PubSub,
      "tool_stream:" <> call.session_id,
      {:tool_chunk, chunk}
    )

    keep = max(config().buffer_chunks, 1)
    chunks = [chunk | call.chunks] |> Enum.take(keep)
    %{call | next_seq: call.next_seq + 1, chunks: chunks}
  end

  defp truncate(%{truncated: true} = call, _stream), do: call

  defp truncate(call, stream) do
    %{emit_chunk(call, stream, @truncated) | truncated: true, stopped: true}
  end

  defp normalize_call_id(nil), do: "anonymous"
  defp normalize_call_id(id) when is_binary(id), do: id
  defp normalize_call_id(id), do: inspect(id, limit: 20)

  # Keep the replay buffer bounded: forget the oldest finished calls first.
  defp prune(state) do
    if map_size(state.calls) < @max_calls do
      state
    else
      excess = map_size(state.calls) - @max_calls + 1

      ended =
        state.calls
        |> Enum.filter(fn {_key, call} -> call.finished end)
        |> Enum.sort_by(fn {_key, call} -> call.order end)
        |> Enum.take(excess)
        |> Enum.map(fn {key, _call} -> key end)

      Enum.reduce(ended, state, fn key, acc ->
        %{acc | calls: Map.delete(acc.calls, key)}
      end)
    end
  end
end
