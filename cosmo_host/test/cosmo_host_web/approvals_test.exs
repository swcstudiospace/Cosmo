defmodule CosmoHostWeb.ApprovalsTest do
  use CosmoHostWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias CosmoHost.Agent
  alias CosmoHost.Agent.Provider.Scripted

  @token "test-approvals-token-not-a-real-secret"

  setup %{conn: conn} do
    path =
      Path.join(
        System.tmp_dir!(),
        "cosmo-operator-token-approvals-#{System.unique_integer([:positive])}"
      )

    File.write!(path, @token <> "\n")
    File.chmod!(path, 0o600)
    previous = Application.get_env(:cosmo_host, CosmoHost.OperatorSurface, [])
    Application.put_env(:cosmo_host, CosmoHost.OperatorSurface, token_path: path)

    on_exit(fn ->
      Application.put_env(:cosmo_host, CosmoHost.OperatorSurface, previous)
      File.rm(path)
    end)

    call = %{id: "c1", name: "probe", args: %{"target" => "x"}}

    start_supervised!(
      {Scripted,
       [
         {:ok, %{stop: "tool_use", text: nil, calls: [call], usage: nil}},
         {:ok, %{stop: "end", text: "done", calls: [], usage: nil}}
       ]}
    )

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

    {:ok, id} = Agent.open_session(provider: Scripted, tools: [probe])
    :ok = Agent.subscribe(id)
    {:ok, _} = Agent.submit(id, "go")
    assert_receive {:agent_event, ^id, %{"event" => "approval_requested"}}, 2_000
    on_exit(fn -> Agent.cancel(id) end)

    basic = Plug.BasicAuth.encode_basic_auth("operator", @token)

    %{
      id: id,
      api: put_req_header(conn, "authorization", "Bearer " <> @token),
      browser: put_req_header(conn, "authorization", basic)
    }
  end

  defp mine(conn, id) do
    %{"approvals" => approvals} = conn |> get(~p"/agent/approvals") |> json_response(200)
    Enum.filter(approvals, &(&1["session_id"] == id))
  end

  test "unauthenticated requests are refused", %{conn: conn, id: id} do
    assert conn |> get(~p"/agent/approvals") |> json_response(401)

    assert conn
           |> post(~p"/agent/sessions/#{id}/approvals/c1", %{approved: true})
           |> json_response(401)

    assert conn |> get(~p"/console/approvals") |> response(401)
    assert conn |> post(~p"/agent/sessions/#{id}/revive") |> json_response(401)

    wrong = put_req_header(conn, "authorization", "Bearer nope")
    assert wrong |> get(~p"/agent/approvals") |> json_response(401)
    refute_received :probed
  end

  test "the API lists a pending approval and approving runs the call once", %{api: api, id: id} do
    assert [%{"call_id" => "c1", "name" => "probe", "args" => %{"target" => "x"}}] = mine(api, id)

    path = ~p"/agent/sessions/#{id}/approvals/c1"
    assert %{"ok" => true} = api |> post(path, %{approved: true}) |> json_response(200)
    assert_receive {:agent_event, ^id, %{"kind" => "turn_end"}}, 2_000
    assert_received :probed
    refute_received :probed

    assert api |> post(path, %{approved: true}) |> json_response(422)
    assert mine(api, id) == []
  end

  test "a given-up session is listed and revived by the API and the page", %{
    api: api,
    browser: browser,
    id: id
  } do
    journal = CosmoHost.Agent.Journal.default()

    give_up = fn ->
      :ok = GenServer.stop(Agent.whereis(id))
      :ok = CosmoHost.Agent.Warden.record(journal, id, "gave_up")
    end

    give_up.()
    assert {:ok, %{"state" => "gave_up"}} = Agent.status(id)
    assert mine(api, id) == []

    assert %{"ok" => true} =
             api |> post(~p"/agent/sessions/#{id}/revive") |> json_response(200)

    assert {:ok, _status} = Agent.status(id)

    give_up.()
    {:ok, view, _html} = live(browser, ~p"/console/approvals")
    view |> element("#gave-up-#{id} button:not([phx-value-abandon])") |> render_click()
    refute render(view) =~ "gave-up-#{id}"
    assert {:ok, _status} = Agent.status(id)

    assert api |> post(~p"/agent/sessions/agt-0000000000000000/revive") |> json_response(404)
  end

  test "the page lists a pending approval and denying records the refusal", %{
    browser: browser,
    id: id
  } do
    {:ok, view, html} = live(browser, ~p"/console/approvals")
    assert html =~ "approval-#{id}-c1"

    view
    |> element(~s(#approval-#{id}-c1 button[phx-value-decision="deny"]))
    |> render_click()

    assert_receive {:agent_event, ^id, %{"kind" => "turn_end"}}, 2_000
    refute render(view) =~ "approval-#{id}-c1"
    refute_received :probed

    {:ok, transcript} = Agent.transcript(id)

    assert %{"status" => "not_executed", "why" => "denied"} =
             Enum.find(transcript, &(&1["kind"] == "tool_result"))
  end
end
