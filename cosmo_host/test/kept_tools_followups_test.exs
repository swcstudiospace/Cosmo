defmodule CosmoHost.KeptToolsFollowupsTest do
  @moduledoc "The capacity, timer and supply-chain reads report what is there."
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Graph, Journal, Scheduler}
  alias CosmoHost.KeptTools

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

  # Integration check against the real tree: gated on cargo being
  # reachable the way cargo_env/0 reaches it (PATH or ~/.cargo/bin),
  # so a cargo-less or HOME-less environment skips it instead of
  # failing regardless of code correctness.
  test "the supply-chain check reads every crate in the tree" do
    home_cargo =
      case System.get_env("HOME") do
        nil -> nil
        home -> Path.join([home, ".cargo", "bin", "cargo"])
      end

    cargo_available? =
      System.find_executable("cargo") != nil or
        (home_cargo != nil and File.exists?(home_cargo))

    if cargo_available? do
      assert {:ok, %{"result" => %{"verdict" => "ok", "cargo_lock" => true, "unpinned" => []}}} =
               KeptTools.run("qua_supply_chain_check")
    end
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
