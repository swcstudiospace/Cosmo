defmodule CosmoHost.Agent.Provider do
  @moduledoc """
  A model backend of the agent engine.

  On `:ok` the provider sends exactly one
  `{:agent_model, ref, {:ok, response} | {:error, reason}}` to `reply_to`.
  A provider that runs the request in a task the session must be able to
  stop (on cancel) returns `{:started, pid}` instead of `:ok`; the session
  terminates that pid when the turn is cancelled or ends.
  A `{:capacity, message}` reason means "try later": the engine holds the turn
  and retries with backoff. Any other reason is a model error.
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
          session_id: String.t(),
          turn: pos_integer(),
          messages: [message()],
          tools: [CosmoHost.Agent.Tools.tool()],
          nudge: boolean()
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
end
