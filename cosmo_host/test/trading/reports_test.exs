defmodule CosmoHost.Trading.ReportsTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Trading.Reports

  # W5 acceptance: every component surface sampled and
  # schema-checked — the envelope shape (tool/ok/result/xml), the
  # XML twin actually rendering the payload, and each surface's
  # own required keys.

  defp assert_envelope(envelope, tool) do
    assert envelope["tool"] == tool
    assert envelope["ok"] == true
    assert is_map(envelope["result"])
    assert envelope["result"]["mode"] == "paper"
    assert is_binary(envelope["xml"])
    assert envelope["xml"] =~ ~s(<event class="#{tool}")
    assert CosmoHost.Dispatch.tool_envelope_xml?(envelope["xml"], tool, envelope["result"])
    assert {:ok, _} = Jason.encode(envelope)
  end

  test "component_status samples and schema-checks" do
    snapshot = %{
      status: %{
        key_source: "secret_file",
        key_fingerprint: "0123456789abcdef",
        key_is_dev_default: false,
        live_gate_policy: "undecided",
        lessons: 3,
        halts_active: 1
      }
    }

    envelope = Reports.component_status(snapshot)
    assert_envelope(envelope, "trading_component_status")
    result = envelope["result"]
    assert result["surface"] == "component_status"
    assert result["key_posture"]["is_dev_default"] == false
    assert result["key_posture"]["fingerprint"] == "0123456789abcdef"
    assert result["live_gate_policy"] == "undecided"
    assert result["lessons"] == 3
  end

  test "component_status defaults name the dev posture and the ruled paper_only policy" do
    envelope = Reports.component_status(%{})
    assert_envelope(envelope, "trading_component_status")
    assert envelope["result"]["key_posture"]["is_dev_default"] == true
    assert envelope["result"]["live_gate_policy"] == "paper_only"
  end

  test "component_status coerces a non-boolean dev flag to the safe default" do
    envelope = Reports.component_status(%{status: %{key_is_dev_default: "yes"}})
    assert_envelope(envelope, "trading_component_status")
    assert envelope["result"]["key_posture"]["is_dev_default"] == true
  end

  test "malformed sub-snapshots degrade instead of crashing" do
    envelope = Reports.component_status(%{status: nil})
    assert_envelope(envelope, "trading_component_status")
    assert envelope["result"]["key_posture"]["is_dev_default"] == true

    envelope = Reports.risk_report(%{risk: nil})
    assert_envelope(envelope, "trading_risk_report")
    assert envelope["result"]["receipts_by_kind"] == %{}
  end

  test "posture and policy strings render from allowlists" do
    envelope =
      Reports.component_status(%{
        status: %{
          key_source: "bogus_source",
          key_fingerprint: "not-a-fingerprint!",
          live_gate_policy: "bogus_policy"
        }
      })

    assert_envelope(envelope, "trading_component_status")
    assert envelope["result"]["key_posture"]["source"] == "dev_default"
    assert envelope["result"]["key_posture"]["fingerprint"] == ""
    assert envelope["result"]["live_gate_policy"] == "paper_only"

    # A true-shaped fingerprint and an explicit undecided pass.
    envelope =
      Reports.component_status(%{
        status: %{key_fingerprint: "0123456789abcdef", live_gate_policy: "undecided"}
      })

    assert envelope["result"]["key_posture"]["fingerprint"] == "0123456789abcdef"
    assert envelope["result"]["live_gate_policy"] == "undecided"
  end

  test "a provisioned claim without a fingerprint renders as dev posture" do
    envelope =
      Reports.component_status(%{
        status: %{key_source: "secret_file", key_is_dev_default: false, key_fingerprint: ""}
      })

    assert_envelope(envelope, "trading_component_status")
    assert envelope["result"]["key_posture"]["source"] == "dev_default"
    assert envelope["result"]["key_posture"]["is_dev_default"] == true

    # With its fingerprint present, the provisioned claim stands.
    envelope =
      Reports.component_status(%{
        status: %{
          key_source: "secret_file",
          key_is_dev_default: false,
          key_fingerprint: "0123456789abcdef"
        }
      })

    assert envelope["result"]["key_posture"]["source"] == "secret_file"
    assert envelope["result"]["key_posture"]["is_dev_default"] == false
  end

  test "lessons_list drops entries with a non-evidence origin" do
    snapshot = %{
      lessons: [
        %{
          lesson_id: "l1",
          instrument: "PLUME",
          regime: "source_disagreement",
          origin: "paper_run",
          confidence_bps: 7500,
          run_id: "run-1"
        },
        %{
          lesson_id: "l2",
          instrument: "PLUME",
          regime: "source_disagreement",
          origin: "live",
          confidence_bps: 7500,
          run_id: "run-2"
        }
      ]
    }

    envelope = Reports.lessons_list(snapshot)
    assert_envelope(envelope, "trading_lessons_list")
    assert [%{"lesson_id" => "l1"}] = envelope["result"]["lessons"]
  end

  test "risk_report drops malformed receipt-kind keys instead of raising" do
    snapshot = %{risk: %{receipts_by_kind: %{{:tuple, 1} => 9, "source_disagreement" => 4}}}

    envelope = Reports.risk_report(snapshot)
    assert_envelope(envelope, "trading_risk_report")
    assert envelope["result"]["receipts_by_kind"] == %{"source_disagreement" => 4}
  end

  test "risk_report samples and schema-checks" do
    snapshot = %{risk: %{halts_active: 2, receipts_by_kind: %{"source_disagreement" => 4}}}

    envelope = Reports.risk_report(snapshot)
    assert_envelope(envelope, "trading_risk_report")
    result = envelope["result"]
    assert result["surface"] == "risk_report"
    assert result["limits"]["max_position_pct"] == 2
    assert result["limits"]["max_drawdown_halt_pct"] == 10
    assert result["receipts_by_kind"] == %{"source_disagreement" => 4}
  end

  test "backtest_results drops runs without lineage" do
    snapshot = %{
      backtests: [
        %{run_hash: "abc", input_archive_sha256: "def", fills: 7, lessons_captured: 1},
        %{run_hash: "", input_archive_sha256: "def", fills: 1, lessons_captured: 0}
      ]
    }

    envelope = Reports.backtest_results(snapshot)
    assert_envelope(envelope, "trading_backtest_results")
    assert [%{"run_hash" => "abc", "fills" => 7}] = envelope["result"]["runs"]
  end

  test "lessons_list drops evidence-less entries" do
    snapshot = %{
      lessons: [
        %{
          lesson_id: "l1",
          instrument: "PLUME",
          regime: "source_disagreement",
          origin: "paper_run",
          confidence_bps: 7500,
          run_id: "run-1"
        },
        %{
          lesson_id: "l2",
          instrument: "PLUME",
          regime: "x",
          origin: "paper_run",
          confidence_bps: 1,
          run_id: ""
        }
      ]
    }

    envelope = Reports.lessons_list(snapshot)
    assert_envelope(envelope, "trading_lessons_list")
    assert [%{"lesson_id" => "l1", "origin" => "paper_run"}] = envelope["result"]["lessons"]
  end

  test "w7: a provisioned claim needs a provisioned source, not just a fingerprint" do
    # PR #258 F-25/F-33: is_dev_default false + fingerprint +
    # dev_default source is an inconsistent trio and renders in
    # the safe direction.
    envelope =
      Reports.component_status(%{
        status: %{
          key_source: "dev_default",
          key_is_dev_default: false,
          key_fingerprint: "0123456789abcdef"
        }
      })

    assert envelope["result"]["key_posture"]["source"] == "dev_default"
    assert envelope["result"]["key_posture"]["is_dev_default"] == true
    assert envelope["result"]["key_posture"]["fingerprint"] == ""

    # Corroborated by a provisioned source, the claim stands.
    envelope =
      Reports.component_status(%{
        status: %{
          key_source: "secret_env",
          key_is_dev_default: false,
          key_fingerprint: "0123456789abcdef"
        }
      })

    assert envelope["result"]["key_posture"]["source"] == "secret_env"
    assert envelope["result"]["key_posture"]["is_dev_default"] == false
    assert envelope["result"]["key_posture"]["fingerprint"] == "0123456789abcdef"
  end

  test "w7: numeric fields reject out-of-range values" do
    # PR #258 F-29: negative counts, >100% limits and >10000
    # confidence bps fall back to the safe defaults.
    envelope =
      Reports.component_status(%{status: %{lessons: -3, halts_active: -1}})

    assert envelope["result"]["lessons"] == 0
    assert envelope["result"]["halts_active"] == 0

    envelope =
      Reports.risk_report(%{
        risk: %{max_position_pct: 250, daily_loss_halt_pct: -2, max_drawdown_halt_pct: 55}
      })

    assert envelope["result"]["limits"]["max_position_pct"] == 2
    assert envelope["result"]["limits"]["daily_loss_halt_pct"] == 2
    assert envelope["result"]["limits"]["max_drawdown_halt_pct"] == 55

    envelope =
      Reports.lessons_list(%{
        lessons: [
          %{
            lesson_id: "l1",
            instrument: "PLUME",
            regime: "x",
            origin: "paper_run",
            confidence_bps: 99_999,
            run_id: "run-1"
          }
        ]
      })

    assert [%{"confidence_bps" => 0}] = envelope["result"]["lessons"]
  end
end
