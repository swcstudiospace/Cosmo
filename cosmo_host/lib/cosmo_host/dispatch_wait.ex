defmodule CosmoHost.DispatchWait do
  @moduledoc """
  The dispatch-wait surface (Wave 5) — the host side of the
  claim-cadence seam carried from W2/W3/W4.

  The seam remainder, named in every prior wave: dispatch
  `dsp-a359704b32e3` was accepted by bridge 1.4.1 in W2 and sat
  QUEUED — a host that wants an agent turn has no way to *watch* a
  dispatch's life; it can only poll and hope. This module is the
  honest host side of that seam:

    * the host submits a hello dispatch through the bridge's own
      surface (`CosmoHost.SessionProvider.submit/2` — the same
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

  ## Failure and restart

  A ledger, harness or bridge error never ends a wait: it stays open
  and the same step is retried on the next tick. A *refusal* by the
  harness is a decision rather than an outage, so after 12 of them
  the wait closes as `refused`.

  Only the newest closed waits (100) stay in memory, and a kept reply
  is cut to 16 000 characters (`"reply_truncated"` says whether it
  was).

  Each wait is persisted as a `dispatch.wait` receipt under an
  "open" correlation and moved to a "closed" one when it ends. When
  the ledger is enabled a (re)started process rebuilds its open waits
  from those receipts.
  """

  use GenServer

  require Logger

  alias CosmoHost.Continuum
  alias CosmoHost.Continuum.Ledger
  alias CosmoHost.{Harness, SessionProvider, Telemetry}

  @graph "omega-host-dispatch-w5"
  @open_correlation "omega-host-dispatch-waits/open"
  @closed_correlation "omega-host-dispatch-waits/closed"
  @wait_tool "dispatch.wait"
  @default_title "omega-host W5 dispatch-wait hello"
  @rebuild_limit 10_000
  @max_refusals 12
  @tick_ms 5_000
  @default_window_ms 600_000
  @max_window_ms 86_400_000
  @max_closed 100
  @unrecorded_factor 10
  @max_reply_chars 16_000
  # The server does ledger I/O in its callbacks, so a read can queue behind it.
  @call_timeout 60_000

  # ------------------------------------------------------------------
  # Client API

  @doc """
  Start the watcher. Options (for isolation in tests): `name`
  (default `#{inspect(__MODULE__)}`), `tick_ms`, `max_closed`, and the
  collaborator modules `provider`, `harness` and `ledger`.
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc false
  def child_spec(opts) do
    %{id: __MODULE__, start: {__MODULE__, :start_link, [opts]}, restart: :permanent}
  end

  @doc """
  Submit a hello dispatch and start watching it. Options:
  `window_ms` (default 600_000, the W2 window; an integer from 1 to
  86_400_000), `title`, `server`.
  Returns `{:ok, %{"node_id" => ..., "dispatch_id" => ...}}` once the
  dispatch exists, or `{:error, reason}` when submission failed.
  """
  @spec start_wait(String.t(), keyword()) :: {:ok, map()} | {:error, String.t()}
  def start_wait(prompt, opts \\ []) do
    {server, opts} = Keyword.pop(opts, :server, __MODULE__)
    GenServer.call(server, {:start_wait, prompt, opts}, @call_timeout)
  end

  @doc "One wait's state: `%{node_id, dispatch_id, phase, ...}` or nil."
  @spec status(String.t(), GenServer.server()) :: map() | nil
  def status(node_id, server \\ __MODULE__),
    do: GenServer.call(server, {:status, node_id}, @call_timeout)

  @doc "All waits this process is (or was) watching."
  @spec waits(GenServer.server()) :: [map()]
  def waits(server \\ __MODULE__), do: GenServer.call(server, :waits, @call_timeout)

  @doc """
  Classify a bridge dispatch meta map (pure; tested):
  `:completed | :failed | :claimed | :queued`. Statuses match in any case.
  """
  @spec classify(map()) :: :completed | :failed | :claimed | :queued
  def classify(meta) when is_map(meta) do
    # The bridges disagree on case: the Muse provider answers in capitals.
    status = String.downcase(meta["status"] || "")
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
  def init(opts) do
    state = %{
      waits: %{},
      tick_ms: Keyword.get(opts, :tick_ms, @tick_ms),
      max_closed: Keyword.get(opts, :max_closed, @max_closed),
      provider: Keyword.get(opts, :provider, SessionProvider),
      harness: Keyword.get(opts, :harness, Harness),
      ledger: Keyword.get(opts, :ledger, Ledger)
    }

    {:ok, state, {:continue, :rebuild}}
  end

  @impl true
  def handle_continue(:rebuild, state), do: {:noreply, rebuild(state)}

  @impl true
  def handle_call({:start_wait, prompt, opts}, _from, state) do
    window_ms = Keyword.get(opts, :window_ms, @default_window_ms)
    title = Keyword.get(opts, :title, @default_title)
    provider_opt = Keyword.get(opts, :provider)

    # Checked before submitting: a bad window or provider must not orphan a dispatch.
    with :ok <- check_window(window_ms),
         {:ok, provider_name} <- SessionProvider.resolve_provider(provider_opt),
         {:ok, dispatch_id} <- submit(state, prompt, title, provider_opt) do
      node_id = @graph <> "/" <> dispatch_id

      wait = %{
        "node_id" => node_id,
        "dispatch_id" => dispatch_id,
        "title" => title,
        "provider" => Atom.to_string(provider_name),
        "phase" => "queued",
        "claimed_by" => "",
        "submitted_at" => Continuum.iso_now(),
        "deadline_ms" => monotonic_ms() + window_ms,
        "deadline_at_ms" => System.os_time(:millisecond) + window_ms,
        "window_ms" => window_ms,
        "activated" => false,
        "persisted" => false,
        "refusals" => 0
      }

      # Persist before touching the harness, so the dispatch is not
      # forgotten if anything after this point fails.
      wait = guarded(wait, fn -> wait |> persist(state) |> activate(state) end)
      record("dispatch_wait.submit", "ok", "dispatch=#{dispatch_id}", node_id)
      schedule(node_id, state)

      {:reply, {:ok, %{"node_id" => node_id, "dispatch_id" => dispatch_id}},
       put_in(state.waits[node_id], wait)}
    else
      {:invalid_window, why} ->
        {:reply, {:error, why}, state}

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
    case Map.fetch(state.waits, node_id) do
      {:ok, wait} ->
        wait = guarded(wait, fn -> step(wait, state) end)
        if open?(wait) or not wait["persisted"], do: schedule(node_id, state)
        waits = state.waits |> Map.put(node_id, wait) |> evict_closed(state.max_closed)
        {:noreply, %{state | waits: waits}}

      :error ->
        {:noreply, state}
    end
  end

  def handle_info(:rebuild, state), do: {:noreply, rebuild(state)}

  def handle_info(_other, state), do: {:noreply, state}

  # ------------------------------------------------------------------
  # Persistence and rebuild

  # Timers start only once the whole rebuild has succeeded, so a retried one
  # never leaves a second tick chain behind.
  defp rebuild(state) do
    with true <- state.ledger.enabled?(),
         {:ok, open} <-
           state.ledger.receipts_for_correlation(@open_correlation, @rebuild_limit),
         {:ok, closed} <-
           state.ledger.receipts_for_correlation(@closed_correlation, @rebuild_limit) do
      done = closed |> MapSet.new(&dispatch_of/1) |> MapSet.delete(nil)

      restored =
        open
        |> Enum.reject(&MapSet.member?(done, dispatch_of(&1)))
        |> Enum.reduce(state, &restore/2)

      Enum.each(Map.keys(restored.waits) -- Map.keys(state.waits), &schedule(&1, restored))
      restored
    else
      false -> state
      {:error, reason} -> retry_rebuild(state, reason)
    end
  catch
    kind, reason -> retry_rebuild(state, {kind, reason})
  end

  defp retry_rebuild(state, reason) do
    Logger.warning("dispatch wait rebuild failed, retrying: #{inspect(reason)}")
    Process.send_after(self(), :rebuild, state.tick_ms)
    state
  end

  defp dispatch_of(%{"detail" => detail}) do
    case Jason.decode(detail) do
      {:ok, %{"dispatch_id" => id}} -> id
      _ -> nil
    end
  end

  defp restore(%{"tool" => @wait_tool, "detail" => detail}, state) do
    case Jason.decode(detail) do
      {:ok,
       %{
         "node_id" => node_id,
         "dispatch_id" => dispatch_id,
         "window_ms" => window_ms,
         "deadline_at_ms" => deadline_at_ms
       } = saved}
      when is_binary(node_id) and is_binary(dispatch_id) and is_integer(window_ms) and
             is_integer(deadline_at_ms) ->
        if Map.has_key?(state.waits, node_id) do
          state
        else
          remaining = max(deadline_at_ms - System.os_time(:millisecond), 0)

          wait =
            Map.merge(saved, %{
              "title" => saved["title"] || @default_title,
              "provider" => saved["provider"] || "muse",
              "activated" => saved["activated"] == true,
              "phase" => "queued",
              "claimed_by" => "",
              "deadline_ms" => monotonic_ms() + remaining,
              "persisted" => true,
              "refusals" => 0
            })

          put_in(state.waits[node_id], wait)
        end

      _ ->
        Logger.warning("dispatch wait rebuild skipped a malformed receipt")
        state
    end
  end

  defp restore(_receipt, state), do: state

  # Writes the wait's receipt; `persisted` stays false until it lands.
  defp persist(wait, state) do
    if state.ledger.enabled?() do
      {outcome, correlation} =
        if open?(wait),
          do: {"open", @open_correlation},
          else: {"closed", @closed_correlation}

      detail =
        wait
        |> Map.take(
          ~w(node_id dispatch_id title provider submitted_at deadline_at_ms window_ms activated)
        )
        |> Jason.encode!()

      open_id = "rcpt-wait-" <> wait["dispatch_id"]

      # A close is recorded under its own id first: the ledger replaces a row by
      # delete then insert, and rebuild skips any wait that has a close.
      ids =
        if open?(wait),
          do: [open_id],
          else: ["rcpt-wait-closed-" <> wait["dispatch_id"], open_id]

      written =
        Enum.reduce_while(ids, :ok, fn id, :ok ->
          case state.ledger.seed_receipt(id, @wait_tool, outcome, detail, correlation) do
            :ok -> {:cont, :ok}
            {:error, _} = error -> {:halt, error}
          end
        end)

      case written do
        :ok ->
          %{wait | "persisted" => true}

        {:error, reason} ->
          log_retry(wait, "persist", reason)
          %{wait | "persisted" => false}
      end
    else
      %{wait | "persisted" => true}
    end
  end

  # ------------------------------------------------------------------
  # The tick: one state read, surfaced as continuum events.

  defp step(wait, state) do
    wait = if wait["persisted"], do: wait, else: persist(wait, state)

    cond do
      not open?(wait) -> wait
      not wait["activated"] -> activate(wait, state)
      true -> observe(wait, state)
    end
  end

  # Node proposed + activated. Both are retried until they succeed; a
  # refused ACTIVATE means the node is already past `proposed`.
  defp activate(wait, state) do
    with {:ok, _} <-
           state.harness.propose(@graph, wait["dispatch_id"], wait["title"], "omega-host"),
         :ok <- activated(state.harness.activate(wait["node_id"])) do
      persist(%{wait | "activated" => true}, state)
    else
      {:refused, why} ->
        refused(wait, why, state)

      {:error, reason} ->
        log_retry(wait, "activate", reason)
        wait
    end
  end

  # A wait restored after a crash may find its node already active.
  defp activated({:refused, "machine refused ACTIVATE in state active"}), do: :ok
  defp activated({:refused, _} = refused), do: refused
  defp activated({:error, _} = error), do: error
  defp activated(_ok), do: :ok

  defp observe(wait, state) do
    case fetch_dispatch(state.provider, wait) do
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

  defp note_claimed(%{"phase" => "claimed"} = wait, _meta, _state), do: wait

  defp note_claimed(wait, meta, state) do
    node_id = wait["node_id"]
    claimed_by = meta["claimed_by"] || ""
    detail = "dispatch #{wait["dispatch_id"]} claimed_by=#{claimed_by} status=#{meta["status"]}"
    id = "rcpt-claim-" <> wait["dispatch_id"]

    case seed(state, id, "dispatch.claimed", "claimed", detail, node_id) do
      :ok ->
        record(
          "dispatch_wait.claimed",
          "ok",
          "dispatch=#{wait["dispatch_id"]} claimed_by=#{claimed_by}",
          node_id
        )

        %{wait | "phase" => "claimed", "claimed_by" => claimed_by}

      {:error, reason} ->
        log_retry(wait, "claim receipt", reason)
        wait
    end
  end

  defp complete(wait, meta, state) do
    node_id = wait["node_id"]
    events = fetch_dispatch_events(state.provider, wait)
    reply = reply_text(state.provider.extract_reply(meta, events))
    receipt_id = "rcpt-dispatch-" <> wait["dispatch_id"]

    detail =
      "hello dispatch completed: dispatch=#{wait["dispatch_id"]} status=#{meta["status"]} " <>
        "reply=#{String.slice(reply || "", 0, 200)}"

    with :ok <- seed(state, receipt_id, "session.dispatch", "completed", detail, node_id),
         {:ok, _landed} <- state.harness.land(node_id, "ledger://receipts/" <> receipt_id) do
      record("dispatch_wait.completed", "ok", "dispatch=#{wait["dispatch_id"]}", node_id)

      wait
      |> put_reply(reply)
      |> close("landed", state)
    else
      {:refused, why} ->
        refused(wait, why, state)

      {:error, reason} ->
        log_retry(wait, "land", reason)
        wait
    end
  end

  defp hold(wait, reason, state) do
    node_id = wait["node_id"]

    case state.harness.hold(node_id, reason) do
      {:ok, _} ->
        record(
          "dispatch_wait.held",
          "held",
          "dispatch=#{wait["dispatch_id"]} reason=#{reason}",
          node_id
        )

        wait
        |> Map.put("hold_reason", reason)
        |> close("held", state)

      {:refused, why} ->
        refused(wait, why, state)

      {:error, error} ->
        log_retry(wait, "hold", error)
        wait
    end
  end

  defp maybe_expire(wait, state) do
    if monotonic_ms() > wait["deadline_ms"] do
      hold(
        wait,
        "no claim within the #{div(wait["window_ms"], 1000)}s window — claim cadence is the " <>
          "session-provider lane's, not the host's (carried remainder since W2)",
        state
      )
    else
      wait
    end
  end

  defp refused(wait, why, state) do
    refusals = wait["refusals"] + 1
    log_retry(wait, "harness refusal #{refusals}/#{@max_refusals}", why)
    wait = %{wait | "refusals" => refusals}

    if refusals >= @max_refusals do
      text = if is_binary(why), do: why, else: inspect(why)

      wait
      |> Map.put("refusal", text)
      |> close("refused", state)
    else
      wait
    end
  end

  defp close(wait, phase, state) do
    wait
    |> Map.put("closed_order", System.unique_integer([:monotonic]))
    |> Map.put("phase", phase)
    |> persist(state)
  end

  # The oldest closed waits are dropped. One whose close is not yet recorded is
  # kept for its retry, up to a larger bound so a long ledger outage cannot grow
  # memory without limit; a dropped one is watched again after a restart.
  defp evict_closed(waits, max_closed) do
    waits
    |> evict_oldest(true, max_closed)
    |> evict_oldest(false, max_closed * @unrecorded_factor)
  end

  defp evict_oldest(waits, persisted?, keep) do
    closed =
      for {node_id, %{"persisted" => ^persisted?, "closed_order" => order}} <- waits,
          do: {order, node_id}

    case length(closed) - keep do
      excess when excess > 0 ->
        dropped = closed |> Enum.sort() |> Enum.take(excess) |> Enum.map(&elem(&1, 1))

        unless persisted?,
          do: Logger.warning("dispatch wait: dropping unrecorded closes #{inspect(dropped)}")

        Map.drop(waits, dropped)

      _ ->
        waits
    end
  end

  # A provider may answer with any JSON value; what is not text is kept as JSON.
  defp reply_text(reply) when is_binary(reply) or is_nil(reply), do: reply
  defp reply_text(reply), do: Jason.encode!(reply)

  # Replies come from decoded JSON, so they are valid UTF-8; the limit counts
  # graphemes, the same unit as String.length/1.
  defp put_reply(wait, reply) when is_binary(reply) do
    kept = String.slice(reply, 0, @max_reply_chars)

    Map.merge(wait, %{"reply" => kept, "reply_truncated" => byte_size(kept) < byte_size(reply)})
  end

  defp put_reply(wait, nil), do: Map.put(wait, "reply", nil)

  defp check_window(ms) when is_integer(ms) and ms > 0 and ms <= @max_window_ms, do: :ok

  defp check_window(_ms),
    do: {:invalid_window, "window_ms must be an integer from 1 to #{@max_window_ms}"}

  defp open?(%{"phase" => phase}), do: phase in ["queued", "claimed"]

  defp submit(state, prompt, title, provider_opt) do
    base_opts = [
      reason: "Omega Prime rewrite W5 — dispatch-wait hello",
      title: title
    ]

    opts =
      case provider_opt do
        p when p in [nil, :muse, "muse", "muse-session-provider"] -> base_opts
        p -> Keyword.put(base_opts, :provider, p)
      end

    state.provider.submit(prompt, opts)
  catch
    kind, reason -> {:error, {kind, reason}}
  end

  defp fetch_dispatch(provider_mod, wait) do
    case wait["provider"] do
      p when p in [nil, "muse"] ->
        provider_mod.fetch(wait["dispatch_id"])

      p ->
        if function_exported?(provider_mod, :fetch, 2) do
          provider_mod.fetch(wait["dispatch_id"], provider: p)
        else
          provider_mod.fetch(wait["dispatch_id"])
        end
    end
  end

  defp fetch_dispatch_events(provider_mod, wait) do
    case wait["provider"] do
      p when p in [nil, "muse"] ->
        provider_mod.fetch_events(wait["dispatch_id"])

      p ->
        if function_exported?(provider_mod, :fetch_events, 2) do
          provider_mod.fetch_events(wait["dispatch_id"], provider: p)
        else
          provider_mod.fetch_events(wait["dispatch_id"])
        end
    end
  end

  # The boundary for one wait's step: a raise or exit from a
  # collaborator (unreadable token, node call timeout, continuum
  # restarting) keeps the wait as it was, to be retried.
  defp guarded(wait, fun) do
    fun.()
  catch
    kind, reason ->
      log_retry(wait, "step", Exception.format_banner(kind, reason, __STACKTRACE__))
      wait
  end

  defp record(tool, outcome, detail, node_id) do
    Telemetry.record(tool, outcome, detail, node_id)
  catch
    kind, reason ->
      Logger.warning("telemetry #{tool} failed: #{Exception.format_banner(kind, reason)}")
  end

  defp log_retry(wait, what, reason) do
    Logger.warning("dispatch wait #{wait["node_id"]} #{what}: #{inspect(reason)}")
  end

  # A disabled ledger holds no receipts; the harness decides what that permits.
  defp seed(state, id, tool, outcome, detail, correlation) do
    if state.ledger.enabled?(),
      do: state.ledger.seed_receipt(id, tool, outcome, detail, correlation),
      else: :ok
  end

  defp schedule(node_id, state), do: Process.send_after(self(), {:tick, node_id}, state.tick_ms)

  defp monotonic_ms, do: System.monotonic_time(:millisecond)
end
