defmodule CosmoHost.Agent.BuiltinToolsTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Agent.Tools.Builtin

  @ctx %{session_id: "agt-0000000000000000", turn: 1, principal: "operator"}

  test "every tool has the contract shape and only reads run unasked" do
    tools = Builtin.tools()
    assert "skill_read" in Enum.map(tools, & &1.name)

    for tool <- tools do
      assert %{
               name: name,
               class: class,
               decision: decision,
               interruptible: interruptible,
               ends_turn: ends_turn,
               required: required,
               description: description,
               schema: %{},
               timeout_ms: timeout_ms,
               run: run
             } = tool

      assert is_binary(name) and is_binary(description)
      assert class in ["read", "write", "execute", "external"]

      sensitive =
        ~w(qua_secret_scan lead_doctor ult_session_get ult_sessions_list ult_status lead_roster_status durable_status lead_brief ult_ship_assess lead_receipt_check web_fetch web_extract web_search agentos_fs_list agentos_fs_read agentos_fs_stat actor_state_get actor_state_list skill_view harness_get harness_list)

      assert decision == if(class == "read" and name not in sensitive, do: "allow", else: "ask")
      assert is_boolean(interruptible) and is_boolean(ends_turn)
      assert Enum.all?(required, &is_binary/1)
      assert is_integer(timeout_ms) and timeout_ms > 0
      assert is_function(run, 2)
    end
  end

  test "an asked call carries its approval and the model cannot supply one" do
    for name <- ~w(agentos_fs_write agentos_fs_move agentos_fs_remove agentos_exec) do
      tool = Enum.find(Builtin.tools(), &(&1.name == name))
      assert tool.decision == "ask"
      refute Map.has_key?(tool.schema["properties"], "approved")
    end

    exec = Enum.find(Builtin.tools(), &(&1.name == "agentos_exec"))
    # With no side machine configured it fails downstream, past the approval gate.
    assert {:error, why} = exec.run.(%{"command" => "true"}, @ctx)
    refute why =~ "approval_required"

    assert {:error, _} = exec.run.(%{"command" => "true"}, %{@ctx | principal: "model"})
  end

  test "non-operator and non-primary sensitive calls are refused" do
    skill_read = Enum.find(Builtin.tools(), &(&1.name == "skill_read"))

    assert {:error, _} =
             skill_read.run.(%{"id" => "commands/audit"}, %{@ctx | principal: "model"})

    lead = Enum.find(Builtin.tools(), &(&1.name == "lead_doctor"))
    assert {:error, _} = lead.run.(%{}, Map.put(@ctx, :kind, "child"))
  end

  test "composites of sensitive reads are as sensitive as what they read" do
    for name <- ["lead_brief", "ult_ship_assess"] do
      tool = Enum.find(Builtin.tools(), &(&1.name == name))
      assert tool.decision == "ask"
      assert {:error, why} = tool.run.(%{}, Map.put(@ctx, :kind, "child"))
      assert why =~ "primary_only"
    end
  end

  test "object arguments may contain lists and nested maps" do
    forge = Enum.find(Builtin.tools(), &(&1.name == "forge_run"))

    args = %{"spec" => %{"answers" => ["a", "b"], "nested" => %{"k" => [1, 2]}}, "files" => %{}}
    # Well-formed shape passes type checking and fails only downstream.
    assert {:error, msg} = forge.run.(args, @ctx)
    refute msg =~ "must be of type object"
  end

  test "skill_read returns the carried skill as a string" do
    skill_read = Enum.find(Builtin.tools(), &(&1.name == "skill_read"))

    assert {:ok, out} = skill_read.run.(%{"id" => "commands/audit"}, @ctx)
    assert %{"id" => "commands/audit", "sha256_verified" => true} = Jason.decode!(out)
    assert {:error, _} = skill_read.run.(%{}, @ctx)
  end
end
