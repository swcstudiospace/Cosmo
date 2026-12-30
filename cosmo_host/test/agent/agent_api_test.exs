defmodule CosmoHostWeb.AgentApiTest do
  @moduledoc """
  The agent engine's operator surfaces: the JSON routes under
  `/agent` and the `/console/agents` LiveView, driven against the
  running engine with a deterministic in-test model provider.
  """

  use CosmoHostWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias CosmoHost.Agent

  defmodule Provider do
    @moduledoc false
    @behaviour CosmoHost.Agent.Provider

    # Asks for the gated tool on "use tool", and replies otherwise.
    @impl true
    def request(%{messages: messages}, reply_to, ref) do
      last = List.last(messages)

      response =
        if last.role == "user" and last.content == "use tool" do
          call = %{id: "call-1", name: "probe", args: %{"target" => "x"}}
          %{stop: "tool_use", text: nil, calls: [call], usage: nil}
        else
          %{stop: "end", text: "scripted reply", calls: [], usage: nil}
        end

      send(reply_to, {:agent_model, ref, {:ok, response}})
      :ok
    end
  end

  @token "test-agent-token-not-a-real-secret"
  @unknown "agt-0000000000000000"

  setup %{conn: conn} do
    path =
      Path.join(
        System.tmp_dir!(),
        "cosmo-operator-token-agent-#{System.unique_integer([:positive])}"
      )

    File.write!(path, @token <> "\n")
    File.chmod!(path, 0o600)

    probe = %{
      name: "probe",
      class: "external",
      decision: "ask",
      interruptible: false,
      ends_turn: false,
      required: ["target"],
      description: "test probe",
      schema: %{"type" => "object"},
      timeout_ms: 1_000,
      run: fn _args, _ctx -> {:ok, "probed"} end
    }

    put_env(CosmoHost.OperatorSurface, token_path: path)
    put_env(:agent_provider, Provider)
    put_env(:agent_tools, [probe])
    on_exit(fn -> File.rm(path) end)

    %{
      conn: conn,
      api: put_req_header(conn, "authorization", "Bearer " <> @token),
      browser:
        put_req_header(
          conn,
          "authorization",
          Plug.BasicAuth.encode_basic_auth("operator", @token)
        )
    }
  end

  describe "authorization" do
    test "every route rejects a missing or wrong token", %{conn: conn} do
      routes = [
        {:post, "/agent/sessions"},
        {:get, "/agent/sessions"},
        {:get, "/agent/sessions/#{@unknown}"},
        {:get, "/agent/sessions/#{@unknown}/transcript"},
        {:post, "/agent/sessions/#{@unknown}/input"},
        {:post, "/agent/sessions/#{@unknown}/approvals/call-1"},
        {:post, "/agent/sessions/#{@unknown}/cancel"},
        {:post, "/agent/sessions/#{@unknown}/provider"},
        {:delete, "/agent/sessions/#{@unknown}/inputs/in-1"}
      ]

      wrong = put_req_header(conn, "authorization", "Bearer wrong")

      for {method, path} <- routes, request <- [conn, wrong] do
        response = dispatch(request, @endpoint, method, path)
        assert json_response(response, 401)["ok"] == false
      end
    end

    test "create fails closed without a principal", %{conn: conn} do
      response = CosmoHostWeb.AgentController.create(conn, %{})

      assert response.status == 422
      assert response.resp_body =~ "operator_only"
    end

    test "the console page rejects a request without credentials", %{conn: conn} do
      assert get(conn, "/console/agents").status == 401
    end
  end

  describe "JSON API" do
    test "an unknown provider or queued input is refused, and only the operator moves a session",
         %{api: api} do
      id = create(api, %{})

      moved = post(api, "/agent/sessions/#{id}/provider", %{"provider" => "Elixir.File"})
      assert json_response(moved, 400)["error"] == "provider must be one of: muse, grokbot"

      assert {:error, :operator_only} = Agent.set_provider(id, "grokbot", principal: "model")
      assert {:error, :operator_only} = Agent.set_provider(id, "grokbot")

      withdrawn = delete(api, "/agent/sessions/#{id}/inputs/in-unknown")
      assert json_response(withdrawn, 404)["error"] == "no such queued input"

      moved = post(api, "/agent/sessions/#{id}/provider", %{"provider" => "grokbot"})
      assert json_response(moved, 200) == %{"ok" => true}
      assert {:ok, %{"provider" => "grokbot"}} = Agent.status(id)
    end

    test "create, input, then the transcript shows the scripted reply", %{api: api} do
      id = create(api, %{"title" => "happy path"})

      session = json_response(get(api, "/agent/sessions/#{id}"), 200)["session"]
      assert %{"id" => ^id, "title" => "happy path", "owner" => "operator"} = session

      listed = json_response(get(api, "/agent/sessions"), 200)["sessions"]
      assert Enum.any?(listed, &(&1["id"] == id))

      :ok = Agent.subscribe(id)
      sent = post(api, "/agent/sessions/#{id}/input", %{"content" => "hello"})
      assert %{"ok" => true, "input_id" => input_id} = json_response(sent, 202)
      assert_receive {:agent_event, ^id, %{"kind" => "turn_end"}}, 2_000

      entries = transcript(api, id)
      assert Enum.any?(entries, &match?(%{"kind" => "input", "id" => ^input_id}, &1))
      assert Enum.any?(entries, &match?(%{"kind" => "assistant", "text" => "scripted reply"}, &1))
    end

    test "a pending approval can be denied over the API", %{api: api} do
      id = create(api, %{})
      post(api, "/agent/sessions/#{id}/input", %{"content" => "use tool"})

      eventually(fn -> match?({:ok, %{"state" => "awaiting_approval"}}, Agent.status(id)) end)
      :ok = Agent.subscribe(id)

      answered = post(api, "/agent/sessions/#{id}/approvals/call-1", %{"approved" => false})
      assert json_response(answered, 200) == %{"ok" => true}
      assert_receive {:agent_event, ^id, %{"kind" => "turn_end"}}, 2_000

      entries = transcript(api, id)
      result = Enum.find(entries, &(&1["kind"] == "tool_result"))
      assert result["id"] == "call-1"
      refute result["content"] == "probed"
    end

    test "cancel stops a session that is awaiting approval", %{api: api} do
      id = create(api, %{})
      post(api, "/agent/sessions/#{id}/input", %{"content" => "use tool"})
      eventually(fn -> match?({:ok, %{"state" => "awaiting_approval"}}, Agent.status(id)) end)

      assert json_response(post(api, "/agent/sessions/#{id}/cancel"), 200) == %{"ok" => true}

      eventually(fn -> match?({:ok, %{"pending_approvals" => []}}, Agent.status(id)) end)
    end

    test "rejects invalid parameters with 400", %{api: api} do
      for body <- [%{"title" => 5}, %{"title" => "  "}] do
        assert json_response(post(api, "/agent/sessions", body), 400)["ok"] == false
      end

      id = create(api, %{})

      for body <- [
            %{},
            %{"content" => "   "},
            %{"content" => ["hi"]},
            %{"content" => "hi", "lane" => "urgent"}
          ] do
        response = post(api, "/agent/sessions/#{id}/input", body)
        assert json_response(response, 400)["ok"] == false
      end

      for body <- [%{}, %{"approved" => "true"}] do
        response = post(api, "/agent/sessions/#{id}/approvals/call-1", body)
        assert json_response(response, 400)["ok"] == false
      end

      # Nothing rejected reached the engine.
      assert transcript(api, id) |> Enum.filter(&(&1["kind"] == "input")) == []
    end

    test "answers 404 for unknown and malformed session ids", %{api: api} do
      for id <- [@unknown, "nope"] do
        responses = [
          get(api, "/agent/sessions/#{id}"),
          get(api, "/agent/sessions/#{id}/transcript"),
          post(api, "/agent/sessions/#{id}/input", %{"content" => "hi"}),
          post(api, "/agent/sessions/#{id}/approvals/call-1", %{"approved" => true}),
          post(api, "/agent/sessions/#{id}/cancel")
        ]

        for response <- responses do
          assert json_response(response, 404)["ok"] == false
        end
      end
    end
  end

  describe "console LiveView" do
    test "opens a session, sends input and shows the escaped transcript", %{browser: conn} do
      {:ok, view, html} = live(conn, "/console/agents")
      assert html =~ "Agents"
      assert html =~ "New session"

      view |> form("#agent-open-form", %{"title" => "from console"}) |> render_submit()
      "/console/agents?session=" <> id = assert_patch(view)
      assert render(view) =~ "from console"

      view
      |> form("#agent-input-#{id}-0", %{"content" => "<b>hello</b>", "lane" => "follow_up"})
      |> render_submit()

      eventually(fn -> render(view) =~ "scripted reply" end)
      assert render(view) =~ "&lt;b&gt;hello&lt;/b&gt;"
      refute render(view) =~ "<b>hello</b>"
    end

    test "approves a pending tool call and shows its result", %{browser: conn} do
      {:ok, id} = Agent.open_session()
      {:ok, _input_id} = Agent.submit(id, "use tool")
      eventually(fn -> match?({:ok, %{"state" => "awaiting_approval"}}, Agent.status(id)) end)

      {:ok, view, html} = live(conn, "/console/agents?session=#{id}")
      assert html =~ "Pending approvals"

      view |> element("button[phx-value-decision=approve]") |> render_click()

      eventually(fn -> render(view) =~ "probed" end)
      refute render(view) =~ "Pending approvals"
    end

    test "shows an unknown session as unavailable", %{browser: conn} do
      {:ok, _view, html} = live(conn, "/console/agents?session=#{@unknown}")
      assert html =~ "Session unavailable"
    end
  end

  # ------------------------------------------------------------------

  defp put_env(key, value) do
    previous = Application.fetch_env(:cosmo_host, key)
    Application.put_env(:cosmo_host, key, value)

    on_exit(fn ->
      case previous do
        {:ok, old} -> Application.put_env(:cosmo_host, key, old)
        :error -> Application.delete_env(:cosmo_host, key)
      end
    end)
  end

  defp create(api, body) do
    response = post(api, "/agent/sessions", body)
    assert %{"ok" => true, "session_id" => id} = json_response(response, 201)
    assert id =~ ~r/\Aagt-[0-9a-f]{16}\z/
    id
  end

  defp transcript(api, id) do
    json_response(get(api, "/agent/sessions/#{id}/transcript"), 200)["entries"]
  end

  # Engine state changes are asynchronous and not every one is announced.
  defp eventually(check, attempts \\ 200) do
    cond do
      check.() ->
        :ok

      attempts == 0 ->
        flunk("condition not met in time")

      true ->
        receive do
        after
          10 -> eventually(check, attempts - 1)
        end
    end
  end
end
