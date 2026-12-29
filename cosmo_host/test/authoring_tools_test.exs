defmodule CosmoHost.AuthoringToolsTest do
  use ExUnit.Case, async: false

  alias CosmoHost.KeptTools

  @writes ~w(skill_manage manage_skill harness_upsert harness_delete harness_refine
             harness_rollback)

  setup do
    dir = Path.join(System.tmp_dir!(), "cosmo-authoring-#{System.unique_integer([:positive])}")
    keys = [:managed_skills_dir, :harness_state_dir]
    previous = Map.new(keys, &{&1, Application.get_env(:cosmo_host, &1)})
    Application.put_env(:cosmo_host, :managed_skills_dir, Path.join(dir, "skills"))
    Application.put_env(:cosmo_host, :harness_state_dir, Path.join(dir, "harness"))

    on_exit(fn ->
      Enum.each(previous, fn
        {key, nil} -> Application.delete_env(:cosmo_host, key)
        {key, value} -> Application.put_env(:cosmo_host, key, value)
      end)

      File.rm_rf!(dir)
    end)

    %{dir: dir}
  end

  defp run!(tool, args) do
    assert {:ok, %{"result" => result}} = KeptTools.run(tool, args)
    result
  end

  defp refused(tool, args) do
    assert {:error, %{"error" => error}} = KeptTools.run(tool, args)
    error
  end

  defp approved(args), do: Map.merge(%{"correlation" => "agent:test", "approved" => true}, args)

  defp entry(extra \\ %{}),
    do: Map.merge(%{"kind" => "memory", "id" => "m1", "title" => "T", "body" => "B"}, extra)

  test "every write needs approval and changes nothing without it", %{dir: dir} do
    for tool <- @writes do
      assert tool in KeptTools.approval_required_tools()
      assert refused(tool, entry(%{"action" => "create", "name" => "x"})) =~ "approval_required"
    end

    refute File.exists?(dir)
  end

  test "a skill is created, patched, viewed and deleted" do
    skill = %{
      "action" => "create",
      "name" => "deploy-notes",
      "description" => "How to deploy",
      "content" => "run it\nthen check it"
    }

    assert run!("skill_manage", approved(skill))["action"] == "created"
    assert refused("skill_manage", approved(skill)) =~ "already exists"

    patch = %{
      "action" => "patch",
      "name" => "deploy-notes",
      "old_string" => "check",
      "new_string" => "verify"
    }

    assert run!("skill_manage", approved(patch))["action"] == "patched"
    assert refused("skill_manage", approved(%{patch | "old_string" => "it"})) =~ "more than once"
    assert refused("skill_manage", approved(%{patch | "old_string" => "gone"})) =~ "not appear"

    assert run!("skill_view", %{"name" => "deploy-notes"})["content"] == "run it\nthen verify it"
    assert [%{"name" => "deploy-notes"}] = run!("skill_view", %{})["skills"]

    delete = approved(%{"action" => "delete", "name" => "deploy-notes"})
    assert run!("manage_skill", delete)["action"] == "deleted"
    assert run!("skill_view", %{})["skills"] == []
  end

  test "a skill cannot take a carried name or leave its folder", %{dir: dir} do
    {:ok, [%{"name" => carried} | _]} = CosmoHost.Skills.list()
    base = %{"action" => "create", "description" => "d", "content" => "c", "approved" => true}

    assert refused("skill_manage", Map.put(base, "name", carried)) =~ "carried skill"

    for name <- ["../escape", "a/b", "Upper", ""] do
      assert refused("manage_skill", Map.put(base, "name", name)) =~ "name must be"
    end

    outside = Path.join(dir, "outside")
    File.mkdir_p!(outside)
    File.mkdir_p!(Path.join(dir, "skills"))
    File.ln_s!(outside, Path.join([dir, "skills", "linked"]))

    assert refused("skill_manage", Map.put(base, "name", "linked")) =~ "is a link"
    assert File.ls!(outside) == []
  end

  test "local entries belong to their session and global ones are shared" do
    mine = entry(%{"correlation" => "agent:one"})
    run!("harness_upsert", approved(mine))

    read = %{"kind" => "memory", "id" => "m1", "correlation" => "agent:one"}
    assert run!("harness_get", read)["entry"]["body"] == "B"
    assert refused("harness_get", %{read | "correlation" => "agent:two"}) =~ "no memory entry"

    run!("harness_upsert", approved(entry(%{"global_" => true, "correlation" => "agent:one"})))
    shared = %{"global_" => true, "correlation" => "agent:two"}
    assert [%{"id" => "m1"}] = run!("harness_list", shared)["entries"]

    assert refused("harness_list", %{"global_" => "yes"}) =~ "true or false"
    assert refused("harness_upsert", approved(entry(%{"kind" => "system"}))) =~ "kind must be"
  end

  test "refine applies only proposals the trajectory backs, and rollback undoes it" do
    run!("harness_upsert", approved(entry()))
    mine = %{"correlation" => "agent:test"}

    refine =
      approved(%{
        "trigger" => "end of task",
        "trajectory" => [%{"role" => "tool", "text" => "tests failed on port 4000"}],
        "proposals" => [
          entry(%{"body" => "use another port", "evidence" => ["port 4000"]}),
          entry(%{"id" => "m2", "evidence" => ["never said"]}),
          entry(%{"id" => "m3"})
        ]
      })

    result = run!("harness_refine", refine)
    assert [%{"id" => "m1", "body" => "use another port"}] = result["applied"]
    assert Enum.map(result["rejected"], & &1["id"]) == ["m2", "m3"]

    assert run!("harness_rollback", approved(%{}))["restored"]
    assert [%{"id" => "m1", "body" => "B"}] = run!("harness_list", mine)["entries"]
    refute run!("harness_rollback", approved(%{}))["restored"]

    assert run!("harness_delete", approved(%{"kind" => "memory", "id" => "m1"}))["deleted"]
    assert run!("harness_list", mine)["entries"] == []
  end

  test "a local store needs a session, and a bad address is refused" do
    assert refused("harness_list", %{}) =~ "correlation is required"
    assert refused("harness_upsert", approved(entry(%{"correlation" => ""}))) =~ "correlation"
    assert refused("harness_get", %{"kind" => %{}, "id" => "x"}) =~ "kind must be"
    assert refused("harness_delete", approved(%{"kind" => "memory", "id" => []})) =~ "id must be"
    long = entry(%{"tags" => [String.duplicate("t", 201)]})
    assert refused("harness_upsert", approved(long)) =~ "tags"

    for tool <- ~w(skill_view harness_get harness_list) do
      assert tool in KeptTools.sensitive_tools()
    end
  end

  test "stored files are private and a planted temporary link is left alone", %{dir: dir} do
    File.mkdir_p!(Path.join(dir, "harness"))
    target = Path.join(dir, "target")
    File.write!(target, "keep")
    File.ln_s!(target, Path.join([dir, "harness", "global.json.tmp"]))

    run!("harness_upsert", approved(entry(%{"global_" => true})))

    assert File.read!(target) == "keep"

    assert File.stat!(Path.join([dir, "harness", "global.json"])).mode |> Bitwise.band(0o777) ==
             0o600
  end

  test "a store with broken snapshots is refused, not crashed on", %{dir: dir} do
    File.mkdir_p!(Path.join(dir, "harness"))
    path = Path.join([dir, "harness", "global.json"])
    File.write!(path, ~s({"entries":{},"snapshots":{"a":1}}))

    assert refused("harness_rollback", approved(%{"global_" => true})) =~ "unreadable"
  end

  test "an unreadable store is never overwritten", %{dir: dir} do
    File.mkdir_p!(Path.join(dir, "harness"))
    path = Path.join([dir, "harness", "global.json"])
    File.write!(path, "not json")

    assert refused("harness_upsert", approved(entry(%{"global_" => true}))) =~ "unreadable"
    assert File.read!(path) == "not json"
  end
end
