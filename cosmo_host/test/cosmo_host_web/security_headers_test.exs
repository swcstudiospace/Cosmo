defmodule CosmoHostWeb.SecurityHeadersTest do
  use CosmoHostWeb.ConnCase, async: true

  test "browser pages carry a same-origin content security policy", %{conn: conn} do
    [policy] = conn |> get("/") |> get_resp_header("content-security-policy")

    assert policy =~ "default-src 'self'"
    assert policy =~ "frame-ancestors 'none'"
    refute policy =~ "unsafe-eval"
  end
end
