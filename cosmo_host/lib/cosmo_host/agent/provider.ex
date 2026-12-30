defmodule CosmoHost.Agent.Provider do
  @moduledoc """
  A model backend of the agent engine.

  On `:ok` the provider sends exactly one
  `{:agent_model, ref, {:ok, response} | {:error, reason}}` to `reply_to`.
  A provider that runs the request in a task returns `{:started, pid}` instead
  of `:ok`; `pid` is the process that sends the reply. To abandon the request
  the engine sends it `:agent_cancel`: it cancels its dispatch and exits
  without replying. A `:resumable` request is one the engine makes again after
  its owner dies, so a provider that can find the same dispatch again leaves it
  running then. Once such a request has its dispatch, the provider sends
  `{:agent_dispatch, ref, id}` to `reply_to`; the same request carrying
  `:resume_dispatch_id` waits for that dispatch instead of making one, and
  answers `{:error, :unavailable}` when it is over without a reply.

  A request that is not resumable is cancelled with its owner, so an owner that
  is started again (a child session, the goal judge) gives it an `:incarnation`
  of its own: the digest then never names the cancelled dispatch, while a lost
  submit asked again by the same process keeps its key.

  A `:correction` request follows a reply that could not be read.
  `transcript_budget/1` gives the bytes the provider's prompt has for the
  transcript of a request with these `tools` and `mode`; the engine compacts
  before a transcript passes it.

  A `{:capacity, message}` reason means "try later": the engine holds the turn
  and retries with backoff, for at most `:agent_capacity_max_ms`. `message` may
  be `%{message: text, retry_after_ms: ms}` to set the least wait. A transient
  failure (`:timeout`, `:unavailable`, `{:submit_failed, :transport |
  :token_unreadable}` or a 408 or 5xx `{:submit_failed | :http_error, status}`)
  is waited out the same way for at most `:agent_outage_max_ms`. A
  `{:dispatch_failed, id, status}` that was not cancelled is asked again once.
  Any other reason is a model error.

  A `purpose: :planning` request carries only `system` and `user` texts, which
  go to the model as they are.
  """

  require Logger

  @type call :: %{id: String.t(), name: String.t(), args: map()}

  @type message :: %{
          required(:role) => String.t(),
          required(:content) => String.t(),
          optional(:calls) => [call()],
          optional(:call_id) => String.t(),
          optional(:name) => String.t(),
          optional(:ok) => boolean(),
          # Who sent an input: "runtime" is the host itself.
          optional(:source) => String.t()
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
          optional(:user) => String.t(),
          optional(:attempt) => non_neg_integer(),
          optional(:resumable) => boolean(),
          optional(:resume_dispatch_id) => String.t(),
          optional(:incarnation) => String.t(),
          optional(:correction) => boolean()
        }

  @type response :: %{
          stop: String.t(),
          text: String.t() | nil,
          calls: [call()],
          usage: map() | nil
        }

  @callback request(request(), reply_to :: pid(), ref :: reference()) ::
              :ok | {:started, pid()} | {:error, term()}

  @callback transcript_budget(%{tools: [CosmoHost.Agent.Tools.tool()], mode: String.t()}) ::
              non_neg_integer()

  @doc "Cancel a dispatch that no process is waiting for."
  @callback cancel_dispatch(id :: String.t(), reason :: String.t()) :: term()

  @optional_callbacks transcript_budget: 1, cancel_dispatch: 2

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

  @doc false
  # Stable across retries of the same session turn, request and attempt, so a
  # lost submit response cannot mint a second work order. `:attempt` counts the
  # dispatches that are over, whose key the bridge would answer with them.
  # Tools count by name: their `run` closures differ between host starts.
  @spec request_digest(request()) :: String.t()
  def request_digest(request) do
    material =
      Map.take(request, [
        :session_id,
        :turn,
        :messages,
        :tools,
        :nudge,
        :mode,
        :purpose,
        :system,
        :user,
        :attempt,
        :correction,
        :incarnation
      ])

    material = Map.replace(material, :tools, Enum.map(request[:tools] || [], & &1.name))

    :crypto.hash(:sha256, :erlang.term_to_binary(material, [:deterministic]))
    |> Base.encode16(case: :lower)
  end

  @doc false
  # Made once by an owner of requests that are cancelled with it.
  def incarnation, do: Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)

  # Status reads refused in a row before a waiter gives its dispatch up.
  @max_bad_reads 6

  @doc false
  # What a bridge's refusal of a new dispatch means.
  def refusal(status, body) do
    text = inspect(body)

    if status == 429 or bound_text?(text),
      do: {:capacity, capacity_message(status, body, text)},
      else: {:submit_failed, status}
  end

  @doc false
  def bound_text?(text),
    do: Regex.match?(~r/(in[ _-]?flight|hourly|rate)[ _-](dispatch[ _-])?(bound|limit)/i, text)

  defp capacity_message(status, body, text) do
    message = "bridge refused the dispatch (HTTP #{status})"

    case body do
      %{"retry_after" => seconds} when is_integer(seconds) and seconds > 0 ->
        %{message: message, retry_after_ms: seconds * 1_000}

      # An hourly bound does not clear in seconds.
      _ ->
        if text =~ ~r/hourly/i,
          do: %{message: message, retry_after_ms: 5 * 60_000},
          else: message
    end
  end

  @doc false
  # A waiter's status read failed. A 401 or 403 that stays ends the wait; any
  # other failure is left to the window, since the dispatch may still be running.
  # `job` counts `:bad_reads` and remembers in `:read_logged` that it said so.
  def read_failed(job, {:status_http, status, _body}) when status in [401, 403] do
    bad = job.bad_reads + 1

    if bad < @max_bad_reads do
      {:cont, %{job | bad_reads: bad}}
    else
      Logger.warning("#{job.title}: dispatch status refused #{bad} times (HTTP #{status})")
      {:halt, {:error, {:http_error, status}}}
    end
  end

  def read_failed(%{read_logged: false} = job, reason) do
    what =
      case reason do
        {:status_http, status, _body} -> "HTTP #{status}"
        _ -> "no answer"
      end

    Logger.warning("#{job.title}: dispatch status not read (#{what}); still waiting")
    {:cont, %{job | read_logged: true}}
  end

  def read_failed(job, _reason), do: {:cont, job}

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
