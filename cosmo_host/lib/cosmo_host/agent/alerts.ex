defmodule CosmoHost.Agent.Alerts do
  @moduledoc """
  Tells an operator who is away that a session needs them: one
  `{session_id, kind, reason}` POSTed to the `:url` of `:agent_alerts` when a
  session is given up, or is still held or waiting for an answer `:after_ms`
  later, and again when it then waits for something else. Child sessions are
  alerted as any other. Without a url it does nothing.

  What was sent is remembered in memory, so a restart may alert again. At its
  start it times what every session already waits for.
  """

  use GenServer

  alias CosmoHost.{Agent, Readiness, Telemetry}
  alias CosmoHost.Web.Client

  require Logger

  @event [:cosmo_host, :agent, :session]
  # Session events that alert only if they still hold later, by what the
  # session's status then says it waits for.
  @waiting %{
    held: "held",
    stalled: "held",
    approval: "waiting_approval",
    question: "waiting_question"
  }
  @kinds @waiting |> Map.values() |> Enum.uniq()
  @after_ms 300_000
  @attempts 3
  @retry_ms 5_000
  @timeout_ms 10_000

  @spec start_link(term()) :: GenServer.on_start()
  def start_link(arg), do: GenServer.start_link(__MODULE__, arg, name: __MODULE__)

  @doc false
  def handle_event(@event, _measurements, metadata, alerts),
    do: send(alerts, {:session, metadata})

  # The state is `{session_id, kind} => {timer, sent}`, one timer running for
  # each; `sent` names the wait last alerted, nil before the first.
  @impl true
  def init(_arg) do
    # A handler left by a killed predecessor is replaced.
    _ = :telemetry.detach(__MODULE__)
    :ok = :telemetry.attach(__MODULE__, @event, &__MODULE__.handle_event/4, self())
    {:ok, %{}, {:continue, :seed}}
  end

  # Timers die with the process, and a session that already waits says nothing
  # again: an asked question ends its turn.
  @impl true
  def handle_continue(:seed, waiting) do
    statuses = if url(), do: Agent.list(), else: []

    seeded =
      for %{"id" => id} = status <- statuses,
          kind <- @kinds,
          waiting_for(status, kind),
          into: waiting,
          do: {{id, kind}, {check_later({id, kind}), nil}}

    {:noreply, seeded}
  end

  @impl true
  def handle_info({:session, %{event: :gave_up, session: id} = metadata}, waiting) do
    if url(), do: deliver(id, "given_up", metadata[:reason])
    {:noreply, waiting}
  end

  # A new approval or question starts the clock anew. A session says it is held
  # again on every retry: there the first starts it.
  def handle_info({:session, %{event: event, session: id}}, waiting)
      when is_map_key(@waiting, event) do
    key = {id, @waiting[event]}

    case Map.fetch(waiting, key) do
      {:ok, {timer, sent}} when event in [:approval, :question] ->
        cancel(timer, key)
        {:noreply, Map.put(waiting, key, {check_later(key), sent})}

      :error ->
        if url(),
          do: {:noreply, Map.put(waiting, key, {check_later(key), nil})},
          else: {:noreply, waiting}

      {:ok, _timed} ->
        {:noreply, waiting}
    end
  end

  def handle_info({:session, _other}, waiting), do: {:noreply, waiting}

  def handle_info({:check, {id, kind} = key}, waiting) do
    case Map.fetch(waiting, key) do
      {:ok, {timer, sent}} ->
        cancel(timer, key)

        # Only this session is read: the full listing loads every journal.
        case Readiness.bounded(fn -> Agent.status(id) end, nil) do
          {:ok, %{"state" => state} = status} when state != "unreadable" ->
            case waiting_for(status, kind) do
              nil ->
                {:noreply, Map.delete(waiting, key)}

              {mark, reason} ->
                if sent != {:sent, mark} and url() != nil, do: deliver(id, kind, reason)
                {:noreply, Map.put(waiting, key, {check_later(key), {:sent, mark}})}
            end

          {:error, :not_found} ->
            {:noreply, Map.delete(waiting, key)}

          # It cannot say now: ask again.
          _unknown ->
            {:noreply, Map.put(waiting, key, {check_later(key), sent})}
        end

      :error ->
        {:noreply, waiting}
    end
  end

  # `{which, reason}` when the status waits in this way, else nil. `which` tells
  # one wait from the next.
  defp waiting_for(%{"state" => state}, _kind) when state in ["gave_up", "unreadable"], do: nil

  defp waiting_for(%{"pending_approvals" => [call | _]}, "waiting_approval"),
    do: {call["id"], call["name"]}

  defp waiting_for(%{"questions" => [question | _]}, "waiting_question"),
    do: {question["id"], question["question"]}

  defp waiting_for(%{"state" => "held"} = status, "held"),
    do: {status["held_since"], status["held_reason"]}

  defp waiting_for(_status, _kind), do: nil

  defp config, do: Application.get_env(:cosmo_host, :agent_alerts, [])

  defp url do
    case config()[:url] do
      url when is_binary(url) and url != "" -> url
      _ -> nil
    end
  end

  defp check_later(key),
    do: Process.send_after(self(), {:check, key}, Keyword.get(config(), :after_ms, @after_ms))

  # A timer that has already fired leaves its message: it goes too.
  defp cancel(timer, key) do
    if Process.cancel_timer(timer) == false do
      receive do
        {:check, ^key} -> :ok
      after
        0 -> :ok
      end
    end
  end

  defp deliver(id, kind, reason) do
    url = url()
    post = Keyword.get(config(), :post, &__MODULE__.http_post/2)
    retry_ms = Keyword.get(config(), :retry_ms, @retry_ms)
    body = %{session_id: id, kind: kind, reason: short(reason)}

    {:ok, _pid} =
      Task.Supervisor.start_child(CosmoHost.Agent.TaskSupervisor, fn ->
        outcome = attempt(post, url, body, retry_ms, @attempts)
        detail = "session=#{id} kind=#{kind}"
        Telemetry.record("agent.alert", outcome, detail, "agent/" <> id)
      end)
  end

  defp attempt(post, url, body, retry_ms, left) do
    case post.(url, body) do
      :ok ->
        "sent"

      {:error, _reason} when left > 1 ->
        Process.sleep(retry_ms)
        attempt(post, url, body, retry_ms, left - 1)

      {:error, reason} ->
        # The url may carry a token: it is not logged.
        Logger.warning(
          "alert for session #{body.session_id} (#{body.kind}) not delivered: #{inspect(reason)}"
        )

        "failed"
    end
  end

  # A reason may hold tool arguments or error bodies: only its name leaves.
  defp short(nil), do: nil
  defp short(reason) when is_atom(reason), do: Atom.to_string(reason)

  defp short(reason) when is_tuple(reason) and tuple_size(reason) > 0,
    do: short(elem(reason, 0))

  defp short(reason) when is_binary(reason),
    do: if(Regex.match?(~r/\A[\w .:-]{1,80}\z/, reason), do: reason)

  defp short(_reason), do: nil

  @doc false
  @spec http_post(String.t(), map()) :: :ok | {:error, term()}
  def http_post(url, body) do
    request = {String.to_charlist(url), [], ~c"application/json", Jason.encode!(body)}

    options = [
      timeout: @timeout_ms,
      connect_timeout: 8_000,
      autoredirect: false,
      ssl: Client.tls(URI.parse(url).host)
    ]

    case :httpc.request(:post, request, options, body_format: :binary) do
      {:ok, {{_version, status, _phrase}, _headers, _reply}} when status in 200..299 -> :ok
      {:ok, {{_version, status, _phrase}, _headers, _reply}} -> {:error, status}
      {:error, reason} -> {:error, reason}
    end
  end
end
