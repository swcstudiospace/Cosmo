defmodule CosmoHost.A2aToolsTest do
  use ExUnit.Case, async: false

  alias CosmoHost.KeptTools

  defmodule Peer do
    @behaviour Plug
    import Plug.Conn

    def init(opts), do: opts

    def call(%{method: "GET", request_path: "/.well-known/agent-card.json"} = conn, _opts) do
      json(conn, %{
        "name" => "Desk",
        "description" => "A test peer",
        "url" => "http://elsewhere.invalid/",
        "skills" => [%{"name" => "echo", "description" => "Echoes"}]
      })
    end

    def call(%{method: "POST", request_path: "/a2a"} = conn, _opts) do
      {:ok, body, conn} = read_body(conn)
      %{"method" => method, "params" => params, "id" => id} = Jason.decode!(body)
      send_probe(conn, method)

      result =
        case method do
          "SendMessage" ->
            [%{"text" => text}] = params["message"]["parts"]
            %{"message" => %{"contextId" => "c1", "parts" => [%{"text" => "heard " <> text}]}}

          "GetTask" ->
            %{
              "id" => params["id"],
              "contextId" => "c1",
              "status" => %{"state" => "TASK_STATE_COMPLETED"},
              "artifacts" => [%{"parts" => [%{"text" => "done"}]}]
            }
        end

      json(conn, %{"jsonrpc" => "2.0", "id" => id, "result" => result})
    end

    def call(%{request_path: "/moved"} = conn, _opts),
      do: conn |> put_resp_header("location", "/a2a") |> send_resp(302, "")

    def call(conn, _opts), do: send_resp(conn, 404, "no")

    defp send_probe(conn, method) do
      headers = {get_req_header(conn, "authorization"), get_req_header(conn, "a2a-version")}
      send(:a2a_probe, {method, headers})
    end

    defp json(conn, body),
      do: conn |> put_resp_content_type("application/json") |> send_resp(200, Jason.encode!(body))
  end

  setup do
    previous = Application.get_env(:cosmo_host, :a2a_agents)
    Process.register(self(), :a2a_probe)

    server =
      start_supervised!({Bandit, plug: Peer, port: 0, ip: {127, 0, 0, 1}, startup_log: false})

    {:ok, {_address, port}} = ThousandIsland.listener_info(server)
    base = "http://127.0.0.1:#{port}"
    System.put_env("COSMO_TEST_A2A_TOKEN", "peer-secret")

    Application.put_env(:cosmo_host, :a2a_agents, %{
      "desk" => %{"url" => base <> "/a2a", "token_env" => "COSMO_TEST_A2A_TOKEN"},
      "moved" => %{"url" => base <> "/moved"},
      "plain" => %{"url" => "http://desk.example/a2a"}
    })

    on_exit(fn ->
      System.delete_env("COSMO_TEST_A2A_TOKEN")

      if previous,
        do: Application.put_env(:cosmo_host, :a2a_agents, previous),
        else: Application.delete_env(:cosmo_host, :a2a_agents)
    end)

    :ok
  end

  defp run!(tool, args) do
    assert {:ok, %{"result" => result}} = KeptTools.run(tool, args)
    result
  end

  defp refused(tool, args) do
    assert {:error, %{"error" => error}} = KeptTools.run(tool, args)
    error
  end

  defp send_args(extra \\ %{}),
    do: Map.merge(%{"agent" => "desk", "message" => "hello", "approved" => true}, extra)

  test "peers are listed by name and a card is read from the configured origin" do
    assert run!("a2a_discover", %{})["agents"] == ["desk", "moved", "plain"]

    card = run!("a2a_discover", %{"agent" => "desk"})
    assert card["name"] == "Desk"
    assert [%{"name" => "echo"}] = card["skills"]
    refute Map.has_key?(card, "url")
  end

  test "a message is sent with the token, and a task is read" do
    reply = run!("a2a_send", send_args())
    assert reply["text"] == "heard hello"
    assert reply["context_id"] == "c1"
    refute inspect(reply) =~ "peer-secret"
    assert_receive {"SendMessage", {["Bearer peer-secret"], ["1.0"]}}

    task = run!("a2a_task", %{"agent" => "desk", "task_id" => "t9"})
    assert task == Map.merge(task, %{"task_id" => "t9", "state" => "TASK_STATE_COMPLETED"})
    assert task["text"] == "done"
  end

  test "sending needs approval, and only configured peers over https are reached" do
    assert refused("a2a_send", send_args(%{"approved" => false})) =~ "approval_required"
    refute_receive {"SendMessage", _}

    assert refused("a2a_send", send_args(%{"agent" => "http://127.0.0.1:1"})) =~ "unknown peer"
    assert refused("a2a_send", send_args(%{"agent" => "plain"})) =~ "https"
    assert refused("a2a_send", send_args(%{"agent" => "moved"})) =~ "answered 302"

    assert "a2a_send" in KeptTools.approval_required_tools()
    assert "a2a_discover" in KeptTools.sensitive_tools()
    assert "a2a_task" in KeptTools.sensitive_tools()
  end

  test "with no peer set, nothing is sent" do
    Application.delete_env(:cosmo_host, :a2a_agents)
    assert run!("a2a_discover", %{})["agents"] == []
    assert refused("a2a_send", send_args()) =~ "a2a_not_configured"
  end
end
