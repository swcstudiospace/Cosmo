defmodule CosmoHostWeb.Approvals do
  @moduledoc """
  What of every session waits for the operator: the pending approvals, for the
  operator's page and API, and the given-up sessions, for the page. A session
  that is not running is read from its journal; answering it through
  `CosmoHost.Agent.answer_approval/4` starts it again.
  """

  alias CosmoHost.Agent

  @doc """
  The pending approvals, the statuses of the given-up sessions, and the statuses
  of the stopped sessions to pass to the next call (see
  `CosmoHost.Agent.list_cached/1`). Only the first approval of a session is
  `"answerable"`: its calls are answered in order.
  """
  @spec list(%{String.t() => Agent.status()}) ::
          {[map()], [Agent.status()], %{String.t() => Agent.status()}}
  def list(cache \\ %{}) do
    {sessions, stopped} = Agent.list_cached(cache)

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

    {approvals, Enum.filter(sessions, &(&1["state"] == "gave_up")), stopped}
  end
end
