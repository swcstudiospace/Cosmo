defmodule CosmoHost.Continuum.DiagnosticsReceiptTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Continuum.DiagnosticsReceipt

  @workspace "/home/administrator/src/repos/Cosmo"

  defp error_entry do
    %{
      "range" => %{
        "start" => %{"line" => 3, "character" => 4},
        "end" => %{"line" => 3, "character" => 9}
      },
      "severity" => 1,
      "code" => 2322,
      "message" => "Type 'string' is not assignable to type 'number'.",
      "source" => "ts"
    }
  end

  defp warning_entry do
    %{
      "range" => %{
        "start" => %{"line" => 0, "character" => 0},
        "end" => %{"line" => 0, "character" => 5}
      },
      "severity" => 2,
      "code" => "6133",
      "message" => "'x' is declared but its value is never read.",
      "source" => "ts"
    }
  end

  defp capture(diagnostics, opts \\ []) do
    %{
      workspace: @workspace,
      workspace_name: "Cosmo",
      revision: "3b2558f40fff554fef5afc92eb479335be28a9c6",
      boundary: "explicit_request",
      actor: "test",
      captured_at: "2027-01-03T00:00:00Z",
      outcome: Keyword.get(opts, :outcome, "complete"),
      partial_gap: Keyword.get(opts, :partial_gap),
      files: [
        %{
          file: "/home/administrator/src/repos/Cosmo/console/a.ts",
          server: "typescript-language-server",
          diagnostics: diagnostics
        }
      ]
    }
  end

  test "clean snapshot: zero diagnostics, CLEAN projection, derived counts" do
    assert {:ok, snap} = DiagnosticsReceipt.build(capture([]))

    assert snap["counts"] == %{
             "error" => 0,
             "warning" => 0,
             "information" => 0,
             "hint" => 0,
             "total" => 0
           }

    assert DiagnosticsReceipt.projection(snap) == "CLEAN"
    assert snap["coverage"] == ["/home/administrator/src/repos/Cosmo/console/a.ts"]
  end

  test "error snapshot projects ERROR_PRESENT and counts derive from the diagnostics" do
    assert {:ok, snap} = DiagnosticsReceipt.build(capture([error_entry(), warning_entry()]))
    assert snap["counts"]["error"] == 1
    assert snap["counts"]["warning"] == 1
    assert snap["counts"]["total"] == 2
    assert DiagnosticsReceipt.projection(snap) == "ERROR_PRESENT"

    [first | _] = snap["diagnostics"]
    # Sorted by (file, range, code): the warning at line 0 precedes the error at line 3.
    assert first["severity_name"] == "warning"
  end

  test "warnings only project ADVISORY" do
    assert {:ok, snap} = DiagnosticsReceipt.build(capture([warning_entry()]))
    assert DiagnosticsReceipt.projection(snap) == "ADVISORY"
  end

  test "a partial snapshot with no diagnostics never projects CLEAN" do
    assert {:ok, snap} =
             DiagnosticsReceipt.build(
               capture([], outcome: "partial", partial_gap: "publish timed out for b.ts")
             )

    assert DiagnosticsReceipt.projection(snap) == "UNKNOWN"
    assert DiagnosticsReceipt.projection(nil) == "UNKNOWN"
  end

  test "unmapped severity fails closed to error" do
    assert DiagnosticsReceipt.severity_name(1) == "error"
    assert DiagnosticsReceipt.severity_name(2) == "warning"
    assert DiagnosticsReceipt.severity_name(3) == "information"
    assert DiagnosticsReceipt.severity_name(4) == "hint"
    assert DiagnosticsReceipt.severity_name(7) == "error"
    assert DiagnosticsReceipt.severity_name(nil) == "error"
    assert DiagnosticsReceipt.severity_name("1") == "error"

    entry = Map.put(error_entry(), "severity", 99)
    assert {:ok, snap} = DiagnosticsReceipt.build(capture([entry]))
    assert DiagnosticsReceipt.projection(snap) == "ERROR_PRESENT"
  end

  test "content hash is stable across capture order and volatile fields" do
    assert {:ok, a} = DiagnosticsReceipt.build(capture([error_entry(), warning_entry()]))

    reordered =
      capture([warning_entry(), error_entry()])
      |> Map.put(:actor, "someone-else")
      |> Map.put(:captured_at, "2027-01-04T00:00:00Z")

    assert {:ok, b} = DiagnosticsReceipt.build(reordered)
    assert DiagnosticsReceipt.content_hash(a) == DiagnosticsReceipt.content_hash(b)
    assert DiagnosticsReceipt.canonical_form(a) == DiagnosticsReceipt.canonical_form(b)
    assert String.starts_with?(DiagnosticsReceipt.content_hash(a), "sha256:")
  end

  test "a partial capture and a complete capture of the same diagnostics hash differently (F-1)" do
    assert {:ok, complete} = DiagnosticsReceipt.build(capture([]))

    assert {:ok, partial} =
             DiagnosticsReceipt.build(
               capture([], outcome: "partial", partial_gap: "publish timed out for a.ts")
             )

    assert DiagnosticsReceipt.content_hash(complete) != DiagnosticsReceipt.content_hash(partial)
  end

  test "malformed broker entries are dropped, never raised on (F-3), and the capture downgrades to partial (F-7)" do
    attrs =
      capture([])
      |> Map.put(:files, [
        %{
          file: "/home/administrator/src/repos/Cosmo/console/a.ts",
          server: "typescript-language-server",
          diagnostics: ["not-a-map", warning_entry(), 42]
        }
      ])

    assert {:ok, snap} = DiagnosticsReceipt.build(attrs)
    assert [%{"severity_name" => "warning"}] = snap["diagnostics"]
    assert snap["outcome"] == "partial"
    assert snap["partial_gap"] =~ "dropped 2 malformed broker entries"
  end

  test "a non-map entry in files counts as dropped and forces partial (round 3 F-1)" do
    attrs =
      capture([])
      |> Map.put(:files, ["not-a-file", %{file: "/x/a.ts", server: "s", diagnostics: []}])

    assert {:ok, snap} = DiagnosticsReceipt.build(attrs)
    assert snap["outcome"] == "partial"
    assert snap["partial_gap"] =~ "dropped 1 malformed broker entry"
    assert snap["coverage"] == ["/x/a.ts"]
  end

  test "an entry with a map or list code is dropped, never raised on (round 3 F-2)" do
    bad = Map.put(warning_entry(), "code", %{"nested" => true})
    bad2 = Map.put(warning_entry(), "code", ["x"])

    attrs =
      capture([])
      |> Map.put(:files, [
        %{
          file: "/x/a.ts",
          server: "typescript-language-server",
          diagnostics: [bad, bad2, warning_entry()]
        }
      ])

    assert {:ok, snap} = DiagnosticsReceipt.build(attrs)
    assert [%{"code" => "6133"}] = snap["diagnostics"]
    assert snap["outcome"] == "partial"
  end

  test "an omitted outcome is an error, never a silent complete (F-7)" do
    attrs = capture([]) |> Map.delete(:outcome)
    assert {:error, :outcome_required} = DiagnosticsReceipt.build(attrs)
  end

  test "content hash changes when the picture changes" do
    assert {:ok, a} = DiagnosticsReceipt.build(capture([]))
    assert {:ok, b} = DiagnosticsReceipt.build(capture([warning_entry()]))
    assert DiagnosticsReceipt.content_hash(a) != DiagnosticsReceipt.content_hash(b)

    other_ws = capture([]) |> Map.put(:workspace, "/home/administrator/src/repos/ClippyOS")
    assert {:ok, c} = DiagnosticsReceipt.build(other_ws)
    assert DiagnosticsReceipt.content_hash(a) != DiagnosticsReceipt.content_hash(c)
  end

  test "OCaml diagnostics flow through the same shape (server-agnostic)" do
    ml_error = %{
      "range" => %{
        "start" => %{"line" => 1, "character" => 8},
        "end" => %{"line" => 1, "character" => 13}
      },
      "severity" => 1,
      "code" => nil,
      "message" => "This expression has type string but an expression was expected of type int",
      "source" => "ocamllsp"
    }

    attrs =
      capture([])
      |> Map.put(:files, [
        %{file: "/ws/bin/main.ml", server: "ocamllsp", diagnostics: [ml_error]}
      ])

    assert {:ok, snap} = DiagnosticsReceipt.build(attrs)
    assert [%{"server" => "ocamllsp", "severity_name" => "error"}] = snap["diagnostics"]
    assert DiagnosticsReceipt.projection(snap) == "ERROR_PRESENT"
  end

  test "build refuses unknown boundary and missing workspace" do
    assert {:error, {:unknown_boundary, "poll"}} =
             DiagnosticsReceipt.build(capture([]) |> Map.put(:boundary, "poll"))

    assert {:error, :workspace_required} =
             DiagnosticsReceipt.build(capture([]) |> Map.put(:workspace, ""))
  end

  test "a float code is malformed and dropped; a non-map range never raises in sort (round 5 F-7)" do
    float_code = Map.put(warning_entry(), "code", 1.5)

    string_start = %{
      "range" => %{"start" => "oops"},
      "severity" => 2,
      "code" => "x",
      "message" => "m"
    }

    attrs =
      capture([])
      |> Map.put(:files, [
        %{file: "/x/a.ts", server: "s", diagnostics: [float_code, string_start, warning_entry()]}
      ])

    assert {:ok, snap} = DiagnosticsReceipt.build(attrs)
    assert length(snap["diagnostics"]) == 2
    assert snap["outcome"] == "partial"
  end

  test "workspace canonicalisation resolves symlinked intermediate directories (round 5 F-6/F-9)" do
    alias CosmoHost.Continuum.DiagnosticsReceipts

    real = Path.join(System.tmp_dir!(), "lsp-canon-real-#{System.unique_integer([:positive])}")
    link = Path.join(System.tmp_dir!(), "lsp-canon-link-#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(real, "sub"))
    File.ln_s!(real, link)

    assert DiagnosticsReceipts.canonical_workspace(Path.join(link, "sub")) ==
             DiagnosticsReceipts.canonical_workspace(Path.join(real, "sub"))

    File.rm_rf!(real)
    File.rm!(link)
  end

  test "an empty workspace is never canonicalised into the working directory (round 6 F-1)" do
    alias CosmoHost.Continuum.DiagnosticsReceipts
    assert DiagnosticsReceipts.canonical_workspace("") == ""
    assert DiagnosticsReceipts.canonical_workspace("   ") == ""

    assert {:error, :workspace_required} =
             DiagnosticsReceipts.record(capture([]) |> Map.put(:workspace, ""))
  end

  test "workspace canonicalisation: spelling variants share one identity (round 4 F-3)" do
    alias CosmoHost.Continuum.DiagnosticsReceipts

    base = DiagnosticsReceipts.canonical_workspace("/home/administrator/src/repos/Cosmo")
    assert DiagnosticsReceipts.canonical_workspace("/home/administrator/src/repos/Cosmo/") == base

    assert DiagnosticsReceipts.canonical_workspace("/home/administrator/src/repos/./Cosmo") ==
             base

    assert DiagnosticsReceipts.canonical_workspace("/home/administrator/src/repos/Cosmo/../Cosmo") ==
             base

    assert DiagnosticsReceipts.workspace_digest(base) ==
             DiagnosticsReceipts.workspace_digest(
               DiagnosticsReceipts.canonical_workspace("/home/administrator/src/repos/Cosmo/")
             )
  end

  test "canonical encoding sorts keys at every depth" do
    assert DiagnosticsReceipt.canonical_encode(%{"b" => %{"d" => 1, "c" => 2}, "a" => [3, 1]}) ==
             ~s({"a":[3,1],"b":{"c":2,"d":1}})
  end
end
