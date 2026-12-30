defmodule CosmoHost.Tracker.ProjectorTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.Graph
  alias CosmoHost.Agent.Journal
  alias CosmoHost.Agent.Provider.Scripted
  alias CosmoHost.Tracker.{GitHub, Plane, Projector}

  # Both vendors, holding what was written and telling the test each request.
  defmodule Vendor do
    @moduledoc false
    @behaviour Plug

    @impl true
    def init(opts), do: opts

    @impl true
    def call(conn, {test, store}) do
      {:ok, raw, conn} = Plug.Conn.read_body(conn)
      body = if raw == "", do: nil, else: Jason.decode!(raw)
      send(test, {:request, conn.method, conn.request_path, body})

      {status, reply} =
        Elixir.Agent.get_and_update(store, &reply(&1, conn.method, conn.path_info, body))

      Plug.Conn.send_resp(conn, status, Jason.encode!(reply))
    end

    defp reply(%{fail: {number, left}} = state, _method, ["repos", _, _, _, number | _], _)
         when left > 0,
         do: {{502, %{message: "Bad gateway"}}, %{state | fail: {number, left - 1}}}

    defp reply(state, "GET", ["repos", _, _, "issues", number, "comments"], _),
      do: {{200, Map.get(state.comments, number, [])}, state}

    defp reply(state, "POST", ["repos", _, _, "issues", number, "comments"], body) do
      comment = %{"id" => System.unique_integer([:positive]), "body" => body["body"]}
      comments = Map.update(state.comments, number, [comment], &(&1 ++ [comment]))
      {{201, comment}, %{state | comments: comments}}
    end

    defp reply(state, "GET", ["api", "v1", "workspaces", "ws", "work-items", _key], _),
      do: {{200, %{id: "parent-1", project: "p1"}}, state}

    defp reply(state, "GET", [_, _, _, _, "projects", "p1", "states"], _),
      do:
        {{200,
          %{
            results: [
              %{id: "st-done", group: "completed", sequence: 2},
              %{id: "st-doing", group: "started", sequence: 1}
            ]
          }}, state}

    defp reply(state, "GET", [_, _, _, _, "projects", "p1", "work-items"], _),
      do: {{404, %{error: "not found"}}, state}

    defp reply(state, "POST", [_, _, _, _, "projects", "p1", "work-items"], body),
      do: {{201, Map.put(body, "id", "sub-1")}, state}
  end

  setup do
    {:ok, store} = Elixir.Agent.start_link(fn -> %{comments: %{}, fail: {nil, 0}} end)

    server =
      start_supervised!(
        {Bandit, plug: {Vendor, {self(), store}}, port: 0, ip: {127, 0, 0, 1}, startup_log: false}
      )

    {:ok, {_address, port}} = ThousandIsland.listener_info(server)
    url = "http://127.0.0.1:#{port}"

    trackers = %{
      "github" => {GitHub, [token: "g-token", api_url: url]},
      "plane" => {Plane, [token: "p-token", workspace: "ws", api_url: url]}
    }

    %{store: store, trackers: trackers, number: "#{System.unique_integer([:positive])}"}
  end

  # A linked session whose one call waits for the operator.
  defp waiting_session(links) do
    call = %{id: "c1", name: "deploy", args: %{"token" => "do-not-report"}}

    start_supervised!(
      {Scripted, [{:ok, %{stop: "tool_use", text: nil, calls: [call], usage: nil}}]}
    )

    deploy = %{
      name: "deploy",
      class: "execute",
      decision: "ask",
      interruptible: false,
      ends_turn: false,
      required: [],
      description: "deploy",
      schema: %{"type" => "object"},
      timeout_ms: 5_000,
      run: fn _args, _ctx -> {:ok, "deployed"} end
    }

    {:ok, id} =
      Agent.open_session(
        provider: Scripted,
        tools: [deploy],
        journal: Journal.Memory,
        graph: Graph.Memory,
        links: links
      )

    :ok = Agent.subscribe(id)
    {:ok, _input} = Agent.submit(id, "go")
    assert_receive {:agent_event, ^id, %{"event" => "approval_requested"}}, 5_000
    on_exit(fn -> Agent.cancel(id) end)
    id
  end

  defp github_link(number), do: %{"system" => "github", "key" => "acme/app##{number}"}

  defp comments(store, number),
    do: Elixir.Agent.get(store, &Map.get(&1.comments, number, []))

  # Requests to the session's GitHub thread since the last look.
  defp thread_requests(number, seen \\ []) do
    path = "/repos/acme/app/issues/#{number}/comments"

    receive do
      {:request, method, ^path, _body} -> thread_requests(number, seen ++ [method])
    after
      0 -> seen
    end
  end

  test "an awaiting approval is reported once, to GitHub and Plane", context do
    %{store: store, trackers: trackers, number: number} = context
    previous = Application.fetch_env(:cosmo_host, :hooks)
    Application.put_env(:cosmo_host, :hooks, github_actors: ["op"])

    on_exit(fn ->
      case previous do
        {:ok, hooks} -> Application.put_env(:cosmo_host, :hooks, hooks)
        :error -> Application.delete_env(:cosmo_host, :hooks)
      end
    end)

    id = waiting_session([github_link(number), %{"system" => "plane", "key" => "CORE-12"}])

    start_supervised!({Projector, trackers: trackers, interval_ms: 600_000})
    :ok = Projector.reconcile()

    assert [%{"body" => body}] = comments(store, number)
    assert body =~ "<!-- cosmo:#{id} -->"
    assert body =~ "Session #{id}: awaiting_approval (blocked)"
    assert body =~ "`deploy` (call `c1`)"
    assert body =~ "comment `/cosmo approve #{id} c1` or `/cosmo deny #{id} c1` here"
    assert body =~ "comment `/cosmo resume` here"
    refute body =~ "do-not-report"

    assert_receive {:request, "POST", "/api/v1/workspaces/ws/projects/p1/work-items/",
                    %{"external_id" => ^id} = row},
                   5_000

    assert %{"state" => "st-doing", "parent" => "parent-1"} = row
    assert row["name"] =~ "awaiting_approval (blocked)"
    # No Plane account is heard, so only the operator API is named there.
    refute row["description_html"] =~ "/cosmo "

    assert thread_requests(number) == ["GET", "POST"]
    :ok = Projector.reconcile()
    assert thread_requests(number) == []
  end

  test "a failed write and a restart leave exactly one comment", context do
    %{store: store, trackers: trackers, number: number} = context
    waiting_session([github_link(number)])
    Elixir.Agent.update(store, &%{&1 | fail: {number, 1}})

    # The first pass meets the 502, the next one writes.
    start_supervised!({Projector, trackers: trackers, interval_ms: 600_000})
    :ok = Projector.reconcile()
    assert [_one] = comments(store, number)

    :ok = stop_supervised(Projector)
    start_supervised!({Projector, trackers: trackers, interval_ms: 600_000})
    :ok = Projector.reconcile()
    assert [_one] = comments(store, number)
  end

  test "without a tracker configured the projector does not start" do
    assert Projector.start_link([]) == :ignore
    assert Process.whereis(Projector) == nil
  end
end
