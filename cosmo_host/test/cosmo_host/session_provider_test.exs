defmodule CosmoHost.SessionProviderTest do
  use ExUnit.Case, async: false

  alias CosmoHost.SessionProvider

  # `SessionProvider` speaks plain HTTP through `:httpc` and reads its
  # base URL / token path from the process env at call time, so the stub
  # transport here is a loopback TCP server speaking just enough HTTP.
  @token "test-direct-token"

  setup do
    dir =
      Path.join(
        System.tmp_dir!(),
        "session-provider-test-#{System.unique_integer([:positive, :monotonic])}"
      )

    File.mkdir_p!(dir)
    token_path = Path.join(dir, "bridge-token")
    File.write!(token_path, @token <> "\n")
    File.chmod!(token_path, 0o600)

    {:ok, listen} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(listen)
    test_pid = self()

    server =
      start_supervised!(
        {Task,
         fn ->
           for _ <- 1..4 do
             {:ok, socket} = :gen_tcp.accept(listen)
             request = read_request(socket)
             send(test_pid, {:http_request, request})
             :ok = :gen_tcp.send(socket, response_for(request))
             :gen_tcp.close(socket)
           end
         end}
      )

    names = ["OMEGA_BRIDGE_URL", "OMEGA_BRIDGE_TOKEN_PATH"]
    previous = Map.new(names, &{&1, System.get_env(&1)})
    System.put_env("OMEGA_BRIDGE_URL", "http://127.0.0.1:#{port}")
    System.put_env("OMEGA_BRIDGE_TOKEN_PATH", token_path)

    on_exit(fn ->
      for {name, value} <- previous do
        if value, do: System.put_env(name, value), else: System.delete_env(name)
      end

      File.rm_rf!(dir)
    end)

    %{server: server}
  end

  defp read_request(socket), do: read_request(socket, "")

  defp read_request(socket, acc) do
    case :binary.split(acc, "\r\n\r\n") do
      [head, body] ->
        length =
          case Regex.run(~r/content-length: (\d+)/i, head) do
            [_, n] -> String.to_integer(n)
            _ -> 0
          end

        if byte_size(body) >= length do
          acc
        else
          {:ok, more} = :gen_tcp.recv(socket, 0)
          read_request(socket, acc <> more)
        end

      [_] ->
        {:ok, more} = :gen_tcp.recv(socket, 0)
        read_request(socket, acc <> more)
    end
  end

  defp response_for(request) do
    [request_line | _] = String.split(request, "\r\n")

    {status, body} =
      cond do
        String.starts_with?(request_line, "POST /dispatch ") ->
          {202, %{"dispatch_id" => "dsp-direct-1"}}

        String.starts_with?(request_line, "GET /dispatch/dsp-direct-1/events") ->
          {200,
           %{
             "events" => [
               %{"seq" => 1, "class" => "job.stage", "payload" => %{"status" => "COMPLETED"}}
             ]
           }}

        String.starts_with?(request_line, "GET /dispatch/dsp-direct-1 ") ->
          {200,
           %{
             "dispatch_id" => "dsp-direct-1",
             "status" => "COMPLETED",
             "result" => %{"text" => "done"}
           }}

        String.starts_with?(request_line, "POST /dispatch/dsp-direct-1/cancel ") ->
          {200, %{}}

        true ->
          {404, %{"error" => "unknown"}}
      end

    json = Jason.encode!(body)

    "HTTP/1.1 #{status} OK\r\ncontent-type: application/json\r\n" <>
      "content-length: #{byte_size(json)}\r\nconnection: close\r\n\r\n" <> json
  end

  defp request_line(request), do: request |> String.split("\r\n") |> hd()

  defp request_body(request) do
    case :binary.split(request, "\r\n\r\n") do
      [_, body] -> Jason.decode!(body)
      _ -> %{}
    end
  end

  test "submit, fetch, fetch_events and cancel speak the provider contract" do
    assert {:ok, "dsp-direct-1"} =
             SessionProvider.submit("Fix the parser",
               tier: "ember",
               reason: "Cosmo agent turn",
               title: "cosmo agent agt-1 turn 1",
               correlation_id: "corr-1",
               idempotency_key: "idem-1"
             )

    assert_received {:http_request, submit_request}
    assert request_line(submit_request) == "POST /dispatch HTTP/1.1"
    assert String.contains?(String.downcase(submit_request), "authorization: bearer #{@token}")

    body = request_body(submit_request)
    assert body["contract_version"] == "1.0.0"
    assert body["plugin_id"] == "muse-session-provider"
    assert body["tool"] == "session.dispatch"
    assert body["correlation_id"] == "corr-1"
    assert body["idempotency_key"] == "idem-1"
    assert body["arguments"]["prompt"] == "Fix the parser"
    assert body["arguments"]["tier"] == "ember"
    assert body["arguments"]["reason"] == "Cosmo agent turn"
    assert body["arguments"]["title"] == "cosmo agent agt-1 turn 1"

    assert {:ok, meta} = SessionProvider.fetch("dsp-direct-1")
    assert meta["status"] == "COMPLETED"
    assert meta["result"] == %{"text" => "done"}

    assert_received {:http_request, fetch_request}
    assert request_line(fetch_request) == "GET /dispatch/dsp-direct-1 HTTP/1.1"

    assert [%{"class" => "job.stage"}] = SessionProvider.fetch_events("dsp-direct-1")

    assert_received {:http_request, events_request}

    assert String.starts_with?(
             request_line(events_request),
             "GET /dispatch/dsp-direct-1/events?after=0&limit=500"
           )

    assert :ok = SessionProvider.cancel("dsp-direct-1", reason: "window closed")

    assert_received {:http_request, cancel_request}
    assert request_line(cancel_request) == "POST /dispatch/dsp-direct-1/cancel HTTP/1.1"
    assert request_body(cancel_request)["reason"] == "window closed"
  end

  test "an unreadable token file is an error, never a request" do
    System.put_env("OMEGA_BRIDGE_TOKEN_PATH", "/nonexistent/bridge-token")

    assert {:error, {:token_unreadable, "/nonexistent/bridge-token"}} =
             SessionProvider.submit("hi")

    assert {:error, {:token_unreadable, "/nonexistent/bridge-token"}} =
             SessionProvider.fetch("dsp-direct-1")
  end
end
