defmodule OmegaHost.DispatchWait do
  @moduledoc """
  The dispatch-wait surface (Wave 5) — the host side of the
  claim-cadence seam carried from W2/W3/W4.

  The seam remainder, named in every prior wave: dispatch
  `dsp-a359704b32e3` was accepted by bridge 1.4.1 in W2 and sat
  QUEUED — a host that wants an agent turn has no way to *watch* a
  dispatch's life; it can only poll and hope. This module is the
  honest host side of that seam:

    * the host submits a hello dispatch through the bridge's own
      surface (`OmegaHost.SessionProvider.submit/2` — the same
      surface W2 used; no provider credentials, no host CLI, no new
      route);
    * a **supervised process** (this GenServer, in the host's
      supervision tree) waits on the dispatch's state, ticking on a
      timer — no polling hacks in callers, no busy loop;
    * every observed transition of the wait is surfaced as a
      **continuum event on a node**: submitted → node proposed +
      activated; claimed → a `dispatch.claimed` receipt on the
      node's record; completed → the reply is seeded as evidence
      and the node LANDs; failed/cancelled → the node HOLDs with
      the reason; **window expiry → the node HOLDs with the reason
      stated plainly** — no seat claimed within the window, and
      claim cadence is the session-provider lane's, not the
      host's.

  A held node is a state in the continuum, not a stall: when a seat
  later claims and completes a dispatch this process has stopped
  watching, the bridge's own ledger carries that completion, and
  the node's hold reason says exactly what the host saw.
  """

  use GenServer

  alias OmegaHost.Continuum.Driver
  alias OmegaHost.{Harness, SessionProvider, Telemetry}

  @graph "omega-host-dispatch-w5"
  @tick_ms 5_000

  # ------------------------------------------------------------------
  # Client API

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  def child_spec(opts) do
    %{id: __MODULE__, start: {__MODULE__, :start_link, [opts]}, restart: :permanent}
  end

  @doc """
  Submit a hello dispatch and start watching it. Options:
  `window_ms` (default 600_000, the W2 window), `title`.
  Returns `{:ok, %{"node_id" => ..., "dispatch_id" => ...}}` or
  `{:error, reason}` — a submission failure holds the node with the
  transport reason rather than pretending a dispatch exists.
  """
  def start_wait(prompt, opts \\ []) do
    GenServer.call(__MODULE__, {:start_wait, prompt, opts}, 60_000)
  end

  @doc "One wait's state: `%{node_id, dispatch_id, phase, ...}` or nil."
  def status(node_id), do: GenServer.call(__MODULE__, {:status, node_id})

  @doc "All waits this process is (or was) watching."
  def waits, do: GenServer.call(__MODULE__, :waits)

  @doc """
  Classify a bridge dispatch meta map (pure; tested):
  `:completed | :failed | :claimed | :queued`.
  """
  def classify(meta) when is_map(meta) do
    status = meta["status"] || ""
    claimed_by = meta["claimed_by"] || ""

    cond do
      status in ["completed", "complete", "done"] -> :completed
      status in ["failed", "cancelled", "error"] -> :failed
      claimed_by != "" -> :claimed
      status in ["claimed", "in_progress", "running", "working"] -> :claimed
      true -> :queued
    end
  end

  # ------------------------------------------------------------------
  # Server

  @impl true
  def init(_opts) do
    {:ok, %{waits: %{}}}
  end

  @impl true
  def handle_call({:start_wait, prompt, opts}, _from, state) do
    window_ms = Keyword.get(opts, :window_ms, 600_000)
    title = Keyword.get(opts, :title, "omega-host W5 dispatch-wait hello")

    case SessionProvider.submit(prompt,
           reason: "Omega Prime rewrite W5 — dispatch-wait hello",
           title: title
         ) do
      {:ok, dispatch_id} ->
        node_name = dispatch_id
        node_id = @graph <> "/" <> node_name

        {:ok, _} = Harness.propose(@graph, node_name, title, "omega-host")
        {:ok, _} = Harness.activate(node_id)
        Telemetry.record("dispatch_wait.submit", "ok", "dispatch=#{dispatch_id}", node_id)

        wait = %{
          "node_id" => node_id,
          "dispatch_id" => dispatch_id,
          "phase" => "queued",
          "claimed_by" => "",
          "submitted_at" => OmegaHost.Continuum.iso_now(),
          "deadline_ms" => System.monotonic_time(:millisecond) + window_ms,
          "window_ms" => window_ms
        }

        Process.send_after(self(), {:tick, node_id}, @tick_ms)

        {:reply, {:ok, %{"node_id" => node_id, "dispatch_id" => dispatch_id}},
         put_in(state.waits[node_id], wait)}

      {:error, reason} ->
        {:reply, {:error, "dispatch submission failed: #{inspect(reason)}"}, state}
    end
  end

  def handle_call({:status, node_id}, _from, state) do
    {:reply, Map.get(state.waits, node_id), state}
  end

  def handle_call(:waits, _from, state) do
    {:reply, Map.values(state.waits), state}
  end

  @impl true
  def handle_info({:tick, node_id}, state) do
    case Map.get(state.waits, node_id) do
      %{"phase" => phase} = wait when phase in ["queued", "claimed"] ->
        {:noreply, tick(wait, state)}

      _ ->
        {:noreply, state}
    end
  end

  def handle_info(_other, state), do: {:noreply, state}

  # ------------------------------------------------------------------
  # The tick: one state read, surfaced as continuum events.

  defp tick(wait, state) do
    case SessionProvider.fetch(wait["dispatch_id"]) do
      {:ok, meta} ->
        case classify(meta) do
          :completed -> complete(wait, meta, state)
          :failed -> hold(wait, "dispatch #{meta["status"]}", state)
          :claimed -> note_claimed(wait, meta, state)
          :queued -> maybe_expire(wait, state)
        end

      {:error, _reason} ->
        # A read failure is not a dispatch state: keep watching
        # until the window decides.
        maybe_expire(wait, state)
    end
  end

  defp note_claimed(wait, meta, state) do
    node_id = wait["node_id"]

    if wait["phase"] == "claimed" do
      Process.send_after(self(), {:tick, node_id}, @tick_ms)
      state
    else
      claimed_by = meta["claimed_by"] || ""

      Driver.seed_receipt(
        "rcpt-claim-" <> wait["dispatch_id"],
        "dispatch.claimed",
        "claimed",
        "dispatch #{wait["dispatch_id"]} claimed_by=#{claimed_by} status=#{meta["status"]}",
        node_id
      )

      Telemetry.record(
        "dispatch_wait.claimed",
        "ok",
        "dispatch=#{wait["dispatch_id"]} claimed_by=#{claimed_by}",
        node_id
      )

      Process.send_after(self(), {:tick, node_id}, @tick_ms)
      put_in(state.waits[node_id], %{wait | "phase" => "claimed", "claimed_by" => claimed_by})
    end
  end

  defp complete(wait, meta, state) do
    node_id = wait["node_id"]
    events = SessionProvider.fetch_events(wait["dispatch_id"])
    reply = SessionProvider.extract_reply(meta, events)
    receipt_id = "rcpt-dispatch-" <> wait["dispatch_id"]

    detail =
      "hello dispatch completed: dispatch=#{wait["dispatch_id"]} status=#{meta["status"]} " <>
        "reply=#{String.slice(to_string(reply || ""), 0, 200)}"

    {:ok, _} = Driver.seed_receipt(receipt_id, "session.dispatch", "completed", detail, node_id)
    {:ok, _landed} = Harness.land(node_id, "ledger://receipts/" <> receipt_id)
    Telemetry.record("dispatch_wait.completed", "ok", "dispatch=#{wait["dispatch_id"]}", node_id)

    put_in(state.waits[node_id], %{wait | "phase" => "landed", "reply" => reply})
  end

  defp hold(wait, reason, state) do
    node_id = wait["node_id"]
    {:ok, _} = Harness.hold(node_id, reason)

    Telemetry.record(
      "dispatch_wait.held",
      "held",
      "dispatch=#{wait["dispatch_id"]} reason=#{reason}",
      node_id
    )

    put_in(state.waits[node_id], %{wait | "phase" => "held", "hold_reason" => reason})
  end

  defp maybe_expire(wait, state) do
    node_id = wait["node_id"]

    if System.monotonic_time(:millisecond) > wait["deadline_ms"] do
      hold(
        wait,
        "no claim within the #{div(wait["window_ms"], 1000)}s window — claim cadence is the " <>
          "session-provider lane's, not the host's (carried remainder since W2)",
        state
      )
    else
      Process.send_after(self(), {:tick, node_id}, @tick_ms)
      state
    end
  end
end
