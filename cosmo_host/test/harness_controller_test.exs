defmodule CosmoHostWeb.HarnessControllerTest do
  use CosmoHostWeb.ConnCase, async: true

  test "non-tool harness errors are bounded and sanitized (not a 600-char leak)", %{conn: conn} do
    long_op = "nope-" <> String.duplicate("x", 600)

    conn =
      CosmoHostWeb.HarnessController.op(assign(conn, :principal, "operator"), %{"op" => long_op})

    body = json_response(conn, 422)
    assert body["ok"] == false
    assert String.length(body["error"]) <= 500
    assert String.valid?(body["error"])
    assert is_binary(Jason.encode!(body))
  end

  test "non-tool harness errors sanitize invalid UTF-8 instead of crashing Jason", %{conn: conn} do
    conn =
      CosmoHostWeb.HarnessController.op(assign(conn, :principal, "operator"), %{
        "op" => "bad" <> <<0xFF, 0xFE>>
      })

    body = json_response(conn, 422)
    assert body["ok"] == false
    assert String.valid?(body["error"])
    assert is_binary(Jason.encode!(body))
  end

  test "op refuses without an authenticated principal; params cannot spoof it (F-5)", %{
    conn: conn
  } do
    conn =
      CosmoHostWeb.HarnessController.op(conn, %{
        "op" => "activate",
        "node_id" => "g/n",
        "principal" => "operator"
      })

    assert json_response(conn, 401)["ok"] == false
  end

  test "op refuses a present-but-nil principal (F-9)", %{conn: conn} do
    conn =
      CosmoHostWeb.HarnessController.op(assign(conn, :principal, nil), %{
        "op" => "activate",
        "node_id" => "g/n"
      })

    assert json_response(conn, 401)["ok"] == false
  end

  test "gate_answer refuses without an authenticated principal; params cannot spoof it (F-6)", %{
    conn: conn
  } do
    conn =
      CosmoHostWeb.HarnessController.gate_answer(conn, %{
        "node_id" => "g/n",
        "decision" => "yes",
        "principal" => "operator"
      })

    assert json_response(conn, 401)["ok"] == false
  end

  test "run_tool renders a tool envelope", %{conn: conn} do
    conn =
      CosmoHostWeb.HarnessController.run_tool(conn, %{"tool" => "cron_jobs_list", "args" => %{}})

    body = json_response(conn, 200)
    assert body["tool"] == "cron_jobs_list"
    assert body["ok"] == true
    assert is_binary(body["xml"])
    # Exact envelope keys at the controller surface (F-2): no
    # unshaped result leak beside tool/ok/result/xml.
    assert Enum.sort(Map.keys(body)) == ["ok", "result", "tool", "xml"]
  end
end

defmodule CosmoHostWeb.HarnessDispatchRoutesTest do
  use CosmoHostWeb.ConnCase, async: false

  @moduletag :tmp_dir

  setup %{tmp_dir: tmp} do
    path = Path.join(tmp, "operator-token")
    File.write!(path, "test-operator-token")
    File.chmod!(path, 0o600)
    previous = Application.fetch_env(:cosmo_host, CosmoHost.OperatorSurface)
    Application.put_env(:cosmo_host, CosmoHost.OperatorSurface, token_path: path)

    on_exit(fn ->
      case previous do
        {:ok, old} -> Application.put_env(:cosmo_host, CosmoHost.OperatorSurface, old)
        :error -> Application.delete_env(:cosmo_host, CosmoHost.OperatorSurface)
      end
    end)
  end

  test "the dispatch routes are operator only and say when there is no ledger", %{conn: conn} do
    assert conn |> get("/dispatches") |> response(401)
    assert conn |> post("/dispatches/dsp-x/cancel") |> response(401)

    operator = put_req_header(conn, "authorization", "Bearer test-operator-token")
    assert operator |> get("/dispatches") |> json_response(503)
    assert operator |> post("/dispatches/dsp-x/cancel") |> json_response(503)
  end
end
