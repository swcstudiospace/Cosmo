defmodule CosmoHost.Agent.SessionRegistryTest do
  @moduledoc """
  A-01 + A-08 (50 Logic Upgrades Wave 11): the session registry
  over the engine's journal — list/get by ID, resume-by-ID, and
  the fork tree — plus the kept-tool wiring and its approval gate.
  """
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.Journal
  alias CosmoHost.Agent.SessionRegistry
  alias CosmoHost.KeptTools

  # A model that ends every turn at once: sessions opened or revived
  # under it idle, deterministically.
  defmodule Model do
    @moduledoc false
    @behaviour CosmoHost.Agent.Provider

    @impl true
    def request(_request, reply_to, ref) do
      send(
        reply_to,
        {:agent_model, ref, {:ok, %{stop: "end", text: "done", calls: [], usage: nil}}}
      )

      :ok
    end
  end

  # Per-test unique IDs: a session revived by one test must never
  # be another test's seed.
  defp parent, do: Process.get(:registry_parent_id)
  defp child, do: Process.get(:registry_child_id)
  defp deep, do: Process.get(:registry_deep_id)
  defp other, do: Process.get(:registry_other_id)

  defp fresh_id(prefix) do
    prefix <> (:crypto.strong_rand_bytes(6) |> Base.encode16(case: :lower))
  end

  setup do
    Process.put(:registry_parent_id, fresh_id("agt-a01"))
    Process.put(:registry_child_id, fresh_id("agt-a08"))
    Process.put(:registry_deep_id, fresh_id("agt-dee"))
    Process.put(:registry_other_id, fresh_id("agt-cyc"))

    previous = Application.get_env(:cosmo_host, :agent_provider)
    Application.put_env(:cosmo_host, :agent_provider, Model)

    on_exit(fn ->
      for id <- [parent(), child()] do
        if Agent.whereis(id), do: Agent.halt(id)
        Elixir.Agent.update(Journal.Memory, &Map.delete(&1, id))
      end

      if previous,
        do: Application.put_env(:cosmo_host, :agent_provider, previous),
        else: Application.delete_env(:cosmo_host, :agent_provider)
    end)

    :ok
  end

  defp flatten_children(node) do
    Enum.flat_map(node["children"], fn kid -> [kid | flatten_children(kid)] end)
  end

  defp seed(id, records) do
    entries =
      records
      |> Enum.with_index(1)
      |> Enum.map(fn {record, seq} -> Map.put(record, "seq", seq) end)

    :ok = Journal.default().append(id, entries)
  end

  defp seed_parent_and_fork do
    seed(parent(), [
      %{"kind" => "session", "title" => "parent session", "provider" => nil},
      %{"kind" => "turn_start", "turn" => 1, "node_id" => "node-1"},
      %{"kind" => "turn_end", "turn" => 1, "reason" => "end", "completed" => true}
    ])

    seed(child(), [
      %{
        "kind" => "session",
        "title" => "parent session (fork)",
        "provider" => nil,
        "parent" => parent(),
        "depth" => 1,
        "kind_of" => "child"
      },
      %{
        "kind" => "link",
        "link" => %{"system" => "session-fork", "key" => parent(), "branch" => "3"}
      }
    ])
  end

  describe "A-01 list and get" do
    test "journalled sessions are listed by ID with live flags, and reads start nothing" do
      seed_parent_and_fork()

      assert {:ok, %{"count" => count, "sessions" => sessions}} =
               SessionRegistry.list_sessions(%{})

      assert count >= 2
      parent = Enum.find(sessions, &(&1["id"] == parent()))
      assert parent["title"] == "parent session"
      assert parent["live"] == false
      assert Agent.whereis(parent()) == nil
    end

    test "get returns one session with its journal facts" do
      seed_parent_and_fork()

      assert {:ok, %{"session" => record}} =
               SessionRegistry.get_session(%{"session_id" => parent()})

      assert record["id"] == parent()
      assert record["journal"]["records"] == 3
      assert record["journal"]["last_seq"] == 3
      assert record["journal"]["resumed"] == 0
    end

    test "get of an unknown ID is a structured not_found, and a missing ID is refused" do
      assert {:error, :not_found} =
               SessionRegistry.get_session(%{"session_id" => "agt-000000000000ffff"})

      assert {:error, reason} = SessionRegistry.get_session(%{})
      assert reason =~ "session_id is required"
    end
  end

  describe "A-08 tree and fork" do
    test "the listing's records and tree show the fork relation" do
      seed_parent_and_fork()

      assert {:ok, %{"sessions" => sessions, "tree" => tree}} =
               SessionRegistry.list_sessions(%{})

      child = Enum.find(sessions, &(&1["id"] == child()))
      assert child["fork"] == %{"parent" => parent(), "fork_seq" => 3}
      assert child["parent"] == parent()

      parent = Enum.find(sessions, &(&1["id"] == parent()))
      assert child() in parent["children"]

      root = Enum.find(tree, &(&1["id"] == parent()))
      assert [%{"id" => child_id}] = root["children"]
      assert child_id == child()
    end

    test "fork opens a child at the parent's last seq and records the branch point" do
      assert {:ok, parent_id} = Agent.open_session(tools: [], title: "fork parent")
      on_exit(fn -> if Agent.whereis(parent_id), do: Agent.halt(parent_id) end)

      assert {:ok, %{"session_id" => child_id, "fork" => fork, "session" => child}} =
               SessionRegistry.fork_session(%{"parent_session_id" => parent_id})

      assert fork["parent"] == parent_id
      assert is_integer(fork["fork_seq"]) and fork["fork_seq"] >= 1
      assert fork["well_formed"] == true
      assert child["parent"] == parent_id
      assert child["fork"] == %{"parent" => parent_id, "fork_seq" => fork["fork_seq"]}

      assert {:ok, %{"sessions" => sessions}} = SessionRegistry.list_sessions(%{})
      parent = Enum.find(sessions, &(&1["id"] == parent_id))
      assert child_id in parent["children"]

      on_exit(fn -> if Agent.whereis(child_id), do: Agent.halt(child_id) end)
    end

    test "a fork point outside the parent's journal opens nothing" do
      assert {:ok, parent_id} = Agent.open_session(tools: [], title: "fork parent 2")
      on_exit(fn -> if Agent.whereis(parent_id), do: Agent.halt(parent_id) end)

      assert {:ok, %{"count" => before}} = SessionRegistry.list_sessions(%{})

      assert {:error, reason} =
               SessionRegistry.fork_session(%{
                 "parent_session_id" => parent_id,
                 "fork_seq" => 999_999
               })

      assert reason =~ "not a branch point"
      assert {:ok, %{"count" => ^before}} = SessionRegistry.list_sessions(%{})
    end

    test "a parent at the fork depth limit refuses a fork" do
      seed(deep(), [
        %{"kind" => "session", "title" => "deep", "provider" => nil, "depth" => 10}
      ])

      on_exit(fn -> Elixir.Agent.update(Journal.Memory, &Map.delete(&1, deep())) end)

      assert {:error, reason} =
               SessionRegistry.fork_session(%{"parent_session_id" => deep()})

      assert reason =~ "fork depth limit"
    end

    test "a self-parent fork link is not trusted: the session roots its own tree" do
      seed(child(), [
        %{"kind" => "session", "title" => "self fork", "provider" => nil},
        %{
          "kind" => "link",
          "link" => %{"system" => "session-fork", "key" => child(), "branch" => "1"}
        }
      ])

      assert {:ok, %{"sessions" => sessions, "tree" => tree}} =
               SessionRegistry.list_sessions(%{})

      record = Enum.find(sessions, &(&1["id"] == child()))
      assert record["fork"] == nil
      refute child() in record["children"]
      assert Enum.any?(tree, &(&1["id"] == child()))
    end

    test "a two-session parent cycle appears exactly once in the tree" do
      seed(parent(), [
        %{
          "kind" => "session",
          "title" => "cycle a",
          "provider" => nil,
          "parent" => other(),
          "kind_of" => "child"
        },
        %{
          "kind" => "link",
          "link" => %{"system" => "session-fork", "key" => other(), "branch" => "1"}
        }
      ])

      seed(other(), [
        %{
          "kind" => "session",
          "title" => "cycle b",
          "provider" => nil,
          "parent" => parent(),
          "kind_of" => "child"
        },
        %{
          "kind" => "link",
          "link" => %{"system" => "session-fork", "key" => parent(), "branch" => "1"}
        }
      ])

      on_exit(fn -> Elixir.Agent.update(Journal.Memory, &Map.delete(&1, other())) end)

      assert {:ok, %{"tree" => tree}} = SessionRegistry.list_sessions(%{})

      ids =
        tree
        |> Enum.filter(&(&1["id"] in [parent(), other()]))
        |> Enum.flat_map(fn root -> [root["id"] | Enum.map(root["children"], & &1["id"])] end)

      assert Enum.sort(ids) == Enum.sort([parent(), other()])
    end

    test "a cycle member's descendant rooted first still appears exactly once" do
      descendant = "agt-00000000000000d1"
      cycle_a = "agt-00000000000000e1"
      cycle_b = "agt-00000000000000e2"

      seed(cycle_a, [
        %{
          "kind" => "session",
          "title" => "cycle a",
          "provider" => nil,
          "parent" => cycle_b,
          "kind_of" => "child"
        },
        %{
          "kind" => "link",
          "link" => %{"system" => "session-fork", "key" => cycle_b, "branch" => "1"}
        }
      ])

      seed(cycle_b, [
        %{
          "kind" => "session",
          "title" => "cycle b",
          "provider" => nil,
          "parent" => cycle_a,
          "kind_of" => "child"
        },
        %{
          "kind" => "link",
          "link" => %{"system" => "session-fork", "key" => cycle_a, "branch" => "1"}
        }
      ])

      seed(descendant, [
        %{
          "kind" => "session",
          "title" => "descendant",
          "provider" => nil,
          "parent" => cycle_a,
          "kind_of" => "child"
        },
        %{
          "kind" => "link",
          "link" => %{"system" => "session-fork", "key" => cycle_a, "branch" => "1"}
        }
      ])

      on_exit(fn ->
        for id <- [cycle_a, cycle_b, descendant] do
          Elixir.Agent.update(Journal.Memory, &Map.delete(&1, id))
        end
      end)

      assert {:ok, %{"tree" => tree}} = SessionRegistry.list_sessions(%{})

      ids =
        Enum.flat_map(tree, fn root ->
          [root | flatten_children(root)]
        end)
        |> Enum.map(& &1["id"])
        |> Enum.filter(&(&1 in [descendant, cycle_a, cycle_b]))

      assert Enum.sort(ids) == Enum.sort([descendant, cycle_a, cycle_b])
    end

    test "a fork link with a non-integer branch names no fork" do
      seed(child(), [
        %{
          "kind" => "session",
          "title" => "bad branch",
          "provider" => nil,
          "parent" => parent(),
          "kind_of" => "child"
        },
        %{
          "kind" => "link",
          "link" => %{"system" => "session-fork", "key" => parent(), "branch" => "x"}
        }
      ])

      assert {:ok, %{"sessions" => sessions}} = SessionRegistry.list_sessions(%{})
      record = Enum.find(sessions, &(&1["id"] == child()))
      assert record["fork"] == nil
    end

    test "fork of an unknown parent is a structured error" do
      assert {:error, :not_found} =
               SessionRegistry.fork_session(%{"parent_session_id" => "agt-000000000000ffff"})
    end
  end

  describe "A-01 resume by ID" do
    test "a stopped journalled session is revived by ID" do
      seed_parent_and_fork()
      assert Agent.whereis(parent()) == nil

      assert {:ok, %{"resumed" => true, "action" => "revived", "session" => record}} =
               SessionRegistry.resume_session(%{"session_id" => parent()})

      assert record["live"] == true
      assert Agent.whereis(parent()) != nil

      assert {:ok, %{"action" => "already_live"}} =
               SessionRegistry.resume_session(%{"session_id" => parent()})
    end

    test "the resumed session's record names its fork children" do
      seed_parent_and_fork()

      assert {:ok, %{"session" => record}} =
               SessionRegistry.resume_session(%{"session_id" => parent()})

      assert child() in record["children"]
      assert record["live"] == true
    end

    test "resume of an unknown ID is a structured not_found" do
      assert {:error, :not_found} =
               SessionRegistry.resume_session(%{"session_id" => "agt-000000000000ffff"})
    end
  end

  describe "kept-tool wiring" do
    test "the four tools are served, the reads are sensitive, resume and fork need approval" do
      for tool <-
            ~w(agent_sessions_list agent_session_get agent_session_resume agent_session_fork) do
        assert tool in KeptTools.tools(), "#{tool} must be served"
      end

      assert "agent_sessions_list" in KeptTools.sensitive_tools()
      assert "agent_session_get" in KeptTools.sensitive_tools()
      assert "agent_session_resume" in KeptTools.approval_required_tools()
      assert "agent_session_fork" in KeptTools.approval_required_tools()
      refute "agent_session_resume" in KeptTools.read_tools()

      # None of the four is a deferred tool_call target (PR #473 F-4):
      # the registry is an operator surface, reached directly.
      for tool <-
            ~w(agent_sessions_list agent_session_get agent_session_resume agent_session_fork) do
        assert tool in CosmoHost.Agent.Tools.Bridge.excluded(), "#{tool} must be bridge-excluded"
      end
    end

    test "resume and fork refuse without approval and do nothing" do
      seed_parent_and_fork()

      assert {:error, %{"ok" => false, "error" => error}} =
               KeptTools.run("agent_session_resume", %{"session_id" => parent()})

      assert error =~ "approval_required"
      assert Agent.whereis(parent()) == nil

      assert {:error, %{"ok" => false, "error" => error}} =
               KeptTools.run("agent_session_fork", %{"parent_session_id" => parent()})

      assert error =~ "approval_required"
    end

    test "the list read answers through the kept surface" do
      seed_parent_and_fork()

      assert {:ok, %{"ok" => true, "result" => %{"sessions" => sessions}}} =
               KeptTools.run("agent_sessions_list", %{})

      assert Enum.any?(sessions, &(&1["id"] == parent()))
    end
  end
end
