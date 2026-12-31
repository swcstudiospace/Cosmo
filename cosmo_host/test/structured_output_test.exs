defmodule CosmoHost.StructuredOutputTest do
  @moduledoc """
  Superlean-deepening W4 — the structured-output hook conformance
  proof (design D4, Option A).

  Every one of the 72 served tools is exercised through
  `KeptTools.run/2`, the single choke point, and every outcome —
  success or served error — must arrive in the envelope:
  structured JSON (`Jason.encode!/1` must not raise) carrying its
  XML-tagged form (`xml`, an `<event …>` document rendered by
  `CosmoHost.Dispatch.xml_event_envelope/6`, the same renderer
  that stamps dispatch event payloads).

  `qua_gates_run` is exercised against a throwaway fixture Mix +
  Cargo project (via the `:app_root` override) so the contract
  run does not recursively run this suite; the tool's own legs
  (mix test, cargo test) really execute against the fixture.

  The non-ASCII exercise is `skill_read` of `roster/prime`, whose
  carried content contains em dashes (U+2014): the envelope must
  carry the content unshaped-by-nothing and un-crashed — the W4
  xmerl root fix is what makes the XML twin renderable at all.
  """
  use ExUnit.Case, async: false

  alias CosmoHost.KeptTools

  @forge_spec %{
    "kind" => "tool",
    "name" => "envelope_probe",
    "capability" => "Probes the structured-output envelope.",
    "answers_gap" => "manual: W4 conformance fixture",
    "category" => "read",
    "risk_class" => "R0",
    "contract" => %{"inputs" => ["x"], "outputs" => ["y"]},
    "verification_plan" => ["unit_tests", "trial_invocation"]
  }

  @args %{
    "qua_gates_run" => %{},
    "qua_secret_scan" => %{},
    "qua_supply_chain_check" => %{},
    "lead_roster_status" => %{},
    "lead_doctor" => %{},
    "lead_brief" => %{},
    "lead_receipt_check" => %{"ref" => "no-such-receipt"},
    "omega_capacity" => %{},
    "durable_status" => %{},
    "cron_jobs_list" => %{},
    "ult_status" => %{},
    "ult_ship_assess" => %{},
    "ult_sessions_list" => %{},
    "ult_session_get" => %{"session_id" => "no-such-session"},
    "skill_read" => %{"id" => "commands/audit"},
    "forge_run" => %{"spec" => @forge_spec},
    "dispatch" => %{
      "seat" => "ember",
      "task" => "envelope conformance probe",
      "idempotency_key" => "w4-conformance-probe"
    },
    # Wave 1 desk core: approval-required tools are exercised
    # unapproved here — the refusal is itself an enveloped outcome.
    "lead_docs_search" => %{"query" => "envelope"},
    "lead_ownership_resolve" => %{"paths" => ["lib/cosmo_host/kept_tools.ex"]},
    "lead_event_emit" => %{"kind" => "conformance.probe"},
    "lead_render_prompt" => %{},
    "lead_intake_next" => %{},
    "lead_intake_ack" => %{"intake_id" => "in-none", "status" => "accepted"},
    "lead_graph_register" => %{"graph_id" => "w4-probe", "repo" => "Cosmo"},
    "lead_graph_state" => %{"graph_id" => "w4-probe", "node_id" => "n1", "action" => "claim"},
    "lead_bus_start" => %{"runtime" => "desk", "goal" => "envelope conformance probe"},
    "lead_bus_wait" => %{"job_id" => "bus-none", "timeout_sec" => 1},
    "sys_index_query" => %{"sql" => "SELECT 1"},
    "sys_events_query" => %{},
    "sys_cache" => %{"action" => "get", "key" => "conformance"},
    "sys_contract_propose" => %{
      "surface" => "contracts/probe.ex",
      "body" => "probe",
      "version" => "1",
      "summary" => "probe",
      "breaking" => false,
      "consumers_required" => ["probe"]
    },
    "sys_design_artifact_get" => %{"path" => "no-such-artifact.md", "ref" => "HEAD"},
    "qua_receipt_approve" => %{"receipt_path" => "no-such-receipt.json"},
    "qua_contract_ack" => %{"change_id" => "ct-probe", "ack" => true, "note" => "probe"},
    "qua_contract_ack_status" => %{"change_id" => "ct-probe"},
    # Wave 2 state writes: approval-required tools are exercised
    # unapproved here too; the two unapproved ones exercise their
    # structured-error paths (no live gateway in the fixture).
    "cron_job_create" => %{"prompt" => "envelope conformance probe", "session" => "agt-none"},
    "cron_job_remove" => %{"job_id" => "sch-none"},
    "ult_track_complete" => %{"state" => "sessions/none.json"},
    "ult_session_mark" => %{"state" => "sessions/none.json", "mark" => "synced"},
    "substrate_graph_claim" => %{
      "graph_id" => "g-none",
      "node_id" => "n-none",
      "session_id" => "s-none"
    },
    "substrate_graph_release" => %{
      "graph_id" => "g-none",
      "node_id" => "n-none",
      "lease_id" => "l-none"
    },
    "substrate_graph_complete" => %{
      "graph_id" => "g-none",
      "node_id" => "n-none",
      "lease_id" => "l-none"
    },
    "substrate_graph_heartbeat" => %{
      "graph_id" => "g-none",
      "node_id" => "n-none",
      "lease_id" => "l-none"
    },
    "infra_db_health" => %{},
    # Wave 3 bounded compute: checkpoint is exercised unapproved
    # here — the refusal is itself an enveloped outcome. The mob
    # git tools run against the fixture's parent directory, where
    # their git reads fail into structured outcomes (a missing
    # baseline reads as empty; a failed diff is an error).
    "ast_grep" => %{"source" => "x = 1\n", "pattern" => "$A = 1", "language" => "python"},
    "ast_edit" => %{
      "source" => "print(1)\n",
      "pattern" => "print($A)",
      "replacement" => "echo($A)",
      "language" => "python"
    },
    "checkpoint" => %{"action" => "list"},
    "substrate_solana_anchor_construct" => %{
      "content_hash" => String.duplicate("a", 64),
      "timestamp" => "2026-12-29T00:00:00Z",
      "correlation_id" => "corr-w4",
      "task_id" => "task-w4",
      "programme_id" => "prog-w4"
    },
    "substrate_solana_anchor_verify" => %{
      "record" => %{
        "payload" => %{
          "payload_version" => 1,
          "content_hash" => String.duplicate("a", 64),
          "timestamp" => "2026-12-29T00:00:00Z",
          "correlation_id" => "corr-w4",
          "task_id" => "task-w4",
          "programme_id" => "prog-w4"
        },
        "anchor_hash" => String.duplicate("b", 64)
      }
    },
    # Storefront W3: the 19 store_* tools. Paper mode throughout:
    # submit is exercised unapproved (the refusal is enveloped);
    # reads against absent records exercise their enveloped error
    # paths; the Keepa read degrades to history_signal absent.
    "store_candidate_add" => %{
      "source_lane" => "alibaba",
      "source_ref" => "envelope-probe",
      "title_claim" => "envelope conformance probe candidate"
    },
    "store_candidate_list" => %{},
    "store_candidate_get" => %{"candidate_id" => "cand-none"},
    "store_margin_evaluate" => %{"candidate_id" => "cand-none", "params" => %{}},
    "store_margin_get" => %{"evaluation_id" => "eval-none"},
    "store_provenance_record" => %{
      "asin" => "B0NONE0000",
      "lot_ref" => "lot-probe",
      "doc_kind" => "invoice"
    },
    "store_provenance_get" => %{"asin" => "B0NONE0000"},
    "store_gate_check" => %{
      "subject" => "B0NONE0000",
      "gate_kind" => "asin",
      "state" => "approved"
    },
    "store_compliance_check" => %{"candidate_id" => "cand-none"},
    "store_listing_draft" => %{"candidate_id" => "cand-none", "kind" => "offer_existing"},
    "store_listing_validate" => %{"listing_id" => "lst-none"},
    "store_listing_submit" => %{"listing_id" => "lst-none"},
    "store_tags_set" => %{
      "subject" => "B0NONE0000",
      "facet" => "offer",
      "tag" => "coupon_candidate"
    },
    "store_tags_query" => %{},
    "store_upsell_plan" => %{"listing_id" => "lst-none"},
    "store_upsell_get" => %{"plan_id" => "plan-none"},
    "store_keepa_get" => %{"asin" => "B0NONE0000"},
    "store_fees_estimate" => %{
      "category" => "home_and_kitchen",
      "price_cents" => 3995,
      "weight_grams" => 200,
      "size_tier" => "standard_parcel"
    },
    "store_status" => %{},
    "app_tools_load" => %{
      "app" => "fixture_echo",
      "task_id" => "conformance",
      "unload" => true,
      "approved" => true
    },
    "mcp_call" => %{},
    "dap_stop" => %{},
    "tool_search" => %{"query" => "vercel deployments"},
    "tool_describe" => %{"name" => "mcp_call"},
    "tool_call" => %{},
    # Wave 11 agent session registry (A-01 + A-08): the reads answer
    # from the test engine's journal; resume/fork are exercised
    # unapproved — the refusal is itself an enveloped outcome.
    "agent_sessions_list" => %{},
    "agent_session_get" => %{"session_id" => "no-such-session"},
    "agent_session_resume" => %{"session_id" => "no-such-session"},
    "agent_session_fork" => %{"parent_session_id" => "no-such-session"},
    "web_preview_check" => %{},
    "web_vercel_deployments" => %{},
    "web_vercel_promote" => %{},
    "web_vercel_rollback" => %{},
    "infra_railway_status" => %{},
    "infra_railway_logs" => %{},
    "infra_railway_variable_names" => %{},
    "infra_railway_redeploy" => %{},
    "infra_tailscale_status" => %{},
    "infra_vps_units" => %{},
    "mcp_tools" => %{},
    "a2a_discover" => %{},
    "a2a_task" => %{},
    "a2a_send" => %{},
    "skill_view" => %{},
    "harness_get" => %{},
    "harness_list" => %{},
    "skill_manage" => %{},
    "manage_skill" => %{},
    "harness_upsert" => %{},
    "harness_delete" => %{},
    "harness_refine" => %{},
    "harness_rollback" => %{},
    "web_fetch" => %{},
    "web_extract" => %{},
    "web_search" => %{"query" => "cosmo"},
    "mob_artifact_size_delta" => %{
      "before_path" => "no-such.apk",
      "after_path" => "no-such-2.apk"
    },
    "mob_lint_baseline_diff" => %{
      "baseline_path" => "lint.xml",
      "base_ref" => "HEAD",
      "head_ref" => "HEAD"
    },
    "mob_entitlements_diff" => %{"base_ref" => "HEAD", "head_ref" => "HEAD"},
    "mob_review_risk_check" => %{"base_ref" => "HEAD", "head_ref" => "HEAD"},
    "lsp_diagnostics" => %{"path" => "/nonexistent/file.rs"},
    "sys_lsp_diagnostics" => %{"path" => "/nonexistent/file.rs"},
    "lsp_definition" => %{"path" => "/nonexistent/file.rs", "line" => 0, "character" => 0},
    "lsp_references" => %{"path" => "/nonexistent/file.rs"},
    "lsp_hover" => %{"path" => "/nonexistent/file.rs", "line" => 0, "character" => 0},
    "lsp_symbols" => %{"path" => "/nonexistent/file.rs"},
    "lsp_status" => %{},
    # Books personalisation engine: fulfil_submit is exercised
    # unapproved here — the refusal is itself an enveloped outcome.
    # The remaining probes take refusal/list paths (unknown ids,
    # empty registrations), which are enveloped outcomes too.
    "book_title_register" => %{"title_id" => "w4-probe", "story_source" => %{}},
    "book_title_get" => %{},
    "book_asset_ingest" => %{},
    "book_asset_list" => %{},
    "book_profile_list" => %{},
    "book_render_personalised" => %{"title_id" => "no-such-title"},
    "book_render_catalogue" => %{"title_id" => "no-such-title"},
    "book_preflight_get" => %{"render_id" => "no-such-render"},
    "book_colouring_assemble" => %{},
    "book_order_intake" => %{},
    "book_order_get" => %{},
    "book_fulfil_plan" => %{"order_id" => "no-such-order"},
    "book_fulfil_submit" => %{"order_id" => "no-such-order"},
    "book_catalogue_sync" => %{"title_id" => "no-such-title"},
    "book_status" => %{}
  }

  setup do
    fixture = build_fixture_app()
    previous = Application.get_env(:cosmo_host, :app_root)
    Application.put_env(:cosmo_host, :app_root, fixture)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:cosmo_host, :app_root, previous),
        else: Application.delete_env(:cosmo_host, :app_root)

      File.rm_rf!(fixture)
    end)

    :ok
  end

  defp build_fixture_app do
    root =
      Path.join(
        System.tmp_dir!(),
        "omega-w4-gates-fixture-#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(Path.join(root, "test"))
    File.mkdir_p!(Path.join(root, "native/cosmo_native/src"))

    File.write!(Path.join(root, "mix.exs"), """
    defmodule W4Fixture.MixProject do
      use Mix.Project
      def project, do: [app: :w4_fixture, version: "0.1.0"]
      def application, do: [extra_applications: []]
    end
    """)

    File.write!(Path.join(root, "test/test_helper.exs"), "ExUnit.start()\n")

    File.write!(Path.join(root, "test/trivial_test.exs"), """
    defmodule W4Fixture.TrivialTest do
      use ExUnit.Case, async: true
      test "the fixture suite passes", do: assert(1 + 1 == 2)
    end
    """)

    File.write!(Path.join(root, "mix.lock"), "")
    File.write!(Path.join(root, "native/cosmo_native/Cargo.lock"), "")

    File.write!(Path.join(root, "native/cosmo_native/Cargo.toml"), """
    [package]
    name = "cosmo_native_w4_fixture"
    version = "0.1.0"
    edition = "2021"

    [lib]
    path = "src/lib.rs"
    """)

    File.write!(
      Path.join(root, "native/cosmo_native/src/lib.rs"),
      "#[no_mangle]\npub extern \"C\" fn fixture() -> u32 { 4 }\n"
    )

    root
  end

  defp assert_envelope(tool, outcome) do
    envelope =
      case outcome do
        {:ok, env} ->
          assert env["ok"] == true, "#{tool}: ok envelope must carry ok=true"
          assert is_map(env["result"]), "#{tool}: ok envelope must carry a result map"
          env

        {:error, env} when is_map(env) ->
          assert env["ok"] == false, "#{tool}: error envelope must carry ok=false"
          assert is_binary(env["error"]), "#{tool}: error envelope must carry an error string"
          env

        other ->
          flunk("#{tool}: outcome escaped the envelope: #{inspect(other)}")
      end

    assert envelope["tool"] == tool
    assert is_binary(envelope["xml"]), "#{tool}: envelope must carry its XML-tagged form"
    assert envelope["xml"] =~ ~s(<event class="#{tool}")
    assert envelope["xml"] =~ ~r/dispatch_id="tool-[0-9a-f]+" seq="[1-9]\d*"/
    # structured JSON: the whole envelope must encode as JSON
    assert is_binary(Jason.encode!(envelope))
    envelope
  end

  test "all served tools return through the envelope" do
    assert length(KeptTools.tools()) == map_size(@args)
    assert Enum.sort(Map.keys(@args)) == Enum.sort(KeptTools.tools())

    for tool <- KeptTools.tools() do
      assert_envelope(tool, KeptTools.run(tool, @args[tool]))
    end
  end

  test "a non-ASCII tool payload is enveloped, XML-tagged and un-crashed" do
    assert {:ok, envelope} = KeptTools.run("skill_read", %{"id" => "roster/prime"})
    assert envelope["ok"] == true
    content = envelope["result"]["content"]
    # the carried roster skill contains em dashes (U+2014)
    assert content =~ "—"
    # the XML twin carries the payload too — rendered, not dropped
    assert envelope["xml"] =~ "—"
    assert is_binary(Jason.encode!(envelope))
  end

  test "a served tool's error is enveloped with the symmetric shape" do
    assert {:error, envelope} =
             KeptTools.run("dispatch", %{
               "seat" => "ember",
               "task" => "conformance — café",
               "idempotency_key" => "w4-error-probe"
             })

    assert envelope["tool"] == "dispatch"
    assert envelope["ok"] == false
    assert envelope["error"] =~ "ledger disabled"
    assert envelope["xml"] =~ ~s(<event class="dispatch")
  end

  test "each invocation's xml has a unique dispatch_id/seq" do
    assert {:ok, a} = KeptTools.run("cron_jobs_list")
    assert {:ok, b} = KeptTools.run("cron_jobs_list")
    id = fn xml -> Regex.run(~r/dispatch_id="([^"]+)" seq="(\d+)"/, xml) end
    assert id.(a["xml"]) != id.(b["xml"])
    # seq is node-monotonic, not random (F-2).
    seq = fn xml -> Regex.run(~r/seq="(\d+)"/, xml) |> List.last() |> String.to_integer() end
    assert seq.(b["xml"]) > seq.(a["xml"])
    refute a["xml"] == b["xml"]
  end

  test "jsonable stringifies unrepresentable leaves so Jason encoding never raises" do
    # Non-finite floats cannot be constructed in Erlang at all
    # (binary float matches reject inf/nan bit patterns), so the
    # constructible unrepresentable leaves are pids, references
    # and functions — jsonable/1 must stringify every one of them.
    value =
      KeptTools.jsonable(%{
        "pid" => self(),
        "ref" => make_ref(),
        "fun" => fn -> 1 end,
        "finite" => 1.5
      })

    assert is_binary(Jason.encode!(value))
    assert value["pid"] =~ "#PID"
    assert value["ref"] =~ "#Reference"
    assert value["finite"] == 1.5
  end

  test "jsonable sanitizes invalid UTF-8 in values and keys so Jason never raises" do
    raw = "ok" <> <<0xFF, 0xFE>> <> "tail"
    value = KeptTools.jsonable(%{raw => raw, "list" => [raw]})

    assert is_binary(Jason.encode!(value))
    assert Enum.all?(Map.keys(value), &String.valid?/1)
    assert String.valid?(hd(value["list"]))
    assert hd(value["list"]) =~ "ok"
    assert hd(value["list"]) =~ "tail"
  end

  test "a huge binary served error is bounded in the envelope (no unbounded leak)" do
    huge = String.duplicate("s", 5_000)

    assert {:error, envelope} =
             KeptTools.run("dispatch", %{"seat" => huge, "task" => "x", "idempotency_key" => "k"})

    assert String.length(envelope["error"]) <= 500
    assert envelope["error"] =~ "unknown seat"
    refute envelope["error"] == huge
    assert is_binary(Jason.encode!(envelope))
  end

  test "ok envelope carries exactly tool/ok/result/xml (no result-field leak)" do
    assert {:ok, envelope} = KeptTools.run("cron_jobs_list")
    assert Enum.sort(Map.keys(envelope)) == ["ok", "result", "tool", "xml"]
    refute Map.has_key?(envelope, "jobs")
  end

  test "SafeText and jsonable sanitize atoms (values and keys)" do
    # An atom carrying invalid UTF-8 cannot exist: binary_to_atom/2
    # rejects invalid UTF-8 (and names over 255 codepoints), so the
    # atom leg is exercised with a valid long atom instead — the
    # invalid-UTF-8 legs are covered for binaries in the tests
    # above and below.
    atom = String.to_atom("bad" <> String.duplicate("t", 200))
    reason = CosmoHost.SafeText.reason(atom)
    assert String.valid?(reason)
    assert String.length(reason) <= 500
    assert is_binary(Jason.encode!(%{"error" => reason}))

    value = KeptTools.jsonable(%{atom => atom, "list" => [atom]})
    assert is_binary(Jason.encode!(value))
    assert Enum.all?(Map.keys(value), &String.valid?/1)
    assert String.valid?(hd(value["list"]))
  end

  test "SafeText bounds deeply nested/huge/invalid-UTF8 reasons" do
    deep = Enum.reduce(1..50, "x", fn _, acc -> [acc] end)
    assert CosmoHost.SafeText.reason(deep) == "tool error"

    huge = String.duplicate("s", 5_000) <> <<0xFF>>
    reason = CosmoHost.SafeText.reason(huge)
    assert String.length(reason) <= 500
    assert String.valid?(reason)
    assert is_binary(Jason.encode!(%{"error" => reason}))
  end

  test "SafeText keeps exception text and collapses non-exception structs" do
    assert CosmoHost.SafeText.reason(%RuntimeError{message: "boom"}) == "boom"
    assert CosmoHost.SafeText.reason(%ArgumentError{message: "bad arg"}) == "bad arg"
    assert CosmoHost.SafeText.reason(%Date{year: 2024, month: 1, day: 1}) == "tool error"
  end

  test "SafeText collapses unsafe composites but renders all-safe tuple/list/keyword reasons" do
    assert CosmoHost.SafeText.reason(%{"detail" => "boom"}) == "boom"
    assert CosmoHost.SafeText.reason(%{"pid" => self()}) == "tool error"
    assert CosmoHost.SafeText.reason(["a" | "b"]) == "tool error"
    # One unsafe leaf fails the whole composite closed.
    assert CosmoHost.SafeText.reason({:some, self()}) == "tool error"
    assert CosmoHost.SafeText.reason([%{"detail" => "boom"}]) == "boom"
    # All-safe composites keep their diagnostics (pre-W4 legibility).
    assert CosmoHost.SafeText.reason({:some, "tuple detail"}) == "some: tuple detail"
    assert CosmoHost.SafeText.reason({:error, "dispatch: boom"}) == "dispatch: boom"
    assert CosmoHost.SafeText.reason({:refused, "nope"}) == "nope"
    assert CosmoHost.SafeText.reason(reason: "boom", code: 42) == "reason: boom; code: 42"
  end

  test "SafeText bounds a map of 100 large binaries without materialising it" do
    huge = Map.new(1..100, fn n -> {"k#{n}", String.duplicate("s", 5_000)} end)
    assert CosmoHost.SafeText.reason(huge) == "tool error"
    assert String.length(CosmoHost.SafeText.bounded_inspect(huge)) <= 500
  end

  test "jsonable does not silently drop entries whose sanitized keys collide" do
    value = KeptTools.jsonable(%{<<0xFF>> => 1, <<0xFE>> => 2})
    assert map_size(value) == 2
    assert Enum.sort(Map.values(value)) == [1, 2]
  end

  test "CESU-8 lone surrogates are replaced, not passed through to Jason/XML (F-1/F-2/F-3)" do
    surrogate = <<0xED, 0xA0, 0x80>>
    assert CosmoHost.SafeText.sanitize_binary("a" <> surrogate <> "b") == "a?b"
    # Structurally complete but out-of-range/overlong sequences are
    # consumed whole as one "?", not shredded per byte (F-23), and
    # the XML twin shares the same decode.
    assert CosmoHost.SafeText.sanitize_binary("a" <> <<0xF4, 0x90, 0x80, 0x80>> <> "b") == "a?b"
    assert CosmoHost.SafeText.sanitize_binary("a" <> <<0xE0, 0x80, 0x80>> <> "b") == "a?b"

    assert CosmoHost.SafeText.xml_safe_text("a" <> <<0xF4, 0x90, 0x80, 0x80, 0x01>> <> "b") ==
             "a??b"

    assert CosmoHost.SafeText.xml_safe_text("a" <> surrogate <> "b") == "a?b"
    assert CosmoHost.SafeText.reason("x" <> surrogate) == "x?"
    assert is_binary(Jason.encode!(%{"e" => CosmoHost.SafeText.reason(surrogate)}))

    value = KeptTools.jsonable(%{surrogate => surrogate, "list" => [surrogate]})
    assert is_binary(Jason.encode!(value))
    assert value["?"] == "?"
    assert value["list"] == ["?"]
    refute inspect(value) =~ "237"

    assert {:error, why} = KeptTools.run(surrogate, %{})
    assert is_binary(Jason.encode!(%{"error" => why}))
    refute why =~ surrogate
  end

  test "jsonable keeps a nil key distinct from an empty-string key in either order" do
    for value <- [
          KeptTools.jsonable(%{nil => "nil-val", "" => "empty-val"}),
          KeptTools.jsonable(%{"" => "empty-val", nil => "nil-val"})
        ] do
      assert map_size(value) == 2
      assert Enum.sort(Map.values(value)) == ["empty-val", "nil-val"]
      assert value["nil"] == "nil-val"
      assert value[""] == "empty-val"
    end
  end

  test "SafeText collapses a nested composite over the cumulative budget" do
    leaf = String.duplicate("s", 500)
    inner = List.duplicate(leaf, 100)
    huge = List.duplicate(inner, 100)
    assert CosmoHost.SafeText.reason(huge) == "tool error"
  end

  test "a raising served tool is enveloped as an error, not escaped" do
    # lead_doctor deadlines add the arg to an integer: a string raises.
    assert {:error, envelope} = KeptTools.run("lead_doctor", %{"deadline_ms" => "soon"})
    assert envelope["tool"] == "lead_doctor"
    assert envelope["ok"] == false
    assert is_binary(envelope["error"])
    assert envelope["xml"] =~ ~s(<event class="lead_doctor")
    assert is_binary(Jason.encode!(envelope))
  end

  test "jsonable handles a forged non-atom __struct__ without raising (F-1)" do
    assert KeptTools.jsonable(%{__struct__: 123, x: 1}) == %{"x" => 1}
    assert KeptTools.jsonable(%{"r" => %{"y" => 2, __struct__: "nope"}}) == %{"r" => %{"y" => 2}}
    assert is_binary(Jason.encode!(KeptTools.jsonable(%{__struct__: 123, x: 1})))
  end

  test "SafeText filter applies to binary, exception and composite reasons too (F-1)" do
    alias CosmoHost.SafeText
    # Bare binary carrying the same text the map filter collapses.
    assert SafeText.reason("connect failed password=<redacted>") == "tool error"
    assert SafeText.reason("open /home/runner/secret.txt failed") == "tool error"
    # Exception message shape.
    assert SafeText.reason(%RuntimeError{message: "Bearer abcdefgh12345678"}) == "tool error"
    # Composite shapes: {:error, binary} unwraps, list leaves join.
    assert SafeText.reason({:error, "open /home/runner/secret.txt failed"}) == "tool error"
    assert SafeText.reason(["crash at lib/foo.ex:12"]) == "tool error"
    # Benign text in every shape still renders.
    assert SafeText.reason("plain failure") == "plain failure"
    assert SafeText.reason({:error, "plain failure"}) == "plain failure"
    assert SafeText.reason(%RuntimeError{message: "plain failure"}) == "plain failure"
  end

  test "SafeText fails closed on non-listed roots, punctuated/short secrets, composite straddle (F-6/F-7/F-13)" do
    alias CosmoHost.SafeText
    assert SafeText.reason("open /srv/app/secret.txt failed") == "tool error"
    assert SafeText.reason("open /opt/x/credentials failed") == "tool error"
    assert SafeText.reason("open /data/app/blob failed") == "tool error"
    assert SafeText.reason("open config/secret.txt failed") == "tool error"
    assert SafeText.reason("password=p@ss.w0rd!") == "tool error"
    assert SafeText.reason("password=xy") == "tool error"
    assert SafeText.reason("token=ab-cd!efghij0123456789") == "tool error"
    assert SafeText.reason("Bearer ab-cd!ef0123456789abcd") == "tool error"
    straddle = String.duplicate("a", 490) <> " " <> String.duplicate("b1", 30)
    assert SafeText.reason({:error, straddle}) == "tool error"
  end

  test "SafeText collapses a secret/path-bearing map diagnostic field (F-2)" do
    assert CosmoHost.SafeText.reason(%{"detail" => "boom"}) == "boom"

    assert CosmoHost.SafeText.reason(%{"detail" => "connect failed password=hunter2"}) ==
             "tool error"

    assert CosmoHost.SafeText.reason(%{"detail" => "db_password=hunter2"}) == "tool error"
    assert CosmoHost.SafeText.reason(~s({"password": "hunter2"})) == "tool error"
    assert CosmoHost.SafeText.reason(%{"detail" => ~s({"token": "x"})}) == "tool error"
    assert CosmoHost.SafeText.reason("my_api_key=abc123") == "tool error"
    # CamelCase-prefixed keys collapse too (F-5).
    assert CosmoHost.SafeText.reason("dbPassword=hunter2") == "tool error"
    assert CosmoHost.SafeText.reason("myApiKey=abc123") == "tool error"
    assert CosmoHost.SafeText.reason("accessToken=abc123") == "tool error"

    assert CosmoHost.SafeText.reason(%{"detail" => "open /home/runner/secret.txt failed"}) ==
             "tool error"

    assert CosmoHost.SafeText.reason(%{"error" => "Bearer abcdefgh12345678"}) == "tool error"
    assert CosmoHost.SafeText.reason(%{"detail" => "crash at lib/foo.ex:12"}) == "tool error"

    assert CosmoHost.SafeText.reason(%{"detail" => String.duplicate("a", 40)}) ==
             String.duplicate("a", 40)
  end

  test "SafeText keeps benign secret/credentials wording, collapses dotted/JWT tokens, renders forged-struct detail (F-2/F-7)" do
    assert CosmoHost.SafeText.reason("secret_scan failed") == "secret_scan failed"
    assert CosmoHost.SafeText.reason("credentials expired") == "credentials expired"
    # Host-generated ids and host:port diagnostics are not secrets
    # or stack locations (F-16/F-27); source locations still collapse.
    assert CosmoHost.SafeText.reason("dispatch dsp-0123456789abcdef0123456789ab failed") =~
             "dsp-0123456789abcdef0123456789ab"

    assert CosmoHost.SafeText.reason("connect to example.com:8080 failed") =~ "example.com:8080"
    assert CosmoHost.SafeText.reason("crash at lib/foo.ex:12") == "tool error"

    assert CosmoHost.SafeText.reason(%{
             "detail" => "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.signaturepart"
           }) == "tool error"

    assert CosmoHost.SafeText.reason(%{"detail" => "boom", __struct__: 123}) == "boom"
    assert CosmoHost.SafeText.reason([%{"detail" => "boom", __struct__: "nope"}]) == "boom"
  end

  test "huge integers keep numeric type in both twins within budget (F-8)" do
    big = Integer.pow(10, 2_500)
    assert KeptTools.jsonable(%{"n" => big})["n"] == big
    assert {:ok, xml} = CosmoHost.Dispatch.xml_tool_envelope("probe", %{"n" => big})
    assert xml =~ ~s(type="number">1)
    refute xml =~ ~s(type="string">...</field>)
  end

  test "jsonable/Dispatch bound total binary bytes, not just node count (F-3)" do
    values = List.duplicate(String.duplicate("a", 100_000), 20)
    encoded = KeptTools.jsonable(%{"values" => values}) |> Jason.encode!()
    assert byte_size(encoded) <= 16_100_000

    huge = %{"v" => String.duplicate("a", 20_000_000)}
    assert {:error, why} = CosmoHost.Dispatch.xml_tool_envelope("probe", huge)
    assert why =~ "byte budget"
    assert {:ok, _xml} = CosmoHost.Dispatch.xml_tool_envelope("probe", %{"v" => "small"})
  end

  test "SafeText collapses a large error map without a diagnostic field, renders a safe detail" do
    huge = Map.new(1..500, fn n -> {"k#{n}", "v#{n}"} end)
    assert CosmoHost.SafeText.reason(huge) == "tool error"
    assert CosmoHost.SafeText.reason(%{"detail" => "boom"}) == "boom"
    assert CosmoHost.SafeText.reason(%{"detail" => self()}) == "tool error"
    assert CosmoHost.SafeText.reason(%{"other" => "boom"}) == "tool error"
    assert CosmoHost.SafeText.reason(%{detail: :boom}) == "boom"
  end

  defmodule RaisingMessageError do
    defstruct __exception__: true, message: nil
    def message(_term), do: raise("kaboom in message/1")
  end

  defmodule NonBinaryMessageError do
    defstruct __exception__: true, message: nil
    def message(_term), do: 123
  end

  test "SafeText degrades exceptions whose message/1 raises or returns non-binary" do
    assert CosmoHost.SafeText.reason(%RaisingMessageError{}) == "tool error"
    assert CosmoHost.SafeText.reason(%NonBinaryMessageError{}) == "tool error"
    assert CosmoHost.SafeText.reason({:error, %RaisingMessageError{}}) == "tool error"
    assert CosmoHost.SafeText.reason({:error, %NonBinaryMessageError{}}) == "tool error"
  end

  test "SafeText bounds huge bigint leaves without rendering them in full" do
    big = Integer.pow(10, 20_000)
    assert CosmoHost.SafeText.reason([big]) == "tool error"
    assert CosmoHost.SafeText.reason({:error, big}) == "tool error"
    assert String.length(CosmoHost.SafeText.bounded_inspect([big, big])) <= 500
    assert String.length(CosmoHost.SafeText.bounded_inspect(big)) <= 500
    # Ordinary integers still render.
    assert CosmoHost.SafeText.reason(code: 42) == "code: 42"
    assert CosmoHost.SafeText.bounded_inspect(%{"n" => 42}) =~ "42"
  end

  test "jsonable bounds huge integer/tuple keys without materialising them (F-3)" do
    huge = Integer.pow(10, 20_000)
    value = KeptTools.jsonable(%{huge => 1, {huge, String.duplicate("s", 5_000)} => 2, 1.5 => 3})

    assert map_size(value) == 3
    assert Enum.sort(Map.values(value)) == [1, 2, 3]
    assert Enum.all?(Map.keys(value), &(String.valid?(&1) and String.length(&1) <= 500))
    assert is_binary(Jason.encode!(value))
  end

  test "jsonable suffixing never shadows a legitimate reserved key (F-4)" do
    value = KeptTools.jsonable(%{<<0xFF>> => 1, <<0xFE>> => 2, "?#1" => 3})
    assert map_size(value) == 3
    assert Enum.sort(Map.values(value)) == [1, 2, 3]
    assert value["?#1"] == 3
  end

  test "envelope predicates require the full envelope key set (F-6)" do
    {:ok, ok_xml} =
      CosmoHost.Dispatch.xml_tool_envelope("x", %{"tool" => "x", "ok" => true, "result" => %{}})

    {:ok, err_xml} =
      CosmoHost.Dispatch.xml_tool_envelope("x", %{"tool" => "x", "ok" => false, "error" => "e"})

    assert KeptTools.ok_envelope?(%{
             "tool" => "x",
             "ok" => true,
             "result" => %{},
             "xml" => ok_xml
           })

    assert KeptTools.error_envelope?(%{
             "tool" => "x",
             "ok" => false,
             "error" => "e",
             "xml" => err_xml
           })

    # Non-event markup is not host-produced (F-35), whatever its root.
    for xml <- [
          "<e/>",
          "<svg><rect/></svg>",
          "<html><body>x</body></html>",
          ~s(<event class="y"/>),
          ~s(<eventx class="x"/>)
        ] do
      refute KeptTools.ok_envelope?(%{"tool" => "x", "ok" => true, "result" => %{}, "xml" => xml})

      refute KeptTools.error_envelope?(%{
               "tool" => "x",
               "ok" => false,
               "error" => "e",
               "xml" => xml
             })
    end

    refute KeptTools.ok_envelope?(%{"tool" => "x", "xml" => "<script>"})

    refute KeptTools.ok_envelope?(%{
             "tool" => "x",
             "ok" => true,
             "result" => %{},
             "xml" => "<e/>",
             "extra" => 1
           })

    refute KeptTools.ok_envelope?(%{
             "tool" => "x",
             "ok" => false,
             "error" => "e",
             "xml" => "<e/>"
           })

    refute KeptTools.error_envelope?(%{
             "tool" => "x",
             "ok" => true,
             "result" => %{},
             "xml" => "<e/>"
           })

    refute KeptTools.error_envelope?(%{"tool" => "x", "xml" => "<script>"})
    refute KeptTools.ok_envelope?("nope")
  end

  test "envelope predicates refuse oversized strings beyond the jsonable byte budget (F-57)" do
    huge = String.duplicate("a", 16_000_001)

    refute KeptTools.ok_envelope?(%{
             "tool" => "x",
             "ok" => true,
             "result" => %{"v" => huge},
             "xml" => "<event/>"
           })

    refute KeptTools.ok_envelope?(%{
             "tool" => "x",
             "ok" => true,
             "result" => %{},
             "xml" => "<event " <> huge
           })

    refute KeptTools.error_envelope?(%{
             "tool" => "x",
             "ok" => false,
             "error" => huge,
             "xml" => "<event/>"
           })

    refute KeptTools.error_envelope?(%{
             "tool" => "x",
             "ok" => false,
             "error" => "e",
             "xml" => "<event " <> huge
           })

    # An oversized envelope-shaped value falls through the bounded
    # walker instead of shipping verbatim.
    bounded =
      KeptTools.jsonable(%{
        "tool" => "x",
        "ok" => true,
        "result" => %{"v" => huge},
        "xml" => "<event/>"
      })

    assert byte_size(Jason.encode!(bounded)) <= 16_100_000
    Process.delete(:cosmo_jsonable_truncated)
  end

  test "surrogate binaries fail envelope predicates and are sanitized by the walker (F-25)" do
    surrogate = <<0xED, 0xA0, 0x80>>

    refute KeptTools.ok_envelope?(%{
             "tool" => "x",
             "ok" => true,
             "result" => %{"v" => surrogate},
             "xml" => "<e/>"
           })

    refute KeptTools.ok_envelope?(%{
             "tool" => "x",
             "ok" => true,
             "result" => %{surrogate => 1},
             "xml" => "<e/>"
           })

    refute KeptTools.error_envelope?(%{
             "tool" => "x",
             "ok" => false,
             "error" => surrogate,
             "xml" => "<e/>"
           })

    walked = KeptTools.jsonable(%{"v" => surrogate})
    assert walked == %{"v" => "?"}
    assert is_binary(Jason.encode!(walked))
  end

  test "generated deep and near-budget envelopes pass ok_envelope? (F-26)" do
    deep = Enum.reduce(1..100, "x", fn _, acc -> %{"k" => acc} end)
    walked_deep = KeptTools.jsonable(deep)

    assert KeptTools.ok_envelope?(%{
             "tool" => "x",
             "ok" => true,
             "result" => walked_deep,
             "xml" =>
               elem(
                 CosmoHost.Dispatch.xml_tool_envelope("x", %{
                   "tool" => "x",
                   "ok" => true,
                   "result" => walked_deep
                 }),
                 1
               )
           })

    # Near-budget under the cumulative accounting (F-5): result and
    # its XML twin are charged together against the one 16M budget
    # (see ok_result_within_bytes?/1), so a 15M value plus its ~15M
    # twin cannot pass — that shape is the F-33 refute case below.
    near =
      KeptTools.jsonable(%{
        "v" => String.duplicate("a", 7_000_000),
        "w" => "b",
        "f" => 1.5,
        "t" => true,
        "n" => nil
      })

    assert KeptTools.ok_envelope?(%{
             "tool" => "x",
             "ok" => true,
             "result" => near,
             "xml" =>
               elem(
                 CosmoHost.Dispatch.xml_tool_envelope("x", %{
                   "tool" => "x",
                   "ok" => true,
                   "result" => near
                 }),
                 1
               )
           })

    Process.delete(:cosmo_jsonable_truncated)
  end

  test "SafeText.reason/1 fails closed on slash-segment text that exhausts the Regex match limit (F-7)" do
    crafted = String.duplicate("a/", 3_000)
    assert CosmoHost.SafeText.reason(crafted) == "tool error"
    assert CosmoHost.SafeText.reason(%{"detail" => crafted}) == "tool error"
    assert CosmoHost.SafeText.reason([crafted]) == "tool error"
  end

  test "-0.0 keys render identically in JSON and XML twins (F-27)" do
    assert KeptTools.jsonable(%{-0.0 => 1}) == %{"0.0" => 1}
    assert {:ok, xml} = CosmoHost.Dispatch.xml_tool_envelope("t", %{-0.0 => 1})
    assert xml =~ ~s(name="0.0")
    refute xml =~ ~s(name="-0.0")
  end

  test "huge integers collapse by magnitude without materializing digits (F-28)" do
    huge = Integer.pow(10, 20_000)
    assert KeptTools.jsonable(%{"v" => huge})["v"] == "..."
    assert String.length(CosmoHost.SafeText.bounded_inspect(huge)) <= 500
    # bounded_inspect/2 honours a max above the default (F-26).
    wide = CosmoHost.SafeText.bounded_inspect(%{"v" => String.duplicate("a", 3_000)}, 2_000)
    assert String.length(wide) > 500
    assert String.length(wide) <= 2_000
  end

  test "jsonable truncation flag reflects only its own walk (F-56)" do
    Process.delete(:cosmo_jsonable_truncated)
    _ = KeptTools.jsonable(%{"v" => String.duplicate("a", 17_000_000)})
    assert Process.get(:cosmo_jsonable_truncated) == true
    _ = KeptTools.jsonable(%{"v" => "small"})
    refute Process.get(:cosmo_jsonable_truncated) == true
    Process.delete(:cosmo_jsonable_truncated)
  end

  test "nested jsonable preserves the outer truncation mark (F-30)" do
    Process.delete(:cosmo_jsonable_truncated)
    Process.delete(:cosmo_jsonable_depth)
    # Top-level shortcut: truncates nothing, stale mark cleared.
    Process.put(:cosmo_jsonable_truncated, true)
    _ = KeptTools.jsonable(%{"tool" => "x", "ok" => true, "result" => %{}, "xml" => "<e/>"})
    refute Process.get(:cosmo_jsonable_truncated) == true
    # Nested (depth preset as an outer walk would leave it): an
    # untruncating inner walk/shortcut must not steal the mark.
    Process.put(:cosmo_jsonable_depth, 1)
    Process.put(:cosmo_jsonable_truncated, true)
    _ = KeptTools.jsonable(%{"v" => "small"})
    assert Process.get(:cosmo_jsonable_truncated) == true
    _ = KeptTools.jsonable(%{"tool" => "x", "ok" => true, "result" => %{}, "xml" => "<e/>"})
    assert Process.get(:cosmo_jsonable_truncated) == true
    Process.delete(:cosmo_jsonable_truncated)
    Process.delete(:cosmo_jsonable_depth)
  end

  test "secret token straddling the 500-char bound collapses (F-29)" do
    token = String.duplicate("a1b2c3d4", 5)
    text = String.duplicate("x ", 245) <> token
    assert CosmoHost.SafeText.reason(text) == "tool error"
    assert CosmoHost.SafeText.reason({:error, text}) == "tool error"
    assert String.length(CosmoHost.SafeText.reason(String.duplicate("hello world ", 100))) <= 500
  end

  test "run/2 with a non-text tool name refuses without raising" do
    assert {:error, why} = KeptTools.run({:not, :a, :tool}, %{})
    assert is_binary(why)
    assert why =~ "kept surface is closed"
    assert {:error, why} = KeptTools.run(self(), %{})
    assert is_binary(why)
    assert why =~ "kept surface is closed"
  end

  test "refusals outside the served surface keep the plain refusal contract" do
    assert {:error, why} = KeptTools.run("omega_command", %{"command" => "status"})
    assert is_binary(why)
    assert why =~ "kept surface is closed"
  end

  # F-1/F-4: charlists and float/list keys agree across JSON/XML twins.
  test "printable charlists are numeric arrays in both twins; other int lists stay numeric" do
    assert KeptTools.jsonable(%{"v" => ~c"hi"}) == %{"v" => [104, 105]}
    assert {:ok, xml} = CosmoHost.Dispatch.xml_tool_envelope("probe", %{"v" => ~c"hi"})
    assert xml =~ ~s(<field name="v" type="array">)

    assert KeptTools.jsonable(%{"v" => [1, 2]}) == %{"v" => [1, 2]}
    assert {:ok, xml2} = CosmoHost.Dispatch.xml_tool_envelope("probe", %{"v" => [1, 2]})
    assert xml2 =~ ~s(<field name="v" type="array">)

    assert KeptTools.jsonable(%{~c"hi" => 1, [:a] => 2}) == %{"hi" => 1, "[:a]" => 2}
    zeros = KeptTools.jsonable(%{0.0 => "pos", -0.0 => "neg"})
    assert map_size(zeros) == 2
    assert Enum.sort(Map.values(zeros)) == ["neg", "pos"]
  end

  # F-2: whitespace-split prolog declarations are refused; CDATA text is not.
  test "prolog declarations split by whitespace are refused, CDATA lookalikes pass" do
    assert {:error, _} =
             CosmoHost.Dispatch.canonicalize_result(
               "<!\nDOCTYPE x SYSTEM \"file:///etc/passwd\"><root/>"
             )

    assert {:error, _} =
             CosmoHost.Dispatch.canonicalize_result(
               "<root/><!DOCTYPE x SYSTEM \"file:///etc/passwd\">"
             )

    assert {:ok, _} =
             CosmoHost.Dispatch.canonicalize_result("<root><![CDATA[<!ENTITY x>]]></root>")

    # Plain DOCTYPE (no subset/external DTD) is the pre-W4 contract.
    assert {:ok, _} = CosmoHost.Dispatch.canonicalize_result("<!DOCTYPE prompt><prompt/>")
    assert is_binary(CosmoHost.Dispatch.canonicalize("<!DOCTYPE prompt><prompt/>"))
  end

  test "bounded_inspect bounds atom leaves and shared DAG terms (F-2)" do
    atoms = List.duplicate(String.to_atom(String.duplicate("a", 250)), 100)
    assert String.length(CosmoHost.SafeText.bounded_inspect(atoms)) <= 500
    dag = Enum.reduce(1..5, atoms, fn _, acc -> List.duplicate(acc, 20) end)
    assert String.length(CosmoHost.SafeText.bounded_inspect(dag)) <= 500
    # Zero-cost leaves (empty containers/binaries) must drain budget
    # too, or a compact shared DAG re-expands exponentially.
    for leaf <- [[], "", {}, %{}] do
      zero_dag = Enum.reduce(1..5, leaf, fn _, acc -> List.duplicate(acc, 100) end)
      assert String.length(CosmoHost.SafeText.bounded_inspect(zero_dag)) <= 500
    end
  end

  test "bounded_inspect bounds a forged __struct__ value (F-1)" do
    forged_int = %{__struct__: Integer.pow(10, 20_000), x: 1}
    int_out = CosmoHost.SafeText.bounded_inspect(forged_int)
    assert String.length(int_out) <= 500
    refute int_out =~ String.duplicate("0", 100)

    forged_binary = %{__struct__: String.duplicate("a", 20_000), x: 1}
    assert String.length(CosmoHost.SafeText.bounded_inspect(forged_binary)) <= 500

    # Real structs still render their module.
    assert CosmoHost.SafeText.bounded_inspect(%Date{year: 2024, month: 1, day: 1}) =~ "Date"
  end

  test "run/2 with non-binary tool keeps binary envelope tool (F-1)" do
    for tool <- [self(), {:a, :b}, %{"k" => 1}] do
      assert {:error, why} = KeptTools.run(tool, %{})
      assert is_binary(why)
    end
  end

  test "xml_event_envelope strips atom :xml key (F-5)" do
    assert {:ok, xml} =
             CosmoHost.Dispatch.xml_event_envelope(
               "d1",
               "c",
               "a",
               1,
               "2026-01-01T00:00:00+11:00",
               %{:xml => "spurious", "note" => "n"}
             )

    refute xml =~ "spurious"
    assert xml =~ ~s(name="note")
  end

  # F-5: both envelope doors strip a top-level "xml"/:xml payload key
  # (tool_payload_body/1 and xml_event_envelope/6 share the strip), and
  # tool_envelope_xml?/3 recomputes through that same strip — so a
  # genuine envelope rendered by either door from a payload carrying a
  # top-level xml field is recognised, while a result-level nested
  # "xml" still renders. KeptTools predicates reconstruct the payload
  # without the xml twin and must still match the stripped rendering.
  test "top-level xml payload renders stripped yet passes envelope predicates (F-5)" do
    payload = %{
      "xml" => "spurious",
      :xml => "atom-spurious",
      "tool" => "x",
      "ok" => true,
      "result" => %{"xml" => "keep-nested"}
    }

    assert {:ok, xml} = CosmoHost.Dispatch.xml_tool_envelope("x", payload)
    refute xml =~ "spurious"
    assert xml =~ "keep-nested"
    assert CosmoHost.Dispatch.tool_envelope_xml?(xml, "x", payload)

    assert CosmoHost.Dispatch.tool_envelope_xml?(
             xml,
             "x",
             Map.delete(payload, "xml") |> Map.delete(:xml)
           )

    envelope = %{"tool" => "x", "ok" => true, "result" => %{"xml" => "keep-nested"}, "xml" => xml}
    assert KeptTools.ok_envelope?(envelope)

    err_payload = %{"xml" => "spurious", "tool" => "x", "ok" => false, "error" => "e"}
    assert {:ok, err_xml} = CosmoHost.Dispatch.xml_tool_envelope("x", err_payload)

    assert KeptTools.error_envelope?(%{
             "tool" => "x",
             "ok" => false,
             "error" => "e",
             "xml" => err_xml
           })

    # xml_event_envelope/6 compatibility: same format, other coordinates.
    assert {:ok, event_xml} =
             CosmoHost.Dispatch.xml_event_envelope(
               "dsp-1",
               "x",
               "bridge",
               1,
               "2026-01-01T00:00:00+11:00",
               %{
                 "xml" => "spurious",
                 "tool" => "x",
                 "ok" => true,
                 "result" => %{"xml" => "keep-nested"}
               }
             )

    assert CosmoHost.Dispatch.tool_envelope_xml?(event_xml, "x", payload)
    assert KeptTools.ok_envelope?(%{envelope | "xml" => event_xml})
  end

  # F-3: {:ok, _} tuples render with their tag only when all-safe; unsafe leaves fail closed.
  test "SafeText fails closed on {:ok, pid} and {:error, map} reasons" do
    assert CosmoHost.SafeText.reason({:ok, self()}) == "tool error"
    assert CosmoHost.SafeText.reason({:ok, "done"}) == "ok: done"
    assert CosmoHost.SafeText.reason({:error, %{"detail" => "boom"}}) == "boom"
  end

  # F-5: a non-binary correlation value must not escape run/2 unshaped.
  test "run/2 with a non-binary correlation still returns an envelope" do
    for correlation <- [self(), ["x"], %{"a" => 1}, {:a, :b}, 123] do
      assert {:ok, envelope} = KeptTools.run("cron_jobs_list", %{"correlation" => correlation})
      assert envelope["ok"] == true
      assert is_binary(Jason.encode!(envelope))
      assert {:error, _} = KeptTools.run("mob_device_list", %{"correlation" => correlation})
    end
  end

  # F-9/F-10: identifiers are bounded-sanitized, not run through
  # SafeText.reason/1's sensitive filter — a UUID/hex correlation
  # and a >=32-char alphanumeric tool name keep their identity
  # instead of collapsing to "tool error".
  test "long opaque identifiers survive bounded sanitization (F-9/F-10)" do
    uuid = "550e8400-e29b-41d4-a716-446655440000"
    assert CosmoHost.SafeText.bounded_binary(uuid) == uuid
    assert String.length(CosmoHost.SafeText.bounded_binary(String.duplicate("a1", 600))) == 500

    assert {:ok, envelope} = KeptTools.run("cron_jobs_list", %{"correlation" => uuid})
    assert envelope["ok"] == true

    long_tool = "a1b2c3d4e5f6a1b2c3d4e5f6a1b2c3d4"
    assert {:error, why} = KeptTools.run(long_tool, %{"correlation" => uuid})
    assert why =~ long_tool
  end

  test "ok_envelope? requires a map result (scalar results are wrapped by envelope/2)" do
    refute KeptTools.ok_envelope?(%{
             "tool" => "x",
             "ok" => true,
             "result" => "scalar",
             "xml" => "<e/>"
           })

    refute KeptTools.ok_envelope?(%{
             "tool" => "x",
             "ok" => true,
             "result" => nil,
             "xml" => "<e/>"
           })

    assert KeptTools.ok_envelope?(%{
             "tool" => "x",
             "ok" => true,
             "result" => %{"value" => "scalar"},
             "xml" =>
               elem(
                 CosmoHost.Dispatch.xml_tool_envelope("x", %{
                   "tool" => "x",
                   "ok" => true,
                   "result" => %{"value" => "scalar"}
                 }),
                 1
               )
           })
  end

  # Heavyweight like F-33 (multi-MB renders/walks/encodes).
  @tag timeout: 180_000
  test "jsonable/1 leaves a within-cumulative-budget envelope unchanged; over-budget walks bounded (F-11/F-12/F-23)" do
    {:ok, xml1} =
      CosmoHost.Dispatch.xml_tool_envelope("x", %{
        "tool" => "x",
        "ok" => true,
        "result" => %{"v" => String.duplicate("a", 7_000_000)}
      })

    envelope = %{
      "tool" => "x",
      "ok" => true,
      "result" => %{"v" => String.duplicate("a", 7_000_000)},
      "xml" => xml1
    }

    assert KeptTools.jsonable(envelope) == envelope

    {:ok, xml2} =
      CosmoHost.Dispatch.xml_tool_envelope("x", %{
        "tool" => "x",
        "ok" => true,
        "result" => %{"v" => String.duplicate("a", 9_000_000)}
      })

    over = %{
      "tool" => "x",
      "ok" => true,
      "result" => %{"v" => String.duplicate("a", 9_000_000)},
      "xml" => xml2
    }

    walked = KeptTools.jsonable(over)
    refute walked == over
    assert walked["result"] == over["result"]
    assert byte_size(Jason.encode!(walked)) <= 16_100_000
    Process.delete(:cosmo_jsonable_truncated)
  end

  test "canonicalize retains qualified names so namespaced docs do not collapse (F-13)" do
    assert {:ok, ns} =
             CosmoHost.Dispatch.canonicalize_result(
               ~s(<prompt xmlns:ns="urn:x"><ns:raw>x</ns:raw></prompt>)
             )

    assert {:ok, plain} =
             CosmoHost.Dispatch.canonicalize_result(~s(<prompt ns="urn:x"><raw>x</raw></prompt>))

    assert ns =~ "ns:raw"
    refute ns == plain
  end

  test "SafeText sensitive filter narrows to map diagnostics (F-17/F-25/F-26)" do
    assert CosmoHost.SafeText.reason(%{"detail" => "/etc/passwd"}) == "tool error"
    assert CosmoHost.SafeText.reason(%{"detail" => "crash at lib/foo.ex:12:3"}) == "tool error"
    # Bare internal diagnostics keep legitimate paths/dotted ids.
    assert CosmoHost.SafeText.reason("unknown seat: /connector/tools/run") =~
             "/connector/tools/run"

    assert CosmoHost.SafeText.reason("version 1.2.3.4 cosmo_host.dispatch.foo") =~ "1.2.3.4"
  end

  test "envelope shape checks reject script xml and pid leaves (F-37/F-38)" do
    refute CosmoHost.KeptTools.ok_envelope?(%{
             "tool" => "x",
             "ok" => true,
             "result" => %{},
             "xml" => "<script>x</script>"
           })

    forged = %{"tool" => "x", "ok" => true, "result" => %{"x" => self()}, "xml" => "<event/>"}
    refute CosmoHost.KeptTools.ok_envelope?(forged)

    # A forged <event> twin not naming this tool is not recognised (F-22).
    refute CosmoHost.KeptTools.ok_envelope?(%{
             "tool" => "x",
             "ok" => true,
             "result" => %{},
             "xml" => ~s(<event><field name="x">evil</field></event>)
           })

    assert CosmoHost.KeptTools.ok_envelope?(%{
             "tool" => "x",
             "ok" => true,
             "result" => %{},
             "xml" =>
               elem(
                 CosmoHost.Dispatch.xml_tool_envelope("x", %{
                   "tool" => "x",
                   "ok" => true,
                   "result" => %{}
                 }),
                 1
               )
           })

    # F-9: a forged full-opening-tag twin with arbitrary markup
    # is not the render of this result.
    refute CosmoHost.KeptTools.ok_envelope?(%{
             "tool" => "x",
             "ok" => true,
             "result" => %{},
             "xml" =>
               ~s(<event class="x" dispatch_id="tool-0123456789abcdef" seq="1" author="omega-host" ts="2026-01-01T00:00:00+11:00"><script>evil</script></event>)
           })

    assert is_binary(Jason.encode!(CosmoHost.KeptTools.jsonable(forged)))
  end

  # F-18/F-19/F-20/F-21 (round 2)
  test "nested xml keys and non-temporal String.Chars structs mirror across twins; shared DAG refuses bounded" do
    assert {:ok, xml} =
             CosmoHost.Dispatch.xml_tool_envelope("probe", %{
               "xml" => "drop-top",
               "nested" => %{"xml" => "keep-nested"}
             })

    refute xml =~ "drop-top"
    assert xml =~ "keep-nested"

    uri = %URI{scheme: "https", host: "example.com", path: "/a"}
    assert KeptTools.jsonable(%{"u" => uri})["u"]["host"] == "example.com"
    assert {:ok, xml2} = CosmoHost.Dispatch.xml_tool_envelope("probe", %{"u" => uri})
    assert xml2 =~ ~s(<field name="u" type="object">)
    assert xml2 =~ ~s(name="host")

    dag =
      Enum.reduce(1..30, %{"leaf" => "x"}, fn _, acc -> %{"a" => acc, "b" => acc} end)

    assert {:error, _} =
             CosmoHost.Dispatch.xml_event_envelope("d1", "c", "a", 1, "t", dag)
  end

  test "UTF-16/32 BOM documents canonicalize without leading U+FEFF (F-6)" do
    xml = ~s(<prompt><raw>x</raw></prompt>)

    for {enc, bom} <- [
          {{:utf32, :big}, <<0, 0, 0xFE, 0xFF>>},
          {{:utf32, :little}, <<0xFF, 0xFE, 0, 0>>},
          {{:utf16, :big}, <<0xFE, 0xFF>>},
          {{:utf16, :little}, <<0xFF, 0xFE>>}
        ] do
      doc = bom <> :unicode.characters_to_binary(xml, :utf8, enc)
      assert {:ok, canon} = CosmoHost.Dispatch.canonicalize_result(doc)
      assert canon =~ "<raw>x</raw>"
      refute String.starts_with?(canon, <<0xEF, 0xBB, 0xBF>>)
    end
  end

  test "improper list tails are refused by the envelope budget pre-pass (F-7)" do
    assert {:error, _} =
             CosmoHost.Dispatch.xml_tool_envelope("probe", %{
               "v" => [String.duplicate("a", 100) | :tail]
             })
  end

  test "SafeText ignores secrets wholly after the 500-char render bound (F-11)" do
    text = String.duplicate("hello world ", 60) <> "password=hunter2secretvalue"
    rendered = CosmoHost.SafeText.reason(text)
    assert String.length(rendered) <= 500
    refute rendered == "tool error"
  end

  test "XML budget charges escaped bytes and rendered overhead (F-5/F-6)" do
    # 15,999,999 ampersands meet the pre-escape budget but escape
    # to ~80MB: refused pre-render by the byte-budget error.
    amps = %{"v" => String.duplicate("&", 15_999_999)}
    assert {:error, why} = CosmoHost.Dispatch.xml_tool_envelope("probe", amps)
    assert why =~ "byte budget"

    # A payload at the raw cap renders over it once field markup
    # is added: refused, so any accepted xml fits the cap that
    # ok_envelope?/1 checks.
    assert {:error, _} =
             CosmoHost.Dispatch.xml_tool_envelope("probe", %{
               "v" => String.duplicate("a", 16_000_000)
             })

    # The <event> wrapper overhead is reserved pre-render (F-14),
    # so the formerly accepted 15,999,900 is now refused up front
    # and a size that fits markup + wrapper renders within cap.
    assert {:error, _} =
             CosmoHost.Dispatch.xml_tool_envelope("probe", %{
               "v" => String.duplicate("a", 15_999_900)
             })

    assert {:ok, xml} =
             CosmoHost.Dispatch.xml_tool_envelope("probe", %{
               "v" => String.duplicate("a", 15_999_600)
             })

    assert byte_size(xml) <= 16_000_000
  end

  # F-31: float leaves charge their rendered bytes pre-render, so
  # a float-heavy payload over budget is refused by the pre-render
  # budget pass, not only by the post-render cap after the
  # document materialised.
  test "float leaves charge rendered bytes in the envelope budget (F-31)" do
    payload = %{
      "data" => String.duplicate("a", 15_000_000),
      "floats" => List.duplicate(1.2345678901234567e100, 30_000)
    }

    assert {:error, why} = CosmoHost.Dispatch.xml_tool_envelope("probe", payload)
    assert why =~ "tool payload exceeds the XML envelope byte budget"
  end

  # F-33: a generated near-budget envelope (result walked and xml
  # rendered under separate 16M budgets) legitimately fails strict
  # ok_envelope?/1 combined accounting, but its bounded walked
  # form is still an envelope-shaped, JSON-safe value controllers
  # render instead of 500ing.
  # Heavyweight by construction (three ~15MB renders/walks plus a
  # 16MB Jason encode): the default 60s per-test timeout flakes
  # under full-suite parallel load on a shared box.
  @tag timeout: 180_000
  test "near-budget generated envelope walks to a renderable envelope (F-33)" do
    result = %{"v" => String.duplicate("a", 15_000_000)}
    payload = %{"tool" => "x", "ok" => true, "result" => result}
    assert {:ok, xml} = CosmoHost.Dispatch.xml_tool_envelope("x", payload)
    envelope = Map.put(payload, "xml", xml)
    refute KeptTools.ok_envelope?(envelope)
    walked = KeptTools.jsonable(envelope)
    assert walked["tool"] == "x"
    assert walked["ok"] == true
    assert is_map(walked["result"])
    assert is_binary(walked["xml"])
    assert Enum.sort(Map.keys(walked)) == ["ok", "result", "tool", "xml"]
    assert byte_size(Jason.encode!(walked)) <= 16_100_000
    Process.delete(:cosmo_jsonable_truncated)
  end

  # F-34: xml_safe_text/1 stays correct (and segment-based, not
  # per-codepoint concatenation) on large inputs.
  test "xml_safe_text handles large inputs segment-wise (F-34)" do
    input = String.duplicate("a", 100_000) <> <<0x01>> <> String.duplicate("é", 10_000)
    expected = String.duplicate("a", 100_000) <> "?" <> String.duplicate("é", 10_000)
    assert CosmoHost.SafeText.xml_safe_text(input) == expected
    clean = String.duplicate("é", 50_000)
    assert CosmoHost.SafeText.xml_safe_text(clean) == clean
  end

  test "SafeText collapses whitespace-separated credential values (F-7)" do
    assert CosmoHost.SafeText.reason("password hunter2") == "tool error"
    assert CosmoHost.SafeText.reason(["password", "hunter2"]) == "tool error"
    assert CosmoHost.SafeText.reason(%{"detail" => "password hunter2"}) == "tool error"
    assert CosmoHost.SafeText.reason("secret_scan failed") == "secret_scan failed"
  end

  test "SafeText collapses a bare long opaque token" do
    assert CosmoHost.SafeText.reason("session 0123456789abcdef0123456789abcdef") ==
             "tool error"

    assert CosmoHost.SafeText.reason(String.duplicate("a", 40)) ==
             String.duplicate("a", 40)

    assert CosmoHost.SafeText.reason("failed dsp-" <> String.duplicate("g9x_", 16)) ==
             "tool error"

    assert CosmoHost.SafeText.reason("failed tool-" <> String.duplicate("z9_", 20)) ==
             "tool error"
  end

  test "Dispatch.tool_envelope_xml?/3 matches the literal fallback class for a control-char tool (F-6)" do
    tool = "bad" <> <<0x01>> <> "tool"
    note = "tool output could not be XML-rendered in full: x"

    xml =
      ~s(<event class="bad?tool" dispatch_id="tool-0123456789abcdef" seq="1" author="omega-host" ts="2026-01-01T00:00:00+11:00">) <>
        ~s(<field name="note" type="string">#{note}</field><field name="ok" type="boolean">true</field></event>)

    assert CosmoHost.Dispatch.tool_envelope_xml?(xml, tool, %{"tool" => tool, "ok" => true})
  end

  test "F-5/F-6/F-7/F-10: camelCase, forged temporal leaf, colliding names, punctuated benign ids" do
    assert CosmoHost.SafeText.reason("failed (dsp-0123456789abcdef0123456789ab)") =~ "dsp-"
    assert CosmoHost.SafeText.reason("failed dsp-0123456789abcdef0123456789ab,") =~ "dsp-"
    forged = %Date{year: "x", month: 1, day: 1}
    walked = KeptTools.jsonable(%{"keep" => 1, "when" => forged})
    assert walked["keep"] == 1
    assert is_binary(walked["when"])
    assert {:ok, xml} = CosmoHost.Dispatch.xml_tool_envelope("t", %{0.0 => "pos", -0.0 => "neg"})
    assert xml =~ ~s(name="0.0")
    assert xml =~ ~s(name="0.0#2")
    assert {:ok, xml2} = CosmoHost.Dispatch.xml_tool_envelope("t", %{:a => 1, "a" => 2})
    assert xml2 =~ ~s(name="a#2")
  end
end
