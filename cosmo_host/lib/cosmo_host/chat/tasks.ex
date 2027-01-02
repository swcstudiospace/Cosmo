defmodule CosmoHost.Chat.Tasks do
  @moduledoc """
  The task surface's view of the Muse AI work-order ledger and the Continuum.

  Tasks are work orders in the `kanbanos_bridge` ledger (`dispatches`,
  `events`, `hitl`, `steering_events`). New work is originated through the
  `:agent_muse_session` seam — the same session module the Muse agent
  provider uses (`CosmoHost.SessionProvider` by default, speaking the
  session provider's own dispatch surface directly; `CosmoHost.MuseSpace`
  only while the relay binding is in force). Continuum transitions come
  from `continuum_transitions`, keyed by the chat's graph `agent-<chat-id>`.
  """

  alias CosmoHost.Continuum.Ledger
  alias CosmoHost.Dispatch
  alias CosmoHost.DispatchWait

  @seats ["ember", "wonder", "haiku", "spark"]
  @default_list_limit 60
  @max_list_limit 200
  @default_continuum_limit 80
  @max_continuum_limit 200
  @dispatch_id_re ~r/\Adsp-[A-Za-z0-9]{1,40}\z/

  @dispatch_columns "dispatch_id, title, status, stage_name, claimed_by, tier, caller, created_at, updated_at, completed_at, summary"

  @doc "The roster seats a task may be originated on."
  def seats, do: @seats

  @doc "Whether the ledger is available for task reads."
  def available?, do: Ledger.enabled?()

  # ------------------------------------------------------------------
  # Reads

  @doc """
  List work orders, newest first. Options: `:limit` (default 60, max 200).
  """
  @spec list(keyword()) :: {:ok, [map()]} | {:error, term()}
  def list(opts \\ []) do
    if Ledger.enabled?() do
      limit = limit(opts, @default_list_limit, @max_list_limit)

      sql =
        "SELECT #{@dispatch_columns} FROM dispatches " <>
          "ORDER BY created_at DESC LIMIT #{limit}"

      case Ledger.query(sql) do
        {:ok, rows} -> {:ok, Enum.map(rows, &map_dispatch/1)}
        {:error, _} = error -> error
      end
    else
      {:error, :ledger_disabled}
    end
  end

  @doc """
  One work order's full record: the dispatch, its prompt, events,
  transitions, HITL questions and steering history.
  """
  @spec get(String.t()) :: {:ok, map()} | {:error, term()}
  def get(dispatch_id) do
    if Ledger.enabled?() do
      if valid_dispatch_id?(dispatch_id) do
        case query_dispatch(dispatch_id) do
          {:ok, []} ->
            {:error, :not_found}

          {:ok, [row | _]} ->
            with {:ok, raw_events} <- load_events(dispatch_id) do
              events = Enum.map(raw_events, &public_event/1)

              {:ok,
               %{
                 "dispatch" => map_dispatch(row),
                 "prompt" => prompt_from(raw_events),
                 "events" => events,
                 "transitions" => transitions_from_events(raw_events),
                 "hitl" => load_hitl(dispatch_id),
                 "steering" => load_steering(dispatch_id)
               }}
            end

          {:error, _} = error ->
            error
        end
      else
        {:error, :invalid_id}
      end
    else
      {:error, :ledger_disabled}
    end
  end

  @doc """
  Originate a task on `seat` through the `:agent_muse_session` seam.

  The seam's `submit/2` returns as soon as the provider holds the
  dispatch, so origination polls the seam's `fetch/1` until the dispatch
  ends or the wait window closes (`:timeout_ms`, default 330 s — the
  window the relay's dispatch call used; the only caller runs it inside
  a LiveView `start_async`, never in a request handler), then returns
  the receipt with
  the events the seam reports. A dispatch still in flight when the
  window closes is returned with its current status; its life continues
  on the ledger, where `list/1` and `get/1` read it.
  """
  @spec originate(String.t(), String.t() | nil, keyword()) :: {:ok, map()} | {:error, term()}
  def originate(seat, prompt, opts \\ []) do
    cond do
      seat not in @seats ->
        {:error, :invalid_seat}

      not is_binary(prompt) or String.trim(prompt) == "" ->
        {:error, :empty_task}

      true ->
        title = Keyword.get(opts, :title) || default_title(prompt)
        idem = Keyword.get(opts, :idempotency_key) || "cosmo-chat-" <> unique_hex()
        corr = Keyword.get(opts, :correlation_id)
        reason = Keyword.get(opts, :reason)

        dispatch_opts = [
          tier: seat,
          title: title,
          reason: reason,
          idempotency_key: idem,
          correlation_id: corr
        ]

        session =
          Application.get_env(:cosmo_host, :agent_muse_session, CosmoHost.SessionProvider)

        case session.submit(prompt, dispatch_opts) do
          {:ok, dispatch_id} when is_binary(dispatch_id) and dispatch_id != "" ->
            await_receipt(session, dispatch_id, opts)

          {:ok, _other} ->
            {:error, :invalid_response}

          {:error, _} = error ->
            error
        end
    end
  end

  @doc """
  Continuum transitions for `graph_id`, oldest first. Options: `:limit`
  (default 80, max 200).
  """
  @spec continuum(String.t(), keyword()) :: {:ok, [map()]} | {:error, term()}
  def continuum(graph_id, opts \\ []) do
    if Ledger.enabled?() do
      limit = limit(opts, @default_continuum_limit, @max_continuum_limit)
      graph = graph_id |> str() |> Ledger.esc()

      sql =
        "SELECT node_id, seq, from_state, to_state, event, at, note " <>
          "FROM continuum_transitions WHERE graph_id = '#{graph}' " <>
          "ORDER BY at, seq LIMIT #{limit}"

      case Ledger.query(sql) do
        {:ok, rows} -> {:ok, Enum.map(rows, &map_continuum_row/1)}
        {:error, _} = error -> error
      end
    else
      {:error, :ledger_disabled}
    end
  end

  @doc "Continuum transitions for the chat's graph `agent-<chat_id>`."
  @spec chat_continuum(String.t()) :: {:ok, [map()]} | {:error, term()}
  def chat_continuum(chat_id), do: continuum("agent-" <> str(chat_id))

  # ------------------------------------------------------------------
  # Ledger reads

  defp query_dispatch(dispatch_id) do
    sql =
      "SELECT #{@dispatch_columns} FROM dispatches " <>
        "WHERE dispatch_id = '#{Ledger.esc(dispatch_id)}' LIMIT 1"

    Ledger.query(sql)
  end

  defp load_events(dispatch_id) do
    sql =
      "SELECT seq, event_class, author, ts, payload FROM events " <>
        "WHERE dispatch_id = '#{Ledger.esc(dispatch_id)}' ORDER BY seq LIMIT 500"

    case Ledger.query(sql) do
      {:ok, rows} ->
        events =
          Enum.map(rows, fn row ->
            [seq, class, author, ts, payload] = pad(row, 5)

            %{
              "seq" => to_int(seq),
              "class" => str(class),
              "author" => str(author),
              "at" => str(ts),
              "payload" => decode_payload(payload)
            }
          end)

        {:ok, events}

      {:error, _} = error ->
        error
    end
  end

  defp load_hitl(dispatch_id) do
    sql =
      "SELECT hitl_id, question, options, status, answer, asked_at, answered_at, answered_by " <>
        "FROM hitl WHERE dispatch_id = '#{Ledger.esc(dispatch_id)}' " <>
        "ORDER BY asked_at LIMIT 100"

    sql
    |> tolerant_rows()
    |> Enum.map(fn row ->
      [id, question, options, status, answer, asked_at, answered_at, answered_by] = pad(row, 8)

      %{
        "id" => str(id),
        "question" => str(question),
        "options" => decode_json(options),
        "status" => str(status),
        "answer" => str(answer),
        "asked_at" => str(asked_at),
        "answered_at" => str(answered_at),
        "answered_by" => str(answered_by)
      }
    end)
  end

  defp load_steering(dispatch_id) do
    sql =
      "SELECT event_id, action, outcome, actor, created_at FROM steering_events " <>
        "WHERE dispatch_id = '#{Ledger.esc(dispatch_id)}' " <>
        "ORDER BY created_at LIMIT 100"

    sql
    |> tolerant_rows()
    |> Enum.map(fn row ->
      [id, action, outcome, actor, created_at] = pad(row, 5)

      %{
        "id" => str(id),
        "action" => str(action),
        "outcome" => str(outcome),
        "actor" => str(actor),
        "at" => str(created_at)
      }
    end)
  end

  defp tolerant_rows(sql) do
    case Ledger.query(sql) do
      {:ok, rows} when is_list(rows) -> rows
      _ -> []
    end
  end

  defp map_continuum_row(row) do
    [node_id, seq, from_state, to_state, event, at, note] = pad(row, 7)

    %{
      "node_id" => str(node_id),
      "seq" => to_int(seq),
      "from" => str(from_state),
      "to" => str(to_state),
      "event" => str(event),
      "at" => str(at),
      "note" => str(note)
    }
  end

  # ------------------------------------------------------------------
  # Pure helpers (public for tests)

  @doc false
  def map_dispatch(row)
      when is_list(row) and length(row) == 11 do
    [
      dispatch_id,
      title,
      status,
      stage_name,
      claimed_by,
      tier,
      caller,
      created_at,
      updated_at,
      completed_at,
      summary
    ] = row

    status = str(status)

    %{
      "id" => str(dispatch_id),
      "title" => str(title),
      "status" => status,
      "stage" => str(stage_name),
      "seat" => str(tier),
      "claimed_by" => str(claimed_by),
      "caller" => str(caller),
      "created_at" => str(created_at),
      "updated_at" => str(updated_at),
      "completed_at" => str(completed_at),
      "summary" => str(summary),
      "in_flight" => status in Dispatch.in_flight_states()
    }
  end

  def map_dispatch(row) when is_list(row), do: map_dispatch(pad(row, 11))

  @doc false
  def summarize_event(class, payload) when is_binary(class) and is_map(payload) do
    case class do
      "job.stage" ->
        status = field(payload, "status")
        detail = first_present(field(payload, "stage"), field(payload, "stop_reason"))

        case {to_text(status), to_text(detail)} do
          {"", _} -> ""
          {s, ""} -> s
          {s, d} -> "#{s} (#{d})"
        end

      "dispatch.intent" ->
        text =
          payload
          |> first_present_prompt()
          |> to_text()

        text |> first_line() |> String.slice(0, 100)

      "tool_call" ->
        tool = to_text(field(payload, "tool"))
        phase = to_text(field(payload, "phase"))
        exit_code = field(payload, "exit_code")

        exit_text =
          case exit_code do
            nil -> ""
            "" -> ""
            value -> "exit " <> to_text(value)
          end

        [tool, phase, exit_text]
        |> Enum.reject(&(&1 == ""))
        |> Enum.join(" ")

      "dispatch.stats" ->
        tool_calls = value_or(field(payload, "tool_calls"), 0)
        duration = value_or(field(payload, "duration_s"), 0)
        "#{tool_calls} tool calls, #{duration}s"

      _ ->
        class
    end
  end

  def summarize_event(class, _payload), do: str(class)

  @doc false
  def transitions_from_events(events) when is_list(events) do
    events
    |> Enum.filter(fn event -> field(event, "class") == "job.stage" end)
    |> Enum.sort_by(fn event -> to_int(field(event, "seq")) end)
    |> Enum.reduce({[], ""}, fn event, {acc, previous} ->
      payload =
        case field(event, "payload") do
          payload when is_map(payload) -> payload
          payload when is_binary(payload) -> decode_payload(payload)
          _ -> %{}
        end

      to_status = to_text(field(payload, "status"))
      stage = to_text(field(payload, "stage"))
      at = to_text(first_present(field(event, "at"), field(event, "ts")))

      transition = %{
        "seq" => to_int(field(event, "seq")),
        "at" => at,
        "from" => previous,
        "to" => to_status,
        "event" => stage
      }

      {[transition | acc], to_status}
    end)
    |> elem(0)
    |> Enum.reverse()
  end

  def transitions_from_events(_), do: []

  # ------------------------------------------------------------------
  # Event shaping

  defp public_event(event) do
    class = field(event, "class")
    payload = field(event, "payload")

    %{
      "seq" => to_int(field(event, "seq")),
      "class" => str(class),
      "author" => str(field(event, "author")),
      "at" => str(first_present(field(event, "at"), field(event, "ts"))),
      "summary" => summarize_event(str(class), if(is_map(payload), do: payload, else: %{}))
    }
  end

  defp prompt_from(events) do
    Enum.find_value(events, fn event ->
      if field(event, "class") == "dispatch.intent" do
        payload = field(event, "payload")
        if is_map(payload), do: field(payload, "prompt"), else: nil
      end
    end)
  end

  # ------------------------------------------------------------------
  # Small value helpers

  defp valid_dispatch_id?(dispatch_id) when is_binary(dispatch_id),
    do: Regex.match?(@dispatch_id_re, dispatch_id)

  defp valid_dispatch_id?(_), do: false

  defp limit(opts, default, max) do
    opts = if is_list(opts), do: opts, else: []

    value =
      case Keyword.get(opts, :limit, default) do
        n when is_integer(n) ->
          n

        n when is_binary(n) ->
          case Integer.parse(n) do
            {parsed, _} -> parsed
            :error -> default
          end

        _ ->
          default
      end

    value |> max(1) |> min(max)
  end

  # The seam's submit returns at once, where the relay's dispatch call
  # returned with the dispatch's events in hand. Poll the seam's fetch
  # until the dispatch ends or the window closes, so the receipt keeps
  # the same shape either way.
  @originate_timeout_ms 330_000

  defp await_receipt(session, dispatch_id, opts) do
    timeout = Keyword.get(opts, :timeout_ms, @originate_timeout_ms)
    deadline = System.monotonic_time(:millisecond) + timeout
    poll_receipt(session, dispatch_id, deadline, nil)
  end

  defp poll_receipt(session, dispatch_id, deadline, last_meta) do
    expired? = System.monotonic_time(:millisecond) >= deadline

    case session.fetch(dispatch_id) do
      {:ok, %{} = meta} ->
        if DispatchWait.classify(meta) in [:completed, :failed] or expired? do
          receipt(session, dispatch_id, meta)
        else
          poll_sleep()
          poll_receipt(session, dispatch_id, deadline, meta)
        end

      {:error, _} ->
        if expired? do
          # The dispatch was submitted and has an id; a read that never
          # landed does not unsubmit it. Report it in flight, as the
          # documented window-close behaviour promises.
          receipt(session, dispatch_id, last_meta || %{"status" => "QUEUED"})
        else
          poll_sleep()
          poll_receipt(session, dispatch_id, deadline, last_meta)
        end

      _other ->
        if expired? do
          receipt(session, dispatch_id, last_meta || %{"status" => "QUEUED"})
        else
          poll_sleep()
          poll_receipt(session, dispatch_id, deadline, last_meta)
        end
    end
  end

  defp receipt(session, dispatch_id, meta) do
    events = session.fetch_events(dispatch_id) |> normalize_events()

    {:ok,
     %{
       "dispatch_id" => dispatch_id,
       "status" => receipt_status(meta["status"]),
       "events" => events
     }}
  end

  defp poll_sleep do
    ms = Application.get_env(:cosmo_host, :agent_muse_poll_ms, 5_000)
    if is_integer(ms) and ms > 0, do: Process.sleep(ms)
  end

  defp receipt_status(terminal) do
    if is_binary(terminal) and terminal != "", do: terminal, else: "QUEUED"
  end

  defp normalize_events(events) when is_list(events), do: events
  defp normalize_events(_), do: []

  defp default_title(prompt) do
    prompt
    |> first_line()
    |> String.slice(0, 120)
  end

  defp first_line(text) do
    text
    |> String.split(~r/\r\n|\n|\r/, parts: 2)
    |> hd()
    |> String.trim()
  end

  defp unique_hex, do: :crypto.strong_rand_bytes(6) |> Base.encode16(case: :lower)

  defp decode_payload(payload) when is_map(payload), do: payload

  defp decode_payload(payload) when is_binary(payload) do
    case Jason.decode(payload) do
      {:ok, %{} = map} -> map
      _ -> %{}
    end
  rescue
    _ -> %{}
  end

  defp decode_payload(_), do: %{}

  defp decode_json(value) when is_binary(value) do
    case Jason.decode(value) do
      {:ok, decoded} when is_list(decoded) or is_map(decoded) -> decoded
      _ -> value
    end
  rescue
    _ -> value
  end

  defp decode_json(value), do: value

  defp pad(row, count) do
    row
    |> List.wrap()
    |> Kernel.++(List.duplicate(nil, max(count - length(row), 0)))
    |> Enum.take(count)
  end

  defp field(map, key) when is_map(map) do
    case Map.fetch(map, key) do
      {:ok, value} ->
        value

      :error ->
        case atom_key(key) do
          nil -> nil
          atom -> Map.get(map, atom)
        end
    end
  end

  defp field(_, _), do: nil

  defp atom_key("status"), do: :status
  defp atom_key("stage"), do: :stage
  defp atom_key("stop_reason"), do: :stop_reason
  defp atom_key("prompt"), do: :prompt
  defp atom_key("title"), do: :title
  defp atom_key("tool"), do: :tool
  defp atom_key("phase"), do: :phase
  defp atom_key("exit_code"), do: :exit_code
  defp atom_key("tool_calls"), do: :tool_calls
  defp atom_key("duration_s"), do: :duration_s
  defp atom_key("payload"), do: :payload
  defp atom_key("seq"), do: :seq
  defp atom_key("at"), do: :at
  defp atom_key("ts"), do: :ts
  defp atom_key("class"), do: :class
  defp atom_key("author"), do: :author
  defp atom_key(_), do: nil

  defp first_present(a, b) do
    cond do
      a not in [nil, ""] -> a
      b not in [nil, ""] -> b
      true -> nil
    end
  end

  defp value_or(value, default) when is_nil(value) or value == "", do: default
  defp value_or(value, _default), do: value

  defp first_present_prompt(payload),
    do: first_present(field(payload, "prompt"), field(payload, "title"))

  defp str(nil), do: ""
  defp str(value) when is_binary(value), do: value
  defp str(value), do: to_string(value)

  defp to_text(nil), do: ""
  defp to_text(value) when is_binary(value), do: value
  defp to_text(value), do: to_string(value)

  defp to_int(value) when is_integer(value), do: value
  defp to_int(value) when is_float(value), do: trunc(value)

  defp to_int(value) when is_binary(value) do
    case Integer.parse(value) do
      {parsed, _} -> parsed
      :error -> 0
    end
  end

  defp to_int(_), do: 0
end
