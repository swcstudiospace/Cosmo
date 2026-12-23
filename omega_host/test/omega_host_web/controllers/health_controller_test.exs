defmodule OmegaHostWeb.HealthControllerTest do
  use OmegaHostWeb.ConnCase, async: true

  test "GET /health reports the host up with the native core loaded", %{conn: conn} do
    conn = get(conn, ~p"/health")
    body = json_response(conn, 200)
    assert body["status"] == "ok"
    assert body["app"] == "omega_host"
    assert body["native"] == "loaded"
  end
end
