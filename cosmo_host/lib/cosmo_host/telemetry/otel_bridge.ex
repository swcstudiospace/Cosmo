defmodule CosmoHost.Telemetry.OtelBridge do
  @moduledoc """
  OpenTelemetry bridge seed (GPC Data-Plane Upgrade, Wave 0, plan 3.7).

  Emits one OTel-shaped span per CosmoHost.Telemetry emission. The span
  carries the same invocation id as the continuum_receipts row written
  by CosmoHost.Telemetry.record/4 (the receipt id, prefixed tele-), so a
  span and its receipt can be joined on that id. Span shapes are
  versioned: every span carries the cosmo.span_shape_version attribute
  (currently "1"); Wave 2 completes this bridge and may raise it.

  Export is Texas-local only. Two transports exist:
    * :http - OTLP/JSON POST to a Texas-local OpenTelemetry Collector
      (default http://127.0.0.1:4318/v1/traces; collector config in
      priv/otel/collector.yaml, file exporter under /data).
    * :file - append the OTLP/JSON payload, one line per span, to a
      Texas-local export file. Used by the test suite and as the
      seed-grade fallback receiver.

  Failure isolation is the contract: emit/5 never raises and never
  blocks beyond the configured short timeout. Any bridge or collector
  error is logged and returned as {:error, reason}; the caller
  (Telemetry.record/4) dispatches emission from a supervised task and
  ignores the result, so a dead collector degrades the host to
  receipt-only telemetry and can never fail or stall a tool call or a
  continuum transition.

  The invocation detail text is deliberately NOT copied onto spans
  (review F-6): the receipt in continuum_receipts is the record of
  record and already holds it; spans carry only the invocation id,
  tool, outcome and correlation needed to join back to that receipt.
  """

  require Logger

  @span_shape_version "1"
  @default_endpoint "http://127.0.0.1:4318/v1/traces"
  @default_export_path "/data/cosmo-telemetry/spans.jsonl"
  @default_timeout_ms 2_000

  @doc "The current span shape version, stamped on every span."
  def span_shape_version, do: @span_shape_version

  @doc """
  Build the OTLP/JSON payload for one invocation and deliver it.
  Returns :ok or {:error, reason}; never raises.
  """
  def emit(invocation_id, tool, outcome, detail, correlation) do
    payload = build_payload(invocation_id, tool, outcome, detail, correlation)
    deliver(payload)
  rescue
    error -> failed("emit raised", error)
  catch
    kind, reason -> failed("emit caught", {kind, reason})
  end

  @doc "The OTLP/JSON payload (resourceSpans shape) for one invocation."
  def build_payload(invocation_id, tool, outcome, detail, correlation) do
    now_ns = System.system_time(:nanosecond)
    # Real duration when the caller recorded one (kept-tool receipts
    # carry elapsed_ms=N in the detail): the span then covers the
    # operation, not just its emission instant (review round 3, F-3).
    start_ns = now_ns - elapsed_ns(detail)
    digest = :crypto.hash(:sha256, to_string(invocation_id))
    trace_id = digest |> binary_part(0, 16) |> Base.encode16(case: :lower)
    span_id = digest |> binary_part(16, 8) |> Base.encode16(case: :lower)

    span = %{
      "traceId" => trace_id,
      "spanId" => span_id,
      "name" => to_string(tool),
      "kind" => 1,
      "startTimeUnixNano" => Integer.to_string(start_ns),
      "endTimeUnixNano" => Integer.to_string(now_ns),
      "attributes" => [
        attr("cosmo.invocation_id", to_string(invocation_id)),
        attr("cosmo.receipt_id", to_string(invocation_id)),
        attr("cosmo.tool", to_string(tool)),
        attr("cosmo.outcome", to_string(outcome)),
        attr("cosmo.correlation", to_string(correlation)),
        attr("cosmo.span_shape_version", @span_shape_version)
      ],
      "status" => %{"code" => status_code(outcome)}
    }

    %{
      "resourceSpans" => [
        %{
          "resource" => %{
            "attributes" => [
              attr("service.name", "cosmo-host"),
              attr("telemetry.bridge", "cosmo-host-telemetry-otel-seed")
            ]
          },
          "scopeSpans" => [
            %{
              "scope" => %{"name" => "CosmoHost.Telemetry", "version" => @span_shape_version},
              "spans" => [span]
            }
          ]
        }
      ]
    }
  end

  defp attr(key, value), do: %{"key" => key, "value" => %{"stringValue" => value}}

  defp elapsed_ns(detail) do
    case Regex.run(~r/elapsed_ms=(\d+)/, to_string(detail)) do
      [_, ms] -> String.to_integer(ms) * 1_000_000
      _ -> 0
    end
  end

  defp status_code(outcome) do
    text = outcome |> to_string() |> String.downcase()

    cond do
      String.contains?(text, ["error", "fail", "refused", "dropped"]) -> 2
      true -> 1
    end
  end

  # Grapheme-based truncation: a byte slice can split a multi-byte
  # UTF-8 character and produce a binary Jason.encode!/1 would raise
  # on (review F-2).
  defp truncate(text, max) do
    if String.length(text) > max do
      String.slice(text, 0, max) <> "...[truncated]"
    else
      text
    end
  end

  defp deliver(payload) do
    cfg = config()

    if Keyword.get(cfg, :enabled, true) do
      case Keyword.get(cfg, :transport, :http) do
        :file -> deliver_file(payload, cfg)
        :http -> deliver_http(payload, cfg)
        :disabled -> :ok
        other -> failed("unknown otel transport", other)
      end
    else
      :ok
    end
  rescue
    error -> failed("deliver raised", error)
  catch
    kind, reason -> failed("deliver caught", {kind, reason})
  end

  defp deliver_file(payload, cfg) do
    path =
      Keyword.get(cfg, :export_path) || System.get_env("COSMO_OTEL_EXPORT_PATH") ||
        @default_export_path

    line = Jason.encode!(payload) <> "\n"

    case File.mkdir_p(Path.dirname(path)) do
      :ok ->
        case File.write(path, line, [:append]) do
          :ok -> :ok
          {:error, reason} -> failed("file export failed", reason)
        end

      {:error, reason} ->
        failed("file export mkdir failed", reason)
    end
  end

  defp deliver_http(payload, cfg) do
    endpoint =
      Keyword.get(cfg, :endpoint) || System.get_env("COSMO_OTEL_ENDPOINT") || @default_endpoint

    # Texas-local only, enforced in code (review round 3, F-1/F-5):
    # the bearer token is never sent to a non-loopback endpoint, and
    # spans never leave the estate host through this bridge.
    case loopback_endpoint?(endpoint) do
      true -> :ok
      false -> throw({:otel_bridge, {:endpoint_not_loopback, endpoint}})
    end

    timeout = Keyword.get(cfg, :timeout_ms, @default_timeout_ms)
    body = Jason.encode!(payload)

    headers =
      case collector_token(cfg) do
        nil -> []
        token -> [{~c"authorization", String.to_charlist("Bearer " <> token)}]
      end

    request = {String.to_charlist(endpoint), headers, ~c"application/json", body}

    case :httpc.request(:post, request, [timeout: timeout, connect_timeout: timeout],
           body_format: :binary
         ) do
      {:ok, {{_v, status, _}, _headers, _body}} when status in [200, 202, 204] ->
        :ok

      {:ok, {{_v, status, _}, _headers, resp}} ->
        failed("collector http status", {status, truncate(resp, 200)})

      {:error, reason} ->
        failed("collector http error", reason)
    end
  end

  defp loopback_endpoint?(endpoint) do
    case URI.parse(endpoint) do
      %URI{host: host} when host in ["127.0.0.1", "::1", "localhost"] -> true
      _ -> false
    end
  end

  # The collector token (review F-12): read from a file, like every
  # other estate credential; never in config or logs. The read is
  # cached for a minute (round 3, F-2) so emission does not touch the
  # disk on every span; rotation is picked up within the TTL. When no
  # token file exists the bridge sends no Authorization header and
  # pairs with an unauthenticated local collector (development only).
  @token_cache_ttl_ms 60_000

  defp collector_token(cfg) do
    path =
      Keyword.get(cfg, :token_path) || System.get_env("COSMO_OTEL_TOKEN_PATH") ||
        "~/.omega-host/otel-collector-token"

    key = {__MODULE__, :collector_token, path}
    now = System.monotonic_time(:millisecond)

    case :persistent_term.get(key, nil) do
      {token, read_at} when now - read_at < @token_cache_ttl_ms ->
        token

      _ ->
        token = read_token_file(path)
        :persistent_term.put(key, {token, now})
        token
    end
  end

  defp read_token_file(path) do
    case File.read(Path.expand(path)) do
      {:ok, token} ->
        case String.trim(token) do
          "" -> nil
          trimmed -> trimmed
        end

      {:error, _reason} ->
        nil
    end
  end

  defp config do
    Application.get_env(:cosmo_host, __MODULE__, [])
  end

  defp failed(what, reason) do
    Logger.warning("otel bridge: #{what}: #{inspect(reason)}")
    {:error, reason}
  end
end
