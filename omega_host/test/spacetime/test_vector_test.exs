defmodule OmegaHost.Spacetime.TestVectorTest do
  @moduledoc """
  The normative §4.2 test vector (I10): the twin's canonical
  serialisation and hashes must reproduce the SPEC's printed bytes
  exactly, including
  `assembly_id = sha256:863d9c68…f6f9eb`.
  """
  use ExUnit.Case, async: true

  alias OmegaHost.Spacetime.{Canonical, Kernel}

  @expected_cut_hash "sha256:a1d49a24532c1b191c550ee84f51d122068063a1c60694fef89dd3791b8e7b57"
  @expected_params_hash "sha256:07df840a1326ddd60b04d945d0ffc3e901d64c7fedb165e02221ecfe47123ea5"
  @expected_assembly_id "sha256:863d9c685953ee3f037dc2f4c97db556fc5ba89d85ff551c0fbbb16f63f6f9eb"
  @expected_field_canonical ~S({"assembly_version":"1.0.0","components":[{"component_id":"ledger/g/n/history","key":"g/n","kind":"ledger","provenance":{"hash":"sha256:eb09360b525035d88ab9f044784e82fc94347b5af73a509de7c4707a6b618079","id":"continuum_transitions/g/n@1","kind":"ledger_row"},"source_seq":1,"superseded_by":null,"value_ref":{"hash":"sha256:eb09360b525035d88ab9f044784e82fc94347b5af73a509de7c4707a6b618079","id":"continuum_transitions/g/n@1","kind":"ledger_row"}},{"component_id":"constraint/task","key":"task","kind":"constraint","provenance":{"hash":"sha256:f4dc35d02d9c2d26f202e7460d125e2e816b0b7a90e9f1e40921bba48f1c6d12","id":"task:g/n","kind":"artefact"},"source_seq":0,"superseded_by":null,"value_ref":{"hash":"sha256:f4dc35d02d9c2d26f202e7460d125e2e816b0b7a90e9f1e40921bba48f1c6d12","id":"task:g/n","kind":"artefact"}}],"cut":[["g/n",1]],"cut_hash":"sha256:a1d49a24532c1b191c550ee84f51d122068063a1c60694fef89dd3791b8e7b57","decision_trace":[],"graph_id":"g","node_id":"g/n","params_hash":"sha256:07df840a1326ddd60b04d945d0ffc3e901d64c7fedb165e02221ecfe47123ea5","reconciliation":"reconciled","reconciliation_detail":{"flow":1,"history":1,"ledger":1}})

  defp params do
    %{
      "assembly_version" => "1.0.0",
      "component_priorities" => %{
        "constraint" => 60,
        "evidence" => 40,
        "flow" => 30,
        "ledger" => 50,
        "skill" => 20
      },
      "token_budget" => 4096
    }
  end

  defp view do
    history_ref = %{
      "kind" => "ledger_row",
      "id" => "continuum_transitions/g/n@1",
      "hash" => Canonical.hash_raw("continuum_transitions/g/n@1")
    }

    task_ref = %{
      "kind" => "artefact",
      "id" => "task:g/n",
      "hash" => Canonical.hash_raw("task:g/n")
    }

    %{
      "candidates" => [
        %{
          "component_id" => "ledger/g/n/history",
          "kind" => "ledger",
          "key" => "g/n",
          "value_ref" => history_ref,
          "provenance" => history_ref,
          "source_seq" => 1,
          "token_estimate" => 10,
          "mandatory" => true,
          "provenance_resolves" => true,
          "superseded_at_cut" => false
        },
        %{
          "component_id" => "constraint/task",
          "kind" => "constraint",
          "key" => "task",
          "value_ref" => task_ref,
          "provenance" => task_ref,
          "source_seq" => 0,
          "token_estimate" => 10,
          "mandatory" => true,
          "provenance_resolves" => true,
          "superseded_at_cut" => false
        }
      ],
      "reconciliation" => "reconciled",
      "reconciliation_detail" => %{"history" => 1, "ledger" => 1, "flow" => 1}
    }
  end

  test "fixture artefact hashes are the sha256 of their ids (§4.2)" do
    assert Canonical.hash_raw("continuum_transitions/g/n@1") ==
             "sha256:eb09360b525035d88ab9f044784e82fc94347b5af73a509de7c4707a6b618079"

    assert Canonical.hash_raw("task:g/n") ==
             "sha256:f4dc35d02d9c2d26f202e7460d125e2e816b0b7a90e9f1e40921bba48f1c6d12"
  end

  test "cut and params canonical forms and hashes match §4.2" do
    assert Canonical.encode([["g/n", 1]]) == ~S([["g/n",1]])
    assert Kernel.cut_hash([["g/n", 1]]) == @expected_cut_hash

    assert Canonical.encode(params()) ==
             ~S({"assembly_version":"1.0.0","component_priorities":{"constraint":60,"evidence":40,"flow":30,"ledger":50,"skill":20},"token_budget":4096})

    assert Kernel.params_hash(params()) == @expected_params_hash
  end

  test "the assembled field reproduces the §4.2 vector byte-for-byte" do
    assert {:ok, field} = Kernel.assemble("g/n", [["g/n", 1]], params(), view())
    assert Kernel.canonical_field(field) == @expected_field_canonical
    assert field["assembly_id"] == @expected_assembly_id
    assert field["cut_hash"] == @expected_cut_hash
    assert field["params_hash"] == @expected_params_hash
  end

  test "canonical escaping follows §4.1 exactly" do
    assert Canonical.encode("a\"b\\c") == ~S("a\"b\\c")
    assert Canonical.encode("tab\there") == "\"tab\\u0009here\""
    # Non-ASCII is raw UTF-8, never escaped.
    assert Canonical.encode("café") == "\"café\""
  end
end
