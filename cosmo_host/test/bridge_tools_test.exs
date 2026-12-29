defmodule CosmoHost.BridgeToolsTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent.Tools
  alias CosmoHost.Agent.Tools.Bridge
  alias CosmoHost.{KeptTools, ToolCatalogue}

  @primary %{principal: "operator", kind: "primary", session_id: "s1", turn: 1}

  defp tool(name), do: Enum.find(Bridge.tools(), &(&1.name == name))

  defp run(name, args, context \\ @primary), do: tool(name).run.(args, context)

  test "every served tool is in the agent's list, callable through the bridge, or excluded" do
    direct = Enum.map(Tools.default(), & &1.name)
    missing = KeptTools.tools() -- (direct ++ Bridge.callable() ++ Bridge.excluded())

    assert missing == []
    assert Bridge.callable() -- direct == Bridge.callable()
    assert ToolCatalogue.names() -- KeptTools.tools() == []
  end

  test "catalogue entries are well formed" do
    types = ~w(string integer number boolean array object)

    for name <- ToolCatalogue.names() do
      entry = ToolCatalogue.entry(name)
      assert is_binary(entry.description) and entry.description != ""
      assert entry.required -- Map.keys(entry.properties) == [], name
      refute Map.has_key?(entry.properties, "approved"), name
      refute Map.has_key?(entry.properties, "correlation"), name

      for {_key, property} <- entry.properties do
        assert property["type"] in types and is_binary(property["description"]), name
      end
    end
  end

  test "the default tools are valid and tool_call always asks" do
    assert {:ok, _} = Tools.validate(Tools.default())
    assert %{decision: "ask", class: "external"} = tool("tool_call")
    assert %{decision: "allow", class: "read"} = tool("tool_search")
  end

  test "search and describe find a tool that is not loaded" do
    {:ok, json} = run("tool_search", %{"queries" => ["vercel deployments"]})
    [%{"tools" => found}] = Jason.decode!(json)
    assert "web_vercel_deployments" in Enum.map(found, & &1["name"])

    {:ok, json} = run("tool_describe", %{"names" => ["ast_grep", "tool_call"]})
    described = Jason.decode!(json)
    assert described["ast_grep"]["properties"]
    assert described[~s("tool_call")] =~ "not a tool"

    assert {:error, _} = run("tool_search", %{"queries" => []})
  end

  test "the bridge serves the operator's primary session only" do
    call = %{"name" => "book_status", "arguments" => %{}}

    for {name, args} <- [
          {"tool_search", %{"queries" => ["vercel"]}},
          {"tool_describe", %{"names" => ["ast_grep"]}}
        ] do
      assert {:error, _} = run(name, args, %{@primary | principal: "scoped"})
      assert {:error, _} = run(name, args, %{@primary | kind: "subagent"})
    end

    assert {:error, "tool_call: operator_only"} =
             run("tool_call", call, %{@primary | principal: "scoped"})

    assert {:error, "tool_call: primary_only"} =
             run("tool_call", call, %{@primary | kind: "subagent"})

    assert {:ok, _} = run("tool_call", call)
  end

  test "arguments keep their catalogued types, and the host names the claimant" do
    call = %{"name" => "lead_ownership_resolve", "arguments" => %{"paths" => "a"}}
    assert {:error, message} = run("tool_call", call)
    assert message =~ "must be of type array"

    {:ok, json} =
      run("tool_describe", %{"names" => ["substrate_graph_claim", "lead_graph_state"]})

    described = Jason.decode!(json)
    refute described["substrate_graph_claim"]["properties"]["session_id"]
    refute "session_id" in described["substrate_graph_claim"]["required"]
    refute described["lead_graph_state"]["properties"]["surface"]
  end

  test "who acted is not the model's to say" do
    {:ok, json} = run("tool_describe", %{"names" => ["store_candidate_add"]})
    refute Jason.decode!(json)["store_candidate_add"]["properties"]["actor"]

    call = %{"name" => "store_candidate_add", "arguments" => %{"actor" => "human:operator"}}
    assert {:error, message} = run("tool_call", call)
    assert message =~ "unknown arguments"
  end

  test "tool_call refuses hidden flags, unlisted tools and approval records" do
    for name <- ["qua_receipt_approve", "shell_exec", "tool_call", "nope"] do
      assert {:error, "tool_call: no such tool" <> _} = run("tool_call", %{"name" => name})
    end

    for hidden <- ["approved", "correlation"] do
      call = %{"name" => "book_status", "arguments" => %{hidden => true}}
      assert {:error, message} = run("tool_call", call)
      assert message =~ "unknown arguments"
    end
  end
end
