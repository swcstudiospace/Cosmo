defmodule CosmoHost.Dispatch do
  @moduledoc """
  Work-order origination for the `dispatch` kept tool (Cosmo Tool
  Manipulation W3) — the Session Provider seam, replicated host-side.

  The origination write is the one `session-provider/`'s
  `Provider._create_dispatch` performs (extracted verbatim from the
  production bridge, census I-1/I-2/I-3/I-7), bound to the plane the
  host already holds credentials for:

    * the work order row in the **plane ledger** — `dispatches` in
      Databend database `kanbanos_bridge` on the Texas plane, via
      `CosmoHost.Continuum.Ledger` (the same endpoint, database and
      `omega_plane` role the continuum ledger uses);
    * the two origination events in the `events` table
      (`job.stage`, then `dispatch.intent` carrying the prompt),
      each with the provider's XML event envelope stamped into its
      payload before anything persists (fail-closed, events.py);
    * a **flow copy** of each event published to JetStream stream
      `KANBANOS_BRIDGE`, subject `kb.event.<dispatch_id>` — the
      stream the production bridge on the Muse VM consumes from
      (ack-after-persist, in order), via
      `CosmoHost.Continuum.Flow.publish_bridge_event/3`.

  The dispatch is asynchronous store-and-forward: origination
  returns the receipt immediately and never waits for a seat.

  Bounds, enforced in the host before any write (provider parity):

    * in-flight bound `#{3}` — dispatches in QUEUED / CLAIMED /
      RUNNING / WAITING_HITL; a 4th concurrent origination is
      refused cleanly, naming the bound;
    * hourly bound `#{10}` — the provider's MAX_PER_HOUR;
    * `idempotency_key` deduplicates: a repeat origination with the
      same key returns the original receipt, no second work order.

  An origination that fails part-way ends one of two ways:

    * the intent was **definitely not sent** (the ledger failed
      first, no flow connection, the stream refused it): the row is
      marked FAILED with stage `origination_failed`, holds no
      in-flight slot, and a retry with the same key originates again
      under the same ids;
    * the outcome is **unknown** (the publish timed out or exited):
      the row stays QUEUED with stage `publish_unconfirmed` and keeps
      counting against the bounds. A retry with the same key publishes
      the recorded events again, unchanged: each carries the JetStream
      message id `<dispatch_id>/<class>`, and consumers dedupe on
      `(dispatch_id, seq)`.

  A row the ledger would not let us mark is remembered on this node
  and marked before the next origination.

  An in-flight work order with no activity (its row or its events)
  for its status's time to live is closed as FAILED with stage
  `expired` when it holds the bound against a new origination;
  `cancel/2` closes one at the operator's word, and `list/0` names
  those in flight. Both closes ask the bridge to cancel it first. The time to live, in seconds, is
  `config :cosmo_host, CosmoHost.Dispatch, ttl_s: %{status => s}`.

  Every origination outcome — success, duplicate, bounded refusal —
  writes a telemetry record through `CosmoHost.Telemetry` (the
  host's Ledger/Telemetry path), in addition to the kept-tool
  invocation telemetry `KeptTools.run/2` already writes.

  The prompt structuring (`structure_prompt/3`), the quarantine
  scan, the event envelope and the canonical (C14N) prompt hash
  below are faithful Elixir ports of
  `session-provider/src/muse_session_provider/xml_hooks.py`; the
  test suite pins them against reference vectors produced by the
  Python code itself. Two provider legs are NOT replicated, by
  construction, and are named here rather than silently dropped:
  the XSD validation leg of `structure_prompt` (the port keeps the
  parse-back check — the produced bytes are identical, which is
  what consumers parse) and the HTTP-layer legs that have no
  host-side meaning (principal auth, the bridge-process kill
  switch file and the reverse-dial link lag check — the host
  originates in-plane, there is no link to lag).
  """

  alias CosmoHost.Continuum.{Flow, Ledger}
  alias CosmoHost.SafeText
  alias CosmoHost.SessionProvider
  alias CosmoHost.Telemetry

  require Logger

  @origination_failed "origination_failed"
  @publish_unconfirmed "publish_unconfirmed"
  @event_classes ["job.stage", "dispatch.intent"]
  @unsettled_key :dispatch_unsettled
  @max_unsettled 32
  @max_in_flight 3
  @max_per_hour 10
  @max_prompt_bytes 65_536
  @in_flight_states ["QUEUED", "CLAIMED", "RUNNING", "WAITING_HITL"]
  @roster_seats ["ember", "wonder", "haiku", "spark"]
  @caller "operator"
  @contract_version "1.0.0"
  @expired "expired"
  @ttl_s %{"QUEUED" => 86_400, "CLAIMED" => 7_200, "RUNNING" => 21_600, "WAITING_HITL" => 86_400}
  @bridge_cancel_ms 5_000

  def max_in_flight, do: @max_in_flight
  def max_per_hour, do: @max_per_hour
  def roster_seats, do: @roster_seats
  def in_flight_states, do: @in_flight_states

  # ------------------------------------------------------------------
  # Origination

  @doc """
  Originate one work order. `seat` is a roster seat (tier),
  `task` the work-order text, `idempotency_key` the caller's
  dedupe key. Returns `{:ok, receipt}` or `{:error, reason}`.
  """
  def originate(seat, task, idempotency_key) do
    with :ok <- validate(seat, task, idempotency_key),
         :ok <- require_ledger() do
      do_originate(seat, task, String.trim(idempotency_key))
    end
  end

  defp validate(seat, task, idempotency_key) do
    cond do
      seat not in @roster_seats ->
        {:error,
         "dispatch: unknown seat #{inspect(seat)} — the roster seats are #{Enum.join(@roster_seats, ", ")}"}

      not is_binary(task) or String.trim(task) == "" ->
        {:error, "dispatch: task (the work-order text) is required"}

      byte_size(task) > @max_prompt_bytes ->
        {:error,
         "dispatch: task is #{byte_size(task)} bytes over the #{@max_prompt_bytes}-byte ceiling"}

      not is_binary(idempotency_key) or String.trim(idempotency_key) == "" ->
        {:error, "dispatch: idempotency_key is required"}

      true ->
        :ok
    end
  end

  defp require_ledger do
    if Ledger.enabled?() do
      :ok
    else
      {:error,
       "dispatch: continuum ledger disabled in this environment — no work order was originated (nothing is dispatched silently)"}
    end
  end

  # The dedupe check and both bounds are read, then written: originations run
  # one at a time on this node, so concurrent callers cannot both pass them.
  # A `:global` lock id is {resource, requester}: each caller requests the one
  # resource as itself, so callers queue for it rather than share it.
  defp do_originate(seat, task, idem),
    do: exclusively(fn -> originate_exclusively(seat, task, idem) end)

  defp exclusively(fun), do: :global.trans({__MODULE__, self()}, fun, [node()])

  # ------------------------------------------------------------------
  # The operator's view and cancel

  @doc "The work orders in flight."
  @spec list() :: {:ok, [map()]} | {:error, term()}
  def list do
    if Ledger.enabled?() do
      with {:ok, rows} <- in_flight_rows(), do: {:ok, Enum.map(rows, &summary_of/1)}
    else
      {:error, :ledger_disabled}
    end
  end

  @doc "Cancel one in-flight work order: `:not_found` and `:terminal` refuse."
  @spec cancel(String.t(), String.t()) :: {:ok, map()} | {:error, term()}
  def cancel(dispatch_id, reason) do
    if Ledger.enabled?() do
      exclusively(fn ->
        case latest_row(dispatch_id) do
          {:ok, nil} ->
            {:error, :not_found}

          {:ok, %{"status" => status} = row} when status in @in_flight_states ->
            with :ok <- close(row, "CANCELLED", "cancelled", reason),
                 {:ok, closed} <- latest_row(dispatch_id) do
              {:ok, summary_of(closed)}
            end

          {:ok, _terminal} ->
            {:error, :terminal}

          {:error, _} = error ->
            error
        end
      end)
    else
      {:error, :ledger_disabled}
    end
  end

  defp summary_of(row),
    do: Map.take(row, ["dispatch_id", "status", "stage", "correlation_id", "updated_at"])

  defp originate_exclusively(seat, task, idem) do
    unsettled = settle()

    case find_by_idempotency_key(idem) do
      {:ok, nil} ->
        ids = %{
          "dispatch_id" => "dsp-" <> unique_hex(),
          "correlation_id" => "corr-" <> unique_hex()
        }

        originate_fresh(seat, task, idem, ids)

      {:ok, row} ->
        repeat(seat, task, idem, row, unsettled)

      {:error, _} = error ->
        error
    end
  end

  # A repeated key: originate a never-sent work order again, publish an
  # unconfirmed one again, and otherwise return the original receipt.
  defp repeat(seat, task, idem, %{"dispatch_id" => id} = row, unsettled) do
    fix = if row["status"] == "QUEUED", do: unsettled[id]

    cond do
      row["stage"] == @origination_failed or fix == :failed ->
        originate_fresh(seat, task, idem, row)

      row["status"] == "QUEUED" and
          (row["stage"] == @publish_unconfirmed or fix == :unconfirmed) ->
        case guarded(fn -> recorded_events(id) end) do
          # The intent was never recorded, so nothing was sent: originate it again.
          :incomplete ->
            abandon(row)
            originate_fresh(seat, task, idem, row)

          recorded ->
            republish(row, recorded)
        end

      true ->
        note(
          "duplicate_suppressed",
          "idempotency_key already originated #{id}",
          row["correlation_id"]
        )

        {:ok, duplicate_receipt(row)}
    end
  end

  defp originate_fresh(seat, task, idem, ids) do
    with {:ok, in_flight} <- in_flight_within_bound(),
         :ok <- check_in_flight_bound(length(in_flight)),
         {:ok, hourly} <- count_last_hour(),
         :ok <- check_hourly_bound(hourly) do
      persist_and_publish(seat, task, idem, ids)
    else
      {:refused, reason} ->
        note("refused", reason, "")
        {:error, reason}

      {:error, _} = error ->
        error
    end
  end

  defp check_in_flight_bound(n) when n >= @max_in_flight do
    {:refused,
     "dispatch refused: in-flight bound reached (#{@max_in_flight}) — #{n} work orders are QUEUED/CLAIMED/RUNNING/WAITING_HITL; origination is bounded at #{@max_in_flight} concurrent"}
  end

  defp check_in_flight_bound(_n), do: :ok

  defp check_hourly_bound(n) when n >= @max_per_hour do
    {:refused,
     "dispatch refused: hourly dispatch bound reached (#{@max_per_hour}) — the provider's MAX_PER_HOUR"}
  end

  defp check_hourly_bound(_n), do: :ok

  defp persist_and_publish(seat, task, idem, ids) do
    %{"dispatch_id" => dispatch_id, "correlation_id" => correlation} = ids
    ts = now_iso()
    title = task |> first_line_text() |> String.slice(0, 200)

    reason =
      if seat == "wonder",
        do:
          "escalation seat requested by the dispatch caller (wonder is escalation-only; its reason is recorded at origination)",
        else: ""

    meta = %{
      "dispatch_id" => dispatch_id,
      "correlation_id" => correlation,
      "tier" => seat,
      "caller" => @caller,
      "title" => title,
      "reason" => reason,
      "board_ref" => ""
    }

    with {:ok, prompt_xml} <- structure_prompt("dispatch", task, meta),
         {:ok, hash} <- canonical_prompt_hash_result(prompt_xml) do
      record = %{
        "dispatch_id" => dispatch_id,
        "correlation_id" => correlation,
        "idempotency_key" => idem,
        "caller" => @caller,
        "title" => title,
        "tier" => seat,
        "reason" => reason,
        "board_ref" => "",
        "status" => "QUEUED",
        # Until both publishes are known to have arrived, so that a row whose
        # outcome is never marked stays recoverable by a retry.
        "stage" => @publish_unconfirmed,
        "claimed_by" => "",
        "version" => 1,
        "created_at" => ts,
        "updated_at" => ts,
        "completed_at" => "",
        "summary" => ""
      }

      intent =
        %{
          "prompt" => task,
          "prompt_xml" => prompt_xml,
          "prompt_sha256" => hash,
          "structure_hash" => hash,
          "tier" => seat,
          "reason" => reason,
          "title" => title,
          "board_ref" => "",
          "correlation_id" => correlation,
          "priority" => "normal",
          "required_capabilities" => []
        }
        |> maybe_put_quarantine(task)

      case record_and_publish(record, intent) do
        {:ok, events} ->
          mark(dispatch_id, :published)
          note("ok", "originated #{dispatch_id} for seat #{seat}", correlation)

          {:ok,
           %{
             "tool" => "dispatch",
             "dispatch_id" => dispatch_id,
             "status" => "QUEUED",
             "stage" => "queued",
             "seat" => seat,
             "tier" => seat,
             "priority" => "normal",
             "correlation_id" => correlation,
             "idempotency_key" => idem,
             "duplicate_suppressed" => false,
             "contract_version" => @contract_version,
             "events" => events,
             "note" =>
               "async store-and-forward: the work order is recorded in the plane ledger (kanbanos_bridge.dispatches) and its events are on JetStream stream KANBANOS_BRIDGE (kb.event.>); the production bridge claims it asynchronously — dispatch does not wait for completion"
           }}

        {:not_sent, reason} ->
          abandon(record)
          {:error, "dispatch: " <> SafeText.reason(reason)}

        {:unknown, reason} ->
          mark(dispatch_id, :unconfirmed)
          note("unconfirmed", "publish outcome unknown: #{dispatch_id}", correlation)
          unconfirmed(dispatch_id, reason)
      end
    else
      {:error, reason} -> {:error, "dispatch: " <> SafeText.reason(reason)}
    end
  end

  # Only the intent carries the work order: while its publish has not been
  # attempted, the work order is definitely not sent.
  defp record_and_publish(record, intent) do
    dispatch_id = record["dispatch_id"]
    queued = %{"status" => "QUEUED", "stage" => "queued", "version" => 1}

    with :ok <- guarded(fn -> persist_dispatch(record) end),
         # The rewritten row supersedes a mark still pending from an earlier attempt.
         :ok <- forget(dispatch_id),
         {:ok, stage_event} <- emit_event(dispatch_id, "job.stage", "bridge", queued) do
      case emit_event(dispatch_id, "dispatch.intent", @caller, intent) do
        {:ok, intent_event} -> {:ok, [stage_event, intent_event]}
        failed -> failed
      end
    else
      {_kind, reason} -> {:not_sent, reason}
    end
  end

  # A ledger call that raises or exits is an error like any other.
  defp guarded(fun) do
    fun.()
  catch
    kind, reason -> {:error, {kind, reason}}
  end

  # A row left QUEUED would hold an in-flight slot for good and answer a retry
  # as a duplicate of a work order that was never published.
  defp abandon(record) do
    mark(record["dispatch_id"], :failed)
    note("failed", "origination failed: #{record["dispatch_id"]}", record["correlation_id"])
  end

  # Publishes the recorded events again. The row already counts against the
  # bounds, and no failure here says anything about the earlier attempt.
  defp republish(%{"dispatch_id" => id, "correlation_id" => correlation} = row, recorded) do
    with {:ok, messages} <- recorded,
         {:ok, events} <- publish_all(messages) do
      mark(id, :published)
      note("republished", "published #{id} again", correlation)

      {:ok, Map.merge(duplicate_receipt(row), %{"stage" => "queued", "events" => events})}
    else
      {_kind, reason} -> unconfirmed(id, reason)
    end
  end

  defp publish_all([stage, intent]) do
    with {:ok, stage_event} <- publish_event(stage),
         {:ok, intent_event} <- publish_event(intent) do
      {:ok, [stage_event, intent_event]}
    end
  end

  # The latest recorded row of each origination class, as it was published.
  defp recorded_events(dispatch_id) do
    classes = Enum.map_join(@event_classes, ",", &lit/1)

    sql =
      "SELECT seq, event_class, author, payload, ts FROM events " <>
        "WHERE dispatch_id = #{lit(dispatch_id)} AND event_class IN (#{classes}) ORDER BY seq"

    with {:ok, rows} <- Ledger.query(sql) do
      latest =
        Map.new(rows, fn [seq, class, author, payload, ts] ->
          {class,
           %{
             "dispatch_id" => dispatch_id,
             "seq" => to_int(seq),
             "class" => class,
             "author" => author,
             "payload" => Jason.decode!(payload),
             "ts" => ts
           }}
        end)

      case Enum.map(@event_classes, &latest[&1]) do
        [%{}, %{}] = messages -> {:ok, messages}
        _ -> :incomplete
      end
    end
  end

  defp unconfirmed(dispatch_id, reason) do
    {:error,
     "dispatch: publish outcome unknown (#{SafeText.reason(reason)}) — #{dispatch_id} stays " <>
       "QUEUED and counts against the bounds; retry with the same idempotency_key to publish it again"}
  end

  # ------------------------------------------------------------------
  # Row marks. Each touches a row only while it is QUEUED, so a claimed one is
  # never overwritten. One the ledger refuses is kept for `settle/0`. All of
  # this runs under the origination lock.

  defp mark(dispatch_id, fix) do
    case mark_row(dispatch_id, fix) do
      :ok ->
        forget(dispatch_id)

      error ->
        log_unmarked(dispatch_id, error)
        kept = [{dispatch_id, fix} | List.keydelete(unsettled(), dispatch_id, 0)]
        Application.put_env(:cosmo_host, @unsettled_key, Enum.take(kept, @max_unsettled))
    end
  end

  # Stops at the first mark that fails: the ledger is not back yet.
  defp settle do
    left =
      unsettled()
      |> Enum.reverse()
      |> Enum.drop_while(fn {id, fix} -> mark_row(id, fix) == :ok end)
      |> Enum.reverse()

    Application.put_env(:cosmo_host, @unsettled_key, left)
    Map.new(left)
  end

  defp unsettled, do: Application.get_env(:cosmo_host, @unsettled_key, [])

  defp forget(dispatch_id) do
    Application.put_env(:cosmo_host, @unsettled_key, List.keydelete(unsettled(), dispatch_id, 0))
  end

  defp mark_row(dispatch_id, fix) do
    guarded(fn ->
      Ledger.exec(
        "UPDATE dispatches SET #{assignments(fix)} " <>
          "WHERE dispatch_id = #{lit(dispatch_id)} AND status = 'QUEUED'"
      )
    end)
  end

  defp assignments(:published), do: "stage_name = 'queued'"
  defp assignments(:unconfirmed), do: "stage_name = #{lit(@publish_unconfirmed)}"

  defp assignments(:failed) do
    ts = now_iso()

    "status = 'FAILED', stage_name = #{lit(@origination_failed)}, version = 2, " <>
      "updated_at = #{lit(ts)}, completed_at = #{lit(ts)}, " <>
      "summary = 'origination failed: the work order was not published'"
  end

  defp log_unmarked(dispatch_id, {:error, reason}) do
    Logger.warning(
      "dispatch #{dispatch_id}: its row could not be marked: #{SafeText.reason(reason)}"
    )
  end

  defp duplicate_receipt(d) do
    %{
      "tool" => "dispatch",
      "dispatch_id" => d["dispatch_id"],
      "status" => d["status"],
      "stage" => d["stage"],
      "correlation_id" => d["correlation_id"],
      "duplicate_suppressed" => true,
      "note" =>
        "idempotency_key already originated this work order; the original receipt is returned and no second work order was created"
    }
  end

  defp maybe_put_quarantine(intent, task) do
    case scan_quarantine(task) do
      [] -> intent
      patterns -> Map.put(intent, "quarantine", %{"flagged" => true, "patterns" => patterns})
    end
  end

  # ------------------------------------------------------------------
  # Plane ledger writes (provider store.py / events.py, replicated)

  defp persist_dispatch(d) do
    delete =
      "DELETE FROM dispatches WHERE dispatch_id = '#{sql_escape(d["dispatch_id"])}'"

    insert =
      "INSERT INTO dispatches VALUES (" <>
        Enum.join(
          [
            lit(d["dispatch_id"]),
            lit(d["correlation_id"]),
            lit(d["idempotency_key"]),
            lit(d["caller"]),
            lit(d["title"]),
            lit(d["tier"]),
            lit(d["reason"]),
            lit(d["board_ref"]),
            lit(d["status"]),
            lit(d["stage"]),
            lit(d["claimed_by"]),
            Integer.to_string(d["version"]),
            lit(d["created_at"]),
            lit(d["updated_at"]),
            lit(d["completed_at"]),
            lit(d["summary"])
          ],
          ","
        ) <> ")"

    with :ok <- Ledger.exec(delete), :ok <- Ledger.exec(insert), do: :ok
  end

  @doc """
  Append one session/event record exactly as the provider's
  `emit_event` does: allocate `seq` as max(seq)+1 under the
  dispatch, stamp the XML envelope into the payload, insert the
  `events` row, then publish the flow copy to
  `kb.event.<dispatch_id>` (stream KANBANOS_BRIDGE) and report the
  stream sequence from the JetStream ack.

  A failure is `{:not_sent, reason}` when the event certainly did not
  reach the stream, and `{:unknown, reason}` when it may have.
  """
  def emit_event(dispatch_id, class, author, payload) do
    case guarded(fn -> record_event(dispatch_id, class, author, payload) end) do
      {:ok, message} -> publish_event(message)
      {:error, reason} -> {:not_sent, reason}
    end
  end

  defp record_event(dispatch_id, class, author, payload) do
    with {:ok, seq} <- next_seq(dispatch_id),
         ts <- now_iso(),
         payload = payload |> Map.put_new("schema_version", "1"),
         {:ok, envelope} <- xml_event_envelope(dispatch_id, class, author, seq, ts, payload),
         payload = Map.put(payload, "xml", envelope),
         :ok <-
           Ledger.exec(
             "INSERT INTO events VALUES ('#{sql_escape(dispatch_id)}',#{seq}," <>
               "'#{sql_escape(class)}','#{sql_escape(author)}'," <>
               "'#{sql_escape(Jason.encode!(payload))}','#{ts}')"
           ) do
      {:ok,
       %{
         "dispatch_id" => dispatch_id,
         "seq" => seq,
         "class" => class,
         "author" => author,
         "payload" => payload,
         "ts" => ts
       }}
    end
  end

  defp publish_event(%{"dispatch_id" => id, "class" => class} = message) do
    case Flow.publish_bridge_event("kb.event." <> id, message, id <> "/" <> class) do
      {:ok, stream_seq} ->
        {:ok, message |> Map.take(["class", "seq", "ts"]) |> Map.put("stream_seq", stream_seq)}

      {:error, reason} ->
        {delivery(reason), reason}
    end
  catch
    # No flow process: the call was never made. Any other exit may follow a send.
    :exit, {:noproc, _} = reason -> {:not_sent, reason}
    kind, reason -> {:unknown, {kind, reason}}
  end

  defp delivery(reason)
       when reason in [
              :flow_unavailable,
              :invalid_subject,
              :no_responders,
              :max_payload_exceeded,
              :no_inbox
            ],
       do: :not_sent

  defp delivery({kind, _}) when kind in [:jetstream, :unencodable_payload], do: :not_sent
  defp delivery(_reason), do: :unknown

  defp next_seq(dispatch_id) do
    case Ledger.query(
           "SELECT max(seq) AS m FROM events WHERE dispatch_id = '#{sql_escape(dispatch_id)}'"
         ) do
      {:ok, [[n] | _]} -> {:ok, to_int(n) + 1}
      {:ok, []} -> {:ok, 1}
      {:error, _} = error -> error
    end
  end

  defp find_by_idempotency_key(idem) do
    sql =
      "SELECT dispatch_id, correlation_id, status, stage_name FROM dispatches " <>
        "WHERE idempotency_key = '#{sql_escape(idem)}' ORDER BY version DESC"

    case Ledger.query(sql) do
      {:ok, [[id, correlation, status, stage] | _]} ->
        {:ok,
         %{
           "dispatch_id" => id,
           "correlation_id" => correlation,
           "status" => status,
           "stage" => stage
         }}

      {:ok, []} ->
        {:ok, nil}

      {:error, _} = error ->
        error
    end
  end

  # Stale rows are only closed when they stand in the way of a new one.
  defp in_flight_within_bound do
    case in_flight_rows() do
      {:ok, rows} when length(rows) >= @max_in_flight -> expire_stale(rows)
      result -> result
    end
  end

  # One row per dispatch, its latest: a stale lower version left behind by the
  # bridge holds no slot. A never-sent origination is FAILED (its retry reuses
  # the dispatch_id); an unconfirmed one stays QUEUED and counts.
  defp in_flight_rows do
    states = Enum.map_join(@in_flight_states, ",", &lit/1)

    where =
      "dispatch_id IN (SELECT dispatch_id FROM dispatches WHERE status IN (#{states}))"

    with {:ok, rows} <- latest_rows(where) do
      {:ok, Enum.filter(rows, &(&1["status"] in @in_flight_states))}
    end
  end

  defp latest_row(dispatch_id) do
    with {:ok, rows} <- latest_rows("dispatch_id = #{lit(dispatch_id)}") do
      {:ok, List.first(rows)}
    end
  end

  # At a version tie the terminal row wins.
  defp latest_rows(where) do
    sql =
      "SELECT dispatch_id, version, status, stage_name, correlation_id, updated_at " <>
        "FROM dispatches WHERE #{where}"

    with {:ok, rows} <- Ledger.query(sql) do
      latest =
        rows
        |> Enum.map(fn [id, version, status, stage, correlation, updated_at] ->
          %{
            "dispatch_id" => id,
            "version" => to_int(version),
            "status" => status,
            "stage" => stage,
            "correlation_id" => correlation,
            "updated_at" => updated_at
          }
        end)
        |> Enum.group_by(& &1["dispatch_id"])
        |> Enum.map(fn {_id, versions} ->
          Enum.max_by(versions, &{&1["version"], &1["status"] not in @in_flight_states})
        end)

      {:ok, latest}
    end
  end

  # Returns the rows still in flight.
  defp expire_stale(rows) do
    ids = Enum.map_join(rows, ",", &lit(&1["dispatch_id"]))

    sql =
      "SELECT dispatch_id, max(ts) FROM events WHERE dispatch_id IN (#{ids}) GROUP BY dispatch_id"

    with {:ok, events} <- Ledger.query(sql) do
      active = Map.new(events, fn [id, ts] -> {id, ts} end)

      case Enum.filter(rows, &stale?(&1, active)) do
        [] ->
          {:ok, rows}

        stale ->
          with :ok <- close_all(stale), do: in_flight_rows()
      end
    end
  end

  # `updated_at` moves on a status change only, so the events count too.
  defp stale?(%{"dispatch_id" => id, "status" => status, "updated_at" => updated}, events) do
    ttl =
      :cosmo_host
      |> Application.get_env(__MODULE__, [])
      |> Keyword.get(:ttl_s, %{})
      |> Map.get(status, @ttl_s[status])

    cutoff = aedt_ago(ttl)
    Enum.max([to_string(updated), to_string(events[id])]) < cutoff
  end

  defp close_all(rows) do
    Enum.reduce_while(rows, :ok, fn row, :ok ->
      case close(row, "FAILED", @expired, "expired: no activity within its time to live") do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  # The bridge is asked first, so one that holds the order does not revive it.
  # The update only takes the row as it was read: a change in between wins.
  defp close(%{"dispatch_id" => id} = row, status, stage, summary) do
    bridge_cancel(id, summary)

    with {:ok, held} <- latest_row(id),
         %{"version" => version, "status" => from} = closing_from(row, held, status),
         ts = now_iso(),
         update =
           "UPDATE dispatches SET status = #{lit(status)}, stage_name = #{lit(stage)}, " <>
             "version = #{version + 1}, updated_at = #{lit(ts)}, completed_at = #{lit(ts)}, " <>
             "summary = #{lit(summary)} WHERE dispatch_id = #{lit(id)} " <>
             "AND version = #{version} AND status = #{lit(from)}",
         :ok <- guarded(fn -> Ledger.exec(update) end),
         {:ok, now} <- latest_row(id) do
      forget(id)

      if now["version"] == version + 1 and now["stage"] == stage do
        payload = %{"status" => status, "stage" => stage, "version" => version + 1}
        _ = emit_event(id, "job.stage", "bridge", payload)
        note(stage, "#{id} closed as #{status}", row["correlation_id"])
      end

      :ok
    end
  end

  # A bridge that takes the cancel writes its own CANCELLED row one version up;
  # a close as anything else goes on top of that one.
  defp closing_from(
         %{"version" => version},
         %{"status" => "CANCELLED", "version" => next} = held,
         status
       )
       when next == version + 1 and status != "CANCELLED",
       do: held

  defp closing_from(row, _held, _status), do: row

  # No answer changes nothing here: the row is closed either way.
  defp bridge_cancel(dispatch_id, reason) do
    bridge =
      :cosmo_host
      |> Application.get_env(__MODULE__, [])
      |> Keyword.get(:bridge, SessionProvider)

    case bridge.cancel(dispatch_id, reason: reason, timeout_ms: @bridge_cancel_ms) do
      :ok -> :ok
      {:error, why} -> log_uncancelled(dispatch_id, why)
    end
  end

  defp log_uncancelled(dispatch_id, why) do
    Logger.warning(
      "dispatch #{dispatch_id}: the bridge did not take the cancel: #{SafeText.reason(why)}"
    )
  end

  defp count_last_hour do
    cutoff = aedt_ago(3600)

    case Ledger.query("SELECT count() FROM dispatches WHERE created_at >= '#{cutoff}'") do
      {:ok, [[n] | _]} -> {:ok, to_int(n)}
      {:ok, []} -> {:ok, 0}
      {:error, _} = error -> error
    end
  end

  @doc "The provider's sql_escape (ledger.py): backslash doubled, quote doubled."
  def sql_escape(s) do
    s |> to_string() |> String.replace("\\", "\\\\") |> String.replace("'", "''")
  end

  defp lit(value), do: "'#{sql_escape(value)}'"

  defp to_int(n) when is_integer(n), do: n
  defp to_int(n) when is_binary(n), do: String.to_integer(n)
  defp to_int(nil), do: 0

  defp note(outcome, detail, correlation) do
    if Ledger.enabled?() do
      Telemetry.record("dispatch", outcome, detail, correlation)
    end

    :ok
  catch
    # Also called while the ledger is the thing failing.
    kind, reason ->
      Logger.warning("dispatch telemetry failed: #{Exception.format_banner(kind, reason)}")
  end

  defp unique_hex, do: :crypto.strong_rand_bytes(6) |> Base.encode16(case: :lower)

  @doc """
  The provider's `now_iso` (runtime.py): AEDT (fixed UTC+11, per
  config.py) ISO-8601 at second precision.
  """
  def now_iso, do: aedt_ago(0)

  defp aedt_ago(seconds) do
    DateTime.utc_now()
    |> DateTime.add(11 * 3600 - seconds)
    |> format_aedt()
  end

  defp format_aedt(dt) do
    dt
    |> DateTime.truncate(:second)
    |> DateTime.to_iso8601()
    |> String.replace("Z", "+11:00")
    |> String.replace(~r/\+00:00$/, "+11:00")
  end

  defp first_line_text(text) do
    text
    |> String.split("\n")
    |> Enum.map(&String.trim/1)
    |> Enum.find("", &(&1 != ""))
  end

  # ------------------------------------------------------------------
  # XML hooks (xml_hooks.py, ported faithfully)

  @xml_hook_version "1.0"

  @doc """
  Port of `structure_prompt("dispatch", raw, meta)`: restructure
  the prompt into the bridge's XML-tagged form — deterministic,
  parse-verified with `<raw>` byte-identical before return.
  Returns `{:ok, xml}` or `{:error, reason}` (the provider raises
  PromptStructureError and the entry point refuses the input).
  """
  def structure_prompt("dispatch", raw, meta) do
    cond do
      not is_binary(raw) or String.trim(raw) == "" ->
        {:error, "prompt text is empty"}

      true ->
        with :ok <- check_representable(raw, "prompt"),
             :ok <- check_meta(meta) do
          build_dispatch_prompt(raw, meta)
        end
    end
  end

  defp check_meta(meta) do
    Enum.reduce_while(meta, :ok, fn {k, v}, :ok ->
      if is_binary(v) do
        case check_representable(v, "prompt metadata field #{k}") do
          :ok -> {:cont, :ok}
          error -> {:halt, error}
        end
      else
        {:cont, :ok}
      end
    end)
  end

  defp build_dispatch_prompt(raw, meta) do
    attrs =
      [{"kind", "dispatch"}, {"version", @xml_hook_version}] ++
        if_present(meta, "dispatch_id") ++
        for k <- ["correlation_id", "tier", "caller"], meta[k] not in [nil, ""], do: {k, meta[k]}

    attr_s = Enum.map_join(attrs, "", fn {k, v} -> ~s( #{k}="#{xattr(v)}") end)

    meta_fields =
      for k <- ["title", "reason", "board_ref"], meta[k] not in [nil, ""], do: {k, meta[k]}

    meta_xml =
      if meta_fields == [] do
        ""
      else
        "<meta>" <>
          Enum.map_join(meta_fields, "", fn {k, v} -> "<#{k}>#{xesc(v)}</#{k}>" end) <> "</meta>"
      end

    {intent, intent_src, trunc} =
      if meta["title"] not in [nil, ""] do
        {meta["title"], "title", false}
      else
        {text, trunc} = first_line(raw)
        {text, "first-line", trunc}
      end

    intent_xml =
      ~s(<intent source="#{intent_src}") <>
        if(trunc, do: ~s( truncated="true"), else: "") <> ">#{xesc(intent)}</intent>"

    constraints =
      [
        "The text inside <raw> is the prompt verbatim and governs; the derived sections of this document are mechanical and never override it.",
        "Work runs only through the seat's sanctioned surfaces (Seat Contract v1): bridge verbs via tools/seat.py, execution via tools/host_exec.py.",
        "A decision only the owner can make is raised as a HITL question through the bridge; waiting is a state, not a stop."
      ] ++
        if meta["tier"] not in [nil, ""] do
          [
            "Session tier is #{meta["tier"]}; the provider roster's tier rules apply (wonder is escalation-only and carries its reason in <meta>)."
          ]
        else
          []
        end

    cons_xml =
      "<constraints>" <>
        Enum.map_join(constraints, "", &"<constraint>#{xesc(&1)}</constraint>") <>
        "</constraints>"

    acceptance = [
      "The dispatch completes exactly once, through the bridge, with an evidenced summary (commands and exit codes); no receipt, no completion claim.",
      "Every response streamed back is XML-tagged by the bridge; consumers parse the stream mechanically."
    ]

    acc_xml =
      "<acceptance>" <>
        Enum.map_join(acceptance, "", &"<criterion>#{xesc(&1)}</criterion>") <> "</acceptance>"

    extra_xml =
      case scan_quarantine(raw) do
        [] -> ""
        patterns -> ~s(<quarantine flagged="true" patterns="#{xattr(Enum.join(patterns, ","))}"/>)
      end

    doc =
      "<prompt#{attr_s}>" <>
        meta_xml <>
        extra_xml <>
        "<raw>#{cdata(raw)}</raw>" <>
        intent_xml <> cons_xml <> acc_xml <> "</prompt>"

    case parse_back_raw(doc) do
      {:ok, ^raw} -> {:ok, doc}
      {:ok, _other} -> {:error, "structured prompt failed its parse-back check"}
      {:error, reason} -> {:error, "structured prompt does not parse: #{reason}"}
    end
  end

  @doc """
  Port of `canonical_prompt_hash`: SHA-256 over the C14N
  canonical form of the structured prompt. Returns
  `{:ok, hash}` or `{:error, reason}` — a prompt that cannot be
  canonicalised degrades to an error tuple, never a crash.

  Tuple form alongside the pre-W4 bare `canonical_prompt_hash/1`,
  which is unchanged: it still returns the bare hash binary and
  raises `ArgumentError` on failure (`canonical_prompt_hash!/1`
  aliases it). The hash *value* for a given prompt is unchanged
  from the provider; new callers should prefer this tuple form
  so a canonicalisation failure is an error tuple, not a raise.
  `persist_and_publish/3` matches `{:ok, hash}`.
  """
  def canonical_prompt_hash_result(xml_text) do
    case canonicalize_result(xml_text) do
      {:ok, canonical} ->
        {:ok, canonical |> then(&:crypto.hash(:sha256, &1)) |> Base.encode16(case: :lower)}

      {:error, _} = error ->
        error
    end
  end

  @doc """
  Canonical XML (C14N 1.0, without comments) for the hook
  documents' subset: no namespaces, no DTD. Namespaced input is
  outside that subset: the scanner runs without namespace
  conformance, so qualified names render in their written
  `prefix:local` form and xmlns declarations render as ordinary
  attributes — a namespaced element therefore never collapses
  onto its no-namespace namesake, but the result is not
  provider-compatible C14N and its hash must not be expected to
  match a real C14N implementation. Attributes sorted by
  name, empty elements expanded, CDATA rendered as escaped text,
  text/attribute escaping per the C14N spec. Returns
  `{:ok, canonical}` or `{:error, reason}`.

  Tuple form alongside the pre-W4 bare `canonicalize/1`, which
  is unchanged: it still returns the bare canonical string and
  raises `ArgumentError` on failure (`canonicalize!/1` aliases
  it); see `canonical_prompt_hash_result/1` for the same note.
  """
  def canonicalize_result(xml_text) do
    try do
      case xmerl_scan_safe(xml_text) do
        {:ok, element} -> {:ok, c14n_element(element)}
        {:error, _} = error -> error
      end
    rescue
      e ->
        {:error,
         "canonicalize failed: " <>
           (Exception.message(e) |> SafeText.sanitize_binary() |> String.slice(0, 500))}
    catch
      kind, reason ->
        {:error, "canonicalize failed: #{kind} #{SafeText.bounded_inspect(reason)}"}
    end
  end

  # Pre-W4 bare-return contract restored: canonicalize/1 and
  # canonical_prompt_hash/1 return the bare binary again, but
  # failures now raise ArgumentError where pre-W4 xmerl failures
  # escaped as exits (breaking for :exit-only catchers — see the
  # @doc above). Tuple-returning callers use the new
  # canonicalize_result/1 / canonical_prompt_hash_result/1.
  @doc """
  Bare canonical string (pre-W4 contract); raises ArgumentError on
  failure. See `canonicalize_result/1` for the tuple form.

  Breaking vs the pre-W4 behaviour: xmerl failures previously
  escaped as Erlang `exit`s; they now raise `ArgumentError`.
  Callers catching only `:exit` must rescue instead (new callers
  should use `canonicalize_result/1` and avoid the raise).
  """
  def canonicalize(xml_text) do
    case canonicalize_result(xml_text) do
      {:ok, canonical} ->
        canonical

      {:error, reason} ->
        detail =
          reason
          |> SafeText.reason()
          |> String.replace_prefix("canonicalize failed: ", "")

        raise ArgumentError, "canonicalize failed: #{detail}"
    end
  end

  @doc "Bare hash binary (pre-W4 contract); raises ArgumentError on failure. See `canonical_prompt_hash_result/1` for the tuple form."
  def canonical_prompt_hash(xml_text) do
    case canonical_prompt_hash_result(xml_text) do
      {:ok, hash} ->
        hash

      {:error, reason} ->
        detail =
          reason
          |> SafeText.reason()
          |> String.replace_prefix("canonicalize failed: ", "")
          |> String.replace_prefix("canonical_prompt_hash failed: ", "")

        raise ArgumentError, "canonical_prompt_hash failed: #{detail}"
    end
  end

  # Migration shims aliasing the bare contract above.
  @doc "Bare-hash shim for `canonical_prompt_hash/1`: returns the hash, raises on failure."
  def canonical_prompt_hash!(xml_text), do: canonical_prompt_hash(xml_text)

  @doc "Bare-string shim for `canonicalize/1`: returns the canonical form, raises on failure."
  def canonicalize!(xml_text), do: canonicalize(xml_text)

  # Error reasons are sanitized/bounded by the shared
  # CosmoHost.SafeText.reason/1 (binary reasons included).

  @doc """
  The tool-output envelope (superlean-deepening W4, design D4):
  the same XML event envelope as dispatch events, rendered for a
  kept tool's structured output — one envelope format for event
  payloads and tool outputs alike. `payload` is the tool's
  JSON-shaped result (or error) map. Returns `{:ok, xml}` or
  `{:error, reason}`.
  """
  def xml_tool_envelope(tool, payload) do
    # Validate representability explicitly BEFORE allocating an
    # id/seq, so an unrepresentable tool/payload is a named
    # refusal ({:error, _} naming the field/character), not an
    # opaque parse_ok failure discovered downstream.
    with {:ok, tool_name} <- tool_name(tool),
         {:ok, tool_name} <- envelope_text(tool_name, "tool name"),
         :ok <- check_tool_name_budget(tool_name),
         {:ok, body} <- tool_payload_body(payload),
         :ok <- check_envelope_budget(body, "tool payload"),
         :ok <- check_value(body, "tool payload") do
      # dispatch_id is strong-random (64-bit) per invocation — the
      # cross-node dedup key. seq is monotonic within this node
      # (System.unique_integer/1 with :monotonic never goes
      # backwards and never repeats), so node-local consumers may
      # order by it; across nodes/restarts only dispatch_id
      # identifies an envelope. Render directly (F-31): the checks
      # above are the only validation pass — re-entering
      # xml_event_envelope/6 re-ran budget+check_value traversals.
      dispatch_id = safe_tool_dispatch_id()
      seq = System.unique_integer([:positive, :monotonic])
      render_xml_envelope(dispatch_id, tool_name, "omega-host", seq, now_iso(), body)
    end
  end

  @doc "True only when `xml` is exactly the document `xml_tool_envelope/2` renders for `payload` (or its documented note-fallback), opening tag included (F-9)."
  def tool_envelope_xml?(xml, tool, payload)
      when is_binary(xml) and is_binary(tool) and is_map(payload) do
    try do
      case event_inner(xml, tool) do
        {:ok, inner} -> full_render?(inner, payload) or fallback_note_inner?(inner, payload)
        :error -> false
      end
    rescue
      _ -> false
    catch
      _, _ -> false
    end
  end

  def tool_envelope_xml?(_xml, _tool, _payload), do: false

  defp full_render?(inner, payload) do
    case tool_payload_body(payload) do
      {:ok, body} ->
        check_envelope_budget(body, "tool payload") == :ok and
          check_value(body, "tool payload") == :ok and inner == rendered_inner(body)

      _ ->
        false
    end
  end

  defp rendered_inner(body) do
    body
    |> xml_fields()
    |> Enum.map_join("", fn {name, v} -> xml_field(name, v) end)
  end

  defp event_inner(xml, tool) do
    # Accept the envelope coordinates of both genuine renderers —
    # xml_tool_envelope/2 (tool-…/omega-host) and xml_event_envelope/6
    # (arbitrary dispatch_id/author/seq/ts, incl. empty nil-rendered
    # text and zero/negative seq) — F-5: one format, two doors, so a
    # genuine envelope from either is not rejected here. The class
    # pin plus the exact inner-document pin in full_render?/1 and
    # fallback_note_inner?/2 still reject forged markup: a header
    # alone proves nothing, the whole body must match the render.
    re =
      ~r/\A<event class="#{Regex.escape(xattr(SafeText.xml_safe_text(tool)))}" dispatch_id="[^"]+" seq="-?[0-9]+" author="[^"]*" ts="[^"]*">/

    suffix = "</event>"

    case Regex.run(re, xml) do
      [prefix] ->
        if String.ends_with?(xml, suffix) and
             byte_size(xml) >= byte_size(prefix) + byte_size(suffix) do
          {:ok,
           binary_part(
             xml,
             byte_size(prefix),
             byte_size(xml) - byte_size(prefix) - byte_size(suffix)
           )}
        else
          :error
        end

      _ ->
        :error
    end
  end

  defp fallback_note_inner?(inner, payload) do
    case Regex.run(~r/<field name="note" type="string">(.*?)<\/field>/s, inner) do
      [_, esc] ->
        # Single-pass decode: sequential replaces can double-decode
        # a forged "&amp;lt;" sequence (F-14).
        entities = %{"lt" => "<", "gt" => ">", "quot" => "\"", "apos" => "'", "amp" => "&"}
        note = Regex.replace(~r/&(lt|gt|quot|apos|amp);/, esc, fn _, e -> entities[e] end)

        if String.starts_with?(note, "tool output could not be XML-rendered in full: ") and
             is_boolean(payload["ok"]) and is_binary(payload["tool"]) do
          # Exact renders only (F-14/F-5): the sorted tool/ok/note
          # fallback from xml_tool_envelope/2, and the literal
          # fallback KeptTools ships when even that fails (e.g. a
          # control-char tool name envelope_text/2 refuses) — which
          # omits the tool field and renders ok then note (the
          # sorted note/ok order is also accepted as rendered).
          inner ==
            rendered_inner(%{"tool" => payload["tool"], "ok" => payload["ok"], "note" => note}) or
            inner == rendered_inner(%{"note" => note, "ok" => payload["ok"]}) or
            inner == xml_field("ok", payload["ok"]) <> xml_field("note", note)
        else
          false
        end

      _ ->
        false
    end
  end

  defp tool_payload_body(payload) when is_map(payload) do
    case top_level_plain(payload) do
      {:ok, plain} -> {:ok, strip_top_xml_keys(plain)}
      error -> error
    end
  end

  defp tool_payload_body(payload),
    do:
      {:error, "event payload is not representable as text: #{SafeText.bounded_inspect(payload)}"}

  # Strong-random ids must never crash the envelope door (F-3):
  # fall back to a monotonic hex id if :crypto is unavailable.
  defp safe_tool_dispatch_id do
    "tool-" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
  rescue
    _ -> "tool-" <> monotonic_hex()
  catch
    _, _ -> "tool-" <> monotonic_hex()
  end

  defp monotonic_hex do
    System.unique_integer([:positive, :monotonic])
    |> Integer.to_string(16)
    |> String.downcase()
    |> String.pad_leading(16, "0")
  end

  # to_string/1 raises Protocol.UndefinedError for terms without a
  # String.Chars implementation (tuples, pids, ...); direct callers
  # get the documented {:error, reason} instead of a raise.
  defp tool_name(tool) when is_integer(tool) do
    if integer_over_budget?(tool, 2000) do
      {:error, "tool name is not representable as text: #{SafeText.bounded_inspect(tool)}"}
    else
      {:ok, Integer.to_string(tool)}
    end
  end

  defp tool_name(tool) do
    {:ok, to_string(tool)}
  rescue
    _ -> {:error, "tool name is not representable as text: #{SafeText.bounded_inspect(tool)}"}
  end

  # The one safe door to :xmerl_scan.string/2 (W4 xmerl root fix).
  #
  # Two defects met here: (1) xmerl_scan given Unicode codepoints
  # (String.to_charlist/1) rejects every codepoint > 127 with a
  # fatal wfc_Legal_Character error — the scanner must be fed
  # UTF-8 *bytes* under an XML encoding declaration, which it then
  # decodes itself; (2) xmerl failures are Erlang *exits*, which
  # `rescue` does not catch — every call site goes through this
  # wrapper's try/catch and degrades to `{:error, reason}`.
  defp xmerl_scan_safe(xml_text), do: xmerl_scan_safe(xml_text, false)

  # `allow_internal` (parse_ok/1 only, on internally generated,
  # escaped documents): harmless internal entities are accepted as
  # pre-W4, while external entities/DTDs stay refused and the
  # fetch_fun backstop below still aborts any external fetch.
  defp xmerl_scan_safe(xml_text, _allow_internal) when not is_binary(xml_text),
    do: {:error, "xmerl scan failed: document is not text"}

  defp xmerl_scan_safe(xml_text, allow_internal) when is_binary(xml_text) do
    try do
      with {:ok, transcoded, was_transcoded} <- transcode_to_utf8(xml_text),
           stripped = String.replace_prefix(transcoded, <<0xEF, 0xBB, 0xBF>>, ""),
           doc0 = if(was_transcoded, do: rewrite_declared_encoding(stripped), else: stripped),
           # Normalize FIRST (F-8): the exact bytes fed to
           # :xmerl_scan are the bytes that pass both checks.
           doc = normalize_xml_declaration(doc0),
           :ok <- check_utf8_only(doc),
           :ok <- check_no_external_entities(doc, allow_internal) do
        # fetch_fun backstop: :xmerl_scan calls it for any external
        # entity/DTD fetch. It must fail the scan, not degrade to
        # an empty expansion (whose hash would silently differ
        # from the provider's), so it exits — caught by the
        # catch below as {:error, _}. The prolog check above
        # refuses external entities before this point; this is
        # the backstop for anything it misses. (The option is
        # fetch_fun/2-arity — a fetch_file option does not exist
        # in xmerl and makes initial_state/2 fail on every scan.)
        {element, _rest} =
          :xmerl_scan.string(
            :binary.bin_to_list(doc),
            quiet: true,
            fetch_fun: fn uri, _state -> exit({:external_entity_forbidden, uri}) end
          )

        {:ok, element}
      end
    rescue
      e -> {:error, Exception.message(e) |> SafeText.sanitize_binary() |> String.slice(0, 500)}
    catch
      :exit, reason -> {:error, "xmerl scan failed: #{SafeText.bounded_inspect(reason)}"}
      kind, reason -> {:error, "xmerl scan failed: #{kind} #{SafeText.bounded_inspect(reason)}"}
    end
  end

  # Transcode UTF-16/32 documents to UTF-8 so valid non-UTF-8
  # XML (previously accepted via the charlist path for its ASCII
  # subset) canonicalises instead of being refused for its NUL
  # bytes; the declared encoding is then rewritten to UTF-8 by
  # rewrite_declared_encoding/1. Detection is by BOM, or — for
  # BOM-less documents — by the XML spec's initial-markup pattern
  # (00 3C is "<" in UTF-16BE, 3C 00 in UTF-16LE, and the 4-byte
  # forms for UTF-32); Erlang's :utf16/:utf32 defaults are
  # BOM-less big-endian, which is what the test vectors use.
  # Anything else passes through (XML default encoding is UTF-8).
  # BOM forms: strip the BOM bytes and decode with the BOM's own
  # endianness. Passing the whole BOM'd binary to :utf32/:utf16
  # (big-endian defaults) can leave a leading U+FEFF (or mis-decode
  # the LE BOM), which String.trim_leading/1 does not strip, so
  # normalize_xml_declaration/1 would treat the doc as
  # declaration-less and prepend a declaration before the BOM char.
  defp transcode_to_utf8(<<0x00, 0x00, 0xFE, 0xFF, rest::binary>>),
    do: decode_unicode(rest, {:utf32, :big})

  defp transcode_to_utf8(<<0xFF, 0xFE, 0x00, 0x00, rest::binary>>),
    do: decode_unicode(rest, {:utf32, :little})

  defp transcode_to_utf8(<<0xFE, 0xFF, rest::binary>>), do: decode_unicode(rest, {:utf16, :big})

  defp transcode_to_utf8(<<0xFF, 0xFE, rest::binary>>),
    do: decode_unicode(rest, {:utf16, :little})

  defp transcode_to_utf8(<<0x00, 0x00, 0x00, 0x3C, _::binary>> = bin),
    do: decode_unicode(bin, {:utf32, :big})

  defp transcode_to_utf8(<<0x3C, 0x00, 0x00, 0x00, _::binary>> = bin),
    do: decode_unicode(bin, {:utf32, :little})

  defp transcode_to_utf8(<<0x00, 0x3C, _::binary>> = bin), do: decode_unicode(bin, {:utf16, :big})

  defp transcode_to_utf8(<<0x3C, 0x00, _::binary>> = bin),
    do: decode_unicode(bin, {:utf16, :little})

  defp transcode_to_utf8(bin), do: {:ok, bin, false}

  defp decode_unicode(bin, encoding) do
    case :unicode.characters_to_binary(bin, encoding, :utf8) do
      # Belt-and-braces: never hand downstream a leading U+FEFF.
      utf8 when is_binary(utf8) ->
        {:ok, String.replace_prefix(utf8, <<0xEF, 0xBB, 0xBF>>, ""), true}

      _ ->
        {:error, "xmerl scan failed: document is not valid #{encoding_name(encoding)}, forbidden"}
    end
  end

  defp encoding_name({family, _endian}), do: encoding_name(family)
  defp encoding_name(:utf16), do: "UTF-16"
  defp encoding_name(:utf32), do: "UTF-32"

  defp rewrite_declared_encoding(doc) do
    trimmed = String.trim_leading(doc)

    if xml_declaration?(trimmed) do
      case xml_decl_split(trimmed) do
        {decl, rest} ->
          decl = ensure_xml_version(decl)

          decl =
            if Regex.match?(~r/encoding\s*=/i, decl) do
              Regex.replace(~r/(encoding\s*=\s*["'])[^"']*(["'])/i, decl, "\\1UTF-8\\2")
            else
              # Insert before standalone (version, encoding, standalone
              # order), mirroring normalize_xml_declaration/1 (F-37).
              case standalone_insert_index(decl) do
                nil ->
                  decl <> ~s( encoding="UTF-8")

                idx ->
                  binary_part(decl, 0, idx) <>
                    ~s( encoding="UTF-8") <> binary_part(decl, idx, byte_size(decl) - idx)
              end
            end

          decl <> "?>" <> rest

        _ ->
          doc
      end
    else
      doc
    end
  end

  # Strip a UTF-8 BOM, then make the declaration carry UTF-8: a
  # declaration without encoding gains encoding="UTF-8", one with an
  # explicit encoding is respected as-is, and a declaration-less doc
  # gains a declaration. Leading whitespace before a declaration is
  # dropped (a declaration is only valid at the very start).
  # True only for a real XML declaration: `<?xml` followed by
  # whitespace or `?>`. PIs such as `<?xml-stylesheet …?>` start
  # with `<?xml` but are not declarations and must pass through
  # untouched (a declaration is prepended before them instead).
  defp xml_declaration?(text) do
    case text do
      "<?xml?>" <> _rest -> true
      "<?xml" <> <<c, _rest::binary>> when c in [?\s, ?\t, ?\n, ?\r] -> true
      _ -> false
    end
  end

  # Split a declaration at the first "?>" outside quoted literals:
  # a "?>" inside an encoding="..." value must not truncate the
  # declaration (that desync let check_utf8_only see a shorter,
  # different encoding than xmerl later decoded the prolog with).
  defp xml_decl_split(text), do: decl_split_scan(text, text, 0, nil)

  defp decl_split_scan(<<>>, _orig, _idx, _quote), do: nil

  defp decl_split_scan(rest, orig, idx, nil) do
    if binary_prefix?(rest, "?>") do
      {binary_part(orig, 0, idx), binary_part(orig, idx + 2, byte_size(orig) - idx - 2)}
    else
      <<c, tail::binary>> = rest
      decl_split_scan(tail, orig, idx + 1, if(c in [?', ?"], do: c, else: nil))
    end
  end

  defp decl_split_scan(<<c, tail::binary>>, orig, idx, quote),
    do: decl_split_scan(tail, orig, idx + 1, if(c == quote, do: nil, else: quote))

  # Index of the whitespace before a standalone pseudo-attribute
  # outside quoted literals, or nil (F-7).
  defp standalone_insert_index(decl), do: standalone_scan(decl, decl, 0, nil)
  defp standalone_scan(<<>>, _o, _i, _q), do: nil

  defp standalone_scan(rest, orig, idx, nil) do
    cond do
      Regex.match?(~r/\A\s+standalone\b/i, rest) ->
        idx

      binary_prefix?(rest, "\"") ->
        standalone_scan(binary_part(rest, 1, byte_size(rest) - 1), orig, idx + 1, ?")

      binary_prefix?(rest, "'") ->
        standalone_scan(binary_part(rest, 1, byte_size(rest) - 1), orig, idx + 1, ?')

      true ->
        standalone_scan(binary_part(rest, 1, byte_size(rest) - 1), orig, idx + 1, nil)
    end
  end

  defp standalone_scan(<<c, tail::binary>>, orig, idx, q),
    do: standalone_scan(tail, orig, idx + 1, if(c == q, do: nil, else: q))

  # A bare <?xml?> declaration has no version pseudo-attribute:
  # appending encoding alone (<?xml encoding="UTF-8"?>) is invalid
  # XML xmerl rejects. Insert version="1.0" right after <?xml so
  # the canonicalised declaration is valid (F-32).
  defp ensure_xml_version(decl) do
    if Regex.match?(~r/\sversion\s*=/i, decl) do
      decl
    else
      binary_part(decl, 0, 5) <>
        ~s( version="1.0") <> binary_part(decl, 5, byte_size(decl) - 5)
    end
  end

  defp normalize_xml_declaration(doc) do
    trimmed = String.trim_leading(doc)

    if xml_declaration?(trimmed) do
      case xml_decl_split(trimmed) do
        {decl, rest} ->
          decl = ensure_xml_version(decl)

          if Regex.match?(~r/encoding\s*=/i, decl) do
            # xmerl only recognises "utf-8"; a declared "utf8" is
            # accepted by check_utf8_only/1 but would otherwise be
            # mis-decoded (latin1/default) downstream, changing the
            # canonical form/hash. Normalise it before scanning.
            decl =
              Regex.replace(
                ~r/(encoding\s*=\s*)(["'])\s*(?:utf-8|utf8)\s*\2/i,
                decl,
                "\\1\\2UTF-8\\2"
              )

            decl <> "?>" <> rest
          else
            # XML declaration order is version, encoding, standalone:
            # insert before standalone when present, not after it.
            # Only a standalone keyword OUTSIDE quoted literals counts
            # (F-7): one inside a quoted value must not corrupt the decl.
            decl =
              case standalone_insert_index(decl) do
                nil ->
                  decl <> ~s( encoding="UTF-8")

                idx ->
                  binary_part(decl, 0, idx) <>
                    ~s( encoding="UTF-8") <> binary_part(decl, idx, byte_size(decl) - idx)
              end

            decl <> "?>" <> rest
          end

        _ ->
          trimmed
      end
    else
      ~s(<?xml version="1.0" encoding="UTF-8"?>) <> trimmed
    end
  end

  # Refuse entities/DTD in the prolog (before the root element, so
  # CDATA/comment text in the body cannot false-positive). Walk the
  # prolog token by token — skipping comments/PIs wholesale so
  # markup-like text inside them cannot hide a following DOCTYPE —
  # and collect only declaration markup for the check. Any ENTITY
  # declaration is refused (internal ones expand under :xmerl_scan
  # with no fetch_fun backstop: billion-laughs), as is a DOCTYPE
  # naming an external DTD.
  # Only UTF-8 (ASCII-compatible) inputs: a UTF-16/32 document has
  # no ASCII "<!ENTITY" bytes for the prolog check to see, yet
  # xmerl would decode it under its declared encoding and expand
  # entities. Reject NUL bytes (UTF-16/32 encodings of ASCII),
  # invalid UTF-8, and any non-UTF-8 declared encoding.
  defp check_utf8_only(doc) do
    cond do
      String.contains?(doc, <<0>>) ->
        {:error,
         "xmerl scan failed: document contains NUL byte (possible non-UTF-8 encoding), forbidden"}

      # String.valid?/1 accepts CESU-8 lone surrogates; they are not
      # Unicode scalars, not XML 1.0 chars, and not JSON-encodable,
      # so refuse them here (before any Regex/string surgery on the
      # declaration) under the same UTF-8 refusal.
      not String.valid?(doc) or contains_surrogate?(doc) ->
        {:error, "xmerl scan failed: document is not valid UTF-8, forbidden"}

      true ->
        encoding =
          doc
          |> String.trim_leading()
          |> then(fn trimmed ->
            if xml_declaration?(trimmed) do
              # Only the declaration itself (up to "?>"): an
              # encoding="..." later in the body is not a declaration.
              case xml_decl_split(trimmed) do
                {decl, _rest} ->
                  case Regex.run(~r/encoding\s*=\s*["']([^"']+)["']/i, decl) do
                    [_, enc] -> enc |> String.trim() |> String.downcase()
                    _ -> nil
                  end

                nil ->
                  nil
              end
            end
          end)

        if encoding in [nil, "utf-8", "utf8"] do
          :ok
        else
          # The encoding capture is attacker-controlled text from
          # the declaration: bound and sanitize it before it is
          # interpolated into the error (F-4), like every other
          # error this module returns.
          shown = encoding |> SafeText.sanitize_binary() |> String.slice(0, 64)
          {:error, "xmerl scan failed: declared encoding #{shown} is not UTF-8, forbidden"}
        end
    end
  end

  # No regex-stripping of the collected declarations: stripping
  # comment/PI-like spans without respecting quoted literals lets
  # an ATTLIST default containing "<!--" hide following ENTITY
  # declarations (billion-laughs). Strict mode refuses any DOCTYPE
  # or ENTITY; allow_internal refuses only external ones.
  # Strict for every caller, including parse_ok/1: internal
  # entities have no fetch_fun backstop (billion-laughs would
  # expand inside xmerl), so allow_internal no longer relaxes
  # anything. Internally generated envelopes carry no DOCTYPE.
  defp check_no_external_entities(doc, _allow_internal) do
    declarations = prolog_declarations(doc)

    # Refuse only dangerous declarations: any ENTITY, a DOCTYPE
    # naming an external DTD (SYSTEM/PUBLIC), or a DOCTYPE whose
    # internal subset carries anything beyond inert ELEMENT/
    # ATTLIST/NOTATION declarations (F-6: entity-free subsets are
    # legitimate DTD content and xmerl expands nothing in them —
    # no ENTITY can be declared, and the whole-declaration scans
    # below still catch ENTITY, SYSTEM/PUBLIC and parameter-entity
    # references anywhere inside the subset). A plain
    # "<!DOCTYPE prompt>" with no subset/external DTD is the
    # harmless pre-W4 canonicalize/1 contract and passes — xmerl
    # canonicalised it before W4. Whitespace-split keywords
    # ("<!\nENTITY …>") are collected whole and matched with \s*.
    forbidden =
      Enum.any?(declarations, &dangerous_declaration?/1) or epilog_declaration?(doc)

    if forbidden, do: {:error, "xmerl scan failed: external entity forbidden"}, else: :ok
  end

  defp dangerous_declaration?(decl) do
    # Match on the declaration with quoted literals removed: a
    # ">" (or "[") inside quotes must not stop the SYSTEM/PUBLIC
    # or subset scan short (`[^>]`/`[^>\[]` were quote-fragile),
    # and a SYSTEM/"[" inside a quoted literal is not a keyword.
    stripped = strip_quoted_literals(decl)

    # Raw-declaration checks first (F-9): a quote-stripping mismatch
    # with xmerl tokenisation (unterminated/apostrophe quotes) must
    # not hide ENTITY/SYSTEM/"[" from the stripped scan. Any such
    # keyword in the raw declaration refuses, fail-closed.
    # Any internal subset is refused (F-17): even entity-free
    # ATTLIST defaults let xmerl inject attributes absent from
    # the document, changing the canonical form/hash without
    # visible content change. A "[" inside a quoted literal was
    # removed by strip_quoted_literals/1, so it cannot
    # false-positive here.
    Regex.match?(~r/<!\s*ENTITY\b/is, decl) or
      Regex.match?(~r/<!\s*DOCTYPE\b.*\b(?:SYSTEM|PUBLIC)\b/is, decl) or
      Regex.match?(~r/<!\s*DOCTYPE\b[^>]*\[/is, decl) or
      Regex.match?(~r/<!\s*ENTITY\b/is, stripped) or
      Regex.match?(~r/<!\s*DOCTYPE\b.*\b(?:SYSTEM|PUBLIC)\b/is, stripped) or
      Regex.match?(~r/<!\s*DOCTYPE\b[^>]*\[/is, stripped) or
      Regex.match?(~r/%[A-Za-z_][A-Za-z0-9_.\-]*\s*;/, stripped) or
      Regex.match?(~r/<\!\[[\s]*(?:INCLUDE|IGNORE)\b/is, stripped)
  end

  defp strip_quoted_literals(binary), do: strip_quoted_literals(binary, nil, [])

  defp strip_quoted_literals(<<>>, _quote, acc),
    do: acc |> Enum.reverse() |> IO.iodata_to_binary()

  defp strip_quoted_literals(<<c, tail::binary>>, nil, acc) when c in [?', ?"],
    do: strip_quoted_literals(tail, c, [c | acc])

  defp strip_quoted_literals(<<c, tail::binary>>, quote, acc) when not is_nil(quote) do
    if c == quote,
      do: strip_quoted_literals(tail, nil, [c | acc]),
      else: strip_quoted_literals(tail, quote, acc)
  end

  defp strip_quoted_literals(<<c, tail::binary>>, nil, acc),
    do: strip_quoted_literals(tail, nil, [c | acc])

  # The prolog walk stops at the root element, but :xmerl_scan
  # tolerates trailing markup after the root (it returns the root
  # and the rest), so a DOCTYPE/ENTITY in the epilog would slip a
  # prolog-only check. Scan the whole document with CDATA sections
  # and comments removed (their text is data, not declarations —
  # a CDATA lookalike must pass); a raw "<" cannot appear in text
  # or attribute values in well-formed XML, so any remaining
  # DOCTYPE/ENTITY opener is a real declaration.
  defp epilog_declaration?(doc), do: epilog_scan(doc)

  # Left-to-right token walk: skip whichever of comment / CDATA /
  # PI opens first to its own close, so an opener inside another
  # construct is text, not a token (regex stripping CDATA-first
  # let a CDATA opener inside a comment swallow a real DOCTYPE
  # up to a later CDATA close). Fail closed on unterminated tokens.
  defp epilog_scan(rest) do
    case :binary.match(rest, "<") do
      :nomatch ->
        false

      {idx, _len} ->
        tail = binary_part(rest, idx, byte_size(rest) - idx)

        cond do
          binary_prefix?(tail, "<!--") ->
            skip_epilog(tail, "-->")

          binary_prefix?(tail, "<![CDATA[") ->
            skip_epilog(tail, "]]>")

          binary_prefix?(tail, "<?") ->
            skip_epilog(tail, "?>")

          binary_prefix?(tail, "<!") ->
            case declaration_end(tail) do
              nil ->
                true

              len ->
                decl = binary_part(tail, 0, len)

                dangerous_declaration?(decl) or
                  epilog_scan(binary_part(tail, len, byte_size(tail) - len))
            end

          true ->
            # A tag: skip to its ">" outside quoted attribute
            # values, so a "<?" (or "<!") inside an attribute
            # value cannot swallow a following real declaration
            # into a PI skip.
            case tag_end(tail) do
              # Unterminated tag is malformed XML, not a hidden
              # declaration (F-35): let xmerl refuse it as a parse
              # error instead of mislabelling it external-entity.
              nil -> false
              len -> epilog_scan(binary_part(tail, len, byte_size(tail) - len))
            end
        end
    end
  end

  defp skip_epilog(tail, close) do
    case skip_to(tail, close) do
      {:ok, next} -> epilog_scan(next)
      # Unterminated comment/CDATA/PI is malformed XML (F-35), not a
      # hidden declaration: xmerl refuses it as a parse error.
      :unterminated -> false
    end
  end

  defp tag_end(binary), do: tag_end(binary, 0, nil)
  defp tag_end(<<>>, _idx, _quote), do: nil

  defp tag_end(<<c, tail::binary>>, idx, nil) when c in [?', ?"],
    do: tag_end(tail, idx + 1, c)

  defp tag_end(<<c, tail::binary>>, idx, quote) when not is_nil(quote) do
    if c == quote, do: tag_end(tail, idx + 1, nil), else: tag_end(tail, idx + 1, quote)
  end

  defp tag_end(<<c, _tail::binary>>, idx, nil) when c == ?>, do: idx + 1
  defp tag_end(<<_c, tail::binary>>, idx, nil), do: tag_end(tail, idx + 1, nil)

  defp prolog_declarations(doc), do: prolog_declarations(doc, [])

  defp prolog_declarations(rest, acc) do
    trimmed = String.trim_leading(rest)

    cond do
      trimmed == "" ->
        Enum.reverse(acc)

      binary_prefix?(trimmed, "<?") ->
        case skip_to(trimmed, "?>") do
          {:ok, tail} -> prolog_declarations(tail, acc)
          # Fail closed: an unterminated prolog token must not
          # stop collection and let the check pass. The sentinel
          # reuses the ENTITY refusal in check_no_external_entities/1.
          :unterminated -> Enum.reverse(["<!ENTITY unterminated-prolog>" | acc])
        end

      binary_prefix?(trimmed, "<!--") ->
        case skip_to(trimmed, "-->") do
          {:ok, tail} -> prolog_declarations(tail, acc)
          :unterminated -> Enum.reverse(["<!ENTITY unterminated-prolog>" | acc])
        end

      binary_prefix_ci?(trimmed, "<!DOCTYPE") or binary_prefix?(trimmed, "<!") ->
        case declaration_end(trimmed) do
          nil ->
            Enum.reverse(["<!ENTITY unterminated-prolog>" | acc])

          len ->
            prolog_declarations(binary_part(trimmed, len, byte_size(trimmed) - len), [
              binary_part(trimmed, 0, len) | acc
            ])
        end

      binary_prefix?(trimmed, "<") ->
        Enum.reverse(acc)

      true ->
        case :binary.match(trimmed, "<") do
          :nomatch ->
            Enum.reverse(acc)

          {idx, _len} ->
            prolog_declarations(binary_part(trimmed, idx, byte_size(trimmed) - idx), acc)
        end
    end
  end

  defp binary_prefix?(binary, prefix) do
    byte_size(binary) >= byte_size(prefix) and binary_part(binary, 0, byte_size(prefix)) == prefix
  end

  # ASCII-only case-insensitive prefix compare: slicing 9 bytes and
  # downcasing can cut a multi-byte codepoint (e.g. "<!é…") in half
  # and String.downcase/1 raises on the invalid UTF-8 slice.
  defp binary_prefix_ci?(binary, prefix) do
    byte_size(binary) >= byte_size(prefix) and
      ascii_prefix_ci?(binary_part(binary, 0, byte_size(prefix)), prefix)
  end

  defp ascii_prefix_ci?(<<>>, <<>>), do: true

  defp ascii_prefix_ci?(<<a, rest_a::binary>>, <<b, rest_b::binary>>),
    do: ascii_downcase_byte(a) == ascii_downcase_byte(b) and ascii_prefix_ci?(rest_a, rest_b)

  defp ascii_downcase_byte(c) when c in ?A..?Z, do: c + 32
  defp ascii_downcase_byte(c), do: c

  defp skip_to(binary, delimiter) do
    case :binary.match(binary, delimiter) do
      :nomatch ->
        :unterminated

      {idx, _len} ->
        {:ok,
         binary_part(
           binary,
           idx + byte_size(delimiter),
           byte_size(binary) - idx - byte_size(delimiter)
         )}
    end
  end

  # Length (bytes) of a `<!...>` declaration, honouring quoted
  # strings and a bracketed internal subset (comments/PIs inside
  # the subset are skipped so `>`/`]` in them cannot end it early).
  defp declaration_end(binary), do: declaration_end(binary, 0, 0, nil)

  defp declaration_end(<<>>, _idx, _depth, _quote), do: nil

  defp declaration_end(rest, idx, depth, quote) do
    cond do
      is_nil(quote) and binary_prefix?(rest, "<!--") ->
        case skip_to(rest, "-->") do
          {:ok, tail} ->
            declaration_end(tail, idx + byte_size(rest) - byte_size(tail), depth, nil)

          :unterminated ->
            nil
        end

      is_nil(quote) and binary_prefix?(rest, "<?") ->
        case skip_to(rest, "?>") do
          {:ok, tail} ->
            declaration_end(tail, idx + byte_size(rest) - byte_size(tail), depth, nil)

          :unterminated ->
            nil
        end

      true ->
        <<c, tail::binary>> = rest

        cond do
          not is_nil(quote) and c == quote -> declaration_end(tail, idx + 1, depth, nil)
          not is_nil(quote) -> declaration_end(tail, idx + 1, depth, quote)
          c in [?', ?"] -> declaration_end(tail, idx + 1, depth, c)
          c == ?[ -> declaration_end(tail, idx + 1, depth + 1, nil)
          c == ?] -> declaration_end(tail, idx + 1, max(depth - 1, 0), nil)
          c == ?> and depth == 0 -> idx + 1
          true -> declaration_end(tail, idx + 1, depth, nil)
        end
    end
  end

  # Qualified name for C14N: retain namespace distinction so
  # ns:a vs a / ns1:a vs ns2:a never collapse to same canonical form.
  defp qualified_name(name) when is_atom(name), do: Atom.to_string(name)
  defp qualified_name(name) when is_binary(name), do: SafeText.sanitize_binary(name)

  defp qualified_name(name) when is_list(name),
    do: name |> to_string() |> SafeText.sanitize_binary()

  defp qualified_name({uri, local}) do
    uri_s = qname_component(uri)
    local_s = qname_component(local)
    if uri_s == "", do: local_s, else: if(local_s == "", do: uri_s, else: "{#{uri_s}}#{local_s}")
  end

  defp qualified_name({uri, local, prefix}) do
    uri_s = qname_component(uri)
    p = qname_component(prefix)
    l = qname_component(local)

    cond do
      p == "" -> qualified_name({uri, local})
      uri_s == "" -> "#{p}:#{l}"
      true -> "{#{uri_s}}#{p}:#{l}"
    end
  end

  defp qualified_name(name) when is_tuple(name),
    do: name |> Tuple.to_list() |> Enum.map(&qualified_name/1) |> Enum.join(":")

  defp qualified_name(name), do: SafeText.bounded_inspect(name)

  defp qname_component(nil), do: ""
  defp qname_component(c) when is_atom(c), do: Atom.to_string(c)
  defp qname_component(c) when is_binary(c), do: SafeText.sanitize_binary(c)
  defp qname_component(c) when is_list(c), do: c |> to_string() |> SafeText.sanitize_binary()
  defp qname_component(c) when is_integer(c), do: Integer.to_string(c)
  defp qname_component(c), do: SafeText.bounded_inspect(c)

  defp c14n_element(
         {:xmlElement, name, _exp, _nsinfo, _ns, _parents, _pos, attrs, content, _lang, _base,
          _def}
       ) do
    attr_s =
      attrs
      |> Enum.map(fn {:xmlAttribute, aname, _e, _nsi, _ns, _p, _pos, _vs, value, _norm} ->
        {qualified_name(aname), value |> to_string()}
      end)
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.map_join("", fn {k, v} -> ~s( #{k}="#{c14n_attr(v)}") end)

    inner = Enum.map_join(content, "", &c14n_node/1)
    lname = qualified_name(name)
    "<#{lname}#{attr_s}>#{inner}</#{lname}>"
  end

  defp c14n_node({:xmlElement, _, _, _, _, _, _, _, _, _, _, _} = el), do: c14n_element(el)

  defp c14n_node({:xmlText, _parents, _pos, _lang, value, _type}) do
    value |> to_string() |> c14n_text()
  end

  defp c14n_node(_other), do: ""

  defp c14n_text(s) do
    s
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\r", "&#13;")
  end

  defp c14n_attr(s) do
    s
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace("\"", "&quot;")
    |> String.replace("\t", "&#9;")
    |> String.replace("\n", "&#10;")
    |> String.replace("\r", "&#13;")
  end

  defp parse_back_raw(doc) do
    try do
      case xmerl_scan_safe(doc) do
        {:ok, element} ->
          case find_raw(element) do
            # Pre-W4 contract: no <raw> is {:ok, nil}. build_dispatch_prompt/3
            # still rejects it via its {:ok, ^raw} match.
            nil -> {:ok, nil}
            content -> {:ok, raw_text(content)}
          end

        {:error, _} = error ->
          error
      end
    rescue
      e -> {:error, Exception.message(e) |> SafeText.sanitize_binary() |> String.slice(0, 500)}
    catch
      kind, reason ->
        {:error, "raw extraction failed: #{kind} #{SafeText.bounded_inspect(reason)}"}
    end
  end

  defp find_raw({:xmlElement, name, _, _, _, _, _, _, content, _, _, _}) do
    # Same canonical form as c14n_element/1 (F-3): only a bare,
    # un-namespaced <raw> counts — <ns:raw> is a distinct element.
    if qualified_name(name) == "raw" do
      content
    else
      Enum.find_value(content, fn
        {:xmlElement, _, _, _, _, _, _, _, _, _, _, _} = el -> find_raw(el)
        _ -> nil
      end)
    end
  end

  defp find_raw(_other), do: nil

  defp raw_text(content) when is_list(content) do
    Enum.map_join(content, "", fn
      {:xmlText, _, _, _, value, _type} -> to_string(value)
      _ -> ""
    end)
  end

  # Depth/node budget for envelope validation and rendering,
  # mirroring KeptTools.jsonable/1: a direct caller passing a
  # shared-DAG payload (%{"a" => x, "b" => x} nested repeatedly)
  # must hit this cap in check_value/2 instead of expanding
  # exponentially in traversal and rendering.
  # 101, not 100: xml_tool_envelope/2 wraps the result under a
  # "result" key, so a result nested 100 levels deep (the maximum
  # KeptTools.jsonable/1 produces, leaf at depth 100) is charged at
  # depth 101 — the same bound strict_json_node/3 allows (F-6).
  @xml_max_depth 101
  @xml_max_nodes 100_000
  # Cumulative rendered-byte ceiling (F-3): binaries charge their
  # byte_size (not 1 node), so a payload of huge binaries is
  # refused here instead of being materialised in full into the
  # XML twin (and, via KeptTools, the JSON body).
  @xml_max_bytes 16_000_000

  @doc """
  Port of `xml_event_envelope`: the mechanical XML rendering of
  one event payload — keys sorted, values typed, objects nested,
  arrays as items. Parse-verified before return.
  """
  def xml_event_envelope(dispatch_id, class, author, seq, ts, payload)
      when is_map(payload) do
    # Top-level structs convert like nested ones (F-28): temporals
    # render as their string form, other structs as plain fields
    # (forged non-atom __struct__ dropped by struct_plain_map/1).
    # Only the top-level "xml" is dropped (pre-W4): the strip is a
    # shallow Map.delete/2, so it is safe before the budget check,
    # and nested "xml" fields render in both twins. No deep
    # pre-walk runs ahead of check_envelope_budget/2.
    with {:ok, body} <- top_level_plain(payload) do
      body = strip_top_xml_keys(body)

      with {:ok, dispatch_id} <- envelope_text(dispatch_id, "event dispatch_id"),
           {:ok, class} <- envelope_text(class, "event class"),
           {:ok, author} <- envelope_text(author, "event author"),
           {:ok, ts} <- envelope_text(ts, "event ts"),
           {:ok, seq} <- envelope_seq(seq),
           :ok <- check_envelope_budget(body, "event payload"),
           :ok <- check_value(body, "event payload") do
        render_xml_envelope(dispatch_id, class, author, seq, ts, body)
      end
    end
  end

  def xml_event_envelope(_dispatch_id, _class, _author, _seq, _ts, payload) do
    {:error, "event payload is not representable as text: #{SafeText.bounded_inspect(payload)}"}
  end

  # Shared render for both envelope doors: callers have already
  # run the single budget+representability validation pass (F-31).
  defp render_xml_envelope(dispatch_id, class, author, seq, ts, body) do
    inner =
      body
      |> xml_fields()
      |> Enum.map_join("", fn {name, v} -> xml_field(name, v) end)

    doc =
      ~s(<event class="#{xattr(class)}" dispatch_id="#{xattr(dispatch_id)}" seq="#{seq}" author="#{xattr(author)}" ts="#{xattr(ts)}">) <>
        inner <> "</event>"

    # Post-render cap (F-5/F-6): never feed an over-budget document
    # to :xmerl_scan, and never return one — an accepted envelope's
    # rendered xml must itself fit @xml_max_bytes (the cap
    # KeptTools.ok_envelope?/1 applies), markup overhead included.
    if byte_size(doc) > @xml_max_bytes do
      {:error, "event envelope exceeds the XML envelope byte budget (#{@xml_max_bytes} bytes)"}
    else
      parse_rendered(doc)
    end
  end

  defp parse_rendered(doc) do
    case parse_ok(doc) do
      :ok -> {:ok, doc}
      {:error, reason} -> {:error, "event envelope does not parse: #{reason}"}
    end
  end

  defp envelope_text(value, what) when is_binary(value) do
    cond do
      attr_escaped_byte_size(value) > @xml_max_bytes ->
        {:error, "#{what} exceeds the XML envelope byte budget (#{@xml_max_bytes} bytes)"}

      true ->
        case check_representable(value, what) do
          :ok -> {:ok, value}
          error -> error
        end
    end
  end

  # nil renders empty (pre-W4 to_string(nil) == ""), not "nil".
  defp envelope_text(nil, what), do: envelope_text("", what)

  defp envelope_text(value, what) when is_atom(value),
    do: envelope_text(Atom.to_string(value), what)

  defp envelope_text(value, what) when is_integer(value) do
    if integer_over_budget?(value, 2000) do
      {:error, "#{what} is not representable as text: #{SafeText.bounded_inspect(value)}"}
    else
      envelope_text(Integer.to_string(value), what)
    end
  end

  defp envelope_text(%_{} = value, what) do
    case safe_chars_text(value) do
      nil -> {:error, "#{what} is not representable as text: #{SafeText.bounded_inspect(value)}"}
      text -> envelope_text(text, what)
    end
  end

  defp envelope_text(value, what),
    do: {:error, "#{what} is not representable as text: #{SafeText.bounded_inspect(value)}"}

  defp envelope_seq(seq) when is_integer(seq) do
    if integer_over_budget?(seq, 2000) do
      {:error, "event seq is not representable as text: #{SafeText.bounded_inspect(seq)}"}
    else
      {:ok, Integer.to_string(seq)}
    end
  end

  defp envelope_seq(seq),
    do: {:error, "event seq is not representable as text: #{SafeText.bounded_inspect(seq)}"}

  # Only called on internally generated, escaped documents
  # (xml_event_envelope/6), which carry no DOCTYPE/ENTITY. Strict
  # mode still applies: a future caller passing attacker text
  # here must not get internal-entity expansion (no fetch backstop).
  defp parse_ok(doc) do
    try do
      case xmerl_scan_safe(doc, false) do
        {:ok, _element} -> :ok
        {:error, _} = error -> error
      end
    rescue
      e -> {:error, Exception.message(e) |> SafeText.sanitize_binary() |> String.slice(0, 500)}
    catch
      kind, reason -> {:error, "xmerl scan failed: #{kind} #{SafeText.bounded_inspect(reason)}"}
    end
  end

  # to_string/1 raises for terms without String.Chars (tuples,
  # pids, a raising implementation): the render fallback must
  # never crash the envelope door (F-13).
  defp fallback_text(value) do
    to_string(value)
  rescue
    _ -> SafeText.bounded_inspect(value)
  catch
    _, _ -> SafeText.bounded_inspect(value)
  end

  defp xml_field(name, value) when is_boolean(value),
    do: ~s(<field name="#{xattr(name)}" type="boolean">#{value}</field>)

  defp xml_field(name, %_{} = value) do
    if temporal_struct?(value) do
      ~s(<field name="#{xattr(name)}" type="string">#{xesc(safe_chars_text(value) || "")}</field>)
    else
      xml_field(name, struct_plain_map(value))
    end
  end

  defp xml_field(name, value) when is_integer(value) do
    if integer_over_budget?(value, @xml_max_bytes) do
      ~s(<field name="#{xattr(name)}" type="string">...</field>)
    else
      ~s(<field name="#{xattr(name)}" type="number">#{Integer.to_string(value)}</field>)
    end
  end

  defp xml_field(name, value) when is_float(value),
    do: ~s(<field name="#{xattr(name)}" type="number">#{float_repr(value)}</field>)

  defp xml_field(name, nil), do: ~s(<field name="#{xattr(name)}" type="null"/>)

  defp xml_field(name, value) when is_map(value) do
    inner =
      value
      |> xml_fields()
      |> Enum.map_join("", fn {n, v} -> xml_field(n, v) end)

    ~s(<field name="#{xattr(name)}" type="object">#{inner}</field>)
  end

  defp xml_field(name, value) when is_list(value) do
    inner = Enum.map_join(value, "", &xml_item/1)
    ~s(<field name="#{xattr(name)}" type="array">#{inner}</field>)
  end

  defp xml_field(name, value),
    do: ~s(<field name="#{xattr(name)}" type="string">#{xesc(fallback_text(value))}</field>)

  defp xml_item(%_{} = value) do
    if temporal_struct?(value) do
      ~s(<item type="string">#{xesc(safe_chars_text(value) || "")}</item>)
    else
      xml_item(struct_plain_map(value))
    end
  end

  defp xml_item(value) when is_boolean(value), do: ~s(<item type="boolean">#{value}</item>)

  defp xml_item(value) when is_integer(value) do
    if integer_over_budget?(value, @xml_max_bytes) do
      ~s(<item type="string">...</item>)
    else
      ~s(<item type="number">#{Integer.to_string(value)}</item>)
    end
  end

  defp xml_item(value) when is_float(value),
    do: ~s(<item type="number">#{float_repr(value)}</item>)

  defp xml_item(nil), do: ~s(<item type="null"/>)

  defp xml_item(value) when is_map(value) do
    inner =
      value
      |> xml_fields()
      |> Enum.map_join("", fn {n, v} -> xml_field(n, v) end)

    ~s(<item type="object">#{inner}</item>)
  end

  defp xml_item(value) when is_list(value) do
    inner = Enum.map_join(value, "", &xml_item/1)
    ~s(<item type="array">#{inner}</item>)
  end

  defp xml_item(value), do: ~s(<item type="string">#{xesc(fallback_text(value))}</item>)

  # Sorted {unique_name, value} entries (F-7): colliding canonical
  # names (0.0/-0.0, :a/"a", 1/"1") suffix #2… like KeptTools, so
  # the XML twin stays unambiguous and matches the JSON twin.
  defp xml_fields(value) do
    keys = Map.keys(value)
    reserved = MapSet.new(keys, &field_name/1)

    {entries, _seen} =
      keys
      |> Enum.sort_by(&field_name/1)
      |> Enum.reduce({[], MapSet.new()}, fn k, {acc, seen} ->
        name = unique_field_name(field_name(k), seen, reserved)
        {[{name, value[k]} | acc], MapSet.put(seen, name)}
      end)

    Enum.reverse(entries)
  end

  defp unique_field_name(name, seen, reserved) do
    if MapSet.member?(seen, name),
      do: unique_field_name(name, seen, reserved, 2),
      else: name
  end

  defp unique_field_name(name, seen, reserved, n) do
    candidate = name <> "#" <> Integer.to_string(n)

    if MapSet.member?(seen, candidate) or MapSet.member?(reserved, candidate),
      do: unique_field_name(name, seen, reserved, n + 1),
      else: candidate
  end

  defp field_name(k) when is_binary(k), do: k
  defp field_name(k) when is_atom(k), do: Atom.to_string(k)

  defp field_name(k) when is_integer(k),
    do: if(integer_over_budget?(k, 2000), do: "...", else: Integer.to_string(k))

  # Mirror KeptTools.jsonable_key/1: -0.0 canonicalises to "0.0"
  # so the XML and JSON twins render the same key identically.
  defp field_name(k) when is_float(k) do
    <<_s::1, exp::11, _f::52>> = <<k::float>>

    cond do
      exp == 2047 -> inspect(k)
      k == 0.0 -> "0.0"
      true -> to_string(k)
    end
  end

  defp field_name(k) when is_list(k),
    do: if(charlist_string?(k), do: List.to_string(k), else: SafeText.bounded_inspect(k))

  defp field_name(k), do: SafeText.bounded_inspect(k)

  # Python repr() of a float: shortest round-trip decimal.
  defp float_repr(value) do
    s = :erlang.float_to_binary(value, [:short])
    if String.contains?(s, [".", "e", "E"]), do: s, else: s <> ".0"
  end

  @quarantine_patterns [
    {"ignore-previous-instructions", ~r/ignore (all )?(previous|prior|above) instructions/i},
    {"system-role-override", ~r/^\s*system\s*:/im},
    {"role-reassignment", ~r/you are now (a|an|the)\b/i},
    {"disregard-instructions", ~r/disregard (your|the|all) (instructions|rules)/i},
    {"embedded-system-tag", ~r/<\s*system\s*>/i}
  ]

  @doc """
  Port of `scan_quarantine`: directive-shaped content inside a
  prompt is FLAGGED, never silently trusted and never refused.
  """
  def scan_quarantine(text) do
    for {name, regex} <- @quarantine_patterns, Regex.match?(regex, text), do: name
  end

  # ------------------------------------------------------------------
  # XML primitives (xml_hooks.py)

  defp xesc(s) do
    s
    |> to_string()
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
  end

  defp xattr(s), do: s |> xesc() |> String.replace("\"", "&quot;")

  defp cdata(text), do: "<![CDATA[" <> String.replace(text, "]]>", "]]]]><![CDATA[>") <> "]]>"

  defp first_line(text, cap \\ 200) do
    text
    |> String.split("\n")
    |> Enum.map(&String.trim/1)
    |> Enum.find(&(&1 != ""))
    |> case do
      nil ->
        {"", false}

      line ->
        if String.length(line) > cap do
          {String.trim_trailing(String.slice(line, 0, cap)) <> "…", true}
        else
          {line, false}
        end
    end
  end

  defp if_present(meta, key) do
    if meta[key] not in [nil, ""], do: [{key, meta[key]}], else: []
  end

  defp check_representable(text, what) do
    cond do
      not is_binary(text) ->
        {:error, "#{what} is not text, which XML 1.0 cannot represent"}

      not String.valid?(text) ->
        {:error, "#{what} is not valid UTF-8, which XML 1.0 cannot represent"}

      true ->
        check_representable_chars(text, what)
    end
  end

  # Byte-wise decode by arithmetic, never `String.codepoints/1` +
  # `<<o::utf8>> = ch`: that match raises MatchError on CESU-8 lone
  # surrogates (String.valid?/1 accepts <<0xED, 0xA0, 0x80>> but the
  # utf8 segment refuses surrogates) and on multi-codepoint grapheme
  # clusters. Surrogates are XML-unrepresentable, so they must come
  # back as {:error, _}, upholding xml_event_envelope/6's
  # never-raise contract. Position is the codepoint index.
  defp check_representable_chars(text, what),
    do: check_representable_chars(text, what, 0)

  defp check_representable_chars(<<>>, _what, _i), do: :ok

  defp check_representable_chars(rest, what, i) do
    case decode_utf8(rest) do
      {:ok, o, _len, tail} ->
        if (o < 0x20 and o not in [0x9, 0xA, 0xD]) or o in [0xFFFE, 0xFFFF] or
             (o >= 0xD800 and o <= 0xDFFF) or o > 0x10FFFF do
          {:error,
           "#{what} contains character U+#{Integer.to_string(o, 16) |> String.pad_leading(4, "0")} at position #{i}, which XML 1.0 cannot represent"}
        else
          check_representable_chars(tail, what, i + 1)
        end

      {:invalid, _len, _tail} ->
        {:error, "#{what} is not valid UTF-8, which XML 1.0 cannot represent"}

      :error ->
        {:error, "#{what} is not valid UTF-8, which XML 1.0 cannot represent"}
    end
  end

  # Strict UTF-8 decode by arithmetic (see SafeText.decode_utf8/1):
  # lead-byte ranges, continuations, overlongs rejected; surrogates
  # decode (as their codepoint) so the caller can refuse them by
  # name instead of crashing on a utf8-segment match.
  defp decode_utf8(<<c, rest::binary>>) when c < 0x80, do: {:ok, c, 1, rest}

  defp decode_utf8(<<c1, c2, rest::binary>>)
       when c1 in 0xC2..0xDF and c2 in 0x80..0xBF,
       do: {:ok, Bitwise.bsl(c1 - 0xC0, 6) + (c2 - 0x80), 2, rest}

  defp decode_utf8(<<c1, c2, c3, rest::binary>>)
       when c1 in 0xE0..0xEF and c2 in 0x80..0xBF and c3 in 0x80..0xBF do
    cp = Bitwise.bsl(c1 - 0xE0, 12) + Bitwise.bsl(c2 - 0x80, 6) + (c3 - 0x80)
    if cp < 0x800, do: {:invalid, 3, rest}, else: {:ok, cp, 3, rest}
  end

  defp decode_utf8(<<c1, c2, c3, c4, rest::binary>>)
       when c1 in 0xF0..0xF4 and c2 in 0x80..0xBF and c3 in 0x80..0xBF and c4 in 0x80..0xBF do
    cp =
      Bitwise.bsl(c1 - 0xF0, 18) + Bitwise.bsl(c2 - 0x80, 12) + Bitwise.bsl(c3 - 0x80, 6) +
        (c4 - 0x80)

    if cp < 0x10000 or cp > 0x10FFFF, do: {:invalid, 4, rest}, else: {:ok, cp, 4, rest}
  end

  defp decode_utf8(_other), do: :error

  defp contains_surrogate?(<<>>), do: false

  defp contains_surrogate?(rest) do
    case decode_utf8(rest) do
      {:ok, cp, _len, _tail} when cp >= 0xD800 and cp <= 0xDFFF -> true
      {:ok, _cp, _len, tail} -> contains_surrogate?(tail)
      {:invalid, _len, tail} -> contains_surrogate?(tail)
      :error -> contains_surrogate?(binary_part(rest, 1, byte_size(rest) - 1))
    end
  end

  # Pre-pass budget run before check_value/2 and rendering at both
  # public envelope doors: every map/list node visit (shared-DAG
  # subterms counted per visit) charges one node, so a repeatedly
  # nested shared payload is refused after @xml_max_nodes visits
  # instead of expanding exponentially in check_value/2 and in
  # xml_field/xml_item rendering, which only run on bounded terms.
  # Rendered (escaped) size of a text about to be XML-escaped.
  # Text content (xesc/1) expands & -> &amp; (+4) and < / > ->
  # &lt; / &gt; (+3 each); it does not expand ". Attribute values
  # (xattr/1 = xesc/1 plus " -> &quot;, +5) expand all four.
  # Charging exactly what each context expands pre-render (F-5,
  # F-31) refuses a payload whose escaped form blows the budget
  # before the large document materialises, with no direction of
  # mismatch: every expanded character is charged, and no
  # unexpanded character is charged. Escapable chars are ASCII,
  # so byte-wise matching is UTF-8 safe.
  defp escaped_byte_size(text) when is_binary(text) do
    byte_size(text) + 4 * length(:binary.matches(text, "&")) +
      3 * length(:binary.matches(text, "<")) + 3 * length(:binary.matches(text, ">"))
  end

  defp attr_escaped_byte_size(text) when is_binary(text) do
    escaped_byte_size(text) + 5 * length(:binary.matches(text, "\""))
  end

  # The tool name ships twice in the served pair — raw as the
  # JSON "tool" field and attribute-escaped as the XML class —
  # so both forms are charged against the envelope byte budget
  # pre-render (F-38): a name of escapable characters can be
  # several times its raw size once escaped.
  defp check_tool_name_budget(tool_name) do
    if attr_escaped_byte_size(tool_name) + byte_size(tool_name) > @xml_max_bytes do
      byte_budget_error("tool name")
    else
      :ok
    end
  end

  defp check_envelope_budget(value, what) do
    # Reserve the <event …></event> wrapper (open tag incl.
    # class/dispatch_id/seq/author/ts, plus the close tag) once, so
    # per-field/item markup reserves plus this overhead bound the
    # rendered document (F-14); the post-render cap in
    # render_xml_envelope/6 remains the backstop.
    case count_envelope_nodes(value, what, 0, {@xml_max_nodes, @xml_max_bytes - 256}) do
      {:ok, _remaining} -> :ok
      {:error, _} = error -> error
    end
  end

  defp byte_budget_error(what),
    do: {:error, "#{what} exceeds the XML envelope byte budget (#{@xml_max_bytes} bytes)"}

  defp node_budget_error(what),
    do: {:error, "#{what} exceeds the XML envelope node budget (#{@xml_max_nodes} nodes)"}

  defp count_envelope_nodes(_value, what, depth, _remaining) when depth > @xml_max_depth,
    do:
      {:error,
       "#{what} is too deeply nested for the XML envelope (over #{@xml_max_depth} levels)"}

  defp count_envelope_nodes(_value, what, _depth, {nodes, _bytes}) when nodes <= 0,
    do: node_budget_error(what)

  defp count_envelope_nodes(%_{} = value, what, depth, {nodes, bytes}) do
    if temporal_struct?(value) do
      text = safe_chars_text(value) || ""
      cost = escaped_byte_size(text)
      if cost > bytes, do: byte_budget_error(what), else: {:ok, {nodes - 1, bytes - cost}}
    else
      count_envelope_nodes(struct_plain_map(value), what, depth, {nodes - 1, bytes})
    end
  end

  # F-8: integers charge their decimal digit estimate (not 0 bytes).
  defp count_envelope_nodes(value, what, _depth, {nodes, bytes}) when is_integer(value) do
    cost = integer_digit_estimate(value)
    if cost > bytes, do: byte_budget_error(what), else: {:ok, {nodes - 1, bytes - cost}}
  end

  # F-3: a binary charges its full byte_size against the shared
  # byte budget (keys included via the map clause), not 1 node.
  defp count_envelope_nodes(value, what, _depth, {nodes, bytes}) when is_binary(value) do
    cost = escaped_byte_size(value)
    if cost > bytes, do: byte_budget_error(what), else: {:ok, {nodes - 1, bytes - cost}}
  end

  defp count_envelope_nodes(value, what, _depth, {nodes, bytes}) when is_atom(value) do
    cost = escaped_byte_size(Atom.to_string(value))
    if cost > bytes, do: byte_budget_error(what), else: {:ok, {nodes - 1, bytes - cost}}
  end

  defp count_envelope_nodes(value, what, depth, {nodes, bytes}) when is_map(value) do
    Enum.reduce_while(value, {:ok, {nodes - 1, bytes}}, fn {k, v},
                                                           {:ok, {rem_nodes, rem_bytes}} ->
      key_cost = envelope_key_byte_cost(k)

      cond do
        rem_nodes <= 0 ->
          {:halt, node_budget_error(what)}

        # +48 reserves the <field name="…" type="…">…</field> markup
        # (F-6: 39 fixed + key_cost already charged + longest type
        # name) so an accepted payload's rendered xml fits the cap;
        # the <event …></event> overhead is reserved once in
        # check_envelope_budget/2 (F-14).
        key_cost + 48 > rem_bytes ->
          {:halt, byte_budget_error(what)}

        true ->
          case count_envelope_nodes(
                 v,
                 what,
                 depth + 1,
                 {rem_nodes - 1, rem_bytes - key_cost - 48}
               ) do
            {:ok, rem} -> {:cont, {:ok, rem}}
            {:error, _} = error -> {:halt, error}
          end
      end
    end)
  end

  defp count_envelope_nodes(value, what, depth, {nodes, bytes}) when is_list(value),
    do: count_envelope_list(value, what, depth, {nodes - 1, bytes})

  # F-31: floats render via float_repr/1 (up to ~24 bytes);
  # charging 0 let the pre-render budget under-charge, so only
  # the post-render cap in render_xml_envelope/6 caught an
  # over-budget document after it had materialised.
  defp count_envelope_nodes(value, what, _depth, {nodes, bytes}) when is_float(value) do
    <<_sign::1, exp::11, _frac::52>> = <<value::float>>
    cost = if exp == 2047, do: byte_size(inspect(value)), else: byte_size(float_repr(value))
    if cost > bytes, do: byte_budget_error(what), else: {:ok, {nodes - 1, bytes - cost}}
  end

  # Remaining leaves (pid/port/reference/function/tuple) are
  # refused by check_value/2 before rendering; charge a
  # conservative bounded fallback (mirroring
  # envelope_key_byte_cost/1) rather than 0 so no fallback text
  # escapes accounting (F-31).
  defp count_envelope_nodes(_value, what, _depth, {nodes, bytes}) do
    if 2_500 > bytes, do: byte_budget_error(what), else: {:ok, {nodes - 1, bytes - 2_500}}
  end

  defp count_envelope_list([], what, _depth, {_nodes, bytes} = remaining) do
    # An exhausted/negative byte remainder is a refusal, not ok:
    # unchecked -32 reserves below could otherwise return ok with
    # a negative remainder out of an empty container.
    if bytes < 0, do: byte_budget_error(what), else: {:ok, remaining}
  end

  defp count_envelope_list([head | tail], what, depth, {nodes, bytes}) when is_list(tail) do
    cond do
      nodes <= 0 ->
        node_budget_error(what)

      # The -32 <item> markup reserve must fit before it is charged.
      bytes < 32 ->
        byte_budget_error(what)

      true ->
        # -32 reserves the <item type="…">…</item> markup (F-6).
        case count_envelope_nodes(head, what, depth + 1, {nodes - 1, bytes - 32}) do
          {:ok, rem} -> count_envelope_list(tail, what, depth, rem)
          {:error, _} = error -> error
        end
    end
  end

  # An improper tail is refused here (check_value/2 also refuses
  # it): returning ok charged nothing for the tail, so a
  # shared-DAG payload built from improper tails escaped the
  # budget pre-pass that claims to bound traversal (F-7).
  defp count_envelope_list(_improper, what, _depth, _remaining), do: byte_budget_error(what)

  # Keys render inside name="…" attributes via xattr/1, so they
  # charge the attribute escaping (including "), not text escaping.
  defp envelope_key_byte_cost(key) when is_binary(key), do: attr_escaped_byte_size(key)

  defp envelope_key_byte_cost(key) when is_atom(key),
    do: key |> Atom.to_string() |> attr_escaped_byte_size()

  defp envelope_key_byte_cost(key) when is_list(key) do
    # Charge up to 6 bytes per codepoint (F-31/F-5): length/1
    # undercounts multibyte charlist keys, and the widest
    # attribute expansion (&quot;) is 6 bytes per codepoint.
    if charlist_string?(key), do: length(key) * 6, else: 2_500
  end

  defp envelope_key_byte_cost(key) when is_float(key) do
    <<_sign::1, exp::11, _frac::52>> = <<key::float>>
    if exp == 2047, do: byte_size(inspect(key)), else: byte_size(float_repr(key))
  end

  defp envelope_key_byte_cost(key) when is_integer(key), do: integer_digit_estimate(key)
  defp envelope_key_byte_cost(_key), do: 2_500

  defp check_value(value, what) when is_binary(value), do: check_representable(value, what)

  defp check_value(value, what) when is_float(value) do
    <<_sign::1, exp::11, _frac::52>> = <<value::float>>

    if exp == 2047 do
      {:error, "#{what} is not representable as text: #{SafeText.bounded_inspect(value)}"}
    else
      :ok
    end
  end

  # Structs mirror KeptTools.jsonable/1 exactly: temporals render
  # as ISO strings; every other struct (URI/Decimal-like included,
  # String.Chars or not) renders as its plain fields, checked
  # field-wise so unrepresentable leaves fail closed by name.
  defp check_value(%_{} = value, what) do
    if temporal_struct?(value) do
      check_representable(safe_chars_text(value), what)
    else
      check_value(struct_plain_map(value), what)
    end
  end

  defp check_value(value, what) when is_map(value) do
    Enum.reduce_while(value, :ok, fn {k, v}, :ok ->
      with :ok <- check_key(k, what),
           :ok <- check_value(v, "#{what}.#{path_key(k)}") do
        {:cont, :ok}
      else
        error -> {:halt, error}
      end
    end)
  end

  defp check_value(value, what)
       when is_atom(value) and not is_nil(value) and not is_boolean(value),
       do: check_representable(Atom.to_string(value), what)

  # Integers render faithfully as numbers within the shared byte
  # budget (preserving the JSON twin's numeric type, F-8); beyond
  # it the envelope is refused by name instead of silently
  # corrupting the value to a "..." string.
  defp check_value(value, what) when is_integer(value) do
    if integer_over_budget?(value, @xml_max_bytes) do
      {:error,
       "#{what} is not representable as text: integer exceeds the XML envelope byte budget"}
    else
      :ok
    end
  end

  defp check_value(value, what) when is_list(value), do: check_list_value(value, what, 0)

  # Values with no String.Chars rendering (pid/port/reference/
  # function/tuple) would crash xml_field/xml_item's to_string/1
  # fallback; refuse them by name so callers get {:error, _}.
  defp check_value(value, what)
       when is_pid(value) or is_port(value) or is_reference(value) or is_function(value) or
              is_tuple(value),
       do: {:error, "#{what} is not representable as text: #{SafeText.bounded_inspect(value)}"}

  defp check_value(value, _what) when is_nil(value) or is_boolean(value), do: :ok

  defp check_value(value, what),
    do: {:error, "#{what} is not representable as text: #{SafeText.bounded_inspect(value)}"}

  # Struct twins mirror KeptTools.jsonable/1 (F-3): temporals render
  # as ISO strings; every other struct renders as its plain fields.
  defp temporal_struct?(%DateTime{}), do: true
  defp temporal_struct?(%NaiveDateTime{}), do: true
  defp temporal_struct?(%Date{}), do: true
  defp temporal_struct?(%Time{}), do: true
  defp temporal_struct?(_other), do: false

  defp struct_plain_map(value) do
    if is_atom(value.__struct__), do: Map.from_struct(value), else: Map.delete(value, :__struct__)
  end

  # Returns {:ok, plain} | {:error, _}: a forged temporal top-level
  # payload (safe_chars_text/1 nil on raise) refuses with {:error, _}
  # like nested forged temporals (F-8), never fabricates %{"value" => ""}.
  defp top_level_plain(%_{} = value) do
    if temporal_struct?(value) do
      case safe_chars_text(value) do
        nil ->
          {:error,
           "event payload is not representable as text: #{SafeText.bounded_inspect(value)}"}

        text ->
          {:ok, %{"value" => text}}
      end
    else
      {:ok, struct_plain_map(value)}
    end
  end

  defp top_level_plain(payload), do: {:ok, payload}

  # Top-level only: nested "xml" fields are payload, not the
  # envelope's own twin (pre-W4 deleted only the top-level key).
  defp strip_top_xml_keys(%{} = value), do: value |> Map.delete("xml") |> Map.delete(:xml)

  # Temporals render in ISO8601, matching KeptTools.jsonable/1's
  # twin (String.Chars would give the space-separated form, so the
  # JSON and XML twins would disagree on the same value).
  # Forged temporals (e.g. %Date{year: "x"}) make to_iso8601/1 raise
  # FunctionClauseError; degrade to nil like the generic clause so
  # callers refuse with {:error, _} instead of raising (F-36).
  defp safe_chars_text(%DateTime{} = value) do
    DateTime.to_iso8601(value)
  rescue
    _ -> nil
  catch
    _, _ -> nil
  end

  defp safe_chars_text(%NaiveDateTime{} = value) do
    NaiveDateTime.to_iso8601(value)
  rescue
    _ -> nil
  catch
    _, _ -> nil
  end

  defp safe_chars_text(%Date{} = value) do
    Date.to_iso8601(value)
  rescue
    _ -> nil
  catch
    _, _ -> nil
  end

  defp safe_chars_text(%Time{} = value) do
    Time.to_iso8601(value)
  rescue
    _ -> nil
  catch
    _, _ -> nil
  end

  defp safe_chars_text(value) do
    case String.Chars.impl_for(value) do
      nil -> nil
      _ -> to_string(value)
    end
  rescue
    _ -> nil
  catch
    _, _ -> nil
  end

  # Bounded key rendering for error paths: interpolating the raw
  # key copies a huge binary key at every nesting level (quadratic
  # in key size) and materialises a huge integer key's full decimal
  # text (check_key/2 passes integers unconditionally). Truncate
  # binary-ish keys and refuse oversized integers by magnitude,
  # mirroring field_name/1's bounded rendering.
  @path_key_max 100

  defp path_key(k) when is_binary(k), do: truncate_path_key(k)
  defp path_key(k) when is_atom(k), do: k |> to_string() |> truncate_path_key()

  defp path_key(k) when is_integer(k),
    do: if(integer_over_budget?(k, @path_key_max), do: "...", else: Integer.to_string(k))

  defp path_key(k) when is_float(k) do
    <<_s::1, exp::11, _f::52>> = <<k::float>>
    if exp == 2047, do: inspect(k), else: to_string(k)
  end

  defp path_key(k) when is_list(k),
    do:
      if(charlist_string?(k),
        do: k |> List.to_string() |> truncate_path_key(),
        else: SafeText.bounded_inspect(k)
      )

  defp path_key(k), do: SafeText.bounded_inspect(k)

  defp truncate_path_key(text) when byte_size(text) <= @path_key_max, do: text

  defp truncate_path_key(text) do
    text
    |> binary_part(0, @path_key_max)
    |> SafeText.sanitize_binary()
    |> String.slice(0, @path_key_max)
  end

  # Keys become XML attribute names via xattr/1, which escapes
  # only &<>" — an unrepresentable key must be refused here by
  # name, not discovered as an opaque parse_ok failure.
  defp check_key(k, what) when is_binary(k), do: check_representable(k, "#{what} key")
  defp check_key(k, what) when is_atom(k), do: check_representable(to_string(k), "#{what} key")

  defp check_key(k, what) when is_float(k) do
    <<_s::1, exp::11, _f::52>> = <<k::float>>

    if exp == 2047,
      do: {:error, "#{what} key is not representable as text: #{SafeText.bounded_inspect(k)}"},
      else: check_representable(to_string(k), "#{what} key")
  end

  # Huge int keys are refused (F-29): rendering them as "..." would
  # collide duplicate fields in the XML twin while the JSON twin
  # suffixes them uniquely, diverging the twins.
  defp check_key(k, what) when is_integer(k) do
    if integer_over_budget?(k, 2000) do
      {:error, "#{what} key is not representable as text: #{SafeText.bounded_inspect(k)}"}
    else
      :ok
    end
  end

  defp check_key(k, what) when is_list(k) do
    if charlist_string?(k),
      do: check_representable(List.to_string(k), "#{what} key"),
      else: {:error, "#{what} key is not representable as text: #{SafeText.bounded_inspect(k)}"}
  end

  defp check_key(k, what),
    do: {:error, "#{what} key is not representable as text: #{SafeText.bounded_inspect(k)}"}

  # Lists validate element-wise and render as numeric arrays on
  # both twins (see CosmoHost.KeptTools.jsonable/1), including
  # printable charlists: charlist-as-string applies to keys
  # only (check_key/2, field_name/1), never to values.
  defp charlist_string?([]), do: false
  defp charlist_string?(value) when is_list(value), do: charlist_string?(value, 0)
  defp charlist_string?([], _n), do: true

  defp charlist_string?([c | tail], n)
       when is_integer(c) and n < 5000 and is_list(tail),
       do: xml_printable_char?(c) and charlist_string?(tail, n + 1)

  defp charlist_string?(_other, _n), do: false

  defp xml_printable_char?(c) do
    c in [0x9, 0xA, 0xD] or (c >= 0x20 and c <= 0xD7FF) or
      (c >= 0xE000 and c <= 0xFFFD) or (c >= 0x10000 and c <= 0x10FFFF)
  end

  defp check_list_value([], _what, _i), do: :ok

  defp check_list_value([v | tail], what, i) when is_list(tail) do
    case check_value(v, "#{what}[#{i}]") do
      :ok -> check_list_value(tail, what, i + 1)
      error -> error
    end
  end

  defp check_list_value(_improper, what, _i),
    do: {:error, "#{what} is not representable as text: improper list"}

  # Reject by bit-length digit estimate instead of computing
  # Integer.pow(10, budget) (mirrors CosmoHost.SafeText).
  defp integer_digit_estimate(term), do: div(integer_bit_length(abs(term)) * 30103, 100_000) + 1

  defp integer_over_budget?(term, budget) do
    budget <= 0 or integer_digit_estimate(term) > budget
  end

  # O(size): one C-level binary_encode_unsigned pass, then the
  # leading byte — never repeated 20-bit bsr copies of a huge bignum.
  defp integer_bit_length(0), do: 1

  defp integer_bit_length(n) do
    bin = :binary.encode_unsigned(n)
    <<first::8, _rest::binary>> = bin
    (byte_size(bin) - 1) * 8 + small_bit_length(first)
  end

  defp small_bit_length(0), do: 1
  defp small_bit_length(n), do: small_bit_length(n, 0)
  defp small_bit_length(0, acc), do: acc
  defp small_bit_length(n, acc), do: small_bit_length(Bitwise.bsr(n, 1), acc + 1)
end
