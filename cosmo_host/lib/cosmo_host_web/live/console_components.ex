defmodule CosmoHostWeb.ConsoleComponents do
  @moduledoc """
  Shared components for the console face (Wave 6): the state badge
  (the kernel's seven states, colour-coded so a graph's shape reads
  at a glance), the needs-attention row, and small formatting
  helpers the four pages share.

  The rendering rule the census bought (EC-4 / EC-7): a state is
  rendered as itself, never as another — `gated` reads as a wait
  with its question, never as running; `dormant` reads as dormant
  with its wake condition, never as running and never as stopped.
  """

  use Phoenix.Component

  @doc "A colour-coded badge for one of the kernel's seven states (plus `unknown`)."
  attr :state, :string, required: true

  def badge(assigns) do
    ~H"""
    <span class={"cx-badge cx-badge-" <> @state}>{@state}</span>
    """
  end

  @doc "The short node name: the segment after the graph's `/`."
  attr :node_id, :string, required: true

  def node_name(assigns) do
    ~H"""
    <span class="cx-node-name">{short(@node_id)}</span>
    """
  end

  @doc "One node row: name, state badge, and the state's own detail line."
  attr :node, :map, required: true

  def node_row(assigns) do
    ~H"""
    <div class="cx-node">
      <div class="cx-node-head">
        <.node_name node_id={@node["node_id"]} />
        <.badge state={@node["state"]} />
      </div>
      <div class="cx-node-detail">{detail(@node)}</div>
      <div :if={@node["history"]} class="cx-node-meta">
        {length(@node["history"] || [])} transitions · via {@node["source"]}
      </div>
    </div>
    """
  end

  @doc "An error panel: a surface's own error, rendered instead of the data it could not give."
  attr :title, :string, required: true
  attr :reason, :any, required: true

  def error_panel(assigns) do
    ~H"""
    <div class="cx-error">
      <strong>{@title}</strong>
      <span>{format_reason(@reason)}</span>
    </div>
    """
  end

  # ------------------------------------------------------------------

  defp short(node_id) do
    node_id |> String.split("/", parts: 2) |> List.last()
  end

  defp detail(%{"state" => "held"} = node) do
    origin = node["hold_origin"] || "?"
    reason = node["hold_reason"] || ""
    "held from #{origin} — #{reason}"
  end

  defp detail(%{"state" => "gated"} = node) do
    base = "gate: #{node["gate_question"] || ""}"

    base
    |> append_part(node["gate_expires_at"], "expires ")
    |> append_part(node["gate_subject"], "subject ")
  end

  defp detail(%{"state" => "orphaned"}) do
    "orphaned — executor gone (lease expired); adopt or stop this node"
  end

  defp detail(%{"state" => "dormant"} = node) do
    base = "dormant — armed, wake condition: #{node["wake_condition"] || ""}"

    base
    |> append_part(node["checkin_monitor"], "monitor ")
    |> append_part(node["next_checkin_at"], "next check-in ")
  end

  defp detail(%{"state" => "landed"} = node) do
    "evidence: #{node["evidence_ref"] || ""}"
  end

  defp detail(%{"state" => "unknown", "source" => source}), do: source
  defp detail(node), do: node["title"] || ""

  defp append_part(text, nil, _label), do: text
  defp append_part(text, "", _label), do: text
  defp append_part(text, value, label), do: text <> " · " <> label <> value

  defp format_reason(reason) when is_binary(reason), do: reason
  defp format_reason(reason), do: inspect(reason)
end
