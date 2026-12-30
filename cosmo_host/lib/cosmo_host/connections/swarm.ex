defmodule CosmoHost.Connections.Swarm do
  @moduledoc """
  The Swarm connection (Wave 4): agent-swarm's live view, reached
  exactly as the `custom.swarm` connector reaches it — the repo's own
  script on the host (`scripts/swarm_live.py --json`, read-only by
  design: it reads the Task Store / live view and writes nothing).
  The admitted scope is the connector's read set (`swarm_live`,
  `swarm_status`, `swarm_verify`, `swarm_state`) plus the admitted
  dispatch-recording writes; this wave's live read is `swarm_live`.
  """

  alias CosmoHost.Connections
  alias CosmoHost.Connections.Exec

  @doc """
  The live read: the `swarm.live.v1` view. `{:ok, summary}` with the
  view's source, latest correlation and state counts, or
  `{:error, reason}`.
  """
  def read do
    case Exec.cmd("python3", ["scripts/swarm_live.py", "--json"], 60,
           cd: Connections.repo(:swarm_repo),
           keep: ["SWARM_", "GSD_"]
         ) do
      {:ok, out} -> parse_live(out)
      {:error, e} -> {:error, "swarm_live exec exit #{e.exit}: #{e.output}"}
    end
  end

  @doc "Parse `swarm_live.py --json` output (pure; fixture-tested)."
  def parse_live(out) do
    case Jason.decode(out) do
      {:ok, %{"status" => "ok", "live" => live} = view} ->
        swarm = live["swarm"] || %{}

        {:ok,
         %{
           "tool" => "swarm_live",
           "source" => view["source"],
           "correlation_id" => live["correlation_id"],
           "swarm_state" => swarm["state"],
           "running" => swarm["running"],
           "queued" => swarm["queued"],
           "completed" => swarm["completed"],
           "failed" => swarm["failed"]
         }}

      {:ok, other} ->
        {:error, "swarm_live: unexpected view: #{inspect(Map.keys(other))}"}

      {:error, _} ->
        {:error, "swarm_live: undecodable output: #{String.slice(out, 0, 200)}"}
    end
  end
end
