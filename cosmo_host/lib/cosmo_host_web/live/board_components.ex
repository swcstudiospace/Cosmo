defmodule CosmoHostWeb.BoardComponents do
  @moduledoc """
  Shared pieces of the read-only board pages. All imported text goes
  through HEEx interpolation, which escapes it.
  """

  use Phoenix.Component

  alias CosmoHost.Board

  @doc """
  The mirror stamp for `mirror_stamp/1`. A failed read (data from before
  the `board_mirror` table) reads as never mirrored.
  """
  @spec read_stamp() :: map() | nil
  def read_stamp do
    case Board.mirror_stamp() do
      {:ok, stamp} -> stamp
      {:error, _} -> nil
    end
  end

  @doc "LIVE, QUIET, FEED DARK or STALLED with the age; nothing when not running."
  attr :liveness, :map, required: true

  def liveness_badge(assigns) do
    ~H"""
    <span
      :if={@liveness.state != "n/a"}
      class={["cx-badge", liveness_class(@liveness.state)]}
      data-liveness={@liveness.state}
    >
      {liveness_label(@liveness.state)} · {age(@liveness.age_minutes)} since last activity
    </span>
    """
  end

  @doc "A task or wave status word."
  attr :status, :string, required: true

  def status_badge(assigns) do
    ~H"""
    <span class={["cx-badge", status_class(@status)]} data-status={@status}>{@status}</span>
    """
  end

  @doc "How stale the mirror is: the last finished import and its age."
  attr :stamp, :map, default: nil, doc: "from `read_stamp/0`"
  attr :now, DateTime, default: nil

  def mirror_stamp(assigns) do
    ~H"""
    <p id="mirror-stamp" class="cx-node-meta">
      {stamp_line(@stamp, @now)}
    </p>
    """
  end

  @doc "One thread entry. A chained entry is a receipt and shows its short hash."
  attr :entry, :map, required: true
  attr :id, :string, default: nil, doc: "DOM id, `entry-<id>` when nil"

  def entry(assigns) do
    ~H"""
    <div id={@id || "entry-#{@entry.id}"} class="cx-node">
      <div class="cx-node-head">
        <span>#{@entry.id} {@entry.kind} · {@entry.author}</span>
        <span :if={@entry.tool_name}>{@entry.tool_name} {@entry.tool_status}</span>
      </div>
      <div :if={@entry.call_summary} class="cx-node-detail">{@entry.call_summary}</div>
      <pre style="white-space: pre-wrap; overflow-wrap: anywhere">{@entry.body}</pre>
      <div class="cx-node-meta">
        {@entry.created_at}
        <span :if={@entry.entry_hash}>· receipt {String.slice(@entry.entry_hash, 0, 12)}</span>
      </div>
    </div>
    """
  end

  defp liveness_label("live"), do: "LIVE"
  defp liveness_label("quiet"), do: "QUIET"
  defp liveness_label("feed-dark"), do: "FEED DARK"
  defp liveness_label("stalled"), do: "STALLED"

  defp liveness_class("live"), do: "cx-badge-active"
  defp liveness_class("quiet"), do: "cx-badge-unknown"
  defp liveness_class("feed-dark"), do: "cx-badge-gated"
  defp liveness_class("stalled"), do: "cx-badge-held"

  defp status_class("running"), do: "cx-badge-active"
  defp status_class("blocked"), do: "cx-badge-held"
  defp status_class("done"), do: "cx-badge-landed"
  # "waiting" tasks and "pending" waves.
  defp status_class(_), do: "cx-badge-proposed"

  defp stamp_line(nil, _now), do: "Never mirrored"

  defp stamp_line(%{mirrored_at: at, incomplete: incomplete}, now) do
    base =
      if at do
        {:ok, then_, _offset} = DateTime.from_iso8601(at)
        minutes = max(0, DateTime.diff(now || DateTime.utc_now(), then_, :minute))
        "Last mirrored #{at} (#{age(minutes)} ago)"
      else
        "Never mirrored"
      end

    if incomplete, do: base <> " — a later import did not finish", else: base
  end

  defp age(minutes) when minutes < 60, do: "#{minutes}m"
  defp age(minutes), do: "#{div(minutes, 60)}h #{rem(minutes, 60)}m"
end
