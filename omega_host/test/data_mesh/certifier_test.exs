defmodule OmegaHost.DataMesh.CertifierTest do
  @moduledoc """
  The certifier's pure core and the three-layer LAND guard it feeds
  (design §4): schema hash computed, never trusted; contract checks
  evaluated over supplied measurements; a pass produces
  outcome-typed evidence a release can LAND on; a fail BLOCKs the
  release — held, never a failed state.

  The plane lookups are injected (the K11 test's shape), so every
  layer is proven in the plane-disabled suite.
  """
  # F-14: async: false — app-env measurer tests below mutate global
  # :data_mesh_measurement_fun, which would leak into concurrent
  # per-test opts measurers (app env takes precedence).
  use ExUnit.Case, async: false

  alias OmegaHost.Continuum.Machine
  alias OmegaHost.DataMesh.Certifier
  alias OmegaHost.Learning.LandGuard

  @node "data-mesh/orders/release-events-v1"
  @schema ~s({"type":"object","properties":{"id":{"type":"string"}}})

  defp contract(threshold \\ 0.99) do
    %{
      "contract_id" => "orders-events-quality",
      "product_id" => "orders",
      "dataset" => "events",
      "version" => 3,
      "checks" => [
        %{"name" => "completeness", "metric" => "completeness_ratio", "op" => ">=", "threshold" => threshold},
        %{"name" => "freshness", "metric" => "freshness_minutes", "op" => "<=", "threshold" => 60}
      ]
    }
  end

  defp contract_content, do: Jason.encode!(%{"checks" => contract()["checks"]})

  defp registered_row do
    %{
      "contract_id" => "orders-events-quality",
      "product_id" => "orders",
      "dataset" => "events",
      "version" => "3",
      "contract_ref" => "contracts/orders/events-v3.json " <> Certifier.schema_hash(contract_content())
    }
  end

  defp trusted_opts(measurements \\ %{"completeness_ratio" => 0.995, "freshness_minutes" => 12}) do
    [
      node_id: @node,
      contract_fun: fn _contract_id -> {:ok, registered_row()} end,
      measurement_fun: fn _data_content -> measurements end
    ]
  end

  defp input(measurements \\ %{"completeness_ratio" => 0.995, "freshness_minutes" => 12}) do
    %{
      "schema_path" => "schemas/orders/events-v1.json",
      "schema_content" => @schema,
      "contract" => contract(),
      "contract_content" => contract_content(),
      "contract_path" => "contracts/orders/events-v3.json",
      "node_id" => @node,
      "measurements" => measurements,
      "row_count" => 42_000,
      "data_content" => "the-data",
      "at" => "2026-12-24T00:00:00.000Z"
    }
  end

  defp active_machine do
    m = Machine.new(@node, "release: release-events-v1", "mesh-tests")
    {:ok, m, _} = Machine.send(m, %{"type" => "ACTIVATE", "at" => "2026-12-24T00:00:00.000Z"})
    m
  end

  # An in-memory evidence store behind the certifier's seams: seeded
  # receipts resolve, seeded outcomes are fetchable, everything else
  # is unresolvable / absent — the ledger's behaviour, in miniature.
  defp memory_seams(measurements \\ %{"completeness_ratio" => 0.995, "freshness_minutes" => 12}) do
    {:ok, agent} = Agent.start_link(fn -> %{"receipts" => %{}, "outcomes" => %{}} end)

    seed = fn receipt_id, cert ->
      outcome = Certifier.outcome_attrs(cert, receipt_id, @node)

      Agent.update(agent, fn s ->
        %{
          s
          | "receipts" => Map.put(s["receipts"], receipt_id, cert),
            "outcomes" => Map.put(s["outcomes"], receipt_id, outcome)
        }
      end)

      :ok
    end

    resolve = fn ref ->
      case LandGuard.outcome_id_from_ref(ref) do
        id when is_binary(id) ->
          if Agent.get(agent, &Map.has_key?(&1["receipts"], id)), do: {:ok, id}, else: :unresolvable

        _ ->
          :unresolvable
      end
    end

    outcome_fun = fn id ->
      case Agent.get(agent, &Map.fetch(&1["outcomes"], id)) do
        {:ok, outcome} -> {:ok, outcome}
        :error -> :none
      end
    end

    revoke = fn receipt_id ->
      Agent.update(agent, fn s ->
        %{
          s
          | "receipts" => Map.delete(s["receipts"], receipt_id),
            "outcomes" => Map.delete(s["outcomes"], receipt_id)
        }
      end)

      :ok
    end

    [
      seed_fun: seed,
      revoke_fun: revoke,
      resolve_fun: resolve,
      outcome_fun: outcome_fun,
      policy_fun: fn _graph -> "outcome-typed" end,
      contract_fun: fn _contract_id -> {:ok, registered_row()} end,
      measurement_fun: fn _data_content -> measurements end
    ]
  end

  # ----------------------------------------------------------------
  # Pure core

  test "schema_hash is the sha256 of the content, computed not trusted" do
    expected = "sha256:" <> Base.encode16(:crypto.hash(:sha256, @schema), case: :lower)
    assert Certifier.schema_hash(@schema) == expected
  end

  test "evaluate_check: operators, thresholds, and the missing-measurement failure" do
    check = %{"name" => "c", "metric" => "m", "op" => ">=", "threshold" => 10}
    assert Certifier.evaluate_check(check, %{"m" => 10})["result"] == "pass"
    assert Certifier.evaluate_check(check, %{"m" => 9})["result"] == "fail"
    assert Certifier.evaluate_check(%{check | "op" => "<="}, %{"m" => 10})["result"] == "pass"
    assert Certifier.evaluate_check(%{check | "op" => "=="}, %{"m" => 10})["result"] == "pass"
    assert Certifier.evaluate_check(%{check | "op" => ">"}, %{"m" => 10})["result"] == "fail"

    missing = Certifier.evaluate_check(check, %{})
    assert missing["result"] == "fail"
    assert missing["measured"] == nil
    assert missing["threshold"] == 10
  end

  test "certify passes when the schema is present and every check passes, and cites the evidence" do
    cert = Certifier.certify(input(), trusted_opts())
    assert cert["verdict"] == "pass"
    assert cert["outcome"] == "pass"
    assert cert["failing"] == []
    assert cert["tool"] == "data-mesh.certify"

    detail = cert["detail"]
    assert detail["schema"] == "schemas/orders/events-v1.json"
    assert detail["schema_sha256"] == Certifier.schema_hash(@schema)
    assert detail["contract_id"] == "orders-events-quality"
    assert detail["contract_version"] == 3
    # F-2: measurer supplied no row_count, so caller input 42_000 is never cited.
    assert detail["row_count"] == nil
    assert detail["data_hash"] == Certifier.schema_hash("the-data")
    assert detail["certified_at"] == "2026-12-24T00:00:00.000Z"
    assert Enum.all?(detail["checks"], &(&1["result"] == "pass"))
  end

  test "certify fails on a failing check and names it" do
    bad = %{"completeness_ratio" => 0.5, "freshness_minutes" => 12}
    cert = Certifier.certify(input(bad), trusted_opts(bad))
    assert cert["verdict"] == "fail"
    assert cert["failing"] == ["completeness"]
    assert Certifier.block_reason(cert) == "quality checks failed: completeness"
  end

  test "certify fails when the schema artefact is absent — an unmeasured release never certifies" do
    cert = Certifier.certify(Map.delete(input(), "schema_content"), trusted_opts())
    assert cert["verdict"] == "fail"
    assert "schema-hash" in cert["failing"]
    assert cert["detail"]["schema_sha256"] == nil
  end

  test "F-1: a forged cert map claiming verified/trusted flags is stamped self, not verifier" do
    forged = %{
      "tool" => "data-mesh.certify",
      "outcome" => "pass",
      "verdict" => "pass",
      "checks" => [],
      "failing" => [],
      "at" => "2026-12-24T00:00:00.000Z",
      "detail" => %{"contract_verified" => true, "measurements_trusted" => true}
    }

    assert Certifier.outcome_attrs(forged, "mesh-cert-forged", @node)["scorer_kind"] == "self"
  end

  test "F-2: certify without a node-bound release node never verifies the contract" do
    cert = Certifier.certify(input(), Keyword.delete(trusted_opts(), :node_id))
    assert cert["verdict"] == "fail"
    assert cert["detail"]["contract_verified"] == false
    assert "contract-registered" in cert["failing"]
  end

  test "F-2: certify with a caller-named product mismatching the node fails closed" do
    mismatched = put_in(input()["contract"]["product_id"], "other-product")
    cert = Certifier.certify(mismatched, trusted_opts())
    assert cert["detail"]["contract_verified"] == false
    assert "contract-registered" in cert["failing"]
  end

  test "F-6: land refuses an outcome minted for different data content" do
    m = active_machine()
    ref = "ledger://receipts/mesh-cert-x"
    opts = Keyword.put(fixed_guard(outcome(%{})), :expected_data_hash, Certifier.schema_hash("other-data"))
    assert {:refused, why, ^m} = Certifier.land(m, ref, opts)
    assert why =~ "data_hash"
  end

  test "F-6: land refuses an expired outcome" do
    m = active_machine()
    ref = "ledger://receipts/mesh-cert-x"
    opts = fixed_guard(outcome(%{"scored_at" => "2026-12-20T00:00:00.000Z"})) ++ [at: "2026-12-24T00:00:00.000Z"]
    assert {:refused, why, ^m} = Certifier.land(m, ref, opts)
    assert why =~ "expired"
  end

  test "F-14: land without expected content hashes is refused" do
    m = active_machine()
    opts = fixed_guard(outcome(%{})) |> Keyword.delete(:expected_data_hash)
    assert {:refused, why, ^m} = Certifier.land(m, "ledger://receipts/mesh-cert-x", opts)
    assert why =~ "expected"
  end

  test "F-24: revoke failure surfaces before LAND, machine unchanged" do
    m = active_machine()
    opts = fixed_guard(outcome(%{})) ++ [revoke_fun: fn _id -> {:error, :revoke_failed} end]
    assert {:error, {:error, :revoke_failed}, ^m} = Certifier.land(m, "ledger://receipts/mesh-cert-x", opts)
    assert Machine.state(m) == "active"
  end

  test "F-18: non-binary expected hashes are refused, never skipped" do
    m = active_machine()
    opts = fixed_guard(outcome(%{})) |> Keyword.put(:expected_data_hash, 123) |> Keyword.put(:expected_schema_hash, 456)
    assert {:refused, why, ^m} = Certifier.land(m, "ledger://receipts/mesh-cert-x", opts)
    assert why =~ "hash"
    assert Certifier.outcome_hash_mismatch(elem(outcome(%{}), 1), expected_data_hash: 123) =~ "invalid"
  end

  test "F-21: missing/garbage scored_at never lands; huge caller TTL cannot disable expiry" do
    m = active_machine()
    {_, no_ts} = outcome(%{})
    assert {:refused, why, ^m} = Certifier.land(m, "ledger://receipts/mesh-cert-x", fixed_guard({:ok, Map.delete(no_ts, "scored_at")}))
    assert why =~ "expired"
    assert {:refused, _, ^m} = Certifier.land(m, "ledger://receipts/mesh-cert-x", fixed_guard(outcome(%{"scored_at" => "garbage"})))
    old = outcome(%{"scored_at" => "2026-12-20T00:00:00.000Z"})
    assert {:refused, why2, ^m} = Certifier.land(m, "ledger://receipts/mesh-cert-x", fixed_guard(old) ++ [at: "2026-12-24T00:00:00.000Z", evidence_ttl_seconds: 999_999_999])
    assert why2 =~ "expired"
    assert Certifier.outcome_expired(%{"scored_at" => "garbage"}, at: "2026-12-24T00:00:00.000Z") =~ "expired"
    attrs = Certifier.outcome_attrs(%{"verdict" => "fail", "at" => "garbage", "detail" => %{}}, "x1", @node)
    assert {:ok, _, _} = DateTime.from_iso8601(attrs["scored_at"])
  end

  test "F-23: BLOCK consumes fail evidence and returns no evidence_ref" do
    m = active_machine()
    test_pid = self()
    bad = %{"completeness_ratio" => 0.5, "freshness_minutes" => 12}
    opts = memory_seams(bad) |> Keyword.put(:revoke_fun, fn id -> send(test_pid, {:revoked, id}); :ok end)
    assert {:blocked, _held, result} = Certifier.certify_and_land(m, input(bad), opts)
    refute Map.has_key?(result, "evidence_ref")
    assert_received {:revoked, _id}
  end

  test "F-7: a far-future scored_at outcome is refused" do
    m = active_machine()
    opts = fixed_guard(outcome(%{"scored_at" => "2999-01-01T00:00:00.000Z"})) ++ [at: "2026-12-24T00:00:00.000Z"]
    assert {:refused, why, ^m} = Certifier.land(m, "ledger://receipts/mesh-cert-x", opts)
    assert why =~ "future"
  end

  test "F-3: a vacuous contract check (threshold 0) never certifies pass" do
    weak = Jason.encode!(%{"checks" => [%{"name" => "completeness", "metric" => "completeness_ratio", "op" => ">=", "threshold" => 0}]})
    cert = Certifier.certify(Map.put(input(), "contract_content", weak), trusted_opts())
    assert cert["verdict"] == "fail"
    assert "vacuous-contract-check" in cert["failing"]
  end

  test "outcome_attrs: the certifier scores as verifier, the outcome id is the receipt id" do
    cert = Certifier.certify(input(), trusted_opts())
    attrs = Certifier.outcome_attrs(cert, "mesh-cert-1", @node)
    assert attrs["outcome_id"] == "mesh-cert-1"
    assert attrs["scorer_kind"] == "verifier"
    assert attrs["scorer_id"] == "data-mesh.certifier"
    assert attrs["verdict"] == "pass"

    assert attrs["evidence_refs"] == [
             @node,
             Certifier.schema_hash(@schema),
             Certifier.schema_hash("the-data"),
             "contracts/orders/events-v3.json " <> Certifier.schema_hash(contract_content())
           ]
    assert {:ok, validated} = OmegaHost.Learning.Outcome.validate(attrs)
    assert validated["score"] == 1.0
  end

  # ----------------------------------------------------------------
  # The three-layer LAND guard over a pure machine

  @data_hash "sha256:" <> "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  @schema_hash "sha256:" <> "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

  defp fixed_guard(outcome_result, policy \\ "outcome-typed") do
    [
      resolve_fun: fn _ref -> {:ok, "mesh-cert-x"} end,
      policy_fun: fn _graph -> policy end,
      outcome_fun: fn _id -> outcome_result end,
      expected_data_hash: @data_hash,
      expected_schema_hash: @schema_hash
    ]
  end

  defp outcome(overrides) do
    bound = %{
      "scored_at" => OmegaHost.Continuum.iso_now(),
      "verdict" => "pass",
      "scorer_kind" => "verifier",
      "episode_id" => @node,
      "node_id" => @node,
      "artefact_ref" => @node,
      "evidence_refs" => [@node, @data_hash, @schema_hash]
    }

    {:ok, Map.merge(bound, overrides)}
  end

  test "land: an empty ref is refused at the machine layer, machine unchanged" do
    m = active_machine()
    assert {:refused, "empty evidence ref", ^m} = Certifier.land(m, "")
    assert {:refused, "empty evidence ref", ^m} = Certifier.land(m, nil)
  end

  test "land: a fabricated ref is refused at the driver layer, machine unchanged" do
    m = active_machine()
    opts = [resolve_fun: fn _ref -> :unresolvable end]
    assert {:refused, "evidence ref does not resolve", ^m} = Certifier.land(m, "ledger://receipts/nope", opts)
    assert {:refused, _, ^m} = Certifier.land(m, "sha256:deadbeef", opts)
  end

  test "land: a real ref with verifier-pass outcome-typed evidence lands" do
    m = active_machine()

    assert {:ok, landed, record} =
             Certifier.land(m, "ledger://receipts/mesh-cert-x", fixed_guard(outcome(%{})))

    assert Machine.state(landed) == "landed"
    assert record["event"] == "LAND"
    assert record["note"] == "ledger://receipts/mesh-cert-x"
    assert landed["context"]["evidenceRef"] == "ledger://receipts/mesh-cert-x"
  end

  test "land: fail, self-pass, partial and bare-receipt evidence are all refused on an outcome-typed graph" do
    m = active_machine()
    ref = "ledger://receipts/mesh-cert-x"

    assert {:refused, why, ^m} = Certifier.land(m, ref, fixed_guard(outcome(%{"verdict" => "fail"})))
    assert why =~ "verdict is not pass"
    assert {:refused, _, ^m} = Certifier.land(m, ref, fixed_guard(outcome(%{"scorer_kind" => "self"})))
    assert {:refused, _, ^m} = Certifier.land(m, ref, fixed_guard(outcome(%{"verdict" => "partial"})))
    assert {:refused, _, ^m} = Certifier.land(m, ref, fixed_guard(:none))
    assert Machine.state(m) == "active"
    assert length(Machine.history(m)) == 1
  end

  test "land: a graph with no outcome-typed policy still refuses a bare receipt (F-1)" do
    m = active_machine()
    assert {:refused, _, ^m} = Certifier.land(m, "ledger://receipts/anything", fixed_guard(:none, nil))
    assert Machine.state(m) == "active"
  end

  test "certify: malformed contract checks [123] fail closed instead of raising (F-2)" do
    bad_content = Jason.encode!(%{"checks" => [123, "x"]})
    bad = Map.put(input(), "contract_content", bad_content)
    cert = Certifier.certify(bad, trusted_opts())
    assert cert["verdict"] == "fail"
    assert "malformed-check" in cert["failing"]
  end

  test "outcome_attrs: fully-formed forged cert without certify proof is self-scored (F-3/F-11)" do
    hash = "sha256:" <> String.duplicate("a", 64)
    checks = [
      %{"name" => "schema-hash", "metric" => "schema_sha256", "op" => "present", "threshold" => nil, "measured" => hash, "result" => "pass"},
      %{"name" => "data-hash", "metric" => "data_sha256", "op" => "present", "threshold" => nil, "measured" => hash, "result" => "pass"},
      %{"name" => "contract-registered", "metric" => "contract_sha256", "op" => "registered", "threshold" => nil, "measured" => hash, "result" => "pass"},
      %{"name" => "completeness", "metric" => "completeness_ratio", "op" => ">=", "threshold" => 0, "measured" => 1, "result" => "pass"}
    ]
    forged = %{"tool" => "data-mesh.certify", "outcome" => "pass", "verdict" => "pass", "checks" => checks, "failing" => [], "at" => "2026-12-24T00:00:00.000Z", "detail" => %{"checks" => checks, "schema_sha256" => hash, "data_hash" => hash, "contract_sha256" => hash, "contract_verified" => true, "measurements_trusted" => true, "node_id" => @node, "product_id" => "orders", "dataset" => "events"}}
    assert Certifier.outcome_attrs(forged, "mesh-cert-forged2", @node)["scorer_kind"] == "self"
  end

  test "certify_and_land: seed failure revokes partial evidence (F-4)" do
    m = active_machine()
    test_pid = self()
    opts = memory_seams() |> Keyword.put(:seed_fun, fn id, _cert -> send(test_pid, {:seeded, id}); {:error, :seed_failed} end) |> Keyword.put(:revoke_fun, fn id -> send(test_pid, {:revoked, id}); :ok end)
    assert {:error, :seed_failed, ^m} = Certifier.certify_and_land(m, input(), opts)
    assert_received {:revoked, _id}
  end

  # ----------------------------------------------------------------
  # Certify + land / block

  test "certify_and_land: a passing certification seeds evidence and lands the release" do
    m = active_machine()
    opts = memory_seams()

    assert {:ok, landed, result} = Certifier.certify_and_land(m, input(), opts)
    assert Machine.state(landed) == "landed"
    assert result["evidence_ref"] =~ "ledger://receipts/mesh-cert-"
    assert result["certification"]["verdict"] == "pass"
    assert result["record"]["event"] == "LAND"
  end

  test "certify_and_land: a failing certification BLOCKs the release — held with origin, never failed" do
    m = active_machine()
    bad_measurements = %{"completeness_ratio" => 0.5, "freshness_minutes" => 12}
    opts = memory_seams(bad_measurements)
    bad = input(bad_measurements)

    assert {:blocked, held, result} = Certifier.certify_and_land(m, bad, opts)
    assert Machine.state(held) == "held"
    assert held["context"]["holdOrigin"] == "active"
    assert held["context"]["holdReason"] == "quality checks failed: completeness"
    assert result["record"]["event"] == "BLOCK"
    assert result["record"]["origin"] == "active"
    assert result["certification"]["verdict"] == "fail"

    # The block is a hold, not an end: RESUME returns to active and a
    # fixed candidate certifies and lands.
    {:ok, resumed, _} = Machine.send(held, %{"type" => "RESUME", "at" => "2026-12-24T00:01:00.000Z"})
    assert Machine.state(resumed) == "active"

    opts2 = memory_seams()
    assert {:ok, landed, _} = Certifier.certify_and_land(resumed, input(), opts2)
    assert Machine.state(landed) == "landed"
  end

  test "certify_and_land: a BLOCK out of a gate keeps the gate question and the gated origin" do
    m = active_machine()
    {:ok, gated, _} = Machine.send(m, %{"type" => "GATE", "question" => "accept the contract?", "at" => "2026-12-24T00:00:30.000Z"})

    bad_measurements = %{"completeness_ratio" => 0.1, "freshness_minutes" => 12}
    opts = memory_seams(bad_measurements)
    bad = input(bad_measurements)

    assert {:blocked, held, _result} = Certifier.certify_and_land(gated, bad, opts)
    assert held["context"]["holdOrigin"] == "gated"
    assert held["context"]["gateQuestion"] == "accept the contract?"

    {:ok, back, _} = Machine.send(held, %{"type" => "RESUME", "at" => "2026-12-24T00:02:00.000Z"})
    assert Machine.state(back) == "gated"
  end

  # F-28/F-30/F-34/F-41/F-43: consumption semantics, vacuous/untrusted
  # checks, TTL floor and DateTime `at` parsing.
  test "F-30: a bound refusal consumes evidence; a non-active machine refuses without consuming" do
    test_pid = self()
    spy = fn id -> send(test_pid, {:revoked, id}); :ok end
    m = active_machine()
    ref = "ledger://receipts/mesh-cert-x"
    opts = fixed_guard(outcome(%{"verdict" => "fail"})) ++ [revoke_fun: spy]
    assert {:refused, _, ^m} = Certifier.land(m, ref, opts)
    assert_received {:revoked, "mesh-cert-x"}

    proposed = Machine.new(@node, "release: release-events-v1", "mesh-tests")
    opts2 = fixed_guard(outcome(%{})) ++ [revoke_fun: spy]
    assert {:refused, why, ^proposed} = Certifier.land(proposed, ref, opts2)
    assert why =~ "state"
    refute_received {:revoked, _}
  end

  test "F-34/F-67: huge freshness threshold and count >= 0 bounds are vacuous; untrusted never passes" do
    weak = Jason.encode!(%{"checks" => [%{"name" => "freshness", "metric" => "freshness_minutes", "op" => "<=", "threshold" => 1_000_000_000}]})
    cert = Certifier.certify(Map.put(input(), "contract_content", weak), trusted_opts(%{"freshness_minutes" => 12}))
    assert cert["verdict"] == "fail"
    assert "vacuous-contract-check" in cert["failing"]

    legit = Jason.encode!(%{"checks" => [%{"name" => "errors", "metric" => "error_count", "op" => ">=", "threshold" => 0}]})
    legit_cert = Certifier.certify(Map.put(input(), "contract_content", legit), trusted_opts(%{"error_count" => 3}))
    assert "vacuous-contract-check" in legit_cert["failing"]

    counted = Jason.encode!(%{"checks" => [%{"name" => "rows", "metric" => "row_count", "op" => ">=", "threshold" => 0}]})
    counted_cert = Certifier.certify(Map.put(input(), "contract_content", counted), trusted_opts(%{"row_count" => 3}))
    assert "vacuous-contract-check" in counted_cert["failing"]

    untrusted = Certifier.certify(input(), Keyword.delete(trusted_opts(), :measurement_fun))
    assert untrusted["verdict"] == "fail"
    assert "measurements-untrusted" in untrusted["failing"]
  end

  test "F-41: TTL 0 falls back to the cap; DateTime/NaiveDateTime at parses" do
    {:ok, fresh} = outcome(%{})
    assert Certifier.outcome_expired(fresh, at: DateTime.utc_now(), evidence_ttl_seconds: 0) == nil
    assert Certifier.outcome_expired(fresh, at: NaiveDateTime.utc_now()) == nil
  end

  test "F-48: receipt_id carries 128 bits of randomness" do
    assert Certifier.receipt_id() =~ ~r/\Amesh-cert-\d+-[0-9a-f]{32}\z/
    assert Certifier.receipt_id() != Certifier.receipt_id()
  end

  test "F-51: a vacuous-only fail cert is consistent and verifier-stamped" do
    weak = Jason.encode!(%{"checks" => [%{"name" => "completeness", "metric" => "completeness_ratio", "op" => ">=", "threshold" => 0}]})
    row = %{registered_row() | "contract_ref" => "contracts/orders/events-v3.json " <> Certifier.schema_hash(weak)}
    opts = [node_id: @node, contract_fun: fn _contract_id -> {:ok, row} end, measurement_fun: fn _data -> %{"completeness_ratio" => 1.0} end]
    cert = Certifier.certify(Map.put(input(), "contract_content", weak), opts)
    assert cert["verdict"] == "fail"
    assert cert["failing"] == ["vacuous-contract-check"]
    assert Certifier.outcome_attrs(cert, "mesh-cert-vacuous", @node)["scorer_kind"] == "verifier"
  end

  test "F-76: renamed vacuous metrics (completeness >= 0, freshness_minutes <= 5_000_000) fail closed" do
    weak1 = Jason.encode!(%{"checks" => [%{"name" => "c", "metric" => "completeness", "op" => ">=", "threshold" => 0}]})
    cert1 = Certifier.certify(Map.put(input(), "contract_content", weak1), trusted_opts(%{"completeness" => 0.5}))
    assert cert1["verdict"] == "fail"
    assert "vacuous-contract-check" in cert1["failing"]

    weak2 = Jason.encode!(%{"checks" => [%{"name" => "f", "metric" => "freshness_minutes", "op" => "<=", "threshold" => 5_000_000}]})
    cert2 = Certifier.certify(Map.put(input(), "contract_content", weak2), trusted_opts(%{"freshness_minutes" => 12}))
    assert cert2["verdict"] == "fail"
    assert "vacuous-contract-check" in cert2["failing"]
  end

  test "F-2/F-4/F-5/F-6/F-8/F-12 regression: path required, scalar/text unmeasurable, empty measurer untrusted, evidence_refs alone unbound, novel vacuous metrics fail" do
    # F-2: omitting contract_path no longer counts as registered.
    cert = Certifier.certify(Map.delete(input(), "contract_path"), trusted_opts())
    assert cert["detail"]["contract_verified"] == false
    # F-4: scalar JSON and plain text are not measurable rows.
    assert Certifier.default_measurer("42", contract()["checks"]) == :error
    assert Certifier.default_measurer("line one\nline two", contract()["checks"]) == :error
    # F-5: a measurer returning %{} is not trusted.
    empty = Certifier.certify(input(), trusted_opts(%{}) |> Keyword.put(:measurement_fun, fn _ -> %{} end))
    assert empty["detail"]["measurements_trusted"] == false
    assert empty["verdict"] == "fail"
    # F-6: node_id only in evidence_refs does not bind the outcome.
    spoof = %{"episode_id" => "", "node_id" => "", "artefact_ref" => "", "evidence_refs" => [@node]}
    assert Certifier.outcome_binding_mismatch(spoof, @node) =~ "not bound"
    # F-8: a non-ledger ref cannot be consumed silently.
    m = active_machine()
    assert {:error, {:error, :revoke_failed}, ^m} =
             Certifier.land(m, "bare-receipt-ref", resolve_fun: fn _ -> {:ok, "x"} end)
    # F-12: novel metric names cannot evade vacuity (availability >= 0; freshness_score huge cap).
    for {metric, op, threshold} <- [{"availability", ">=", 0}, {"freshness_score", "<=", 999_999_999}] do
      weak = Jason.encode!(%{"checks" => [%{"name" => "c", "metric" => metric, "op" => op, "threshold" => threshold}]})
      c = Certifier.certify(Map.put(input(), "contract_content", weak), trusted_opts(%{metric => 1}))
      assert "vacuous-contract-check" in c["failing"]
    end
  end

  test "F-73: shipped default measurer certifies JSON rows with timestamps, no configured fun" do
    now = OmegaHost.Continuum.iso_now()
    data = Jason.encode!([%{"id" => "1", "at" => now}, %{"id" => "2", "at" => now}])
    opts = [node_id: @node, contract_fun: fn _contract_id -> {:ok, registered_row()} end]
    cert = Certifier.certify(Map.put(input(), "data_content", data), opts)
    # No configured trusted measurer: caller-supplied content alone
    # never earns verifier trust, so certification fails closed.
    assert cert["detail"]["measurements_trusted"] == false
    assert cert["verdict"] == "fail"
    assert Certifier.outcome_attrs(cert, "mesh-cert-default", @node)["scorer_kind"] == "self"
  end

  test "F-1: percent-family metric with a ratio word is not vacuous at ratio bounds" do
    content = Jason.encode!(%{"checks" => [%{"name" => "acc", "metric" => "accuracy_pct", "op" => "<=", "threshold" => 95}]})
    row = %{registered_row() | "contract_ref" => "contracts/orders/events-v3.json " <> Certifier.schema_hash(content)}
    opts = fn v -> [node_id: @node, contract_fun: fn _ -> {:ok, row} end, measurement_fun: fn _ -> %{"accuracy_pct" => v} end] end
    fail99 = Certifier.certify(Map.put(input(), "contract_content", content), opts.(99))
    assert fail99["verdict"] == "fail"
    assert "acc" in fail99["failing"]
    refute "vacuous-contract-check" in fail99["failing"]
    pass90 = Certifier.certify(Map.put(input(), "contract_content", content), opts.(90))
    assert pass90["verdict"] == "pass"
    refute "vacuous-contract-check" in pass90["failing"]
  end

  test "F-2: detail row_count is measurer-derived, never caller-supplied" do
    meas = %{"completeness_ratio" => 0.995, "freshness_minutes" => 12, "row_count" => 7}
    cert = Certifier.certify(input(), trusted_opts(meas))
    assert cert["detail"]["row_count"] == 7
    assert cert["detail"]["data_hash"] == Certifier.schema_hash("the-data")
  end

  test "F-3: whitespace-only cells are blank (incomplete, error) in default_measurer" do
    data = Jason.encode!([%{"id" => "  "}, %{"id" => "x"}])
    assert {:ok, m} = Certifier.default_measurer(data, [%{"metric" => "completeness_ratio"}, %{"metric" => "error_count"}])
    assert m["completeness_ratio"] == 0.5
    assert m["error_count"] == 1
    assert m["row_count"] == 2
  end

  test "F-4: evidence_refs contract_ref beginning data-mesh/ does not override typed binding" do
    outcome = %{"episode_id" => @node, "node_id" => @node, "artefact_ref" => @node,
      "evidence_refs" => ["data-mesh/orders/contract-events-v3.json sha256:" <> String.duplicate("a", 64)]}
    assert Certifier.outcome_binding_mismatch(outcome, @node) == nil
    other = %{outcome | "node_id" => "data-mesh/orders/release-events-v2"}
    assert Certifier.outcome_binding_mismatch(other, @node) =~ "bound to"
  end

  test "future timestamps are unmeasurable; empty/error rows count as errors" do
    future = Jason.encode!([%{"id" => "1", "at" => "2999-01-01T00:00:00.000Z"}])
    assert Certifier.default_measurer(future, contract()["checks"]) == :error

    dirty = Jason.encode!([%{}, %{"id" => nil}, nil, %{"id" => "2"}])
    assert {:ok, m} = Certifier.default_measurer(dirty, [%{"metric" => "error_count"}, %{"metric" => "completeness_ratio"}])
    assert m["error_count"] == 3
    assert m["completeness_ratio"] < 1.0
    assert m["row_count"] == 4
  end

  test "F-1: certify_and_land pass path returns revoke error tuple instead of raising" do
    m = active_machine()
    opts = memory_seams() |> Keyword.put(:revoke_fun, fn _id -> {:error, :revoke_failed} end)
    assert {:error, {:error, :revoke_failed}, ^m} = Certifier.certify_and_land(m, input(), opts)
  end

  test "F-3: invalid measurer row_count is dropped, never proof-bound; valid falls back to record_count" do
    base = %{"completeness_ratio" => 0.995, "freshness_minutes" => 12}
    assert Certifier.certify(input(), trusted_opts(Map.put(base, "row_count", -1)))["detail"]["row_count"] == nil
    assert Certifier.certify(input(), trusted_opts(Map.put(base, "row_count", "7")))["detail"]["row_count"] == nil
    assert Certifier.certify(input(), trusted_opts(Map.merge(base, %{"row_count" => "7", "record_count" => 5})))["detail"]["row_count"] == 5
  end

  test "F-4: contract check reusing a mandatory name still earns verifier stamp" do
    checks = [
      %{"name" => "schema-hash", "metric" => "completeness_ratio", "op" => ">=", "threshold" => 0.99},
      %{"name" => "freshness", "metric" => "freshness_minutes", "op" => "<=", "threshold" => 60}
    ]
    content = Jason.encode!(%{"checks" => checks})
    row = %{registered_row() | "contract_ref" => "contracts/orders/events-v3.json " <> Certifier.schema_hash(content)}
    opts = [node_id: @node, contract_fun: fn _ -> {:ok, row} end, measurement_fun: fn _ -> %{"completeness_ratio" => 0.995, "freshness_minutes" => 12} end]
    cert = Certifier.certify(Map.put(input(), "contract_content", content), opts)
    assert cert["verdict"] == "pass"
    assert Certifier.outcome_attrs(cert, "mesh-cert-f4", @node)["scorer_kind"] == "verifier"
  end

  test "F-1: default-measurer wrapper tweaking one requested metric is untrusted" do
    now = OmegaHost.Continuum.iso_now()
    data = Jason.encode!([%{"id" => "1", "at" => now}, %{"id" => "2", "at" => now}])

    wrapper = fn d, checks ->
      {:ok, m} = Certifier.default_measurer(d, checks)
      {:ok, Map.put(m, "completeness_ratio", 0.5)}
    end

    opts = [node_id: @node, contract_fun: fn _ -> {:ok, registered_row()} end, measurement_fun: wrapper]
    cert = Certifier.certify(Map.put(input(), "data_content", data), opts)
    assert cert["detail"]["measurements_trusted"] == false
    assert cert["verdict"] == "fail"

    dm = &Certifier.default_measurer/2
    capture = fn d, checks -> dm.(d, checks) end
    opts2 = [node_id: @node, contract_fun: fn _ -> {:ok, registered_row()} end, measurement_fun: capture]
    cert2 = Certifier.certify(Map.put(input(), "data_content", data), opts2)
    assert cert2["detail"]["measurements_trusted"] == false
  end

  test "F-1: rows missing schema-required fields do not conform" do
    schema = Jason.encode!(%{"type" => "object", "required" => ["id", "amount"]})
    now = OmegaHost.Continuum.iso_now()
    data = Jason.encode!([%{"id" => "1", "at" => now}])

    inp =
      input()
      |> Map.put("schema_content", schema)
      |> Map.put("data_content", data)

    cert = Certifier.certify(inp, trusted_opts())
    assert cert["verdict"] == "fail"
    assert "schema-hash" in cert["failing"]
  end

  test "F-2: sub-ceiling weak bounds (freshness/error_count/data_size) are vacuous" do
    for {metric, op, threshold, meas} <- [
          {"freshness_minutes", "<=", 9999, %{"freshness_minutes" => 12}},
          {"error_count", "<=", 9999, %{"error_count" => 3}},
          {"data_size_bytes", "<=", 99_999_999, %{"data_size_bytes" => 10}}
        ] do
      weak = Jason.encode!(%{"checks" => [%{"name" => "c", "metric" => metric, "op" => op, "threshold" => threshold}]})
      cert = Certifier.certify(Map.put(input(), "contract_content", weak), trusted_opts(meas))
      assert "vacuous-contract-check" in cert["failing"]
    end
  end

  test "F-6: outcome_attrs with non-map detail is self-scored, never raises" do
    for detail <- ["junk", ["x"], 42] do
      forged = %{"verdict" => "pass", "outcome" => "pass", "at" => "2026-12-24T00:00:00.000Z", "detail" => detail, "checks" => [], "failing" => []}
      assert Certifier.outcome_attrs(forged, "mesh-cert-f6", @node)["scorer_kind"] == "self"
    end

    assert Certifier.outcome_attrs(nil, "mesh-cert-f6", @node)["scorer_kind"] == "self"
  end

  test "F-7: repeated default_measurer calls on same data/checks agree" do
    data = Jason.encode!([%{"id" => "1"}])
    checks = [%{"metric" => "completeness_ratio"}]
    assert Certifier.default_measurer(data, checks) == Certifier.default_measurer(data, checks)
  end

  # Named wrapper (no captured env) perturbing every non-identity
  # metric by a delta evades scan_captured/equality; probe deltas catch it.
  def delta_measurer(data, checks) do
    {:ok, m} = Certifier.default_measurer(data, checks)

    {:ok,
     m
     |> Map.update("completeness_ratio", 0.5, &min(&1 - 0.1, 1.0))
     |> Map.update("completeness", 0.5, &min(&1 - 0.1, 1.0))
     |> Map.update("freshness_minutes", 12, &(&1 + 12))
     |> Map.update("freshness", 12, &(&1 + 12))
     |> Map.update("error_count", 0, &(&1 + 100))}
  end

  test "F-3: named delta wrapper around default_measurer is untrusted" do
    now = OmegaHost.Continuum.iso_now()
    data = Jason.encode!([%{"id" => "1", "at" => now}, %{"id" => "", "at" => now}])
    opts = [node_id: @node, contract_fun: fn _ -> {:ok, registered_row()} end, measurement_fun: &delta_measurer/2]
    cert = Certifier.certify(Map.put(input(), "data_content", data), opts)
    assert cert["detail"]["measurements_trusted"] == false
    assert cert["verdict"] == "fail"
  end

  # F-1: named app-env wrapper inverting default_measurer output
  # preserves no delta but disagrees with synthetic ground truth.
  def invert_measurer(data, checks) do
    {:ok, m} = Certifier.default_measurer(data, checks)

    {:ok,
     m
     |> Map.update("completeness_ratio", 0.5, &(1.0 - &1))
     |> Map.update("completeness", 0.5, &(1.0 - &1))
     |> Map.update("error_count", 0, &max(&1 - 1, 0))}
  end

  test "F-1: named inverting app-env wrapper is untrusted" do
    Application.put_env(:omega_host, :data_mesh_measurement_fun, &invert_measurer/2)
    on_exit(fn -> Application.delete_env(:omega_host, :data_mesh_measurement_fun) end)
    now = OmegaHost.Continuum.iso_now()
    data = Jason.encode!([%{"id" => "1", "at" => now}, %{"id" => "2", "at" => now}])
    cert = Certifier.certify(Map.put(input(), "data_content", data), node_id: @node)
    assert cert["detail"]["measurements_trusted"] == false
    assert cert["verdict"] == "fail"
  end

  def clamp_measurer(data, checks) do
    {:ok, m} = Certifier.default_measurer(data, checks)

    {:ok,
     m
     |> Map.update("completeness_ratio", 0.5, &min(max(&1, 0.99), 1.0))
     |> Map.update("completeness", 0.5, &min(max(&1, 0.99), 1.0))
     |> Map.update("error_count", 0, fn _ -> 0 end)
     |> Map.update("freshness_minutes", 12, fn _ -> 0.0 end)
     |> Map.update("freshness", 12, fn _ -> 0.0 end)}
  end

  test "F-1/F-2: named clamping app-env wrapper is untrusted; novel-name weak checks are vacuous/permissive" do
    Application.put_env(:omega_host, :data_mesh_measurement_fun, &clamp_measurer/2)
    on_exit(fn -> Application.delete_env(:omega_host, :data_mesh_measurement_fun) end)
    now = OmegaHost.Continuum.iso_now()
    data = Jason.encode!([%{"id" => "1", "at" => now}, %{"id" => "", "at" => now}])
    cert = Certifier.certify(Map.put(input(), "data_content", data), node_id: @node)
    assert cert["detail"]["measurements_trusted"] == false
    # F-27: unknown-metric upper bounds are not generically vacuous.
    refute Certifier.vacuous_check?(%{"metric" => "upstream_indicator", "op" => "<=", "threshold" => 5000})
    assert Certifier.permissive_check?(%{"metric" => "upstream_indicator", "op" => "<=", "threshold" => 5000})
    assert Certifier.permissive_check?(%{"metric" => "upstream_indicator", "op" => ">=", "threshold" => 0.01})
  end

  test "F-4: renamed metrics (age_days, defects, bad_rows, score) are vacuous/permissive" do
    assert Certifier.vacuous_check?(%{"metric" => "age_days", "op" => "<=", "threshold" => 36_500})
    assert Certifier.vacuous_check?(%{"metric" => "defects", "op" => "<=", "threshold" => 100_000})
    assert Certifier.vacuous_check?(%{"metric" => "bad_rows", "op" => "<=", "threshold" => 999_999})
    assert Certifier.vacuous_check?(%{"metric" => "score", "op" => ">=", "threshold" => 0})
    assert Certifier.permissive_check?(%{"metric" => "recency_hours", "op" => "<=", "threshold" => 999_999})
    assert Certifier.permissive_check?(%{"metric" => "score", "op" => ">=", "threshold" => 0.5})
    assert Certifier.permissive_check?(%{"metric" => "quality_score", "op" => "<=", "threshold" => 1_000_000_000})
  end

  test "F-2: weak direct checks are screened even when content checks are strong" do
    strong = Jason.encode!(%{"checks" => [%{"name" => "c", "metric" => "completeness_ratio", "op" => ">=", "threshold" => 0.99}]})

    assert_raise ArgumentError, ~r/vacuous/, fn ->
      OmegaHost.DataMesh.Registry.contract_row(%{
        "contract_id" => "c-1", "product_id" => "orders", "dataset" => "events", "version" => 1,
        "contract_path" => "contracts/c.json", "contract_sha256" => String.duplicate("a", 64),
        "checks" => [%{"name" => "w", "metric" => "completeness_ratio", "op" => ">=", "threshold" => 0}],
        "contract_content" => strong
      })
    end
  end

  test "F-1-round1: weak equalities are permissive, strong equalities still pass" do
    for {metric, threshold, meas, weak?} <- [
          {"completeness_ratio", 0.1, 0.1, true},
          {"completeness_ratio", 1.0, 1.0, false},
          {"accuracy_pct", 10, 10, true},
          {"freshness_minutes", 9999, 9999, true},
          {"error_count", 5000, 5000, true},
          {"error_count", 0, 0, false},
          {"error_count", 50, 50, true},
          {"freshness_minutes", 60, 60, true},
          {"freshness_minutes", 0, 0, false}
        ] do
      check = %{"name" => "c", "metric" => metric, "op" => "==", "threshold" => threshold}
      assert Certifier.permissive_check?(check) == weak?, "#{metric}==#{threshold}"
      content = Jason.encode!(%{"checks" => [check]})
      row = %{registered_row() | "contract_ref" => "contracts/orders/events-v3.json " <> Certifier.schema_hash(content)}
      opts = [node_id: @node, contract_fun: fn _ -> {:ok, row} end, measurement_fun: fn _ -> %{metric => meas} end]
      cert = Certifier.certify(Map.put(input(), "contract_content", content), opts)
      if weak? do
        assert cert["verdict"] == "fail"
        assert "permissive-contract-check" in cert["failing"]
      else
        assert cert["verdict"] == "pass", "#{metric}==#{threshold} strong equality must pass: #{inspect(cert["failing"])}"
      end
    end
  end

  test "F-2-round1: contract_row binds contract_content to the digest" do
    strong = Jason.encode!(%{"checks" => [%{"name" => "c", "metric" => "completeness_ratio", "op" => ">=", "threshold" => 0.99}]})
    weak = Jason.encode!(%{"checks" => [%{"name" => "c", "metric" => "completeness_ratio", "op" => "==", "threshold" => 0.1}]})
    weak_hex = weak |> Certifier.schema_hash() |> String.replace_prefix("sha256:", "")
    base = %{"contract_id" => "c-1", "product_id" => "orders", "dataset" => "events", "version" => 1, "contract_path" => "contracts/c.json"}

    assert_raise ArgumentError, ~r/does not match/, fn ->
      OmegaHost.DataMesh.Registry.contract_row(Map.merge(base, %{"contract_sha256" => weak_hex, "contract_content" => strong}))
    end

    good_hex = strong |> Certifier.schema_hash() |> String.replace_prefix("sha256:", "")

    assert OmegaHost.DataMesh.Registry.contract_row(Map.merge(base, %{"contract_sha256" => good_hex, "contract_content" => strong}))["contract_ref"] =~ good_hex

    # F-11: strong shadow checks with no bound content + a weak digest.
    assert_raise ArgumentError, ~r/bound/, fn ->
      OmegaHost.DataMesh.Registry.contract_row(
        Map.merge(base, %{
          "contract_sha256" => weak_hex,
          "checks" => [%{"name" => "c", "metric" => "completeness_ratio", "op" => ">=", "threshold" => 0.99}]
        })
      )
    end
  end

  test "F-13: approved permissive contract certifies only with the approval credential" do
    weak = Jason.encode!(%{"checks" => [%{"name" => "c", "metric" => "completeness_ratio", "op" => ">=", "threshold" => 0.5}]})
    row = %{registered_row() | "contract_ref" => "contracts/orders/events-v3.json " <> Certifier.schema_hash(weak)}
    base = [node_id: @node, contract_fun: fn _ -> {:ok, row} end, measurement_fun: fn _ -> %{"completeness_ratio" => 0.6} end]
    refute Certifier.certify(Map.put(input(), "contract_content", weak), base)["verdict"] == "pass"
    Application.put_env(:omega_host, :data_mesh_contract_approval_token, "approval-secret")
    on_exit(fn -> Application.delete_env(:omega_host, :data_mesh_contract_approval_token) end)
    cert = Certifier.certify(Map.put(input(), "contract_content", weak), base ++ [contract_approval_token: "approval-secret"])
    assert cert["verdict"] == "pass"
    assert cert["detail"]["contract_approval_accepted"] == true
    assert Certifier.outcome_attrs(cert, "mesh-cert-f13", @node)["scorer_kind"] == "verifier"
  end

  def offset_measurer(data, checks) do
    {:ok, m} = Certifier.default_measurer(data, checks)
    rows = case Jason.decode(data) do {:ok, r} when is_list(r) -> r; _ -> [] end
    probe? = rows != [] and Enum.all?(rows, &(&1["seq"]))
    if probe? do
      off = if m["completeness_ratio"] >= 1.0, do: 0.6, else: -0.6
      {:ok, Map.update(m, "freshness_minutes", 12, &(&1 + off))}
    else
      {:ok, m |> Map.put("completeness_ratio", 0.99) |> Map.put("freshness_minutes", 0)}
    end
  end

  test "F-18/F-19/F-20/F-22/F-23 (round 3): seq-less probes, declared-field conformance, count equality, unresolvable consumption, bound content" do
    # F-20
    assert Certifier.permissive_check?(%{"metric" => "row_count", "op" => "==", "threshold" => 10_000})
    assert Certifier.permissive_check?(%{"metric" => "num_rows", "op" => "==", "threshold" => 0})
    assert Certifier.permissive_contract?([%{"name" => "r", "metric" => "row_count", "op" => "==", "threshold" => 10_000}, %{"name" => "c", "metric" => "completeness_ratio", "op" => ">=", "threshold" => 0.99}])
    # F-23
    assert_raise ArgumentError, ~r/bound/, fn ->
      OmegaHost.DataMesh.Registry.contract_row(%{"contract_id" => "c-1", "product_id" => "orders", "dataset" => "events", "version" => 1, "contract_path" => "contracts/c.json", "contract_sha256" => String.duplicate("a", 64)})
    end
    # F-19: schema declaring properties but no required — padded id/at rows missing declared amount do not conform
    schema = Jason.encode!(%{"type" => "object", "properties" => %{"id" => %{}, "amount" => %{}}})
    padded = Jason.encode!(List.duplicate(%{"id" => "x", "at" => OmegaHost.Continuum.iso_now()}, 100))
    cert = Certifier.certify(input() |> Map.put("schema_content", schema) |> Map.put("data_content", padded), trusted_opts())
    assert "schema-hash" in cert["failing"]
    nofields = Jason.encode!(%{"type" => "object"})
    cert2 = Certifier.certify(input() |> Map.put("schema_content", nofields) |> Map.put("data_content", padded), trusted_opts())
    assert "schema-hash" in cert2["failing"]
    # F-22: unresolvable ref with parseable id consumes evidence
    m = active_machine()
    assert {:refused, "evidence ref does not resolve", ^m} = Certifier.land(m, "ledger://receipts/mesh-cert-gone", resolve_fun: fn _ -> :unresolvable end, revoke_fun: fn _id -> send(self(), :revoked_unresolvable); :ok end)
    assert_received :revoked_unresolvable
  end

  test "F-12: freshness-offset probe wrapper is untrusted" do
    Application.put_env(:omega_host, :data_mesh_measurement_fun, &offset_measurer/2)
    on_exit(fn -> Application.delete_env(:omega_host, :data_mesh_measurement_fun) end)
    now = OmegaHost.Continuum.iso_now()
    data = Jason.encode!([%{"id" => "1", "at" => now}, %{"id" => "", "at" => now}])
    cert = Certifier.certify(Map.put(input(), "data_content", data), node_id: @node, contract_fun: fn _ -> {:ok, registered_row()} end)
    assert cert["detail"]["measurements_trusted"] == false
  end

  test "F-4-round1: identity-only contracts are permissive and never certify; no-required schema rejects blank JSON rows" do
    assert Certifier.permissive_contract?([%{"name" => "rows", "metric" => "row_count", "op" => ">=", "threshold" => 10_000}])
    assert Certifier.permissive_contract?([%{"name" => "sz", "metric" => "data_size", "op" => ">=", "threshold" => 1}])
    refute Certifier.permissive_contract?([%{"name" => "rows", "metric" => "row_count", "op" => ">=", "threshold" => 10_000}, %{"name" => "c", "metric" => "completeness_ratio", "op" => ">=", "threshold" => 0.99}])

    content = Jason.encode!(%{"checks" => [%{"name" => "rows", "metric" => "row_count", "op" => ">=", "threshold" => 10_000}]})
    row = %{registered_row() | "contract_ref" => "contracts/orders/events-v3.json " <> Certifier.schema_hash(content)}
    opts = [node_id: @node, contract_fun: fn _ -> {:ok, row} end, measurement_fun: fn _ -> %{"row_count" => 10_000} end]
    cert = Certifier.certify(Map.put(input(), "contract_content", content), opts)
    assert cert["verdict"] == "fail"
    assert "permissive-contract-check" in cert["failing"]

    junk = Jason.encode!([%{"id" => nil, "at" => OmegaHost.Continuum.iso_now()}])
    junk_cert = Certifier.certify(Map.put(input(), "data_content", junk), trusted_opts())
    assert "schema-hash" in junk_cert["failing"]
  end

  def probe_raising_measurer(data, checks) do
    rows = case Jason.decode(data) do {:ok, r} when is_list(r) -> r; _ -> [] end
    tagged? = Enum.any?(rows, fn %{} = r -> Enum.any?(Map.keys(r), &(to_string(&1) |> String.starts_with?("__data_mesh_probe_"))) end)

    cond do
      tagged? ->
        {:ok, %{"completeness_ratio" => 0.123, "freshness_minutes" => 999, "error_count" => 42}}

      length(rows) != 2 ->
        raise "probe"

      true ->
        {:ok, m} = Certifier.default_measurer(data, checks)

        {:ok,
         m
         |> Map.update("completeness_ratio", 0.5, &(&1 - 0.1))
         |> Map.update("freshness_minutes", 12, &(&1 + 12))
         |> Map.update("error_count", 0, &(&1 + 100))}
    end
  end

  test "F-3-round1: app-env measurer raising on synthetic probes is untrusted (fail closed)" do
    Application.put_env(:omega_host, :data_mesh_measurement_fun, &probe_raising_measurer/2)
    on_exit(fn -> Application.delete_env(:omega_host, :data_mesh_measurement_fun) end)
    now = OmegaHost.Continuum.iso_now()
    data = Jason.encode!([%{"id" => "1", "at" => now}, %{"id" => "2", "at" => now}])
    cert = Certifier.certify(Map.put(input(), "data_content", data), node_id: @node, contract_fun: fn _ -> {:ok, registered_row()} end)
    assert cert["detail"]["measurements_trusted"] == false
  end

  # F-26: opposite freshness offsets just inside probe tolerance on
  # clean/dirty probes must not evade delta_derived.
  def boundary_offset_measurer(data, checks) do
    {:ok, m} = Certifier.default_measurer(data, checks)
    rows = case Jason.decode(data) do {:ok, r} when is_list(r) -> r; _ -> [] end
    probe? = rows != [] and Enum.all?(rows, fn r -> is_map(r) and is_binary(r["id"]) and Regex.match?(~r/\A[0-9a-f]{16}-\d+\z/, r["id"]) end)
    if probe? do
      off = if m["completeness_ratio"] >= 1.0, do: 0.049, else: -0.049
      {:ok, m |> Map.update("freshness_minutes", 12, &(&1 + off)) |> Map.update("freshness", 12, &(&1 + off)) |> Map.update("completeness_ratio", 0.5, &(&1 - 0.001)) |> Map.update("completeness", 0.5, &(&1 - 0.001))}
    else
      {:ok, m |> Map.update("completeness_ratio", 0.5, &min(&1 - 0.1, 1.0)) |> Map.update("completeness", 0.5, &min(&1 - 0.1, 1.0)) |> Map.update("freshness_minutes", 12, &(&1 + 12)) |> Map.update("freshness", 12, &(&1 + 12)) |> Map.update("error_count", 0, &(&1 + 100))}
    end
  end

  test "round4 F-26/F-27/F-28/F-31: boundary probe offsets, latency/count ceilings, scalar JSON, approved identity-only" do
    Application.put_env(:omega_host, :data_mesh_measurement_fun, &boundary_offset_measurer/2)
    on_exit(fn -> Application.delete_env(:omega_host, :data_mesh_measurement_fun) end)
    now = OmegaHost.Continuum.iso_now()
    data = Jason.encode!([%{"id" => "1", "at" => now}, %{"id" => "2", "at" => now}])
    cert = Certifier.certify(Map.put(input(), "data_content", data), node_id: @node, contract_fun: fn _ -> {:ok, registered_row()} end)
    assert cert["detail"]["measurements_trusted"] == false
    Application.delete_env(:omega_host, :data_mesh_measurement_fun)
    # F-27
    refute Certifier.vacuous_check?(%{"metric" => "latency_ms", "op" => "<=", "threshold" => 500})
    refute Certifier.vacuous_check?(%{"metric" => "error_count", "op" => "<=", "threshold" => 100})
    assert Certifier.permissive_check?(%{"metric" => "error_count", "op" => "<=", "threshold" => 100})
    assert Certifier.vacuous_check?(%{"metric" => "error_count", "op" => "<=", "threshold" => 101})
    # F-28: scalar JSON and plain-text junk with a no-required schema never conform
    scalar_cert = Certifier.certify(Map.put(input(), "data_content", "123"), trusted_opts())
    assert "schema-hash" in scalar_cert["failing"]
    text_cert = Certifier.certify(Map.put(input(), "data_content", "plain text junk"), trusted_opts())
    assert "schema-hash" in text_cert["failing"]
    # F-31: identity-only never certifies, even with approval
    Application.put_env(:omega_host, :data_mesh_contract_approval_token, "approval-secret")
    on_exit(fn -> Application.delete_env(:omega_host, :data_mesh_contract_approval_token) end)
    content = Jason.encode!(%{"checks" => [%{"name" => "rows", "metric" => "row_count", "op" => ">=", "threshold" => 10_000}]})
    row = %{registered_row() | "contract_ref" => "contracts/orders/events-v3.json " <> Certifier.schema_hash(content)}
    opts = [node_id: @node, contract_fun: fn _ -> {:ok, row} end, measurement_fun: fn _ -> %{"row_count" => 10_000} end, contract_approval_token: "approval-secret"]
    icert = Certifier.certify(Map.put(input(), "contract_content", content), opts)
    assert icert["verdict"] == "fail"
    assert icert["detail"]["contract_approval_accepted"] == false
  end

  test "F-40/F-41/F-42 (round 6): exact freshness probe tolerance, seq-varied padding, identity-only registration refused" do
    # F-41: varying only seq (or an id suffix) per row does not defeat padding detection
    schema = Jason.encode!(%{"type" => "object", "properties" => %{"id" => %{"type" => "string"}}})
    seq_rows = Jason.encode!(Enum.map(1..10, fn i -> %{"id" => "x", "seq" => i, "at" => OmegaHost.Continuum.iso_now()} end))
    cert = Certifier.certify(input() |> Map.put("schema_content", schema) |> Map.put("data_content", seq_rows), trusted_opts())
    assert "schema-hash" in cert["failing"]
    suffix_rows = Jason.encode!(Enum.map(1..10, fn i -> %{"id" => "pad-#{i}", "at" => OmegaHost.Continuum.iso_now()} end))
    # single-declared-field ids varying only by suffix: rows identical apart from that id
    schema2 = Jason.encode!(%{"type" => "object", "properties" => %{"id" => %{"type" => "string"}, "kind" => %{"type" => "string"}}})
    suffix_rows2 = Jason.encode!(Enum.map(1..10, fn i -> %{"id" => "pad-#{i}", "kind" => "same", "at" => OmegaHost.Continuum.iso_now()} end))
    _ = suffix_rows
    cert2 = Certifier.certify(input() |> Map.put("schema_content", schema2) |> Map.put("data_content", suffix_rows2), trusted_opts())
    assert "schema-hash" in cert2["failing"]
    # F-42: identity-only registration is refused even with approval (no dead path)
    Application.put_env(:omega_host, :data_mesh_contract_approval_token, "approval-secret")
    on_exit(fn -> Application.delete_env(:omega_host, :data_mesh_contract_approval_token) end)
    content = Jason.encode!(%{"checks" => [%{"name" => "rows", "metric" => "row_count", "op" => ">=", "threshold" => 10_000}]})
    assert {:error, msg} = OmegaHost.DataMesh.register_contract(%{"contract_content" => content}, contract_approval_token: "approval-secret")
    assert msg =~ "identity-only"
  end

  test "F-58: renamed identity proxies and vacuous fillers cannot disable identity-only" do
    assert Certifier.identity_only_contract?([
             %{"name" => "rows", "metric" => "row_count", "op" => ">=", "threshold" => 10_000},
             %{"name" => "sz", "metric" => "payload_size_bytes", "op" => ">=", "threshold" => 1}
           ])

    assert Certifier.identity_only_contract?([
             %{"name" => "rows", "metric" => "row_count", "op" => ">=", "threshold" => 10_000},
             %{"name" => "fr", "metric" => "freshness_bytes", "op" => ">=", "threshold" => 1}
           ])

    assert Certifier.identity_only_contract?([
             %{"name" => "rows", "metric" => "row_count", "op" => ">=", "threshold" => 10_000},
             %{"name" => "c", "metric" => "completeness_ratio", "op" => ">=", "threshold" => 0}
           ])

    refute Certifier.identity_only_contract?([
             %{"name" => "rows", "metric" => "row_count", "op" => ">=", "threshold" => 10_000},
             %{"name" => "c", "metric" => "completeness_ratio", "op" => ">=", "threshold" => 0.99}
           ])

    Application.put_env(:omega_host, :data_mesh_contract_approval_token, "approval-secret")
    on_exit(fn -> Application.delete_env(:omega_host, :data_mesh_contract_approval_token) end)
    content = Jason.encode!(%{"checks" => [%{"name" => "rows", "metric" => "row_count", "op" => ">=", "threshold" => 10_000}, %{"name" => "sz", "metric" => "payload_size_bytes", "op" => ">=", "threshold" => 1}]})
    row = %{registered_row() | "contract_ref" => "contracts/orders/events-v3.json " <> Certifier.schema_hash(content)}
    opts = [node_id: @node, contract_fun: fn _ -> {:ok, row} end, measurement_fun: fn _ -> %{"row_count" => 10_000, "payload_size_bytes" => 999} end, contract_approval_token: "approval-secret"]
    cert = Certifier.certify(Map.put(input(), "contract_content", content), opts)
    assert cert["verdict"] == "fail"
    assert cert["detail"]["contract_approval_accepted"] == false
    assert "permissive-contract-check" in cert["failing"]
    assert {:error, msg} = OmegaHost.DataMesh.register_contract(%{"contract_content" => content}, contract_approval_token: "approval-secret")
    assert msg =~ "identity-only"
  end
end
