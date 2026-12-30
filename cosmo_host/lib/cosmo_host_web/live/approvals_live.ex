defmodule CosmoHostWeb.ApprovalsLive do
  @moduledoc """
  `/console/approvals`: every call waiting for the operator, across sessions,
  with approve and deny, the given-up sessions with revive (with or without
  their unfinished turn), and every other stuck session: held ones to resume,
  failed turns to retry, open questions, goals that need the operator and
  journals that do not read. The console sits behind operator authentication, so
  it acts as the `operator` principal. All content is rendered escaped.
  """

  use CosmoHostWeb, :live_view

  import CosmoHostWeb.ConsoleComponents, only: [error_panel: 1]

  alias CosmoHost.Agent
  alias CosmoHostWeb.Approvals

  @refresh_ms 5_000
  @session_id ~r/\Aagt-[0-9a-f]{16}\z/

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Process.send_after(self(), :refresh, @refresh_ms)
      Agent.subscribe_turns()
      Agent.subscribe_writes()
    end

    {:ok,
     socket
     |> assign(:active, :approvals)
     |> assign(:page_title, "Approvals · Cosmo Console")
     |> assign(:stopped, %{})
     |> load()}
  end

  @impl true
  def handle_info(:refresh, socket) do
    Process.send_after(self(), :refresh, @refresh_ms)
    {:noreply, load(socket)}
  end

  def handle_info({:agent_turn, id, _summary}, socket),
    do: {:noreply, socket |> update(:stopped, &Map.delete(&1, id)) |> load()}

  def handle_info({:agent_written, id}, socket),
    do: {:noreply, socket |> update(:stopped, &Map.delete(&1, id)) |> load()}

  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def handle_event(
        "answer",
        %{"session_id" => id, "call_id" => call_id, "decision" => decision},
        socket
      )
      when is_binary(id) and is_binary(call_id) and decision in ["approve", "deny"] do
    result =
      if Regex.match?(@session_id, id),
        do: Agent.answer_approval(id, call_id, decision == "approve", principal: "operator"),
        else: {:error, :not_found}

    socket =
      case result do
        :ok -> clear_flash(socket)
        {:error, reason} -> put_flash(socket, :error, "#{decision} failed: #{inspect(reason)}")
      end

    {:noreply, socket |> update(:stopped, &Map.delete(&1, id)) |> load()}
  end

  def handle_event("revive", %{"session_id" => id} = params, socket) when is_binary(id) do
    opts = if params["abandon"], do: [abandon_turn: true], else: []
    act(socket, id, "revive", &CosmoHost.Agent.Warden.revive(&1, opts))
  end

  def handle_event("retry", %{"session_id" => id}, socket) when is_binary(id),
    do: act(socket, id, "retry", &Agent.retry/1)

  def handle_event("resume_all", _params, socket) do
    {:ok, ids} = Approvals.revive_all(:held)
    socket = put_flash(socket, :info, "resuming #{length(ids)} held sessions")
    {:noreply, load(socket)}
  end

  defp act(socket, id, what, action) do
    result = if Regex.match?(@session_id, id), do: action.(id), else: {:error, :not_found}

    socket =
      case result do
        {:ok, _} -> clear_flash(socket)
        {:error, reason} -> put_flash(socket, :error, "#{what} failed: #{inspect(reason)}")
      end

    {:noreply, socket |> update(:stopped, &Map.delete(&1, id)) |> load()}
  end

  defp load(socket) do
    listed = Approvals.list(socket.assigns.stopped)

    # Approvals and given-up sessions have sections of their own.
    others = Enum.reject(listed.attention, &(&1.kind in [:waiting_approval, :given_up]))

    socket
    |> assign(:approvals, listed.approvals)
    |> assign(:gave_up, listed.gave_up)
    |> assign(:attention, others)
    |> assign(:listing_error, listed.listing_error)
    |> assign(:stopped, listed.stopped)
  end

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
      <h1>Approvals</h1>
      <p class="cx-sub">Calls waiting for the operator, in every session.</p>

      <.error_panel :if={@listing_error} title="Journal unavailable" reason={@listing_error} />

      <p :if={@approvals == []} class="cx-empty">Nothing is waiting.</p>
      <div class="cx-gates">
        <div
          :for={approval <- @approvals}
          class="cx-gate"
          id={"approval-#{approval["session_id"]}-#{approval["call_id"]}"}
        >
          <div class="cx-gate-node">{approval["name"]}</div>
          <div class="cx-node-meta">
            <.link href={"/console/agents?session=#{approval["session_id"]}"}>
              {approval["title"] || approval["session_id"]}
            </.link>
            · {approval["call_id"]}
          </div>
          <pre class="cx-mono" style="white-space: pre-wrap; word-break: break-word">{encode_args(approval["args"])}</pre>
          <p :if={approval["reason"]} class="cx-node-detail">{approval["reason"]}</p>
          <div :if={approval["answerable"]} class="cx-gate-form">
            <button
              type="button"
              phx-click="answer"
              phx-value-session_id={approval["session_id"]}
              phx-value-call_id={approval["call_id"]}
              phx-value-decision="approve"
              class="cx-btn cx-btn-primary"
            >
              Approve
            </button>
            <button
              type="button"
              phx-click="answer"
              phx-value-session_id={approval["session_id"]}
              phx-value-call_id={approval["call_id"]}
              phx-value-decision="deny"
              class="cx-btn cx-btn-danger"
            >
              Deny
            </button>
          </div>
          <p :if={!approval["answerable"]} class="cx-node-meta">
            answered after the call above it
          </p>
        </div>
      </div>

      <h2 :if={@gave_up != []}>Given-up sessions</h2>
      <div class="cx-gates">
        <div :for={session <- @gave_up} class="cx-gate" id={"gave-up-#{session["id"]}"}>
          <div class="cx-gate-node">{session["title"] || session["id"]}</div>
          <div class="cx-node-meta">{session["id"]}</div>
          <p :if={session["give_up_reason"]} class="cx-node-detail">{session["give_up_reason"]}</p>
          <button
            type="button"
            phx-click="revive"
            phx-value-session_id={session["id"]}
            class="cx-btn cx-btn-primary"
          >
            Revive
          </button>
          <button
            type="button"
            phx-click="revive"
            phx-value-session_id={session["id"]}
            phx-value-abandon="true"
            class="cx-btn"
          >
            Revive without the turn
          </button>
        </div>
      </div>

      <h2 :if={@attention != []}>Stuck sessions</h2>
      <button
        :if={Enum.any?(@attention, &(&1.kind == :held))}
        type="button"
        id="resume-all"
        phx-click="resume_all"
        class="cx-btn cx-btn-primary"
      >
        Resume all held
      </button>
      <div class="cx-gates">
        <div :for={item <- @attention} class="cx-gate" id={"attention-#{item.kind}-#{item.id}"}>
          <div class="cx-gate-node">{item.kind}</div>
          <div class="cx-node-meta">
            <.link href={"/console/agents?session=#{item.id}"}>{item.title || item.id}</.link>
            <span :if={item.since}>· since {item.since}</span>
          </div>
          <p :if={item.reason} class="cx-node-detail">{item.reason}</p>
          <button
            :if={item.kind == :held}
            type="button"
            phx-click="revive"
            phx-value-session_id={item.id}
            class="cx-btn cx-btn-primary"
          >
            Resume
          </button>
          <button
            :if={item.kind in [:provider_failed, :turn_failed]}
            type="button"
            phx-click="retry"
            phx-value-session_id={item.id}
            class="cx-btn"
          >
            Retry
          </button>
        </div>
      </div>
    </section>
    """
  end
end
