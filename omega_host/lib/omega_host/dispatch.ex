defmodule OmegaHost.Dispatch do
  @moduledoc """
  Work-order origination for the `dispatch` kept tool (Cosmo Tool
  Manipulation W3) — the Session Provider seam, replicated host-side.

  The origination write is the one `session-provider/`'s
  `Provider._create_dispatch` performs (extracted verbatim from the
  production bridge, census I-1/I-2/I-3/I-7), bound to the plane the
  host already holds credentials for:

    * the work order row in the **plane ledger** — `dispatches` in
      Databend database `kanbanos_bridge` on the Texas plane, via
      `OmegaHost.Continuum.Ledger` (the same endpoint, database and
      `omega_plane` role the continuum ledger uses);
    * the two origination events in the `events` table
      (`job.stage`, then `dispatch.intent` carrying the prompt),
      each with the provider's XML event envelope stamped into its
      payload before anything persists (fail-closed, events.py);
    * a **flow copy** of each event published to JetStream stream
      `KANBANOS_BRIDGE`, subject `kb.event.<dispatch_id>` — the
      stream the production bridge on the Muse VM consumes from
      (ack-after-persist, in order), via
      `OmegaHost.Continuum.Flow.publish_bridge_event/2`.

  The dispatch is asynchronous store-and-forward: origination
  returns the receipt immediately and never waits for a seat.

  Bounds, enforced in the host before any write (provider parity):

    * in-flight bound `#{3}` — dispatches in QUEUED / CLAIMED /
      RUNNING / WAITING_HITL; a 4th concurrent origination is
      refused cleanly, naming the bound;
    * hourly bound `#{10}` — the provider's MAX_PER_HOUR;
    * `idempotency_key` deduplicates: a repeat origination with the
      same key returns the original receipt, no second work order.

  Every origination outcome — success, duplicate, bounded refusal —
  writes a telemetry record through `OmegaHost.Telemetry` (the
  host's Ledger/Telemetry path), in addition to the kept-tool
  invocation telemetry `KeptTools.run/2` already writes.

  The prompt structuring (`structure_prompt/3`), the quarantine
  scan, the event envelope and the canonical (C14N) prompt hash
  below are faithful Elixir ports of
  `session-provider/src/muse_session_provider/xml_hooks.py`; the
  test suite pins them against reference vectors produced by the
  Python code itself. The XSD validation leg of `structure_prompt`
  is NOT replicated (the port keeps the parse-back check; produced
  bytes are identical except CRLF/CR in the task, normalized to LF
  in the CDATA — the same normalization XML parsing/C14N apply —
  while the intent payload retains the original task bytes).
  The HTTP-layer legs ARE replicated host-side: origination
  requires an explicit caller identity (never a hardcoded
  impersonation), wonder requires a caller-supplied reason, and a
  host kill switch (app env `:kill_switch_path`, env
  `OMEGA_DISPATCH_KILL_SWITCH`, or that file's presence) refuses
  origination before any write.

  Atomicity/bounds honesty: the ledger row and the JetStream copy
  live in two stores and cannot be atomic. Origination therefore
  (a) derives `dispatch_id` deterministically from the
  idempotency key, so a retry on any host targets the same id
  instead of minting a second distinct work order, (b) never
  deletes an event row (or the dispatch row) once a publish has
  been acked or its outcome is ambiguous (e.g. a client timeout
  after a server-side publish) — those rows are preserved for
  reconciliation and a same-key retry returns the original id,
  and (c) only rolls back rows that were never published.
  Counts are read from the shared ledger table, so external
  writers are counted; the origination lock is cluster-wide
  (one :global name on every host), and after inserting, the
  counts are rechecked before any publish — a write that raced
  the bound on another host is rolled back unpublished and
  refused, so cooperating hosts never persist beyond the bounds
  (deterministic ids additionally keep any race to one
  dispatch_id per idempotency key).
  """

  alias OmegaHost.Continuum.{Flow, Ledger}
  alias OmegaHost.Telemetry

  @max_in_flight 3
  @max_per_hour 10
  @max_prompt_bytes 65_536
  @in_flight_states ["QUEUED", "CLAIMED", "RUNNING", "WAITING_HITL"]
  @roster_seats ["ember", "wonder", "haiku", "spark"]
  @max_idempotency_key_bytes 128
  @max_caller_bytes 64
  @aedt_offset_seconds 11 * 3600
  @contract_version "1.0.0"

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
  def originate(seat, task, idempotency_key, opts \\ []) do
    # Input validation runs FIRST, so an unknown seat / empty task /
    # bad idempotency key / missing wonder reason gets its precise
    # error even when the ledger is disabled or no caller was given;
    # the kill switch, caller and ledger gates then apply to inputs
    # that are otherwise valid.
    with :ok <- validate(seat, task, idempotency_key, opts),
         :ok <- check_kill_switch(),
         {:ok, caller} <- validate_caller(Keyword.get(opts, :caller) || Keyword.get(opts, :principal)),
         :ok <- check_authenticated_caller(caller, opts),
         :ok <- check_seat_allowlist(caller, seat),
         :ok <- require_ledger() do
      idem = String.trim(idempotency_key)
      reason = reason_for(seat, opts)

      # Serialize the whole origination (idempotency + bounds checks,
      # ledger writes AND JetStream publishes) under the cluster-wide
      # lock: publishing outside the lock let a same-key retry observe
      # the persisted row and return a duplicate receipt before the
      # events were actually published (F-31). Publishes under the
      # lock are time-bounded (@publish_timeout_ms per event, F-68)
      # so the lock is never held across an unbounded network wait.
      with_origination_lock(fn ->
        case prepare_origination(seat, task, idem, caller, reason) do
          {:ok, {:duplicate, receipt}} -> {:ok, receipt}
          {:ok, {:prepared, prepared}} -> publish_if_lock_owned(prepared)
          {:error, _} = error -> error
        end
      end)
    end
  end

  defp reason_for(_seat, opts) do
    case Keyword.get(opts, :reason) do
      r when is_binary(r) -> if(String.valid?(r), do: String.trim(r), else: "")
      nil -> ""
      r when is_atom(r) or is_number(r) -> r |> to_string() |> then(&if(String.valid?(&1), do: String.trim(&1), else: ""))
      _ -> ""
    end
  end

  @doc "Host kill switch: env `OMEGA_DISPATCH_KILL_SWITCH=1`/path or app-env `:kill_switch_path` file present refuses origination."
  def check_kill_switch do
    path =
      System.get_env("OMEGA_DISPATCH_KILL_SWITCH_PATH") ||
        (:omega_host |> Application.get_env(__MODULE__, []) |> Keyword.get(:kill_switch_path))

    env_off = System.get_env("OMEGA_DISPATCH_KILL_SWITCH") in ["1", "true"]

    if env_off or (is_binary(path) and path != "" and File.exists?(Path.expand(path))) do
      {:error, "dispatch: origination kill switch is engaged on this host — no work order was originated"}
    else
      :ok
    end
  end

  defp validate_caller(caller) when is_binary(caller) do
    caller = String.trim(caller)

    if caller != "" and String.valid?(caller) and byte_size(caller) <= @max_caller_bytes and
         Regex.match?(~r/^[A-Za-z0-9][A-Za-z0-9._-]*$/, caller) do
      {:ok, caller}
    else
      {:error, "dispatch: caller (principal identity) is required, <=#{@max_caller_bytes} bytes, [A-Za-z0-9._-] — an authenticated principal is required; origination never defaults to a hardcoded caller"}
    end
  end

  defp validate_caller(_),
    do: {:error, "dispatch: caller (principal identity) is required — an authenticated principal is required; origination identity comes from the authenticated surface principal, never a hardcoded/default caller"}

  # When an authenticated principal is supplied (the connector
  # surface passes the token-derived principal), the asserted caller
  # must match it exactly — a caller-supplied identity can never
  # impersonate another principal (F-33). In-process host callers
  # may opt in with `require_authenticated_caller: true`.
  defp check_authenticated_caller(caller, opts) do
    case Keyword.get(opts, :authenticated_caller) do
      auth when is_binary(auth) ->
        if String.valid?(auth) and String.trim(auth) == caller do
          :ok
        else
          {:error, "dispatch: caller #{inspect(caller)} does not match the authenticated principal — caller identity is bound to the authenticated surface principal, never caller-asserted"}
        end

      nil ->
        if Keyword.get(opts, :require_authenticated_caller) do
          {:error, "dispatch: an authenticated caller is required — origination identity comes from the authenticated surface principal, not tool arguments"}
        else
          :ok
        end

      _ ->
        {:error, "dispatch: authenticated caller is malformed"}
    end
  end

  # F-60/F-67/F-70: per-principal seat allowlist. App-env
  # `OmegaHost.Dispatch, principal_seats: %{"principal" => [seats]}`
  # (string keys only — no atom lookup on a caller-supplied principal).
  # When no map is configured every seat is open, preserving the
  # pre-existing provider behaviour (wonder still requires a reason,
  # enforced in validate/4); refusing wonder by default made the
  # documented escalation seat unreachable on every deployment (F-70).
  # When a map IS configured it is closed: principal/seat must be
  # explicitly listed, wonder included. Map.fetch distinguishes a
  # listed principal with an empty seat list from an absent one.
  @doc false
  def check_seat_allowlist(caller, seat, allowed_map \\ :config) do
    allowed =
      case allowed_map do
        :config -> Application.get_env(:omega_host, __MODULE__, []) |> Keyword.get(:principal_seats)
        m -> m
      end

    cond do
      is_nil(allowed) ->
        :ok

      is_map(allowed) ->
        seats =
          case Map.fetch(allowed, caller) do
            {:ok, seats} when is_list(seats) -> seats
            _ -> []
          end

        if seat in seats,
          do: :ok,
          else: {:error, "dispatch: principal #{inspect(caller)} is not allowlisted for seat #{inspect(seat)} (principal_seats configured)"}

      true ->
        {:error, "dispatch: principal_seats is misconfigured (expected a map of principal => [seats]) — refusing origination fail-closed"}
    end
  end

  # F-58 fencing: never publish if the :global lock expired/was
  # lost mid-prepare (partition); preserve as publish_pending.
  defp publish_if_lock_owned(prepared) do
    if lock_still_owned?() do
      publish_prepared(prepared)
    else
      mark_result = mark_publish_pending(prepared.dispatch_id)
      note("publish_preserved", "origination lock lost before publish for #{prepared.dispatch_id}; rows preserved as publish_pending (mark: #{inspect(mark_result)})", prepared.correlation_id)
      {:error, publish_preserved_error(:lock_lost, mark_result, prepared.dispatch_id)}
    end
  end

  @doc false
  def lock_still_owned? do
    catch(:global.whereis_name({__MODULE__.OriginationLock, :cluster})) == self()
  end

  @lock_timeout_ms 30_000

  @doc false
  def with_origination_lock(fun) do
    # F-88: refcounted in the process dictionary — a nested
    # origination on the same pid must not delete the outer lock
    # on inner exit (or try to re-acquire a non-reentrant :global
    # lock). Only the outermost frame acquires/releases.
    depth_key = {__MODULE__, :origination_lock_depth}
    depth = Process.get(depth_key, 0)

    if depth > 0 do
      Process.put(depth_key, depth + 1)

      try do
        fun.()
      after
        Process.put(depth_key, depth)
      end
    else
      lock = {__MODULE__.OriginationLock, :cluster}

      case acquire_lock(lock, System.monotonic_time(:millisecond) + @lock_timeout_ms, 25) do
        :ok ->
          Process.put(depth_key, 1)

          try do
            fun.()
          after
            Process.delete(depth_key)
            owner = catch :global.whereis_name(lock)
            if owner == self(), do: :global.del_lock(lock)
          end

        {:error, _} = error ->
          error
      end
    end
  end

  defp acquire_lock(lock, deadline, delay) do
    cond do
      :global.set_lock(lock) ->
        :ok

      System.monotonic_time(:millisecond) >= deadline ->
        {:error, "dispatch: origination lock timeout — another origination is in progress"}

      true ->
        Process.sleep(min(delay, 500) + :rand.uniform(25))
        acquire_lock(lock, deadline, min(delay * 2, 500))
    end
  end

  defp validate(seat, task, idempotency_key, opts) do
    idem =
      if is_binary(idempotency_key) and String.valid?(idempotency_key),
        do: String.trim(idempotency_key),
        else: nil

    reason_opt = Keyword.get(opts, :reason)

    cond do
      seat not in @roster_seats ->
        {:error,
         "dispatch: unknown seat #{inspect(seat)} — the roster seats are #{Enum.join(@roster_seats, ", ")}"}

      is_binary(task) and not String.valid?(task) ->
        {:error, "dispatch: task is not valid UTF-8"}

      not is_binary(task) or String.trim(task) == "" ->
        {:error, "dispatch: task (the work-order text) is required"}

      byte_size(task) > @max_prompt_bytes ->
        {:error,
         "dispatch: task is #{byte_size(task)} bytes over the #{@max_prompt_bytes}-byte ceiling"}

      match?({:error, _}, check_representable(task, "task")) ->
        {:error, "dispatch: task contains characters that cannot be stored safely in the ledger (control/NUL/non-XML chars are refused)"}

      is_binary(idempotency_key) and not String.valid?(idempotency_key) ->
        {:error, "dispatch: idempotency_key is not valid UTF-8"}

      not is_binary(idempotency_key) or idem in [nil, ""] ->
        {:error, "dispatch: idempotency_key is required"}

      byte_size(idem) > @max_idempotency_key_bytes ->
        {:error, "dispatch: idempotency_key exceeds #{@max_idempotency_key_bytes} bytes"}

      not Regex.match?(~r/^[A-Za-z0-9][A-Za-z0-9._:\-]*$/, idem) ->
        {:error, "dispatch: idempotency_key must match [A-Za-z0-9][A-Za-z0-9._:-]* (bounded charset; it is stored and queried on every origination)"}

      is_binary(reason_opt) and not String.valid?(reason_opt) ->
        {:error, "dispatch: reason is not valid UTF-8"}

      not (is_nil(reason_opt) or is_binary(reason_opt) or is_atom(reason_opt) or is_number(reason_opt)) ->
        {:error, "dispatch: reason must be a string"}

      match?({:error, _}, check_representable(reason_for(seat, opts), "reason")) ->
        {:error, "dispatch: reason contains characters that cannot be stored safely in the ledger (control/NUL/non-XML chars are refused)"}

      seat == "wonder" and reason_for(seat, opts) == "" ->
        {:error, "dispatch: the wonder (escalation-only) seat requires a caller-supplied reason — none is auto-generated"}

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

  @doc "Deterministic dispatch_id from the idempotency key: retries on any host converge on one id, never a second distinct work order. Scoped by caller when one is given (F-75): the same key under a different principal derives a different id, so one principal cannot squat or observe another's origination."
  def dispatch_id_for_idempotency_key(idem, caller \\ nil) do
    material = if caller, do: "dispatch:#{caller}:#{idem}", else: "dispatch:#{idem}"
    "dsp-" <> (:crypto.hash(:sha256, material) |> Base.encode16(case: :lower) |> String.slice(0, 24))
  end

  defp correlation_for_idempotency_key(idem, caller \\ nil) do
    material = if caller, do: "correlation:#{caller}:#{idem}", else: "correlation:#{idem}"
    "corr-" <> (:crypto.hash(:sha256, material) |> Base.encode16(case: :lower) |> String.slice(0, 12))
  end

  defp prepare_origination(seat, task, idem, caller, reason) do
    case find_by_idempotency_key(idem, caller) do
      {:ok, %{"dispatch_id" => existing} = duplicate} ->
        case checked_duplicate_result(duplicate, caller, seat) do
          {:ok, {:duplicate, receipt}} ->
            note("duplicate_suppressed", "idempotency_key already originated #{existing}", duplicate["correlation_id"])
            {:ok, {:duplicate, receipt}}

          {:error, _} = error ->
            note("duplicate_incomplete", "idempotency_key bound to incomplete origination #{existing}", duplicate["correlation_id"])
            error
        end

      {:ok, nil} ->
        prepare_fresh(seat, task, idem, caller, reason)

      {:error, _} = error ->
        error
    end
  end

  defp prepare_fresh(seat, task, idem, caller, reason) do
    with {:ok, in_flight} <- count_in_flight(),
         :ok <- check_in_flight_bound(in_flight),
         {:ok, hourly} <- count_last_hour(),
         :ok <- check_hourly_bound(hourly) do
      persist_prepared(seat, task, idem, caller, reason)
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

  # Post-insert bound rechecks: the just-inserted row is included in
  # the recount, so exceeding the bound means count > max (filling
  # exactly to the bound is legitimate — F-31/F-36).
  @doc false
  def check_in_flight_bound_exceeded(n) when n > @max_in_flight do
    {:refused,
     "dispatch refused: in-flight bound exceeded (#{@max_in_flight}) — #{n} work orders are QUEUED/CLAIMED/RUNNING/WAITING_HITL after this insert; origination is bounded at #{@max_in_flight} concurrent"}
  end

  def check_in_flight_bound_exceeded(_n), do: :ok

  @doc false
  def check_hourly_bound_exceeded(n) when n > @max_per_hour do
    {:refused,
     "dispatch refused: hourly dispatch bound exceeded (#{@max_per_hour}) — the provider's MAX_PER_HOUR"}
  end

  def check_hourly_bound_exceeded(_n), do: :ok

  defp persist_prepared(seat, task, idem, caller, reason) do
    dispatch_id = dispatch_id_for_idempotency_key(idem, caller)
    correlation = correlation_for_idempotency_key(idem, caller)
    ts = now_iso()
    # F-91: a trailing backslash in a lit() column is ambiguous under
    # the endpoint's backslash-escape mode — strip it from title/reason.
    reason = String.trim_trailing(reason, "\\")
    title = task |> first_line_text() |> String.slice(0, 200) |> String.trim_trailing("\\")

    meta = %{
      "dispatch_id" => dispatch_id,
      "correlation_id" => correlation,
      "tier" => seat,
      "caller" => caller,
      "title" => title,
      "reason" => reason,
      "board_ref" => ""
    }

    with {:ok, prompt_xml} <- structure_prompt("dispatch", task, meta),
         hash <- canonical_prompt_hash(prompt_xml),
         record <- %{
           "dispatch_id" => dispatch_id,
           "correlation_id" => correlation,
           "idempotency_key" => idem,
           "caller" => caller,
           "title" => title,
           "tier" => seat,
           "reason" => reason,
           "board_ref" => "",
           "status" => "QUEUED",
           "stage" => "queued",
           "claimed_by" => "",
           "version" => 1,
           "created_at" => ts,
           "updated_at" => ts,
           "completed_at" => "",
           "summary" => ""
         },
         :ok <- persist_dispatch(record),
         {:ok, stage_event} <-
           persist_event(dispatch_id, "job.stage", "bridge", %{
             "status" => "QUEUED",
             "stage" => "queued",
             "version" => 1
           }),
         intent <-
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
           |> maybe_put_quarantine(task),
         {:ok, intent_event} <- persist_event(dispatch_id, "dispatch.intent", caller, intent),
         # Post-insert bound recheck: a cooperating writer on another
         # host races between the pre-check counts and this insert;
         # if the shared ledger now exceeds a bound, roll back these
         # still-unpublished rows below and refuse, so no dispatch
         # persists beyond MAX_IN_FLIGHT/MAX_PER_HOUR.
         {:ok, in_flight} <- count_in_flight(),
         :ok <- check_in_flight_bound_exceeded(in_flight),
         {:ok, hourly} <- count_last_hour(),
         :ok <- check_hourly_bound_exceeded(hourly) do
      {:ok,
       {:prepared,
        %{
          dispatch_id: dispatch_id,
          correlation_id: correlation,
          seat: seat,
          idempotency_key: idem,
          events: [stage_event, intent_event]
        }}}
    else
      {:duplicate, duplicate} ->
        # A row with this deterministic id appeared between the
        # idempotency check and our insert (F-37): preserve it and
        # its state — never DELETE/re-insert over a claimed row.
        case checked_duplicate_result(duplicate, caller, seat) do
          {:ok, {:duplicate, receipt}} ->
            note("duplicate_suppressed", "dispatch_id #{dispatch_id} already exists", duplicate["correlation_id"] || correlation)
            {:ok, {:duplicate, receipt}}

          {:error, _} = error ->
            note("duplicate_incomplete", "dispatch_id #{dispatch_id} already exists but is incomplete", duplicate["correlation_id"] || correlation)
            error
        end

      {:refused, reason} ->
        # Nothing was published yet, so rolling back these rows
        # cannot orphan a stream copy. A failed rollback is surfaced,
        # never swallowed: the partial rows are preserved and a
        # retry returns the preserved dispatch_id (F-34).
        case rollback_origination(dispatch_id, correlation) do
          :ok -> note("refused", reason, correlation); {:error, reason}
          {:error, rb} -> {:error, "dispatch: bound refused (#{reason}) AND rollback of partial origination #{dispatch_id} failed (#{inspect(rb)}) — partial rows preserved for reconciliation; retry with the same idempotency_key returns the preserved dispatch_id"}
        end

      {:error, reason} ->
        # Roll back any partial origination: a QUEUED row left behind
        # by a failed persist would count against the in-flight bound
        # forever and make a retry with the same idempotency_key
        # return duplicate_suppressed for events that never reached
        # the bridge. Deleting the rows frees both the bound slot and
        # the key, so the caller can simply retry. A failed rollback
        # is surfaced in the returned error, never swallowed (F-34).
        msg = if(is_binary(reason), do: "dispatch: " <> reason, else: "dispatch: #{inspect(reason)}")

        case rollback_origination(dispatch_id, correlation) do
          :ok -> {:error, msg}
          {:error, rb} -> {:error, msg <> " — rollback of partial origination #{dispatch_id} ALSO failed (#{inspect(rb)}); partial rows preserved for reconciliation and the idempotency_key remains bound to #{dispatch_id}"}
        end
    end
  end

  # A preserved duplicate is incomplete when fewer than the two
  # origination events were persisted and it is not already marked
  # publish_pending (F-48): reporting success for it would claim an
  # origination whose events were never published.
  @doc false
  # F-57: publish_pending is always incomplete — its intent was
  # never confirmed delivered, so a duplicate receipt must not be
  # reported as success regardless of how many events persisted.
  def duplicate_incomplete?(stage, event_count) when is_integer(event_count),
    do: stage == "publish_pending" or event_count < 2

  def duplicate_incomplete?(stage, events) when is_list(events),
    do: stage == "publish_pending" or not origination_events_complete?(events)

  @doc false
  def duplicate_result(duplicate, events) when is_list(events) do
    if duplicate_incomplete?(duplicate["stage"], events) do
      {:error,
       "dispatch: idempotency_key already bound to incomplete origination #{duplicate["dispatch_id"]} (stage=#{duplicate["stage"]}, origination events job.stage seq 1 / dispatch.intent seq 2 not both present: #{inspect(events)}) — partial rows preserved for reconciliation and occupying an in-flight slot; the origination was never completed/published, so no success receipt is returned"}
    else
      {:ok, {:duplicate, duplicate_receipt(duplicate)}}
    end
  end

  def duplicate_result(duplicate, event_count) do
    if duplicate_incomplete?(duplicate["stage"], event_count) do
      {:error,
       "dispatch: idempotency_key already bound to incomplete origination #{duplicate["dispatch_id"]} (stage=#{duplicate["stage"]}, #{event_count} event(s) persisted) — partial rows preserved for reconciliation and occupying an in-flight slot; the origination was never completed/published, so no success receipt is returned"}
    else
      {:ok, {:duplicate, duplicate_receipt(duplicate)}}
    end
  end

  # F-76: completeness is the specific origination pair (job.stage at
  # seq 1 and dispatch.intent at seq 2), not a raw event count — extra
  # bridge events on an incomplete origination must not mint success.
  defp origination_events_complete?(events) do
    pairs =
      Enum.map(events, fn
        [seq, cls | _] -> {to_int(seq), to_string(cls)}
        %{seq: seq, class: cls} -> {to_int(seq), to_string(cls)}
        %{"seq" => seq, "event_class" => cls} -> {to_int(seq), to_string(cls)}
        _other -> {nil, nil}
      end)

    {1, "job.stage"} in pairs and {2, "dispatch.intent"} in pairs
  end

  # F-75: a duplicate receipt is only ever returned to its own
  # principal, for its own seat.
  @doc false
  def check_duplicate_binding(duplicate, caller, seat) do
    # F-87: fail closed on missing ownership — a legacy/provider row
    # with nil/empty caller or tier is never claimable by any
    # principal (its dispatch_id/correlation/status must not leak).
    cond do
      duplicate["caller"] in [nil, ""] ->
        {:error,
         "dispatch: idempotency_key is bound to an origination with no recorded caller — refusing to return its receipt fail-closed (retry under the originating principal's reconciled row or with a fresh key)"}

      duplicate["caller"] != caller ->
        {:error,
         "dispatch: idempotency_key is already bound to a different caller — refusing to return another principal's receipt (cross-principal idempotency reuse is refused; retry under the originating principal or with a fresh key)"}

      duplicate["tier"] in [nil, ""] ->
        {:error,
         "dispatch: idempotency_key is bound to an origination with no recorded seat/tier — refusing a mismatched duplicate fail-closed (retry with a fresh key)"}

      duplicate["tier"] != seat ->
        {:error,
         "dispatch: idempotency_key already bound to a different seat #{inspect(duplicate["tier"])} for this caller — refusing a mismatched duplicate (retry with the original seat or a fresh key)"}

      true ->
        :ok
    end
  end

  defp checked_duplicate_result(duplicate, caller, seat) do
    with :ok <- check_duplicate_binding(duplicate, caller, seat),
         {:ok, events} <- origination_events(duplicate["dispatch_id"]) do
      duplicate_result(duplicate, events)
    else
      {:error, reason} when is_binary(reason) ->
        {:error, reason}

      {:error, reason} ->
        {:error,
         "dispatch: cannot verify completeness of existing origination #{duplicate["dispatch_id"]} (#{inspect(reason)}) — refusing to report success for a possibly incomplete origination"}
    end
  end

  defp origination_events(dispatch_id) do
    sql =
      "SELECT seq, event_class FROM events WHERE dispatch_id = '#{sql_escape(dispatch_id)}' ORDER BY seq"

    case Ledger.query(sql) do
      {:ok, rows} when is_list(rows) -> {:ok, rows}
      {:ok, _other} -> {:error, :bad_ledger_response}
      {:error, _} = error -> error
    end
  end

  defp duplicate_receipt(d) do
    %{
      "tool" => "dispatch",
      "dispatch_id" => d["dispatch_id"],
      "status" => d["status"],
      "stage" => d["stage"],
      "correlation_id" => d["correlation_id"],
      "duplicate_suppressed" => true,
      "publish_pending" => d["stage"] == "publish_pending",
      "note" =>
        if d["stage"] == "publish_pending" do
          "idempotency_key already originated this work order, but its publish outcome was ambiguous/partial: the row is preserved NON-CLAIMABLE (stage=publish_pending) for reconciliation/republish — no second work order was created and the work order is not claimable as-is"
        else
          "idempotency_key already originated this work order; the original receipt is returned and no second work order was created"
        end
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

  # INSERT only — never DELETE-then-INSERT (F-37): a pre-existing row
  # with this deterministic id (claimed/running by the bridge) must
  # never be destroyed and resurrected as QUEUED v1. If the insert
  # collides, the existing row is returned as a duplicate instead.
  defp persist_dispatch(d) do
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

    case Ledger.exec(insert) do
      :ok ->
        :ok

      {:error, _} = error ->
        # F-87: only a row provably ours (same caller, tier AND
        # idempotency_key) is a duplicate — any other insert error
        # with a stale/foreign row present is the original error.
        case find_by_dispatch_id(d["dispatch_id"]) do
          {:ok, %{} = existing}
          when existing["caller"] == d["caller"] and existing["tier"] == d["tier"] and
                 existing["idempotency_key"] == d["idempotency_key"] ->
            {:duplicate, existing}

          _ ->
            error
        end
    end
  end

  @doc false
  def rollback_sql(dispatch_id) do
    id = sql_escape(dispatch_id)

    [
      "DELETE FROM events WHERE dispatch_id = '#{id}'",
      "DELETE FROM dispatches WHERE dispatch_id = '#{id}'"
    ]
  end

  defp rollback_origination(dispatch_id, correlation) do
    result =
      Enum.reduce_while(rollback_sql(dispatch_id), :ok, fn sql, :ok ->
        case Ledger.exec(sql) do
          :ok -> {:cont, :ok}
          {:error, _} = error -> {:halt, error}
        end
      end)

    case result do
      :ok ->
        note(
          "origination_rolled_back",
          "removed partial origination #{dispatch_id} after a persist/publish failure (no live QUEUED row remains; the idempotency_key is free for a retry)",
          correlation
        )

      {:error, reason} ->
        note(
          "origination_rollback_failed",
          "partial origination #{dispatch_id} could not be rolled back: #{inspect(reason)}",
          correlation
        )
    end

    result
  end

  @doc """
  Append one session/event record exactly as the provider's
  `emit_event` does: allocate `seq` as max(seq)+1 under the
  dispatch, stamp the XML envelope into the payload, insert the
  `events` row, then publish the flow copy to
  `kb.event.<dispatch_id>` (stream KANBANOS_BRIDGE) and report the
  stream sequence from the JetStream ack.
  """
  # Ledger half of emit_event: allocate seq, stamp the envelope and
  # insert the events row, WITHOUT publishing. Origination persists
  # both events and publishes them in order under the lock (F-31
  # duplicate-visibility guard), each publish bounded by
  # @publish_timeout_ms (F-68) so the lock hold stays finite.
  defp persist_event(dispatch_id, class, author, payload) do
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
      {:ok, %{seq: seq, class: class, author: author, payload: payload, ts: ts}}
    end
  end

  def emit_event(dispatch_id, class, author, payload) do
    with {:ok, event} <- persist_event(dispatch_id, class, author, payload),
         event = Map.put(event, :dispatch_id, dispatch_id),
         {:ok, stream_seq} <- publish_persisted_event(event) do
      {:ok, %{"class" => class, "seq" => event.seq, "stream_seq" => stream_seq, "ts" => event.ts}}
    end
  end

  # Publish one persisted event. A failed publish NEVER deletes the
  # events row: on a timeout the stream copy may exist, so deleting
  # would orphan it (and lose the ledger copy needed to reconcile).
  # Per-event publish bound while the origination lock is held
  # (F-68): two events worst-case hold the lock ~2x this, well
  # inside the 30s lock-acquisition deadline of concurrent callers.
  @publish_timeout_ms 5_000

  defp publish_persisted_event(%{seq: seq, class: class, author: author, payload: payload, ts: ts} = event) do
    dispatch_id = event[:dispatch_id]

    payload = %{
      "dispatch_id" => dispatch_id,
      "seq" => seq,
      "class" => class,
      "author" => author,
      "payload" => payload,
      "ts" => ts
    }

    try do
      Flow.publish_bridge_event("kb.event." <> dispatch_id, payload, timeout: @publish_timeout_ms)
    catch
      :exit, _ -> {:error, :timeout}
    end
  end

  # Publish the persisted origination events in order, INSIDE the
  # origination lock (F-31 guard; each publish bounded by
  # @publish_timeout_ms, F-68). Rollback happens only when nothing was acked
  # and the failure is definite (no ack, known not stored); once any
  # publish is acked — or the outcome is ambiguous — the ledger rows
  # are preserved for reconciliation, never deleted.
  defp publish_prepared(prepared) do
    result =
      Enum.reduce_while(prepared.events, {:ok, []}, fn event, {:ok, acc} ->
        event = Map.put(event, :dispatch_id, prepared.dispatch_id)

        case publish_persisted_event(event) do
          {:ok, stream_seq} ->
            {:cont,
             {:ok,
              acc ++
                [%{"class" => event.class, "seq" => event.seq, "stream_seq" => stream_seq, "ts" => event.ts}]}}

          {:error, reason} ->
            {:halt, {:error, reason, acc}}
        end
      end)

    case result do
      {:ok, events} ->
        note("ok", "originated #{prepared.dispatch_id} for seat #{prepared.seat}", prepared.correlation_id)

        {:ok,
         %{
           "tool" => "dispatch",
           "dispatch_id" => prepared.dispatch_id,
           "status" => "QUEUED",
           "stage" => "queued",
           "seat" => prepared.seat,
           "tier" => prepared.seat,
           "priority" => "normal",
           "correlation_id" => prepared.correlation_id,
           "idempotency_key" => prepared.idempotency_key,
           "duplicate_suppressed" => false,
           "contract_version" => @contract_version,
           "events" => events,
           "note" =>
             "async store-and-forward: the work order is recorded in the plane ledger (kanbanos_bridge.dispatches) and its events are on JetStream stream KANBANOS_BRIDGE (kb.event.>); the production bridge claims it asynchronously — dispatch does not wait for completion"
         }}

      {:error, reason, published} ->
        if published == [] and not ambiguous_publish_error?(reason) do
          case rollback_origination(prepared.dispatch_id, prepared.correlation_id) do
            :ok ->
              {:error,
               "dispatch: publish failed before any ack (#{inspect(reason)}) — unpublished rows rolled back; retry with the same idempotency_key"}

            {:error, rb} ->
              {:error,
               "dispatch: publish failed before any ack (#{inspect(reason)}) AND rollback of #{prepared.dispatch_id} failed (#{inspect(rb)}) — partial rows preserved for reconciliation; retry with the same idempotency_key returns the preserved dispatch_id"}
          end
        else
          # Partial ack (an earlier event reached JetStream, a later
          # one did not) or an ambiguous outcome: the rows cannot be
          # deleted (the stream copy exists), but they must not be
          # claimable as-is — a bridge claiming the ledger row would
          # see stage "queued" without its intent event delivered.
          # Mark the row explicitly non-claimable (F-35) and preserve
          # it for reconciliation/republish instead.
          mark_result = mark_publish_pending(prepared.dispatch_id)

          note(
            "publish_preserved",
            "publish outcome ambiguous/partial for #{prepared.dispatch_id} (#{inspect(reason)}); rows preserved as publish_pending (non-claimable) for reconciliation (mark: #{inspect(mark_result)})",
            prepared.correlation_id
          )

          {:error, publish_preserved_error(reason, mark_result, prepared.dispatch_id)}
        end
    end
  end

  # Mark a partially/ambiguously published origination
  # non-claimable: stage_name "publish_pending" is outside the
  # bridge's claimable "queued" stage, so no seat can claim work
  # whose intent event may not have been delivered (F-35). The row
  # and its events stay preserved for reconciler republish.
  # Only claim publish_pending/NON-CLAIMABLE when the marking UPDATE
  # actually succeeded (F-49); on failure the row may still be queued.
  @doc false
  def publish_preserved_error(reason, mark_result, dispatch_id) do
    case mark_result do
      :ok ->
        "dispatch: publish outcome ambiguous or partially acked (#{inspect(reason)}) — ledger rows preserved as publish_pending (NON-CLAIMABLE, stage=publish_pending) for reconciliation/republish; retry with the same idempotency_key returns the original dispatch_id, it does not re-claim the work order"

      {:error, mark_reason} ->
        "dispatch: publish outcome ambiguous or partially acked (#{inspect(reason)}) AND marking #{dispatch_id} publish_pending failed (#{inspect(mark_reason)}) — ledger rows preserved but the row may still be stage=queued and CLAIMABLE despite a partial/ambiguous publish; urgent reconciliation required, do not assume non-claimable; retry with the same idempotency_key returns the original dispatch_id"
    end
  end

  defp mark_publish_pending(dispatch_id) do
    Ledger.exec(
      "UPDATE dispatches SET stage_name = 'publish_pending', updated_at = #{lit(now_iso())} " <>
        "WHERE dispatch_id = '#{sql_escape(dispatch_id)}'"
    )
  end

  # Definite non-publish failures: no connection, a JetStream
  # error ack rejecting the publish, or a bad ack. Anything else
  # (timeout, transport error) may mean the stream stored the
  # copy, so it is treated as ambiguous and the rows are preserved
  # (as publish_pending above).
  # F-59: :bad_ack is NOT definite — an unrecognised ack shape may
  # mean the stream stored the copy with an ack we did not parse.
  # Only a proven non-publish (no connection, or JetStream's own
  # error ack rejecting the publish) is definite.
  @doc false
  def ambiguous_publish_error?(:flow_unavailable), do: false
  def ambiguous_publish_error?({:jetstream, _}), do: false
  def ambiguous_publish_error?(_reason), do: true

  defp next_seq(dispatch_id) do
    case Ledger.query("SELECT max(seq) AS m FROM events WHERE dispatch_id = '#{sql_escape(dispatch_id)}'") do
      {:ok, [[n] | _]} -> {:ok, to_int(n) + 1}
      {:ok, []} -> {:ok, 1}
      {:error, _} = error -> error
    end
  end

  # F-75: scoped by caller — a key only ever resolves within its own
  # principal, so another principal's key cannot leak its receipt to
  # this caller (nor squat-block it).
  defp find_by_idempotency_key(idem, caller) do
    sql =
      "SELECT dispatch_id, correlation_id, status, stage_name, caller, tier FROM dispatches " <>
        "WHERE idempotency_key = '#{sql_escape(idem)}' AND caller = '#{sql_escape(caller)}'"

    case Ledger.query(sql) do
      {:ok, [[id, correlation, status, stage, row_caller, tier] | _]} ->
        {:ok,
         %{
           "dispatch_id" => id,
           "correlation_id" => correlation,
           "status" => status,
           "stage" => stage,
           "caller" => row_caller,
           "tier" => tier
         }}

      {:ok, []} ->
        {:ok, nil}

      {:error, _} = error ->
        error
    end
  end

  defp find_by_dispatch_id(dispatch_id) do
    sql =
      "SELECT dispatch_id, correlation_id, status, stage_name, caller, tier, idempotency_key FROM dispatches " <>
        "WHERE dispatch_id = '#{sql_escape(dispatch_id)}'"

    case Ledger.query(sql) do
      {:ok, [[id, correlation, status, stage, row_caller, tier, idem] | _]} ->
        {:ok,
         %{
           "dispatch_id" => id,
           "correlation_id" => correlation,
           "status" => status,
           "stage" => stage,
           "caller" => row_caller,
           "tier" => tier,
           "idempotency_key" => idem
         }}

      {:ok, []} ->
        {:ok, nil}

      {:error, _} = error ->
        error
    end
  end

  defp count_in_flight do
    states = Enum.map_join(@in_flight_states, ",", &"'#{&1}'")

    case Ledger.query("SELECT count() FROM dispatches WHERE status IN (#{states})") do
      {:ok, [[n] | _]} -> {:ok, to_int(n)}
      {:ok, []} -> {:ok, 0}
      {:error, _} = error -> error
    end
  end

  # F-56: count by parsed instant in Elixir, not lexicographic
  # string comparison — rows written with different offsets/forms
  # (Z vs +11:00) miscompare as strings and would undercount.
  # Unparseable timestamps count toward the bound (fail-closed).
  # F-65: push a widened window predicate into SQL and bound the
  # rows returned, instead of selecting created_at for every row
  # and counting in Elixir. The widened cutoff (48h before now as
  # a UTC ISO string) is far enough back that any instant within
  # the last hour — at any UTC offset — has a lexicographically
  # greater wall-clock string; Elixir then applies the exact
  # parsed-instant count (F-56) to that bounded set only. Rows
  # older than the cutoff whose created_at is not even
  # timestamp-shaped are counted fail-closed by a SQL count()
  # (one number back, no row transfer).
  @hourly_window_back_seconds 48 * 3600
  @hourly_max_rows 10_001

  @doc false
  def hourly_window_cutoff(now_dt) do
    now_dt
    |> DateTime.add(-@hourly_window_back_seconds)
    |> DateTime.truncate(:second)
    |> DateTime.to_iso8601()
  end

  # F-90: lower bound (96h ago) for malformed-candidate counting.
  @doc false
  def hourly_malformed_floor(now_dt) do
    now_dt
    |> DateTime.add(-96 * 3600)
    |> DateTime.truncate(:second)
    |> DateTime.to_iso8601()
  end

  defp count_last_hour do
    now = DateTime.utc_now()
    cutoff = hourly_window_cutoff(now)

    malformed_floor = hourly_malformed_floor(now)

    with {:ok, rows} <-
           Ledger.query(
             "SELECT created_at FROM dispatches WHERE created_at >= '#{cutoff}' " <>
               "ORDER BY created_at DESC LIMIT #{@hourly_max_rows}"
           ),
         # F-90: malformed candidates are fetched ONLY from a bounded
         # recent slice [96h ago, 48h cutoff) and parsed in Elixir —
         # fetching every malformed row in history wedged origination
         # forever once 10 existed. The slice also catches
         # calendar-invalid-but-component-valid dates (Feb 29 non-leap)
         # that a LIKE predicate misses; valid old rows just don't count.
         {:ok, candidates} <-
           Ledger.query(
             "SELECT created_at FROM dispatches WHERE created_at >= '#{malformed_floor}' AND created_at < '#{cutoff}' " <>
               "ORDER BY created_at DESC LIMIT #{@hourly_max_rows}"
           ) do
      stamps = Enum.map(rows, fn [ts | _] -> ts; row -> row end)
      candidate_stamps = Enum.map(candidates, fn [ts | _] -> ts; row -> row end)

      # A full page means the window held >= the cap; fail closed
      # at max+1 so the bound refuses rather than undercounting.
      in_window =
        if length(stamps) >= @hourly_max_rows,
          do: @max_per_hour + 1,
          else: count_within_hour(stamps, now)

      malformed =
        if length(candidate_stamps) >= @hourly_max_rows,
          do: @max_per_hour + 1,
          else: Enum.count(candidate_stamps, &(parse_instant(&1) == :error))

      {:ok, in_window + malformed}
    else
      {:error, _} = error -> error
      {:ok, _other} -> {:error, :bad_ledger_response}
    end
  end

  # SQL OR-predicate matching timestamp-shaped created_at values whose
  # numeric components are out of range (therefore unparseable):
  # month 00/13-99, day 00/32-99 plus month-specific overflow days,
  # hour 24-99, minute/second 60-99. Only LIKE is used (already the
  # ledger dialect in use here); Elixir parse_instant is the arbiter.
  defp invalid_timestamp_predicate do
    pad = fn n -> n |> Integer.to_string() |> String.pad_leading(2, "0") end

    month =
      (["00"] ++ Enum.map(13..99, &pad.(&1)))
      |> Enum.map_join(" OR ", &"created_at LIKE '____-#{&1}-%'")

    day =
      (["00"] ++ Enum.map(32..99, &pad.(&1)))
      |> Enum.map_join(" OR ", &"created_at LIKE '____-__-#{&1}%'")

    month_day =
      for {m, d} <- [{"02", "30"}, {"02", "31"}, {"04", "31"}, {"06", "31"}, {"09", "31"}, {"11", "31"}],
          do: "created_at LIKE '____-#{m}-#{d}%'"

    hour = Enum.map_join(24..99, " OR ", &"created_at LIKE '#{String.duplicate("_", 11)}#{pad.(&1)}:%'")
    minute = Enum.map_join(60..99, " OR ", &"created_at LIKE '#{String.duplicate("_", 14)}#{pad.(&1)}:%'")
    second = Enum.map_join(60..99, " OR ", &"created_at LIKE '#{String.duplicate("_", 17)}#{pad.(&1)}%'")

    Enum.join([month, day, Enum.join(month_day, " OR "), hour, minute, second], " OR ")
  end

  @doc false
  def count_within_hour(created_ats, now_dt) do
    cutoff = DateTime.add(now_dt, -3600)

    Enum.count(created_ats, fn ts ->
      case parse_instant(ts) do
        {:ok, dt} -> DateTime.compare(dt, cutoff) != :lt
        :error -> true
      end
    end)
  end

  defp parse_instant(ts) when is_binary(ts) do
    case DateTime.from_iso8601(ts) do
      {:ok, dt, _offset} -> {:ok, dt}
      _ -> :error
    end
  end

  defp parse_instant(_), do: :error

  @doc """
  SQL string-literal escaping for the ledger HTTP endpoint:
  backslash doubled, quote doubled (the provider's form), plus
  control characters rendered as escapes so a crafted value cannot
  break out of the literal under either backslash mode (F-38).
  Caller/title/reason values are additionally validated
  representable before they ever reach here.
  """
  # F-61: exactly the provider's form. The \0/\n/\r/\t renderings
  # assumed the endpoint interprets backslash escapes; under
  # literal-backslash semantics they corrupt stored bytes (a real
  # newline becomes two characters, breaking payload JSON /
  # prompt_sha256). Control/NUL chars outside \t\n\r are refused
  # upstream by check_representable, and Jason escapes controls
  # inside JSON payloads, so literal pass-through is safe here.
  def sql_escape(s) do
    s
    |> to_string()
    |> String.replace("\\", "\\\\")
    |> String.replace("'", "''")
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
  end

  defp unique_hex, do: :crypto.strong_rand_bytes(6) |> Base.encode16(case: :lower)

  @doc """
  The provider's `now_iso` (runtime.py): AEDT (fixed UTC+11, per
  config.py) ISO-8601 at second precision.
  """
  def now_iso do
    DateTime.utc_now()
    |> DateTime.add(11 * 3600)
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
      is_binary(raw) and not String.valid?(raw) ->
        {:error, "prompt text is not valid UTF-8"}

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
    # XML line-end normalization converts CRLF/CR to LF while parsing,
    # so embed (and parse back) the LF-normalized text; otherwise any
    # task with \r\n or \r — which check_representable allows — would
    # fail the byte-identical parse-back check and be refused.
    raw = normalize_line_endings(raw)

    attrs =
      [ {"kind", "dispatch"}, {"version", @xml_hook_version} ] ++
        if_present(meta, "dispatch_id") ++
        for k <- ["correlation_id", "tier", "caller"], meta[k] not in [nil, ""], do: {k, meta[k]}

    attr_s = Enum.map_join(attrs, "", fn {k, v} -> ~s( #{k}="#{xattr(v)}") end)

    meta_fields = for k <- ["title", "reason", "board_ref"], meta[k] not in [nil, ""], do: {k, meta[k]}

    meta_xml =
      if meta_fields == [] do
        ""
      else
        "<meta>" <> Enum.map_join(meta_fields, "", fn {k, v} -> "<#{k}>#{xesc(v)}</#{k}>" end) <> "</meta>"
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
        Enum.map_join(constraints, "", &"<constraint>#{xesc(&1)}</constraint>") <> "</constraints>"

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
      "<prompt#{attr_s}>" <> meta_xml <> extra_xml <> "<raw>#{cdata(raw)}</raw>" <>
        intent_xml <> cons_xml <> acc_xml <> "</prompt>"

    case parse_back_raw(doc) do
      {:ok, ^raw} -> {:ok, doc}
      {:ok, _other} -> {:error, "structured prompt failed its parse-back check"}
      {:error, reason} -> {:error, "structured prompt does not parse: #{reason}"}
    end
  end

  @doc """
  Port of `canonical_prompt_hash`: SHA-256 over the C14N
  canonical form of the structured prompt.
  """
  def canonical_prompt_hash(xml_text) do
    xml_text
    |> canonicalize()
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end

  @doc """
  Canonical XML (C14N 1.0, without comments) for the hook
  documents' subset: no namespaces, no DTD. Attributes sorted by
  name, empty elements expanded, CDATA rendered as escaped text,
  text/attribute escaping per the C14N spec.
  """
  def canonicalize(xml_text) do
    {element, _rest} = :xmerl_scan.string(String.to_charlist(xml_text), quiet: true)
    c14n_element(element)
  end

  defp c14n_element({:xmlElement, name, _exp, _nsinfo, _ns, _parents, _pos, attrs, content, _lang, _base, _def}) do
    attr_s =
      attrs
      |> Enum.map(fn {:xmlAttribute, aname, _e, _nsi, _ns, _p, _pos, _vs, value, _norm} ->
        {Atom.to_string(aname), value |> to_string()}
      end)
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.map_join("", fn {k, v} -> ~s( #{k}="#{c14n_attr(v)}") end)

    inner = Enum.map_join(content, "", &c14n_node/1)
    "<#{name}#{attr_s}>#{inner}</#{name}>"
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
    {element, _rest} = :xmerl_scan.string(String.to_charlist(doc), quiet: true)
    {:ok, element |> find_raw() |> raw_text()}
  rescue
    e -> {:error, Exception.message(e)}
  end

  defp find_raw({:xmlElement, :raw, _, _, _, _, _, _, content, _, _, _}), do: content

  defp find_raw({:xmlElement, _, _, _, _, _, _, _, content, _, _, _}) do
    Enum.find_value(content, fn
      {:xmlElement, _, _, _, _, _, _, _, _, _, _, _} = el -> find_raw(el)
      _ -> nil
    end)
  end

  defp raw_text(nil), do: nil

  defp raw_text(content) when is_list(content) do
    Enum.map_join(content, "", fn
      {:xmlText, _, _, _, value, _type} -> to_string(value)
      _ -> ""
    end)
  end

  @doc """
  Port of `xml_event_envelope`: the mechanical XML rendering of
  one event payload — keys sorted, values typed, objects nested,
  arrays as items. Parse-verified before return.
  """
  def xml_event_envelope(dispatch_id, class, author, seq, ts, payload) do
    body = Map.delete(payload, "xml")

    with :ok <- check_value(body, "event payload") do
      inner =
        body
        |> Map.keys()
        |> Enum.sort_by(&to_string/1)
        |> Enum.map_join("", fn k -> xml_field(to_string(k), body[k]) end)

      doc =
        ~s(<event class="#{xattr(class)}" dispatch_id="#{xattr(dispatch_id)}" seq="#{seq}" author="#{xattr(author)}" ts="#{xattr(ts)}">) <>
          inner <> "</event>"

      case parse_ok(doc) do
        :ok -> {:ok, doc}
        {:error, reason} -> {:error, "event envelope does not parse: #{reason}"}
      end
    end
  end

  defp parse_ok(doc) do
    :xmerl_scan.string(String.to_charlist(doc), quiet: true)
    :ok
  rescue
    e -> {:error, Exception.message(e)}
  end

  defp xml_field(name, value) when is_boolean(value),
    do: ~s(<field name="#{xattr(name)}" type="boolean">#{value}</field>)

  defp xml_field(name, value) when is_integer(value),
    do: ~s(<field name="#{xattr(name)}" type="number">#{value}</field>)

  defp xml_field(name, value) when is_float(value),
    do: ~s(<field name="#{xattr(name)}" type="number">#{float_repr(value)}</field>)

  defp xml_field(name, nil), do: ~s(<field name="#{xattr(name)}" type="null"/>)

  defp xml_field(name, value) when is_map(value) do
    inner =
      value
      |> Map.keys()
      |> Enum.sort_by(&to_string/1)
      |> Enum.map_join("", fn k -> xml_field(to_string(k), value[k]) end)

    ~s(<field name="#{xattr(name)}" type="object">#{inner}</field>)
  end

  defp xml_field(name, value) when is_list(value) do
    inner = Enum.map_join(value, "", &xml_item/1)
    ~s(<field name="#{xattr(name)}" type="array">#{inner}</field>)
  end

  defp xml_field(name, value),
    do: ~s(<field name="#{xattr(name)}" type="string">#{xesc(to_string(value))}</field>)

  defp xml_item(value) when is_boolean(value), do: ~s(<item type="boolean">#{value}</item>)
  defp xml_item(value) when is_integer(value), do: ~s(<item type="number">#{value}</item>)
  defp xml_item(value) when is_float(value), do: ~s(<item type="number">#{float_repr(value)}</item>)
  defp xml_item(nil), do: ~s(<item type="null"/>)

  defp xml_item(value) when is_map(value) do
    inner =
      value
      |> Map.keys()
      |> Enum.sort_by(&to_string/1)
      |> Enum.map_join("", fn k -> xml_field(to_string(k), value[k]) end)

    ~s(<item type="object">#{inner}</item>)
  end

  defp xml_item(value) when is_list(value) do
    inner = Enum.map_join(value, "", &xml_item/1)
    ~s(<item type="array">#{inner}</item>)
  end

  defp xml_item(value), do: ~s(<item type="string">#{xesc(to_string(value))}</item>)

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

  # F-77/F-82: \r is escaped as a character reference so XML line-end
  # normalization on parse cannot silently rewrite it to LF — the
  # envelope/structure text round-trips the original bytes.
  defp xesc(s) do
    s
    |> to_string()
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\r", "&#13;")
  end

  # F-82: tab/LF in attribute values would be normalized to spaces by
  # XML attribute-value normalization (and lost under C14N); escape
  # them as character references so the intended value round-trips.
  defp xattr(s) do
    s
    |> xesc()
    |> String.replace("\"", "&quot;")
    |> String.replace("\t", "&#9;")
    |> String.replace("\n", "&#10;")
  end

  defp cdata(text), do: "<![CDATA[" <> String.replace(text, "]]>", "]]]]><![CDATA[>") <> "]]>"

  defp normalize_line_endings(text) do
    text |> String.replace("\r\n", "\n") |> String.replace("\r", "\n")
  end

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

  defp check_representable(text, what) when is_binary(text) do
    if String.valid?(text) do
      text
      |> String.codepoints()
      |> Enum.with_index()
      |> Enum.reduce_while(:ok, fn {ch, i}, :ok ->
        <<o::utf8>> = ch

        if (o < 0x20 and ch not in ["\t", "\n", "\r"]) or o in [0xFFFE, 0xFFFF] do
          {:halt,
           {:error,
            "#{what} contains character U+#{Integer.to_string(o, 16) |> String.pad_leading(4, "0")} at position #{i}, which XML 1.0 cannot represent"}}
        else
          {:cont, :ok}
        end
      end)
    else
      {:error, "#{what} is not valid UTF-8"}
    end
  end

  defp check_representable(_text, what), do: {:error, "#{what} is not text"}

  defp check_value(value, what) when is_binary(value), do: check_representable(value, what)

  defp check_value(value, what) when is_map(value) do
    Enum.reduce_while(value, :ok, fn {k, v}, :ok ->
      case check_value(v, "#{what}.#{k}") do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp check_value(value, what) when is_list(value) do
    value
    |> Enum.with_index()
    |> Enum.reduce_while(:ok, fn {v, i}, :ok ->
      case check_value(v, "#{what}[#{i}]") do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp check_value(_value, _what), do: :ok
end
