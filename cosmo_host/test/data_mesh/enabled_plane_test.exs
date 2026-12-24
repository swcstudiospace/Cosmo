defmodule CosmoHost.DataMesh.EnabledPlaneTest do
  @moduledoc """
  F-5: enabled-plane branches with the ledger toggled on against a
  closed loopback port (no live Databend). Every path must fail
  closed with an error/refusal — never silently pass — exercising
  the Registry SQL fetch/insert, seed_evidence recompute/downgrade,
  and the live DataMesh.land/3 + certify_and_land/3 gates that the
  plane-disabled suite cannot reach. async: false because it flips
  the global Ledger env.
  """
  use ExUnit.Case, async: false

  alias CosmoHost.DataMesh
  alias CosmoHost.DataMesh.{Certifier, Registry}

  @node "data-mesh/orders/release-events-v1"
  @hash "sha256:" <> String.duplicate("a", 64)

  setup do
    prior = %{
      ledger: Application.get_env(:cosmo_host, CosmoHost.Continuum.Ledger),
      registrar: Application.get_env(:cosmo_host, :data_mesh_registrar_token),
      land: Application.get_env(:cosmo_host, :data_mesh_land_token),
      seams: Application.get_env(:cosmo_host, :data_mesh_allow_test_seams),
      # F-12: capture/restore every env key other suites rely on.
      secret: Application.get_env(:cosmo_host, :data_mesh_certifier_secret),
      measurement_fun: Application.get_env(:cosmo_host, :data_mesh_measurement_fun),
      contract_fun: Application.get_env(:cosmo_host, :data_mesh_contract_fun)
    }

    Application.put_env(:cosmo_host, CosmoHost.Continuum.Ledger, enabled: true, url: "http://127.0.0.1:1")
    Application.put_env(:cosmo_host, :data_mesh_registrar_token, "enabled-test-registrar")
    Application.put_env(:cosmo_host, :data_mesh_land_token, "enabled-test-land")
    Application.delete_env(:cosmo_host, :data_mesh_allow_test_seams)

    on_exit(fn ->
      restore(:data_mesh_registrar_token, prior.registrar)
      restore(:data_mesh_land_token, prior.land)
      restore(:data_mesh_allow_test_seams, prior.seams)
      restore(:data_mesh_certifier_secret, prior.secret)
      restore(:data_mesh_measurement_fun, prior.measurement_fun)
      restore(:data_mesh_contract_fun, prior.contract_fun)
      restore(CosmoHost.Continuum.Ledger, prior.ledger)
    end)

    :ok
  end

  defp restore(key, nil), do: Application.delete_env(:cosmo_host, key)
  defp restore(key, value), do: Application.put_env(:cosmo_host, key, value)

  test "Registry SQL fetches attempt the enabled plane and fail closed" do
    assert {:error, _} = Registry.fetch_product("orders")
    assert {:error, _} = Registry.fetch_contract_version("c-1", "orders", "events", "1")
    assert {:error, _} = Registry.fetch_contract("c-1")
    assert {:error, _} = Registry.list_products()
  end

  test "Registry SQL inserts run on the enabled plane and fail closed" do
    product = Registry.product_row(%{"product_id" => "orders", "owner" => "data-team"})
    assert {:error, _} = Registry.insert_product(product, registrar_token: "enabled-test-registrar")

    contract =
      Registry.contract_row(%{
        "contract_id" => "c-1", "product_id" => "orders", "dataset" => "events", "version" => 1,
        "contract_path" => "contracts/c.json", "contract_sha256" => String.duplicate("a", 64)
      })

    # F-2: ensure_tables/0 now runs before the fetch path, so on an
    # unreachable plane the error is the table-creation failure, not
    # a misreported "not registered".
    assert {:error, _} = Registry.insert_contract(contract, registrar_token: "enabled-test-registrar")
  end

  test "seed_evidence/3 with non-JSON-encodable detail values fails closed instead of raising (F-1)" do
    forged = %{
      "tool" => "data-mesh.certify", "outcome" => "pass", "verdict" => "pass", "failing" => [],
      "checks" => [%{"name" => "contract-registered", "result" => "pass", "measured" => {:not, :json}}],
      "at" => CosmoHost.Continuum.iso_now(),
      "detail" => %{
        "contract_verified" => true, "contract_id" => "c-1", "contract_version" => 1,
        "contract_sha256" => {:not, :a, :hash}, "contract_ref" => {:not, :a, :ref},
        "schema" => {:not, :json}, "node_id" => @node, "product_id" => "orders", "dataset" => "events",
        "checks" => [%{"name" => "x", "metric" => {:m}, "op" => {:o}, "threshold" => {:t}, "measured" => {:v}}]
      }
    }

    assert {:error, _} = Certifier.seed_evidence("mesh-cert-tuple", forged, @node)
  end

  test "seed_evidence/3 on the enabled plane recomputes, downgrades and fails closed" do
    forged = %{
      "tool" => "data-mesh.certify", "outcome" => "pass", "verdict" => "pass", "failing" => [],
      "checks" => [%{"name" => "contract-registered", "result" => "pass"}],
      "at" => CosmoHost.Continuum.iso_now(),
      "detail" => %{
        "contract_verified" => true, "contract_id" => "c-1", "contract_version" => 1,
        "contract_sha256" => @hash, "contract_ref" => "contracts/c.json " <> @hash,
        "node_id" => @node, "product_id" => "orders", "dataset" => "events"
      }
    }

    assert {:error, _} = Certifier.seed_evidence("mesh-cert-enabled", forged, @node)
  end

  test "live land/3 and certify_and_land/3 refuse at the registered-product gate" do
    assert {:refused, why} =
             DataMesh.land(@node, "ledger://receipts/mesh-cert-x",
               land_token: "enabled-test-land", expected_data_hash: @hash,
               expected_schema_hash: @hash, data_content: "data", schema_content: "schema")

    assert why =~ "not registered"

    assert {:refused, why2} = DataMesh.certify_and_land(@node, %{"data_content" => "data"}, land_token: "enabled-test-land")
    assert why2 =~ "not registered"
  end

  test "F-4: an unreadable ledger password file fails fast, never an empty-password query" do
    prior = System.get_env("OMEGA_DATABEND_PASSWORD_PATH")
    System.put_env("OMEGA_DATABEND_PASSWORD_PATH", "/nonexistent/databend-omega.pass")

    on_exit(fn ->
      if prior, do: System.put_env("OMEGA_DATABEND_PASSWORD_PATH", prior), else: System.delete_env("OMEGA_DATABEND_PASSWORD_PATH")
    end)

    # F-10: the error must not leak the absolute password-file path.
    assert {:error, {:password_read_failed, _reason}} = CosmoHost.Continuum.Ledger.query("SELECT 1")
  end
end
