defmodule CosmoHost.Connections.Realm do
  @moduledoc """
  The Realm connection (Wave 4): agent-realm's CLI surface, reached
  exactly as the `custom.realm` connector reaches it — the repo's own
  CLI on the host (`node dist/src/cli/main.js status`, a host-less
  read; with no `--workspace` the command runs in the realm checkout,
  which is its own bound workspace). The admitted scope is the
  connector's 37-tool surface; this wave's live read is
  `realm_status`. Realm's fail-closed notices are Realm's own state,
  reported as read, never dressed up (the connector's standing rule).
  """

  alias CosmoHost.Connections
  alias CosmoHost.Connections.Exec

  @doc """
  The live read: the sandbox snapshot for the realm checkout.
  `{:ok, summary}` with state/reason/session/mode, or
  `{:error, reason}`.
  """
  def read do
    case Exec.cmd("node", ["dist/src/cli/main.js", "status"], 30,
           cd: Connections.repo(:realm_repo),
           keep: ["REALM_"]
         ) do
      {:ok, out} -> parse_status(out)
      {:error, e} -> {:error, "realm_status exec exit #{e.exit}: #{e.output}"}
    end
  end

  @doc "Parse `realm status` JSON output (pure; fixture-tested)."
  def parse_status(out) do
    case Jason.decode(out) do
      {:ok, %{"snapshot" => snapshot} = view} ->
        {:ok,
         %{
           "tool" => "realm_status",
           "state" => snapshot["state"],
           "reason" => snapshot["reason"],
           "session_id" => view["sessionId"],
           "mode" => view["mode"],
           "bound_root" => view["boundRoot"]
         }}

      {:ok, _other} ->
        {:error, "realm_status: unexpected output shape"}

      {:error, _} ->
        {:error, "realm_status: undecodable output: #{String.slice(out, 0, 200)}"}
    end
  end
end
