defmodule OmegaHostWeb.ConsoleLiveTest do
  @moduledoc """
  The console face (Wave 6) renders in the test env, where the
  plane bindings and connection clients are disabled by config:
  each page must render its chrome and the surfaces' own
  unavailable states — never crash, never invent data.
  """

  use OmegaHostWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  test "continuum page renders with the ledger's unavailable state", %{conn: conn} do
    {:ok, _view, html} = live(conn, ~p"/console")

    assert html =~ "Omega Prime"
    assert html =~ "Continuum"
    assert html =~ "Needs attention"
    assert html =~ "ledger unavailable"
  end

  test "connections page renders the five clients", %{conn: conn} do
    {:ok, _view, html} = live(conn, ~p"/console/connections")

    assert html =~ "Connections"

    for name <- ["core", "ultrathink", "substrate", "swarm", "realm"] do
      assert html =~ name
    end

    assert html =~ "not probed yet"
  end

  test "harness page renders operations, gates and workpools sections", %{conn: conn} do
    {:ok, _view, html} = live(conn, ~p"/console/harness")

    assert html =~ "Harness"
    assert html =~ "Gates awaiting answer"
    assert html =~ "Swarm workpools"
    assert html =~ "Propose a node"
    assert html =~ "acting principal"
  end

  test "telemetry page renders with the ledger's unavailable state", %{conn: conn} do
    {:ok, _view, html} = live(conn, ~p"/console/telemetry")

    assert html =~ "Telemetry"
    assert html =~ "K13 invocation telemetry"
    assert html =~ "ledger unavailable"
  end
end
