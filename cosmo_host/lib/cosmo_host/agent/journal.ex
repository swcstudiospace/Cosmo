defmodule CosmoHost.Agent.Journal do
  @moduledoc """
  The durable record of agent sessions. An entry is a JSON-shaped map with
  string keys and a `"seq"` that is unique in its session; appending an entry
  with a `"seq"` already stored replaces it, so a retried append is safe.
  """

  alias CosmoHost.Continuum.Ledger

  @type entry :: %{String.t() => term()}

  @typedoc ~s(A matching entry: `"session_id"`, `"turn"`, `"kind"`, `"text"`, `"at"` and `"seq"`.)
  @type hit :: %{String.t() => term()}

  @searched ["input", "assistant", "summary"]

  @callback append(session_id :: String.t(), [entry()]) :: :ok | {:error, term()}
  @callback load(session_id :: String.t()) :: {:ok, [entry()]} | {:error, term()}
  @callback sessions() :: {:ok, [String.t()]} | {:error, term()}
  @doc """
  At most `limit` inputs, assistant texts and summaries of any session that
  contain `query`, ignoring case, newest first. The query is plain text.
  """
  @callback search(query :: String.t(), limit :: pos_integer()) ::
              {:ok, [hit()]} | {:error, term()}

  @doc "The configured journal, else the ledger when it is enabled, else memory."
  @spec default() :: module()
  def default do
    Application.get_env(:cosmo_host, :agent_journal) ||
      if(Ledger.enabled?(), do: __MODULE__.Ledger, else: __MODULE__.Memory)
  end

  @doc "The entry kinds `search` looks in."
  @spec searched_kinds() :: [String.t()]
  def searched_kinds, do: @searched

  @doc false
  # The entry as a hit when its text contains `needle`, which is lower case.
  @spec hit(String.t(), entry(), String.t()) :: hit() | nil
  def hit(session_id, %{"kind" => kind} = entry, needle) when kind in @searched do
    text = entry["content"] || entry["text"]

    if is_binary(text) and String.contains?(String.downcase(text), needle) do
      %{
        "session_id" => session_id,
        "turn" => entry["turn"],
        "kind" => kind,
        "text" => text,
        "at" => entry["at"],
        "seq" => entry["seq"]
      }
    end
  end

  def hit(_session_id, _entry, _needle), do: nil
end
