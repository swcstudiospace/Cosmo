defmodule CosmoHostWeb.Plugs.OperatorAuthTest do
  use CosmoHostWeb.ConnCase, async: false

  import ExUnit.CaptureLog
  import Phoenix.LiveViewTest

  @token "test-operator-token-not-a-real-secret"
  @open_paths ["/", "/health", "/ready"]

  setup do
    path =
      Path.join(
        System.tmp_dir!(),
        "cosmo-operator-token-test-#{System.unique_integer([:positive])}"
      )

    File.write!(path, @token <> "\n")
    File.chmod!(path, 0o600)
    previous = Application.get_env(:cosmo_host, CosmoHost.OperatorSurface, [])
    Application.put_env(:cosmo_host, CosmoHost.OperatorSurface, token_path: path)

    on_exit(fn ->
      Application.put_env(:cosmo_host, CosmoHost.OperatorSurface, previous)
      File.rm(path)
    end)

    %{token_path: path}
  end

  defp bearer(conn, token), do: put_req_header(conn, "authorization", "Bearer " <> token)

  defp basic(conn, password) do
    put_req_header(conn, "authorization", Plug.BasicAuth.encode_basic_auth("any", password))
  end

  defp operator_api_routes do
    for %{verb: verb, path: path} <- Phoenix.Router.routes(CosmoHostWeb.Router),
        path not in @open_paths,
        # Webhooks have their own signature check.
        not String.starts_with?(path, ["/connector", "/console", "/hooks"]) do
      {verb, String.replace(path, ~r/[:*]\w+/, "x")}
    end
  end

  test "a token others can read is refused", %{conn: conn, token_path: path} do
    File.chmod!(path, 0o644)
    assert conn |> bearer(@token) |> get("/connections") |> json_response(404)
  end

  test "health stays open without a token file", %{conn: conn, token_path: path} do
    File.rm!(path)
    assert json_response(get(conn, "/health"), 200)["status"] == "ok"
  end

  test "no operator route exists without a token file", %{conn: conn, token_path: path} do
    File.rm!(path)
    routes = operator_api_routes()
    assert {:post, "/tools/run"} in routes

    for {verb, route} <- routes do
      response = conn |> bearer(@token) |> dispatch(@endpoint, verb, route)

      assert json_response(response, 404) ==
               %{"ok" => false, "error" => "operator surface not configured"}
    end
  end

  test "an empty token file configures nothing", %{conn: conn, token_path: path} do
    File.write!(path, "\n")
    assert json_response(conn |> bearer("") |> post("/tools/run", %{}), 404)
  end

  test "every operator route refuses a missing or wrong token", %{conn: conn} do
    for {verb, route} <- operator_api_routes() do
      assert json_response(dispatch(conn, @endpoint, verb, route), 401)

      response = conn |> bearer("wrong-token") |> dispatch(@endpoint, verb, route)
      assert json_response(response, 401) == %{"ok" => false, "error" => "unauthorized"}
    end
  end

  test "the right token reaches the tool surface without leaking", %{conn: conn} do
    log =
      capture_log(fn ->
        response =
          conn |> bearer(@token) |> post("/tools/run", %{"tool" => "omega_command"})

        assert json_response(response, 422)["error"] =~ "archived"
        refute response.resp_body =~ @token

        refused = conn |> bearer(@token <> "x") |> post("/tools/run", %{})
        refute refused.resp_body =~ @token
      end)

    refute log =~ @token
  end

  test "a principal in the params cannot change the principal", %{conn: conn} do
    response =
      conn
      |> bearer(@token)
      |> post("/harness/op", %{
        "op" => "land",
        "node_id" => "graph/node",
        "evidence_ref" => "",
        "principal" => "consumer"
      })

    assert json_response(response, 422)["refused"] == "empty evidence ref"
  end

  test "a bad receipts limit is a 400", %{conn: conn} do
    for limit <- ["abc", "0", "501", "10x", ["1"]] do
      response =
        conn |> bearer(@token) |> get("/harness/receipts", %{"prefix" => "r", "limit" => limit})

      assert json_response(response, 400)["ok"] == false
    end
  end

  test "the console demands Basic auth", %{conn: conn} do
    for route <- ["/console", "/console/harness"] do
      for request <- [conn, basic(conn, "wrong-token")] do
        response = get(request, route)
        assert response.status == 401
        assert get_resp_header(response, "www-authenticate") == [~s(Basic realm="cosmo")]
        refute response.resp_body =~ @token
      end
    end
  end

  test "the console renders with the token as password", %{conn: conn} do
    {:ok, _view, html} = conn |> basic(@token) |> live("/console")

    assert html =~ "Continuum"
    refute html =~ @token
  end

  test "the console does not exist without a token file", %{conn: conn, token_path: path} do
    File.rm!(path)
    assert conn |> basic(@token) |> get("/console") |> response(404)
  end

  test "rotating the token ends a connected console on its next event", %{
    conn: conn,
    token_path: path
  } do
    {:ok, view, _html} = conn |> basic(@token) |> live("/console")
    File.write!(path, "rotated-token\n")

    assert {:error, {:redirect, %{to: "/"}}} = render_hook(view, "any-event", %{})
  end

  test "rotating the token ends an idle console at its next recheck", %{
    conn: conn,
    token_path: path
  } do
    {:ok, view, _html} = conn |> basic(@token) |> live("/console")

    send(view.pid, :operator_recheck)
    assert render(view) =~ "Continuum"

    File.write!(path, "rotated-token\n")
    send(view.pid, :operator_recheck)
    assert_redirect(view, "/")
  end

  test "the LiveView hook rejects a session without the operator mark" do
    socket = %Phoenix.LiveView.Socket{}

    assert {:halt, _} =
             CosmoHostWeb.Plugs.OperatorAuth.on_mount(:require_operator, %{}, %{}, socket)
  end
end
