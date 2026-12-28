defmodule CosmoHost.WandaClientTest do
  use ExUnit.Case, async: false

  alias CosmoHost.WandaClient

  # The fixture transport stands in for the connector as defined on
  # Wanda's origin/main (connector/): an OAuth token endpoint at the
  # origin's /token and a stateless Streamable HTTP MCP endpoint at
  # /mcp answering bare JSON or SSE framing. Requests are captured so
  # the tests can assert on what left the host.

  setup do
    test_pid = self()
    {:ok, agent} = Agent.start_link(fn -> [] end)

    on_exit(fn ->
      Application.delete_env(:cosmo_host, WandaClient)
      :persistent_term.erase({WandaClient, :access_token})
    end)

    {:ok, agent: agent, test_pid: test_pid}
  end

  defp install(%{agent: agent, test_pid: test_pid}, handler, extra \\ []) do
    transport = fn _method, url, _headers, body ->
      Agent.update(agent, fn requests -> requests ++ [{url, body}] end)
      handler.(url, body)
    end

    receipt_writer = fn id, tool, outcome, detail, correlation ->
      send(test_pid, {:receipt, id, tool, outcome, detail, correlation})
      :ok
    end

    config =
      [
        transport: transport,
        receipt_writer: receipt_writer,
        client_id: "cosmo-client",
        client_secret: "client-secret-value",
        refresh_token: "refresh-token-value"
      ] ++ extra

    Application.put_env(:cosmo_host, WandaClient, config)
    :persistent_term.erase({WandaClient, :access_token})
    :ok
  end

  defp requests(agent), do: Agent.get(agent, fn requests -> requests end)

  defp token_ok(url, _body) when is_binary(url) do
    if String.ends_with?(url, "/token") do
      {:ok, 200,
       Jason.encode!(%{access_token: "access-1", expires_in: 3600, token_type: "Bearer"})}
    else
      :mcp
    end
  end

  defp rpc_result(result), do: Jason.encode!(%{jsonrpc: "2.0", id: 1, result: result})

  defp mcp_ok(result) do
    fn url, body ->
      case token_ok(url, body) do
        :mcp -> {:ok, 200, rpc_result(result)}
        other -> other
      end
    end
  end

  # ----------------------------------------------------------------
  # Degradation: no live connector — named, receipted, never silent

  test "unconfigured client degrades by name and receipts the attempt", ctx do
    install(ctx, fn _url, _body -> flunk("transport must not be called when unconfigured") end,
      client_id: nil,
      client_secret: nil,
      refresh_token: nil
    )

    # install/2 always sets the keys; remove the material to stand unconfigured.
    config = Application.get_env(:cosmo_host, WandaClient)

    Application.put_env(
      :cosmo_host,
      WandaClient,
      Keyword.drop(config, [:client_id, :client_secret, :refresh_token])
    )

    refute WandaClient.configured?()

    assert {:error, {:wanda_degraded, :not_configured, detail}} =
             WandaClient.call_tool("read", %{"path" => "a.txt"})

    assert detail =~ "no Wanda OAuth material"
    assert_received {:receipt, _id, "wanda:read", "degraded:not_configured", _detail, _corr}

    assert {:error, {:wanda_degraded, :not_configured, _}} = WandaClient.list_tools()
    assert requests(ctx.agent) == []
  end

  test "unreachable connector degrades as :unreachable, receipted", ctx do
    install(ctx, fn _url, _body -> {:error, :econnrefused} end)

    assert {:error, {:wanda_degraded, :unreachable, detail}} =
             WandaClient.call_tool("search", %{"q" => "x"})

    assert detail =~ "token endpoint"
    assert_received {:receipt, _id, "wanda:search", "degraded:unreachable", _d, _c}
  end

  test "a refused refresh grant degrades as :unauthorized, receipted", ctx do
    install(ctx, fn _url, _body -> {:ok, 401, ~s({"error":"invalid_grant"})} end)

    assert {:error, {:wanda_degraded, :unauthorized, _detail}} =
             WandaClient.call_tool("list", %{})

    assert_received {:receipt, _id, "wanda:list", "degraded:unauthorized", _d, _c}
  end

  test "an MCP-endpoint HTTP failure degrades as :http_status, receipted", ctx do
    handler = fn url, body ->
      case token_ok(url, body) do
        :mcp -> {:ok, 503, "down"}
        other -> other
      end
    end

    install(ctx, handler)

    assert {:error, {:wanda_degraded, :http_status, detail}} = WandaClient.call_tool("read", %{})
    assert detail =~ "HTTP 503"
    assert_received {:receipt, _id, "wanda:read", "degraded:http_status", _d, _c}
  end

  # ----------------------------------------------------------------
  # Routing refusals: native and unruled names never leave the host

  test "a Cosmo-native tool is refused by name — no request, no receipt", ctx do
    install(ctx, fn _url, _body -> flunk("transport must not be called for a native surface") end)

    assert {:error, {:native_surface, "qua_gates_run"}} = WandaClient.call_tool("qua_gates_run")
    assert {:error, {:native_surface, "lead_brief"}} = WandaClient.call_tool("lead_brief")
    refute_received {:receipt, _, _, _, _, _}
    assert requests(ctx.agent) == []
  end

  test "an unruled tool is refused by name — no request, no receipt", ctx do
    install(ctx, fn _url, _body ->
      flunk("transport must not be called for an unruled surface")
    end)

    assert {:error, {:unruled_surface, "wanda_future_tool"}} =
             WandaClient.call_tool("wanda_future_tool")

    refute_received {:receipt, _, _, _, _, _}
  end

  test "a surface above the read posture is refused locally and receipted as degraded", ctx do
    install(ctx, fn _url, _body ->
      flunk("transport must not be called above the read posture")
    end)

    assert {:error, {:wanda_degraded, :above_read_posture, detail}} =
             WandaClient.call_tool("shell", %{"cmd" => "ls"})

    assert detail =~ "read posture"
    assert_received {:receipt, _id, "wanda:shell", "degraded:above_read_posture", _d, _c}
    assert requests(ctx.agent) == []
  end

  # ----------------------------------------------------------------
  # The live contract, against the fixture

  test "a delegated read call carries a call_id, returns the text, and is receipted ok", ctx do
    result = %{
      "content" => [%{"type" => "text", "text" => "file contents here"}],
      "isError" => false
    }

    install(ctx, mcp_ok(result))

    assert {:ok, reply} = WandaClient.call_tool("read", %{"path" => "README.md"})
    assert reply.tool == "read"
    assert reply.text == "file contents here"
    assert reply.receipt == :recorded
    assert reply.receipt_id == "wanda-" <> reply.call_id
    assert reply.call_id =~ ~r/\Acosmo-[0-9a-f]{16}\z/

    assert_received {:receipt, id, "wanda:read", "ok", "file contents here", corr}
    assert id == reply.receipt_id
    assert corr == reply.call_id

    # The MCP request carried the contract's call_id argument.
    mcp_requests =
      Enum.filter(requests(ctx.agent), fn {url, _} -> String.ends_with?(url, "/mcp") end)

    assert [{_url, body}] = mcp_requests
    sent = Jason.decode!(body)
    assert sent["method"] == "tools/call"
    assert sent["params"]["name"] == "read"
    assert sent["params"]["arguments"]["path"] == "README.md"
    assert sent["params"]["arguments"]["call_id"] == reply.call_id
  end

  test "the token request is the refresh grant against the origin's /token", ctx do
    result = %{"content" => [%{"type" => "text", "text" => "ok"}], "isError" => false}
    install(ctx, mcp_ok(result))

    assert {:ok, _} = WandaClient.call_tool("read", %{})

    token_requests =
      Enum.filter(requests(ctx.agent), fn {url, _} -> String.ends_with?(url, "/token") end)

    assert [{token_url, form}] = token_requests
    assert token_url == "https://wanda.swcstudio.space/token"
    params = URI.decode_query(form)
    assert params["grant_type"] == "refresh_token"
    assert params["refresh_token"] == "refresh-token-value"
    assert params["client_id"] == "cosmo-client"
    assert params["scope"] == "wanda"
  end

  test "list_tools returns the connector's declared tools", ctx do
    tools = [
      %{"name" => "wanda_status", "inputSchema" => %{"type" => "object"}},
      %{"name" => "read", "inputSchema" => %{"type" => "object"}}
    ]

    install(ctx, mcp_ok(%{"tools" => tools}))

    assert {:ok, listed} = WandaClient.list_tools()
    assert Enum.map(listed, & &1["name"]) == ["wanda_status", "read"]
  end

  test "an SSE-framed response is parsed like the estate's other MCP clients", ctx do
    result = %{"content" => [%{"type" => "text", "text" => "via sse"}], "isError" => false}

    handler = fn url, body ->
      case token_ok(url, body) do
        :mcp -> {:ok, 200, "event: message\ndata: " <> rpc_result(result) <> "\n\n"}
        other -> other
      end
    end

    install(ctx, handler)

    assert {:ok, reply} = WandaClient.call_tool("read", %{})
    assert reply.text == "via sse"
  end

  test "a tool-level refusal (isError) is a named error, receipted as tool_refused", ctx do
    result = %{
      "content" => [%{"type" => "text", "text" => "[denied: policy refuses]"}],
      "isError" => true
    }

    install(ctx, mcp_ok(result))

    assert {:error, {:tool_refused, "[denied: policy refuses]"}} =
             WandaClient.call_tool("read", %{"path" => "x"})

    assert_received {:receipt, _id, "wanda:read", "tool_refused", "[denied: policy refuses]", _c}
  end

  test "a JSON-RPC error degrades as :rpc_error, receipted", ctx do
    handler = fn url, body ->
      case token_ok(url, body) do
        :mcp ->
          {:ok, 200,
           Jason.encode!(%{
             jsonrpc: "2.0",
             id: 1,
             error: %{code: -32601, message: "no such method"}
           })}

        other ->
          other
      end
    end

    install(ctx, handler)

    assert {:error, {:wanda_degraded, :rpc_error, _detail}} = WandaClient.call_tool("read", %{})
    assert_received {:receipt, _id, "wanda:read", "degraded:rpc_error", _d, _c}
  end

  test "status/0 states the binding without any network" do
    status = WandaClient.status()
    assert status.endpoint == "https://wanda.swcstudio.space/mcp"
    assert status.access == "read"
    assert "qua_gates_run" in status.native_tools
    assert "read" in status.delegated_read
    assert "shell" in status.delegated_above_read
  end
end
