defmodule CosmoHostWeb.AgentController do
  @moduledoc """
  The operator JSON surface of the agent engine (`CosmoHost.Agent`):
  open (or resume, for one work link), list, read and link sessions, submit
  input, list and answer approvals,
  answer questions, switch the mode, cancel, retry, halt and resume, revive
  stopped sessions one or many at a time, list what is stuck and repair a
  damaged journal. Mounted behind the operator bearer pipeline; the acting
  principal comes from `conn.assigns`, never from params.

  Refusals are JSON `{"ok": false, "error": ...}`: 400 for a bad
  parameter, 404 for an unknown session, 422 for an engine refusal, 503 when
  the session, its journal or the ledger cannot be reached.
  """

  use CosmoHostWeb, :controller

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Journal, ToolStream, Warden}
  alias CosmoHostWeb.Approvals

  @lanes ~w(steering aside follow_up continuation)
  @modes ~w(execute plan)
  @session_id ~r/\Aagt-[0-9a-f]{16}\z/
  @max_title 200
  @max_content 100_000
  @providers "provider must be one of: muse, grokbot"
  @sse_idle_ms 30_000

  # `revive` and `repair` work on the journal of a session that may not read.
  plug :require_session
       when action not in [
              :create,
              :index,
              :approvals,
              :attention,
              :revive,
              :revive_all,
              :repair
            ]

  def create(conn, _params) do
    with {:ok, title_opts} <- parse_title_opt(conn.body_params),
         {:ok, provider_opts} <- parse_provider_opt(conn.body_params),
         {:ok, link_opts} <- parse_links_opt(conn.body_params),
         {:ok, seed_opts} <- parse_seed_opt(conn.body_params, link_opts) do
      open(conn, title_opts ++ provider_opts ++ link_opts ++ seed_opts)
    else
      {:error, message} -> bad_request(conn, message)
    end
  end

  # The engine checks each link; only the shape is checked here.
  defp parse_links_opt(params) do
    case Map.fetch(params, "links") do
      :error -> {:ok, []}
      {:ok, links} when is_list(links) -> {:ok, [links: links]}
      {:ok, _other} -> {:error, "links must be a list"}
    end
  end

  # The first input of the session opened for one link.
  defp parse_seed_opt(params, link_opts) do
    case {Map.fetch(params, "seed"), link_opts} do
      {:error, _} ->
        {:ok, []}

      {{:ok, seed}, [links: [_link]]} ->
        if text?(seed, @max_content),
          do: {:ok, [seed: seed]},
          else: {:error, "seed must be a non-blank string of at most #{@max_content} characters"}

      _ ->
        {:error, "seed needs exactly one link"}
    end
  end

  defp parse_title_opt(params) do
    case Map.fetch(params, "title") do
      :error ->
        {:ok, []}

      {:ok, title} ->
        if text?(title, @max_title) do
          {:ok, [title: String.trim(title)]}
        else
          {:error, "title must be a non-blank string of at most #{@max_title} characters"}
        end
    end
  end

  defp parse_provider_opt(params) do
    case Map.fetch(params, "provider") do
      :error ->
        {:ok, []}

      {:ok, nil} ->
        {:ok, []}

      {:ok, name} when is_binary(name) ->
        case CosmoHost.Agent.Provider.resolve(name) do
          {:ok, mod} -> {:ok, [provider: mod]}
          {:error, :invalid_provider} -> {:error, @providers}
        end

      {:ok, _other} ->
        {:error, @providers}
    end
  end

  def index(conn, params) do
    {sessions, _stopped, listing_error} = Agent.list_cached(%{})

    sessions =
      case params["link"] do
        link when is_binary(link) ->
          ids = Agent.find_by_link(link)
          Enum.filter(sessions, &(&1["id"] in ids))

        _ ->
          sessions
      end

    listed(conn, listing_error, %{sessions: sessions})
  end

  def approvals(conn, _params) do
    %{approvals: approvals, listing_error: listing_error} = Approvals.list()
    listed(conn, listing_error, %{approvals: approvals})
  end

  def attention(conn, _params) do
    %{attention: items, listing_error: listing_error} = Approvals.list()
    listed(conn, listing_error, %{items: items})
  end

  def revive(conn, %{"id" => id}) do
    with {:ok, abandon?} <- parse_flag(conn.body_params, "abandon_turn"),
         true <- Regex.match?(@session_id, id),
         {:ok, _pid} <- Warden.revive(id, if(abandon?, do: [abandon_turn: true], else: [])) do
      json(conn, %{ok: true})
    else
      {:bad_flag, message} -> bad_request(conn, message)
      false -> error(conn, 404, "no such session")
      {:error, :not_found} -> error(conn, 404, "no such session")
      {:error, reason} -> refuse(conn, reason)
    end
  end

  def revive_all(conn, _params) do
    case conn.body_params do
      %{"ids" => ids} when is_list(ids) -> accept_revival(conn, ids)
      %{"state" => "held"} -> accept_revival(conn, :held)
      %{"state" => "gave_up"} -> accept_revival(conn, :gave_up)
      _ -> bad_request(conn, ~s(give "ids" as a list or "state" as "held" or "gave_up"))
    end
  end

  defp accept_revival(conn, selection) do
    {:ok, ids} = Approvals.revive_all(selection)
    conn |> put_status(202) |> json(%{ok: true, ids: ids})
  end

  def repair(conn, %{"id" => id}) do
    journal = Journal.default()

    cond do
      not Regex.match?(@session_id, id) ->
        error(conn, 404, "no such session")

      journal not in [Journal.File, Journal.Tee] ->
        error(conn, 422, "this journal cannot be repaired")

      true ->
        case Warden.repair(journal, id) do
          {:ok, report} -> json(conn, Map.put(report, "ok", true))
          {:error, reason} -> refuse(conn, reason)
        end
    end
  end

  # The body is the link (`Agent.normalize_link/1`).
  def add_link(conn, %{"id" => id}) do
    case Agent.add_link(id, conn.body_params) do
      {:error, :invalid_link} -> bad_request(conn, "a link is invalid")
      result -> done(conn, result)
    end
  end

  def retry(conn, %{"id" => id}) do
    case Agent.retry(id) do
      {:ok, result} -> conn |> put_status(202) |> json(Map.put(result, "ok", true))
      {:error, reason} -> refuse(conn, reason)
    end
  end

  # Not `halt`: that name is `Plug.Conn.halt/1`, imported here.
  def halt_session(conn, %{"id" => id}) do
    case parse_flag(conn.body_params, "drop_queued") do
      {:ok, drop?} -> done(conn, Agent.halt(id, drop_queued: drop?))
      {:bad_flag, message} -> bad_request(conn, message)
    end
  end

  def resume(conn, %{"id" => id}), do: done(conn, Agent.resume(id))

  def show(conn, _params) do
    json(conn, %{ok: true, session: conn.assigns.session})
  end

  def transcript(conn, %{"id" => id}) do
    case Agent.transcript(id) do
      {:ok, entries} -> json(conn, %{ok: true, entries: entries})
      {:error, reason} -> refuse(conn, reason)
    end
  end

  # Live tool output: the buffered chunks after `after`, then the chunks
  # broadcast while the client stays connected, as Server-Sent Events.
  def tool_stream(conn, %{"id" => id, "call_id" => call_id} = params) do
    after_seq = after_seq(params)

    conn =
      conn
      |> put_resp_content_type("text/event-stream")
      |> put_resp_header("cache-control", "no-cache")
      |> put_resp_header("connection", "keep-alive")
      |> send_chunked(200)

    :ok = Phoenix.PubSub.subscribe(CosmoHost.PubSub, "tool_stream:#{id}:#{call_id}")

    chunks = ToolStream.chunks(id, call_id, after_seq)
    last_seq = Enum.reduce(chunks, after_seq, fn chunk, last -> max(last, chunk.seq) end)

    conn
    |> send_tool_chunks(chunks)
    |> stream_tool_chunks(id, call_id, last_seq, idle_ms())
    |> send_stream_done()
  end

  def tool_stream_replay(conn, %{"id" => id, "call_id" => call_id} = params) do
    json(conn, %{ok: true, chunks: ToolStream.chunks(id, call_id, after_seq(params))})
  end

  def input(conn, %{"id" => id}) do
    content = conn.body_params["content"]
    lane = Map.get(conn.body_params, "lane", "follow_up")

    cond do
      not text?(content, @max_content) ->
        bad_request(
          conn,
          "content must be a non-blank string of at most #{@max_content} characters"
        )

      lane not in @lanes ->
        bad_request(conn, "lane must be one of: #{Enum.join(@lanes, ", ")}")

      true ->
        opts = [lane: lane, source: "operator"] ++ idempotency_key(conn)

        case Agent.submit(id, content, opts) do
          {:ok, input_id} ->
            conn |> put_status(202) |> json(%{ok: true, input_id: input_id})

          {:error, :invalid_key} ->
            bad_request(conn, "Idempotency-Key must be 1 to 200 bytes")

          {:error, reason} ->
            refuse(conn, reason)
        end
    end
  end

  defp idempotency_key(conn) do
    case get_req_header(conn, "idempotency-key") do
      [key | _] -> [key: key]
      [] -> []
    end
  end

  def approval(conn, %{"id" => id, "call_id" => call_id}) do
    case conn.body_params do
      %{"approved" => approved} when is_boolean(approved) ->
        opts = [principal: conn.assigns.principal]

        case Agent.answer_approval(id, call_id, approved, opts) do
          :ok -> json(conn, %{ok: true})
          {:error, reason} -> refuse(conn, reason)
        end

      _ ->
        bad_request(conn, "approved must be a boolean")
    end
  end

  def mode(conn, %{"id" => id}) do
    case conn.body_params do
      %{"mode" => mode} when mode in @modes ->
        case Agent.set_mode(id, mode, principal: conn.assigns.principal) do
          :ok -> json(conn, %{ok: true})
          {:error, reason} -> refuse(conn, reason)
        end

      _ ->
        bad_request(conn, "mode must be one of: #{Enum.join(@modes, ", ")}")
    end
  end

  def question(conn, %{"id" => id, "qid" => qid}) do
    answer = conn.body_params["answer"]

    if text?(answer, @max_content) do
      case Agent.answer_question(id, qid, answer, principal: conn.assigns.principal) do
        {:ok, input_id} ->
          conn |> put_status(202) |> json(%{ok: true, input_id: input_id})

        {:error, :unknown_question} ->
          error(conn, 404, "no such question")

        {:error, reason} ->
          refuse(conn, reason)
      end
    else
      bad_request(conn, "answer must be a non-blank string of at most #{@max_content} characters")
    end
  end

  def cancel(conn, %{"id" => id}), do: done(conn, Agent.cancel(id))

  def withdraw(conn, %{"id" => id, "input_id" => input_id}) do
    case Agent.withdraw(id, input_id) do
      {:error, :not_queued} -> error(conn, 404, "no such queued input")
      result -> done(conn, result)
    end
  end

  def provider(conn, %{"id" => id}) do
    opts = [principal: conn.assigns.principal]

    case Agent.set_provider(id, conn.body_params["provider"], opts) do
      {:error, :invalid_provider} -> bad_request(conn, @providers)
      result -> done(conn, result)
    end
  end

  # ------------------------------------------------------------------

  defp done(conn, :ok), do: json(conn, %{ok: true})
  defp done(conn, {:error, reason}), do: refuse(conn, reason)

  defp listed(conn, nil, body), do: json(conn, Map.put(body, :ok, true))

  # What could still be listed comes with the refusal.
  defp listed(conn, listing_error, body) do
    conn
    |> put_status(503)
    |> json(Map.merge(body, %{ok: false, error: "journal unavailable: #{listing_error}"}))
  end

  defp after_seq(params) do
    case Integer.parse(to_string(Map.get(params, "after", "0"))) do
      {seq, ""} when seq >= 0 -> seq
      _ -> 0
    end
  end

  defp idle_ms do
    case Application.get_env(:cosmo_host, :tool_stream_sse_idle_ms, @sse_idle_ms) do
      ms when is_integer(ms) and ms >= 0 -> ms
      _ -> @sse_idle_ms
    end
  end

  defp send_tool_chunks(conn, chunks) do
    Enum.reduce_while(chunks, {:ok, conn}, fn chunk, {:ok, conn} ->
      case send_sse(conn, chunk_event(chunk)) do
        {:ok, conn} -> {:cont, {:ok, conn}}
        {:error, conn} -> {:halt, {:error, conn}}
      end
    end)
  end

  defp stream_tool_chunks({:error, conn}, _id, _call_id, _last_seq, _idle_ms), do: {:error, conn}

  defp stream_tool_chunks({:ok, conn}, id, call_id, last_seq, idle_ms) do
    receive do
      {:tool_chunk, %{session_id: ^id, call_id: ^call_id, seq: seq} = chunk}
      when seq > last_seq ->
        case send_sse(conn, chunk_event(chunk)) do
          {:ok, conn} -> stream_tool_chunks({:ok, conn}, id, call_id, seq, idle_ms)
          {:error, conn} -> {:error, conn}
        end

      {:tool_chunk, %{session_id: ^id, call_id: ^call_id}} ->
        stream_tool_chunks({:ok, conn}, id, call_id, last_seq, idle_ms)
    after
      idle_ms -> {:ok, conn}
    end
  end

  defp send_stream_done({:ok, conn}) do
    case send_sse(conn, "event: done\ndata: {}\n\n") do
      {:ok, conn} -> conn
      {:error, conn} -> conn
    end
  end

  defp send_stream_done({:error, conn}), do: conn

  defp chunk_event(chunk) do
    data = chunk |> Map.take([:seq, :stream, :text]) |> Jason.encode!()
    "event: chunk\ndata: " <> data <> "\n\n"
  end

  defp send_sse(conn, data) do
    case Plug.Conn.chunk(conn, data) do
      {:ok, conn} -> {:ok, conn}
      {:error, _reason} -> {:error, conn}
    end
  rescue
    Plug.Conn.WrapperError -> {:error, conn}
  catch
    :exit, _reason -> {:error, conn}
  end

  defp parse_flag(params, name) do
    case Map.get(params, name, false) do
      flag when is_boolean(flag) -> {:ok, flag}
      _ -> {:bad_flag, "#{name} must be a boolean"}
    end
  end

  defp open(conn, opts) do
    case conn.assigns[:principal] do
      principal when is_binary(principal) and principal != "" ->
        case open_or_resume([owner: principal] ++ opts) do
          {:ok, id} -> conn |> put_status(201) |> json(%{ok: true, session_id: id})
          {:error, :invalid_link} -> bad_request(conn, "a link is invalid")
          {:error, reason} -> refuse(conn, reason)
        end

      _ ->
        refuse(conn, :operator_only)
    end
  end

  # One link names the work: the session that already serves it is resumed.
  defp open_or_resume(opts) do
    case Keyword.pop(opts, :links) do
      {[link], opts} -> Agent.open_or_resume(link, opts)
      _ -> Agent.open_session(opts)
    end
  end

  # A malformed id never reaches the engine; an unknown one is 404
  # for every per-session route.
  defp require_session(conn, _opts) do
    with id when is_binary(id) <- conn.path_params["id"],
         true <- Regex.match?(@session_id, id),
         {:ok, status} <- Agent.status(id) do
      assign(conn, :session, status)
    else
      {:error, :not_found} -> conn |> error(404, "no such session") |> halt()
      {:error, reason} -> conn |> refuse(reason) |> halt()
      _ -> conn |> error(404, "no such session") |> halt()
    end
  end

  defp text?(value, max) do
    is_binary(value) and String.valid?(value) and String.length(value) <= max and
      String.trim(value) != ""
  end

  defp bad_request(conn, message), do: error(conn, 400, message)

  defp refuse(conn, :not_found), do: error(conn, 404, "not found")

  # Nothing was decided: the caller may try again.
  defp refuse(conn, reason) when reason in [:unavailable, :journal_unavailable],
    do: error(conn, 503, Atom.to_string(reason))

  defp refuse(conn, {:ledger_unavailable, _} = reason), do: error(conn, 503, inspect(reason))

  defp refuse(conn, reason) do
    message = if is_binary(reason), do: reason, else: inspect(reason)
    error(conn, 422, message)
  end

  defp error(conn, status, message) do
    conn |> put_status(status) |> json(%{ok: false, error: message})
  end
end
