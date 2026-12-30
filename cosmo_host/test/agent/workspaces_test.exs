defmodule CosmoHost.Agent.WorkspacesTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.Graph
  alias CosmoHost.Agent.Journal
  alias CosmoHost.Agent.Provider.Scripted
  alias CosmoHost.Agent.Shown
  alias CosmoHost.Agent.Workspace
  alias CosmoHost.Agent.Workspaces

  setup do
    base = Path.join(System.tmp_dir!(), "cosmo-workspaces-#{System.unique_integer([:positive])}")
    one = Path.join(base, "one")
    two = Path.join(base, "two")
    File.mkdir_p!(one)
    File.mkdir_p!(two)
    File.write!(Path.join(one, "a.txt"), "one\n")
    File.write!(Path.join(two, "b.txt"), "two\n")

    previous = Application.fetch_env(:cosmo_host, :agent_workspaces)
    legacy = Application.fetch_env(:cosmo_host, :agent_workspace)
    Application.put_env(:cosmo_host, :agent_workspaces, [one, two])
    Application.delete_env(:cosmo_host, :agent_workspace)

    on_exit(fn ->
      restore(:agent_workspaces, previous)
      restore(:agent_workspace, legacy)
      File.rm_rf!(base)
    end)

    %{base: base, one: one, two: two}
  end

  defp restore(key, previous) do
    case previous do
      {:ok, old} -> Application.put_env(:cosmo_host, key, old)
      :error -> Application.delete_env(:cosmo_host, key)
    end
  end

  defp open(opts \\ []) do
    {:ok, id} =
      Agent.open_session(
        [
          provider: Scripted,
          tools: [],
          journal: Journal.Memory,
          graph: Graph.Memory
        ] ++ opts
      )

    on_exit(fn ->
      if pid = Agent.whereis(id),
        do: DynamicSupervisor.terminate_child(CosmoHost.Agent.SessionSupervisor, pid)
    end)

    id
  end

  defp sha(data), do: :crypto.hash(:sha256, data) |> Base.encode16(case: :lower)

  test "allowed lists configured roots with labels, deduped", %{one: one, two: two} do
    Application.put_env(:cosmo_host, :agent_workspaces, [
      one,
      two,
      one,
      "/",
      Path.join(one, "missing")
    ])

    assert Workspace.allowed() == [
             %{label: "one", path: one},
             %{label: "two", path: two}
           ]

    assert Workspace.root() == one
  end

  test "the registry stores and deletes a session's workspace", %{two: two} do
    assert Workspaces.get("agt-none") == nil
    assert :ok = Workspaces.put("agt-registry", two)
    assert Workspaces.get("agt-registry") == two
    assert :ok = Workspaces.delete("agt-registry")
    assert Workspaces.get("agt-registry") == nil
  end

  test "a session's workspace serves its file tools", %{one: one, two: two} do
    id = open(workspace: two)

    assert {:ok, %{"workspace" => ^two}} = Agent.status(id)
    assert Workspace.root_for(id) == two
    assert {:ok, records} = Journal.Memory.load(id)
    assert Enum.find(records, &(&1["kind"] == "session"))["workspace"] == two

    assert {:ok, text} = Workspace.read(id, "b.txt", 1, nil)
    assert text =~ "1|two"
    assert {:ok, "b.txt (4 bytes)"} = Workspace.list(".", id)
    assert {:error, _} = Workspace.read(id, "a.txt", 1, nil)

    row = %{
      "kind" => "tool_result",
      "name" => "workspace_read",
      "status" => "ok",
      "seq" => 0,
      "content" => text
    }

    shown = Shown.versions([%{"kind" => "assistant"}, row])

    assert {:ok, _} = Workspace.edit(id, "b.txt", sha("two\n"), [[1, 1, "TWO\n"]], shown)
    assert File.read!(Path.join(two, "b.txt")) == "TWO\n"
    assert File.read!(Path.join(one, "a.txt")) == "one\n"
  end

  test "a stopped session reports its workspace from the journal", %{two: two} do
    id = open(workspace: two)
    :ok = GenServer.stop(Agent.whereis(id))

    assert {:ok, %{"workspace" => ^two}} = Agent.status(id)
  end

  test "a workspace not offered is refused", %{base: base, one: one} do
    outside = Path.join(base, "outside")
    File.mkdir_p!(outside)

    assert Agent.open_session(
             provider: Scripted,
             tools: [],
             journal: Journal.Memory,
             graph: Graph.Memory,
             workspace: outside
           ) == {:error, :invalid_workspace}

    assert Agent.open_session(
             provider: Scripted,
             tools: [],
             journal: Journal.Memory,
             graph: Graph.Memory,
             workspace: "/"
           ) == {:error, :invalid_workspace}

    assert Workspace.resolve_workspace(one) == {:ok, one}
    assert Workspace.resolve_workspace(Path.join(one, ".")) == {:ok, one}
  end

  test "a session without a workspace uses the default root", %{one: one} do
    id = open()

    assert {:ok, %{"workspace" => ^one}} = Agent.status(id)
    assert Workspace.root_for(id) == one
    assert {:ok, text} = Workspace.read(id, "a.txt", 1, nil)
    assert text =~ "1|one"
  end

  test "a recorded workspace is dropped once it is no longer allowed", %{one: one, two: two} do
    id = open(workspace: two)
    assert Workspace.root_for(id) == two

    Application.put_env(:cosmo_host, :agent_workspaces, [one])
    assert Workspace.root_for(id) == one
  end

  test "the legacy single workspace still works", %{one: one, two: two} do
    Application.delete_env(:cosmo_host, :agent_workspaces)
    Application.put_env(:cosmo_host, :agent_workspace, one)

    assert Workspace.root() == one
    assert Workspace.allowed() == [%{label: "one", path: one}]

    id = open()
    assert {:ok, %{"workspace" => ^one}} = Agent.status(id)

    assert Agent.open_session(
             provider: Scripted,
             tools: [],
             journal: Journal.Memory,
             graph: Graph.Memory,
             workspace: two
           ) == {:error, :invalid_workspace}
  end
end
