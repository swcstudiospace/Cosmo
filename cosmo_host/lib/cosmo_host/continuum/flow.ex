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
  A row the full backlog drops is read back from the ledger once the backlog
  drains; until then the node's later seqs are withheld too, so consumers
  see a prefix of the ledger, never a gap.

  The connection is linked and its exits trapped: losing the plane
  schedules a reconnect and never takes this process down.
  """

  use GenServer

  alias CosmoHost.Continuum.Ledger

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
    if GenServer.whereis(server),
      do: GenServer.cast(server, {:republish, node_id, seq, record}),
      else: {:error, :flow_not_running}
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
  consumes origination events from this stream). `msg_id` is sent
  as `Nats-Msg-Id`, so JetStream drops a repeat of it inside its
  duplicate window. Returns `{:ok, stream_seq}` or
  `{:error, reason}`.
  """
  def publish_bridge_event(subject, payload, msg_id) do
    GenServer.call(__MODULE__, {:publish_bridge_event, subject, payload, msg_id}, 30_000)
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
    # `gaps`: node id => {lowest, highest} seq dropped from the full backlog.
    # `refill`: {monitor ref, node id} of the ledger read closing one gap.
    state = %{conn: nil, cfg: cfg, backlog: %{}, gaps: %{}, refill: nil, flushing?: false}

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

  def handle_info({:DOWN, ref, :process, _, result}, %{refill: {ref, node_id}} = state) do
    state = %{state | refill: nil}

    case result do
      {:rows, {:ok, rows}} ->
        {:noreply, requeue(state, node_id, rows)}

      other ->
        Logger.warning("continuum flow: ledger read for #{node_id} failed: #{inspect(other)}")
        {:noreply, schedule_flush(state, @retry_ms)}
    end
  end

  # Includes the exit of a connection that failed to start.
  def handle_info(_other, state), do: {:noreply, state}

  @impl true
  def handle_cast({:republish, node_id, seq, record}, state) do
    cond do
      not Keyword.get(state.cfg, :enabled, true) ->
        {:noreply, state}

      gapped?(state, node_id, seq) or room(state) <= 0 ->
        Logger.error("continuum flow: republish backlog full; dropping #{node_id} seq #{seq}")

        gaps =
          Map.update(state.gaps, node_id, {seq, seq}, fn {first, last} ->
            {min(first, seq), max(last, seq)}
          end)

        {:noreply, %{state | gaps: gaps}}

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

  def handle_call(
        {:publish_bridge_event, subject, payload, msg_id},
        _from,
        %{conn: conn} = state
      ) do
    headers = [{"Nats-Msg-Id", msg_id}]
    send = &js_publish(conn, subject, &1, "KANBANOS_BRIDGE", headers)
    # An exit here may follow the send, so it is not :flow_unavailable.
    {:reply, publish(subject, payload, send, :connection_lost), state}
  end

  def handle_call({:announce, subject, payload}, _from, %{conn: conn} = state) do
    {:reply, publish(subject, payload, &Gnat.pub(conn, subject, &1)), state}
  end

  def handle_call({:subject_count, subject}, _from, %{conn: conn} = state) do
    {:reply, guarded(fn -> js_subject_count(conn, subject) end), state}
  end

  defp gapped?(%{gaps: gaps}, node_id, seq) do
    case gaps do
      %{^node_id => {first_dropped, _}} -> seq > first_dropped
      _ -> false
    end
  end

  defp room(%{cfg: cfg, backlog: backlog}) do
    queued = Enum.reduce(backlog, 0, fn {_node, rows}, n -> n + map_size(rows) end)
    Keyword.get(cfg, :max_backlog, @max_backlog) - queued
  end

  # ------------------------------------------------------------------
  # Republish backlog: one row per message, so callers are not starved.

  defp schedule_flush(%{flushing?: true} = state, _delay), do: state

  defp schedule_flush(state, delay) do
    Process.send_after(self(), :republish, delay)
    %{state | flushing?: true}
  end

  defp flush(%{backlog: backlog, gaps: gaps} = state)
       when map_size(backlog) == 0 and map_size(gaps) == 0,
       do: state

  defp flush(%{conn: nil} = state), do: schedule_flush(state, @retry_ms)
  defp flush(%{backlog: backlog} = state) when map_size(backlog) == 0, do: refill(state)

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

  # The ledger is read in its own process: a slow read must not hold up the
  # publishers waiting on this one.
  defp refill(%{refill: nil} = state) do
    if room(state) > 0 do
      {node_id, _} = Enum.random(state.gaps)
      read = Keyword.get(state.cfg, :transitions, &Ledger.transitions/1)
      {_pid, ref} = spawn_monitor(fn -> exit({:rows, read.(node_id)}) end)
      %{state | refill: {ref, node_id}}
    else
      state
    end
  end

  defp refill(state), do: state

  # Queue a gapped node's committed rows from its first dropped seq. The gap
  # closes only once the highest dropped seq is queued: a row dropped while the
  # ledger was being read may not be in this answer.
  defp requeue(state, node_id, rows) do
    {first, last} = Map.fetch!(state.gaps, node_id)

    {take, rest} =
      rows |> Enum.drop_while(&(&1["seq"] < first)) |> Enum.split(max(room(state), 0))

    queued = Map.new(take, &{&1["seq"], transition_record(&1)})

    backlog =
      if take == [],
        do: state.backlog,
        else: Map.update(state.backlog, node_id, queued, &Map.merge(&1, queued))

    next = if take == [], do: first, else: List.last(take)["seq"] + 1

    gaps =
      if rest == [] and next > last,
        do: Map.delete(state.gaps, node_id),
        else: Map.put(state.gaps, node_id, {next, max(last, next)})

    delay = if take == [], do: @retry_ms, else: 0
    schedule_flush(%{state | backlog: backlog, gaps: gaps}, delay)
  end

  # A ledger row as the machine recorded it: absent `origin`/`note` stay absent.
  defp transition_record(row) do
    row
    |> Map.take(["from", "to", "event", "at", "origin", "note"])
    |> Map.reject(fn {_key, value} -> value in [nil, ""] end)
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
  defp publish(subject, payload, send, lost \\ :flow_unavailable) do
    if subject != "" and :binary.match(subject, [" ", "\t", "\r", "\n"]) == :nomatch,
      do: guarded(fn -> encoded(payload, send) end, lost),
      else: {:error, :invalid_subject}
  end

  # The connection can die between the call arriving and Gnat serving it.
  defp guarded(request, lost \\ :flow_unavailable) do
    request.()
  catch
    :exit, _ -> {:error, lost}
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
