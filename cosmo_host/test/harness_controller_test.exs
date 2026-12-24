defmodule CosmoHostWeb.HarnessControllerTest do
  use CosmoHostWeb.ConnCase, async: true

  test "non-tool harness errors keep faithful detail (not collapsed/truncated)", %{conn: conn} do
    long_op = "nope-" <> String.duplicate("x", 600)
    conn = CosmoHostWeb.HarnessController.op(conn, %{"op" => long_op})
    body = json_response(conn, 422)
    assert body["ok"] == false
    assert body["error"] =~ long_op
  end

  test "run_tool renders a tool envelope", %{conn: conn} do
    conn = CosmoHostWeb.HarnessController.run_tool(conn, %{"tool" => "cron_jobs_list", "args" => %{}})
    body = json_response(conn, 200)
    assert body["tool"] == "cron_jobs_list"
    assert body["ok"] == true
    assert is_binary(body["xml"])
  end
end
