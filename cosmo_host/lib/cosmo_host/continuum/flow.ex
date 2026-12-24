defmodule CosmoHost.Continuum.Flow do
  @moduledoc """
  The JetStream flow binding (kernel flow taxonomy): transitions are
  published to `continuum.machine.<node_id>` on the Texas plane
  (`omega-plane-nats`, stream `CONTINUUM_MACHINES`) **after** the
  ledger insert (SPEC §6 / taxonomy rule 1 — ack-after-persist, in
  order). The host runs on Texas, so it connects to the plane
  natively at its loopback client port; the plane token is read from
  its file at connect time and never logged or returned.

  A publish that is not acked by JetStream fails loudly to the
  caller (taxonomy rule 3: the driver retries the publish, never the
  transition; there is no dead-letter for transitions). The driver
  hands a committed row that failed to publish to `republish_later/3`,
  which retries it in seq order per node until it is acked. The
  backlog is in memory; the reconciler reports whatever a restart drops.
  A row the full backlog drops ends that node's flow there: later seqs are
  withheld too, so consumers see a prefix of the ledger, never a gap.

  The connection is linked and its exits trapped: losing the plane
  schedules a reconnect and never takes this process down.
  """

  use GenServer

  require Logger

  @stream "CONTINUUM_MACHINES"
  @retry_ms 5_000
  @max_backlog 10_000

  # ------------------------------------------------------------------
  # Client API

  @doc "Options: `:name`, and overrides of the application config (test seam)."
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  def connected?(server \\ __MODULE__) do
    GenServer.call(server, :connected?)
  catch
    :exit, _ -> false
  end

  @doc """
  Publish one transition record to its node's subject and wait for
  the JetStream ack. The payload is the transition record exactly as
  written to the ledger, plus `node_id` and `seq` (taxonomy §Subjects;
  consumers dedupe on `(node_id, seq)`).
  """
  def publish_transition(node_id, seq, record) do
    GenServer.call(__MODULE__, {:publish_transition, node_id, seq, record}, 30_000)
  end

  @doc "Queue a committed transition whose publish failed, to be retried until acked."
  def republish_later(node_id, seq, record, server \\ __MODULE__) do
    GenServer.cast(server, {:republish, node_id, seq, record})
  end

  @doc """
  Publish one event to an arbitrary subject in the stream's
  `continuum.>` space with a JetStream ack (the teachable
  announce, Learning Continuum Wave 5: `continuum.teachable.*`).
  Payloads are refs, never bodies (taxonomy: what does NOT go
  on the flow). Returns `{:ok, seq}` or `{:error, reason}`.
  """
  def publish_event(subject, payload) do
    GenServer.call(__MODULE__, {:publish_event, subject, payload}, 30_000)
  end

  @doc """
  Publish one event to a subject in the bridge stream's `kb.>`
  space (`KANBANOS_BRIDGE`) on the same plane connection, waiting
  for the JetStream ack for THAT stream (Cosmo Tool Manipulation
  W3: the `dispatch` tool's flow copy — the production bridge
  consumes origination events from this stream). Returns
  `{:ok, stream_seq}` or `{:error, reason}`.
  """
  def publish_bridge_event(subject, payload) do
    GenServer.call(__MODULE__, {:publish_bridge_event, subject, payload}, 30_000)
  end

  @doc "Publish a graph-level announcement (taxonomy: `continuum.graph.<graph_id>`)."
  def announce(graph_id, kind, detail) do
    payload = %{
      "graph_id" => graph_id,
      "kind" => kind,
      "at" => CosmoHost.Continuum.iso_now(),
      "detail" => detail
    }

    GenServer.call(__MODULE__, {:announce, "continuum.graph." <> graph_id, payload}, 30_000)
  end

  @doc "How many flow events the stream holds for one subject (the reconciler's flow leg)."
  def subject_count(subject) do
    GenServer.call(__MODULE__, {:subject_count, subject}, 30_000)
  end

  # ------------------------------------------------------------------
  # Server

  defp cfg, do: Application.get_env(:cosmo_host, __MODULE__, [])

  @impl true
  def init(opts) do
    Process.flag(:trap_exit, true)
    cfg = Keyword.merge(cfg(), opts)
    # `gaps`: node id => lowest seq dropped from the full backlog.
    state = %{conn: nil, cfg: cfg, backlog: %{}, gaps: %{}, flushing?: false}

    if Keyword.get(cfg, :enabled, true) do
      {:ok, state, {:continue, :connect}}
    else
      {:ok, state}
    end
  end

  @impl true
  def handle_continue(:connect, state) do
    {:noreply, connect(state)}
  end

  @impl true
  def handle_info(:connect, state) do
    {:noreply, connect(state)}
  end

  def handle_info({:EXIT, conn, reason}, %{conn: conn} = state) do
    Logger.warning("continuum flow: NATS connection lost (#{inspect(reason)}); reconnecting")
    Process.send_after(self(), :connect, @retry_ms)
    {:noreply, %{state | conn: nil}}
  end

  def handle_info(:republish, state), do: {:noreply, flush(%{state | flushing?: false})}

  # Includes the exit of a connection that failed to start.
  def handle_info(_other, state), do: {:noreply, state}

  @impl true
  def handle_cast({:republish, node_id, seq, record}, state) do
    queued = Enum.reduce(state.backlog, 0, fn {_node, rows}, n -> n + map_size(rows) end)

    cond do
      not Keyword.get(state.cfg, :enabled, true) ->
        {:noreply, state}

      gapped?(state, node_id, seq) or
          queued >= Keyword.get(state.cfg, :max_backlog, @max_backlog) ->
        Logger.error("continuum flow: republish backlog full; dropping #{node_id} seq #{seq}")
        {:noreply, %{state | gaps: Map.update(state.gaps, node_id, seq, &min(&1, seq))}}

      true ->
        rows = Map.put(Map.get(state.backlog, node_id, %{}), seq, record)
        {:noreply, schedule_flush(%{state | backlog: Map.put(state.backlog, node_id, rows)}, 0)}
    end
  end

  @impl true
  def handle_call(:connected?, _from, state) do
    {:reply, state.conn != nil, state}
  end

  def handle_call(_request, _from, %{conn: nil} = state) do
    {:reply, {:error, :flow_unavailable}, state}
  end

  # A node with rows still waiting must not be overtaken by a later one.
  def handle_call({:publish_transition, node_id, seq, record}, _from, state) do
    reply =
      if Map.has_key?(state.backlog, node_id) or gapped?(state, node_id, seq),
        do: {:error, :republish_pending},
        else: send_transition(state.conn, node_id, seq, record)

    {:reply, reply, state}
  end

  def handle_call({:publish_event, subject, payload}, _from, %{conn: conn} = state) do
    {:reply, publish(subject, payload, &js_publish(conn, subject, &1)), state}
  end

  def handle_call({:publish_bridge_event, subject, payload}, _from, %{conn: conn} = state) do
    {:reply, publish(subject, payload, &js_publish(conn, subject, &1, "KANBANOS_BRIDGE")), state}
  end

  def handle_call({:announce, subject, payload}, _from, %{conn: conn} = state) do
    {:reply, publish(subject, payload, &Gnat.pub(conn, subject, &1)), state}
  end

  def handle_call({:subject_count, subject}, _from, %{conn: conn} = state) do
    {:reply, guarded(fn -> js_subject_count(conn, subject) end), state}
  end

  defp gapped?(%{gaps: gaps}, node_id, seq) do
    case gaps do
      %{^node_id => first_dropped} -> seq > first_dropped
      _ -> false
    end
  end

  # ------------------------------------------------------------------
  # Republish backlog: one row per message, so callers are not starved.

  defp schedule_flush(%{flushing?: true} = state, _delay), do: state

  defp schedule_flush(state, delay) do
    Process.send_after(self(), :republish, delay)
    %{state | flushing?: true}
  end

  defp flush(%{backlog: backlog} = state) when map_size(backlog) == 0, do: state
  defp flush(%{conn: nil} = state), do: schedule_flush(state, @retry_ms)

  defp flush(state) do
    # Any node: one that JetStream keeps rejecting must not starve the rest.
    {node_id, rows} = Enum.random(state.backlog)
    seq = rows |> Map.keys() |> Enum.min()

    case send_transition(state.conn, node_id, seq, rows[seq]) do
      {:ok, _} ->
        rest = Map.delete(rows, seq)

        backlog =
          if rest == %{},
            do: Map.delete(state.backlog, node_id),
            else: Map.put(state.backlog, node_id, rest)

        schedule_flush(%{state | backlog: backlog}, 0)

      {:error, reason} ->
        Logger.warning(
          "continuum flow: republish of #{node_id} seq #{seq} failed: #{inspect(reason)}"
        )

        schedule_flush(state, @retry_ms)
    end
  end

  # ------------------------------------------------------------------
  # Connection + JetStream plumbing

  defp connect(state) do
    # The token is passed as a zero-arity function (Gnat's documented
    # preference) so its value never sits in connection state or a
    # supervisor crash report.
    cfg = state.cfg

    settings = %{
      host: Keyword.get(cfg, :host, "127.0.0.1"),
      port: Keyword.get(cfg, :port, 4422),
      token: fn -> read_token(cfg) end
    }

    case Gnat.start_link(settings) do
      {:ok, pid} ->
        Logger.info("continuum flow: connected to the Texas plane (JetStream #{@stream})")
        %{state | conn: pid}

      {:error, reason} ->
        Logger.warning("continuum flow: connect failed (#{inspect(reason)}); retrying")
        Process.send_after(self(), :connect, @retry_ms)
        state
    end
  end

  defp read_token(cfg) do
    path =
      System.get_env("OMEGA_NATS_TOKEN_PATH") ||
        Keyword.get(cfg, :token_path, "~/.omega-bridge/nats-plane.token")

    path |> Path.expand() |> File.read!() |> String.trim()
  end

  # The message id lets JetStream drop a republish of a row it already stored
  # (an ack that timed out).
  defp send_transition(conn, node_id, seq, record) do
    subject = "continuum.machine." <> node_id
    payload = Map.merge(record, %{"node_id" => node_id, "seq" => seq})
    headers = [{"nats-msg-id", "#{node_id}:#{seq}"}]

    publish(subject, payload, &js_publish(conn, subject, &1, @stream, headers))
  end

  # Gnat raises in the caller on a subject it cannot frame.
  defp publish(subject, payload, send) do
    if subject != "" and :binary.match(subject, [" ", "\t", "\r", "\n"]) == :nomatch,
      do: guarded(fn -> encoded(payload, send) end),
      else: {:error, :invalid_subject}
  end

  # The connection can die between the call arriving and Gnat serving it.
  defp guarded(request) do
    request.()
  catch
    :exit, _ -> {:error, :flow_unavailable}
  end

  # An unencodable payload is the caller's error; it must not take down the
  # connection every other publisher shares.
  defp encoded(payload, publish) do
    case Jason.encode(payload) do
      {:ok, json} -> publish.(json)
      {:error, reason} -> {:error, {:unencodable_payload, Exception.message(reason)}}
    end
  end

  # JetStream publish with ack: publish to the subject with an inbox
  # reply; the server's reply is the ack (`{"stream":…, "seq":…}`) or
  # an API error. A timeout or an error ack is a failed publish.
  defp js_publish(conn, subject, body, stream \\ @stream, headers \\ []) do
    opts = if headers == [], do: [], else: [headers: headers]

    case Gnat.request(conn, subject, body, [receive_timeout: 10_000] ++ opts) do
      {:ok, %{body: ack}} ->
        case Jason.decode(ack) do
          {:ok, %{"stream" => ^stream, "seq" => seq}} -> {:ok, seq}
          {:ok, %{"error" => error}} -> {:error, {:jetstream, error}}
          _ -> {:error, :bad_ack}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp js_subject_count(conn, subject) do
    request = Jason.encode!(%{"subjects_filter" => subject})

    case Gnat.request(conn, "$JS.API.STREAM.INFO." <> @stream, request, receive_timeout: 10_000) do
      {:ok, %{body: body}} ->
        case Jason.decode(body) do
          {:ok, %{"error" => error}} ->
            {:error, {:jetstream, error}}

          {:ok, response} ->
            count =
              response
              |> get_in(["state", "subjects", subject])
              |> case do
                n when is_integer(n) -> n
                _ -> 0
              end

            {:ok, count}

          {:error, _} ->
            {:error, :bad_jsz}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end
end
