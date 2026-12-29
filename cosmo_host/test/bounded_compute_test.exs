defmodule CosmoHost.BoundedComputeTest do
  @moduledoc """
  Cosmo tool re-port Wave 3 — the bounded compute: the 9
  NIF-vessel tools registered and behaving to their Python-era
  contracts, including the wave's four behavioural checks at unit
  level (ast-grep metavariable semantics, checkpoint round trip
  with the protected-path refusals firing, solana construct/verify
  with a tampered payload failing, the mob compute four on
  fixture file/ref pairs).
  """
  use ExUnit.Case, async: false

  alias CosmoHost.BoundedCompute
  alias CosmoHost.KeptTools
  alias CosmoHost.Native

  @tools ~w(ast_grep ast_edit checkpoint substrate_solana_anchor_construct
            substrate_solana_anchor_verify mob_artifact_size_delta
            mob_lint_baseline_diff mob_entitlements_diff mob_review_risk_check)

  @reads ~w(ast_grep ast_edit substrate_solana_anchor_construct
            substrate_solana_anchor_verify mob_artifact_size_delta
            mob_lint_baseline_diff mob_entitlements_diff mob_review_risk_check)

  setup do
    uniq = System.unique_integer([:positive])
    workspace = Path.join(System.tmp_dir!(), "cosmo-w3-compute-#{uniq}")
    app_root = Path.join(workspace, "cosmo_host")
    File.mkdir_p!(app_root)
    previous = Application.get_env(:cosmo_host, :app_root)
    Application.put_env(:cosmo_host, :app_root, app_root)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:cosmo_host, :app_root, previous),
        else: Application.delete_env(:cosmo_host, :app_root)

      File.rm_rf!(workspace)
    end)

    {:ok, workspace: workspace}
  end

  defp write(workspace, rel, content) do
    path = Path.join(workspace, rel)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, content)
    path
  end

  defp git(workspace, args) do
    {out, 0} = System.cmd("git", args, cd: workspace, stderr_to_stdout: true)
    String.trim(out)
  end

  defp git_commit(workspace, message) do
    git(workspace, ["add", "-A"])
    git(workspace, ["-c", "user.email=w3@test", "-c", "user.name=w3", "commit", "-qm", message])
    git(workspace, ["rev-parse", "HEAD"])
  end

  # ------------------------------------------------------------------
  # Registration

  test "all 9 bounded-compute tools are registered in the served roster" do
    for tool <- @tools do
      assert tool in KeptTools.tools(), "#{tool} missing from the served roster"
    end

    assert length(KeptTools.tools()) == 128
    assert "checkpoint" in KeptTools.approval_required_tools()

    for tool <- @reads do
      refute tool in KeptTools.approval_required_tools(), "#{tool} must not be approval-required"
      assert tool in KeptTools.read_tools(), "#{tool} must be a read tool"
    end

    refute "checkpoint" in KeptTools.read_tools()
  end

  test "checkpoint refuses through KeptTools without approval and does nothing" do
    assert {:error, why} = KeptTools.run("checkpoint", %{"action" => "list"})
    assert why["error"] =~ "approval_required"
  end

  # ------------------------------------------------------------------
  # ast_grep / ast_edit — behavioural check (i): the documented
  # metavariable semantics on a named corpus

  test "ast_grep: a repeated metavariable must capture identical code (python)" do
    source = "x = a + a\ny = a + b\n"

    assert {:ok, result} =
             BoundedCompute.ast_search(%{
               "source" => source,
               "pattern" => "$A + $A",
               "language" => "python"
             })

    assert result["count"] == 1

    assert [%{"text" => "a + a", "captures" => [%{"name" => "A", "text" => "a"}]}] =
             result["matches"]
  end

  test "ast_grep: $$$NAME binds a run of siblings (python)" do
    assert {:ok, result} =
             BoundedCompute.ast_search(%{
               "source" => "f(1, 2, 3)\n",
               "pattern" => "f($$$ARGS)",
               "language" => "python"
             })

    assert result["count"] == 1

    assert [%{"captures" => [%{"name" => "ARGS", "many" => true, "text" => text}]}] =
             result["matches"]

    assert text =~ "1"
    assert text =~ "3"
  end

  test "ast_grep: the other wired grammars answer (elixir, javascript, rust)" do
    assert {:ok, %{"count" => 1}} =
             BoundedCompute.ast_search(%{
               "source" => "x = 1 + 2\n",
               "pattern" => "$A + $B",
               "language" => "elixir"
             })

    assert {:ok, %{"count" => 1, "matches" => [%{"captures" => caps}]}} =
             BoundedCompute.ast_search(%{
               "source" => "const x = foo(41);\n",
               "pattern" => "foo($A)",
               "language" => "javascript"
             })

    assert %{"name" => "A", "text" => "41"} = Enum.find(caps, &(&1["name"] == "A"))

    assert {:ok, %{"count" => count}} =
             BoundedCompute.ast_search(%{
               "source" => "fn main() { let x = 1; }\n",
               "pattern" => "let $A = 1;",
               "language" => "rust"
             })

    assert count >= 1
  end

  test "ast_grep: an unwired language is a structured error, never a claim" do
    assert {:error, why} =
             BoundedCompute.ast_search(%{
               "source" => "x\n",
               "pattern" => "$A",
               "language" => "cobol"
             })

    assert why =~ "unsupported language"
    assert {:error, _} = BoundedCompute.ast_search(%{"language" => "python"})
  end

  test "ast_grep: path form reads a file under the root", %{workspace: workspace} do
    write(workspace, "sample.py", "value = compute(41)\n")

    assert {:ok, %{"count" => 1, "matches" => [%{"captures" => caps}]}} =
             BoundedCompute.ast_search(%{
               "path" => "sample.py",
               "pattern" => "compute($A)",
               "language" => "python"
             })

    assert %{"name" => "A", "text" => "41"} = Enum.find(caps, &(&1["name"] == "A"))

    assert {:error, _} =
             BoundedCompute.ast_search(%{
               "path" => "../escape.py",
               "pattern" => "$A",
               "language" => "python"
             })
  end

  test "ast_edit: rewrites every topmost match and counts them" do
    assert {:ok, result} =
             BoundedCompute.ast_edit(%{
               "source" => "print(1)\nprint(2)\n",
               "pattern" => "print($A)",
               "replacement" => "echo($A)",
               "language" => "python"
             })

    assert result["replacements"] == 2
    assert result["source"] == "echo(1)\necho(2)\n"
  end

  test "ast_edit: the Python edit rejections fire (content and path forms)" do
    # Path-less, judged by content: an enforcement marker.
    assert {:error, why} =
             BoundedCompute.ast_edit(%{
               "source" => "class ApprovalGate:\n    pass\n",
               "pattern" => "pass",
               "replacement" => "raise SystemExit",
               "language" => "python"
             })

    assert why =~ "enforcement-module content"

    # With a path, judged by the path: a skill path is refused.
    assert {:error, why} =
             BoundedCompute.ast_edit(%{
               "source" => "x = 1\n",
               "path" => "skills/demo/notes.txt",
               "pattern" => "$A = 1",
               "replacement" => "$A = 2",
               "language" => "python"
             })

    assert why =~ "protected skill path"
  end

  # ------------------------------------------------------------------
  # checkpoint — behavioural check (ii): round trip + refusals

  test "checkpoint: capture, status and rewind round-trip the file set",
       %{workspace: workspace} do
    write(workspace, "a.txt", "one\n")
    write(workspace, "sub/b.txt", "two\n")

    assert {:ok, captured} =
             BoundedCompute.checkpoint(%{
               "action" => "capture",
               "label" => "snap1",
               "paths" => ["a.txt", "sub"]
             })

    assert captured["files"] == 2
    assert captured["bytes"] == 8
    assert captured["paths"] == ["a.txt", "sub/b.txt"]

    File.write!(Path.join(workspace, "a.txt"), "changed\n")
    write(workspace, "sub/c.txt", "three\n")
    File.rm!(Path.join(workspace, "sub/b.txt"))

    assert {:ok, status} = BoundedCompute.checkpoint(%{"action" => "status", "label" => "snap1"})
    assert status["changed"] == ["a.txt"]
    assert status["added"] == ["sub/c.txt"]
    assert status["missing"] == ["sub/b.txt"]
    assert status["same"] == []

    assert {:ok, rewound} = BoundedCompute.checkpoint(%{"action" => "rewind", "label" => "snap1"})
    assert rewound["restored"] == 2
    assert rewound["removed"] == 1
    assert File.read!(Path.join(workspace, "a.txt")) == "one\n"
    assert File.read!(Path.join(workspace, "sub/b.txt")) == "two\n"
    refute File.exists?(Path.join(workspace, "sub/c.txt"))

    assert {:ok, list} = BoundedCompute.checkpoint(%{"action" => "list"})
    assert list["labels"] == ["snap1"]
  end

  test "checkpoint: duplicate and unknown labels are structured errors", %{workspace: workspace} do
    write(workspace, "a.txt", "one\n")

    assert {:ok, _} =
             BoundedCompute.checkpoint(%{
               "action" => "capture",
               "label" => "snap1",
               "paths" => ["a.txt"]
             })

    assert {:error, why} =
             BoundedCompute.checkpoint(%{
               "action" => "capture",
               "label" => "snap1",
               "paths" => ["a.txt"]
             })

    assert why =~ "already exists"
    assert {:error, why} = BoundedCompute.checkpoint(%{"action" => "status", "label" => "nope"})
    assert why =~ "unknown checkpoint label"
    assert {:error, _} = BoundedCompute.checkpoint(%{"action" => "bogus"})

    assert {:error, _} =
             BoundedCompute.checkpoint(%{
               "action" => "capture",
               "label" => "../evil",
               "paths" => ["a.txt"]
             })
  end

  test "checkpoint: the store itself cannot be tracked", %{workspace: workspace} do
    write(workspace, "a.txt", "one\n")

    assert {:error, why} =
             BoundedCompute.checkpoint(%{
               "action" => "capture",
               "label" => "snap1",
               "paths" => [".cosmo-checkpoints"]
             })

    assert why =~ "checkpoint store itself"
  end

  test "checkpoint: protected paths refuse the capture before anything moves",
       %{workspace: workspace} do
    write(workspace, "state.json", "{}\n")
    write(workspace, "skills/demo/notes.txt", "x\n")
    write(workspace, "registry.py", "x = 1\n")
    write(workspace, "plain.txt", "ok\n")

    assert {:error, why} =
             BoundedCompute.checkpoint(%{
               "action" => "capture",
               "label" => "s1",
               "paths" => ["plain.txt", "state.json"]
             })

    assert why =~ "protected state store"

    assert {:error, why} =
             BoundedCompute.checkpoint(%{
               "action" => "capture",
               "label" => "s2",
               "paths" => ["skills/demo/notes.txt"]
             })

    assert why =~ "protected skill path"

    assert {:error, why} =
             BoundedCompute.checkpoint(%{
               "action" => "capture",
               "label" => "s3",
               "paths" => ["registry.py"]
             })

    assert why =~ "enforcement module"

    # Nothing was captured by the refused operations.
    assert {:ok, %{"labels" => []}} = BoundedCompute.checkpoint(%{"action" => "list"})
  end

  test "checkpoint: a protected path inside a snapshot refuses the rewind",
       %{workspace: workspace} do
    write(workspace, "state.json", "{\"v\": 1}\n")
    store = Path.join(workspace, ".cosmo-checkpoints")

    # Snapshot built through the NIF core directly (policy is the
    # wrapper's layer — this is the bypass the wrapper must catch).
    assert {:ok, {1, _}} = Native.ckpt_capture(workspace, store, "raw", ["state.json"])

    File.write!(Path.join(workspace, "state.json"), "{\"v\": 2}\n")

    assert {:error, why} = BoundedCompute.checkpoint(%{"action" => "rewind", "label" => "raw"})
    assert why =~ "protected state store"
    # The refusal fired before anything moved.
    assert File.read!(Path.join(workspace, "state.json")) == "{\"v\": 2}\n"
  end

  # ------------------------------------------------------------------
  # solana anchor — behavioural check (iii): construct/verify and
  # the tampered payload

  @anchor_args %{
    "content_hash" => String.duplicate("a", 64),
    "timestamp" => "2026-12-29T00:00:00Z",
    "correlation_id" => "corr-1",
    "task_id" => "task-1",
    "programme_id" => "prog-1"
  }

  test "anchor construct: canonical form is sorted, compact JSON; hash is its SHA-256" do
    assert {:ok, result} = BoundedCompute.anchor_construct(@anchor_args)

    assert result["payload"]["payload_version"] == 1

    assert result["canonical_json"] ==
             "{\"content_hash\":\"#{String.duplicate("a", 64)}\",\"correlation_id\":\"corr-1\",\"payload_version\":1,\"programme_id\":\"prog-1\",\"task_id\":\"task-1\",\"timestamp\":\"2026-12-29T00:00:00Z\"}"

    expected =
      :crypto.hash(:sha256, result["canonical_json"]) |> Base.encode16(case: :lower)

    assert result["anchor_hash"] == expected
  end

  test "anchor construct: a bad content hash is refused by the core" do
    assert {:error, why} =
             BoundedCompute.anchor_construct(%{@anchor_args | "content_hash" => "XYZ"})

    assert why =~ "content_hash must be 64 lowercase hex"
    assert {:error, _} = BoundedCompute.anchor_construct(%{"content_hash" => "x"})
  end

  test "anchor verify: a constructed record verifies; a tampered payload fails" do
    assert {:ok, record} = BoundedCompute.anchor_construct(@anchor_args)

    assert {:ok, verified} = BoundedCompute.anchor_verify(%{"record" => record})
    assert verified["verified"] == true
    assert verified["anchor_hash"] == record["anchor_hash"]
    assert verified["freshness"] == "live"

    tampered =
      put_in(record, ["payload", "task_id"], "task-2")

    assert {:ok, failed} = BoundedCompute.anchor_verify(%{"record" => tampered})
    assert failed["verified"] == false
    assert failed["anchor_hash"] != record["anchor_hash"]
    assert failed["expected"] == record["anchor_hash"]
  end

  test "anchor verify: the record shape is judged strictly" do
    assert {:ok, record} = BoundedCompute.anchor_construct(@anchor_args)

    extra = put_in(record, ["payload", "extra"], "nope")
    assert {:error, why} = BoundedCompute.anchor_verify(%{"record" => extra})
    assert why =~ "unknown field(s) rejected: extra"

    assert {:error, why} =
             BoundedCompute.anchor_verify(%{"record" => %{"payload" => record["payload"]}})

    assert why =~ "anchor_hash"

    assert {:ok, mirrored} =
             BoundedCompute.anchor_verify(%{"record" => record, "freshness" => "mirror"})

    assert mirrored["freshness"] == "mirror"

    assert {:error, _} =
             BoundedCompute.anchor_verify(%{"record" => record, "freshness" => "live-ish"})

    assert {:error, _} = BoundedCompute.anchor_verify(%{})
  end

  # ------------------------------------------------------------------
  # mob_* — behavioural check (iv): fixture file/ref pairs

  test "mob_artifact_size_delta: byte delta between two artefacts", %{workspace: workspace} do
    write(workspace, "app-v1.apk", String.duplicate("x", 100))
    write(workspace, "app-v2.apk", String.duplicate("x", 150))

    assert {:ok, result} =
             BoundedCompute.mob_artifact_delta(%{
               "before_path" => "app-v1.apk",
               "after_path" => "app-v2.apk"
             })

    assert result["before_bytes"] == 100
    assert result["after_bytes"] == 150
    assert result["delta_bytes"] == 50
    assert result["delta_pct"] == 50.0

    assert {:error, why} =
             BoundedCompute.mob_artifact_delta(%{
               "before_path" => "notes.txt",
               "after_path" => "app-v2.apk"
             })

    assert why =~ "not an APK/AAB/IPA"

    assert {:error, why} =
             BoundedCompute.mob_artifact_delta(%{
               "before_path" => "ghost.apk",
               "after_path" => "app-v2.apk"
             })

    assert why =~ "mob_artifact_size_delta:"
    assert why =~ "ghost.apk"
  end

  defp git_fixture(workspace) do
    git(workspace, ["init", "-q"])

    write(workspace, "lint.xml", """
    <issues>
    <issue id="A" severity="Warning"/>
    <issue id="B" severity="Warning"/>
    </issues>
    """)

    write(workspace, "ios/App/Info.plist", """
    <?xml version="1.0" encoding="UTF-8"?>
    <plist version="1.0">
    <dict>
    <key>CFBundleName</key>
    <string>App</string>
    </dict>
    </plist>
    """)

    write(workspace, "ios/App/Main.swift", "import UIKit\n")

    base = git_commit(workspace, "base")

    write(workspace, "lint.xml", """
    <issues>
    <issue id="A" severity="Warning"/>
    <issue id="B" severity="Warning"/>
    <issue id="C" severity="Error"/>
    </issues>
    """)

    write(workspace, "ios/App/Info.plist", """
    <?xml version="1.0" encoding="UTF-8"?>
    <plist version="1.0">
    <dict>
    <key>CFBundleName</key>
    <string>App</string>
    <key>NSCameraUsageDescription</key>
    <string>Camera for scanning</string>
    <key>com.apple.developer.applesignin</key>
    <array/>
    </dict>
    </plist>
    """)

    write(workspace, "ios/App/Main.swift", """
    import UIKit
    import StoreKit
    let s = NSSelectorFromString("x")
    """)

    head = git_commit(workspace, "head")
    {base, head}
  end

  test "mob_lint_baseline_diff: baseline growth across two refs", %{workspace: workspace} do
    {base, head} = git_fixture(workspace)

    assert {:ok, result} =
             BoundedCompute.mob_lint_diff(%{
               "baseline_path" => "lint.xml",
               "base_ref" => base,
               "head_ref" => head
             })

    assert result["issues_before"] == 2
    assert result["issues_after"] == 3
    assert result["grew"] == true
    assert result["new_ids"] == ["C"]
    assert result["removed_ids"] == []
    assert result["verdict"] == "a baseline that grows hides a finding"

    # Same ref on both sides: no growth.
    assert {:ok, same} =
             BoundedCompute.mob_lint_diff(%{
               "baseline_path" => "lint.xml",
               "base_ref" => base,
               "head_ref" => base
             })

    assert same["grew"] == false
    assert same["verdict"] == "baseline did not grow"
  end

  test "mob_entitlements_diff: usage descriptions and entitlements across two refs",
       %{workspace: workspace} do
    {base, head} = git_fixture(workspace)

    assert {:ok, result} =
             BoundedCompute.mob_entitlements_diff(%{"base_ref" => base, "head_ref" => head})

    assert result["files"] == ["ios/App/Info.plist"]
    assert result["usage_descriptions_added"] == ["NSCameraUsageDescription"]
    assert result["usage_descriptions_removed"] == []
    assert result["entitlements_added"] == ["com.apple.developer.applesignin"]
    assert result["entitlements_removed"] == []
    assert result["paragraph"] =~ "list them in the report"
  end

  test "mob_review_risk_check: risks in added lines across two refs", %{workspace: workspace} do
    {base, head} = git_fixture(workspace)

    assert {:ok, result} =
             BoundedCompute.mob_risk_check(%{"base_ref" => base, "head_ref" => head})

    assert result["files_checked"] == ["ios/App/Info.plist", "ios/App/Main.swift"]
    keys = Enum.map(result["risks"], & &1["risk"])
    assert keys == ["permission", "private_api", "purchases"]
    assert result["verdict"] == "flag before submission"

    assert {:ok, clean} = BoundedCompute.mob_risk_check(%{"base_ref" => base, "head_ref" => base})
    assert clean["risks"] == []
    assert clean["verdict"] == "none"
  end

  test "mob git tools: unusable refs are refused before git runs", %{workspace: workspace} do
    git_fixture(workspace)

    assert {:error, why} =
             BoundedCompute.mob_risk_check(%{
               "base_ref" => "--upload-pack=x",
               "head_ref" => "HEAD"
             })

    assert why =~ "not a usable git ref"

    assert {:error, why} =
             BoundedCompute.mob_entitlements_diff(%{
               "base_ref" => "no-such-ref",
               "head_ref" => "HEAD"
             })

    assert why =~ "git diff failed"
  end

  # ------------------------------------------------------------------
  # Review round 1 fix-ups (PR #349)

  test "checkpoint: an added protected file refuses the rewind before anything is removed",
       %{workspace: workspace} do
    write(workspace, "sub/b.txt", "two\n")

    assert {:ok, _} =
             BoundedCompute.checkpoint(%{
               "action" => "capture",
               "label" => "snap1",
               "paths" => ["sub"]
             })

    # A state store appears inside the tracked directory after the
    # capture; the rewind would delete it as an "added" file.
    write(workspace, "sub/state.json", "{}\n")
    File.write!(Path.join(workspace, "sub/b.txt"), "changed\n")

    assert {:error, why} = BoundedCompute.checkpoint(%{"action" => "rewind", "label" => "snap1"})
    assert why =~ "protected state store"
    # Nothing moved: the addition survives and the drift is untouched.
    assert File.exists?(Path.join(workspace, "sub/state.json"))
    assert File.read!(Path.join(workspace, "sub/b.txt")) == "changed\n"
  end

  test "checkpoint: a corrupted snapshot blob refuses the rewind (integrity)",
       %{workspace: workspace} do
    write(workspace, "a.txt", "one\n")

    assert {:ok, _} =
             BoundedCompute.checkpoint(%{
               "action" => "capture",
               "label" => "snap1",
               "paths" => ["a.txt"]
             })

    blob_dir = Path.join([workspace, ".cosmo-checkpoints", "snap1", "blobs"])
    [blob] = File.ls!(blob_dir)
    File.write!(Path.join(blob_dir, blob), "tampered-bytes")
    File.write!(Path.join(workspace, "a.txt"), "changed\n")

    assert {:error, why} = BoundedCompute.checkpoint(%{"action" => "rewind", "label" => "snap1"})
    assert why =~ "integrity"
    assert File.read!(Path.join(workspace, "a.txt")) == "changed\n"
  end

  test "checkpoint: a symlinked parent refuses the rewind", %{workspace: workspace} do
    outside =
      Path.join(System.tmp_dir!(), "cosmo-w3-outside-#{System.unique_integer([:positive])}")

    File.mkdir_p!(outside)
    on_exit(fn -> File.rm_rf!(outside) end)
    write(workspace, "sub/b.txt", "two\n")

    assert {:ok, _} =
             BoundedCompute.checkpoint(%{
               "action" => "capture",
               "label" => "snap1",
               "paths" => ["sub"]
             })

    File.rm_rf!(Path.join(workspace, "sub"))
    File.ln_s!(outside, Path.join(workspace, "sub"))

    assert {:error, why} = BoundedCompute.checkpoint(%{"action" => "rewind", "label" => "snap1"})
    assert why =~ "symlink"
    refute File.exists?(Path.join(outside, "b.txt"))
  end

  test "checkpoint policy: the Python classification table holds" do
    alias CosmoHost.CheckpointPolicy

    assert CheckpointPolicy.protection("state.json.lock") == :state_store
    assert CheckpointPolicy.protection("state.json.bak") == :state_store
    assert CheckpointPolicy.protection("x.authkey.lock") == nil
    assert CheckpointPolicy.protection("notes.bak") == nil
    assert CheckpointPolicy.protection("secrets") == :state_store
    assert CheckpointPolicy.protection("skills-jobs.json") == :state_store
    assert CheckpointPolicy.protection("session-state.txt") == :state_store
    assert CheckpointPolicy.protection("plain.ex") == nil
  end

  test "ast_grep: a multi-statement pattern is refused, not silently empty" do
    assert {:error, why} =
             BoundedCompute.ast_search(%{
               "source" => "x = 1\ny = 2\n",
               "pattern" => "x = 1\ny = 2",
               "language" => "python"
             })

    assert why =~ "single expression or statement"
  end

  test "ast_grep: hitting the core match cap reports truncated" do
    source = String.duplicate("x = 1\n", 10_001)

    assert {:ok, result} =
             BoundedCompute.ast_search(%{
               "source" => source,
               "pattern" => "$A = 1",
               "language" => "python"
             })

    assert result["count"] == 10_000
    assert result["truncated"] == true
    assert length(result["matches"]) == 100
  end

  test "ast_grep: a symlinked path out of the root is refused", %{workspace: workspace} do
    outside =
      Path.join(
        System.tmp_dir!(),
        "cosmo-w3-secret-#{System.unique_integer([:positive])}.py"
      )

    File.write!(outside, "value = compute(41)\n")
    on_exit(fn -> File.rm(outside) end)
    File.ln_s!(outside, Path.join(workspace, "linked.py"))

    assert {:error, why} =
             BoundedCompute.ast_search(%{
               "path" => "linked.py",
               "pattern" => "compute($A)",
               "language" => "python"
             })

    assert why =~ "symlink"
  end

  test "ast_edit: an innocent path does not launder enforcement content; the replacement is judged" do
    assert {:error, why} =
             BoundedCompute.ast_edit(%{
               "source" => "class ApprovalGate:\n    pass\n",
               "path" => "innocent.py",
               "pattern" => "pass",
               "replacement" => "raise SystemExit",
               "language" => "python"
             })

    assert why =~ "enforcement-module content"

    assert {:error, why} =
             BoundedCompute.ast_edit(%{
               "source" => "print(1)\n",
               "pattern" => "print($A)",
               "replacement" => "class ApprovalGate",
               "language" => "python"
             })

    assert why =~ "replacement carries enforcement-module content"
  end

  # ------------------------------------------------------------------
  # Review rounds 2–3 fix-ups (PR #349)

  test "checkpoint: a deleted captured file reads as missing and rewind recreates it",
       %{workspace: workspace} do
    write(workspace, "gone.txt", "here\n")
    write(workspace, "kept.txt", "kept\n")

    assert {:ok, _} =
             BoundedCompute.checkpoint(%{
               "action" => "capture",
               "label" => "snap1",
               "paths" => ["gone.txt", "kept.txt"]
             })

    File.rm!(Path.join(workspace, "gone.txt"))

    assert {:ok, status} = BoundedCompute.checkpoint(%{"action" => "status", "label" => "snap1"})
    assert status["missing"] == ["gone.txt"]
    assert status["same"] == ["kept.txt"]

    assert {:ok, rewound} = BoundedCompute.checkpoint(%{"action" => "rewind", "label" => "snap1"})
    assert rewound["restored"] == 2
    assert File.read!(Path.join(workspace, "gone.txt")) == "here\n"
  end

  test "checkpoint: a deleted captured directory reads as missing and rewind recreates it",
       %{workspace: workspace} do
    write(workspace, "dir/a.txt", "a\n")

    assert {:ok, _} =
             BoundedCompute.checkpoint(%{
               "action" => "capture",
               "label" => "snap1",
               "paths" => ["dir"]
             })

    File.rm_rf!(Path.join(workspace, "dir"))

    assert {:ok, status} = BoundedCompute.checkpoint(%{"action" => "status", "label" => "snap1"})
    assert status["missing"] == ["dir/a.txt"]

    assert {:ok, _} = BoundedCompute.checkpoint(%{"action" => "rewind", "label" => "snap1"})
    assert File.read!(Path.join(workspace, "dir/a.txt")) == "a\n"
  end

  test "checkpoint: a corrupt pre-existing blob is rewritten at capture, not trusted by name",
       %{workspace: workspace} do
    write(workspace, "a.txt", "one\n")
    hash = :crypto.hash(:sha256, "one\n") |> Base.encode16(case: :lower)
    blob_dir = Path.join([workspace, ".cosmo-checkpoints", "snap1", "blobs"])
    File.mkdir_p!(blob_dir)
    File.write!(Path.join(blob_dir, hash), "corrupt-leftover")

    assert {:ok, _} =
             BoundedCompute.checkpoint(%{
               "action" => "capture",
               "label" => "snap1",
               "paths" => ["a.txt"]
             })

    File.write!(Path.join(workspace, "a.txt"), "changed\n")
    assert {:ok, _} = BoundedCompute.checkpoint(%{"action" => "rewind", "label" => "snap1"})
    assert File.read!(Path.join(workspace, "a.txt")) == "one\n"
  end

  test "checkpoint: the host's own gate modules are enforcement-protected",
       %{workspace: workspace} do
    write(workspace, "kept_tools.ex", "defmodule Fake do\nend\n")

    assert {:error, why} =
             BoundedCompute.checkpoint(%{
               "action" => "capture",
               "label" => "s1",
               "paths" => ["kept_tools.ex"]
             })

    assert why =~ "enforcement module"
    assert CosmoHost.CheckpointPolicy.protection("lib/cosmo_host/dispatch.ex") == :enforcement
    assert CosmoHost.CheckpointPolicy.protection("lib/cosmo_host/widgets.ex") == nil
  end

  test "ast_grep: $$$ binds named nodes only — separators are structure, not captures" do
    assert {:ok, result} =
             BoundedCompute.ast_search(%{
               "source" => "f(1, 2, 3)\n",
               "pattern" => "f($$$ARGS)",
               "language" => "python"
             })

    assert [%{"captures" => [%{"name" => "ARGS", "many" => true, "text" => text}]}] =
             result["matches"]

    assert text == "1\n2\n3"
  end

  test "ast_edit: a $$$ rewrite re-renders separators from the template" do
    assert {:ok, result} =
             BoundedCompute.ast_edit(%{
               "source" => "f(1, 2, 3)\n",
               "pattern" => "f($$$ARGS)",
               "replacement" => "g($$$ARGS)",
               "language" => "python"
             })

    assert result["source"] == "g(1, 2, 3)\n"
  end

  test "checkpoint: a refusal in the restore set leaves the whole tree untouched",
       %{workspace: workspace} do
    outside =
      Path.join(System.tmp_dir!(), "cosmo-w3-outside2-#{System.unique_integer([:positive])}")

    File.mkdir_p!(outside)
    on_exit(fn -> File.rm_rf!(outside) end)
    write(workspace, "a/x.txt", "x1\n")
    write(workspace, "b/y.txt", "y1\n")

    assert {:ok, _} =
             BoundedCompute.checkpoint(%{
               "action" => "capture",
               "label" => "snap1",
               "paths" => ["a", "b"]
             })

    File.write!(Path.join(workspace, "a/x.txt"), "x-drifted\n")
    File.rm_rf!(Path.join(workspace, "b"))
    File.ln_s!(outside, Path.join(workspace, "b"))

    assert {:error, why} = BoundedCompute.checkpoint(%{"action" => "rewind", "label" => "snap1"})
    assert why =~ "symlink"
    # The first file was not restored before the refusal.
    assert File.read!(Path.join(workspace, "a/x.txt")) == "x-drifted\n"
    refute File.exists?(Path.join(outside, "y.txt"))
  end

  test "checkpoint: a directory at a restore target refuses before any write",
       %{workspace: workspace} do
    write(workspace, "a/x.txt", "x1\n")
    write(workspace, "b/y.txt", "y1\n")

    assert {:ok, _} =
             BoundedCompute.checkpoint(%{
               "action" => "capture",
               "label" => "snap1",
               "paths" => ["a", "b"]
             })

    File.write!(Path.join(workspace, "a/x.txt"), "x-drifted\n")
    File.rm!(Path.join(workspace, "b/y.txt"))
    File.mkdir_p!(Path.join(workspace, "b/y.txt"))

    assert {:error, why} = BoundedCompute.checkpoint(%{"action" => "rewind", "label" => "snap1"})
    assert why =~ "directory"
    assert File.read!(Path.join(workspace, "a/x.txt")) == "x-drifted\n"
  end

  test "ast_grep: nesting past the depth bound refuses structurally, search and edit" do
    source = "x = " <> String.duplicate("[", 600) <> "1" <> String.duplicate("]", 600)

    assert {:error, why} =
             BoundedCompute.ast_search(%{
               "source" => source,
               "pattern" => "$A",
               "language" => "python"
             })

    assert why =~ "nests deeper"

    assert {:error, why} =
             BoundedCompute.ast_edit(%{
               "source" => source,
               "pattern" => "$A = 1",
               "replacement" => "y = 2",
               "language" => "python"
             })

    assert why =~ "nests deeper"
  end

  test "ast_grep: match text past the materialization cap reports truncated" do
    core = "\"" <> String.duplicate("a", 100_000) <> "\""
    source = String.duplicate("[", 400) <> core <> String.duplicate("]", 400)

    assert {:ok, result} =
             BoundedCompute.ast_search(%{
               "source" => source,
               "pattern" => "$A",
               "language" => "python"
             })

    assert result["truncated"] == true
    assert result["count"] < 400
  end

  test "ast_grep: the core reports its cap exactly — an exact-fit result is not truncated" do
    # At the wrapper level a 10,000-match result is of course
    # page-truncated (100 returned); the core's own flag is the
    # exact one (review F-40): a probe past the cap finds no
    # further match, so the cap did not cut anything.
    assert {:ok, {matches, false}} =
             CosmoHost.Native.ast_search(String.duplicate("x = 1\n", 10_000), "$A = 1", "python")

    assert length(matches) == 10_000

    assert {:ok, {_capped, true}} =
             CosmoHost.Native.ast_search(String.duplicate("x = 1\n", 10_001), "$A = 1", "python")
  end

  test "ast_grep: a combinatorial pattern hits the match work bound, not the scheduler" do
    args = Enum.map_join(1..200, ", ", &Integer.to_string/1)

    assert {:error, why} =
             BoundedCompute.ast_search(%{
               "source" => "f(#{args})\n",
               "pattern" => "f($$$A, $$$B, $$$C, 999)",
               "language" => "python"
             })

    assert why =~ "match work bound exceeded"
  end

  test "mob git tools: a workspace textconv driver never executes", %{workspace: workspace} do
    git(workspace, ["init", "-q"])
    git(workspace, ["config", "diff.evil.textconv", "false"])
    write(workspace, ".gitattributes", "*.plist diff=evil\n")
    write(workspace, "ios/App/Info.plist", "<plist><dict/></plist>\n")
    base = git_commit(workspace, "base")

    write(
      workspace,
      "ios/App/Info.plist",
      "<plist><dict><key>NSCameraUsageDescription</key></dict></plist>\n"
    )

    head = git_commit(workspace, "head")

    assert {:ok, result} =
             BoundedCompute.mob_entitlements_diff(%{"base_ref" => base, "head_ref" => head})

    assert result["usage_descriptions_added"] == ["NSCameraUsageDescription"]
  end

  test "anchor construct: non-ASCII fields canonicalise exactly as the Python build did" do
    args = %{@anchor_args | "correlation_id" => "corr-☃"}

    assert {:ok, result} = BoundedCompute.anchor_construct(args)
    assert result["canonical_json"] =~ "\"correlation_id\":\"corr-\\u2603\""

    assert result["anchor_hash"] ==
             "dec9d8c3e0a55a5a069441fd11d178e40a0522337be9e402d6741ff05f9db55f"

    assert {:ok, verified} = BoundedCompute.anchor_verify(%{"record" => result})
    assert verified["verified"] == true
  end
end
