defmodule CosmoHost.KeptToolsFollowupsTest do
  @moduledoc "The capacity, timer and supply-chain reads report what is there."
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Graph, Journal, Scheduler}
  alias CosmoHost.KeptTools

  # An unreadable password file makes every ledger query fail with a tuple.
  defp break_ledger do
    previous = Application.get_env(:cosmo_host, CosmoHost.Continuum.Ledger)

    Application.put_env(:cosmo_host, CosmoHost.Continuum.Ledger,
      enabled: true,
      password_path: "/nonexistent/cosmo-ledger-password"
    )

    on_exit(fn -> Application.put_env(:cosmo_host, CosmoHost.Continuum.Ledger, previous) end)
  end

  test "the health reads report a failing ledger instead of crashing" do
    break_ledger()

    assert {:ok, %{"result" => %{"continuum" => %{"error" => error}}}} =
             KeptTools.run("lead_roster_status")

    assert is_binary(error)

    assert {:ok, %{"result" => %{"legs" => legs}}} = KeptTools.run("lead_doctor")

    assert %{"status" => "ok", "result" => %{"reachable" => false}} =
             Enum.find(legs, &(&1["leg"] == "ledger"))
  end

  test "a crashing leg is reported and the other legs still answer" do
    legs = [{"boom", fn -> raise "leg down" end}, {"fine", fn -> 1 end}]

    assert [%{"status" => "error"}, %{"status" => "ok", "result" => 1}] =
             KeptTools.run_legs(legs, 5_000)
  end

  test "git dependencies without a rev and * versions are unpinned; path crates are not" do
    registry = "registry+https://github.com/rust-lang/crates.io-index"

    dependencies = [
      %{"name" => "kernel", "source" => nil, "req" => "*"},
      %{"name" => "bounded", "source" => registry, "req" => "^1"},
      %{"name" => "any", "source" => registry, "req" => "*"},
      %{
        "name" => "moving",
        "source" => "git+https://example.invalid/m?branch=main",
        "req" => "*"
      },
      %{"name" => "fixed", "source" => "git+https://example.invalid/f?rev=0123abc", "req" => "*"}
    ]

    metadata = %{"packages" => [%{"name" => "host", "dependencies" => dependencies}]}

    assert KeptTools.unpinned_deps(metadata) == [
             "host: any accepts any version (*)",
             "host: moving is a git dependency without a rev"
           ]
  end

  test "the supply-chain check reads every crate in the tree" do
    assert {:ok, %{"result" => %{"verdict" => "ok", "cargo_lock" => true, "unpinned" => []}}} =
             KeptTools.run("qua_supply_chain_check")
  end

  @tag :tmp_dir
  test "a crate without a Cargo.lock needs review", %{tmp_dir: root} do
    previous = Application.fetch_env(:cosmo_host, :app_root)
    Application.put_env(:cosmo_host, :app_root, root)

    on_exit(fn ->
      case previous do
        {:ok, old} -> Application.put_env(:cosmo_host, :app_root, old)
        :error -> Application.delete_env(:cosmo_host, :app_root)
      end
    end)

    assert {:ok, %{"result" => %{"verdict" => "review", "unpinned" => unpinned}}} =
             KeptTools.run("qua_supply_chain_check")

    assert "cosmo_kernel: Cargo.lock missing" in unpinned
  end

  test "omega_capacity selects the first allowlisted plan" do
    previous = Application.fetch_env(:cosmo_host, :capacity_plans)
    Application.put_env(:cosmo_host, :capacity_plans, zai: false, muse: true, cursor: true)

    on_exit(fn ->
      case previous do
        {:ok, plans} -> Application.put_env(:cosmo_host, :capacity_plans, plans)
        :error -> Application.delete_env(:cosmo_host, :capacity_plans)
      end
    end)

    assert {:ok, %{"result" => %{"selected" => "muse", "select_error" => nil}}} =
             KeptTools.run("omega_capacity")
  end

  test "cron_jobs_list names agent schedules without their prompts" do
    {:ok, session} = Agent.open_session(tools: [], journal: Journal.Memory, graph: Graph.Memory)
    at = DateTime.add(DateTime.utc_now(), 3600)
    {:ok, %{"id" => schedule}} = Scheduler.add(session, {:at, at}, "private prompt text")
    on_exit(fn -> Scheduler.remove(schedule) end)

    {:ok, report} = KeptTools.run("cron_jobs_list")

    assert Enum.any?(report["result"]["jobs"], &(&1["name"] == "agent-schedule " <> schedule))
    refute inspect(report) =~ "private prompt text"
  end
end
