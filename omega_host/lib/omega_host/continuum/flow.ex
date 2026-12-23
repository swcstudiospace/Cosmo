defmodule OmegaHost.Continuum.Flow do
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
  transition; there is no dead-letter for transitions).

  Stream envelopes (json-xml-continuum W4) ride the same flow:
  `publish_envelope/1` puts the W2 envelope JSON on its
  `continuum.<continuum_id>.<stage_id>` subject after the
  transition publish (the driver emits one per transition), and
  `ingest_envelope/1` is the decode side of the boundary. The
  transition records above keep their existing shape — the
  reconciler's three-way agreement is untouched.
  """

  use GenServer

  require Logger

  alias OmegaHost.Continuum.Envelope

  @stream "CONTINUUM_MACHINES"
  @retry_ms 5_000

  # ------------------------------------------------------------------
  # Client API

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  def connected? do
    GenServer.call(__MODULE__, :connected?)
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
    payload = Map.merge(record, %{"node_id" => node_id, "seq" => seq})

    GenServer.call(
      __MODULE__,
      {:publish_transition, "continuum.machine." <> node_id, payload},
      30_000
    )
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
  Publish one stream envelope (json-xml-continuum W4: the W2
  stream-envelope schema, implemented by
  `OmegaHost.Continuum.Envelope`) on its JetStream subject —
  `transport.subject` when the envelope carries one, else
  `continuum.<continuum_id>.<stage.id>` (the W2 naming, adopted in
  W4). The envelope is validated and JSON-encoded at this boundary;
  the bytes on the flow are exactly the envelope JSON, XML-tagged
  payload inside. Returns `{:ok, seq}`, `{:error, errors}` for an
  invalid envelope (it never reaches the flow), or
  `{:error, :flow_unavailable}` when the plane is not connected.
  """
  def publish_envelope(envelope) do
    with {:ok, json} <- Envelope.encode(envelope),
         {:ok, subject} <- envelope_subject(envelope) do
      GenServer.call(__MODULE__, {:publish_envelope, subject, json}, 30_000)
    end
  end

  @doc """
  Ingest one envelope JSON document from the flow: decode and
  validate it (`OmegaHost.Continuum.Envelope.decode/1`), stamping
  `timestamps.received_at` on the working copy.
  """
  def ingest_envelope(json), do: Envelope.decode(json)

  defp envelope_subject(envelope) do
    case get_in(envelope, ["transport", "subject"]) do
      subject when is_binary(subject) and subject != "" ->
        {:ok, subject}

      _ ->
        {:ok, Envelope.subject(envelope["continuum_id"], envelope["stage"]["id"])}
    end
  end

  @doc "Publish a graph-level announcement (taxonomy: `continuum.graph.<graph_id>`)."
  def announce(graph_id, kind, detail) do
    payload = %{
      "graph_id" => graph_id,
      "kind" => kind,
      "at" => OmegaHost.Continuum.iso_now(),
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

  defp cfg, do: Application.get_env(:omega_host, __MODULE__, [])
  defp enabled?, do: Keyword.get(cfg(), :enabled, true)

  @impl true
  def init(_opts) do
    if enabled?() do
      {:ok, %{conn: nil}, {:continue, :connect}}
    else
      {:ok, %{conn: nil}}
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

  def handle_info({:DOWN, _ref, :process, pid, _reason}, %{conn: pid} = state) do
    Logger.warning("continuum flow: NATS connection lost; reconnecting")
    {:noreply, connect(%{state | conn: nil})}
  end

  def handle_info(_other, state), do: {:noreply, state}

  @impl true
  def handle_call(:connected?, _from, state) do
    {:reply, state.conn != nil, state}
  end

  def handle_call({:publish_transition, _subject, _payload}, _from, %{conn: nil} = state) do
    {:reply, {:error, :flow_unavailable}, state}
  end

  def handle_call({:publish_transition, subject, payload}, _from, %{conn: conn} = state) do
    {:reply, js_publish(conn, subject, Jason.encode!(payload)), state}
  end

  def handle_call({:publish_event, _subject, _payload}, _from, %{conn: nil} = state) do
    {:reply, {:error, :flow_unavailable}, state}
  end

  def handle_call({:publish_event, subject, payload}, _from, %{conn: conn} = state) do
    {:reply, js_publish(conn, subject, Jason.encode!(payload)), state}
  end

  def handle_call({:publish_envelope, _subject, _json}, _from, %{conn: nil} = state) do
    {:reply, {:error, :flow_unavailable}, state}
  end

  def handle_call({:publish_envelope, subject, json}, _from, %{conn: conn} = state) do
    {:reply, js_publish(conn, subject, json), state}
  end

  def handle_call({:announce, _subject, _payload}, _from, %{conn: nil} = state) do
    {:reply, {:error, :flow_unavailable}, state}
  end

  def handle_call({:announce, subject, payload}, _from, %{conn: conn} = state) do
    {:reply, Gnat.pub(conn, subject, Jason.encode!(payload)), state}
  end

  def handle_call({:subject_count, _subject}, _from, %{conn: nil} = state) do
    {:reply, {:error, :flow_unavailable}, state}
  end

  def handle_call({:subject_count, subject}, _from, %{conn: conn} = state) do
    {:reply, js_subject_count(conn, subject), state}
  end

  # ------------------------------------------------------------------
  # Connection + JetStream plumbing

  defp connect(state) do
    # The token is passed as a zero-arity function (Gnat's documented
    # preference) so its value never sits in connection state or a
    # supervisor crash report.
    settings = %{
      host: Keyword.get(cfg(), :host, "127.0.0.1"),
      port: Keyword.get(cfg(), :port, 4422),
      token: fn -> read_token() end
    }

    case Gnat.start_link(settings) do
      {:ok, pid} ->
        Process.monitor(pid)
        Logger.info("continuum flow: connected to the Texas plane (JetStream #{@stream})")
        %{state | conn: pid}

      {:error, reason} ->
        Logger.warning("continuum flow: connect failed (#{inspect(reason)}); retrying")
        Process.send_after(self(), :connect, @retry_ms)
        state
    end
  end

  defp read_token do
    path =
      System.get_env("OMEGA_NATS_TOKEN_PATH") ||
        Keyword.get(cfg(), :token_path, "~/.omega-bridge/nats-plane.token")

    path |> Path.expand() |> File.read!() |> String.trim()
  end

  # JetStream publish with ack: publish to the subject with an inbox
  # reply; the server's reply is the ack (`{"stream":…, "seq":…}`) or
  # an API error. A timeout or an error ack is a failed publish.
  defp js_publish(conn, subject, body) do
    case Gnat.request(conn, subject, body, receive_timeout: 10_000) do
      {:ok, %{body: ack}} ->
        case Jason.decode(ack) do
          {:ok, %{"stream" => @stream, "seq" => seq}} -> {:ok, seq}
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
