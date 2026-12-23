defmodule OmegaHostWeb.ContinuumLive do
  @moduledoc """
  The Continuum page of the console face (Wave 6): every graph in
  the ledger with its nodes' live states — proposed / active /
  gated / held / landed at a glance, held nodes showing their
  reason and origin, gated nodes their question — plus the
  needs-attention board (held + gated across all graphs).

  All data comes from `OmegaHost.Console` reads over the Wave 3
  ledger + machine and the Wave 5 harness reads, re-read on a
  timer; the page holds no state of its own.
  """

  use OmegaHostWeb, :live_view

  import OmegaHostWeb.ConsoleComponents

  alias OmegaHost.Console

  @refresh_ms 5_000

  @impl true
  def mount(params, _session, socket) do
    if connected?(socket), do: Process.send_after(self(), :refresh, @refresh_ms)

    {:ok,
     socket
     |> assign(:active, :continuum)
     |> assign(:page_title, "Continuum · Omega Prime Console")
     |> load(params["graph"])}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    {:noreply, load(socket, params["graph"])}
  end

  @impl true
  def handle_event("select_graph", %{"graph" => graph_id}, socket) do
    {:noreply, push_patch(socket, to: "/console?graph=" <> URI.encode_www_form(graph_id))}
  end

  @impl true
  def handle_info(:refresh, socket) do
    Process.send_after(self(), :refresh, @refresh_ms)
    {:noreply, load(socket, socket.assigns.selected)}
  end

  defp load(socket, requested) do
    case Console.graphs() do
      {:ok, graphs} ->
        selected = pick_graph(graphs, requested)
        nodes = load_nodes(selected)
        attention = load_attention()

        socket
        |> assign(:graphs, graphs)
        |> assign(:selected, selected)
        |> assign(:nodes, nodes)
        |> assign(:counts, if(is_list(nodes), do: Console.state_counts(nodes), else: %{}))
        |> assign(:attention, attention)
        |> assign(:error, nil)

      {:error, reason} ->
        socket
        |> assign(:graphs, [])
        |> assign(:selected, nil)
        |> assign(:nodes, [])
        |> assign(:counts, %{})
        |> assign(:attention, [])
        |> assign(:error, reason)
    end
  end

  defp pick_graph([], _requested), do: nil

  defp pick_graph(graphs, requested) do
    ids = Enum.map(graphs, & &1["graph_id"])

    cond do
      requested in ids -> requested
      "omega-host-harness-w5" in ids -> "omega-host-harness-w5"
      "omega-host-connections-w4" in ids -> "omega-host-connections-w4"
      true -> hd(ids)
    end
  end

  defp load_nodes(nil), do: []

  defp load_nodes(graph_id) do
    case Console.graph_nodes(graph_id) do
      {:ok, nodes} -> nodes
      {:error, _} -> []
    end
  end

  defp load_attention do
    case Console.attention() do
      {:ok, rows} -> rows
      {:error, _} -> []
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <section class="cx-page">
      <div class="cx-page-head">
        <h1>Continuum</h1>
        <p class="cx-sub">
          Graph Phase Continuum — kernel {OmegaHost.Continuum.kernel_version()}, machine {OmegaHost.Continuum.Machine.version()}.
          States move through the continuum; a held or gated node waits in place, with its reason on its record.
        </p>
      </div>

      <.error_panel :if={@error} title="Continuum ledger unavailable —" reason={@error} />

      <div :if={@selected} class="cx-counts">
        <span :for={state <- Console.states()} class="cx-count">
          <.badge state={state} /> {Map.get(@counts, state, 0)}
        </span>
        <span class="cx-count-note">in {@selected}</span>
      </div>

      <h2>Needs attention — held &amp; gated</h2>
      <div class="cx-attention">
        <p :if={@attention == []} class="cx-empty">No node is held or gated.</p>
        <div :for={row <- @attention} class="cx-attention-row">
          <span class="cx-attention-node">{row["node_id"]}</span>
          <.badge state={row["state"]} />
          <span class="cx-attention-detail">
            {if row["state"] == "held",
              do: "held from #{row["hold_origin"]} — #{row["hold_reason"]}",
              else: "gate: #{row["gate_question"]}"}
          </span>
        </div>
      </div>

      <h2>Graphs</h2>
      <div class="cx-graphs">
        <button
          :for={graph <- @graphs}
          type="button"
          class={["cx-graph-chip", graph["graph_id"] == @selected && "cx-graph-chip-active"]}
          phx-click="select_graph"
          phx-value-graph={graph["graph_id"]}
        >
          {graph["graph_id"]}
        </button>
      </div>

      <h2 :if={@selected}>Nodes — {@selected}</h2>
      <div class="cx-nodes">
        <p :if={@selected && @nodes == []} class="cx-empty">No nodes recorded under this graph.</p>
        <.node_row :for={node <- @nodes} node={node} />
      </div>
    </section>
    """
  end
end
