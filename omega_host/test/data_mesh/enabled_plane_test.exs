defmodule OmegaHost.DataMesh.EnabledPlaneTest do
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

  alias OmegaHost.DataMesh
  alias OmegaHost.DataMesh.{Certifier, Registry}

  @node "data-mesh/orders/release-events-v1"
  @hash "sha256:" <> String.duplicate("a", 64)

  setup do
    prior = %{
      ledger: Application.get_env(:omega_host, OmegaHost.Continuum.Ledger),
      registrar: Application.get_env(:omega_host, :data_mesh_registrar_token),
      land: Application.get_env(:omega_host, :data_mesh_land_token),
      seams: Application.get_env(:omega_host, :data_mesh_allow_test_seams)
    }

    Application.put_env(:omega_host, OmegaHost.Continuum.Ledger, enabled: true, url: "http://127.0.0.1:1")
    Application.put_env(:omega_host, :data_mesh_registrar_token, "enabled-test-registrar")
    Application.put_env(:omega_host, :data_mesh_land_token, "enabled-test-land")
    Application.delete_env(:omega_host, :data_mesh_allow_test_seams)

    on_exit(fn ->
      restore(:data_mesh_registrar_token, prior.registrar)
      restore(:data_mesh_land_token, prior.land)
      restore(:data_mesh_allow_test_seams, prior.seams)
      restore(OmegaHost.Continuum.Ledger, prior.ledger)
    end)

    :ok
  end

  defp restore(key, nil), do: Application.delete_env(:omega_host, key)
  defp restore(key, value), do: Application.put_env(:omega_host, key, value)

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
        "contract_path" => "contracts/c.json",
        "contract_sha256" => Base.encode16(:crypto.hash(:sha256, "{}"), case: :lower),
        "contract_content" => "{}"
      })
      |> Map.put("contract_content", "{}")

    # F-3: a ref-only row has no checks/content to screen on the live
    # plane, so the registrar token alone never suffices — the second
    # approval credential is required even though permissiveness is
    # unverifiable; with it the insert proceeds to the plane.
    assert {:error, why0} = Registry.insert_contract(contract, registrar_token: "enabled-test-registrar")
    assert why0 =~ "contract approval"

    Application.put_env(:omega_host, :data_mesh_contract_approval_token, "approval-secret")
    on_exit(fn -> Application.delete_env(:omega_host, :data_mesh_contract_approval_token) end)

    assert {:error, why} =
             Registry.insert_contract(contract,
               registrar_token: "enabled-test-registrar",
               contract_approval_token: "approval-secret"
             )

    assert why =~ "not registered"
  end

  test "seed_evidence/3 on the enabled plane recomputes, downgrades and fails closed" do
    forged = %{
      "tool" => "data-mesh.certify", "outcome" => "pass", "verdict" => "pass", "failing" => [],
      "checks" => [%{"name" => "contract-registered", "result" => "pass"}],
      "at" => OmegaHost.Continuum.iso_now(),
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

  test "F-3: insert_contract of a permissive contract requires approval beyond the registrar token" do
    Application.put_env(:omega_host, :data_mesh_contract_approval_token, "approval-secret")
    on_exit(fn -> Application.delete_env(:omega_host, :data_mesh_contract_approval_token) end)

    contract =
      Registry.contract_row(%{
        "contract_id" => "c-weak", "product_id" => "orders", "dataset" => "events", "version" => 1,
        "contract_path" => "contracts/c.json",
        "contract_sha256" => Base.encode16(:crypto.hash(:sha256, "{}"), case: :lower),
        "contract_content" => "{}"
      })
      |> Map.put("checks", [%{"name" => "c", "metric" => "completeness_ratio", "op" => ">=", "threshold" => 0.5}])
      |> Map.put("contract_content", "{}")

    assert {:error, why} = Registry.insert_contract(contract, registrar_token: "enabled-test-registrar")
    assert why =~ "contract approval"

    assert {:error, why2} =
             Registry.insert_contract(contract, registrar_token: "enabled-test-registrar", contract_approval_token: "approval-secret")

    assert why2 =~ "not registered"
  end

  test "F-6: seed_evidence with non-map detail fails closed instead of raising" do
    forged = %{
      "tool" => "data-mesh.certify", "outcome" => "pass", "verdict" => "pass", "failing" => [],
      "checks" => [], "at" => OmegaHost.Continuum.iso_now(), "detail" => "junk"
    }

    assert {:error, _} = Certifier.seed_evidence("mesh-cert-f6", forged, @node)
  end

  test "F-4: app-env constant measurer ignoring the data is untrusted" do
    Application.put_env(:omega_host, :data_mesh_measurement_fun, fn _data ->
      %{"completeness_ratio" => 0.995, "freshness_minutes" => 12}
    end)

    on_exit(fn -> Application.delete_env(:omega_host, :data_mesh_measurement_fun) end)

    input = %{
      "schema_path" => "schemas/orders/events-v1.json",
      "schema_content" => ~s({"type":"object"}),
      "contract" => %{
        "contract_id" => "orders-events-quality", "product_id" => "orders", "dataset" => "events", "version" => 3,
        "checks" => [
          %{"name" => "completeness", "metric" => "completeness_ratio", "op" => ">=", "threshold" => 0.99},
          %{"name" => "freshness", "metric" => "freshness_minutes", "op" => "<=", "threshold" => 60}
        ]
      },
      "data_content" => "the-data"
    }

    cert = Certifier.certify(input, node_id: @node)
    assert cert["detail"]["measurements_trusted"] == false
  end
end
