defmodule CosmoHostWeb.AgentControlTest do
  @moduledoc """
  The operator's control plane over stuck sessions: what needs attention, bulk
  revival, a listing that fails, a damaged journal and its repair, and the
  retry, halt, resume, link and idempotency routes.
  """

  use CosmoHostWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias CosmoHost.Agent
  alias CosmoHost.Agent.Journal

  @moduletag :capture_log

  @token "test-control-token-not-a-real-secret"

  defmodule Model do
    @moduledoc false
    @behaviour CosmoHost.Agent.Provider

    # Asks for the gated tool on "use tool", and replies otherwise.
    @impl true
    def request(%{messages: messages}, reply_to, ref) do
      response =
        if List.last(messages).content == "use tool" do
          call = %{id: "call-1", name: "probe", args: %{}}
          %{stop: "tool_use", text: nil, calls: [call], usage: nil}
        else
          %{stop: "end", text: "done", calls: [], usage: nil}
        end

      send(reply_to, {:agent_model, ref, {:ok, response}})
      :ok
    end
  end

  # The disk journal that cannot list what it holds.
  defmodule Unlistable do
    @moduledoc false
    @behaviour CosmoHost.Agent.Journal

    alias CosmoHost.Agent.Journal

    @impl true
    def sessions, do: {:error, :eacces}
    @impl true
    defdelegate append(id, entries), to: Journal.File
    @impl true
    defdelegate load(id), to: Journal.File
    @impl true
    defdelegate search(query, limit), to: Journal.File
  end

  # The disk journal whose next write, when the test says so, takes the session down.
  defmodule Dying do
    @moduledoc false
    @behaviour CosmoHost.Agent.Journal

    alias CosmoHost.Agent.Journal

    @impl true
    def append(id, entries) do
      if Application.get_env(:cosmo_host, :control_die_on_write) do
        Application.delete_env(:cosmo_host, :control_die_on_write)
        Process.exit(self(), :kill)
      end

      Journal.File.append(id, entries)
    end

    @impl true
    defdelegate load(id), to: Journal.File
    @impl true
    defdelegate sessions(), to: Journal.File
    @impl true
    defdelegate search(query, limit), to: Journal.File
  end

  setup %{conn: conn} do
    name = "cosmo-control-#{System.pid()}-#{System.unique_integer([:positive])}"
    tmp = Path.join(System.tmp_dir!(), name)
    File.mkdir_p!(tmp)
    token = Path.join(tmp, "token")
    File.write!(token, @token <> "\n")
    File.chmod!(token, 0o600)

    test = self()

    probe = %{
      name: "probe",
      class: "external",
      decision: "ask",
      interruptible: false,
      ends_turn: false,
      required: [],
      description: "test probe",
      schema: %{"type" => "object"},
      timeout_ms: 1_000,
      run: fn _args, _ctx ->
        send(test, :probed)
        {:ok, "probed"}
      end
    }

    on_exit(fn -> File.rm_rf!(tmp) end)
    put_env(CosmoHost.OperatorSurface, token_path: token)
    put_env(:agent_provider, Model)
    put_env(:agent_tools, [probe])
    put_env(:agent_journal, Journal.File)
    put_env(:agent_journal_dir, Path.join(tmp, "journal"))

    # Registered last, so run first: nothing writes a journal by the time it goes.
    on_exit(fn ->
      for {_, pid, _, _} <- DynamicSupervisor.which_children(CosmoHost.Agent.SessionSupervisor),
          do: DynamicSupervisor.terminate_child(CosmoHost.Agent.SessionSupervisor, pid)
    end)

    basic = Plug.BasicAuth.encode_basic_auth("operator", @token)

    %{
      conn: conn,
      api: put_req_header(conn, "authorization", "Bearer " <> @token),
      browser: put_req_header(conn, "authorization", basic),
      journal_dir: Path.join(tmp, "journal")
    }
  end

  defp put_env(key, value) do
    previous = Application.fetch_env(:cosmo_host, key)
    Application.put_env(:cosmo_host, key, value)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:cosmo_host, key, value)
        :error -> Application.delete_env(:cosmo_host, key)
      end
    end)
  end

  # A session that is not running, with `records` written behind its own.
  defp stopped(records, session_changes \\ %{}) do
    {:ok, id} = Agent.open_session()
    :ok = GenServer.stop(Agent.whereis(id))
    {:ok, [session | _] = journal} = Journal.File.load(id)
    seq = List.last(journal)["seq"]

    added =
      for {record, at} <- Enum.with_index(records, seq + 1) do
        Map.merge(%{"seq" => at, "turn" => 0, "at" => "2026-01-01T00:00:00Z"}, record)
      end

    changed = if session_changes == %{}, do: [], else: [Map.merge(session, session_changes)]
    :ok = Journal.File.append(id, changed ++ added)
    :ok = Journal.File.close(id)
    id
  end

  defp queued,
    do: %{
      "kind" => "queued",
      "id" => "in-1",
      "lane" => "follow_up",
      "source" => "operator",
      "content" => "go"
    }

  # Damages the last-but-one of the journal's frames.
  defp damage(journal_dir, id) do
    for note <- ["lost", "behind"] do
      {:ok, records} = Journal.File.load(id)
      seq = List.last(records)["seq"] + 1
      :ok = Journal.File.append(id, [%{"seq" => seq, "turn" => 1, "kind" => note}])
    end

    :ok = Journal.File.close(id)
    log = Path.join([journal_dir, id, "journal.log"])
    bytes = File.read!(log)
    {at, _} = :binary.match(bytes, ~s("lost"))
    <<head::binary-size(^at), byte, rest::binary>> = bytes
    File.write!(log, head <> <<Bitwise.bxor(byte, 1)>> <> rest)
    log
  end

  test "the control routes need the operator", %{conn: conn} do
    id = "agt-0000000000000000"

    for path <- [
          ~p"/agent/sessions/revive",
          ~p"/agent/sessions/#{id}/repair",
          ~p"/agent/sessions/#{id}/retry",
          ~p"/agent/sessions/#{id}/halt",
          ~p"/agent/sessions/#{id}/resume"
        ] do
      assert conn |> post(path, %{state: "held"}) |> json_response(401)
    end

    assert conn |> get(~p"/agent/attention") |> json_response(401)
  end

  test "attention lists what is stuck with why, and starts nothing", %{
    api: api,
    browser: browser
  } do
    gave_up = stopped([queued(), %{"kind" => "gave_up"}])
    question = stopped([%{"kind" => "question", "id" => "q1", "question" => "which one?"}])
    held = stopped([queued()])

    lost =
      stopped([
        %{"kind" => "turn_start", "turn" => 1, "node_id" => "n1"},
        %{"kind" => "turn_end", "turn" => 1, "completed" => false, "reason" => "kernel_lost"}
      ])

    cancelled =
      stopped([
        %{"kind" => "turn_start", "turn" => 1, "node_id" => "n1"},
        %{"kind" => "turn_end", "turn" => 1, "completed" => false, "reason" => "cancelled"}
      ])

    failed =
      stopped([
        %{"kind" => "turn_start", "turn" => 1, "node_id" => "n1"},
        %{
          "kind" => "turn_end",
          "turn" => 1,
          "completed" => false,
          "reason" => "provider_failed",
          "detail" => "bridge down"
        }
      ])

    assert %{"items" => items} = api |> get(~p"/agent/attention") |> json_response(200)
    by_id = Map.new(items, &{&1["id"], &1})

    assert %{"kind" => "given_up"} = by_id[gave_up]
    assert %{"kind" => "waiting_question", "reason" => "which one?"} = by_id[question]
    assert %{"kind" => "held"} = by_id[held]
    assert %{"kind" => "provider_failed", "reason" => "bridge down"} = by_id[failed]
    assert %{"kind" => "turn_failed", "reason" => "kernel_lost"} = by_id[lost]
    refute Map.has_key?(by_id, cancelled)

    {:ok, view, _html} = live(browser, ~p"/console/approvals")
    assert has_element?(view, "#attention-provider_failed-#{failed}", "bridge down")
    assert has_element?(view, "#attention-waiting_question-#{question}", "which one?")
    assert has_element?(view, "#attention-held-#{held} button", "Resume")
    assert has_element?(view, "#gave-up-#{gave_up} button[phx-value-abandon]")
    assert has_element?(view, "#resume-all")

    for id <- [gave_up, question, held, failed], do: assert(Agent.whereis(id) == nil)
  end

  test "bulk revive resumes held sessions, skips children and survives a failing one", %{
    api: api
  } do
    first = stopped([queued()])
    broken = stopped([queued()], %{"provider" => "no-such-provider"})
    second = stopped([queued()])
    child = stopped([queued()], %{"kind_of" => "child"})

    for id <- [first, second], do: :ok = Agent.subscribe(id)
    put_env(:agent_recover_every_ms, 1_000)

    assert %{"ids" => ids} =
             api
             |> post(~p"/agent/sessions/revive", %{ids: [first, broken, second, child]})
             |> json_response(202)

    assert Enum.sort(ids) == Enum.sort([first, broken, second])
    # One after another, spaced: the second does not run beside the first.
    assert_receive {:agent_event, one, %{"kind" => "turn_end"}}, 5_000
    refute_receive {:agent_event, _, %{"kind" => "turn_end"}}, 200
    [other] = [first, second] -- [one]
    assert_receive {:agent_event, ^other, %{"kind" => "turn_end"}}, 5_000
    assert Agent.whereis(child) == nil

    assert api |> post(~p"/agent/sessions/revive", %{state: "idle"}) |> json_response(400)
  end

  test "a session whose last turn failed opens with why", %{browser: browser} do
    id =
      stopped([
        %{"kind" => "turn_start", "turn" => 1, "node_id" => "n1"},
        %{
          "kind" => "turn_end",
          "turn" => 1,
          "completed" => false,
          "reason" => "provider_failed",
          "detail" => "bridge down"
        }
      ])

    {:ok, view, _html} = live(browser, ~p"/console/agents?session=#{id}")
    assert has_element?(view, "#agent-session .cx-node-detail", "bridge down")
  end

  test "pausing a stopped session shows in the list", %{browser: browser} do
    id = stopped([])

    {:ok, view, _html} = live(browser, ~p"/console/agents?session=#{id}")
    refute has_element?(view, "nav a", "halted")
    view |> element("#agent-halt") |> render_click()
    assert has_element?(view, "nav a", "halted")
    assert Agent.whereis(id) == nil
  end

  test "a damaged journal is listed unreadable", %{api: api, journal_dir: dir} do
    id = stopped([])
    damage(dir, id)

    assert %{"sessions" => sessions} = api |> get(~p"/agent/sessions") |> json_response(200)
    assert %{"state" => "unreadable"} = Enum.find(sessions, &(&1["id"] == id))
    assert %{"items" => items} = api |> get(~p"/agent/attention") |> json_response(200)
    assert %{"kind" => "unreadable"} = Enum.find(items, &(&1["id"] == id))
  end

  test "a journal that cannot be listed is a 503 with the running sessions", %{
    api: api,
    browser: browser
  } do
    {:ok, id} = Agent.open_session()
    Application.put_env(:cosmo_host, :agent_journal, Unlistable)

    assert %{"ok" => false, "error" => "journal unavailable: " <> _, "sessions" => sessions} =
             api |> get(~p"/agent/sessions") |> json_response(503)

    assert Enum.any?(sessions, &(&1["id"] == id))
    assert api |> get(~p"/agent/approvals") |> json_response(503)

    {:ok, _view, html} = live(browser, ~p"/console/approvals")
    assert html =~ "Journal unavailable"
    {:ok, _view, html} = live(browser, ~p"/console/agents")
    assert html =~ "Journal unavailable"
  end

  test "repair leaves a healthy journal alone", %{api: api, journal_dir: dir} do
    id = stopped([queued()])
    log = Path.join([dir, id, "journal.log"])
    bytes = File.read!(log)

    assert %{"ok" => false} = api |> post(~p"/agent/sessions/#{id}/repair") |> json_response(422)
    assert File.read!(log) == bytes
  end

  test "a repaired session is given up and its revival runs no tool", %{
    api: api,
    journal_dir: dir
  } do
    {:ok, id} = Agent.open_session()
    :ok = Agent.subscribe(id)
    {:ok, _} = Agent.submit(id, "use tool")
    assert_receive {:agent_event, ^id, %{"event" => "approval_requested"}}, 5_000
    :ok = GenServer.stop(Agent.whereis(id))
    damage(dir, id)

    assert %{"ok" => true, "backup" => backup} =
             api |> post(~p"/agent/sessions/#{id}/repair") |> json_response(200)

    assert File.exists?(backup)

    assert %{"session" => %{"state" => "gave_up"}} =
             api |> get(~p"/agent/sessions/#{id}") |> json_response(200)

    assert api |> post(~p"/agent/sessions/#{id}/revive") |> json_response(200)
    assert_receive {:agent_event, ^id, %{"kind" => "turn_end"}}, 5_000
    refute_received :probed
  end

  test "halt, resume and retry are served", %{api: api} do
    {:ok, id} = Agent.open_session()
    :ok = Agent.subscribe(id)
    {:ok, _} = Agent.submit(id, "go")
    assert_receive {:agent_event, ^id, %{"kind" => "turn_end"}}, 5_000

    assert %{"error" => ":nothing_to_retry"} =
             api |> post(~p"/agent/sessions/#{id}/retry") |> json_response(422)

    assert api |> post(~p"/agent/sessions/#{id}/halt") |> json_response(200)

    assert %{"session" => %{"halted" => true}} =
             api |> get(~p"/agent/sessions/#{id}") |> json_response(200)

    assert api |> post(~p"/agent/sessions/#{id}/resume") |> json_response(200)

    assert api
           |> post(~p"/agent/sessions/#{id}/halt", %{drop_queued: "yes"})
           |> json_response(400)
  end

  test "an Idempotency-Key queues an input once", %{api: api} do
    {:ok, id} = Agent.open_session()
    keyed = put_req_header(api, "idempotency-key", "k-1")
    path = ~p"/agent/sessions/#{id}/input"

    assert %{"input_id" => first} =
             keyed |> post(path, %{content: "go"}) |> json_response(202)

    assert %{"input_id" => ^first} =
             keyed |> post(path, %{content: "go"}) |> json_response(202)

    too_long = put_req_header(api, "idempotency-key", String.duplicate("k", 201))
    assert too_long |> post(path, %{content: "go"}) |> json_response(400)
  end

  test "opening for one link again resumes its session, seeded once", %{api: api} do
    body = %{links: [%{system: "github", key: "o/r#7"}], seed: "start on it"}

    assert %{"session_id" => id} =
             api |> post(~p"/agent/sessions", body) |> json_response(201)

    assert %{"session_id" => ^id} =
             api |> post(~p"/agent/sessions", body) |> json_response(201)

    {:ok, records} = Journal.File.load(id)

    assert [_] =
             Enum.filter(records, &(&1["content"] == "start on it" and &1["kind"] == "queued"))

    assert api |> post(~p"/agent/sessions", %{seed: "no link"}) |> json_response(400)
  end

  test "a link is added to a session", %{api: api} do
    {:ok, id} = Agent.open_session()
    path = ~p"/agent/sessions/#{id}/links"

    assert api |> post(path, %{system: "plane", key: "CORE-99"}) |> json_response(200)
    assert api |> post(path, %{system: "x"}) |> json_response(400)

    assert %{"sessions" => [%{"id" => ^id}]} =
             api |> get(~p"/agent/sessions?link=plane:CORE-99") |> json_response(200)
  end

  test "input for an unavailable session is a 503", %{api: api} do
    {:ok, id} = Agent.open_session(journal: Dying)
    put_env(:control_die_on_write, true)

    assert api |> post(~p"/agent/sessions/#{id}/input", %{content: "go"}) |> json_response(503)
  end

  test "a session is opened with links and found by one", %{api: api} do
    link = %{system: "plane", key: "CORE-12"}

    assert %{"session_id" => id} =
             api |> post(~p"/agent/sessions", %{links: [link]}) |> json_response(201)

    assert %{"sessions" => [%{"id" => ^id}]} =
             api |> get(~p"/agent/sessions?link=plane:CORE-12") |> json_response(200)

    assert api |> post(~p"/agent/sessions", %{links: [%{system: "x"}]}) |> json_response(400)
    assert api |> post(~p"/agent/sessions", %{links: "plane"}) |> json_response(400)
  end
end
