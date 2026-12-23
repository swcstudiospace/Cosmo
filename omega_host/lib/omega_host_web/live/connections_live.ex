defmodule OmegaHostWeb.ConnectionsLive do
  @moduledoc """
  The Connections page of the console face (Wave 6): the five
  Wave 4 clients — Core, Ultrathink, Substrate, Swarm, Realm —
  with their reachability and last-read evidence. A probe runs the
  connection's live read through its supervised client and records
  the outcome in the continuum, exactly as the Wave 4 HTTP surface
  does; the page itself reaches nothing.
  """

  use OmegaHostWeb, :live_view

  alias OmegaHost.Console

  @refresh_ms 10_000

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Process.send_after(self(), :refresh, @refresh_ms)

    {:ok,
     socket
     |> assign(:active, :connections)
     |> assign(:page_title, "Connections · Omega Prime Console")
     |> load()}
  end

  @impl true
  def handle_event("probe", %{"name" => name}, socket) do
    socket =
      case Console.probe(name) do
        {:ok, %{"ok" => true}} ->
          put_flash(socket, :info, "#{name}: live read ok")

        {:ok, %{"ok" => false, "error" => error}} ->
          put_flash(socket, :error, "#{name}: read failed — #{error}")

        {:error, reason} ->
          put_flash(socket, :error, "#{name}: #{reason}")
      end

    {:noreply, load(socket)}
  end

  def handle_event("probe_all", _params, socket) do
    results = Console.probe_all()
    ok = Enum.count(results, fn {_name, result} -> match?({:ok, %{"ok" => true}}, result) end)

    {:noreply,
     socket
     |> put_flash(:info, "probed all five connections — #{ok}/5 live reads ok")
     |> load()}
  end

  @impl true
  def handle_info(:refresh, socket) do
    Process.send_after(self(), :refresh, @refresh_ms)
    {:noreply, load(socket)}
  end

  defp load(socket), do: assign(socket, :connections, Console.connections())

  @impl true
  def render(assigns) do
    ~H"""
    <section class="cx-page">
      <div class="cx-page-head">
        <h1>Connections</h1>
        <p class="cx-sub">
          The five estate systems as OTP-supervised clients, each reaching its existing surface
          at its current admitted scope. Reachability here is the client's last live read —
          probe to run a fresh one (each outcome is recorded in the continuum).
        </p>
        <button type="button" class="cx-btn cx-btn-primary" phx-click="probe_all">
          Probe all five
        </button>
      </div>

      <div class="cx-cards">
        <article :for={conn <- @connections} class="cx-card">
          <header class="cx-card-head">
            <h2>{conn["name"]}</h2>
            <.reach conn={conn} />
          </header>

          <dl class="cx-dl">
            <dt>client</dt>
            <dd>{conn["pid"] || "not running"}</dd>
            <dt>last read</dt>
            <dd>{last_read_at(conn)}</dd>
          </dl>

          <p class="cx-card-evidence">{evidence(conn)}</p>

          <button
            type="button"
            class="cx-btn"
            phx-click="probe"
            phx-value-name={conn["name"]}
            phx-disable-with="probing…"
          >
            Probe {conn["name"]}
          </button>
        </article>
      </div>
    </section>
    """
  end

  attr :conn, :map, required: true

  defp reach(assigns) do
    {label, class} =
      case assigns.conn["last"] do
        %{"result" => %{"ok" => true}} -> {"reachable", "cx-reach-ok"}
        %{"result" => %{"ok" => false}} -> {"read failed", "cx-reach-bad"}
        _ -> {"not probed yet", "cx-reach-none"}
      end

    assigns = assign(assigns, label: label, class: class)

    ~H"""
    <span class={"cx-reach " <> @class}>{@label}</span>
    """
  end

  defp last_read_at(%{"last" => %{"at" => at}}), do: at
  defp last_read_at(_conn), do: "never"

  defp evidence(%{"last" => %{"result" => %{"ok" => true, "summary" => summary}}}) do
    summarize(summary)
  end

  defp evidence(%{"last" => %{"result" => %{"ok" => false, "error" => error}}}),
    do: "last read failed: #{error}"

  defp evidence(_conn), do: "no read yet this server run — probe to make one."

  defp summarize(summary) when is_map(summary) do
    summary
    |> Enum.take(4)
    |> Enum.map(fn {k, v} -> "#{k}=#{format_value(v)}" end)
    |> Enum.join(" · ")
  end

  defp summarize(summary), do: format_value(summary)

  defp format_value(v) when is_binary(v), do: String.slice(v, 0, 60)
  defp format_value(v) when is_integer(v) or is_boolean(v), do: to_string(v)
  defp format_value(v) when is_list(v), do: "#{length(v)} items"
  defp format_value(v) when is_map(v), do: "#{map_size(v)} fields"
  defp format_value(v), do: inspect(v) |> String.slice(0, 60)
end
