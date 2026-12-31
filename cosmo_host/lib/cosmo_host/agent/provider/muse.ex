defmodule CosmoHost.Agent.Provider.Muse do
  @moduledoc """
  The Muse model backend: one provider request is one bridge dispatch,
  submitted through `CosmoHost.SessionProvider` and watched by a
  supervised task that wakes on a timer until the dispatch ends or the
  window closes.

  A request's task first waits its turn for one of the node's slots
  (`Provider.Slots`), so that no more than those are in flight.
  The bridge token stays inside `SessionProvider`; error reasons carry
  no response body and no exception message.

  A dispatch that is abandoned (`:agent_cancel`, the window closing or the
  caller dying) is cancelled on the bridge, so that it holds no bridge slot.
  When the caller of a `:resumable` request dies it is left running: the request
  made again waits for it by its id (`:resume_dispatch_id`), or finds it by its
  key.

  A `purpose: :planning` request is passed raw: its system and user text
  are the prompt, and the reply is returned as it is, never parsed.

  Application env (`:cosmo_host`): `:agent_muse_session` (module with
  `submit/2`, `fetch/1`, `fetch_events/1`, `cancel/2`), `:agent_muse_window_ms`
  (default 30 minutes), `:agent_muse_poll_ms` (default 5 seconds).
  """

  @behaviour CosmoHost.Agent.Provider

  alias CosmoHost.Agent.Provider
  alias CosmoHost.Agent.Provider.{Failure, Prompt, Slots}
  alias CosmoHost.{DispatchWait, SessionProvider}

  @window_ms 30 * 60 * 1_000
  @poll_ms 5_000

  @impl true
  defdelegate transcript_budget(request), to: Prompt

  @impl true
  def cancel_dispatch(id, reason) do
    session = Application.get_env(:cosmo_host, :agent_muse_session, SessionProvider)
    session.cancel(id, reason: reason)
  end

  @impl true
  def request(request, reply_to, ref) do
    resumable = request[:resumable] == true

    # A turn's or a judge's request made again as it was (a lost submit) finds
    # its dispatch; a planning or summary request asked twice, a refused plan
    # answer say, wants a new reply.
    digest = if request[:purpose] == nil, do: Provider.request_digest(request)

    job = %{
      prompt: Prompt.render(request),
      raw: request[:purpose] == :planning,
      turn: request.turn,
      title: "cosmo agent #{request.session_id} turn #{request.turn}",
      reply_to: reply_to,
      ref: ref,
      session: Application.get_env(:cosmo_host, :agent_muse_session, SessionProvider),
      window_ms: Application.get_env(:cosmo_host, :agent_muse_window_ms, @window_ms),
      poll_ms: Application.get_env(:cosmo_host, :agent_muse_poll_ms, @poll_ms),
      # Reads of a finished dispatch's reply before it counts as having none.
      empty_reads: 3,
      bad_reads: 0,
      read_logged: false,
      resumable: resumable,
      resume_id: request[:resume_dispatch_id],
      idempotency_key: digest && "idem-muse-" <> digest,
      correlation_id: digest && "corr-muse-" <> digest
    }

    case Task.Supervisor.start_child(CosmoHost.Agent.TaskSupervisor, fn -> run(job) end) do
      {:ok, pid} -> {:started, pid}
      {:error, reason} -> {:error, {:provider_start_failed, reason}}
    end
  end

  defp run(job) do
    owner = Process.monitor(job.reply_to)

    case Slots.acquire(__MODULE__, job.reply_to, owner) do
      :ok ->
        send(job.reply_to, {:agent_slot, job.ref})

        result =
          try do
            attempt(job, owner)
          rescue
            _ -> {:error, {:provider_crash, :error}}
          catch
            kind, _ -> {:error, {:provider_crash, kind}}
          end

        Slots.release()
        finish(job, result)

      # Still in line: an earlier dispatch it was to wait for is abandoned too.
      :cancelled ->
        if job.resume_id, do: cancel(job, job.resume_id, "cancelled by the host")

      :owner_down ->
        if job.resume_id && not job.resumable,
          do: cancel(job, job.resume_id, "the caller stopped")

      :unavailable ->
        finish(job, {:error, :unavailable})
    end
  end

  # The slot is free by now: a cancel that takes long holds up no other request.
  defp finish(job, {:abandon, id, reason}), do: cancel(job, id, reason)

  # Cancelled before the error is delivered, so before any retry is submitted.
  defp finish(job, {:expired, id}) do
    cancel(job, id, "the window closed")
    finish(job, {:error, :timeout})
  end

  # The dispatch is left for the request made again.
  defp finish(_job, :reattach), do: :ok

  defp finish(job, result), do: send(job.reply_to, {:agent_model, job.ref, result})

  defp cancel(job, id, reason), do: job.session.cancel(id, reason: reason)

  defp attempt(%{resume_id: nil} = job, owner) do
    case job.session.submit(job.prompt,
           reason: "Cosmo agent turn",
           title: job.title,
           idempotency_key: job.idempotency_key,
           correlation_id: job.correlation_id
         ) do
      {:ok, id} ->
        if job.resumable, do: send(job.reply_to, {:agent_dispatch, job.ref, id})
        wait(job, id, now() + job.window_ms, owner)

      {:error, reason} ->
        {:error, submit_error(reason)}
    end
  catch
    kind, _reason -> {:error, {:provider_crash, kind}}
  end

  # A dispatch taken up again: one that is over without a reply is asked anew.
  defp attempt(%{resume_id: id} = job, owner) do
    case wait(job, id, now() + job.window_ms, owner) do
      {:error, {:dispatch_failed, _id, _status}} -> {:error, :unavailable}
      {:error, {:http_error, 404}} -> {:error, :unavailable}
      result -> result
    end
  end

  defp wait(job, id, deadline, owner) do
    case deadline - now() do
      remaining when remaining <= 0 ->
        {:expired, id}

      remaining ->
        tick = make_ref()
        Process.send_after(self(), tick, min(job.poll_ms, remaining))

        receive do
          ^tick ->
            case check(job, id) do
              :pending ->
                wait(%{job | bad_reads: 0}, id, deadline, owner)

              {:read_error, reason} ->
                case Provider.read_failed(job, reason) do
                  {:cont, job} -> wait(job, id, deadline, owner)
                  {:halt, result} -> result
                end

              # A failed events read looks like an empty reply: ask again.
              {:error, :no_reply_text} when job.empty_reads > 0 ->
                wait(%{job | empty_reads: job.empty_reads - 1}, id, deadline, owner)

              result ->
                result
            end

          :agent_cancel ->
            {:abandon, id, "cancelled by the host"}

          {:DOWN, ^owner, :process, _pid, _reason} ->
            if job.resumable, do: :reattach, else: {:abandon, id, "the caller stopped"}
        end
    end
  end

  # A bridge read that fails is retried on the next tick; the window bounds it.
  defp check(job, id) do
    case job.session.fetch(id) do
      {:ok, meta} when is_map(meta) ->
        case DispatchWait.classify(meta) do
          :completed -> completed(job, id, meta)
          :failed -> failure_from_meta(id, meta)
          _ -> :pending
        end

      {:error, {:status_http, 404, _body}} ->
        {:error, {:http_error, 404}}

      {:error, reason} ->
        {:read_error, reason}

      _ ->
        {:read_error, :unexpected_response}
    end
  rescue
    _ -> {:read_error, :raised}
  catch
    _kind, _reason -> {:read_error, :raised}
  end

  # A failed dispatch carries any provider Retry-After / error class through.
  defp failure_from_meta(id, meta) do
    failure = Failure.classify(meta)
    details = failure_details(failure)

    cond do
      failure.class == :quota ->
        {:error, {:quota, details}}

      failure.class in [:rate_limit, :overloaded, :stream_drop, :context_overflow] ->
        {:error, {failure.class, details}}

      failure.class in [:auth, :invalid_request] ->
        {:error, {failure.class, details}}

      true ->
        {:error, {:dispatch_failed, id, meta["status"]}}
    end
  end

  defp failure_details(failure) do
    details = %{message: failure.message || "bridge dispatch failed"}

    details =
      if failure.retry_after_ms,
        do: Map.put(details, :retry_after_ms, failure.retry_after_ms),
        else: details

    if failure.reset_at, do: Map.put(details, :reset_at, failure.reset_at), else: details
  end

  defp completed(job, id, meta) do
    case SessionProvider.extract_reply(meta, job.session.fetch_events(id)) do
      text when is_binary(text) -> reply(job, text)
      _ -> {:error, :no_reply_text}
    end
  end

  defp reply(%{raw: true}, text),
    do: {:ok, %{stop: "end", text: text, calls: [], usage: nil}}

  defp reply(job, text), do: Prompt.parse(text, job.turn)

  defp submit_error({:create_failed, status, body}), do: Provider.refusal(status, body)

  # `CosmoHost.MuseSpace` answers `{:http, status, body}` and
  # `{:transport, reason}` where `SessionProvider` answers `:create_failed`
  # and `:create_transport`; both reach this function.
  defp submit_error({:http, status, body}) when is_integer(status),
    do: Provider.refusal(status, body)

  # Unreadable while the token is rotated: waited out, not a failed turn.
  defp submit_error({:token_unreadable, _path}), do: {:submit_failed, :token_unreadable}

  defp submit_error({:create_transport, _reason}), do: {:submit_failed, :transport}
  defp submit_error({:transport, _reason}), do: {:submit_failed, :transport}

  # A prompt the relay will refuse whatever the bridge's state: not retried.
  defp submit_error(:empty_prompt), do: {:invalid_request, %{message: "empty prompt"}}
  defp submit_error(:prompt_too_large), do: {:invalid_request, %{message: "prompt too large"}}

  defp submit_error(reason) when is_binary(reason) do
    if Provider.bound_text?(reason),
      do: {:capacity, "bridge refused the dispatch: bound reached"},
      else: {:submit_failed, :refused}
  end

  defp submit_error(_other), do: {:submit_failed, :unexpected_response}

  defp now, do: System.monotonic_time(:millisecond)
end
