defmodule CosmoHost.WandaClient.DelegationTest do
  use ExUnit.Case, async: true

  alias CosmoHost.KeptTools
  alias CosmoHost.WandaClient.Delegation

  test "every Cosmo-native served tool routes native — never delegated" do
    assert Delegation.native_tools() == KeptTools.tools()

    for tool <- KeptTools.tools() do
      assert Delegation.route(tool) == :native,
             "#{tool} must stay native under the D3 split-by-surface map"
    end
  end

  test "the fourteen read tools are among the native set" do
    for tool <- ~w(qua_gates_run qua_secret_scan qua_supply_chain_check
                   lead_brief lead_doctor lead_roster_status lead_receipt_check
                   ult_status ult_ship_assess ult_sessions_list ult_session_get
                   omega_capacity durable_status cron_jobs_list) do
      assert tool in Delegation.native_tools()
      assert Delegation.route(tool) == :native
    end
  end

  test "Wanda read surfaces delegate at read access" do
    for tool <- ~w(read list search wanda_status wanda_tasks) do
      assert Delegation.route(tool) == {:delegated, :read}
      assert Delegation.delegated?(tool)
    end
  end

  test "Wanda surfaces above read are mapped in the connector's own tiers" do
    for tool <- ~w(edit write wanda_task_take wanda_task_report) do
      assert Delegation.route(tool) == {:delegated, :edit}
      assert Delegation.delegated?(tool)
    end

    for tool <- ~w(shell job_start job_poll job_wait job_kill) do
      assert Delegation.route(tool) == {:delegated, :work}
      assert Delegation.delegated?(tool)
    end

    assert Enum.sort(Delegation.delegated_above_read()) ==
             Enum.sort(~w(edit write shell job_start job_poll job_wait job_kill
                          wanda_task_take wanda_task_report))
  end

  test "unruled names are never delegated (they stay host-native by default)" do
    assert Delegation.route("teleport") == :unruled
    assert Delegation.route("wanda_future_tool") == :unruled
    refute Delegation.delegated?("teleport")
  end

  test "non-string names are unruled, not crashes" do
    assert Delegation.route(:read) == :unruled
    assert Delegation.route(nil) == :unruled
    assert Delegation.route(42) == :unruled
  end
end
