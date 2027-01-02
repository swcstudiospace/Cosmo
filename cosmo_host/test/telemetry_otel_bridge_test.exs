defmodule CosmoHost.TelemetryOtelBridgeTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Telemetry
  alias CosmoHost.Telemetry.OtelBridge

  setup do
    original = Application.get_env(:cosmo_host, OtelBridge, [])
    tmp = Path.join(System.tmp_dir!(), "otel-bridge-test-#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp)

    on_exit(fn ->
      Application.put_env(:cosmo_host, OtelBridge, original)
      File.rm_rf(tmp)
    end)

    {:ok, tmp: tmp}
  end

  defp set_bridge(cfg), do: Application.put_env(:cosmo_host, OtelBridge, cfg)

  defp only_span(path) do
    [line] = path |> File.read!() |> String.split("\n", trim: true)
    payload = Jason.decode!(line)
    [%{"scopeSpans" => [%{"spans" => [span]}]}] = payload["resourceSpans"]
    span
  end

  defp attrs(span),
    do: Map.new(span["attributes"], fn a -> {a["key"], a["value"]["stringValue"]} end)

  test "emit writes an OTLP span carrying the invocation id of the receipt", %{tmp: tmp} do
    path = Path.join(tmp, "spans.jsonl")
    set_bridge(enabled: true, transport: :file, export_path: path, timeout_ms: 500)

    assert :ok =
             OtelBridge.emit(
               "tele-1700000000000-abcdef",
               "qua_gates_run",
               "ok",
               "elapsed_ms=3",
               "corr-1"
             )

    span = only_span(path)
    values = attrs(span)
    assert values["cosmo.invocation_id"] == "tele-1700000000000-abcdef"
    assert values["cosmo.receipt_id"] == "tele-1700000000000-abcdef"
    assert values["cosmo.tool"] == "qua_gates_run"
    assert values["cosmo.span_shape_version"] == OtelBridge.span_shape_version()
    assert span["name"] == "qua_gates_run"
    assert byte_size(span["traceId"]) == 32
    assert byte_size(span["spanId"]) == 16
  end

  test "a dead export path returns an error and never raises", %{tmp: tmp} do
    blocker = Path.join(tmp, "blocker")
    File.write!(blocker, "not a directory")

    set_bridge(
      enabled: true,
      transport: :file,
      export_path: Path.join(blocker, "spans.jsonl"),
      timeout_ms: 500
    )

    assert {:error, _reason} = OtelBridge.emit("tele-dead-1", "qua_gates_run", "ok", "x", "corr")
  end

  test "a dead collector endpoint returns an error and never raises" do
    set_bridge(
      enabled: true,
      transport: :http,
      endpoint: "http://127.0.0.1:1/v1/traces",
      timeout_ms: 300
    )

    assert {:error, _reason} = OtelBridge.emit("tele-dead-2", "qua_gates_run", "ok", "x", "corr")
  end

  test "Telemetry.emit_span delivers the span and never fails the caller", %{tmp: tmp} do
    path = Path.join(tmp, "spans.jsonl")
    set_bridge(enabled: true, transport: :file, export_path: path, timeout_ms: 500)
    assert :ok = Telemetry.emit_span("tele-async-1", "lead_doctor", "ok", "a detail", "corr")
    assert wait_for_span(path, "tele-async-1")
    span = only_span(path)
    assert attrs(span)["cosmo.invocation_id"] == "tele-async-1"
    # Review F-6: the detail text is not copied onto spans.
    refute Map.has_key?(attrs(span), "cosmo.detail")
  end

  test "Telemetry.emit_span with a dead export path still returns :ok", %{tmp: tmp} do
    blocker = Path.join(tmp, "blocker2")
    File.write!(blocker, "not a directory")

    set_bridge(
      enabled: true,
      transport: :file,
      export_path: Path.join(blocker, "spans.jsonl"),
      timeout_ms: 500
    )

    assert :ok = Telemetry.emit_span("tele-async-2", "lead_doctor", "ok", "x", "corr")
  end

  defp wait_for_span(path, invocation_id, attempts \\ 40)
  defp wait_for_span(_path, _id, 0), do: false

  defp wait_for_span(path, invocation_id, attempts) do
    if File.exists?(path) and String.contains?(File.read!(path), invocation_id) do
      true
    else
      Process.sleep(50)
      wait_for_span(path, invocation_id, attempts - 1)
    end
  end

  test "a non-loopback collector endpoint is refused before any request" do
    set_bridge(
      enabled: true,
      transport: :http,
      endpoint: "http://example.com:4318/v1/traces",
      timeout_ms: 300
    )

    assert {:error, _reason} = OtelBridge.emit("tele-ext-1", "qua_gates_run", "ok", "x", "corr")
  end

  test "build_payload uses a recorded elapsed_ms as the span duration" do
    payload =
      OtelBridge.build_payload("tele-dur-1", "lead_doctor", "ok", "elapsed_ms=250", "corr")

    [%{"scopeSpans" => [%{"spans" => [span]}]}] = payload["resourceSpans"]

    duration =
      String.to_integer(span["endTimeUnixNano"]) - String.to_integer(span["startTimeUnixNano"])

    assert duration == 250_000_000
  end

  test "build_payload stamps the span shape version and a deterministic trace id" do
    payload = OtelBridge.build_payload("tele-fixed-1", "lead_doctor", "ok", "x", "corr")
    [%{"scopeSpans" => [%{"spans" => [span]}]}] = payload["resourceSpans"]
    assert attrs(span)["cosmo.span_shape_version"] == "1"
    again = OtelBridge.build_payload("tele-fixed-1", "lead_doctor", "ok", "x", "corr")
    [%{"scopeSpans" => [%{"spans" => [span2]}]}] = again["resourceSpans"]
    assert span2["traceId"] == span["traceId"]
  end
end
