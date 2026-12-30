defmodule CosmoHostWeb.Approvals do
  @moduledoc """
  What of every session waits for the operator, for the operator's page and API:
  the pending approvals, the given-up sessions and everything else that is stuck,
  and the revival of many stopped sessions at once. A session that is not running
  is read from its journal; answering it through
  `CosmoHost.Agent.answer_approval/4` starts it again.
  """

  alias CosmoHost.Agent
  alias CosmoHost.Agent.Warden

  require Logger

  @doc """
  The pending approvals (only the first of a session is `"answerable"`: its
  calls are answered in order), the statuses of the given-up sessions,
  `CosmoHost.Agent.attention/1` with each session's title, the statuses of the
  stopped sessions to pass to the next call and why the sessions could not be
  listed, if they could not (see `CosmoHost.Agent.list_cached/1`).
  """
  @spec list(%{String.t() => Agent.status()}) :: %{
          approvals: [map()],
          gave_up: [Agent.status()],
          attention: [map()],
          stopped: %{String.t() => Agent.status()},
          listing_error: String.t() | nil
        }
  def list(cache \\ %{}) do
    {sessions, stopped, listing_error} = Agent.list_cached(cache)

    approvals =
      for session <- sessions,
          {call, at} <- Enum.with_index(session["pending_approvals"] || []) do
        %{
          "session_id" => session["id"],
          "title" => session["title"],
          "call_id" => call["id"],
          "name" => call["name"],
          "args" => call["args"],
          "reason" => call["reason"],
          "answerable" => at == 0
        }
      end

    titles = Map.new(sessions, &{&1["id"], &1["title"]})

    %{
      approvals: approvals,
      gave_up: Enum.filter(sessions, &(&1["state"] == "gave_up")),
      attention: Enum.map(Agent.attention(sessions), &Map.put(&1, :title, titles[&1.id])),
      stopped: stopped,
      listing_error: listing_error
    }
  end

  @doc """
  Revives, in the background and one after another, the stopped sessions that
  are `:held`, those that are `:gave_up`, or those of the given ids that are
  either or wait for an approval. A child is never taken up. Returns the ids
  accepted; one that fails to start is logged and does not stop the others.
  """
  @spec revive_all(:held | :gave_up | [term()]) :: {:ok, [String.t()]}
  def revive_all(selection) do
    ids = for status <- Agent.list(), revivable?(status, selection), do: status["id"]

    {:ok, _pid} =
      Task.Supervisor.start_child(CosmoHost.Agent.TaskSupervisor, fn ->
        Enum.each(ids, &revive/1)
      end)

    {:ok, ids}
  end

  defp revivable?(%{"kind" => "child"}, _selection), do: false
  defp revivable?(%{"state" => "gave_up"}, :gave_up), do: true
  defp revivable?(%{"state" => "held", "id" => id}, :held), do: Agent.whereis(id) == nil

  defp revivable?(%{"state" => state, "id" => id}, ids)
       when is_list(ids) and state in ["held", "awaiting_approval", "gave_up"],
       do: id in ids

  defp revivable?(_session, _selection), do: false

  # Spaced as recovery at boot is, so that they do not all load at once.
  defp revive(id) do
    with {:error, reason} <- Warden.revive(id) do
      Logger.warning("agent #{id}: not revived: #{inspect(reason)}")
    end

    Process.sleep(Application.get_env(:cosmo_host, :agent_recover_every_ms, 200))
  end
end
