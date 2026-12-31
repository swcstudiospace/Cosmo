defmodule CosmoHost.Agent.Provider.GrokBot do
  @moduledoc """
  The Grok Bot model backend: one provider request is one bridge dispatch
  routed to `provider: :grokbot` through `CosmoHost.SessionProvider` and
  watched by a supervised task until the dispatch ends or the window closes.

  Sits alongside `CosmoHost.Agent.Provider.Muse` without changing Muse.
  An unconfigured Grok Bot webhook (or unprovisioned bridge token) returns
  `{:webhook_unconfigured, detail}`, which `CosmoHost.Agent.Session` treats
  as a clear, non-transient failure rather than retrying indefinitely.

  An abandoned dispatch is cancelled on the bridge, except when the caller of a
  `:resumable` request dies: the request made again waits for it by its id
  (`:resume_dispatch_id`), or finds it by its key.

  Application env (`:cosmo_host`): `:agent_grokbot_session` (module with
  `submit/2`, `fetch/1|2`, `fetch_events/1|2`, `cancel/2`), `:agent_grokbot_window_ms`
  (default 30 minutes), `:agent_grokbot_poll_ms` (default 5 seconds).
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
    session = Application.get_env(:cosmo_host, :agent_grokbot_session, SessionProvider)
    session.cancel(id, provider: :grokbot, reason: reason)
  end

  @impl true
  def request(request, reply_to, ref) do
    job = %{
      prompt: Prompt.render(request),
      raw: request[:purpose] == :planning,
      turn: request.turn,
      session_id: request.session_id,
      title: "cosmo agent #{request.session_id} turn #{request.turn}",
      idempotency_key: idempotency_key(request),
      correlation_id: correlation_id(request),
      reply_to: reply_to,
      ref: ref,
      session: Application.get_env(:cosmo_host, :agent_grokbot_session, SessionProvider),
      window_ms: Application.get_env(:cosmo_host, :agent_grokbot_window_ms, @window_ms),
      poll_ms: Application.get_env(:cosmo_host, :agent_grokbot_poll_ms, @poll_ms),
      empty_reads: 3,
      bad_reads: 0,
      read_logged: false,
      resumable: request[:resumable] == true,
      resume_id: request[:resume_dispatch_id]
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

  # The dispatch is left for the retry, which finds it by the same key.
  defp finish(_job, :reattach), do: :ok

  defp finish(job, result), do: send(job.reply_to, {:agent_model, job.ref, result})

  defp cancel(job, id, reason), do: job.session.cancel(id, provider: :grokbot, reason: reason)

  defp attempt(%{resume_id: nil} = job, owner) do
    case job.session.submit(job.prompt,
           provider: :grokbot,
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

  defp check(job, id) do
    case call_fetch(job.session, id) do
      {:ok, meta} when is_map(meta) ->
        case DispatchWait.classify(meta) do
          :completed -> completed(job, id, meta)
          :failed -> classify_failure(id, meta)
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

  defp classify_failure(_id, %{"error_code" => "WEBHOOK_UNCONFIGURED"} = meta) do
    {:error, {:webhook_unconfigured, meta["error"] || "Grok Bot webhook is not configured"}}
  end

  defp classify_failure(_id, %{"transient" => true} = meta) do
    failure = Failure.classify(meta)

    if failure.retryable? and
         (failure.retry_after_ms != nil or
            failure.class in [:rate_limit, :overloaded, :stream_drop]) do
      {:error, {failure.class, failure_details(failure)}}
    else
      {:error, :unavailable}
    end
  end

  defp classify_failure(id, meta) do
    failure = Failure.classify(meta)

    cond do
      failure.class == :quota ->
        {:error, {:quota, failure_details(failure)}}

      failure.class in [:rate_limit, :overloaded, :stream_drop, :context_overflow] and
          (failure.retry_after_ms != nil or failure.class == :context_overflow) ->
        {:error, {failure.class, failure_details(failure)}}

      true ->
        {:error, {:dispatch_failed, id, meta["status"]}}
    end
  end

  defp failure_details(failure) do
    details = %{message: failure.message || "Grok Bot dispatch failed"}

    details =
      if failure.retry_after_ms,
        do: Map.put(details, :retry_after_ms, failure.retry_after_ms),
        else: details

    if failure.reset_at, do: Map.put(details, :reset_at, failure.reset_at), else: details
  end

  defp completed(job, id, meta) do
    case SessionProvider.extract_reply(meta, call_fetch_events(job.session, id)) do
      text when is_binary(text) -> reply(job, text)
      _ -> {:error, :no_reply_text}
    end
  end

  defp call_fetch(session, id) do
    if function_exported?(session, :fetch, 2) do
      session.fetch(id, provider: :grokbot)
    else
      session.fetch(id)
    end
  end

  defp call_fetch_events(session, id) do
    if function_exported?(session, :fetch_events, 2) do
      session.fetch_events(id, provider: :grokbot)
    else
      session.fetch_events(id)
    end
  end

  defp reply(%{raw: true}, text),
    do: {:ok, %{stop: "end", text: text, calls: [], usage: nil}}

  defp reply(job, text), do: Prompt.parse(text, job.turn)

  defp submit_error({:create_failed, _status, %{"error_code" => "WEBHOOK_UNCONFIGURED"} = body}) do
    {:webhook_unconfigured, body["detail"] || "Grok Bot webhook is not configured"}
  end

  defp submit_error({:token_unreadable, _path}) do
    {:webhook_unconfigured, "Grok Bot bridge token is not provisioned"}
  end

  defp submit_error({:create_failed, status, body}), do: Provider.refusal(status, body)

  defp submit_error({:create_transport, _reason}), do: {:submit_failed, :transport}

  defp submit_error(reason) when is_binary(reason) do
    if Provider.bound_text?(reason),
      do: {:capacity, "bridge refused the dispatch: bound reached"},
      else: {:submit_failed, :refused}
  end

  defp submit_error(_other), do: {:submit_failed, :unexpected_response}

  defp now, do: System.monotonic_time(:millisecond)

  # See `Provider.request_digest/1`.
  defp idempotency_key(request), do: "idem-grokbot-" <> Provider.request_digest(request)

  defp correlation_id(request), do: "corr-grokbot-" <> Provider.request_digest(request)
end
