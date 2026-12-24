defmodule CosmoHost.Agent.Journal do
  @moduledoc """
  The durable record of agent sessions. An entry is a JSON-shaped map with
  string keys and a `"seq"` that is unique in its session; appending an entry
  with a `"seq"` already stored replaces it, so a retried append is safe.
  """

  alias CosmoHost.Continuum.Ledger

  @type entry :: %{String.t() => term()}

  @callback append(session_id :: String.t(), [entry()]) :: :ok | {:error, term()}
  @callback load(session_id :: String.t()) :: {:ok, [entry()]} | {:error, term()}
  @callback sessions() :: {:ok, [String.t()]} | {:error, term()}
  # Optional: the stopped-session status derived without returning the
  # whole journal to the caller.
  @callback summary(session_id :: String.t()) :: {:ok, map() | nil} | {:error, term()}
  @optional_callbacks summary: 1

  @doc "The stopped-session status shape, derived from journal entries."
  @spec summarize(String.t(), [entry()]) :: map() | nil
  def summarize(_id, []), do: nil

  def summarize(id, records) do
    records = records |> Enum.uniq_by(& &1["seq"]) |> Enum.sort_by(&(&1["seq"] || 0))
    stored = Enum.find(records, %{}, &(&1["kind"] == "session"))
    last_start = records |> Enum.filter(&(&1["kind"] == "turn_start")) |> List.last()
    last_end = records |> Enum.filter(&(&1["kind"] == "turn_end")) |> List.last()

    %{
      "id" => id,
      "title" => stored["title"] || "session " <> id,
      "owner" => stored["owner"] || "operator",
      "kind" => stored["kind_of"] || "primary",
      "depth" => stored["depth"] || 0,
      "parent" => stored["parent"],
      "state" => if(unfinished_records?(records), do: "held", else: "idle"),
      "turn" => if(last_start, do: last_start["turn"] || 0, else: 0),
      "pending_approvals" => [],
      "last_reason" => if(last_end, do: last_end["reason"]),
      "node_id" => if(last_start, do: last_start["node_id"])
    }
  end

  defp unfinished_records?(records) do
    started = for %{"kind" => "turn_start", "turn" => n} <- records, into: MapSet.new(), do: n
    ended = for %{"kind" => "turn_end", "turn" => n} <- records, into: MapSet.new(), do: n
    admitted = for %{"kind" => "input", "id" => id} <- records, into: MapSet.new(), do: id

    not MapSet.subset?(started, ended) or
      Enum.any?(records, fn
        %{"kind" => "queued", "id" => id} -> not MapSet.member?(admitted, id)
        _ -> false
      end)
  end

  @doc "The configured journal, else the ledger when it is enabled, else memory."
  @spec default() :: module()
  def default do
    Application.get_env(:cosmo_host, :agent_journal) ||
      if(Ledger.enabled?(), do: __MODULE__.Ledger, else: __MODULE__.Memory)
  end
end
