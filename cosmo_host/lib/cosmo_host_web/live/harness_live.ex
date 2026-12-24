defmodule CosmoHostWeb.HarnessLive do
  @moduledoc """
  The Harness page of the console face (Wave 6): the Wave 5
  harness operations, the HITL relay's pending gate questions, and
  the Swarm workpools.

  Steering from this page goes through `CosmoHost.Harness` and
  nothing else: the face holds no state of its own and bypasses no
  guard. The principal selector is the harness's own discipline
  made visible — operator steers; a consumer principal is refused
  by the harness and the refusal (ledgered there as GATE_REFUSAL)
  is shown verbatim. Gate answers travel the relay leg the harness
  built (`Harness.answer_gate/4`): approve returns the node to its
  recorded origin, reject holds it.
  """

  use CosmoHostWeb, :live_view

  import CosmoHostWeb.ConsoleComponents

  alias CosmoHost.{Console, Harness}

  @refresh_ms 15_000

  @impl true
  def mount(params, _session, socket) do
    if connected?(socket), do: Process.send_after(self(), :refresh, @refresh_ms)

    {:ok,
     socket
     |> assign(:active, :harness)
     |> assign(:page_title, "Harness · Cosmo Console")
     |> assign(:principal, "operator")
     |> assign(:result, nil)
     |> load(params["graph"])}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    {:noreply, load(socket, params["graph"])}
  end

  @impl true
  def handle_info(:refresh, socket) do
    Process.send_after(self(), :refresh, @refresh_ms)
    {:noreply, load(socket, socket.assigns.selected)}
  end

  @impl true
  def handle_event("select_graph", %{"graph" => graph_id}, socket) do
    {:noreply, push_patch(socket, to: "/console/harness?graph=" <> URI.encode_www_form(graph_id))}
  end

  def handle_event("set_principal", %{"principal" => principal}, socket)
      when principal in ["operator", "consumer"] do
    {:noreply, assign(socket, :principal, principal)}
  end

  def handle_event("propose", params, socket) do
    result =
      Harness.propose(
        blank(params["graph_id"]),
        blank(params["node_name"]),
        params["title"] || "",
        "console-face",
        principal(socket)
      )

    {:noreply, socket |> report("propose", result) |> load(socket.assigns.selected)}
  end

  def handle_event("steer", %{"op" => op, "node_id" => node_id} = params, socket) do
    opts = principal(socket)
    value = params["value"] || ""

    result =
      case op do
        "activate" -> Harness.activate(node_id, opts)
        "resume" -> Harness.resume(node_id, opts)
        "repropose" -> Harness.repropose(node_id, value, opts)
        "hold" -> Harness.hold(node_id, value, opts)
        "block" -> Harness.block(node_id, value, opts)
        "gate" -> Harness.gate(node_id, value, opts)
        "land" -> Harness.land(node_id, value, opts)
        other -> {:error, "unknown operation: #{other}"}
      end

    {:noreply, socket |> report(op, result) |> load(socket.assigns.selected)}
  end

  def handle_event(
        "answer_gate",
        %{"node_id" => node_id, "decision" => decision} = params,
        socket
      ) do
    result = Harness.answer_gate(node_id, decision, params["note"] || "", principal(socket))
    {:noreply, socket |> report("answer_gate", result) |> load(socket.assigns.selected)}
  end

  # ------------------------------------------------------------------

  defp principal(socket), do: [principal: socket.assigns.principal]

  defp blank(value), do: String.trim(value || "")

  defp report(socket, op, result) do
    text =
      case result do
        {:ok, %{"node_id" => node_id, "state" => state}} ->
          "ok — continuum.#{op}: #{node_id} is now #{state}"

        {:ok, other} ->
          "ok — continuum.#{op}: #{inspect(other)}"

        {:refused, why} ->
          "REFUSED — continuum.#{op}: #{why}"

        {:error, reason} ->
          "ERROR — continuum.#{op}: #{inspect(reason)}"
      end

    assign(socket, :result, %{op: op, text: text, ok: match?({:ok, _}, result)})
  end

  defp load(socket, requested) do
    case Console.graphs() do
      {:ok, graphs} ->
        selected = pick_graph(graphs, requested)

        socket
        |> assign(:graphs, graphs)
        |> assign(:selected, selected)
        |> assign(:nodes, load_nodes(selected))
        |> assign(:gates, load_gates())
        |> assign(:pools, load_pools())
        |> assign(:error, nil)

      {:error, reason} ->
        socket
        |> assign(:graphs, [])
        |> assign(:selected, nil)
        |> assign(:nodes, [])
        |> assign(:gates, [])
        |> assign(:pools, [])
        |> assign(:error, reason)
    end
  end

  defp pick_graph([], _requested), do: nil

  defp pick_graph(graphs, requested) do
    ids = Enum.map(graphs, & &1["graph_id"])

    cond do
      requested in ids -> requested
      "omega-host-harness-w5" in ids -> "omega-host-harness-w5"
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

  defp load_gates do
    case Console.pending_gates() do
      {:ok, gates} -> gates
      {:error, _} -> []
    end
  end

  defp load_pools do
    case Console.pools() do
      {:ok, pools} -> pools
      {:error, _} -> []
    end
  end

  # ------------------------------------------------------------------

  @impl true
  def render(assigns) do
    ~H"""
    <section class="cx-page">
      <div class="cx-page-head">
        <h1>Harness</h1>
        <p class="cx-sub">
          Continuum operations in the kernel vocabulary, over the harness seam {Harness.seam_version()}. Steering is operator-only; gates are answered
          through the HITL relay. LAND is two-layer evidence-guarded — an empty or
          unresolvable evidence ref is refused and the refusal is ledgered.
        </p>
        <form phx-change="set_principal" class="cx-principal">
          <label for="principal-select">acting principal</label>
          <select id="principal-select" name="principal">
            <option value="operator" selected={@principal == "operator"}>operator — may steer</option>
            <option value="consumer" selected={@principal == "consumer"}>
              consumer — refused (proof)
            </option>
          </select>
        </form>
      </div>

      <.error_panel :if={@error} title="Harness reads unavailable —" reason={@error} />

      <div :if={@result} class={["cx-result", (@result.ok && "cx-result-ok") || "cx-result-refused"]}>
        {@result.text}
      </div>

      <h2>Gates awaiting answer</h2>
      <div class="cx-gates">
        <p :if={@gates == []} class="cx-empty">No gate is open.</p>
        <article :for={gate <- @gates} class="cx-gate">
          <div class="cx-gate-node">{gate.node_id}</div>
          <p class="cx-gate-q">{gate.question}</p>
          <form
            :if={gate.answerable}
            phx-submit="answer_gate"
            class="cx-gate-form"
            id={"gate-form-" <> gate_slug(gate.node_id)}
          >
            <input type="hidden" name="node_id" value={gate.node_id} />
            <input type="text" name="note" placeholder="answer note (optional)" />
            <button type="submit" name="decision" value="approve" class="cx-btn cx-btn-primary">
              Approve — resume
            </button>
            <button type="submit" name="decision" value="reject" class="cx-btn cx-btn-danger">
              Reject — hold
            </button>
          </form>
          <p :if={!gate.answerable} class="cx-gate-note">
            raised outside this host's relay — its answer travels its own driver's channel.
          </p>
        </article>
      </div>

      <h2>Swarm workpools</h2>
      <div class="cx-pools">
        <p :if={@pools == []} class="cx-empty">No workpool graphs in the ledger.</p>
        <article :for={pool <- @pools} class="cx-pool">
          <h3>{pool.graph["graph_id"]}</h3>
          <div class="cx-nodes">
            <.node_row :for={unit <- pool.nodes} node={unit} />
          </div>
        </article>
      </div>

      <h2>Steer a node</h2>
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

      <div class="cx-steer-list">
        <article :for={node <- @nodes} class="cx-steer-node">
          <div class="cx-node-head">
            <.node_name node_id={node["node_id"]} />
            <.badge state={node["state"]} />
          </div>
          <.steer_forms node={node} />
        </article>
      </div>

      <h2>Propose a node</h2>
      <form phx-submit="propose" class="cx-propose" id="propose-form">
        <input type="text" name="graph_id" placeholder="graph id" required />
        <input type="text" name="node_name" placeholder="node name" required />
        <input type="text" name="title" placeholder="title" />
        <button type="submit" class="cx-btn cx-btn-primary">Propose</button>
      </form>
    </section>
    """
  end

  attr :node, :map, required: true

  defp steer_forms(assigns) do
    ~H"""
    <div class="cx-steer-forms">
      <form phx-submit="steer" class="cx-steer-form">
        <input type="hidden" name="node_id" value={@node["node_id"]} />
        <button type="submit" name="op" value="activate" class="cx-btn">Activate</button>
        <button type="submit" name="op" value="resume" class="cx-btn">Resume</button>
        <button type="submit" name="op" value="repropose" class="cx-btn">Repropose</button>
      </form>
      <form phx-submit="steer" class="cx-steer-form">
        <input type="hidden" name="node_id" value={@node["node_id"]} />
        <input type="text" name="value" placeholder="reason" />
        <button type="submit" name="op" value="hold" class="cx-btn">Hold</button>
        <button type="submit" name="op" value="block" class="cx-btn">Block</button>
      </form>
      <form phx-submit="steer" class="cx-steer-form">
        <input type="hidden" name="node_id" value={@node["node_id"]} />
        <input type="text" name="value" placeholder="gate question" />
        <button type="submit" name="op" value="gate" class="cx-btn">Gate</button>
      </form>
      <form phx-submit="steer" class="cx-steer-form">
        <input type="hidden" name="node_id" value={@node["node_id"]} />
        <input type="text" name="value" placeholder="ledger://receipts/<id>" />
        <button type="submit" name="op" value="land" class="cx-btn cx-btn-primary">Land</button>
      </form>
    </div>
    """
  end

  defp gate_slug(node_id), do: String.replace(node_id, ~r{[^a-zA-Z0-9]+}, "-")
end
