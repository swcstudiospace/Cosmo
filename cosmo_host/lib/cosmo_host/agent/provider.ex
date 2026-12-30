defmodule CosmoHost.Agent.Provider do
  @moduledoc """
  A model backend of the agent engine.

  On `:ok` the provider sends exactly one
  `{:agent_model, ref, {:ok, response} | {:error, reason}}` to `reply_to`.
  A provider that runs the request in a task the session must be able to
  stop (on cancel) returns `{:started, pid}` instead of `:ok`; the session
  terminates that pid when the turn is cancelled or ends.
  A `{:capacity, message}` reason means "try later": the engine holds the turn
  and retries with backoff. A transient failure (`:timeout`, `:unavailable`,
  `{:submit_failed, :transport}` or a 5xx `{:submit_failed | :http_error, status}`)
  is waited out the same way for at most `:agent_outage_max_ms`. Any other
  reason is a model error.

  A `purpose: :planning` request carries only `system` and `user` texts, which
  go to the model as they are.
  """

  @type call :: %{id: String.t(), name: String.t(), args: map()}

  @type message :: %{
          required(:role) => String.t(),
          required(:content) => String.t(),
          optional(:calls) => [call()],
          optional(:call_id) => String.t(),
          optional(:name) => String.t(),
          optional(:ok) => boolean()
        }

  @type request :: %{
          required(:session_id) => String.t(),
          required(:turn) => pos_integer(),
          optional(:messages) => [message()],
          optional(:tools) => [CosmoHost.Agent.Tools.tool()],
          optional(:nudge) => boolean(),
          optional(:mode) => String.t(),
          optional(:purpose) => :summary | :planning,
          optional(:system) => String.t(),
          optional(:user) => String.t()
        }

  @type response :: %{
          stop: String.t(),
          text: String.t() | nil,
          calls: [call()],
          usage: map() | nil
        }

  @callback request(request(), reply_to :: pid(), ref :: reference()) ::
              :ok | {:started, pid()} | {:error, term()}

  @doc "The configured provider module."
  @spec default() :: module()
  def default,
    do: Application.get_env(:cosmo_host, :agent_provider, CosmoHost.Agent.Provider.Muse)

  @doc """
  Resolve a work-order / session provider name into its provider module.
  `nil` returns `default/0` (Muse).
  """
  @spec resolve(term()) :: {:ok, module()} | {:error, :invalid_provider}
  def resolve(nil), do: {:ok, default()}
  def resolve(:muse), do: {:ok, CosmoHost.Agent.Provider.Muse}
  def resolve("muse"), do: {:ok, CosmoHost.Agent.Provider.Muse}
  def resolve("muse-session-provider"), do: {:ok, CosmoHost.Agent.Provider.Muse}
  def resolve(:grokbot), do: {:ok, CosmoHost.Agent.Provider.GrokBot}
  def resolve("grokbot"), do: {:ok, CosmoHost.Agent.Provider.GrokBot}
  def resolve("grok-bot"), do: {:ok, CosmoHost.Agent.Provider.GrokBot}
  def resolve("grokbot-session-provider"), do: {:ok, CosmoHost.Agent.Provider.GrokBot}
  def resolve(mod) when is_atom(mod), do: {:ok, mod}
  def resolve(_other), do: {:error, :invalid_provider}

  @doc "Canonical provider name for a built-in provider module, or `nil`."
  @spec name(module()) :: String.t() | nil
  def name(CosmoHost.Agent.Provider.Muse), do: "muse"
  def name(CosmoHost.Agent.Provider.GrokBot), do: "grokbot"
  def name(_other), do: nil

  @doc """
  The `usage` record of one reply: the provider's count, else about a token for
  every four bytes.
  """
  @spec usage_record(map(), non_neg_integer(), non_neg_integer()) :: map()
  def usage_record(response, request_bytes, reply_bytes) do
    usage = Map.get(response, :usage) || %{}
    input = usage[:input_tokens] || usage["input_tokens"]
    output = usage[:output_tokens] || usage["output_tokens"]

    if is_integer(input) and is_integer(output) do
      %{"kind" => "usage", "input" => input, "output" => output, "estimated" => false}
    else
      %{
        "kind" => "usage",
        "input" => div(request_bytes, 4),
        "output" => div(reply_bytes, 4),
        "estimated" => true
      }
    end
  end
end
