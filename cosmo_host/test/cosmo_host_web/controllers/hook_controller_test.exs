defmodule CosmoHostWeb.HookControllerTest do
  # The secret files, the allowlists and the default provider are process-global.
  use CosmoHostWeb.ConnCase, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.Journal
  alias CosmoHost.Agent.Provider.Scripted
  alias CosmoHost.DeskCore

  @moduletag :capture_log

  @secret "test-webhook-secret-not-a-real-secret"

  # Plane names an issue by UUID only: its key is asked of the API.
  defmodule PlaneApi do
    @moduledoc false
    @behaviour Plug

    @impl true
    def init(number), do: number

    @impl true
    def call(conn, number) do
      reply =
        case conn.path_info do
          ["api", "v1", "workspaces", "ws", "projects", "p-1"] -> %{identifier: "CORE"}
          [_, _, _, "ws", _, "p-1", "work-items", "i-1"] -> %{sequence_id: number}
        end

      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.send_resp(200, Jason.encode!(reply))
    end
  end

  setup do
    path = Path.join(System.tmp_dir!(), "cosmo-hook-#{System.unique_integer([:positive])}")
    File.write!(path, @secret <> "\n")
    File.chmod!(path, 0o600)
    desk_root = path <> "-desk"

    put_env(CosmoHostWeb.Plugs.WebhookAuth,
      github_secret_path: path,
      plane_secret_path: path <> "-absent"
    )

    put_env(:hooks, github_actors: ["ove"])
    put_env(:agent_provider, Scripted)
    put_env(:desk_root, desk_root)

    on_exit(fn ->
      File.rm(path)
      File.rm_rf!(desk_root)
    end)

    %{number: System.unique_integer([:positive])}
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

  defp signature(body, secret),
    do: "sha256=" <> Base.encode16(:crypto.mac(:hmac, :sha256, secret, body), case: :lower)

  defp deliver(event, payload, secret \\ @secret) do
    body = Jason.encode!(payload)

    build_conn()
    |> put_req_header("content-type", "application/json")
    |> put_req_header("x-github-event", event)
    |> put_req_header("x-hub-signature-256", signature(body, secret))
    |> post("/hooks/github", body)
  end

  defp comment(number, text, extra \\ %{}) do
    Map.merge(
      %{
        "action" => "created",
        "sender" => %{"login" => "ove"},
        "repository" => %{"full_name" => "acme/app"},
        "issue" => %{"number" => number},
        "comment" => %{"id" => System.unique_integer([:positive]), "body" => text}
      },
      extra
    )
  end

  defp say(number, text), do: deliver("issue_comment", comment(number, text))

  defp result(conn), do: json_response(conn, 202)["result"]

  defp session(number, replies, tools \\ []) do
    start_supervised!({Scripted, replies})

    {:ok, id} =
      Agent.open_session(tools: tools, links: [%{system: "github", key: "acme/app##{number}"}])

    :ok = Agent.subscribe(id)
    on_exit(fn -> Agent.cancel(id) end)
    id
  end

  defp records(id, kind) do
    {:ok, records} = Journal.Memory.load(id)
    Enum.filter(records, &(&1["kind"] == kind))
  end

  defp done, do: {:ok, %{stop: "end", text: "done", calls: [], usage: nil}}

  test "a bad or absent signature is a 401 and nothing is journalled", %{number: number} do
    id = session(number, [])
    {:ok, before} = Journal.Memory.load(id)

    assert deliver("issue_comment", comment(number, "go"), "wrong").status == 401

    unsigned =
      build_conn()
      |> put_req_header("content-type", "application/json")
      |> put_req_header("x-github-event", "issue_comment")
      |> post("/hooks/github", Jason.encode!(comment(number, "go")))

    assert unsigned.status == 401
    assert Journal.Memory.load(id) == {:ok, before}
  end

  test "without its secret file a webhook does not exist" do
    conn =
      build_conn()
      |> put_req_header("content-type", "application/json")
      |> post("/hooks/plane", "{}")

    assert conn.status == 404
  end

  test "an account that is not listed is not heard, nor the host's own comment", %{
    number: number
  } do
    id = session(number, [])
    stranger = comment(number, "go", %{"sender" => %{"login" => "mallory"}})

    assert result(deliver("issue_comment", stranger)) == "actor not allowed"
    assert result(say(number, "<!-- cosmo:#{id} -->\n\nSession report")) == "comment"
    assert records(id, "queued") == []
  end

  test "a Plane comment from a listed account reaches the session of its issue", %{number: number} do
    server =
      start_supervised!(
        {Bandit, plug: {PlaneApi, number}, port: 0, ip: {127, 0, 0, 1}, startup_log: false}
      )

    {:ok, {_address, port}} = ThousandIsland.listener_info(server)
    secrets = Application.get_env(:cosmo_host, CosmoHostWeb.Plugs.WebhookAuth)

    put_env(CosmoHostWeb.Plugs.WebhookAuth, plane_secret_path: secrets[:github_secret_path])
    put_env(:tracker, plane: [token: "p", workspace: "ws", api_url: "http://127.0.0.1:#{port}"])
    put_env(:hooks, plane_actors: ["u-1"])
    start_supervised!({Scripted, [done()]})

    {:ok, id} = Agent.open_session(tools: [], links: [%{system: "plane", key: "CORE-#{number}"}])
    :ok = Agent.subscribe(id)
    on_exit(fn -> Agent.cancel(id) end)

    body =
      Jason.encode!(%{
        action: "create",
        activity: %{actor: %{id: "u-1"}},
        data: %{
          id: "c-#{number}",
          issue: "i-1",
          project: "p-1",
          comment_stripped: "please continue"
        }
      })

    hex = :crypto.mac(:hmac, :sha256, @secret, body) |> Base.encode16(case: :lower)

    conn =
      build_conn()
      |> put_req_header("content-type", "application/json")
      |> put_req_header("x-plane-event", "issue_comment")
      |> put_req_header("x-plane-signature", hex)
      |> post("/hooks/plane", body)

    assert result(conn) == "queued for #{id}"
    assert [%{"content" => "please continue", "source" => "operator"}] = records(id, "queued")
  end

  test "a redelivered comment is queued once", %{number: number} do
    id = session(number, [done()])
    payload = comment(number, "please continue")

    assert result(deliver("issue_comment", payload)) == "queued for #{id}"
    assert result(deliver("issue_comment", payload)) == "already handled"

    assert [%{"content" => "please continue", "source" => "operator"}] = records(id, "queued")
  end

  defp deploy do
    %{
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
  end

  defp asks do
    call = %{id: "c1", name: "deploy", args: %{}}
    {:ok, %{stop: "tool_use", text: nil, calls: [call], usage: nil}}
  end

  # A further session on the same issue, after `session/3` started the provider.
  defp another(number, tools \\ []) do
    {:ok, id} =
      Agent.open_session(tools: tools, links: [%{system: "github", key: "acme/app##{number}"}])

    :ok = Agent.subscribe(id)
    on_exit(fn -> Agent.cancel(id) end)
    id
  end

  defp give_up(id) do
    :ok = GenServer.stop(Agent.whereis(id))
    {:ok, records} = Journal.Memory.load(id)
    seq = Enum.max(Enum.map(records, & &1["seq"])) + 1
    :ok = Journal.Memory.append(id, [%{"kind" => "gave_up", "seq" => seq, "turn" => 0}])
  end

  test "an approval delivered twice is recorded once", %{number: number} do
    id = session(number, [asks(), done()], [deploy()])

    {:ok, _input} = Agent.submit(id, "go")
    assert_receive {:agent_event, ^id, %{"event" => "approval_requested"}}, 5_000
    payload = comment(number, "/cosmo approve c1")

    assert result(deliver("issue_comment", payload)) == "answered #{id}"
    assert_receive {:agent_event, ^id, %{"kind" => "turn_end"}}, 5_000
    assert result(deliver("issue_comment", payload)) == "already handled"
    assert [%{"approved" => true}] = records(id, "approval_answer")
  end

  test "a call id two sessions wait on approves neither until one is named", %{number: number} do
    first = session(number, [asks(), asks(), done()], [deploy()])
    second = another(number, [deploy()])

    for id <- [first, second] do
      {:ok, _input} = Agent.submit(id, "go")
      assert_receive {:agent_event, ^id, %{"event" => "approval_requested"}}, 5_000
    end

    assert result(say(number, "/cosmo approve c1")) =~ "more than one session"
    assert records(first, "approval_answer") == []
    assert records(second, "approval_answer") == []

    assert result(say(number, "/cosmo approve #{first} c1")) == "answered #{first}"
    assert_receive {:agent_event, ^first, %{"kind" => "turn_end"}}, 5_000
    assert records(second, "approval_answer") == []
  end

  test "an answer nothing waits for revives no linked session", %{number: number} do
    id = session(number, [])
    give_up(id)
    other = another(number)

    assert result(say(number, "/cosmo approve c9")) == "nothing waits for this answer"
    assert result(say(number, "/cosmo answer q-none yes")) == "nothing waits for this answer"
    assert records(id, "revived") == []
    assert records(other, "approval_answer") == []
    assert Agent.whereis(id) == nil
  end

  test "a link typed in another case is still heard", %{number: number} do
    start_supervised!({Scripted, [done()]})

    {:ok, id} =
      Agent.open_session(tools: [], links: [%{system: "github", key: "Acme/App##{number}"}])

    on_exit(fn -> Agent.cancel(id) end)
    assert result(say(number, "carry on")) == "queued for #{id}"
  end

  test "resume revives a given-up session behind a more recent one", %{number: number} do
    id = session(number, [])
    give_up(id)
    another(number)

    assert result(say(number, "/cosmo resume")) == "resumed #{id}"
    assert is_pid(Agent.whereis(id))
    assert [_] = records(id, "revived")
  end

  test "an issue labelled cosmo twice is one work order" do
    url = "https://github.com/acme/app/issues/5"

    issue = %{
      "title" => "Fix it",
      "body" => "It is broken.",
      "html_url" => url,
      "labels" => [%{"name" => "cosmo"}]
    }

    opened = %{"action" => "opened", "sender" => %{"login" => "ove"}, "issue" => issue}
    labeled = Map.merge(opened, %{"action" => "labeled", "label" => %{"name" => "cosmo"}})

    assert "intake " <> intake = result(deliver("issues", opened))
    assert result(deliver("issues", labeled)) == "intake " <> intake

    assert {:ok, %{"work_order" => %{"intake_id" => ^intake, "links" => [^url]}}} =
             DeskCore.intake_next(%{})

    assert {:ok, %{"work_order" => nil}} = DeskCore.intake_next(%{})
  end
end
