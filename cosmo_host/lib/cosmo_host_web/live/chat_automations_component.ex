defmodule CosmoHostWeb.ChatAutomationsComponent do
  @moduledoc """
  The console chat's "Automations" view: schedules that run a prompt in a chat
  on a timer, and standing goals a chat's work is judged against. Schedules and
  goals live in `CosmoHost.Agent.Scheduler` and `CosmoHost.Agent.Goals`; the
  component holds no state of its own beyond what the last read returned.
  """

  use CosmoHostWeb, :live_component

  alias CosmoHost.Agent.{Goals, Scheduler}

  @goal_limit 50
  @min_every_s 60
  @max_every_s 31_536_000

  @impl true
  def mount(socket) do
    {:ok, assign(socket, chats: [], schedules: [], goals: [], error: nil)}
  end

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, assigns)
    {:ok, refresh(socket)}
  end

  @impl true
  def handle_event("create", params, socket) do
    session_id = params["session_id"]
    kind = params["kind"]
    prompt = params["prompt"] || ""

    cond do
      not known_chat?(socket, session_id) ->
        {:noreply, error(socket, "Choose one of the chats in the list.")}

      String.trim(prompt) == "" ->
        {:noreply, error(socket, "Write the prompt the schedule should run.")}

      kind == "every" ->
        case Integer.parse(to_string(params["every_seconds"] || "")) do
          {seconds, ""} when seconds >= @min_every_s and seconds <= @max_every_s ->
            add_schedule(socket, session_id, {:every, seconds * 1_000}, prompt)

          _other ->
            {:noreply, error(socket, "Every needs whole seconds from 60 to 31536000.")}
        end

      kind == "at" ->
        case DateTime.from_iso8601(to_string(params["at"] || "")) do
          {:ok, at, 0} ->
            add_schedule(socket, session_id, {:at, at}, prompt)

          _other ->
            {:noreply, error(socket, "Give a UTC time in ISO 8601, e.g. 2026-12-31T09:00:00Z.")}
        end

      true ->
        {:noreply, error(socket, "Choose a schedule kind: every or at.")}
    end
  end

  def handle_event(event, %{"id" => id}, socket) when event in ~w(pause resume delete) do
    result =
      case event do
        "pause" -> Scheduler.pause(id)
        "resume" -> Scheduler.resume(id)
        "delete" -> Scheduler.remove(id)
      end

    case result do
      :ok ->
        {:noreply, socket |> assign(:error, nil) |> refresh()}

      {:ok, _schedule} ->
        {:noreply, socket |> assign(:error, nil) |> refresh()}

      {:error, reason} ->
        {:noreply, error(socket, "Schedule #{event} failed: #{describe(reason)}")}
    end
  end

  def handle_event("set_goal", %{"session_id" => session_id, "goal" => goal}, socket) do
    case Goals.set(session_id, goal) do
      {:ok, _view} -> {:noreply, socket |> assign(:error, nil) |> refresh()}
      {:error, reason} -> {:noreply, error(socket, "Set goal failed: #{describe(reason)}")}
    end
  end

  def handle_event("clear_goal", %{"session_id" => session_id}, socket) do
    case Goals.clear(session_id) do
      :ok -> {:noreply, socket |> assign(:error, nil) |> refresh()}
      {:error, reason} -> {:noreply, error(socket, "Clear goal failed: #{describe(reason)}")}
    end
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <div class="cc-automations">
      <header class="cc-auto-head">
        <h2>Automations</h2>
        <p class="cc-muted">
          Schedules run a prompt in a chat on a timer; goals keep a chat's work judged against a standing goal.
        </p>
      </header>

      <p :if={@error} class="cc-error-text" role="alert">{@error}</p>

      <section class="cc-auto-section">
        <h3>New schedule</h3>
        <form
          id="cc-auto-schedule-form"
          class="cc-card cc-auto-form"
          phx-submit="create"
          phx-target={@myself}
        >
          <div class="cc-form-row">
            <label class="cc-field">
              <span>Chat</span>
              <select name="session_id" class="cc-input">
                <option :for={chat <- @chats} value={chat.id}>{chat_label(chat)}</option>
              </select>
            </label>
            <label class="cc-field">
              <span>Kind</span>
              <select name="kind" class="cc-input">
                <option value="every">every</option>
                <option value="at">at</option>
              </select>
            </label>
          </div>
          <div class="cc-form-row">
            <label class="cc-field">
              <span>Every</span>
              <input
                type="text"
                name="every_seconds"
                class="cc-input"
                placeholder="seconds (min 60)"
              />
            </label>
            <label class="cc-field">
              <span>At</span>
              <input
                type="text"
                name="at"
                class="cc-input"
                placeholder="ISO 8601 UTC, e.g. 2026-12-31T09:00:00Z"
              />
            </label>
          </div>
          <label class="cc-field">
            <span>Prompt</span>
            <textarea
              name="prompt"
              class="cc-input cc-input-text"
              rows="3"
              placeholder="What should the chat do?"
            ></textarea>
          </label>
          <div class="cc-form-row">
            <button type="submit" class="cc-btn cc-btn-primary">Create schedule</button>
          </div>
        </form>
      </section>

      <section class="cc-auto-section">
        <h3>Schedules</h3>
        <p :if={@schedules == []} class="cc-muted">No schedules yet.</p>
        <div class="cc-auto-list">
          <article :for={schedule <- @schedules} class="cc-card cc-auto-card">
            <div class="cc-auto-card-head">
              <span class={"cc-badge cc-badge-#{schedule["state"]}"}>{schedule["state"]}</span>
              <span class="cc-muted">
                {chat_title(@chats, schedule["session_id"])}
              </span>
            </div>
            <p class="cc-auto-prompt">{clamp(schedule["prompt"], 160)}</p>
            <p class="cc-muted cc-auto-meta">
              {cadence(schedule)} · next {format_at(schedule["next_at"])} · {occurrences(schedule)} occurrences
            </p>
            <div class="cc-auto-actions">
              <button
                :if={schedule["state"] == "active"}
                type="button"
                class="cc-btn"
                phx-click="pause"
                phx-value-id={schedule["id"]}
                phx-target={@myself}
              >
                Pause
              </button>
              <button
                :if={schedule["state"] in ["paused", "failed"]}
                type="button"
                class="cc-btn"
                phx-click="resume"
                phx-value-id={schedule["id"]}
                phx-target={@myself}
              >
                Resume
              </button>
              <button
                type="button"
                class="cc-btn cc-btn-danger"
                phx-click="delete"
                phx-value-id={schedule["id"]}
                phx-target={@myself}
              >
                Delete
              </button>
            </div>
          </article>
        </div>
      </section>

      <section class="cc-auto-section">
        <h3>Goals</h3>
        <form
          id="cc-auto-goal-form"
          class="cc-card cc-auto-form"
          phx-submit="set_goal"
          phx-target={@myself}
        >
          <div class="cc-form-row">
            <label class="cc-field">
              <span>Chat</span>
              <select name="session_id" class="cc-input">
                <option :for={chat <- @chats} value={chat.id}>{chat_label(chat)}</option>
              </select>
            </label>
            <label class="cc-field">
              <span>Goal</span>
              <input
                type="text"
                name="goal"
                class="cc-input"
                placeholder="What the chat should aim for"
              />
            </label>
          </div>
          <div class="cc-form-row">
            <button type="submit" class="cc-btn cc-btn-primary">Set goal</button>
          </div>
        </form>
        <p :if={@goals == []} class="cc-muted">No goals set.</p>
        <div class="cc-auto-list">
          <article :for={entry <- @goals} class="cc-card cc-auto-card">
            <div class="cc-auto-card-head">
              <span class="cc-badge">{goal_field(entry.goal, "status")}</span>
              <span class="cc-muted">{entry.title}</span>
            </div>
            <p class="cc-auto-prompt">{goal_field(entry.goal, "goal")}</p>
            <p class="cc-muted cc-auto-meta">
              {turns_text(entry.goal)}
            </p>
            <div class="cc-auto-actions">
              <button
                type="button"
                class="cc-btn"
                phx-click="clear_goal"
                phx-value-session_id={entry.session_id}
                phx-target={@myself}
              >
                Clear goal
              </button>
            </div>
          </article>
        </div>
      </section>
    </div>
    """
  end

  # -- data ------------------------------------------------------------------

  defp refresh(socket) do
    chats = socket.assigns.chats || []

    schedules =
      case Scheduler.list(nil) do
        {:ok, list} when is_list(list) -> list
        _other -> []
      end

    goals =
      chats
      |> Enum.take(@goal_limit)
      |> Enum.flat_map(fn chat ->
        case goal_for(chat.id) do
          nil -> []
          goal -> [%{session_id: chat.id, title: chat_title(chats, chat.id), goal: goal}]
        end
      end)

    assign(socket, schedules: schedules, goals: goals)
  end

  defp goal_for(id) do
    case Goals.get(id) do
      {:ok, goal} when is_map(goal) -> goal
      _other -> nil
    end
  rescue
    _error -> nil
  catch
    :exit, _reason -> nil
  end

  defp known_chat?(socket, id) when is_binary(id) do
    Enum.any?(socket.assigns.chats || [], &(&1.id == id))
  end

  defp known_chat?(_socket, _id), do: false

  defp add_schedule(socket, session_id, spec, prompt) do
    case Scheduler.add(session_id, spec, prompt) do
      {:ok, _schedule} -> {:noreply, socket |> assign(:error, nil) |> refresh()}
      {:error, reason} -> {:noreply, error(socket, "Create schedule failed: #{describe(reason)}")}
    end
  end

  defp error(socket, message), do: assign(socket, :error, message)

  defp describe(reason) when is_binary(reason), do: reason
  defp describe(reason), do: inspect(reason)

  # -- view helpers ----------------------------------------------------------

  defp chat_label(%{title: title, id: id}), do: "#{title || "New chat"} — #{id}"

  defp chat_title(chats, session_id) do
    case Enum.find(chats || [], &(&1.id == session_id)) do
      nil -> session_id
      chat -> chat.title || "New chat"
    end
  end

  defp clamp(text, limit) when is_binary(text) do
    if String.length(text) <= limit, do: text, else: String.slice(text, 0, limit) <> "…"
  end

  defp clamp(_text, _limit), do: ""

  defp cadence(%{"kind" => "every", "every_seconds" => seconds}) when is_integer(seconds),
    do: "every #{seconds}s"

  defp cadence(%{"kind" => "once", "next_at" => at}) when is_binary(at),
    do: "once at #{format_at(at)}"

  defp cadence(%{"kind" => "once"}), do: "once"
  defp cadence(_schedule), do: "schedule"

  defp format_at(nil), do: "—"

  defp format_at(at) when is_binary(at) do
    case DateTime.from_iso8601(at) do
      {:ok, time, _offset} -> Calendar.strftime(time, "%Y-%m-%d %H:%M UTC")
      _other -> at
    end
  end

  defp format_at(_at), do: "—"

  defp occurrences(%{"occurrences" => list}) when is_list(list), do: length(list)
  defp occurrences(_schedule), do: 0

  defp goal_field(goal, key) when is_map(goal) do
    case Map.get(goal, key) do
      value when is_binary(value) -> value
      nil -> "—"
      value -> to_string(value)
    end
  end

  defp goal_field(_goal, _key), do: "—"

  defp turns_text(goal) when is_map(goal) do
    turns = Map.get(goal, "turns")
    max_turns = Map.get(goal, "max_turns")

    if is_integer(turns) and is_integer(max_turns) do
      "turns left: #{max(0, max_turns - turns)} of #{max_turns}"
    else
      ""
    end
  end

  defp turns_text(_goal), do: ""
end
