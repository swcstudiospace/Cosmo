defmodule CosmoHost.ToolPacksTest do
  use ExUnit.Case, async: false

  alias CosmoHost.KeptTools
  alias CosmoHost.ToolPacks
  alias CosmoHost.ToolPacks.FixtureTools

  setup do
    :ok = ToolPacks.reset()
    on_exit(fn -> ToolPacks.reset() end)
    :ok
  end

  defp run_error(tool, args) do
    assert {:error, envelope} = KeptTools.run(tool, args)
    envelope["error"]
  end

  defp load_error(app, task_id, extra \\ %{}) do
    run_error(
      "app_tools_load",
      Map.merge(%{"app" => app, "task_id" => task_id, "approved" => true}, extra)
    )
  end

  defp load_pack(app, task_id, extra \\ %{}) do
    KeptTools.run(
      "app_tools_load",
      Map.merge(%{"app" => app, "task_id" => task_id, "approved" => true}, extra)
    )
  end

  defp register_five_pack(app) do
    tools =
      for i <- 1..5 do
        %{"name" => "#{app}_tool_#{i}", "handler" => {FixtureTools, :ping}}
      end

    ToolPacks.register_pack(%{"app" => app, "backend" => "fixture", "tools" => tools})
  end

  test "app_tools_load is on the roster, exactly +1, and approval-required" do
    assert "app_tools_load" in KeptTools.tools()
    assert "app_tools_load" in KeptTools.approval_required_tools()

    assert run_error("app_tools_load", %{"app" => "fixture_echo", "task_id" => "t-1"}) =~
             "approval_required"

    # Nothing was mounted by the refused call.
    assert ToolPacks.live_tools() == 0
  end

  test "mounting a fixture pack makes its tools callable through the served surface; unmount restores the roster exactly" do
    before = KeptTools.served_tools()

    assert {:ok, envelope} = load_pack("fixture_echo", "ticket-1")
    assert envelope["result"]["tools"] == ["fixture_echo_add", "fixture_echo_ping"]
    assert envelope["result"]["live_tools"] == 2
    assert KeptTools.served_tools() == before ++ ["fixture_echo_add", "fixture_echo_ping"]

    assert {:ok, call} = KeptTools.run("fixture_echo_ping", %{"message" => "hello"})
    assert call["result"]["pong"] == "hello"

    assert {:ok, call} = KeptTools.run("fixture_echo_add", %{"a" => 19, "b" => 23})
    assert call["result"]["sum"] == 42

    assert {:ok, _} = load_pack("fixture_echo", "ticket-1", %{"unload" => true})
    assert KeptTools.served_tools() == before
    assert {:error, why} = KeptTools.run("fixture_echo_ping", %{"message" => "hello"})
    assert why =~ "archived"
  end

  test "mounting is per ticket: a second ticket adds a record without double-counting live tools" do
    assert {:ok, _} = load_pack("fixture_echo", "ticket-1")
    assert {:ok, envelope} = load_pack("fixture_echo", "ticket-2")
    assert envelope["result"]["live_tools"] == 2
    assert length(envelope["result"]["loaded"]) == 2
  end

  test "the 20-live-tool ceiling is enforced, not silently exceeded" do
    for app <- ~w(ceil_a ceil_b ceil_c ceil_d) do
      assert {:ok, _} = register_five_pack(app)
      assert {:ok, _} = load_pack(app, "ticket-ceil")
    end

    assert ToolPacks.live_tools() == 20
    assert load_error("fixture_echo", "ticket-ceil") =~ "ceiling"
    assert ToolPacks.live_tools() == 20
  end

  test "a pack with more than five tools is refused at registration" do
    tools = for i <- 1..6, do: %{"name" => "big_tool_#{i}", "handler" => {FixtureTools, :ping}}

    assert {:error, why} =
             ToolPacks.register_pack(%{
               "app" => "big_pack",
               "backend" => "fixture",
               "tools" => tools
             })

    assert why =~ "pack_too_large"
  end

  test "a dead-backend pack is not mounted as if live" do
    for app <- ~w(desklanes kanbanos clippyos) do
      assert load_error(app, "ticket-1") =~ "backend_dead"
    end

    assert ToolPacks.live_tools() == 0
    assert ToolPacks.mounted_tool_names() == []
  end

  test "an unknown pack is a structured not_found, and missing args are refused" do
    assert load_error("no_such_pack", "ticket-1") =~ "not_found"
    assert run_error("app_tools_load", %{"approved" => true, "task_id" => "t"}) =~ "invalid_args"
  end

  test "the historical packs are registered with their YAML tool names and dead backends" do
    packs = Map.new(ToolPacks.packs(), &{&1["app"], &1})
    assert packs["desklanes"]["backend"] == "dead"
    assert length(packs["desklanes"]["tools"]) == 5
    assert packs["kanbanos"]["backend"] == "dead"
    assert length(packs["kanbanos"]["tools"]) == 5
    assert packs["clippyos"]["backend"] == "dead"
    assert length(packs["clippyos"]["tools"]) == 4
    assert "kanbanos_supabase_query" in packs["kanbanos"]["tools"]
  end

  test "unload is ticket-scoped: the pack stays mounted while another ticket holds it" do
    assert {:ok, _} = load_pack("fixture_echo", "ticket-1")
    assert {:ok, _} = load_pack("fixture_echo", "ticket-2")
    assert {:ok, _} = load_pack("fixture_echo", "ticket-1", %{"unload" => true})
    assert ToolPacks.mounted?("fixture_echo_ping")
    assert {:ok, _} = load_pack("fixture_echo", "ticket-2", %{"unload" => true})
    refute ToolPacks.mounted?("fixture_echo_ping")
  end

  test "registration refuses a roster-colliding name and a missing handler" do
    assert {:error, why} =
             ToolPacks.register_pack(%{
               "app" => "collide_pack",
               "backend" => "fixture",
               "tools" => [%{"name" => "skill_read", "handler" => {FixtureTools, :ping}}]
             })

    assert why =~ "static kept roster"

    assert {:error, why} =
             ToolPacks.register_pack(%{
               "app" => "handlerless_pack",
               "backend" => "fixture",
               "tools" => [%{"name" => "handlerless_tool"}]
             })

    assert why =~ "handler"
  end

  test "a mounted pack tool with bad args returns a structured error, not a crash" do
    assert {:ok, _} = load_pack("fixture_echo", "ticket-1")
    assert run_error("fixture_echo_add", %{"a" => "nope"}) =~ "invalid_args"
  end
end
