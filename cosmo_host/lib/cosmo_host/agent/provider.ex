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
  be `%{message: text, retry_after_ms: ms}` to set the least wait. Transient
  failures (`:rate_limit`, `:overloaded`, `:stream_drop`, `:timeout`,
  `:unavailable`, `{:submit_failed, :transport | :token_unreadable}` or a 408
  or 5xx `{:submit_failed | :http_error, status}`) are retried by the bounded
  retry policy (`:agent_retry_base_ms`, `:agent_retry_max_ms`,
  `:agent_retry_max_attempts`, `:agent_retry_jitter`) with any `Retry-After`
  floor and at most `:agent_outage_max_ms`. `{:quota, detail}` parks the turn
  until `detail`'s `reset_at` (or a bounded default); `:context_overflow`
  routes to compaction recovery; `:auth`, `:invalid_request` and
  `{:webhook_unconfigured, detail}` are permanent. A
  `{:dispatch_failed, id, status}` that was not cancelled is asked again once
  under the same idempotent dispatch. Any other reason is a model error.

  A `purpose: :planning` request carries only `system` and `user` texts, which
  go to the model as they are.
  """

  require Logger

  alias CosmoHost.Agent.Provider.Usage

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

    cond do
      quota_refusal?(status, text) ->
        {:quota, quota_message(status, body, text)}

      status == 429 or bound_text?(text) ->
        {:capacity, capacity_message(status, body, text)}

      status in [503, 529] ->
        case retry_after_ms(body) do
          nil ->
            {:submit_failed, status}

          ms ->
            {:overloaded, %{message: "provider overloaded (HTTP #{status})", retry_after_ms: ms}}
        end

      true ->
        {:submit_failed, status}
    end
  end

  @doc false
  def bound_text?(text),
    do: Regex.match?(~r/(in[ _-]?flight|hourly|rate)[ _-](dispatch[ _-])?(bound|limit)/i, text)

  @doc false
  # A Retry-After header/field on a refusal or failed dispatch, in milliseconds.
  def retry_after_ms(body) when is_map(body) do
    direct = body[:retry_after_ms] || body["retry_after_ms"]

    cond do
      is_number(direct) ->
        max(round(direct), 0)

      true ->
        seconds = body[:retry_after] || body["retry_after"]

        cond do
          is_number(seconds) ->
            max(round(seconds * 1_000), 0)

          is_binary(seconds) ->
            parse_retry_after(seconds)

          true ->
            header_retry_after_ms(body)
        end
    end
  end

  def retry_after_ms(_body), do: nil

  defp header_retry_after_ms(body) do
    case body[:headers] || body["headers"] do
      %{} = headers ->
        value =
          headers[:retry_after] || headers["retry_after"] || headers[:"retry-after"] ||
            headers["retry-after"]

        cond do
          is_number(value) -> max(round(value * 1_000), 0)
          is_binary(value) -> parse_retry_after(value)
          true -> nil
        end

      _other ->
        nil
    end
  end

  defp parse_retry_after(value) do
    text = String.trim(value)

    case Integer.parse(text) do
      {seconds, ""} when seconds >= 0 ->
        seconds * 1_000

      _ ->
        case Float.parse(text) do
          {seconds, ""} when seconds >= 0.0 -> round(seconds * 1_000)
          _ -> nil
        end
    end
  end

  defp quota_refusal?(status, text) do
    status == 402 or
      Regex.match?(
        ~r/insufficient[_ ]?quota|quota[_ ]?(?:exceeded|exhausted|reached|limit)|payment[_ ]required|credit[_ ]balance/i,
        text
      )
  end

  defp quota_message(status, body, text) do
    message = "bridge refused the dispatch: quota reached (HTTP #{status})"

    %{message: message}
    |> maybe_put_retry_after(body)
    |> maybe_put_reset_at(body, text)
  end

  defp maybe_put_retry_after(message, body) do
    case retry_after_ms(body) do
      nil -> message
      ms -> Map.put(message, :retry_after_ms, ms)
    end
  end

  defp maybe_put_reset_at(message, body, _text) when is_map(body) do
    value =
      body[:reset_at_ms] || body["reset_at_ms"] || body[:reset_at] || body["reset_at"] ||
        body[:resetAtMs] || body["resetAtMs"] || body[:resetAt] || body["resetAt"]

    if is_nil(value), do: message, else: Map.put(message, :reset_at, value)
  end

  defp maybe_put_reset_at(message, _body, _text), do: message

  defp capacity_message(status, body, text) do
    message = "bridge refused the dispatch (HTTP #{status})"

    case retry_after_ms(body) do
      nil ->
        # An hourly bound does not clear in seconds.
        if text =~ ~r/hourly/i,
          do: %{message: message, retry_after_ms: 5 * 60_000},
          else: message

      ms ->
        %{message: message, retry_after_ms: ms}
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
  every four bytes. Cache read/write, reasoning and cost fields are carried
  when the provider supplies them.
  """
  @spec usage_record(map(), non_neg_integer(), non_neg_integer()) :: map()
  def usage_record(response, request_bytes, reply_bytes) do
    usage =
      if is_map(response),
        do: Map.get(response, :usage) || Map.get(response, "usage") || %{},
        else: %{}

    counts = Usage.normalize(usage)

    if Usage.provided?(usage, "input") and Usage.provided?(usage, "output") do
      counts
      |> Map.put("kind", "usage")
      |> Map.put("estimated", false)
    else
      counts
      |> Map.merge(%{
        "input" => div(request_bytes, 4),
        "output" => div(reply_bytes, 4),
        "kind" => "usage",
        "estimated" => true
      })
    end
  end
end
