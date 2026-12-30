defmodule CosmoHost.Agent.Provider.GrokBot do
  @moduledoc """
  The Grok Bot model backend: one provider request is one bridge dispatch
  routed to `provider: :grokbot` through `CosmoHost.SessionProvider` and
  watched by a supervised task until the dispatch ends or the window closes.

  Sits alongside `CosmoHost.Agent.Provider.Muse` without changing Muse.
  An unconfigured Grok Bot webhook (or unprovisioned bridge token) returns
  `{:webhook_unconfigured, detail}`, which `CosmoHost.Agent.Session` treats
  as a clear, non-transient failure rather than retrying indefinitely.

  Application env (`:cosmo_host`): `:agent_grokbot_session` (module with
  `submit/2`, `fetch/1|2`, `fetch_events/1|2`), `:agent_grokbot_window_ms`
  (default 30 minutes), `:agent_grokbot_poll_ms` (default 5 seconds).
  """

  @behaviour CosmoHost.Agent.Provider

  alias CosmoHost.Agent.Provider.Prompt
  alias CosmoHost.{DispatchWait, SessionProvider}

  @slots [
    :cosmo_agent_grokbot_slot_1,
    :cosmo_agent_grokbot_slot_2,
    :cosmo_agent_grokbot_slot_3
  ]
  @window_ms 30 * 60 * 1_000
  @poll_ms 5_000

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
      empty_reads: 3
    }

    caller = self()
    handshake = make_ref()

    case Task.Supervisor.start_child(CosmoHost.Agent.TaskSupervisor, fn ->
           run(job, caller, handshake)
         end) do
      {:ok, pid} -> await_slot(pid, handshake)
      {:error, reason} -> {:error, {:provider_start_failed, reason}}
    end
  end

  defp await_slot(pid, handshake) do
    monitor = Process.monitor(pid)

    receive do
      {^handshake, :reserved} ->
        Process.demonitor(monitor, [:flush])
        {:started, pid}

      {^handshake, :full} ->
        Process.demonitor(monitor, [:flush])
        {:error, {:capacity, "#{length(@slots)} Grok Bot requests are already in flight"}}

      {:DOWN, ^monitor, :process, ^pid, _reason} ->
        {:error, :provider_start_failed}
    after
      5_000 ->
        _ = Task.Supervisor.terminate_child(CosmoHost.Agent.TaskSupervisor, pid)
        {:error, :provider_start_failed}
    end
  end

  defp run(job, caller, handshake) do
    case Enum.find(@slots, &register/1) do
      nil ->
        send(caller, {handshake, :full})

      slot ->
        send(caller, {handshake, :reserved})
        owner = Process.monitor(job.reply_to)

        result =
          try do
            attempt(job, owner)
          rescue
            _ -> {:error, {:provider_crash, :error}}
          catch
            kind, _ -> {:error, {:provider_crash, kind}}
          end

        try do
          Process.unregister(slot)
        rescue
          ArgumentError -> :ok
        end

        unless result == :owner_down do
          send(job.reply_to, {:agent_model, job.ref, result})
        end
    end
  end

  defp register(name) do
    Process.register(self(), name)
  rescue
    ArgumentError -> false
  end

  defp attempt(job, owner) do
    case job.session.submit(job.prompt,
           provider: :grokbot,
           reason: "Cosmo agent turn",
           title: job.title,
           idempotency_key: job.idempotency_key,
           correlation_id: job.correlation_id
         ) do
      {:ok, id} -> wait(job, id, now() + job.window_ms, owner)
      {:error, reason} -> {:error, submit_error(reason)}
    end
  catch
    kind, _reason -> {:error, {:provider_crash, kind}}
  end

  defp wait(job, id, deadline, owner) do
    case deadline - now() do
      remaining when remaining <= 0 ->
        {:error, :timeout}

      remaining ->
        tick = make_ref()
        Process.send_after(self(), tick, min(job.poll_ms, remaining))

        receive do
          ^tick ->
            case check(job, id) do
              :pending ->
                wait(job, id, deadline, owner)

              {:error, :no_reply_text} when job.empty_reads > 0 ->
                wait(%{job | empty_reads: job.empty_reads - 1}, id, deadline, owner)

              result ->
                result
            end

          {:DOWN, ^owner, :process, _pid, _reason} ->
            :owner_down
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

      _ ->
        :pending
    end
  rescue
    _ -> :pending
  catch
    _kind, _reason -> :pending
  end

  defp classify_failure(_id, %{"error_code" => "WEBHOOK_UNCONFIGURED"} = meta) do
    {:error, {:webhook_unconfigured, meta["error"] || "Grok Bot webhook is not configured"}}
  end

  defp classify_failure(_id, %{"transient" => true}), do: {:error, :unavailable}

  defp classify_failure(id, meta), do: {:error, {:dispatch_failed, id, meta["status"]}}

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

  defp submit_error({:create_failed, status, _body}) when status in [409, 429],
    do: capacity(status)

  defp submit_error({:create_failed, status, body}) do
    if bound_text?(inspect(body)), do: capacity(status), else: {:submit_failed, status}
  end

  defp submit_error({:create_transport, _reason}), do: {:submit_failed, :transport}

  defp submit_error(reason) when is_binary(reason) do
    if bound_text?(reason),
      do: {:capacity, "bridge refused the dispatch: bound reached"},
      else: {:submit_failed, :refused}
  end

  defp submit_error(_other), do: {:submit_failed, :unexpected_response}

  defp capacity(status), do: {:capacity, "bridge refused the dispatch (HTTP #{status})"}

  defp bound_text?(text),
    do: Regex.match?(~r/(in[ _-]?flight|hourly|rate)[ _-](dispatch[ _-])?(bound|limit)/i, text)

  defp now, do: System.monotonic_time(:millisecond)

  # Stable across retries of the same session turn and request, so a lost
  # submit response cannot mint a second work order.
  defp idempotency_key(request) do
    "idem-grokbot-" <> request_digest(request)
  end

  defp correlation_id(request) do
    "corr-grokbot-" <> request_digest(request)
  end

  defp request_digest(request) do
    material =
      Map.take(request, [
        :session_id,
        :turn,
        :messages,
        :tools,
        :nudge,
        :mode,
        :purpose,
        :system,
        :user
      ])

    :crypto.hash(:sha256, :erlang.term_to_binary(material))
    |> Base.encode16(case: :lower)
  end
end
