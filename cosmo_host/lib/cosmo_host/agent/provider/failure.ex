defmodule CosmoHost.Agent.Provider.Failure do
  @moduledoc """
  Classifies provider failures into one taxonomy, so that the engine can route
  each one the same way: transient failures are retried with backoff (honouring
  any `Retry-After`), `:context_overflow` goes to compaction recovery, `:quota`
  parks durably until its reset, and permanent failures end the turn without a
  retry.

  `classify/1` accepts raw provider reasons, `{:error, reason}` wrappers,
  error-code maps / HTTP flags, and plain text. It returns a map with the
  failure `class`, its `kind` (`:transient | :permanent | :overflow | :quota`),
  `retryable?`, any `retry_after_ms` (milliseconds) and `reset_at` (epoch
  milliseconds, when the provider reported a quota reset).
  """

  @type class ::
          :rate_limit
          | :quota
          | :auth
          | :invalid_request
          | :overloaded
          | :context_overflow
          | :stream_drop
          | :capacity
          | :timeout
          | :unavailable
          | :submit_failed
          | :dispatch_failed
          | :webhook_unconfigured
          | :permanent

  @type kind :: :transient | :permanent | :overflow | :quota

  @retryable [
    :rate_limit,
    :overloaded,
    :stream_drop,
    :capacity,
    :timeout,
    :unavailable,
    :submit_failed
  ]
  @permanent [:auth, :invalid_request, :dispatch_failed, :webhook_unconfigured, :permanent]
  @all @retryable ++ @permanent ++ [:quota, :context_overflow]

  @quota_text ~r/insufficient[_ ]?quota|quota[_ ]?(?:exceeded|exhausted|reached|limit)|exceeded (?:your )?quota|billing|payment[_ ]required|credit[_ ]balance/i
  @rate_text ~r/rate[_ ]?limit|too many requests|\b429\b/i
  @overflow_text ~r/context[_ ]?(?:length|window|overflow)|context_length_exceeded|too many tokens|maximum context|prompt is too long|token limit|too long|\boverflow\b|\b413\b/i
  @auth_text ~r/unauthori[sz]ed|invalid[_ ]api[_ ]key|authentication|permission denied|forbidden|\b401\b|\b403\b/i
  @overloaded_text ~r/overloaded|service unavailable|server[_ ]error|temporarily unavailable|\b503\b|\b529\b|\b502\b|\b504\b/i
  @stream_text ~r/stream[_ ]?(?:drop|dropped|interrupted|closed|error)|connection reset|econnreset|broken pipe|unexpected eof|connection closed/i
  @invalid_text ~r/invalid[_ ]request|bad[_ ]request|malformed|unprocessable|\b422\b|\b400\b/i

  @doc """
  Classify a provider reason or error flags into a failure map.
  """
  @spec classify(term()) :: map()
  def classify(reason) do
    {class, details} = class_and_details(reason)
    kind = kind(class)

    %{
      class: class,
      kind: kind,
      retryable?: kind == :transient,
      retry_after_ms: details[:retry_after_ms],
      reset_at: details[:reset_at],
      message: details[:message],
      reason: reason
    }
  end

  @doc "The semantic kind of a failure class."
  @spec kind(class()) :: kind()
  def kind(:quota), do: :quota
  def kind(:context_overflow), do: :overflow
  def kind(class) when class in @permanent, do: :permanent
  def kind(class) when class in @retryable, do: :transient
  def kind(_class), do: :permanent

  @doc "Whether a reason (or classified map) is transient and retryable."
  @spec retryable?(term()) :: boolean()
  def retryable?(%{class: class}), do: kind(class) == :transient
  def retryable?(reason), do: classify(reason).retryable?

  @doc "The failure class of a reason."
  @spec class(term()) :: class()
  def class(reason), do: classify(reason).class

  @doc "The provider-requested retry delay of a reason, in milliseconds, if any."
  @spec retry_after_ms(term()) :: non_neg_integer() | nil
  def retry_after_ms(reason), do: classify(reason).retry_after_ms

  @doc "The reported quota reset instant of a reason, as epoch milliseconds."
  @spec reset_at(term()) :: integer() | nil
  def reset_at(reason), do: classify(reason).reset_at

  @doc "A short human-readable message carried by the reason, if any."
  @spec message(term()) :: String.t() | nil
  def message(reason), do: classify(reason).message

  # ------------------------------------------------------------------
  # Reasons

  defp class_and_details({:error, reason}), do: class_and_details(reason)
  defp class_and_details({:provider_failure, reason}), do: class_and_details(reason)

  defp class_and_details(reason) do
    case reason do
      atom when is_atom(atom) ->
        case atom_class(atom) do
          nil -> {:permanent, %{message: Atom.to_string(atom)}}
          class -> {class, empty_details()}
        end

      binary when is_binary(binary) ->
        case classify_text(binary) do
          nil -> {:permanent, %{message: binary}}
          class -> {class, %{message: binary, retry_after_ms: nil, reset_at: nil}}
        end

      map when is_map(map) ->
        classify_map(map)

      tuple when is_tuple(tuple) ->
        classify_tuple(tuple)

      other ->
        {:permanent, %{message: inspect(other), retry_after_ms: nil, reset_at: nil}}
    end
  end

  defp atom_class(:rate_limit), do: :rate_limit
  defp atom_class(:quota), do: :quota
  defp atom_class(:auth), do: :auth
  defp atom_class(:unauthorized), do: :auth
  defp atom_class(:authentication), do: :auth
  defp atom_class(:invalid_request), do: :invalid_request
  defp atom_class(:bad_request), do: :invalid_request
  defp atom_class(:overloaded), do: :overloaded
  defp atom_class(:context_overflow), do: :context_overflow
  defp atom_class(:overflow), do: :context_overflow
  defp atom_class(:stream_drop), do: :stream_drop
  defp atom_class(:capacity), do: :capacity
  defp atom_class(:timeout), do: :timeout
  defp atom_class(:unavailable), do: :unavailable
  defp atom_class(:submit_failed), do: :submit_failed
  defp atom_class(:dispatch_failed), do: :dispatch_failed
  defp atom_class(:webhook_unconfigured), do: :webhook_unconfigured
  defp atom_class(:no_reply_text), do: :stream_drop
  defp atom_class(_other), do: nil

  defp classify_tuple({:rate_limit, detail}), do: {:rate_limit, details(detail)}
  defp classify_tuple({:quota, detail}), do: {:quota, details(detail)}
  defp classify_tuple({:auth, detail}), do: {:auth, details(detail)}
  defp classify_tuple({:invalid_request, detail}), do: {:invalid_request, details(detail)}
  defp classify_tuple({:overloaded, detail}), do: {:overloaded, details(detail)}
  defp classify_tuple({:stream_drop, detail}), do: {:stream_drop, details(detail)}
  defp classify_tuple({:context_overflow, detail}), do: {:context_overflow, details(detail)}
  defp classify_tuple({:overflow, detail}), do: {:context_overflow, details(detail)}
  defp classify_tuple({:capacity, detail}), do: {:capacity, details(detail)}
  defp classify_tuple({:timeout, detail}), do: {:timeout, details(detail)}
  defp classify_tuple({:unavailable, detail}), do: {:unavailable, details(detail)}

  defp classify_tuple({:webhook_unconfigured, detail}),
    do: {:webhook_unconfigured, details(detail)}

  defp classify_tuple({:dispatch_failed, id, status}),
    do:
      {:dispatch_failed,
       %{message: "dispatch #{id} #{status}", retry_after_ms: nil, reset_at: nil}}

  defp classify_tuple({:dispatch_failed, detail}), do: {:dispatch_failed, details(detail)}

  defp classify_tuple({kind, status})
       when kind in [:submit_failed, :http_error] and is_integer(status),
       do: http_class(status, empty_details())

  defp classify_tuple({kind, status}) when kind in [:submit_failed, :http_error] do
    case classify_submit_detail(status) do
      {class, detail} -> {class, detail}
    end
  end

  defp classify_tuple({kind, status, detail}) when kind in [:submit_failed, :http_error] do
    if is_integer(status) do
      http_class(status, details(detail))
    else
      classify_submit_detail(status)
    end
  end

  defp classify_tuple(tuple) do
    text = tuple |> Tuple.to_list() |> text_of()

    case classify_text(text) do
      nil ->
        {:permanent, %{message: String.slice(text, 0, 200), retry_after_ms: nil, reset_at: nil}}

      class ->
        {class, %{message: text, retry_after_ms: nil, reset_at: nil}}
    end
  end

  defp classify_submit_detail(reason) when is_atom(reason) do
    case reason do
      atom when atom in [:transport, :token_unreadable] ->
        {:submit_failed, %{message: Atom.to_string(atom), retry_after_ms: nil, reset_at: nil}}

      _other ->
        {:permanent, %{message: Atom.to_string(reason), retry_after_ms: nil, reset_at: nil}}
    end
  end

  defp classify_submit_detail(detail) when is_map(detail) do
    status = status_of(detail)
    data = details(detail)

    if is_integer(status), do: http_class(status, data), else: classify_map(detail)
  end

  defp classify_submit_detail(detail) do
    data = details(detail)

    case classify_text(text_of(detail)) do
      nil -> {:permanent, data}
      class -> {class, data}
    end
  end

  defp http_class(402, detail), do: {:quota, detail}
  defp http_class(429, detail), do: {:rate_limit, detail}
  defp http_class(408, detail), do: {:timeout, detail}
  defp http_class(413, detail), do: {:context_overflow, detail}
  defp http_class(status, detail) when status in [401, 403], do: {:auth, detail}

  defp http_class(status, detail) when status in [500, 502, 503, 504, 529],
    do: {:overloaded, detail}

  defp http_class(status, detail) when status in 400..499, do: {:invalid_request, detail}
  defp http_class(_status, detail), do: {:permanent, detail}

  # ------------------------------------------------------------------
  # Maps / flags

  defp classify_map(map) do
    case explicit_class(map) do
      nil -> classify_flags(map)
      class -> {class, details(map)}
    end
  end

  defp classify_flags(flags) do
    status = status_of(flags)
    code = code_of(flags)
    text = text_of(flags) |> String.downcase()
    combined = code <> " " <> text
    detail = details(flags)

    cond do
      webhook_text?(code) or webhook_text?(combined) ->
        {:webhook_unconfigured, detail}

      status == 402 or quota_text?(code) or is_integer(detail.reset_at) ->
        {:quota, detail}

      status == 429 or rate_text?(code) ->
        {:rate_limit, detail}

      status == 413 or overflow_text?(code) ->
        {:context_overflow, detail}

      status in [401, 403] or auth_text?(code) ->
        {:auth, detail}

      status in [500, 502, 503, 504, 529] or overloaded_text?(code) ->
        {:overloaded, detail}

      stream_text?(combined) ->
        {:stream_drop, detail}

      status in [400, 404, 405, 409, 422] or invalid_text?(combined) ->
        {:invalid_request, detail}

      quota_text?(combined) ->
        {:quota, detail}

      rate_text?(combined) ->
        {:rate_limit, detail}

      overflow_text?(combined) ->
        {:context_overflow, detail}

      auth_text?(combined) ->
        {:auth, detail}

      overloaded_text?(combined) ->
        {:overloaded, detail}

      detail.retry_after_ms != nil ->
        {:overloaded, detail}

      true ->
        {:permanent, detail}
    end
  end

  defp explicit_class(map) do
    value = get(map, [:class, "class", :kind, "kind", :failure_class, "failure_class"])

    cond do
      value in @all -> value
      is_atom(value) and not is_nil(value) -> list_class(Atom.to_string(value))
      is_binary(value) -> list_class(value)
      true -> nil
    end
  end

  defp list_class(text) do
    normalized = text |> String.trim() |> String.downcase() |> String.replace("-", "_")

    Enum.find(@all, fn class -> Atom.to_string(class) == normalized end)
  end

  defp classify_text(text) when is_binary(text) do
    normalized = String.downcase(text)

    cond do
      webhook_text?(normalized) -> :webhook_unconfigured
      quota_text?(normalized) -> :quota
      rate_text?(normalized) -> :rate_limit
      overflow_text?(normalized) -> :context_overflow
      auth_text?(normalized) -> :auth
      overloaded_text?(normalized) -> :overloaded
      stream_text?(normalized) -> :stream_drop
      invalid_text?(normalized) -> :invalid_request
      true -> nil
    end
  end

  defp quota_text?(text), do: is_binary(text) and Regex.match?(@quota_text, text)
  defp rate_text?(text), do: is_binary(text) and Regex.match?(@rate_text, text)
  defp overflow_text?(text), do: is_binary(text) and Regex.match?(@overflow_text, text)
  defp auth_text?(text), do: is_binary(text) and Regex.match?(@auth_text, text)
  defp overloaded_text?(text), do: is_binary(text) and Regex.match?(@overloaded_text, text)
  defp stream_text?(text), do: is_binary(text) and Regex.match?(@stream_text, text)
  defp invalid_text?(text), do: is_binary(text) and Regex.match?(@invalid_text, text)

  defp webhook_text?(text),
    do: is_binary(text) and String.contains?(String.downcase(text), "webhook_unconfigured")

  defp code_of(map) do
    value =
      get(map, [
        :error_code,
        "error_code",
        :code,
        "code",
        :error_type,
        "error_type",
        :type,
        "type"
      ])

    cond do
      is_binary(value) -> String.downcase(value)
      is_atom(value) and not is_nil(value) -> value |> Atom.to_string() |> String.downcase()
      true -> ""
    end
  end

  defp status_of(map) do
    keys = [
      :http_status,
      "http_status",
      :status_code,
      "status_code",
      :status,
      "status",
      :code,
      "code"
    ]

    Enum.find_value(keys, fn key ->
      case Map.fetch(map, key) do
        {:ok, value} when is_integer(value) ->
          value

        {:ok, value} when is_binary(value) ->
          case Integer.parse(String.trim(value)) do
            {status, ""} -> status
            _other -> nil
          end

        _other ->
          nil
      end
    end)
  end

  defp details(nil), do: empty_details()

  defp details(value) when is_binary(value),
    do: %{message: value, retry_after_ms: nil, reset_at: nil}

  defp details(value) when is_atom(value),
    do: %{message: Atom.to_string(value), retry_after_ms: nil, reset_at: nil}

  defp details(value) when is_map(value) do
    text = text_of(value)

    %{
      message: flag_message(value, text),
      retry_after_ms: retry_after_ms_from(value),
      reset_at: reset_at_from(value)
    }
  end

  defp details(value), do: %{message: text_of(value), retry_after_ms: nil, reset_at: nil}

  defp empty_details(), do: %{message: nil, retry_after_ms: nil, reset_at: nil}

  defp flag_message(map, fallback) do
    value =
      get(map, [
        :message,
        "message",
        :error,
        "error",
        :detail,
        "detail",
        :reason,
        "reason",
        :description,
        "description"
      ])

    cond do
      is_binary(value) -> value
      is_map(value) -> flag_message(value, fallback)
      is_atom(value) and not is_nil(value) -> Atom.to_string(value)
      is_binary(fallback) and fallback != "" -> String.slice(fallback, 0, 500)
      true -> nil
    end
  end

  # ------------------------------------------------------------------
  # Retry-After / reset parsing

  defp retry_after_ms_from(map) when is_map(map) do
    direct =
      get(map, [
        :retry_after_ms,
        "retry_after_ms",
        :retryAfterMs,
        "retryAfterMs"
      ])

    cond do
      is_number(direct) ->
        max(round(direct), 0)

      true ->
        seconds =
          get(map, [
            :retry_after,
            "retry_after",
            :retryAfter,
            "retryAfter"
          ])

        cond do
          is_number(seconds) -> max(round(seconds * 1_000), 0)
          is_binary(seconds) -> parse_seconds_ms(seconds)
          true -> header_retry_after_ms(map)
        end
    end
  end

  defp header_retry_after_ms(map) do
    headers = get(map, [:headers, "headers"])

    if is_map(headers) do
      value = get(headers, [:retry_after, "retry_after", :"retry-after", "retry-after"])

      if is_number(value),
        do: max(round(value * 1_000), 0),
        else: if(is_binary(value), do: parse_seconds_ms(value))
    end
  end

  defp parse_seconds_ms(value) do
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

  defp reset_at_from(map) when is_map(map) do
    ms =
      get(map, [
        :reset_at_ms,
        "reset_at_ms",
        :resetAtMs,
        "resetAtMs",
        :quota_reset_at_ms,
        "quota_reset_at_ms"
      ])

    cond do
      is_number(ms) ->
        round(ms)

      true ->
        value =
          get(map, [
            :reset_at,
            "reset_at",
            :resetAt,
            "resetAt",
            :quota_reset_at,
            "quota_reset_at",
            :window_reset_at,
            "window_reset_at"
          ])

        case epoch_ms(value) do
          nil ->
            error = get(map, [:error, "error"])
            if is_map(error), do: reset_at_from(error), else: nil

          reset_ms ->
            reset_ms
        end
    end
  end

  defp reset_at_from(_other), do: nil

  defp epoch_ms(%DateTime{} = value), do: DateTime.to_unix(value, :millisecond)

  defp epoch_ms(value) when is_integer(value) and value >= 1_000_000_000_000, do: value
  defp epoch_ms(value) when is_integer(value) and value >= 1_000_000_000, do: value * 1_000
  defp epoch_ms(value) when is_integer(value) and value > 0, do: value * 1_000
  defp epoch_ms(value) when is_float(value), do: epoch_ms(round(value))

  defp epoch_ms(value) when is_binary(value) do
    text = String.trim(value)

    case Integer.parse(text) do
      {seconds, ""} ->
        epoch_ms(seconds)

      _ ->
        case DateTime.from_iso8601(text) do
          {:ok, datetime, _offset} -> DateTime.to_unix(datetime, :millisecond)
          _ -> nil
        end
    end
  end

  defp epoch_ms(_value), do: nil

  # ------------------------------------------------------------------
  # Text helpers

  defp text_of(value) when is_binary(value), do: value
  defp text_of(value) when is_atom(value), do: Atom.to_string(value)
  defp text_of(value) when is_integer(value), do: Integer.to_string(value)
  defp text_of(value) when is_float(value), do: Float.to_string(value)

  defp text_of(value) when is_map(value) and not is_struct(value) do
    value
    |> Enum.flat_map(fn {key, val} -> [text_of(key) | strings(val)] end)
    |> Enum.join(" ")
  end

  defp text_of(value) when is_list(value),
    do: value |> Enum.flat_map(&strings/1) |> Enum.join(" ")

  defp text_of(value) when is_tuple(value), do: value |> Tuple.to_list() |> text_of()
  defp text_of(_value), do: ""

  defp strings(value) when is_binary(value), do: [value]
  defp strings(value) when is_atom(value), do: [Atom.to_string(value)]
  defp strings(value) when is_number(value), do: []

  defp strings(value) when is_map(value) and not is_struct(value) do
    Enum.flat_map(value, fn {key, val} -> [text_of(key) | strings(val)] end)
  end

  defp strings(value) when is_list(value), do: Enum.flat_map(value, &strings/1)

  defp strings(value) when is_tuple(value),
    do: value |> Tuple.to_list() |> Enum.flat_map(&strings/1)

  defp strings(_value), do: []

  defp get(map, keys) when is_map(map) do
    Enum.find_value(keys, fn key ->
      case Map.fetch(map, key) do
        {:ok, value} when not is_nil(value) -> value
        _other -> nil
      end
    end)
  end
end
