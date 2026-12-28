defmodule CosmoHostWeb.ApprovalsLive do
  @moduledoc """
  `/console/approvals`: every call waiting for the operator, across sessions,
  with approve and deny, and the given-up sessions with revive. The console sits
  behind operator authentication, so it acts as the `operator` principal. All
  content is rendered escaped.
  """

  use CosmoHostWeb, :live_view

  alias CosmoHost.Agent
  alias CosmoHostWeb.Approvals

  @refresh_ms 5_000
  @session_id ~r/\Aagt-[0-9a-f]{16}\z/

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Process.send_after(self(), :refresh, @refresh_ms)
      Agent.subscribe_turns()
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

  def handle_event("revive", %{"session_id" => id}, socket) when is_binary(id) do
    result =
      if Regex.match?(@session_id, id),
        do: CosmoHost.Agent.Warden.revive(id),
        else: {:error, :not_found}

    socket =
      case result do
        {:ok, _pid} -> clear_flash(socket)
        {:error, reason} -> put_flash(socket, :error, "revive failed: #{inspect(reason)}")
      end

    {:noreply, socket |> update(:stopped, &Map.delete(&1, id)) |> load()}
  end

  defp load(socket) do
    {approvals, gave_up, stopped} = Approvals.list(socket.assigns.stopped)

    socket
    |> assign(:approvals, approvals)
    |> assign(:gave_up, gave_up)
    |> assign(:stopped, stopped)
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
          <button
            type="button"
            phx-click="revive"
            phx-value-session_id={session["id"]}
            class="cx-btn cx-btn-primary"
          >
            Revive
          </button>
        </div>
      </div>
    </section>
    """
  end
end
