defmodule CosmoHostWeb.PageControllerTest do
  use CosmoHostWeb.ConnCase

  test "GET / leads to the chat surface", %{conn: conn} do
    conn = get(conn, ~p"/")
    assert redirected_to(conn) == ~p"/console/chat"
  end
end
