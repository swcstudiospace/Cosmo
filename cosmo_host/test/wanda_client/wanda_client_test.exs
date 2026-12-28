defmodule CosmoHost.WandaClientTest do
  use ExUnit.Case, async: false

  alias CosmoHost.WandaClient

  # The fixture transport stands in for the connector as defined on
  # Wanda's origin/main (connector/): an OAuth token endpoint at the
  # origin's /token and a stateless Streamable HTTP MCP endpoint at
  # /mcp answering bare JSON or SSE framing. Requests (with headers)
  # are captured so the tests can assert on what left the host.

  setup do
    test_pid = self()
    {:ok, agent} = Agent.start_link(fn -> [] end)

    on_exit(fn ->
      Application.delete_env(:cosmo_host, WandaClient)
      :persistent_term.erase({WandaClient, :access_token})
    end)

    {:ok, agent: agent, test_pid: test_pid}
  end

  # Overrides win over the defaults (Keyword.merge), including nils.
  defp install(%{agent: agent, test_pid: test_pid}, handler, extra \\ []) do
    transport = fn _method, url, headers, body ->
      Agent.update(agent, fn requests -> requests ++ [{url, headers, body}] end)
      handler.(url, headers, body)
    end

    receipt_writer = fn id, tool, outcome, detail, correlation ->
      send(test_pid, {:receipt, id, tool, outcome, detail, correlation})
      :ok
    end

    defaults = [
      transport: transport,
      receipt_writer: receipt_writer,
      client_id: "cosmo-client",
      client_secret: "client-secret-value",
      refresh_token: "refresh-token-value"
    ]

    Application.put_env(:cosmo_host, WandaClient, Keyword.merge(defaults, extra))
    :persistent_term.erase({WandaClient, :access_token})
    :ok
  end

  defp requests(agent), do: Agent.get(agent, fn requests -> requests end)

  defp requests_to(agent, suffix) do
    Enum.filter(requests(agent), fn {url, _h, _b} -> String.ends_with?(url, suffix) end)
  end

  defp token_ok(url, _headers, _body) do
    if String.ends_with?(url, "/token") do
      {:ok, 200,
       Jason.encode!(%{access_token: "access-1", expires_in: 3600, token_type: "Bearer"})}
    else
      :mcp
    end
  end

  defp rpc_result(result), do: Jason.encode!(%{jsonrpc: "2.0", id: 1, result: result})

  defp mcp_ok(result) do
    fn url, headers, body ->
      case token_ok(url, headers, body) do
        :mcp -> {:ok, 200, rpc_result(result)}
        other -> other
      end
    end
  end

  # ----------------------------------------------------------------
  # Degradation: no live connector — named, receipted, never silent

  test "unconfigured client degrades by name and receipts the attempt", ctx do
    install(ctx, fn _url, _h, _b -> flunk("transport must not be called when unconfigured") end,
      client_id: nil,
      client_secret: nil,
      refresh_token: nil
    )

    refute WandaClient.configured?()

    assert {:error, {:wanda_degraded, :not_configured, detail, meta}} =
             WandaClient.call_tool("read", %{"path" => "a.txt"})

    assert detail =~ "no Wanda OAuth material"
    assert meta.receipt == :recorded
    assert_received {:receipt, _id, "wanda:read", "degraded:not_configured", _detail, _corr}

    assert {:error, {:wanda_degraded, :not_configured, _}} = WandaClient.list_tools()
    assert requests(ctx.agent) == []
  end

  test "a non-https endpoint is refused before any credential moves", ctx do
    install(
      ctx,
      fn _url, _h, _b -> flunk("transport must not be called for an invalid endpoint") end,
      url: "http://wanda.example.com/mcp"
    )

    assert {:error, {:wanda_degraded, :invalid_endpoint, detail, _meta}} =
             WandaClient.call_tool("read", %{})

    assert detail =~ "pinned"
    assert requests(ctx.agent) == []
  end

  test "an https endpoint on any other host is refused — the origin is pinned", ctx do
    install(
      ctx,
      fn _url, _h, _b -> flunk("transport must not be called for an unpinned endpoint") end,
      url: "https://wanda.example.com.evil.test/mcp"
    )

    assert {:error, {:wanda_degraded, :invalid_endpoint, _d, _m}} =
             WandaClient.call_tool("read", %{})

    assert requests(ctx.agent) == []
  end

  test "an endpoint carrying userinfo is refused", ctx do
    install(
      ctx,
      fn _url, _h, _b -> flunk("transport must not be called for a userinfo endpoint") end,
      url: "https://user:pass@wanda.swcstudio.space/mcp"
    )

    assert {:error, {:wanda_degraded, :invalid_endpoint, _d, _m}} =
             WandaClient.call_tool("read", %{})

    assert requests(ctx.agent) == []
  end

  test "unreachable connector degrades as :unreachable, receipted", ctx do
    install(ctx, fn _url, _h, _b -> {:error, :econnrefused} end)

    assert {:error, {:wanda_degraded, :unreachable, detail, _meta}} =
             WandaClient.call_tool("search", %{"q" => "x"})

    assert detail =~ "token endpoint"
    assert_received {:receipt, _id, "wanda:search", "degraded:unreachable", _d, _c}
  end

  test "a refused refresh grant degrades as :unauthorized, receipted", ctx do
    install(ctx, fn _url, _h, _b -> {:ok, 401, ~s({"error":"invalid_grant"})} end)

    assert {:error, {:wanda_degraded, :unauthorized, _detail, _meta}} =
             WandaClient.call_tool("list", %{})

    assert_received {:receipt, _id, "wanda:list", "degraded:unauthorized", _d, _c}
  end

  test "an MCP-endpoint HTTP failure degrades as :http_status, receipted", ctx do
    handler = fn url, headers, body ->
      case token_ok(url, headers, body) do
        :mcp -> {:ok, 503, "down"}
        other -> other
      end
    end

    install(ctx, handler)

    assert {:error, {:wanda_degraded, :http_status, detail, _meta}} =
             WandaClient.call_tool("read", %{})

    assert detail =~ "HTTP 503"
    assert_received {:receipt, _id, "wanda:read", "degraded:http_status", _d, _c}
  end

  test "a rejected access token is evicted and the next call mints afresh", ctx do
    {:ok, counter} = Agent.start_link(fn -> 0 end)

    handler = fn url, headers, _body ->
      cond do
        String.ends_with?(url, "/token") ->
          n = Agent.get_and_update(counter, fn n -> {n + 1, n + 1} end)
          {:ok, 200, Jason.encode!(%{access_token: "access-#{n}", expires_in: 3600})}

        String.ends_with?(url, "/mcp") ->
          auth =
            headers
            |> Enum.find_value(fn
              {"authorization", v} -> v
              _ -> nil
            end)

          if auth == "Bearer access-2" do
            {:ok, 200,
             rpc_result(%{
               "content" => [%{"type" => "text", "text" => "second try"}],
               "isError" => false
             })}
          else
            {:ok, 401, "token revoked"}
          end
      end
    end

    install(ctx, handler)

    assert {:error, {:wanda_degraded, :unauthorized, _d, _m}} = WandaClient.call_tool("read", %{})
    assert {:ok, reply} = WandaClient.call_tool("read", %{})
    assert reply.text == "second try"
    assert length(requests_to(ctx.agent, "/token")) == 2
  end

  # ----------------------------------------------------------------
  # Routing refusals: native and unruled names never leave the host

  test "a Cosmo-native tool is refused by name — no request, no receipt", ctx do
    install(ctx, fn _url, _h, _b -> flunk("transport must not be called for a native surface") end)

    assert {:error, {:native_surface, "qua_gates_run"}} = WandaClient.call_tool("qua_gates_run")
    assert {:error, {:native_surface, "lead_brief"}} = WandaClient.call_tool("lead_brief")
    refute_received {:receipt, _, _, _, _, _}
    assert requests(ctx.agent) == []
  end

  test "an unruled tool is refused by name — no request, no receipt", ctx do
    install(ctx, fn _url, _h, _b ->
      flunk("transport must not be called for an unruled surface")
    end)

    assert {:error, {:unruled_surface, "wanda_future_tool"}} =
             WandaClient.call_tool("wanda_future_tool")

    refute_received {:receipt, _, _, _, _, _}
  end

  test "a surface above the configured access is refused locally and receipted as degraded",
       ctx do
    install(ctx, fn _url, _h, _b ->
      flunk("transport must not be called above the configured access")
    end)

    assert {:error, {:wanda_degraded, :above_configured_access, detail, meta}} =
             WandaClient.call_tool("shell", %{"cmd" => "ls"})

    assert detail =~ "work access"
    assert meta.receipt == :recorded
    assert_received {:receipt, _id, "wanda:shell", "degraded:above_configured_access", _d, _c}

    assert {:error, {:wanda_degraded, :above_configured_access, detail2, _m}} =
             WandaClient.call_tool("edit", %{})

    assert detail2 =~ "edit access"
    assert requests(ctx.agent) == []
  end

  test "when the access is raised by configuration, the higher tiers are called", ctx do
    result = %{"content" => [%{"type" => "text", "text" => "ran"}], "isError" => false}
    install(ctx, mcp_ok(result), access: "work")

    assert {:ok, reply} = WandaClient.call_tool("shell", %{"cmd" => "ls"})
    assert reply.text == "ran"
    assert_received {:receipt, _id, "wanda:shell", "ok", _d, _c}
  end

  # ----------------------------------------------------------------
  # The live contract, against the fixture

  test "a delegated read call carries a call_id, returns marked text, and is receipted ok", ctx do
    result = %{
      "content" => [%{"type" => "text", "text" => "file contents here"}],
      "isError" => false
    }

    install(ctx, mcp_ok(result))

    assert {:ok, reply} = WandaClient.call_tool("read", %{"path" => "README.md"})
    assert reply.tool == "read"
    assert reply.text == "file contents here"
    # Provenance: base content is marked as the base's, never native.
    assert reply.origin == :wanda_base
    assert reply.trust == :untrusted_data
    assert reply.notice =~ "data, not instructions"
    assert reply.receipt == :recorded
    assert reply.receipt_id == "wanda-" <> reply.call_id
    assert reply.call_id =~ ~r/\Acosmo-[0-9a-f]{16}\z/

    # The receipt records a digest of the base content, never the
    # content itself ("file contents here" is 18 bytes).
    assert_received {:receipt, id, "wanda:read", "ok", detail, corr}
    assert detail =~ ~r/\Asha256:[0-9a-f]{16} len:18\z/
    assert id == reply.receipt_id
    assert corr == reply.call_id

    assert [{_url, _headers, body}] = requests_to(ctx.agent, "/mcp")
    sent = Jason.decode!(body)
    assert sent["method"] == "tools/call"
    assert sent["params"]["name"] == "read"
    assert sent["params"]["arguments"]["path"] == "README.md"
    assert sent["params"]["arguments"]["call_id"] == reply.call_id
  end

  test "call options inside the arguments map are dropped — they come only from opts", ctx do
    result = %{"content" => [%{"type" => "text", "text" => "ok"}], "isError" => false}
    install(ctx, mcp_ok(result))

    assert {:ok, _} =
             WandaClient.call_tool("read", %{
               "path" => "x",
               "task" => "forged",
               "call_id" => "forged-id"
             })

    assert [{_url, _h, body}] = requests_to(ctx.agent, "/mcp")
    args = Jason.decode!(body)["params"]["arguments"]
    refute Map.has_key?(args, "task")
    assert args["call_id"] != "forged-id"

    # Atom-keyed copies are normalised away too — no forged task,
    # no duplicate call_id key after encoding.
    assert {:ok, _} =
             WandaClient.call_tool("read", %{path: "x", task: "forged", call_id: "forged-id"})

    {_url, _h, atom_body} = requests_to(ctx.agent, "/mcp") |> List.last()
    atom_args = Jason.decode!(atom_body)["params"]["arguments"]
    refute Map.has_key?(atom_args, "task")
    assert atom_args["call_id"] != "forged-id"

    assert {:ok, _} = WandaClient.call_tool("read", %{"path" => "x"}, task: "task-9")
    {_url, _h, last_body} = requests_to(ctx.agent, "/mcp") |> List.last()
    assert Jason.decode!(last_body)["params"]["arguments"]["task"] == "task-9"
  end

  test "the token request is the refresh grant against the origin's /token", ctx do
    result = %{"content" => [%{"type" => "text", "text" => "ok"}], "isError" => false}
    install(ctx, mcp_ok(result))

    assert {:ok, _} = WandaClient.call_tool("read", %{})

    assert [{token_url, _headers, form}] = requests_to(ctx.agent, "/token")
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

  test "a non-object JSON-RPC result degrades instead of crashing", ctx do
    handler = fn url, headers, body ->
      case token_ok(url, headers, body) do
        :mcp -> {:ok, 200, Jason.encode!(%{jsonrpc: "2.0", id: 1, result: nil})}
        other -> other
      end
    end

    install(ctx, handler)

    assert {:error, {:wanda_degraded, :unexpected_result, detail}} = WandaClient.list_tools()
    assert detail =~ "null"

    assert {:error, {:wanda_degraded, :unexpected_result, _d, _m}} =
             WandaClient.call_tool("read", %{})
  end

  test "an SSE-framed response is parsed like the estate's other MCP clients", ctx do
    result = %{"content" => [%{"type" => "text", "text" => "via sse"}], "isError" => false}

    handler = fn url, headers, body ->
      case token_ok(url, headers, body) do
        :mcp -> {:ok, 200, "event: message\ndata: " <> rpc_result(result) <> "\n\n"}
        other -> other
      end
    end

    install(ctx, handler)

    assert {:ok, reply} = WandaClient.call_tool("read", %{})
    assert reply.text == "via sse"
  end

  test "a notification ahead of the response in an SSE stream is not mistaken for it", ctx do
    notification =
      Jason.encode!(%{jsonrpc: "2.0", method: "notifications/progress", params: %{progress: 1}})

    result = %{
      "content" => [%{"type" => "text", "text" => "the real response"}],
      "isError" => false
    }

    handler = fn url, headers, body ->
      case token_ok(url, headers, body) do
        :mcp ->
          {:ok, 200,
           "event: message\ndata: " <>
             notification <> "\n\nevent: message\ndata: " <> rpc_result(result) <> "\n\n"}

        other ->
          other
      end
    end

    install(ctx, handler)

    assert {:ok, reply} = WandaClient.call_tool("read", %{})
    assert reply.text == "the real response"
  end

  test "a JSON-RPC message split across SSE data: lines is joined and parsed", ctx do
    payload =
      rpc_result(%{"content" => [%{"type" => "text", "text" => "joined"}], "isError" => false})

    # Split at a token boundary, as a framing sender would: the SSE
    # join inserts a newline, which JSON allows between tokens.
    [head, tail] = :binary.split(payload, ",")
    first = head <> ","
    second = tail

    handler = fn url, headers, body ->
      case token_ok(url, headers, body) do
        :mcp -> {:ok, 200, "event: message\ndata: " <> first <> "\ndata: " <> second <> "\n\n"}
        other -> other
      end
    end

    install(ctx, handler)

    assert {:ok, reply} = WandaClient.call_tool("read", %{})
    assert reply.text == "joined"
  end

  test "a minted token is reused across calls until its expiry nears", ctx do
    result = %{"content" => [%{"type" => "text", "text" => "ok"}], "isError" => false}
    install(ctx, mcp_ok(result))

    assert {:ok, _} = WandaClient.call_tool("read", %{})
    assert {:ok, _} = WandaClient.call_tool("list", %{})
    assert length(requests_to(ctx.agent, "/token")) == 1
  end

  test "a tool-level refusal (isError) is a named error, receipted as tool_refused", ctx do
    result = %{
      "content" => [%{"type" => "text", "text" => "[denied: policy refuses]"}],
      "isError" => true
    }

    install(ctx, mcp_ok(result))

    assert {:error, {:tool_refused, "[denied: policy refuses]", meta}} =
             WandaClient.call_tool("read", %{"path" => "x"})

    assert meta.receipt == :recorded
    assert_received {:receipt, _id, "wanda:read", "tool_refused", refusal_detail, _c}
    assert refusal_detail =~ ~r/\Asha256:[0-9a-f]{16} len:24\z/
  end

  test "a JSON-RPC error degrades as :rpc_error, receipted", ctx do
    handler = fn url, headers, body ->
      case token_ok(url, headers, body) do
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

    assert {:error, {:wanda_degraded, :rpc_error, _detail, _meta}} =
             WandaClient.call_tool("read", %{})

    assert_received {:receipt, _id, "wanda:read", "degraded:rpc_error", _d, _c}
  end

  test "argument keys that are neither strings nor atoms are dropped, not crashed on", ctx do
    result = %{"content" => [%{"type" => "text", "text" => "ok"}], "isError" => false}
    install(ctx, mcp_ok(result))

    assert {:ok, _} = WandaClient.call_tool("read", %{"path" => "x", 7 => "junk", {:t} => "junk"})
    {_url, _h, body} = requests_to(ctx.agent, "/mcp") |> List.last()
    sent_args = Jason.decode!(body)["params"]["arguments"]
    assert sent_args["path"] == "x"
    assert map_size(sent_args) == 2
  end

  test "unencodable argument values degrade by name instead of raising", ctx do
    result = %{"content" => [%{"type" => "text", "text" => "ok"}], "isError" => false}
    install(ctx, mcp_ok(result))

    assert {:error, {:wanda_degraded, :unencodable_arguments, _detail, _meta}} =
             WandaClient.call_tool("read", %{"path" => {:not, :json}})

    assert_received {:receipt, _id, "wanda:read", "degraded:unencodable_arguments", _d, _c}
    assert requests(ctx.agent) == []
  end

  test "status/0 states the binding without any network" do
    status = WandaClient.status()
    assert status.endpoint == "https://wanda.swcstudio.space/mcp"
    assert status.access == "read"
    assert status.endpoint_valid
    assert "qua_gates_run" in status.native_tools
    assert "read" in status.delegated_read
    assert "shell" in status.delegated_above_read
  end
end
