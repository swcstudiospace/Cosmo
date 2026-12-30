defmodule CosmoHostWeb.AgentLive do
  @moduledoc """
  The Agents page of the console face: the agent engine's sessions,
  the open session's transcript (inputs, replies, tool calls and
  results), input submission, approval and question answers, the
  execute/plan mode, the session's plan, cancel, retry, pause and resume.
  Reading a stopped session starts nothing.

  Everything goes through `CosmoHost.Agent`; the page holds no agent
  state of its own. The open session's `{:agent_event, ...}` messages
  refresh it at once; a slow timer keeps the other sessions' states
  current. The console sits behind operator authentication, so it
  always acts as the `operator` principal. All content is rendered
  escaped.
  """

  use CosmoHostWeb, :live_view

  import CosmoHostWeb.ConsoleComponents

  alias CosmoHost.Agent

  @refresh_ms 15_000
  @principal "operator"
  @lanes ~w(follow_up steering aside continuation)

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Process.send_after(self(), :refresh, @refresh_ms)
      Agent.subscribe_turns()
      Agent.subscribe_writes()
    end

    {:ok,
     socket
     |> assign(:active, :agents)
     |> assign(:page_title, "Agents · Cosmo Console")
     |> assign(:lanes, @lanes)
     |> assign(:selected, nil)
     # Statuses of stopped sessions, so a refresh does not reload their journals.
     |> assign(:stopped, %{})
     # Bumped on each accepted input so the form is replaced by an empty one.
     |> assign(:sent, 0)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    {:noreply, socket |> select(params["session"]) |> load()}
  end

  @impl true
  def handle_info(:refresh, socket) do
    Process.send_after(self(), :refresh, @refresh_ms)
    {:noreply, load(socket)}
  end

  # Only the open session changed: the others wait for the timer.
  def handle_info({:agent_event, id, _entry}, %{assigns: %{selected: id}} = socket) do
    socket = load_selected(socket)
    {:noreply, update(socket, :sessions, &refresh_row(&1, socket.assigns.status))}
  end

  # A session that ran a turn has a new journal: read it again once it stops.
  # Refreshes run in this same process, so a turn that ends during one is
  # handled after it and drops the entry it cached.
  def handle_info({:agent_turn, id, _summary}, socket),
    do: {:noreply, update(socket, :stopped, &Map.delete(&1, id))}

  # Written while stopped: no turn follows that would show it.
  def handle_info({:agent_written, id}, socket),
    do: {:noreply, socket |> update(:stopped, &Map.delete(&1, id)) |> load()}

  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def handle_event("open_session", params, socket) do
    title =
      case String.trim(params["title"] || "") do
        "" -> []
        title -> [title: title]
      end

    case Agent.open_session([owner: @principal] ++ title) do
      {:ok, id} -> {:noreply, push_patch(socket, to: session_path(id))}
      {:error, reason} -> {:noreply, failed(socket, "open session", reason)}
    end
  end

  def handle_event("send", %{"content" => content, "lane" => lane}, socket)
      when lane in @lanes do
    id = socket.assigns.selected

    cond do
      String.trim(content) == "" ->
        {:noreply, put_flash(socket, :error, "input is blank")}

      true ->
        case Agent.submit(id, content, lane: lane, source: "operator") do
          {:ok, _input_id} ->
            {:noreply, socket |> clear_flash() |> update(:sent, &(&1 + 1)) |> load()}

          {:error, reason} ->
            {:noreply, failed(socket, "send", reason)}
        end
    end
  end

  def handle_event("answer", %{"call_id" => call_id, "decision" => decision}, socket)
      when decision in ["approve", "deny"] do
    id = socket.assigns.selected
    opts = [principal: @principal]

    case Agent.answer_approval(id, call_id, decision == "approve", opts) do
      :ok -> {:noreply, socket |> clear_flash() |> load()}
      {:error, reason} -> {:noreply, socket |> failed(decision, reason) |> load()}
    end
  end

  def handle_event("mode", %{"mode" => mode}, socket) do
    case Agent.set_mode(socket.assigns.selected, mode, principal: @principal) do
      :ok -> {:noreply, socket |> clear_flash() |> load()}
      {:error, reason} -> {:noreply, failed(socket, "mode switch", reason)}
    end
  end

  def handle_event("answer_question", %{"question_id" => qid, "answer" => answer}, socket) do
    case Agent.answer_question(socket.assigns.selected, qid, answer, principal: @principal) do
      {:ok, _input_id} -> {:noreply, socket |> clear_flash() |> load()}
      {:error, reason} -> {:noreply, socket |> failed("answer", reason) |> load()}
    end
  end

  def handle_event("cancel", _params, socket),
    do: done(socket, "cancel", Agent.cancel(socket.assigns.selected))

  def handle_event("retry", _params, socket),
    do: done(socket, "retry", Agent.retry(socket.assigns.selected))

  def handle_event("provider", %{"provider" => name}, socket) do
    result = Agent.set_provider(socket.assigns.selected, name, principal: @principal)
    done(socket, "switch provider", result)
  end

  def handle_event("halt", _params, socket),
    do: done(socket, "pause", Agent.halt(socket.assigns.selected))

  def handle_event("unhalt", _params, socket),
    do: done(socket, "unpause", Agent.resume(socket.assigns.selected))

  # Takes up a stopped session's work: reading it does not.
  def handle_event("revive", _params, socket) do
    id = socket.assigns.selected
    socket = update(socket, :stopped, &Map.delete(&1, id))
    done(socket, "resume", CosmoHost.Agent.Warden.revive(id))
  end

  # ------------------------------------------------------------------

  defp done(socket, what, {:error, reason}),
    do: {:noreply, socket |> failed(what, reason) |> load()}

  defp done(socket, _what, _ok), do: {:noreply, socket |> clear_flash() |> load()}

  defp select(socket, id) do
    id = if is_binary(id) and Regex.match?(~r/\Aagt-[0-9a-f]{16}\z/, id), do: id
    previous = socket.assigns.selected

    if connected?(socket) and id != previous do
      if previous, do: Phoenix.PubSub.unsubscribe(CosmoHost.PubSub, "agent:" <> previous)
      if id, do: Agent.subscribe(id)
    end

    assign(socket, :selected, id)
  end

  defp load(socket) do
    socket = load_selected(socket)
    {sessions, stopped, listing_error} = Agent.list_cached(socket.assigns.stopped)

    socket
    |> assign(:sessions, sessions)
    |> assign(:stopped, stopped)
    |> assign(:listing_error, listing_error)
  end

  # A held or given-up session that is not running waits for the operator.
  defp stopped?(%{"state" => state, "id" => id}),
    do: state in ["held", "gave_up"] and Agent.whereis(id) == nil

  defp refresh_row(sessions, nil), do: sessions

  defp refresh_row(sessions, status),
    do: Enum.map(sessions, &if(&1["id"] == status["id"], do: status, else: &1))

  defp load_selected(socket) do
    {status, transcript} =
      case socket.assigns.selected do
        nil ->
          {nil, {:ok, []}}

        id ->
          case Agent.status(id) do
            {:ok, status} -> {status, Agent.transcript(id)}
            {:error, reason} -> {nil, {:error, reason}}
          end
      end

    {entries, error} =
      case transcript do
        {:ok, entries} -> {entries, nil}
        {:error, reason} -> {[], reason}
      end

    socket
    |> assign(:status, status)
    |> assign(:entries, entries)
    |> assign(:error, error)
  end

  defp failed(socket, what, reason) do
    put_flash(socket, :error, "#{what} failed: #{describe(reason)}")
  end

  defp describe(reason) when is_binary(reason), do: reason
  defp describe(reason), do: inspect(reason)

  defp session_path(id), do: "/console/agents?session=" <> URI.encode_www_form(id)

  # The session states borrow the kernel badge colours.
  defp state_class("running"), do: "cx-badge-active"
  defp state_class("awaiting_approval"), do: "cx-badge-gated"
  defp state_class("held"), do: "cx-badge-held"
  defp state_class("planning"), do: "cx-badge-active"
  defp state_class("halted"), do: "cx-badge-held"
  defp state_class("gave_up"), do: "cx-badge-held"
  defp state_class("unreadable"), do: "cx-badge-held"
  defp state_class(_idle), do: "cx-badge-proposed"

  defp encode_args(args) do
    case Jason.encode(args) do
      {:ok, json} -> json
      {:error, _reason} -> inspect(args)
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <section class="cx-page">
      <h1>Agents</h1>
      <p class="cx-sub">Agent engine sessions: transcript, input, approvals and cancel.</p>

      <form phx-submit="open_session" class="cx-propose" id="agent-open-form">
        <input
          type="text"
          name="title"
          placeholder="title (optional)"
          aria-label="Session title"
          maxlength="200"
        />
        <button type="submit" class="cx-btn cx-btn-primary">New session</button>
      </form>

      <h2>Sessions</h2>
      <.error_panel :if={@listing_error} title="Journal unavailable" reason={@listing_error} />
      <p :if={@sessions == [] && !@listing_error} class="cx-empty">No sessions yet.</p>
      <nav class="cx-graphs" aria-label="Sessions">
        <.link
          :for={session <- @sessions}
          patch={session_path(session["id"])}
          class={["cx-graph-chip", session["id"] == @selected && "cx-graph-chip-active"]}
        >
          {session["title"] || session["id"]} · {session["state"]}
        </.link>
      </nav>

      <.error_panel :if={@error} title="Session unavailable" reason={@error} />

      <div :if={@status} id="agent-session">
        <h2>{@status["title"] || @status["id"]}</h2>
        <p class="cx-sub">
          <code>{@status["id"]}</code>
          <span class={["cx-badge", state_class(@status["state"])]}>{@status["state"]}</span>
          turn {@status["turn"]}
          <span :if={@status["last_reason"]}>· last: {@status["last_reason"]}</span>
          <span :if={@status["effort"]}>· effort: {@status["effort"]}</span>
          <span :if={@status["planning"] && @status["state"] != "planning"}>· planning</span>
          <span :if={@status["usage"]}>
            · tokens: {tokens(@status["usage"]["turn"])} this turn, {tokens(
              @status["usage"]["session"]
            )} in all
          </span>
        </p>
        <p :if={@status["held_reason"]} class="cx-node-detail">{@status["held_reason"]}</p>
        <p :if={@status["give_up_reason"]} class="cx-node-detail">{@status["give_up_reason"]}</p>
        <p :if={@status["error"]} class="cx-node-detail">{@status["error"]}</p>
        <p :if={@status["last_error"]} class="cx-node-detail">{@status["last_error"]}</p>
        <button type="button" phx-click="cancel" class="cx-btn cx-btn-danger">Cancel</button>
        <button type="button" id="agent-retry" phx-click="retry" class="cx-btn">Retry</button>
        <button
          :for={{name, label} <- [{"muse", "Muse"}, {"grokbot", "GrokBot"}]}
          :if={@status["provider"] != name}
          type="button"
          id={"agent-provider-" <> name}
          phx-click="provider"
          phx-value-provider={name}
          class="cx-btn"
        >
          Use {label}
        </button>
        <button
          :if={!@status["halted"]}
          type="button"
          id="agent-halt"
          phx-click="halt"
          class="cx-btn"
        >
          Pause
        </button>
        <button
          :if={@status["halted"]}
          type="button"
          id="agent-unhalt"
          phx-click="unhalt"
          class="cx-btn cx-btn-primary"
        >
          Unpause
        </button>
        <button
          :if={stopped?(@status)}
          type="button"
          id="agent-revive"
          phx-click="revive"
          class="cx-btn cx-btn-primary"
        >
          Resume
        </button>
        <button
          :if={@status["mode"]}
          type="button"
          id="agent-mode-toggle"
          phx-click="mode"
          phx-value-mode={other_mode(@status["mode"])}
          class="cx-btn"
        >
          Mode: {@status["mode"]} (switch to {other_mode(@status["mode"])})
        </button>

        <div :if={@status["questions"] not in [nil, []]} class="cx-gates">
          <h3>Questions</h3>
          <div :for={question <- @status["questions"]} class="cx-gate">
            <.text_block text={question["question"]} />
            <form
              phx-submit="answer_question"
              class="cx-gate-form"
              id={"agent-question-#{question["id"]}"}
            >
              <input type="hidden" name="question_id" value={question["id"]} />
              <input
                type="text"
                name="answer"
                list={"agent-choices-#{question["id"]}"}
                placeholder="your answer"
                aria-label="Answer"
                maxlength="100000"
                autocomplete="off"
                required
              />
              <datalist id={"agent-choices-#{question["id"]}"}>
                <option :for={choice <- question["choices"] || []} value={choice}></option>
              </datalist>
              <button type="submit" class="cx-btn cx-btn-primary">Answer</button>
            </form>
            <p :if={question["choices"] not in [nil, []]} class="cx-node-meta">
              choices: {Enum.join(question["choices"], " · ")}
            </p>
          </div>
        </div>

        <div :if={@status["plan"] not in [nil, []]} id="agent-plan">
          <h3>Plan</h3>
          <ol>
            <li :for={item <- @status["plan"]}>{item["status"]} · {item["step"]}</li>
          </ol>
        </div>

        <div :if={@status["pending_approvals"] not in [nil, []]} class="cx-gates">
          <h3>Pending approvals</h3>
          <div :for={{call, idx} <- Enum.with_index(@status["pending_approvals"])} class="cx-gate">
            <div class="cx-gate-node">{call["name"]}</div>
            <.text_block text={encode_args(call["args"])} />
            <p :if={call["reason"]} class="cx-node-detail">{call["reason"]}</p>
            <div :if={idx == 0} class="cx-gate-form">
              <button
                type="button"
                phx-click="answer"
                phx-value-call_id={call["id"]}
                phx-value-decision="approve"
                class="cx-btn cx-btn-primary"
              >
                Approve
              </button>
              <button
                type="button"
                phx-click="answer"
                phx-value-call_id={call["id"]}
                phx-value-decision="deny"
                class="cx-btn cx-btn-danger"
              >
                Deny
              </button>
            </div>
          </div>
        </div>

        <h3>Transcript</h3>
        <p :if={@entries == []} class="cx-empty">Nothing yet.</p>
        <div class="cx-attention" id="agent-transcript">
          <.entry :for={entry <- @entries} entry={entry} />
        </div>

        <h3>Input</h3>
        <form phx-submit="send" class="cx-gate-form" id={"agent-input-#{@selected}-#{@sent}"}>
          <input
            type="text"
            name="content"
            placeholder="message the agent"
            aria-label="Message"
            maxlength="100000"
            autocomplete="off"
            required
          />
          <select name="lane" aria-label="Lane">
            <option :for={lane <- @lanes} value={lane}>{lane}</option>
          </select>
          <button type="submit" class="cx-btn cx-btn-primary">Send</button>
        </form>
      </div>
    </section>
    """
  end

  defp other_mode("plan"), do: "execute"
  defp other_mode(_execute), do: "plan"

  defp tokens(%{"input" => input, "output" => output}), do: input + output

  attr :entry, :map, required: true

  defp entry(assigns) do
    ~H"""
    <article class="cx-gate" id={"agent-entry-#{@entry["seq"]}"}>
      <div class="cx-node-meta">
        #{@entry["seq"]} · turn {@entry["turn"]} · {@entry["kind"]}
      </div>
      <.entry_body entry={@entry} />
    </article>
    """
  end

  attr :entry, :map, required: true

  defp entry_body(%{entry: %{"kind" => "input"}} = assigns) do
    ~H"""
    <div class="cx-node-meta">{@entry["source"]} · {@entry["lane"]}</div>
    <.text_block text={@entry["content"]} />
    """
  end

  defp entry_body(%{entry: %{"kind" => "assistant"}} = assigns) do
    ~H"""
    <.text_block :if={@entry["text"]} text={@entry["text"]} />
    <div :for={call <- @entry["calls"] || []}>
      <div class="cx-gate-node">call {call["name"]}</div>
      <.text_block text={encode_args(call["args"])} />
    </div>
    """
  end

  defp entry_body(%{entry: %{"kind" => "tool_result"}} = assigns) do
    ~H"""
    <div class="cx-gate-node">result {@entry["name"]} · {@entry["status"]}</div>
    <.text_block text={@entry["content"]} />
    """
  end

  defp entry_body(%{entry: %{"kind" => "turn_end"}} = assigns) do
    ~H"""
    <div class="cx-node-detail">
      {@entry["reason"]} · completed: {to_string(@entry["completed"])}
    </div>
    """
  end

  # Notes and events: their fields are open-ended, so show them all.
  defp entry_body(assigns) do
    ~H"""
    <.text_block text={encode_args(Map.drop(@entry, ["seq", "at", "turn", "kind"]))} />
    """
  end

  attr :text, :string, default: nil

  defp text_block(assigns) do
    ~H"""
    <pre class="cx-mono" style="white-space: pre-wrap; word-break: break-word">{@text}</pre>
    """
  end
end
