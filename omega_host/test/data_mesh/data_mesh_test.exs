defmodule OmegaHost.DataMeshTest do
  @moduledoc """
  The Data Mesh facade + registry (design §1.1, §3, §5): graph-per-
  product identity, node constructors, the only-release-lands rule,
  the append-only registry shape, and version immutability —
  corrections are new version nodes, landed history never reopens.
  """
  use ExUnit.Case, async: true

  alias OmegaHost.Continuum.Machine
  alias OmegaHost.DataMesh
  alias OmegaHost.DataMesh.{Certifier, Registry}

  @product "orders"
  @release "data-mesh/orders/release-events-v1"

  # ----------------------------------------------------------------
  # Identity

  test "graph and node ids follow the design's shapes exactly" do
    assert DataMesh.graph_id(@product) == "data-mesh/orders"
    assert DataMesh.product_node(@product) == "data-mesh/orders/product"
    assert DataMesh.dataset_node(@product, "events") == "data-mesh/orders/dataset-events"
    assert DataMesh.schema_node(@product, "events", 1) == "data-mesh/orders/schema-events-v1"
    assert DataMesh.contract_node(@product, "events", 3) == "data-mesh/orders/contract-events-v3"
    assert DataMesh.release_node(@product, "events", 1) == @release
    assert DataMesh.host_graph() == "data-mesh"
    assert DataMesh.evidence_policy() == "outcome-typed"
  end

  test "node_type, product_of and release_node? parse mesh node ids" do
    assert DataMesh.node_type(DataMesh.product_node(@product)) == "product"
    assert DataMesh.node_type(DataMesh.dataset_node(@product, "events")) == "dataset"
    assert DataMesh.node_type(DataMesh.schema_node(@product, "events", 1)) == "schema"
    assert DataMesh.node_type(DataMesh.contract_node(@product, "events", 1)) == "contract"
    assert DataMesh.node_type(@release) == "release"
    assert DataMesh.node_type("other-graph/node") == nil
    assert DataMesh.product_of(@release) == "orders"
    assert DataMesh.product_of("other-graph/node") == nil
    assert DataMesh.release_node?(@release)
    refute DataMesh.release_node?(DataMesh.product_node(@product))
    assert DataMesh.node_types() == ~w(product dataset schema contract release)
  end

  test "node_spec carries the node type in the machine context's existing title field" do
    spec = DataMesh.node_spec(@release, "mesh-tests")
    assert spec["id"] == @release
    assert spec["title"] == "release: release-events-v1"
    assert spec["owner"] == "mesh-tests"
    # F-81: dataset leaves must not raise in node_type/1 (via node_spec/2).
    assert DataMesh.node_spec(DataMesh.dataset_node(@product, "events"), "mesh-tests")["title"] ==
             "dataset: dataset-events"
  end

  # ----------------------------------------------------------------
  # Only release nodes LAND

  test "land refuses every non-release node type before any guard or driver runs" do
    for node <- [
          DataMesh.product_node(@product),
          DataMesh.dataset_node(@product, "events"),
          DataMesh.schema_node(@product, "events", 1),
          DataMesh.contract_node(@product, "events", 1)
        ] do
      assert {:refused, why} = DataMesh.land(node, "ledger://receipts/whatever")
      assert why =~ "only release nodes LAND"
    end
  end

  test "land refuses an empty ref on a release node" do
    assert {:refused, "empty evidence ref"} = DataMesh.land(@release, "")
    assert {:refused, "empty evidence ref"} = DataMesh.land(@release, nil)
  end

  test "certify_and_land refuses a non-release node before writing anything" do
    assert {:refused, why} = DataMesh.certify_and_land(DataMesh.dataset_node(@product, "events"), %{})
    assert why =~ "only release nodes"
  end

  # ----------------------------------------------------------------
  # Registration (persistence injected — plane-disabled suite)

  test "register_product builds the registry row with the derived graph id" do
    test_pid = self()
    persist = fn row -> send(test_pid, {:persisted, row}); :ok end

    assert {:ok, row} =
             DataMesh.register_product(
               %{"product_id" => "orders", "owner" => "data-team", "domain" => "sales"},
               persist_fun: persist
             )

    assert_received {:persisted, ^row}
    assert row["graph_id"] == "data-mesh/orders"
    assert row["owner"] == "data-team"
    assert row["domain"] == "sales"
    assert row["registered_at"] =~ "T"
  end

  test "register_contract composes contract_ref from the artefact path and its computed sha256" do
    content = ~s({"checks":[{"name":"completeness"}]})
    test_pid = self()
    persist = fn row -> send(test_pid, {:persisted, row}); :ok end

    assert {:ok, row} =
             DataMesh.register_contract(
               %{
                 "contract_id" => "orders-events-quality-v3",
                 "product_id" => "orders",
                 "dataset" => "events",
                 "version" => 3,
                 "contract_path" => "contracts/orders/events-v3.json",
                 "contract_content" => content
               },
               persist_fun: persist
             )

    assert_received {:persisted, ^row}
    assert row["contract_ref"] == "contracts/orders/events-v3.json " <> Certifier.schema_hash(content)
    assert row["version"] == "3"
  end

  # ----------------------------------------------------------------
  # Registry shape: additive DDL, insert-only surface

  test "registry DDL is exactly the two additive tables, IF NOT EXISTS, no alterations" do
    ddl = Registry.ddl()
    assert length(ddl) == 2
    assert Registry.tables() == ["continuum_data_products", "continuum_data_contracts"]

    for stmt <- ddl do
      assert stmt =~ "CREATE TABLE IF NOT EXISTS"
      refute stmt =~ "ALTER"
      refute stmt =~ "DROP"
    end

    assert Enum.at(ddl, 0) =~ "continuum_data_products"
    assert Enum.at(ddl, 1) =~ "continuum_data_contracts"
  end

  test "registry surface is insert-only: no update or delete functions exist" do
    names = Registry.__info__(:functions) |> Enum.map(fn {name, _arity} -> Atom.to_string(name) end)
    assert "insert_product" in names
    assert "insert_contract" in names
    refute Enum.any?(names, &String.starts_with?(&1, "update"))
    refute Enum.any?(names, &String.starts_with?(&1, "delete"))
  end

  test "registry row builders carry the design's columns" do
    product =
      Registry.product_row(%{
        "product_id" => "orders",
        "owner" => "data-team",
        "domain" => "sales",
        "description" => "Order events",
        "registered_at" => "2026-12-24T00:00:00.000Z"
      })

    assert product == %{
             "product_id" => "orders",
             "owner" => "data-team",
             "domain" => "sales",
             "description" => "Order events",
             "graph_id" => "data-mesh/orders",
             "registered_at" => "2026-12-24T00:00:00.000Z"
           }

    content = "{}"
    digest = Base.encode16(:crypto.hash(:sha256, content), case: :lower)

    contract =
      Registry.contract_row(%{
        "contract_id" => "c-1",
        "product_id" => "orders",
        "dataset" => "events",
        "version" => 2,
        "contract_path" => "contracts/c.json",
        "contract_sha256" => digest,
        "contract_content" => content,
        "declared_at" => "2026-12-24T00:00:00.000Z"
      })

    assert contract["contract_ref"] == "contracts/c.json sha256:" <> digest
    assert contract["version"] == "2"

    # F-4: a short/hand-made digest is refused, never composed.
    assert_raise ArgumentError, ~r/64-hex/, fn ->
      Registry.contract_row(%{
        "contract_id" => "c-1",
        "product_id" => "orders",
        "dataset" => "events",
        "version" => 2,
        "contract_path" => "contracts/c.json",
        "contract_sha256" => "abc123"
      })
    end
  end

  # ----------------------------------------------------------------
  # Lifecycle through the facade's pure driver

  test "full release path: proposed → active → gated → active → landed" do
    events = [
      %{"type" => "ACTIVATE"},
      %{"type" => "GATE", "question" => "accept breaking schema?"},
      %{"type" => "GATE_APPROVE", "note" => "accepted"},
      %{"type" => "LAND", "evidenceRef" => "ledger://receipts/mesh-cert-x"}
    ]

    assert {:ok, machine, records} =
             DataMesh.drive_machine(@release, "release: release-events-v1", "mesh-tests", events)

    assert Machine.state(machine) == "landed"
    assert Enum.map(records, & &1["event"]) == ["ACTIVATE", "GATE", "GATE_APPROVE", "LAND"]
    assert machine["context"]["evidenceRef"] == "ledger://receipts/mesh-cert-x"
  end

  test "drive_machine halts at the first refusal with the machine unchanged by it" do
    events = [%{"type" => "ACTIVATE"}, %{"type" => "LAND", "evidenceRef" => ""}]

    assert {:refused, %{"type" => "LAND"}, machine} =
             DataMesh.drive_machine(@release, "release: release-events-v1", "mesh-tests", events)

    assert Machine.state(machine) == "active"
    assert length(Machine.history(machine)) == 1
  end

  # ----------------------------------------------------------------
  # Version immutability: corrections are new nodes

  test "a landed version is immutable and its correction is a new node with its own history" do
    v1 = DataMesh.release_node(@product, "events", 1)
    v2 = DataMesh.correction_release(@product, "events", 1)
    assert v2 == "data-mesh/orders/release-events-v2"
    refute v1 == v2

    {:ok, landed_v1, _} =
      DataMesh.drive_machine(v1, "release: release-events-v1", "mesh-tests", [
        %{"type" => "ACTIVATE"},
        %{"type" => "LAND", "evidenceRef" => "ledger://receipts/mesh-cert-v1"}
      ])

    v1_history = Machine.history(landed_v1)
    assert length(v1_history) == 2

    # Driving the correction (v2) through its own lifecycle leaves
    # v1's history untouched, and v1 itself accepts no event at all.
    {:ok, landed_v2, _} =
      DataMesh.drive_machine(v2, "release: release-events-v2", "mesh-tests", [
        %{"type" => "ACTIVATE"},
        %{"type" => "LAND", "evidenceRef" => "ledger://receipts/mesh-cert-v2"}
      ])

    assert Machine.state(landed_v2) == "landed"
    assert Machine.history(landed_v1) == v1_history

    for event <- Machine.events() do
      payload = Map.merge(%{"type" => event}, %{"evidenceRef" => "ledger://receipts/x", "reason" => "x"})
      assert :refused = Machine.send(landed_v1, payload)
    end

    assert Machine.history(landed_v1) == v1_history
  end

  # F-31/F-38/F-43: land/2 is no longer a self-referential bypass,
  # and registry fetch paths validate before SQL interpolation.
  test "F-31: land/2 without caller content binding is refused" do
    assert {:refused, why} = DataMesh.land(@release, "ledger://receipts/mesh-cert-x")
    assert why =~ "expected_data_hash"
  end

  test "F-47/F-52: owner alone never authorizes or leaks; land/2 is a documented deprecated stub" do
    hash = "sha256:" <> String.duplicate("a", 64)

    assert {:refused, why} =
             DataMesh.land(@release, "ledger://receipts/mesh-cert-x",
               owner: "secret-owner-name",
               expected_data_hash: hash,
               expected_schema_hash: hash
             )

    refute why =~ "secret-owner-name"

    {:docs_v1, _, _, _, _, _, docs} = Code.fetch_docs(DataMesh)
    {{:function, :land, 2}, _, _, %{"en" => doc}, _} = Enum.find(docs, &match?({{:function, :land, 2}, _, _, _, _}, &1))
    assert doc =~ "Deprecated always-refusing stub"
  end

  test "F-49: non-string declared_at is refused as ArgumentError, not a crash" do
    base = %{
      "contract_id" => "c-1",
      "product_id" => "orders",
      "dataset" => "events",
      "version" => 2,
      "contract_path" => "contracts/c.json",
      "contract_sha256" => Base.encode16(:crypto.hash(:sha256, "{}"), case: :lower),
      "contract_content" => "{}"
    }

    # F-7/F-11: dotted product segments parse to nil; digest-smuggling paths are refused.
    assert DataMesh.product_of("data-mesh/./release-x-v1") == nil
    assert DataMesh.node_type("data-mesh/./release-x-v1") == nil
    assert_raise ArgumentError, ~r/contract_path/, fn ->
      Registry.contract_row(Map.put(base, "contract_path", "a sha256:" <> String.duplicate("a", 64)))
    end

    assert_raise ArgumentError, ~r/declared_at/, fn -> Registry.contract_row(Map.put(base, "declared_at", %{"at" => "x"})) end
    assert_raise ArgumentError, ~r/declared_at/, fn -> Registry.contract_row(Map.put(base, "declared_at", ["2026-01-01"])) end
    assert_raise ArgumentError, ~r/declared_at/, fn -> Registry.contract_row(Map.put(base, "declared_at", "bad'quote")) end

    assert {:error, why} =
             DataMesh.register_contract(
               Map.merge(base, %{"contract_content" => ~s({"checks":[]}), "declared_at" => %{"x" => 1}}),
               persist_fun: fn _row -> :ok end
             )

    assert why =~ "declared_at"
  end

  test "F-38: fetch paths reject SQL-metachar segments before querying" do
    assert {:error, why} = Registry.fetch_product("bad'id")
    assert why =~ "invalid"
    assert {:error, _} = Registry.fetch_contract_version("c-1", "orders", "events", "bad'version")
    assert {:error, _} = Registry.fetch_contract("bad;id")
  end

  test "F-72: transition/2 refuses LAND outright; block/2 requires a credential" do
    assert {:refused, why} = DataMesh.transition(@release, %{"type" => "LAND", "evidenceRef" => "ledger://receipts/x"})
    assert why =~ "land/3"
    assert {:refused, why2} = DataMesh.transition(@release, %{"type" => "BLOCK", "reason" => "x"})
    assert why2 =~ "authorization"
    assert {:refused, why3} = DataMesh.block(@release, "x")
    assert why3 =~ "authorization"

    for type <- ["ACTIVATE", "GATE", "GATE_APPROVE", "GATE_REJECT", "HOLD", "RESUME", "REPROPOSE"] do
      assert {:refused, why} = DataMesh.transition(@release, %{"type" => type})
      assert why =~ "authorization"
    end
  end

  test "F-5: transition rejects unknown/malformed types and registrar-only GATE" do
    Application.put_env(:omega_host, :data_mesh_registrar_token, "registrar-secret")
    on_exit(fn -> Application.delete_env(:omega_host, :data_mesh_registrar_token) end)
    assert {:refused, why} = DataMesh.transition(@release, %{}, registrar_token: "registrar-secret")
    assert why =~ "unknown"
    assert {:refused, why2} = DataMesh.transition(@release, %{"type" => "NOPE"}, registrar_token: "registrar-secret")
    assert why2 =~ "unknown"
    assert {:refused, why3} = DataMesh.transition(@release, %{"type" => "GATE"}, registrar_token: "registrar-secret")
    assert why3 =~ "authorization"
  end

  test "F-78: release_node_parts returns an integer version feeding correction_release/3" do
    assert {"orders", "events", 1} = DataMesh.release_node_parts(@release)
    {product, dataset, version} = DataMesh.release_node_parts(@release)
    assert DataMesh.correction_release(product, dataset, version) == "data-mesh/orders/release-events-v2"
    assert DataMesh.correction_release(@product, "events", "1") == "data-mesh/orders/release-events-v2"
  end

  test "F-3: permissive contract registration requires a second approval credential" do
    weak = Jason.encode!(%{"checks" => [%{"name" => "c", "metric" => "completeness_ratio", "op" => ">=", "threshold" => 0.5}]})

    attrs = %{
      "contract_id" => "weak-1",
      "product_id" => "orders",
      "dataset" => "events",
      "version" => 1,
      "contract_path" => "contracts/weak.json",
      "contract_content" => weak
    }

    assert {:error, why} = DataMesh.register_contract(attrs, persist_fun: fn _row -> :ok end)
    assert why =~ "contract approval"

    Application.put_env(:omega_host, :data_mesh_contract_approval_token, "approval-secret")
    on_exit(fn -> Application.delete_env(:omega_host, :data_mesh_contract_approval_token) end)

    assert {:ok, _row} =
             DataMesh.register_contract(attrs, persist_fun: fn _row -> :ok end, contract_approval_token: "approval-secret")
  end
end
