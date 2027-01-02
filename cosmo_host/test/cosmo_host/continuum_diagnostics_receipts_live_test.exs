defmodule CosmoHost.Continuum.DiagnosticsReceiptsLiveTest do
  @moduledoc """
  Hand-driven proof for W2/U1 against the real Databend ledger
  (excluded by default; run with `mix test --include lsp_live`).

  Writes snapshots for a throwaway workspace identity, then reads
  them back in all three shapes (latest / history / by-hash),
  checks the record-only-on-change no-op, and checks that a
  snapshot built from the U0-recorded live broker picture projects
  consistently with that picture (the broker call itself was made
  in U0 against the production host; it is not repeated here).
  The workspace path names this test run; the receipts are real
  ledger rows, kept as the unit's evidence (their hashes are
  recorded in the programme's W2-U1-RECORD.md).
  """

  use ExUnit.Case, async: false

  @moduletag :lsp_live

  alias CosmoHost.Continuum.{DiagnosticsReceipt, DiagnosticsReceipts, Ledger}

  @workspace "/data/administrator/scratch/cosmo-lsp-continuum/u1-live-workspace"

  setup_all do
    Application.put_env(:cosmo_host, Ledger, enabled: true)
    :ok
  end

  defp capture(diagnostics, boundary \\ "explicit_request") do
    %{
      workspace: @workspace,
      workspace_name: "u1-live-workspace",
      revision: "u1-live-proof",
      boundary: boundary,
      actor: "u1-live-test",
      captured_at: DateTime.utc_now() |> DateTime.to_iso8601(),
      files: [
        %{
          file: @workspace <> "/a.ts",
          server: "typescript-language-server",
          diagnostics: diagnostics
        }
      ]
    }
  end

  defp ts_error do
    %{
      "range" => %{
        "start" => %{"line" => 0, "character" => 10},
        "end" => %{"line" => 0, "character" => 15}
      },
      "severity" => 1,
      "code" => 2322,
      "message" => "Type 'string' is not assignable to type 'number'.",
      "source" => "ts"
    }
  end

  test "record, read back in three shapes, dedupe, project" do
    # 1. A clean snapshot.
    assert {:ok, clean} = DiagnosticsReceipts.record(capture([]))
    assert clean["projection"] == "CLEAN"
    assert is_integer(clean["seq"])

    # 2. The same picture again is a no-op (record-only-on-change).
    assert {:ok, :unchanged, again} = DiagnosticsReceipts.record(capture([]))
    assert again["receipt_id"] == clean["receipt_id"]
    assert again["seq"] == clean["seq"]

    # 3. A red snapshot supersedes it by recency, with the next seq.
    assert {:ok, red} = DiagnosticsReceipts.record(capture([ts_error()], "tool_write"))
    assert red["projection"] == "ERROR_PRESENT"
    assert red["seq"] == clean["seq"] + 1
    assert red["content_hash"] != clean["content_hash"]

    # 4. Read back: latest.
    assert {:ok, latest} = DiagnosticsReceipts.latest(@workspace)
    assert latest["receipt_id"] == red["receipt_id"]
    assert latest["content_hash"] == red["content_hash"]

    # 5. Read back: history, newest first.
    assert {:ok, history} = DiagnosticsReceipts.history(@workspace)
    assert [first, second | _] = history
    assert first["receipt_id"] == red["receipt_id"]
    assert second["receipt_id"] == clean["receipt_id"]

    # 6. Read back: by hash.
    assert {:ok, by_hash} = DiagnosticsReceipts.by_hash(clean["content_hash"])
    assert by_hash["receipt_id"] == clean["receipt_id"]
    assert {:ok, nil} = DiagnosticsReceipts.by_hash("sha256:" <> String.duplicate("0", 64))
    assert {:error, :invalid_hash} = DiagnosticsReceipts.by_hash("not-a-hash")

    # 7. The ledger's own receipt check resolves the red receipt as evidence.
    assert {:ok, _row} = Ledger.receipt_check("ledger://receipts/" <> red["receipt_id"])

    # 8. Projected state surface.
    assert {:ok, "ERROR_PRESENT"} = DiagnosticsReceipts.projected_state(@workspace)
    assert {:ok, "UNKNOWN"} = DiagnosticsReceipts.projected_state(@workspace <> "-never-seen")

    IO.puts("U1_LIVE clean=#{clean["receipt_id"]} hash=#{clean["content_hash"]}")
    IO.puts("U1_LIVE red=#{red["receipt_id"]} hash=#{red["content_hash"]}")
  end

  test "projection of a snapshot built from the U0-recorded live broker picture is consistent with it" do
    # The live picture for this file, captured in U0 (C7) against
    # the production host: the broker answered 0 diagnostics for
    # lsp.ex. This test does not call the broker; it builds the
    # snapshot from that recorded picture and checks the projection
    # agrees with it (CLEAN for a complete, empty picture).
    attrs = %{
      workspace: "/home/administrator/src/repos/Cosmo",
      workspace_name: "Cosmo",
      revision: "live-picture-u0",
      boundary: "explicit_request",
      actor: "u1-live-test",
      captured_at: DateTime.utc_now() |> DateTime.to_iso8601(),
      files: [
        %{
          file: "/home/administrator/src/repos/Cosmo/cosmo_host/lib/cosmo_host/lsp.ex",
          server: "elixirls",
          diagnostics: []
        }
      ]
    }

    assert {:ok, snap} = DiagnosticsReceipt.build(attrs)
    assert DiagnosticsReceipt.projection(snap) == "CLEAN"
  end
end
