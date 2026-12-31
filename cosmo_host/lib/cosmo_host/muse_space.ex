defmodule CosmoHost.MuseSpace do
  @moduledoc """
  Client for the Muse Space session provider, reached through the KanbanOS
  standby relay.

  The relay forwards `session.dispatch` work orders to the Muse Space session
  provider and buffers the events the claiming seat posts back. The bridge
  token is read from a mode-0600 file at call time; its value is never logged
  or returned, and any error message is redacted.

  Configuration (read at call time):

    * `MUSE_SPACE_URL` (or `:muse_space_url` app env) — default
      `http://127.0.0.1:3458`
    * `MUSE_SPACE_TOKEN_FILE` / `MUSE_BRIDGE_TOKEN_FILE` (or
      `:muse_space_token_path` app env) — default the first existing of
      `~/.config/substrate/bridge-token`, `~/.omega-bridge/bridge-token`
    * `:muse_space_transport` app env — test seam: a function
      `(method, url, token, body, timeout_ms) -> {:ok, status, decoded_map} | {:error, reason}`
    * `:muse_space_summary_reader` app env — test seam: a function
      `(dispatch_id) -> summary`, used when a completed dispatch's events
      carry no reply text; the default reads `dispatches.summary` from
      the ledger
  """

  @default_url "http://127.0.0.1:3458"
  @default_timeout_ms 30_000
  # The relay's POST /bridge/dispatch waits up to 30 s for the bridge's
  # invoke.result and then up to 240 s for the event stream (its defaults), so
  # the client must outlast 270 s; keep a minute of margin past that.
  @dispatch_timeout_ms 330_000
  @max_prompt_bytes 65_536
  @terminal_statuses ["COMPLETED", "FAILED", "CANCELLED"]
  @max_notes 10

  @type event :: map()

  # ------------------------------------------------------------------
  # Configuration

  @doc "The relay base URL, without a trailing slash."
  @spec base_url() :: String.t()
  def base_url do
    url =
      nonempty(System.get_env("MUSE_SPACE_URL")) ||
        nonempty(Application.get_env(:cosmo_host, :muse_space_url)) ||
        @default_url

    String.trim_trailing(url, "/")
  end

  @doc "Where the bridge token is read from."
  @spec token_path() :: Path.t()
  def token_path do
    nonempty(Application.get_env(:cosmo_host, :muse_space_token_path)) ||
      nonempty(System.get_env("MUSE_SPACE_TOKEN_FILE")) ||
      nonempty(System.get_env("MUSE_BRIDGE_TOKEN_FILE")) ||
      default_token_path()
  end

  defp default_token_path do
    candidates =
      Enum.map(
        ["~/.config/substrate/bridge-token", "~/.omega-bridge/bridge-token"],
        &Path.expand/1
      )

    Enum.find(candidates, &File.exists?/1) || hd(candidates)
  end

  defp nonempty(value) when is_binary(value), do: if(value == "", do: nil, else: value)
  defp nonempty(_), do: nil

  # ------------------------------------------------------------------
  # Relay API

  @doc "The relay's health probe."
  @spec health() :: {:ok, map()} | {:error, term()}
  def health do
    request(:get, base_url() <> "/bridge/health", nil, @default_timeout_ms)
  end

  @doc """
  Submit a dispatch to the Muse Space session provider and wait for the
  relay's reply.

  Options: `:tier` (default `"ember"`), `:reason`, `:title`,
  `:correlation_id`, `:idempotency_key`, `:timeout_ms` (default 330_000).
  """
  @spec dispatch(String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def dispatch(prompt, opts \\ []) when is_list(opts) do
    with :ok <- validate_prompt(prompt) do
      body =
        %{
          "prompt" => prompt,
          "tier" => Keyword.get(opts, :tier, "ember"),
          "reason" => Keyword.get(opts, :reason),
          "title" => Keyword.get(opts, :title),
          "correlation_id" => Keyword.get(opts, :correlation_id),
          "idempotency_key" => Keyword.get(opts, :idempotency_key)
        }
        |> Jason.encode!()

      request(:post, base_url() <> "/bridge/dispatch", body, dispatch_timeout(opts))
    end
  end

  @doc "A dispatch's events after `after_seq` (default 0)."
  @spec events(String.t(), non_neg_integer()) :: {:ok, map()} | {:error, term()}
  def events(dispatch_id, after_seq \\ 0) when is_binary(dispatch_id) do
    url =
      base_url() <>
        "/bridge/driver/events/" <> dispatch_id <> "?after_seq=" <> Integer.to_string(after_seq)

    request(:get, url, nil, @default_timeout_ms)
  end

  # ------------------------------------------------------------------
  # Event reduction

  @doc """
  Reduce a dispatch's events into one state map (replicates the Muse
  session's `reduceEvents`).
  """
  @spec reduce_events([event()] | nil) :: map()
  def reduce_events(events) do
    state = %{
      status: "",
      claimed_by: nil,
      question: nil,
      reply_parts: %{},
      reply_part_count: 0,
      summary_xml: nil,
      notes: [],
      last_seq: 0,
      terminal: false
    }

    reduced =
      events
      |> List.wrap()
      |> Enum.filter(&is_map/1)
      |> Enum.sort_by(fn event -> seq(event) end)
      |> Enum.reduce(state, &reduce_event/2)

    Map.put(reduced, :terminal, reduced.status in @terminal_statuses)
  end

  defp reduce_event(event, state) do
    seq = seq(event)
    state = %{state | last_seq: max(state.last_seq, seq)}
    payload = payload(event)

    case event["class"] do
      "job.stage" -> reduce_job_stage(payload, state)
      "seat.claimed" -> %{state | claimed_by: payload["seat_id"]}
      "seat.released" -> %{state | claimed_by: nil}
      "hitl.question" -> %{state | question: format_question(payload)}
      "session.event" -> reduce_session_event(payload, state)
      "dispatch.stats" -> reduce_stats(payload, state)
      _ -> state
    end
  end

  defp reduce_job_stage(payload, state) do
    status =
      case payload["status"] do
        status when is_binary(status) and status != "" -> status
        _ -> state.status
      end

    state = %{
      state
      | status: status,
        question: if(status == "WAITING_HITL", do: state.question, else: nil)
    }

    case payload["stop_reason"] do
      reason when is_binary(reason) and reason != "" ->
        %{state | notes: append_note(state.notes, "#{status}: #{reason}")}

      _ ->
        state
    end
  end

  defp reduce_session_event(payload, state) do
    if payload["type"] == "omp.reply" do
      part =
        case payload["part"] do
          n when is_integer(n) and n > 0 -> n
          _ -> 1
        end

      parts =
        case payload["parts"] do
          n when is_integer(n) and n > 0 -> n
          _ -> part
        end

      state = %{
        state
        | reply_parts: Map.put(state.reply_parts, part, payload["text"]),
          reply_part_count: max(state.reply_part_count, max(part, parts))
      }

      state
    else
      note =
        case payload["text"] do
          text when is_binary(text) and text != "" ->
            text

          _ ->
            case payload["note"] do
              note when is_binary(note) and note != "" -> note
              _ -> nil
            end
        end

      if note, do: %{state | notes: append_note(state.notes, note)}, else: state
    end
  end

  defp reduce_stats(payload, state) do
    case payload["summary_xml"] do
      xml when is_binary(xml) -> %{state | summary_xml: xml}
      _ -> state
    end
  end

  defp format_question(payload) do
    base =
      case payload["question"] do
        q when is_binary(q) -> q
        _ -> ""
      end

    with_options =
      case payload["options"] do
        options when is_list(options) and options != [] ->
          base <> "\nOptions: " <> Enum.map_join(options, ", ", &to_text/1)

        _ ->
          base
      end

    case payload["default"] do
      nil -> with_options
      "" -> with_options
      default -> with_options <> "\nDefault: " <> to_text(default)
    end
  end

  defp to_text(value) when is_binary(value), do: value
  defp to_text(value) when is_atom(value) or is_number(value), do: to_string(value)
  defp to_text(value), do: inspect(value)

  defp append_note(notes, note) do
    (notes ++ [note]) |> Enum.take(-@max_notes)
  end

  defp seq(event) do
    case event["seq"] do
      n when is_integer(n) -> n
      _ -> 0
    end
  end

  defp payload(event) do
    case event["payload"] do
      payload when is_map(payload) -> payload
      _ -> %{}
    end
  end

  @doc """
  The model's reply text from a reduced state: the `omp.reply` parts joined
  in order, falling back to `summary_xml`, else `""`.
  """
  @spec reply_text(map()) :: String.t()
  def reply_text(state) when is_map(state) do
    count = Map.get(state, :reply_part_count) || 0
    parts = Map.get(state, :reply_parts) || %{}

    text =
      if is_integer(count) and count > 0 do
        1..count
        |> Enum.map(fn part -> Map.get(parts, part) end)
        |> Enum.filter(&is_binary/1)
        |> Enum.join()
      else
        ""
      end

    cond do
      text != "" -> text
      is_binary(Map.get(state, :summary_xml)) -> Map.get(state, :summary_xml)
      true -> ""
    end
  end

  def reply_text(_), do: ""

  # A seat that completes with a summary and posts no `omp.reply` events
  # leaves the event stream without a reply text; the dispatch's summary on
  # the ledger row is then the reply.
  defp completed_text(state, dispatch_id) do
    case reply_text(state) do
      "" -> dispatch_summary(dispatch_id)
      text -> text
    end
  end

  # `:muse_space_summary_reader` is the test seam: `(dispatch_id) -> summary`.
  defp dispatch_summary(dispatch_id) do
    case Application.get_env(:cosmo_host, :muse_space_summary_reader) do
      reader when is_function(reader, 1) ->
        case reader.(dispatch_id) do
          summary when is_binary(summary) -> summary
          _ -> ""
        end

      _ ->
        ledger_summary(dispatch_id)
    end
  end

  defp ledger_summary(dispatch_id) do
    if CosmoHost.Continuum.Ledger.enabled?() do
      sql =
        "SELECT summary FROM dispatches WHERE dispatch_id = '" <>
          "#{CosmoHost.Continuum.Ledger.esc(dispatch_id)}' LIMIT 1"

      case CosmoHost.Continuum.Ledger.query(sql) do
        {:ok, [[summary] | _]} when is_binary(summary) -> summary
        _ -> ""
      end
    else
      ""
    end
  rescue
    _ -> ""
  catch
    _, _ -> ""
  end

  # ------------------------------------------------------------------
  # Session provider interface (Application env :agent_muse_session)

  @doc "Submit a dispatch and return its dispatch id."
  @spec submit(String.t(), keyword()) :: {:ok, String.t()} | {:error, term()}
  def submit(prompt, opts \\ []) do
    case dispatch(prompt, opts) do
      {:ok, %{"dispatch_id" => id}} when is_binary(id) and id != "" -> {:ok, id}
      {:ok, other} -> {:error, {:unexpected_response, redact(other, nil)}}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Fetch a dispatch's current meta (`dispatch_id`, `status`, optional
  `claimed_by`, and `result` when COMPLETED).
  """
  @spec fetch(String.t()) :: {:ok, map()} | {:error, term()}
  def fetch(dispatch_id) when is_binary(dispatch_id) do
    with {:ok, body} <- events(dispatch_id, 0) do
      events = events_list(body)

      if events == [] do
        {:error, :not_found}
      else
        state = reduce_events(events)

        status =
          case state.status do
            status when is_binary(status) and status != "" -> String.upcase(status)
            _ -> fallback_status(body["terminal_status"])
          end

        meta = %{"dispatch_id" => dispatch_id, "status" => status}

        meta =
          case state.claimed_by do
            seat when is_binary(seat) and seat != "" -> Map.put(meta, "claimed_by", seat)
            _ -> meta
          end

        meta =
          if status == "COMPLETED" do
            Map.put(meta, "result", %{"text" => completed_text(state, dispatch_id)})
          else
            meta
          end

        {:ok, meta}
      end
    end
  end

  defp fallback_status(status) when is_binary(status) and status != "",
    do: String.upcase(status)

  defp fallback_status(_), do: "RUNNING"

  @doc "Fetch a dispatch's events, or `[]` when the read fails."
  @spec fetch_events(String.t()) :: [map()]
  def fetch_events(dispatch_id) when is_binary(dispatch_id) do
    case events(dispatch_id, 0) do
      {:ok, body} -> events_list(body)
      {:error, _} -> []
    end
  end

  @doc "The relay has no cancel route."
  @spec cancel(String.t(), keyword()) :: {:error, :unsupported}
  def cancel(_dispatch_id, _opts \\ []), do: {:error, :unsupported}

  defp events_list(%{"events" => events}) when is_list(events), do: events
  defp events_list(_), do: []

  # ------------------------------------------------------------------
  # HTTP

  defp validate_prompt(prompt) do
    cond do
      not is_binary(prompt) ->
        {:error, :empty_prompt}

      String.trim(prompt) == "" ->
        {:error, :empty_prompt}

      byte_size(prompt) > @max_prompt_bytes ->
        {:error, :prompt_too_large}

      true ->
        :ok
    end
  end

  defp dispatch_timeout(opts) do
    case Keyword.get(opts, :timeout_ms) do
      n when is_integer(n) and n > 0 -> n
      _ -> @dispatch_timeout_ms
    end
  end

  defp request(method, url, body, timeout_ms) do
    with {:ok, token} <- fetch_token() do
      transport =
        Application.get_env(:cosmo_host, :muse_space_transport) || (&default_transport/5)

      case transport.(method, url, token, body, timeout_ms) do
        {:ok, status, decoded}
        when is_integer(status) and status in 200..299 and is_map(decoded) ->
          {:ok, decoded}

        {:ok, status, decoded} when is_integer(status) ->
          {:error, {:http, status, redact(decoded, token)}}

        {:error, reason} ->
          {:error, {:transport, redact(reason, token)}}

        other ->
          {:error, {:unexpected_transport, redact(other, token)}}
      end
    end
  end

  defp fetch_token do
    path = token_path()

    with {:ok, contents} <- File.read(path),
         token when token != "" <- String.trim(contents) do
      {:ok, token}
    else
      _ -> {:error, {:token_unreadable, path}}
    end
  end

  defp default_transport(method, url, token, body, timeout_ms) do
    :inets.start()
    headers = [{~c"authorization", String.to_charlist("Bearer " <> token)}]

    request =
      case method do
        :post -> {String.to_charlist(url), headers, ~c"application/json", body}
        _ -> {String.to_charlist(url), headers}
      end

    case :httpc.request(method, request, [timeout: timeout_ms], body_format: :binary) do
      {:ok, {{_version, status, _phrase}, _headers, resp_body}} ->
        decoded =
          case Jason.decode(resp_body) do
            {:ok, map} -> map
            _ -> %{"raw" => resp_body}
          end

        {:ok, status, decoded}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # Never leave the token in an error value.
  defp redact(term, token) when is_binary(token) and token != "", do: do_redact(term, token)
  defp redact(term, _token), do: term

  defp do_redact(term, token) when is_binary(term),
    do: String.replace(term, token, "[REDACTED]")

  defp do_redact(term, token) when is_list(term),
    do: Enum.map(term, &do_redact(&1, token))

  defp do_redact(term, token) when is_tuple(term),
    do: term |> Tuple.to_list() |> Enum.map(&do_redact(&1, token)) |> List.to_tuple()

  defp do_redact(term, token) when is_map(term) and not is_struct(term) do
    Map.new(term, fn {key, value} -> {do_redact(key, token), do_redact(value, token)} end)
  end

  defp do_redact(term, _token), do: term
end
