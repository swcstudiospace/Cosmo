defmodule CosmoHostWeb.TelemetryLive do
  @moduledoc """
  The Telemetry page of the console face (Wave 6): the K13
  invocation ledger — every harness operation, kept-tool call and
  workpool action the host performs writes a receipt-shaped record
  (`tele-` rows in `continuum_receipts`), so the host's usage is
  provable from its own records. This page is that ledger, read
  back newest-first. It exists because the Python build could not
  prove a single skill invocation or command execution from its
  own records; the rewrite's face shows the proof surface itself.
  """

  use CosmoHostWeb, :live_view

  import CosmoHostWeb.ConsoleComponents

  alias CosmoHost.{Console, Tracing}

  @refresh_ms 10_000
  @limit 50

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Process.send_after(self(), :refresh, @refresh_ms)

    {:ok,
     socket
     |> assign(:active, :telemetry)
     |> assign(:page_title, "Telemetry · Cosmo Console")
     |> assign(:limit, @limit)
     |> load()}
  end

  @impl true
  def handle_info(:refresh, socket) do
    Process.send_after(self(), :refresh, @refresh_ms)
    {:noreply, load(socket)}
  end

  defp load(socket) do
    spans = "" |> Tracing.recent() |> Enum.take(-@limit) |> Enum.reverse()
    socket = assign(socket, :spans, spans)

    case Console.telemetry(@limit) do
      {:ok, rows} -> assign(socket, records: rows, error: nil)
      {:error, reason} -> assign(socket, records: [], error: reason)
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <section class="cx-page">
      <div class="cx-page-head">
        <h1>Telemetry</h1>
        <p class="cx-sub">
          K13 invocation telemetry — the newest {@limit} records from the ledger
          (receipt ids prefixed <code>tele-</code>). Every harness operation and
          kept-tool invocation writes one; steering from the Harness page in this
          session adds rows here.
        </p>
      </div>

      <.error_panel :if={@error} title="Telemetry ledger unavailable —" reason={@error} />

      <p :if={!@error && @records == []} class="cx-empty">No telemetry records yet.</p>

      <table :if={@records != []} class="cx-table">
        <thead>
          <tr>
            <th>at</th>
            <th>invocation</th>
            <th>outcome</th>
            <th>correlation</th>
            <th>detail</th>
            <th>receipt</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={row <- @records}>
            <td class="cx-mono">{row["ts"]}</td>
            <td class="cx-mono">{row["tool"]}</td>
            <td>
              <span class={"cx-outcome cx-outcome-" <> outcome_class(row["outcome"])}>
                {row["outcome"]}
              </span>
            </td>
            <td class="cx-mono">{row["correlation_id"]}</td>
            <td>{row["detail"]}</td>
            <td class="cx-mono">{row["receipt_id"]}</td>
          </tr>
        </tbody>
      </table>

      <div id="agent-trace">
        <h2>Agent trace</h2>
        <p class="cx-sub">The newest {@limit} agent engine spans held in memory.</p>
        <p :if={@spans == []} class="cx-empty">No agent spans yet.</p>

        <table :if={@spans != []} id="trace-spans" class="cx-table">
          <thead>
            <tr>
              <th>at</th>
              <th>trace</th>
              <th>span</th>
              <th>name</th>
              <th>outcome</th>
              <th>duration (ms)</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={span <- @spans}>
              <td class="cx-mono">{span["at"]}</td>
              <td class="cx-mono">{span["trace_id"]}</td>
              <td class="cx-mono">{span["span"]}</td>
              <td class="cx-mono">{span["name"]}</td>
              <td>{span_outcome(span)}</td>
              <td class="cx-mono">{span["duration_us"] && div(span["duration_us"], 1000)}</td>
            </tr>
          </tbody>
        </table>
      </div>
    </section>
    """
  end

  defp span_outcome(%{"event" => "exception"}), do: "exception"
  defp span_outcome(%{"ok" => false}), do: "failed"
  defp span_outcome(span), do: span["outcome"] || span["reason"] || "ok"

  defp outcome_class("ok"), do: "ok"
  defp outcome_class(outcome) when outcome in ["error", "failed", "GATE_REFUSAL"], do: "bad"
  defp outcome_class(_other), do: "warn"
end
