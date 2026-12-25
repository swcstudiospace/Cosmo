defmodule CosmoHostWeb.ConnectionControllerTest do
  use CosmoHostWeb.ConnCase, async: false

  @token "test-operator-token-not-a-real-secret"

  setup do
    path =
      Path.join(
        System.tmp_dir!(),
        "cosmo-operator-token-connections-#{System.unique_integer([:positive])}"
      )

    File.write!(path, @token <> "\n")
    File.chmod!(path, 0o600)
    surface = Application.get_env(:cosmo_host, CosmoHost.OperatorSurface, [])
    ledger = Application.get_env(:cosmo_host, CosmoHost.Continuum.Ledger)
    Application.put_env(:cosmo_host, CosmoHost.OperatorSurface, token_path: path)

    # Every ledger query now fails with a tuple reason.
    Application.put_env(:cosmo_host, CosmoHost.Continuum.Ledger,
      enabled: true,
      password_path: "/nonexistent/cosmo-ledger-password"
    )

    on_exit(fn ->
      Application.put_env(:cosmo_host, CosmoHost.OperatorSurface, surface)
      Application.put_env(:cosmo_host, CosmoHost.Continuum.Ledger, ledger)
      File.rm(path)
    end)

    start_supervised!({CosmoHost.Connections.Client, {:core, CosmoHost.TestTransport}})
    :ok
  end

  test "a probe whose recording fails still answers", %{conn: conn} do
    response =
      conn
      |> put_req_header("authorization", "Bearer " <> @token)
      |> post("/connections/probe", %{"name" => "core"})

    assert [%{"probe" => %{"ok" => true}, "continuum" => %{"error" => error}}] =
             json_response(response, 200)["results"]

    assert is_binary(error)
  end
end
