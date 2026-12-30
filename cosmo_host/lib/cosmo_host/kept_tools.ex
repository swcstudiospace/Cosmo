defmodule CosmoHost.KeptTools do
  @moduledoc """
  The kept tools (Wave 5) — keep-list K6/K7/K8, rebuilt host-native.
  ONLY the surface the census proved used and the keep-list marked
  KEEP is here; nothing from the ARCHIVE list (A1–A8) is rebuilt.

    * **The gate trio (K6):** `qua_gates_run`, `qua_secret_scan`,
      `qua_supply_chain_check` — the new stack's own gate surface,
      run over the new tree, verdicts reported exactly, including
      negative ones.
    * **The desk read set (K7):** `lead_roster_status`,
      `lead_doctor`, `lead_brief`, `lead_receipt_check`,
      `omega_capacity`, `durable_status`, `cron_jobs_list` — the
      desk of THIS host: its roster, its ledger, its schedule. The
      Wave 3 Leg-0 deadline behaviour is kept as behaviour: desk
      legs run under an overall deadline, and a leg that exhausts
      it returns marked `unreachable` — a desk read never hangs
      (parity P15; the Python fault was a 183.5 s leg behind a
      120 s budget).
    * **The Ultrathink read pair (K8):** `ult_status`,
      `ult_ship_assess`, plus the claim-level session reads
      `ult_sessions_list` / `ult_session_get` — riding the Wave 4
      Ultrathink connection's surface.

    * **The bounded action surface (Cosmo Tool Manipulation W3,
      owner's commission 2026-12-24):** `skill_read`, `forge_run`,
      `dispatch` — exactly three tools added to the served set
      (14 → 17) as the bounded exception to the refusal surface.
      `skill_read` reads one carried skill by manifest id;
      `forge_run` runs a forge trial that stays shadow/quarantined
      (it never promotes); `dispatch` originates a work order
      through the Session Provider seam (in-flight bound 3,
      idempotency-deduplicated, store-and-forward). Every other
      refused tool stays refused.

    * **The desk core (Cosmo tool re-port Wave 1, 2026-12-29):**
      the 18 ELIXIR desk tools restored from the shelved Python
      build's catalogue contract — the `lead_*` desk surface
      (docs search, ownership, events, prompt render, intake,
      graphs, bus), the `sys_*` host-data-plane surface (index
      SQL over the continuum ledger, event queries, cache,
      contract proposals, design artifacts) and the `qua_*`
      write half of the receipt/ack discipline (receipt approve,
      contract ack + status). Their work lives in
      `CosmoHost.DeskCore`. Approval-required tools in the Python
      originals (intake claim/ack, graph register/state, bus
      start, event emit, cache, contract propose, receipt
      approve, contract ack) keep their approval semantics here:
      they refuse without an explicit `"approved" => true` in the
      args — a structured refusal, never a silent drop.

    * **The state writes (Cosmo tool re-port Wave 2, 2026-12-29):**
      the 9 ELIXIR session/state writes restored beside kept
      reads — `cron_job_create` / `cron_job_remove` (the write
      surface over `Agent.Scheduler`, whose schedules
      `cron_jobs_list` reads), `ult_track_complete` /
      `ult_session_mark` (the Ultrathink gateway writes, riding
      the gateway's own CLI through the Ultrathink connection),
      `substrate_graph_claim` / `release` / `complete` /
      `heartbeat` (Graph-of-Thought leases over the Substrate
      connection's authenticated direction) and `infra_db_health`
      (the host's own Databend + JetStream data plane). Their
      work lives in `CosmoHost.StateWrites`. The catalogue's
      approval-required writes among them (cron create/remove,
      the ult writes, graph claim/release/complete) keep their
      approval semantics, in the same arg-carried form as Wave 1.

    * **The bounded compute (Cosmo tool re-port Wave 3,
      2026-12-29):** the 9 NIF-vessel tools — `ast_grep` /
      `ast_edit` (structural search and rewrite over tree-sitter
      trees; new builds from the shelved Python behaviour spec,
      honestly labelled, never served in Python), `checkpoint`
      (named file-set snapshots — capture / status / list /
      rewind — with the protected-path refusal policy in
      `CosmoHost.CheckpointPolicy` around the NIF core),
      `substrate_solana_anchor_construct` /
      `substrate_solana_anchor_verify` (the canonical anchor
      payload and its SHA-256 hash; construct + verify only, no
      submit path) and the `mob_*` compute four
      (`mob_artifact_size_delta`, `mob_lint_baseline_diff`,
      `mob_entitlements_diff`, `mob_review_risk_check`). Their
      work lives in `CosmoHost.BoundedCompute` over the
      `cosmo_native` compute cores. `checkpoint` is
      approval-required (it rewrites and deletes workspace files
      on rewind; the Python class was never served, so the gate
      is this host's own ruling), in the same arg-carried form
      as Waves 1–2; the other eight are reads.

    * **The LSP broker reads (Cosmo LSP B1, 2026-12-29):** the
      six `lsp_*` reads — `lsp_diagnostics`, `lsp_definition`,
      `lsp_references`, `lsp_hover`, `lsp_symbols`, `lsp_status`
      — over `CosmoHost.Lsp`, the host's own broker over the
      estate's real language servers (registry adopted 1:1 from
      omp-polyglot; one supervised session per (workspace,
      server); warmup is a structured result, never a hang).
      They are advisory only — never landing evidence, never a
      substitute for the gates — and they disclose workspace
      file contents and paths, so they sit with the sensitive
      reads: primary sessions, or a scoped principal only when
      granted. `lsp_rename` is not served in B1; there is no
      `lsp_format` and no completion.
    * **The Personalised Books toolset (Books W3, 2026-12-29):**
      the 15 `book_*` tools of the Books design (section 7) — 6 reads,
      8 paper-writes, 1 approval-write (`book_fulfil_submit`) —
      over `CosmoHost.Books`: the story engine with its structural
      personalisation rule, the `books_compose` print composer +
      preflight, the asset registry, the colouring assembler, the
      orders/fulfilment boundary and the catalogue consumer of the
      sibling Storefront layer. Paper mode is the default: renders,
      proofs and fulfilment plans are produced; nothing is
      submitted anywhere until the W5 owner Decision and a mode
      flip. `book_fulfil_submit` is approval-required in the same
      arg-carried form as Waves 1-3, and refuses in paper mode
      naming the W5 gate.
    * **The Storefront toolset (Storefront W3, 2026-12-29):**
      the 19 `store_*` tools of the Amazon AU reselling domain —
      candidate scoping, the margin engine (Rust crate
      `storefront_margin`), provenance and gate checks, the
      compliance checklist, controlled-vocabulary tagging, fee
      estimates, the Keepa history read, the listing composer
      and the upsell planner. Their work lives in
      `CosmoHost.Storefront` over five Rust crates and the
      toolset's own append-only ledger. The toolset runs in
      **paper mode** until Ove's W4 SP-API credential Decision:
      `store_listing_submit`, the set's one approval-write,
      refuses in paper mode naming that Decision, whatever the
      approval (DESIGN §6).

    * **The AgentOS side machine (rivet agentOS):** `agentos_fs_list`,
      `agentos_fs_read`, `agentos_fs_stat` (reads, sensitive) and
      `agentos_fs_write`, `agentos_fs_move`, `agentos_fs_remove`,
      `agentos_exec` (approval-required) over `CosmoHost.AgentOs`. Paths
      are inside the shared folder. Unconfigured hosts refuse by name.

    * **The web tools:** `web_fetch`, `web_extract` and `web_search` over
      `CosmoHost.Web` (public addresses only; sensitive). `web_search`
      refuses by name until a provider is configured.

    * **The tool-pack machinery (Cosmo tool re-port Wave 4,
      2026-12-30):** `app_tools_load` — the dynamic tool registry
      in `CosmoHost.ToolPacks`: pack mounting per ticket under
      `MAX_LIVE_TOOLS = 20`, at most 5 tools per pack, mount /
      unmount lifecycle, approval-required (the catalogue's
      ruling). Mounted packs' tools join the served surface
      while mounted and leave it on unmount. The three
      historical packs (DeskLanes, KanbanOS, ClippyOS) are
      registered with their Wave 0(b) backend verdicts — DEAD /
      DEAD / effectively dead (ND-1) — and are never mounted as
      if live; the machinery is proven on fixture packs, and
      Wave 8 (the backends) stays gated off.

    * **`mcp_call`:** one tool call on an MCP server the operator names
      (`CosmoHost.McpCall`); approval-required. A caller never passes a
      command.

    * **`dap_stop`:** one workspace program run under an operator-named debug
      adapter to one breakpoint, with the stack there (`CosmoHost.DapStop`);
      approval-required.
    * **The estate tools:** `web_vercel_deployments`/`promote`/`rollback`
      (`CosmoHost.Vercel`), `infra_railway_status`/`logs`/`variable_names`/
      `redeploy` (`CosmoHost.Railway`), `infra_tailscale_status` and
      `infra_vps_units` (`CosmoHost.EstateOps`) and `web_preview_check`
      (`CosmoHost.Web`). Vercel and Railway answer only for the projects the
      operator names; promote, rollback and redeploy are approval-required.
    * **Agent protocols:** `mcp_call` and `mcp_tools` use MCP servers the
      operator names; `a2a_discover`, `a2a_task` and `a2a_send` talk to A2A
      peers the operator names. `mcp_tools` and `a2a_send` are approval-required.
    * **Skill writing and harness entries:** `skill_manage`, `manage_skill`,
      `skill_view` (`CosmoHost.ManagedSkills`) and the six `harness_*`
      (`CosmoHost.HarnessState`). Writes are approval-required; carried skills
      stay read-only; harness entries are not added to the system prompt.

  Every invocation writes invocation telemetry (K13) before it
  returns — the census defect (no usage evidence) is not repeated.

  Every served invocation returns through the structured-output
  hook (superlean-deepening W4, design D4): `run/2` wraps the
  outcome in an envelope — structured JSON carrying its
  XML-tagged form, rendered by the same
  `CosmoHost.Dispatch.xml_event_envelope/6` that stamps dispatch
  event payloads, so a tool output and a dispatch event share one
  envelope format. Success: `{:ok, %{"tool" => t, "ok" => true,
  "result" => result, "xml" => xml}}`; a served tool's error:
  `{:error, %{"tool" => t, "ok" => false, "error" => reason,
  "xml" => xml}}`. Refusals of names outside the served surface
  (unknown/archived/shadow) keep the plain `{:error, binary}`
  refusal contract — they are not tool outputs.
  """

  alias CosmoHost.Connections
  alias CosmoHost.Connections.{Exec, Ultrathink}
  alias CosmoHost.Continuum.{Ledger, Reconciler}
  alias CosmoHost.GateFailures
  alias CosmoHost.SafeText
  alias CosmoHost.Telemetry

  require Logger

  @gate_trio ["qua_gates_run", "qua_secret_scan", "qua_supply_chain_check"]
  @desk_reads [
    "lead_roster_status",
    "lead_doctor",
    "lead_brief",
    "lead_receipt_check",
    "omega_capacity",
    "durable_status",
    "cron_jobs_list"
  ]
  @ult_reads ["ult_status", "ult_ship_assess", "ult_sessions_list", "ult_session_get"]
  @bounded_actions ["skill_read", "forge_run", "dispatch"]
  # The Wave 1 desk core (Cosmo tool re-port): restored ELIXIR
  # desk tools, implemented in CosmoHost.DeskCore.
  @desk_core [
    "lead_docs_search",
    "lead_ownership_resolve",
    "lead_event_emit",
    "lead_render_prompt",
    "lead_intake_next",
    "lead_intake_ack",
    "lead_graph_register",
    "lead_graph_state",
    "lead_bus_start",
    "lead_bus_wait",
    "sys_index_query",
    "sys_events_query",
    "sys_cache",
    "sys_contract_propose",
    "sys_design_artifact_get",
    "qua_receipt_approve",
    "qua_contract_ack",
    "qua_contract_ack_status"
  ]
  # The Wave 2 state writes (Cosmo tool re-port): restored ELIXIR
  # session/state write tools, implemented in
  # CosmoHost.StateWrites.
  @state_writes [
    "cron_job_create",
    "cron_job_remove",
    "ult_track_complete",
    "ult_session_mark",
    "substrate_graph_claim",
    "substrate_graph_release",
    "substrate_graph_complete",
    "substrate_graph_heartbeat",
    "infra_db_health"
  ]

  # The Wave 3 bounded compute (Cosmo tool re-port): the 9
  # NIF-vessel tools, implemented in CosmoHost.BoundedCompute
  # over the cosmo_native compute cores.
  @bounded_compute [
    "ast_grep",
    "ast_edit",
    "checkpoint",
    "substrate_solana_anchor_construct",
    "substrate_solana_anchor_verify",
    "mob_artifact_size_delta",
    "mob_lint_baseline_diff",
    "mob_entitlements_diff",
    "mob_review_risk_check"
  ]

  # The LSP broker reads (Cosmo LSP B1): the six `lsp_*` reads,
  # implemented in CosmoHost.Lsp over the broker core.
  @lsp_tools [
    "lsp_diagnostics",
    "lsp_definition",
    "lsp_references",
    "lsp_hover",
    "lsp_symbols",
    "lsp_status",
    # The desk alias of the one lsp_diagnostics build (Wave 5
    # remainder): the shelved roster served both names (tag
    # python-build-final-2026-12-23, roster YAML + catalogue).
    "sys_lsp_diagnostics"
  ]
  # The Personalised Books toolset (Books W3): the 15 book_*
  # tools, implemented in CosmoHost.Books (section 7's exact count:
  # 6 reads, 8 paper-writes, 1 approval-write).
  @books [
    "book_title_register",
    "book_title_get",
    "book_asset_ingest",
    "book_asset_list",
    "book_profile_list",
    "book_render_personalised",
    "book_render_catalogue",
    "book_preflight_get",
    "book_colouring_assemble",
    "book_order_intake",
    "book_order_get",
    "book_fulfil_plan",
    "book_fulfil_submit",
    "book_catalogue_sync",
    "book_status"
  ]

  # The Storefront toolset (Storefront W3): the 19 store_* tools,
  # implemented in CosmoHost.Storefront.
  @storefront [
    "store_candidate_add",
    "store_candidate_list",
    "store_candidate_get",
    "store_margin_evaluate",
    "store_margin_get",
    "store_provenance_record",
    "store_provenance_get",
    "store_gate_check",
    "store_compliance_check",
    "store_listing_draft",
    "store_listing_validate",
    "store_listing_submit",
    "store_tags_set",
    "store_tags_query",
    "store_upsell_plan",
    "store_upsell_get",
    "store_keepa_get",
    "store_fees_estimate",
    "store_status"
  ]

  # The storefront reads (DESIGN §4.2's per-tool classes): no host
  # state beyond the toolset's own ledger; `store_status` reports
  # credential presence as booleans only, never values (DESIGN §6).
  @storefront_reads ~w(store_candidate_list store_candidate_get store_margin_get
                       store_provenance_get store_listing_validate store_tags_query
                       store_upsell_get store_keepa_get store_fees_estimate store_status)

  # The AgentOS side machine (rivet agentOS): the shared folder Cosmo's
  # bots exchange files through, and commands run inside its VM. Work in
  # CosmoHost.AgentOs. Each entry is the port operation and the arguments it
  # takes; nothing else a caller passes reaches the port.
  @agentos_ops %{
    "agentos_fs_list" => {"list", ~w(path)},
    "agentos_fs_read" => {"read", ~w(path)},
    "agentos_fs_stat" => {"stat", ~w(path)},
    "agentos_fs_write" => {"write", ~w(path content encoding)},
    "agentos_fs_move" => {"move", ~w(from to)},
    "agentos_fs_remove" => {"remove", ~w(path recursive)},
    "agentos_exec" => {"exec", ~w(command timeout_ms)}
  }
  @agentos [
    "agentos_fs_list",
    "agentos_fs_read",
    "agentos_fs_stat",
    "agentos_fs_write",
    "agentos_fs_move",
    "agentos_fs_remove",
    "agentos_exec"
  ]
  # The reads disclose shared file contents, so they are sensitive. Every
  # change and every command needs approval.
  @agentos_reads ~w(agentos_fs_list agentos_fs_read agentos_fs_stat)

  # Rivet Actors: durable shared state, one actor per scope, held by the
  # host's rivet engine (CosmoHost.Actors). Each entry is the port operation
  # and the arguments it takes.
  @actor_ops %{
    "actor_state_get" => {"get", ~w(scope key)},
    "actor_state_list" => {"list", ~w(scope prefix limit)},
    "actor_state_put" => {"put", ~w(scope key value)},
    "actor_state_delete" => {"delete", ~w(scope key)}
  }
  # Stored values are whatever a bot wrote, so the reads are sensitive.
  @actor_reads ~w(actor_state_get actor_state_list)
  @actor_writes ~w(actor_state_put actor_state_delete)
  @actors @actor_reads ++ @actor_writes

  # The web tools, implemented in CosmoHost.Web. Each sends a request off the
  # host, so they are sensitive reads.
  @web ["web_fetch", "web_extract", "web_search"]

  # One tool call on an operator-named MCP server (CosmoHost.McpCall). It
  # starts a process and the remote tool may change things: approval-required.
  @mcp ["mcp_call", "mcp_tools"]

  # The A2A client (CosmoHost.A2a). Sending asks first.
  @a2a_reads ~w(a2a_discover a2a_task)
  @a2a @a2a_reads ++ ["a2a_send"]

  # Run a workspace program under an operator-named debug adapter to one
  # breakpoint (CosmoHost.DapStop). It executes the program: approval-required.
  @dap ["dap_stop"]

  # The estate tools: Vercel (CosmoHost.Vercel), Railway (CosmoHost.Railway),
  # the tailnet and systemd units (CosmoHost.EstateOps) and a single-address
  # check (CosmoHost.Web). They disclose estate state, so every read is
  # sensitive; the three that move production are approval-required.
  @ops_writes ~w(web_vercel_promote web_vercel_rollback infra_railway_redeploy)
  @ops_reads ~w(web_preview_check web_vercel_deployments infra_railway_status
                infra_railway_logs infra_railway_variable_names infra_tailscale_status
                infra_vps_units)
  @ops @ops_reads ++ @ops_writes

  # Skill writing (CosmoHost.ManagedSkills) and harness entries
  # (CosmoHost.HarnessState). Every write is approval-required.
  @authoring_reads ~w(skill_view harness_get harness_list)
  @authoring_writes ~w(skill_manage manage_skill harness_upsert harness_delete
                       harness_refine harness_rollback)
  @authoring @authoring_reads ++ @authoring_writes

  # The Wave 4 tool-pack machinery (Cosmo tool re-port): the one
  # roster tool `app_tools_load`, implemented in
  # CosmoHost.ToolPacks. Mounted packs' tools are served
  # dynamically on top of this static roster (see served_tools/0).
  @pack_machinery ["app_tools_load"]

  # The Wave 11 tool search / deferral bridge (CosmoHost.ToolSearch):
  # catalogue search and describe are plain reads over catalogue
  # metadata; `tool_call` invokes other tools by name, so it is
  # approval-required like `mcp_call` and joins no default scoped grant.
  @tool_search ["tool_search", "tool_describe", "tool_call"]

  @tools @gate_trio ++
           @desk_reads ++
           @ult_reads ++
           @bounded_actions ++
           @desk_core ++
           @state_writes ++
           @bounded_compute ++
           @lsp_tools ++
           @books ++
           @storefront ++
           @agentos ++
           @actors ++
           @web ++
           @mcp ++
           @dap ++
           @ops ++
           @authoring ++
           @a2a ++
           @pack_machinery ++
           @tool_search

  # Approval-required in the Python originals (catalogue, tag
  # python-build-final-2026-12-23): these refuse without an
  # explicit approval in the args (see the moduledoc).
  @approval_required ~w(lead_event_emit lead_intake_next lead_intake_ack lead_graph_register
                        lead_graph_state lead_bus_start sys_cache sys_contract_propose
                        qua_receipt_approve qua_contract_ack) ++
                       ~w(cron_job_create cron_job_remove ult_track_complete ult_session_mark
                          substrate_graph_claim substrate_graph_release substrate_graph_complete) ++
                       ~w(checkpoint) ++
                       ~w(book_fulfil_submit) ++
                       ~w(store_listing_submit) ++
                       ~w(agentos_fs_write agentos_fs_move agentos_fs_remove agentos_exec) ++
                       @actor_writes ++
                       ~w(mcp_call mcp_tools dap_stop a2a_send) ++
                       @ops_writes ++
                       @authoring_writes ++
                       ~w(app_tools_load) ++
                       ~w(tool_call)

  @doc "The restored desk-core tools that require approval before they run."
  def approval_required_tools, do: @approval_required

  # Desk-core reads that disclose host state, docs or event
  # history: served to primary sessions only, like the desk reads.
  @desk_core_sensitive ~w(lead_docs_search sys_index_query sys_events_query lead_render_prompt
                          sys_design_artifact_get)
  @desk_core_reads ~w(lead_docs_search lead_ownership_resolve lead_render_prompt lead_bus_wait
                      sys_index_query sys_events_query sys_design_artifact_get
                      qua_contract_ack_status)

  @doc "The kept tool surface, enumerable live (parity P14's shape)."
  def tools, do: @tools

  @doc """
  The live served surface: the static roster plus the tools of
  any packs currently mounted through `app_tools_load` (Wave 4).
  With nothing mounted this is exactly `tools/0`.
  """
  def served_tools do
    @tools ++ packs_mounted_tool_names()
  end

  # Race-safe ToolPacks probes: the registry is supervised, but a
  # restart window must degrade to "nothing mounted", never crash
  # a served call.
  defp packs_mounted_tool_names do
    CosmoHost.ToolPacks.mounted_tool_names()
  rescue
    _ -> []
  catch
    :exit, _ -> []
  end

  defp packs_mounted?(tool) do
    CosmoHost.ToolPacks.mounted?(tool)
  rescue
    _ -> false
  catch
    :exit, _ -> false
  end

  # Reads that disclose findings, session contents or host state: the agent
  # asks first and serves them to primary sessions only, and a scoped principal
  # holds them only when granted. `lead_brief` and `ult_ship_assess` compose
  # others on this list; `lead_receipt_check` returns any receipt's detail,
  # which includes memory notes and agent journals.
  @sensitive ~w(qua_secret_scan lead_doctor ult_session_get ult_sessions_list ult_status
                lead_roster_status durable_status lead_brief ult_ship_assess lead_receipt_check) ++
               @desk_core_sensitive ++
               ["infra_db_health"] ++
               @lsp_tools ++
               @agentos_reads ++
               @actor_reads ++
               @web ++
               @ops_reads ++
               @authoring_reads ++
               @a2a_reads

  # The Wave 3 bounded-compute reads: the pure transforms, the
  # anchor pair and the mob compute four. `checkpoint` is a write
  # (its rewind rewrites and deletes workspace files) and stays
  # out, as does its approval gate.
  @compute_reads ~w(ast_grep ast_edit substrate_solana_anchor_construct
                    substrate_solana_anchor_verify mob_artifact_size_delta
                    mob_lint_baseline_diff mob_entitlements_diff mob_review_risk_check)

  # The gate trio's `qua_gates_run` runs tests, so it is not a read.
  @scans ["qua_secret_scan", "qua_supply_chain_check"]
  # The LSP reads join the read sum and are then subtracted back
  # out by @sensitive above — the same treatment as the other
  # content-disclosing reads: served to primary sessions, held by
  # a scoped principal only when granted.
  # The Books reads (Books W3): toolset state, profiles, preflight
  # verdicts — none disclose host secrets.
  @books_reads ~w(book_title_get book_asset_list book_profile_list
                  book_preflight_get book_order_get book_status)

  @read_tools (@scans ++
                 @desk_reads ++
                 @ult_reads ++
                 @desk_core_reads ++
                 ["skill_read", "infra_db_health", "tool_search", "tool_describe"] ++
                 @compute_reads ++
                 @lsp_tools ++
                 @books_reads ++
                 @storefront_reads ++
                 @agentos_reads ++
                 @actor_reads ++
                 @web) --
                @sensitive

  @doc "The read tools that need more than a plain read grant."
  def sensitive_tools, do: @sensitive

  @doc "The kept tools a scoped principal holds by default: the non-sensitive reads."
  def read_tools, do: @read_tools

  @doc """
  `run/2` for a principal holding `read_tools/0` plus the names in `granted`.
  Any other tool that `run/2` would invoke (a kept or a promoted forged one)
  is `{:forbidden, tool}` and is not run; other names get `run/2`'s refusal.
  """
  def run_scoped(tool, args, granted) do
    if tool in @read_tools or tool in granted or not served?(tool) do
      run(tool, args)
    else
      if Ledger.enabled?() do
        Telemetry.record(
          safe_tool_text(tool),
          "refused",
          "outside the principal's tool allowlist",
          safe_correlation(args)
        )
      end

      {:forbidden, safe_tool_text(tool)}
    end
  end

  defp served?(tool) when tool in @tools, do: true

  defp served?(tool) when is_binary(tool) do
    packs_mounted?(tool) or
      CosmoHost.Forge.Registry.production_state(tool) == :promoted
  end

  defp served?(_tool), do: false

  # Cumulative byte budget for jsonable/1 (F-57): the exact-envelope
  # shortcut must not bypass it, so the predicates below charge
  # every binary (tool/result leaves and keys/error/xml) against it.
  @jsonable_max_bytes 16_000_000
  # Absolute per-integer digit cap (F-28): beyond it an integer
  # collapses by magnitude even when the shared byte budget would
  # allow it — materialising tens of thousands of digits into both
  # twins is never a faithful rendering. Above the F-8 pin (a
  # 2_501-digit integer keeps its numeric type), below the F-28
  # pin (a 20_001-digit integer collapses).
  @jsonable_max_integer_digits 10_000

  @doc "True only for the exact success envelope `%{\"tool\", \"ok\" => true, \"result\", \"xml\"}`."
  def ok_envelope?(%{"tool" => tool, "ok" => true, "result" => result, "xml" => xml} = envelope)
      when is_binary(tool) and is_binary(xml) and is_map(result) do
    map_size(envelope) == 4 and SafeText.json_safe_binary?(tool) and
      SafeText.json_safe_binary?(xml) and
      envelope_xml?(xml, tool, %{"tool" => tool, "ok" => true, "result" => result}) and
      ok_result_within_bytes?(tool, xml, result)
  end

  def ok_envelope?(_other), do: false

  # The xml twin must be element markup this host could have
  # produced: every generated envelope (Dispatch.xml_tool_envelope/2
  # and literal_tool_envelope/3) opens with `<event class="…">`
  # naming its tool, so only that shape is recognised (F-35).
  # Any other xml — <script> (F-37), <e/>, <svg>, <html>, a
  # wrong-class <event>, … — is not recognised, so a forged
  # envelope falls through to the bounded walker instead of
  # shipping verbatim via the shortcut.
  # F-9: the opening class alone proves nothing — the whole
  # document must be the envelope Dispatch renders from this
  # exact payload, so a forged <event class="tool"> twin carrying
  # arbitrary script/markup falls through to the bounded walker.
  defp envelope_xml?(xml, tool, payload),
    do: CosmoHost.Dispatch.tool_envelope_xml?(xml, tool, payload)

  # Cumulative cap (F-23): tool + result walk + xml together must
  # fit the one byte budget — a 16M result plus a 16M xml twin is
  # a 32M response, double the intended cap. An over-budget
  # envelope falls through to the bounded walker, which slices
  # the later siblings (xml) against the shared budget.
  defp ok_result_within_bytes?(tool, xml, result) do
    case strict_json_value?(result, 0) do
      {:ok, bytes_left} ->
        # F-8: charge the envelope keys ("tool"+"ok"+"result"+"xml"
        # = 15) and the boolean (4) too — leaf content alone at the
        # cap plus keys must not pass as within-budget.
        byte_size(tool) + byte_size(xml) + 19 <= bytes_left

      :error ->
        false
    end
  end

  @doc "True only for the exact error envelope `%{\"tool\", \"ok\" => false, \"error\", \"xml\"}`."
  def error_envelope?(%{"tool" => tool, "ok" => false, "error" => error, "xml" => xml} = envelope)
      when is_binary(tool) and is_binary(error) and is_binary(xml),
      # F-8: keys ("tool"+"ok"+"error"+"xml" = 14) + false (5).
      do:
        map_size(envelope) == 4 and SafeText.json_safe_binary?(tool) and
          SafeText.json_safe_binary?(error) and
          SafeText.json_safe_binary?(xml) and
          envelope_xml?(xml, tool, %{"tool" => tool, "ok" => false, "error" => error}) and
          byte_size(tool) + byte_size(error) + byte_size(xml) + 19 <= @jsonable_max_bytes

  def error_envelope?(_other), do: false

  @doc """
  Invoke one kept tool by name. Returns `{:ok, summary}` or
  `{:error, reason}`; an unknown name is refused — the kept surface
  is closed, and an archived tool does not come back by being
  asked for.
  """
  def run(tool, args \\ %{})

  def run(tool, args) when tool in @tools do
    run_served(tool, args)
  end

  # A pack tool mounted through app_tools_load (Wave 4) is served
  # dynamically while mounted; an unmounted pack tool name falls
  # through to the closed-surface refusal in the clauses below.
  def run(tool, args)
      when is_binary(tool) do
    if packs_mounted?(tool) do
      run_served(tool, args)
    else
      run_forge_or_refuse(tool, args)
    end
  end

  # Non-binary tool names never reach the registry (F-16): a
  # pid/tuple tool is refused here, before any production_state/1 lookup.
  def run(tool, args) when not is_binary(tool) do
    correlation = safe_correlation(args)

    if Ledger.enabled?() do
      Telemetry.record(
        safe_tool_text(tool),
        "refused",
        "unknown or archived tool — the kept surface is closed",
        correlation
      )
    end

    {:error, "unknown or archived tool: #{safe_tool_text(tool)} — the kept surface is closed"}
  end

  defp run_served(tool, args) do
    # Non-map args are a caller bug: refuse explicitly (enveloped)
    # instead of silently coercing to %{} (F-5).
    original_args = args

    {result0, args} =
      if is_map(args) do
        {nil, args}
      else
        {{:error, "tool arguments must be a map"}, %{}}
      end

    started = System.monotonic_time(:millisecond)

    result =
      result0 ||
        safe_invoke(fn ->
          if tool in @tools do
            dispatch(tool, args)
          else
            CosmoHost.ToolPacks.call_tool(tool, args)
          end
        end)

    elapsed = System.monotonic_time(:millisecond) - started

    outcome = outcome_name(result)

    # Correlation from the caller's original args (F-16), not the
    # coerced %{} used for a non-map refusal short-circuit.
    correlation = safe_correlation(original_args)

    if Ledger.enabled?() do
      Telemetry.record(safe_tool_text(tool), outcome, "elapsed_ms=#{elapsed}", correlation)
    end

    envelope(tool, result)
  end

  defp run_forge_or_refuse(tool, args) do
    # Do not coerce before the promoted branch: is_map(args) must
    # still see the original so non-map args refuse enveloped.
    # Forged artefacts (Learning Continuum W4, design §5.1): a
    # promoted forged tool is invocable on this production path; a
    # shadow one is refused here — the forge trial path is its only
    # door until promotion. Both outcomes ledger telemetry (K13).
    case CosmoHost.Forge.Registry.production_state(tool) do
      :promoted ->
        started = System.monotonic_time(:millisecond)
        # Non-map args refuse enveloped (F-23), never silently coerced.
        result =
          if is_map(args),
            do: safe_invoke(fn -> CosmoHost.Forge.Registry.invoke(tool, args) end),
            else: {:error, "tool arguments must be a map"}

        elapsed = System.monotonic_time(:millisecond) - started

        correlation = safe_correlation(args)

        if Ledger.enabled?() do
          outcome = outcome_name(result)

          Telemetry.record(
            safe_tool_text(tool),
            outcome,
            "forged tool (promoted), elapsed_ms=#{elapsed}",
            correlation
          )
        end

        envelope(tool, result)

      :shadow ->
        correlation = safe_correlation(args)

        if Ledger.enabled?() do
          Telemetry.record(
            safe_tool_text(tool),
            "refused",
            "forged tool in shadow — trial path only (design §5.1)",
            correlation
          )
        end

        {:error,
         "forged tool in shadow: #{safe_tool_text(tool)} — invocable only through the forge trial path until promoted"}

      _ ->
        # A refusal is an invocation too (K13): the Python gate ledgered
        # every GATE_REFUSAL, and a closed surface that refuses silently
        # would repeat the census defect. Record it, then refuse.
        correlation = safe_correlation(args)

        if Ledger.enabled?() do
          Telemetry.record(
            safe_tool_text(tool),
            "refused",
            "unknown or archived tool — the kept surface is closed",
            correlation
          )
        end

        {:error, "unknown or archived tool: #{safe_tool_text(tool)} — the kept surface is closed"}
    end
  end

  # ------------------------------------------------------------------
  # The structured-output hook (W4, design D4 — Option A)

  # Wrap one served invocation's outcome in the envelope. The
  # result is walked into JSON shape first (string keys, atoms and
  # tuples stringified/listed) so the JSON body and its XML twin
  # are rendered from exactly the same value.
  # A raise/exit/throw from a served or promoted tool becomes an
  # enveloped error (via envelope/2) instead of escaping run/2 and
  # crashing the HTTP caller.
  defp safe_invoke(fun) do
    fun.()
  rescue
    e -> {:error, SafeText.reason(e)}
  catch
    # Every exit from a served tool — including a downstream
    # GenServer.call :timeout/:noproc — is enveloped as an error
    # instead of escaping run/2 and crashing the HTTP caller.
    :exit, {:error, reason} -> {:error, SafeText.reason(reason)}
    :exit, reason -> {:error, "exit: " <> SafeText.bounded_inspect(reason)}
    kind, reason -> {:error, "#{kind}: #{SafeText.bounded_inspect(reason)}"}
  end

  # Mirrors envelope/2's success shapes: {:ok, _}, bare :ok and
  # bare maps are successes, not telemetry "error"s.
  defp outcome_name({:ok, _}), do: "ok"
  defp outcome_name(:ok), do: "ok"
  defp outcome_name(%{}), do: "ok"
  defp outcome_name({:refused, _}), do: "error"
  defp outcome_name(_other), do: "error"

  # Exhaustive over every shape a served clause (or a forged
  # promoted tool) may return, so an unexpected shape becomes an
  # enveloped error instead of a FunctionClauseError crash.
  defp envelope(tool, {:ok, result}) do
    tool = safe_tool_text(tool)
    # Envelope contract: `result` is always a map (the shape
    # ok_envelope?/1 and the conformance helper both pin). A
    # served/promoted tool returning a bare scalar/list has it
    # wrapped under "value" rather than shipping a scalar result
    # controllers would reject as a non-envelope.
    {walked, truncated?} = safe_jsonable(result)
    result = wrap_non_map_result(walked)
    result = if truncated?, do: Map.put(result, "truncated", true), else: result
    # Envelope contract is exactly %{"tool","ok","result","xml"}:
    # result fields are never merged to the top level (they would
    # collide with envelope keys, leak inconsistently, and bloat
    # the XML twin rendered from this payload).
    payload = %{"tool" => tool, "ok" => true, "result" => result}
    {:ok, Map.put(payload, "xml", tool_xml(tool, payload))}
  end

  defp envelope(tool, {:error, reason}), do: error_envelope(tool, reason)
  defp envelope(tool, {:refused, reason}), do: error_envelope(tool, reason)
  defp envelope(tool, :ok), do: envelope(tool, {:ok, %{}})
  defp envelope(tool, %{} = result), do: envelope(tool, {:ok, result})

  defp envelope(tool, other) do
    Logger.warning(
      "kept tool #{inspect(tool)} returned unexpected shape (enveloped as error): #{SafeText.bounded_inspect(other)}"
    )

    error_envelope(tool, "tool returned unexpected shape: " <> SafeText.reason(other))
  end

  defp error_envelope(tool, reason) do
    tool = safe_tool_text(tool)
    reason = SafeText.reason(reason)
    payload = %{"tool" => tool, "ok" => false, "error" => reason}
    {:error, Map.put(payload, "xml", tool_xml(tool, payload))}
  end

  # Render the payload's XML-tagged form through the dispatch
  # event envelope. If the full payload cannot be rendered (a
  # value XML 1.0 cannot represent), the envelope still ships —
  # carrying a minimal renderable payload that names the failure —
  # rather than the output escaping unshaped or the call crashing.
  defp safe_jsonable(result) do
    jsonable_with_flag(result)
  rescue
    e ->
      Logger.warning(
        "kept tool result not JSON-shaped: #{SafeText.bounded_inspect(Exception.message(e))}"
      )

      {SafeText.bounded_inspect(result), true}
  catch
    kind, reason ->
      Logger.warning(
        "kept tool result not JSON-shaped: #{kind} #{SafeText.bounded_inspect(reason)}"
      )

      {SafeText.bounded_inspect(result), true}
  end

  defp try_tool_xml(tool, payload) do
    CosmoHost.Dispatch.xml_tool_envelope(tool, payload)
  rescue
    e -> {:error, Exception.message(e)}
  catch
    kind, reason -> {:error, "#{kind} #{SafeText.bounded_inspect(reason)}"}
  end

  defp tool_xml(tool, payload) do
    case try_tool_xml(tool, payload) do
      {:ok, xml} ->
        xml

      {:error, why} ->
        Logger.warning(
          "kept tool #{inspect(tool)} output not XML-renderable in full: #{SafeText.bounded_inspect(why)}"
        )

        # Name the refusal in the fallback note (XML-sanitized so
        # the fallback itself renders) instead of silently
        # truncating to a generic note.
        note =
          "tool output could not be XML-rendered in full: " <> xml_safe_text(SafeText.reason(why))

        case try_tool_xml(tool, %{"tool" => tool, "ok" => payload["ok"], "note" => note}) do
          {:ok, xml} ->
            xml

          {:error, fallback_why} ->
            Logger.warning(
              "kept tool #{inspect(tool)} fallback XML also failed: #{SafeText.bounded_inspect(fallback_why)}"
            )

            literal_tool_envelope(tool, payload["ok"], note)
        end
    end
  end

  # Drop/replace every codepoint outside the XML 1.0 Char
  # production so a fallback note/attribute is itself renderable.
  # Delegates to SafeText.xml_safe_text/1 — the one shared decode,
  # so this twin cannot diverge from sanitize_binary/1 per-byte
  # (e.g. "????" for a 4-byte sequence above U+10FFFF).
  defp xml_safe_text(s), do: SafeText.xml_safe_text(safe_to_string(s))

  # to_string/1 raises Protocol.UndefinedError for tuples/pids/etc.;
  # the never-crash envelope guarantee requires a bounded fallback.
  defp safe_to_string(value) do
    to_string(value)
  rescue
    _ -> SafeText.bounded_inspect(value)
  catch
    _, _ -> SafeText.bounded_inspect(value)
  end

  # Identifiers (tool names) render bounded-sanitized only:
  # SafeText.reason/1's secret/path filter is for error text and
  # would collapse a long (>=32-char) tool name carrying digits
  # and letters to "tool error", breaking tool identity.
  defp safe_tool_text(tool) when is_binary(tool), do: SafeText.bounded_binary(tool)
  defp safe_tool_text(tool), do: SafeText.bounded_inspect(tool)

  # Only a binary correlation may reach Telemetry/Ledger (whose
  # lit/1 calls to_string/1 and raises on pids/tuples/maps/lists
  # of non-charlist JSON values); anything else collapses to "".
  # Computed unconditionally, before the ledger-enabled branch,
  # so the sanitization runs on every path regardless of env.
  # Binary correlations are bounded-sanitized only, not run
  # through SafeText.reason/1: UUID/hex correlation ids match
  # its long-opaque-token filter and would collapse to
  # "tool error" with a false sanitized-error warning.
  # Struct args are maps, but Access raises on structs without an
  # Access implementation; they carry no plain-map "correlation".
  defp safe_correlation(%_{}), do: ""

  defp safe_correlation(args) when is_map(args) do
    case args["correlation"] do
      value when is_binary(value) -> SafeText.bounded_binary(value)
      _other -> ""
    end
  end

  defp safe_correlation(_args), do: ""

  # Walk a value into JSON shape: the controllers' presentation
  # rule, applied here so the envelope is JSON-shaped at the
  # choke point itself.
  # Error sanitization is the shared CosmoHost.SafeText.reason/1.

  defp wrap_non_map_result(result) when is_map(result), do: result
  defp wrap_non_map_result(result), do: %{"value" => result}

  # `ok` is always a boolean here: envelope/2 builds payload
  # with "ok" => true/false, and tool_xml/2 is its only caller.
  defp literal_tool_envelope(tool, ok, note) when is_boolean(ok) do
    ok_type = "boolean"
    ok_str = if ok, do: "true", else: "false"

    # Strong-random dispatch_id (the dedup key); seq is
    # node-monotonic (see Dispatch.xml_tool_envelope/2).
    dispatch_id = literal_dispatch_id()
    seq = System.unique_integer([:positive, :monotonic])

    ~s(<event class="#{xml_attr(tool)}" dispatch_id="#{dispatch_id}" seq="#{seq}" author="omega-host" ts="#{xml_attr(CosmoHost.Dispatch.now_iso())}">) <>
      ~s(<field name="ok" type="#{ok_type}">#{ok_str}</field>) <>
      ~s(<field name="note" type="string">#{xml_text(note)}</field></event>)
  end

  # Last-resort id allocation must never crash the caller: if
  # :crypto is unavailable/raises, fall back to a monotonic hex id.
  defp literal_dispatch_id do
    "tool-" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
  rescue
    _ ->
      "tool-" <>
        (System.unique_integer([:positive, :monotonic])
         |> Integer.to_string(16)
         |> String.downcase()
         |> String.pad_leading(16, "0"))
  catch
    _, _ ->
      "tool-" <>
        (System.unique_integer([:positive, :monotonic])
         |> Integer.to_string(16)
         |> String.downcase()
         |> String.pad_leading(16, "0"))
  end

  defp xml_attr(s) do
    s
    |> safe_to_string()
    |> xml_safe_text()
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
  end

  defp xml_text(s) do
    s
    |> xml_safe_text()
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
  end

  # Depth/node budget (F-1): a forged/promoted tool can return a
  # deeply nested or shared-DAG term (x=[x,x] repeated); unbounded
  # recursion here expands it exponentially before Dispatch's
  # check_value/2 ever runs. Every visit charges one node; at the
  # cap the subtree collapses to "..." without descending.
  @jsonable_max_depth 100
  @jsonable_max_nodes 100_000
  # Cumulative byte budget (F-3): node counts alone charge a binary
  # 1 node regardless of size, so a list of huge binaries could
  # materialise unbounded bytes into both twins. Binaries/keys are
  # truncated against this shared budget before sanitizing copies
  # them, bounding total output bytes, not just node count.
  # (@jsonable_max_bytes is defined with the envelope predicates.)

  # Strict JSON-shape check for the envelope shortcut (F-37/F-38):
  # only already-encoded leaves pass; pid/tuple/struct/atom-keyed
  # leaves fall through to the walking jsonable/1 sanitizer.
  # Node budget alongside depth (F-51): a shared-DAG result would
  # otherwise expand exponentially before jsonable_bounded/4 runs.
  # Budget exhaustion returns false so callers fall through to the
  # bounded walker. Lists are walked cons-by-cons: Enum.all?/2 on
  # an improper list raises ArgumentError instead of failing closed.
  @strict_json_max_nodes 100_000

  # Returns {:ok, bytes_left} or :error. Binaries (values and map
  # keys) charge their byte_size, integers an estimated digit
  # count, against @jsonable_max_bytes alongside the node budget
  # (F-57): an oversized envelope-shaped result must fall through
  # to the bounded walker instead of shipping verbatim.
  defp strict_json_value?(value, depth) do
    case strict_json_node(value, depth, {@strict_json_max_nodes, @jsonable_max_bytes}) do
      {:ok, {_nodes, bytes_left}} -> {:ok, bytes_left}
      :error -> :error
    end
  end

  # jsonable_bounded collapses depth>100 nodes to "..." leaves at
  # depth 101, so generated envelopes legitimately reach 101.
  defp strict_json_node(_value, depth, _budget) when depth > 101, do: :error
  defp strict_json_node(_value, _depth, {nodes, _bytes}) when nodes <= 0, do: :error
  defp strict_json_node(_value, _depth, {_nodes, bytes}) when bytes < 0, do: :error

  defp strict_json_node(value, _d, {nodes, bytes}) when is_binary(value) do
    cost = byte_size(value)

    if SafeText.json_safe_binary?(value) and cost <= bytes,
      do: {:ok, {nodes - 1, bytes - cost}},
      else: :error
  end

  defp strict_json_node(value, _d, {nodes, bytes}) when is_integer(value) do
    cost = div(integer_bit_length(abs(value)) * 30103, 100_000) + 1

    if cost <= bytes and cost <= @jsonable_max_integer_digits,
      do: {:ok, {nodes - 1, bytes - cost}},
      else: :error
  end

  # Charge the actual encoded lengths jsonable_bounded charges, so
  # a generated envelope accounts identically under both walks.
  defp strict_json_node(value, _d, {nodes, bytes}) when is_float(value) do
    cost = float_cost(value)

    if non_finite_float?(value) or cost > bytes,
      do: :error,
      else: {:ok, {nodes - 1, bytes - cost}}
  end

  defp strict_json_node(value, _d, {nodes, bytes}) when is_boolean(value) or is_nil(value) do
    cost = if value == false, do: 5, else: 4
    if cost > bytes, do: :error, else: {:ok, {nodes - 1, bytes - cost}}
  end

  defp strict_json_node(%_{}, _d, _budget), do: :error

  defp strict_json_node(value, depth, {nodes, bytes}) when is_map(value) do
    Enum.reduce_while(value, {:ok, {nodes - 1, bytes}}, fn {k, v}, {:ok, {rn, rb}} ->
      if is_binary(k) and SafeText.json_safe_binary?(k) and byte_size(k) <= rb do
        case strict_json_node(v, depth + 1, {rn, rb - byte_size(k)}) do
          {:ok, left} -> {:cont, {:ok, left}}
          :error -> {:halt, :error}
        end
      else
        {:halt, :error}
      end
    end)
  end

  defp strict_json_node(value, depth, {nodes, bytes}) when is_list(value),
    do: strict_json_list(value, depth, {nodes - 1, bytes})

  defp strict_json_node(_value, _d, _budget), do: :error

  defp strict_json_list([], _depth, budget), do: {:ok, budget}

  defp strict_json_list([head | tail], depth, budget) when is_list(tail) do
    case strict_json_node(head, depth + 1, budget) do
      {:ok, left} -> strict_json_list(tail, depth, left)
      :error -> :error
    end
  end

  defp strict_json_list(_improper, _depth, _budget), do: :error

  @doc """
  Walk a value into JSON shape (public for conformance tests, like
  `run_legs/2`/`scan_content/1`): unrepresentable leaves (pids,
  ports, references, functions, non-finite floats) are stringified
  so `Jason.encode!/1` never raises on an enveloped result.
  """
  # Request-scoped truncation (F-10): returns {value, truncated?}
  # captured from this call's own walk in this process — callers
  # must use this return value, never a later process-dict read
  # (controllers/GenServer hops may run in another process).
  def jsonable_with_flag(value) do
    Process.delete(:cosmo_jsonable_truncated)
    result = jsonable(value)
    {result, Process.delete(:cosmo_jsonable_truncated) == true}
  end

  def jsonable(value) do
    # Depth-aware flag (F-56 top-level / F-30 nested): a top-level
    # call leaves the flag reflecting only its own walk (a stale
    # mark is cleared); a nested call restores the outer call's
    # accumulated mark OR its own truncation, so the exact-envelope
    # shortcut and raising walks cannot steal an outer mark.
    depth = Process.get(:cosmo_jsonable_depth, 0)
    Process.put(:cosmo_jsonable_depth, depth + 1)
    nested? = depth > 0
    previous_truncated = Process.delete(:cosmo_jsonable_truncated)

    try do
      # F-11/F-12: an exact envelope is already JSON-shaped; re-walking
      # result+xml against one shared budget slices the xml sibling.
      if ok_envelope?(value) or error_envelope?(value) do
        if nested? and previous_truncated == true,
          do: Process.put(:cosmo_jsonable_truncated, true)

        value
      else
        {result, _nodes, _bytes} =
          jsonable_bounded(value, 0, @jsonable_max_nodes, @jsonable_max_bytes)

        this_truncated = Process.delete(:cosmo_jsonable_truncated) == true

        if this_truncated or (nested? and previous_truncated == true),
          do: Process.put(:cosmo_jsonable_truncated, true)

        result
      end
    rescue
      _ ->
        fallback = SafeText.bounded_inspect(value)
        this_truncated = Process.delete(:cosmo_jsonable_truncated) == true

        if this_truncated or (nested? and previous_truncated == true),
          do: Process.put(:cosmo_jsonable_truncated, true)

        fallback
    catch
      _, _ ->
        fallback = SafeText.bounded_inspect(value)
        this_truncated = Process.delete(:cosmo_jsonable_truncated) == true

        if this_truncated or (nested? and previous_truncated == true),
          do: Process.put(:cosmo_jsonable_truncated, true)

        fallback
    after
      if depth == 0,
        do: Process.delete(:cosmo_jsonable_depth),
        else: Process.put(:cosmo_jsonable_depth, depth)
    end
  end

  # Caller-visible truncation signal (F-10): jsonable/1 records
  # when it sliced/collapsed a value; envelope/2 stamps
  # "truncated" => true into the result so a truncated success
  # never masquerades as a full one.
  defp mark_truncated, do: Process.put(:cosmo_jsonable_truncated, true)

  # Truncation reaches callers only via jsonable_with_flag/1's
  # return value (F-10); no process-dict read crosses a call.

  defp non_finite_float?(value) do
    <<_sign::1, exp::11, _frac::52>> = <<value::float>>
    exp == 2047
  end

  # Shared by strict_json_node/3 and jsonable_bounded/4 so a
  # generated envelope accounts identically under both walks.
  defp float_cost(value), do: byte_size(:erlang.float_to_binary(value, [:short]))

  defp integer_cost(value), do: div(integer_bit_length(abs(value)) * 30103, 100_000) + 1

  # A "..." collapse only while it fits the remaining budget;
  # otherwise "" — a marker beyond budget re-breaks strict accounting.
  defp collapse_leaf(bytes) when bytes >= 3, do: {"...", bytes - 3}
  defp collapse_leaf(bytes), do: {"", max(bytes, 0)}

  defp collapsed(nodes, bytes) do
    mark_truncated()
    {text, left} = collapse_leaf(bytes)
    {text, nodes - 1, left}
  end

  # Slice before sanitize; reserve 3 bytes for the "..." marker so
  # the emitted text never exceeds the remaining budget.
  defp bounded_binary_leaf(value, bytes) when is_binary(value) do
    cond do
      byte_size(value) <= bytes ->
        text = SafeText.sanitize_binary(value)
        {text, max(bytes - byte_size(text), 0)}

      bytes >= 3 ->
        mark_truncated()
        kept = value |> binary_part(0, bytes - 3) |> SafeText.sanitize_binary()
        text = kept <> "..."
        {text, max(bytes - byte_size(text), 0)}

      true ->
        mark_truncated()
        {"", max(bytes, 0)}
    end
  end

  defp jsonable_bounded(_value, depth, nodes, bytes)
       when depth > @jsonable_max_depth,
       do: collapsed(nodes, bytes)

  defp jsonable_bounded(_value, _depth, nodes, bytes) when nodes <= 0,
    do: collapsed(nodes, bytes)

  defp jsonable_bounded(value, _depth, nodes, bytes) when is_float(value) do
    cond do
      non_finite_float?(value) ->
        {text, left} = bounded_binary_leaf(inspect(value), bytes)
        {text, nodes - 1, left}

      float_cost(value) > bytes ->
        collapsed(nodes, bytes)

      true ->
        {value, nodes - 1, bytes - float_cost(value)}
    end
  end

  defp jsonable_bounded(value, _depth, nodes, bytes)
       when is_pid(value) or is_port(value) or is_reference(value) or is_function(value) do
    # Slice to the remaining byte budget like the binary/atom clauses
    # (F-7 twin): inspect/1 alone emits per leaf even after exhaustion.
    {text, left} = bounded_binary_leaf(inspect(value), bytes)
    {text, nodes - 1, left}
  end

  defp jsonable_bounded(%DateTime{} = value, _depth, nodes, bytes),
    do:
      temporal_leaf(
        safe_temporal_iso8601(value, fn -> DateTime.to_iso8601(value) end),
        nodes,
        bytes
      )

  defp jsonable_bounded(%NaiveDateTime{} = value, _depth, nodes, bytes),
    do:
      temporal_leaf(
        safe_temporal_iso8601(value, fn -> NaiveDateTime.to_iso8601(value) end),
        nodes,
        bytes
      )

  defp jsonable_bounded(%Date{} = value, _depth, nodes, bytes),
    do:
      temporal_leaf(safe_temporal_iso8601(value, fn -> Date.to_iso8601(value) end), nodes, bytes)

  defp jsonable_bounded(%Time{} = value, _depth, nodes, bytes),
    do:
      temporal_leaf(safe_temporal_iso8601(value, fn -> Time.to_iso8601(value) end), nodes, bytes)

  # Forged temporals (e.g. %Date{year: "x"}) raise in to_iso8601/1
  # F-1: %_{} only matches an atom-valued __struct__, so
  # Map.from_struct/1 cannot raise here; a forged non-atom
  # __struct__ lands in the plain-map clause below, which drops
  # the key. The public jsonable/1 rescue above backstops any
  # other raise so controllers re-running jsonable on an envelope
  # never 500 here.
  defp jsonable_bounded(%_{} = value, depth, nodes, bytes) do
    jsonable_bounded(Map.from_struct(value), depth + 1, nodes - 1, bytes)
  end

  defp jsonable_bounded(value, depth, nodes, bytes) when is_map(value) do
    # F-1 (plain-map side): %_{} only matches an atom-valued
    # __struct__, so a forged non-atom __struct__ lands here —
    # drop the key rather than stringifying it into the output.
    value =
      if Map.has_key?(value, :__struct__) and not is_atom(value[:__struct__]),
        do: Map.delete(value, :__struct__),
        else: value

    {entries, nodes, bytes} =
      Enum.reduce(value, {[], nodes - 1, bytes}, fn {k, v}, {acc, nodes, bytes} ->
        if nodes <= 0 do
          mark_truncated()
          {acc, nodes, bytes}
        else
          {key, bytes} = bounded_jsonable_key(k, bytes)
          {[{key, v} | acc], nodes - 1, bytes}
        end
      end)

    entries = Enum.reverse(entries)
    reserved = MapSet.new(entries, fn {k, _v} -> k end)

    Enum.reduce(entries, {%{}, nodes, bytes}, fn {k, v}, {acc, nodes, bytes} ->
      {bv, nodes, bytes} =
        if nodes <= 0 do
          mark_truncated()
          {"...", nodes, bytes}
        else
          jsonable_bounded(v, depth + 1, nodes, bytes)
        end

      {Map.put(acc, unique_jsonable_key(acc, reserved, k), bv), nodes, bytes}
    end)
  end

  defp jsonable_bounded(value, depth, nodes, bytes) when is_list(value) do
    jsonable_list_bounded(value, depth, nodes - 1, bytes)
  end

  defp jsonable_bounded(value, depth, nodes, bytes) when is_tuple(value) do
    jsonable_list_bounded(Tuple.to_list(value), depth + 1, nodes - 1, bytes)
  end

  defp jsonable_bounded(value, _depth, nodes, bytes)
       when is_atom(value) and not is_nil(value) and not is_boolean(value) do
    # F-3: slice to the remaining byte budget like the binary
    # clause — charging the budget without slicing let a long
    # atom name emit more bytes than the budget allows.
    {text, left} = bounded_binary_leaf(Atom.to_string(value), bytes)
    {text, nodes - 1, left}
  end

  # F-3: slice to the remaining byte budget BEFORE sanitize copies
  # the binary; a truncated binary gains a "..." marker and drains
  # the shared budget so later siblings collapse too.
  defp jsonable_bounded(value, _depth, nodes, bytes) when is_binary(value) do
    {text, left} = bounded_binary_leaf(value, bytes)
    {text, nodes - 1, left}
  end

  defp jsonable_bounded(value, _depth, nodes, bytes) when is_integer(value) do
    # Preserve numeric type within the shared byte budget (F-8):
    # refuse-by-magnitude only beyond it, matching Dispatch.
    if integer_cost(value) > bytes or integer_cost(value) > @jsonable_max_integer_digits do
      collapsed(nodes, bytes)
    else
      {value, nodes - 1, bytes - integer_cost(value)}
    end
  end

  defp jsonable_bounded(value, _depth, nodes, bytes) when is_boolean(value) or is_nil(value) do
    cost = if value == false, do: 5, else: 4
    if cost > bytes, do: collapsed(nodes, bytes), else: {value, nodes - 1, bytes - cost}
  end

  defp jsonable_bounded(value, _depth, nodes, bytes) do
    {text, left} = bounded_binary_leaf(SafeText.bounded_inspect(value), bytes)
    {text, nodes - 1, left}
  end

  # (F-6): degrade only this leaf to bounded_inspect, mirroring
  # Dispatch.safe_chars_text/1, instead of the public rescue
  # discarding every structured sibling.
  defp safe_temporal_iso8601(value, fun) do
    fun.()
  rescue
    _ -> SafeText.bounded_inspect(value)
  catch
    _, _ -> SafeText.bounded_inspect(value)
  end

  defp temporal_leaf(text, nodes, bytes) do
    if byte_size(text) > bytes,
      do: collapsed(nodes, bytes),
      else: {text, nodes - 1, bytes - byte_size(text)}
  end

  # Keys charge the shared byte budget too, and binary keys are
  # sliced before sanitize/1 copies them (F-3).
  defp bounded_jsonable_key(key, bytes) when is_binary(key),
    do: bounded_binary_leaf(key, bytes)

  defp bounded_jsonable_key(key, bytes),
    do: bounded_binary_leaf(jsonable_key(key), bytes)

  defp jsonable_list_bounded([], _depth, nodes, bytes), do: {[], nodes, bytes}

  defp jsonable_list_bounded(_rest, _depth, nodes, bytes) when nodes <= 0 do
    mark_truncated()
    {text, left} = collapse_leaf(bytes)
    {[text], nodes, left}
  end

  defp jsonable_list_bounded([head | tail], depth, nodes, bytes) when is_list(tail) do
    {bv, nodes, bytes} = jsonable_bounded(head, depth + 1, nodes, bytes)
    {rest, nodes, bytes} = jsonable_list_bounded(tail, depth, nodes, bytes)
    {[bv | rest], nodes, bytes}
  end

  defp jsonable_list_bounded([head | _tail], depth, nodes, bytes) do
    mark_truncated()
    {bv, nodes, bytes} = jsonable_bounded(head, depth + 1, nodes, bytes)
    {[bv, "..."], nodes, bytes}
  end

  # Sanitized binary keys can collide ("?" replacements for
  # distinct invalid bytes): suffix rather than silently
  # dropping an entry in Map.new/2. Suffixed candidates must
  # also skip every reserved original key, so a legitimate
  # "?#1" key is never shadowed/renamed by an earlier suffix.
  defp unique_jsonable_key(acc, reserved, key), do: unique_jsonable_key(acc, reserved, key, 1)

  defp unique_jsonable_key(acc, reserved, key, 1) do
    if Map.has_key?(acc, key),
      do: unique_jsonable_key(acc, reserved, key, 2),
      else: key
  end

  defp unique_jsonable_key(acc, reserved, key, n) do
    candidate = key <> "#" <> Integer.to_string(n)

    if Map.has_key?(acc, candidate) or MapSet.member?(reserved, candidate),
      do: unique_jsonable_key(acc, reserved, key, n + 1),
      else: candidate
  end

  # Values: lists stay numeric arrays on both twins (pre-W4),
  # including printable charlists — handled by jsonable_bounded/3
  # above (Dispatch.check_value/2 likewise validates lists
  # elementwise; its charlist_string?/1 applies to keys only).

  defp jsonable_key(key) when is_binary(key), do: SafeText.sanitize_binary(key)
  # Atom.to_string/1 (not to_string/1): to_string(nil) == "" would
  # collapse a nil key onto an empty-string key.
  defp jsonable_key(key) when is_atom(key),
    do: key |> Atom.to_string() |> SafeText.sanitize_binary()

  defp jsonable_key(key) when is_integer(key) do
    if integer_over_budget?(key, 2000),
      do:
        (
          mark_truncated()
          "..."
        ),
      else: Integer.to_string(key)
  end

  # Non-finite floats (exp == 2047) have no to_string/1 short form;
  # render by magnitude-inspect instead. -0.0 canonicalises to "0.0"
  # so the zero sign does not fork the key; distinct 0.0/-0.0 map
  # keys then collide-suffix via unique_jsonable_key/3, never drop.
  defp jsonable_key(key) when is_float(key) do
    cond do
      non_finite_float?(key) -> inspect(key)
      key == 0.0 -> "0.0"
      true -> to_string(key)
    end
  end

  # Charlist keys take the string form their values take; other
  # lists (e.g. [:a]) fall through to bounded_inspect/1 below.
  defp jsonable_key(key) when is_list(key) do
    if charlist_string?(key) do
      key |> List.to_string() |> SafeText.sanitize_binary()
    else
      SafeText.bounded_inspect(key)
    end
  end

  # Tuples/pids/etc.: bounded_inspect/1 slices binaries and
  # refuses huge integers by magnitude before rendering, so no
  # unbounded text is materialised (unlike to_string/inspect).
  defp jsonable_key(key), do: SafeText.bounded_inspect(key)

  defp charlist_string?([]), do: false
  defp charlist_string?(value) when is_list(value), do: charlist_string?(value, 0)
  defp charlist_string?([], _n), do: true

  defp charlist_string?([c | tail], n)
       when is_integer(c) and n < 5000 and is_list(tail),
       do: xml_printable_char?(c) and charlist_string?(tail, n + 1)

  defp charlist_string?(_other, _n), do: false

  defp xml_printable_char?(c) do
    c in [0x9, 0xA, 0xD] or (c >= 0x20 and c <= 0xD7FF) or
      (c >= 0xE000 and c <= 0xFFFD) or (c >= 0x10000 and c <= 0x10FFFF)
  end

  defp integer_over_budget?(term, budget) do
    budget <= 0 or div(integer_bit_length(abs(term)) * 30103, 100_000) > budget
  end

  # O(size): one C-level binary_encode_unsigned pass, then the
  # leading byte — never repeated 20-bit bsr copies of a huge bignum.
  defp integer_bit_length(0), do: 1

  defp integer_bit_length(n) do
    bin = :binary.encode_unsigned(n)
    <<first::8, _rest::binary>> = bin
    (byte_size(bin) - 1) * 8 + small_bit_length(first)
  end

  defp small_bit_length(0), do: 1
  defp small_bit_length(n), do: small_bit_length(n, 0)
  defp small_bit_length(0, acc), do: acc
  defp small_bit_length(n, acc), do: small_bit_length(Bitwise.bsr(n, 1), acc + 1)

  # ------------------------------------------------------------------
  # The gate trio (K6)

  # Every Rust crate the host builds or ships.
  @crates ["cosmo_native", "cosmo_kernel", "trading_core", "cosmo_executor"]

  # A gate leg keeps enough output to name its failures: runners print
  # them well before the closing counts.
  @gate_output_bytes 8_000_000
  @gate_failures_listed 20

  defp dispatch("qua_gates_run", _args) do
    root = app_root()

    mix =
      gate_leg("mix", ["test"], 420, &GateFailures.mix/1,
        cd: root,
        env: [{"MIX_ENV", "test"}]
      )

    [cargo, cargo_kernel, cargo_trading, cargo_executor] =
      Enum.map(@crates, &cargo_test(root, &1))

    ok = Enum.all?([mix, cargo, cargo_kernel, cargo_trading, cargo_executor], &(&1["exit"] == 0))

    {:ok,
     %{
       "tool" => "qua_gates_run",
       "ok" => ok,
       "mix_test" => mix,
       "cargo_test" => cargo,
       "cargo_test_kernel" => cargo_kernel,
       "cargo_test_trading" => cargo_trading,
       "cargo_test_executor" => cargo_executor
     }}
  end

  defp dispatch("qua_secret_scan", _args) do
    root = app_root()

    scan_roots =
      [Path.join(root, "lib")] ++
        Enum.map(@crates, &Path.join(crate_dir(root, &1), "src")) ++
        [Path.join(root, "scripts")]

    findings =
      Enum.flat_map(scan_roots, fn dir ->
        dir
        |> source_files()
        |> Enum.flat_map(fn file ->
          file
          |> File.read!()
          |> scan_content()
          |> Enum.map(fn {line, pattern} ->
            %{"file" => Path.relative_to(file, root), "line" => line, "pattern" => pattern}
          end)
        end)
      end)

    {:ok,
     %{
       "tool" => "qua_secret_scan",
       "ok" => findings == [],
       "findings" => findings,
       "scanned_roots" => Enum.map(scan_roots, &Path.relative_to(&1, root))
     }}
  end

  defp dispatch("qua_supply_chain_check", _args) do
    root = app_root()
    mix_lock = File.exists?(Path.join(root, "mix.lock"))
    cargo_lock = Enum.all?(@crates, &File.exists?(Path.join(crate_dir(root, &1), "Cargo.lock")))

    unpinned =
      if(mix_lock, do: [], else: ["mix.lock missing"]) ++
        Enum.flat_map(@crates, &crate_unpinned(root, &1))

    {:ok,
     %{
       "tool" => "qua_supply_chain_check",
       "verdict" => if(unpinned == [], do: "ok", else: "review"),
       "unpinned" => unpinned,
       "mix_lock" => mix_lock,
       "cargo_lock" => cargo_lock
     }}
  end

  # ------------------------------------------------------------------
  # The desk read set (K7)

  defp dispatch("lead_roster_status", _args) do
    {:ok,
     %{
       "tool" => "lead_roster_status",
       "connections" => Connections.status(),
       "continuum" => Ledger.counts() |> ledger_counts_view(),
       "packs" => [],
       "note" =>
         "the rewrite host's roster: the five supervised connections and the continuum ledger. " <>
           "Desk seats/packs belong to the Python desk (P-2 stands open there); none are claimed here."
     }}
  end

  defp dispatch("lead_doctor", args) do
    deadline = args["deadline_ms"] || 30_000
    legs = doctor_legs()
    results = run_legs(legs, deadline)
    {:ok, %{"tool" => "lead_doctor", "deadline_ms" => deadline, "legs" => results}}
  end

  defp dispatch("lead_brief", args) do
    budget = args["deadline_ms"] || 30_000
    legs = brief_legs()
    results = run_legs(legs, budget)

    {:ok,
     %{
       "tool" => "lead_brief",
       "deadline_ms" => budget,
       "sections" => results,
       "note" =>
         "brief composed from the legs that answered inside the deadline; an exhausted leg is marked unreachable, never waited on (Leg-0 behaviour)."
     }}
  end

  defp dispatch("lead_receipt_check", args) do
    case Ledger.receipt_check(args["ref"] || "") do
      {:ok, receipt} ->
        {:ok, %{"tool" => "lead_receipt_check", "valid" => true, "receipt" => receipt}}

      {:error, why} ->
        {:ok, %{"tool" => "lead_receipt_check", "valid" => false, "reason" => why}}
    end
  end

  defp dispatch("omega_capacity", _args) do
    plans =
      Application.get_env(:cosmo_host, :capacity_plans,
        zai: false,
        xai: false,
        anthropic: false,
        muse: false,
        cursor: false,
        chatgpt: false
      )

    allowlisted = for {id, true} <- plans, do: Atom.to_string(id)

    {:ok,
     %{
       "tool" => "omega_capacity",
       "plans" =>
         Enum.map(plans, fn {id, allowlisted} ->
           %{"id" => Atom.to_string(id), "allowlisted" => allowlisted}
         end),
       # The configured order is the preference order.
       "selected" => List.first(allowlisted),
       "select_error" => if(allowlisted == [], do: "no coding plan is on the allowlist"),
       "note" =>
         "mirrors the estate truth (harness prerequisite P-1): allowlisting a plan is the owner's act, by card."
     }}
  end

  defp dispatch("durable_status", _args) do
    {:ok,
     %{
       "tool" => "durable_status",
       "journal" => "continuum-ledger (Databend)",
       "counts" => Ledger.counts() |> ledger_counts_view(),
       "reconciler_last" => reconciler_view()
     }}
  end

  defp dispatch("cron_jobs_list", _args) do
    reconciler = %{
      "name" => "continuum-reconciler",
      "schedule" => "every 5 minutes",
      "source" => "CosmoHost.Continuum.Reconciler (supervised, in-host)"
    }

    {:ok,
     %{
       "tool" => "cron_jobs_list",
       "jobs" => [reconciler | curator_jobs() ++ schedule_jobs()],
       "note" => "the host's own timers; no external cron is claimed."
     }}
  end

  # ------------------------------------------------------------------
  # The Ultrathink reads (K8) — riding the Wave 4 connection

  defp dispatch("ult_status", args) do
    # ultrathink_status is a per-session tool on the admitted
    # surface (it requires a sessionId): the host form reads the
    # named session's status, defaulting to the newest session.
    with {:ok, sessions} <- Ultrathink.read(),
         session_id <- args["session_id"] || hd(sessions["recent_ids"] || []),
         true <- is_binary(session_id) and session_id != "" do
      case Ultrathink.call_tool("ultrathink_status", %{"sessionId" => session_id}) do
        {:ok, summary} ->
          {:ok,
           summary
           |> Map.put("tool", "ult_status")
           |> Map.put("session_id", session_id)
           |> Map.put("service_reachable", true)}

        {:error, _} = error ->
          error
      end
    else
      false -> {:error, "ult_status: no session to read (the sessions list is empty)"}
      {:error, _} = error -> error
    end
  end

  defp dispatch("ult_sessions_list", _args) do
    case Ultrathink.read() do
      {:ok, summary} -> {:ok, Map.put(summary, "tool", "ult_sessions_list")}
      {:error, _} = error -> error
    end
  end

  defp dispatch("ult_session_get", args) do
    session_id = args["session_id"] || args["sessionId"]

    if session_id in [nil, ""] do
      {:error, "ult_session_get requires a session_id"}
    else
      # ultrathink_show addresses a record by its loop key +
      # sessionId (measured on the live surface): the key is the
      # session's pending-record key, read from its own status when
      # the caller did not supply one.
      with {:ok, key} <- resolve_show_key(session_id, args["key"]),
           {:ok, summary} <-
             Ultrathink.call_tool("ultrathink_show", %{"sessionId" => session_id, "key" => key}) do
        {:ok,
         summary
         |> Map.put("tool", "ult_session_get")
         |> Map.put("session_id", session_id)}
      end
    end
  end

  defp dispatch("ult_ship_assess", _args) do
    with {:ok, status} <- dispatch("ult_status", %{}),
         {:ok, sessions} <- Ultrathink.read() do
      {:ok,
       %{
         "tool" => "ult_ship_assess",
         "derived" =>
           "host-derived from ult_status + ult_sessions_list (labelled, not the Python tool's internals)",
         "service_reachable" => true,
         "sessions" => sessions["sessions"],
         "by_status" => sessions["by_status"],
         "status_summary" => status
       }}
    end
  end

  defp dispatch("skill_read", args) do
    id = args["id"]

    if is_binary(id) and String.trim(id) != "" do
      case CosmoHost.Skills.read(id, args["correlation"] || "") do
        {:ok, %{"entry" => entry, "content" => content}} ->
          {:ok,
           %{
             "tool" => "skill_read",
             "id" => entry["id"],
             "name" => entry["name"],
             "pack" => entry["pack"],
             "path" => entry["path"],
             "sha256" => entry["sha256"],
             "bytes" => entry["bytes"],
             "content" => content,
             "sha256_verified" => CosmoHost.Skills.sha256(content) == entry["sha256"]
           }}

        {:error, _} = error ->
          error
      end
    else
      {:error,
       "skill_read requires an id (a manifest skill id, e.g. commands/audit; formerly commands/omega-audit)"}
    end
  end

  defp dispatch("forge_run", args) do
    spec = args["spec"]

    if is_map(spec) do
      case CosmoHost.Forge.Spec.validate_job(spec) do
        {:ok, job} ->
          forge_trial(job, args["files"])

        {:error, errors} ->
          {:error, "forge_run: malformed spec: " <> Enum.join(List.wrap(errors), "; ")}
      end
    else
      {:error,
       "forge_run requires a spec object (the forge job: kind, name, capability, answers_gap, category, risk_class, contract, verification_plan)"}
    end
  end

  defp dispatch("dispatch", args) do
    case CosmoHost.Dispatch.originate(args["seat"], args["task"], args["idempotency_key"]) do
      {:ok, receipt} -> {:ok, receipt}
      {:error, reason} when is_binary(reason) -> {:error, reason}
      {:error, reason} -> {:error, "dispatch: " <> SafeText.reason(reason)}
    end
  end

  # ------------------------------------------------------------------
  # The tool-pack machinery (Wave 4) — work in CosmoHost.ToolPacks

  defp dispatch("app_tools_load", args) do
    if args["approved"] == true do
      CosmoHost.ToolPacks.load(args)
    else
      {:error,
       "approval_required: app_tools_load requires approval — re-run with \"approved\" => true once the operator has approved; nothing was done"}
    end
  end

  # ------------------------------------------------------------------
  # The tool search / deferral bridge (Wave 11) — work in
  # CosmoHost.ToolSearch

  defp dispatch("tool_search", args), do: CosmoHost.ToolSearch.search(args)
  defp dispatch("tool_describe", args), do: CosmoHost.ToolSearch.describe(args)

  # An invoke-by-name surface asks first, like mcp_call: without an
  # explicit approval it refuses and invokes nothing. The target's own
  # gates then apply unchanged inside ToolSearch.call_tool/1.
  defp dispatch("tool_call", args) do
    if args["approved"] == true do
      CosmoHost.ToolSearch.call_tool(args)
    else
      {:error,
       "approval_required: tool_call requires approval — re-run with \"approved\" => true once the operator has approved; nothing was done"}
    end
  end

  # ------------------------------------------------------------------
  # The desk core (Wave 1) — work in CosmoHost.DeskCore

  defp dispatch(tool, args) when tool in @desk_core do
    if tool in @approval_required do
      dispatch_approved(tool, args)
    else
      dispatch_desk(tool, args)
    end
  end

  # The state writes (Wave 2) — work in CosmoHost.StateWrites

  defp dispatch(tool, args) when tool in @state_writes do
    if tool in @approval_required do
      dispatch_state_approved(tool, args)
    else
      dispatch_state(tool, args)
    end
  end

  # The bounded compute (Wave 3) — work in CosmoHost.BoundedCompute

  defp dispatch(tool, args) when tool in @bounded_compute do
    if tool in @approval_required do
      dispatch_compute_approved(tool, args)
    else
      dispatch_compute(tool, args)
    end
  end

  # mcp_call — work in CosmoHost.McpCall

  defp dispatch("mcp_call", args) do
    if args["approved"] == true do
      CosmoHost.McpCall.call(args)
    else
      {:error,
       "approval_required: mcp_call requires approval — re-run with \"approved\" => true once the operator has approved; nothing was done"}
    end
  end

  # A listing starts the server as a call does, so it asks too.
  defp dispatch("mcp_tools", args) do
    if args["approved"] == true do
      CosmoHost.McpCall.list(args)
    else
      {:error,
       "approval_required: mcp_tools requires approval — re-run with \"approved\" => true once the operator has approved; nothing was done"}
    end
  end

  # The A2A client — work in CosmoHost.A2a

  defp dispatch("a2a_discover", args), do: CosmoHost.A2a.discover(args)
  defp dispatch("a2a_task", args), do: CosmoHost.A2a.task(args)

  defp dispatch("a2a_send", args) do
    if args["approved"] == true do
      CosmoHost.A2a.send_message(args)
    else
      {:error,
       "approval_required: a2a_send requires approval — re-run with \"approved\" => true once the operator has approved; nothing was done"}
    end
  end

  # dap_stop — work in CosmoHost.DapStop

  defp dispatch("dap_stop", args) do
    if args["approved"] == true do
      CosmoHost.DapStop.run(args)
    else
      {:error,
       "approval_required: dap_stop requires approval — re-run with \"approved\" => true once the operator has approved; nothing was done"}
    end
  end

  # The estate tools

  defp dispatch(tool, args) when tool in @ops do
    if tool in @approval_required and args["approved"] != true do
      {:error,
       "approval_required: #{tool} requires approval — re-run with \"approved\" => true once the operator has approved; nothing was done"}
    else
      dispatch_ops(tool, args)
    end
  end

  # Skill writing and harness entries

  defp dispatch(tool, args) when tool in @authoring do
    if tool in @approval_required and args["approved"] != true do
      {:error,
       "approval_required: #{tool} requires approval — re-run with \"approved\" => true once the operator has approved; nothing was done"}
    else
      dispatch_authoring(tool, args)
    end
  end

  # The web tools — work in CosmoHost.Web

  defp dispatch("web_fetch", args), do: CosmoHost.Web.fetch(args)
  defp dispatch("web_extract", args), do: CosmoHost.Web.extract(args)
  defp dispatch("web_search", args), do: CosmoHost.Web.search(args)

  # The AgentOS tools — work in CosmoHost.AgentOs

  defp dispatch(tool, args) when tool in @agentos do
    if tool in @approval_required and args["approved"] != true do
      {:error,
       "approval_required: #{tool} requires approval — re-run with \"approved\" => true once the operator has approved; nothing was done"}
    else
      {op, fields} = Map.fetch!(@agentos_ops, tool)
      request = args |> Map.take(fields) |> Map.put("op", op)
      result = CosmoHost.AgentOs.request(request)
      CosmoHost.AgentOs.receipt(request, result, safe_correlation(args))
      result
    end
  end

  # Rivet Actors — work in CosmoHost.Actors

  defp dispatch(tool, args) when tool in @actors do
    if tool in @approval_required and args["approved"] != true do
      {:error,
       "approval_required: #{tool} requires approval — re-run with \"approved\" => true once the operator has approved; nothing was done"}
    else
      {op, fields} = Map.fetch!(@actor_ops, tool)
      request = args |> Map.take(fields) |> Map.put("op", op)
      result = CosmoHost.Actors.request(request)
      CosmoHost.Actors.receipt(request, result, safe_correlation(args))
      result
    end
  end

  # The LSP broker reads (B1) — work in CosmoHost.Lsp. None is
  # approval-required; `lsp_rename` (the one write-shaped verb)
  # is not served in B1 at all.

  defp dispatch(tool, args) when tool in @lsp_tools do
    dispatch_lsp(tool, args)
  end

  # The Personalised Books toolset (Books W3) — work in CosmoHost.Books

  defp dispatch(tool, args) when tool in @books do
    if tool in @approval_required do
      dispatch_books_approved(tool, args)
    else
      dispatch_books(tool, args)
    end
  end

  # The Storefront toolset (W3) — work in CosmoHost.Storefront

  defp dispatch(tool, args) when tool in @storefront do
    if tool in @approval_required do
      dispatch_store_approved(tool, args)
    else
      dispatch_store(tool, args)
    end
  end

  # Approval gate (the Python registry's requires_approval, in
  # this host's arg-carried form): without an explicit approval
  # the tool refuses with a structured error and does nothing.
  defp dispatch_approved(tool, args) do
    if args["approved"] == true do
      dispatch_desk(tool, args)
    else
      {:error,
       "approval_required: #{tool} requires approval — re-run with \"approved\" => true once the operator has approved; nothing was done"}
    end
  end

  defp dispatch_desk("lead_docs_search", args), do: CosmoHost.DeskCore.docs_search(args)

  defp dispatch_desk("lead_ownership_resolve", args),
    do: CosmoHost.DeskCore.ownership_resolve(args)

  defp dispatch_desk("lead_event_emit", args), do: CosmoHost.DeskCore.event_emit(args)
  defp dispatch_desk("lead_render_prompt", _args), do: CosmoHost.DeskCore.render_prompt(@tools)
  defp dispatch_desk("lead_intake_next", args), do: CosmoHost.DeskCore.intake_next(args)
  defp dispatch_desk("lead_intake_ack", args), do: CosmoHost.DeskCore.intake_ack(args)
  defp dispatch_desk("lead_graph_register", args), do: CosmoHost.DeskCore.graph_register(args)
  defp dispatch_desk("lead_graph_state", args), do: CosmoHost.DeskCore.graph_state(args)
  defp dispatch_desk("lead_bus_start", args), do: CosmoHost.DeskCore.bus_start(args)
  defp dispatch_desk("lead_bus_wait", args), do: CosmoHost.DeskCore.bus_wait(args)
  defp dispatch_desk("sys_index_query", args), do: CosmoHost.DeskCore.index_query(args)
  defp dispatch_desk("sys_events_query", args), do: CosmoHost.DeskCore.events_query(args)
  defp dispatch_desk("sys_cache", args), do: CosmoHost.DeskCore.cache(args)
  defp dispatch_desk("sys_contract_propose", args), do: CosmoHost.DeskCore.contract_propose(args)

  defp dispatch_desk("sys_design_artifact_get", args),
    do: CosmoHost.DeskCore.design_artifact_get(args)

  defp dispatch_desk("qua_receipt_approve", args), do: CosmoHost.DeskCore.receipt_approve(args)
  defp dispatch_desk("qua_contract_ack", args), do: CosmoHost.DeskCore.contract_ack(args)

  defp dispatch_desk("qua_contract_ack_status", args),
    do: CosmoHost.DeskCore.contract_ack_status(args)

  # Hermes's create/edit/patch and Omp's create/update/delete, over one store.
  defp dispatch_authoring("skill_manage", %{"action" => "create"} = args),
    do: CosmoHost.ManagedSkills.create(args)

  defp dispatch_authoring("skill_manage", %{"action" => "edit"} = args),
    do: CosmoHost.ManagedSkills.edit(args)

  defp dispatch_authoring("skill_manage", %{"action" => "patch"} = args),
    do: CosmoHost.ManagedSkills.patch(args)

  defp dispatch_authoring("skill_manage", _args),
    do: {:error, "action must be create, edit or patch"}

  defp dispatch_authoring("manage_skill", %{"action" => "create"} = args),
    do: CosmoHost.ManagedSkills.create(args)

  defp dispatch_authoring("manage_skill", %{"action" => "update"} = args),
    do: CosmoHost.ManagedSkills.edit(args)

  defp dispatch_authoring("manage_skill", %{"action" => "delete"} = args),
    do: CosmoHost.ManagedSkills.delete(args)

  defp dispatch_authoring("manage_skill", _args),
    do: {:error, "action must be create, update or delete"}

  defp dispatch_authoring("skill_view", args), do: CosmoHost.ManagedSkills.view(args)
  defp dispatch_authoring("harness_upsert", args), do: CosmoHost.HarnessState.upsert(args)
  defp dispatch_authoring("harness_get", args), do: CosmoHost.HarnessState.get(args)
  defp dispatch_authoring("harness_list", args), do: CosmoHost.HarnessState.list(args)
  defp dispatch_authoring("harness_delete", args), do: CosmoHost.HarnessState.delete(args)
  defp dispatch_authoring("harness_refine", args), do: CosmoHost.HarnessState.refine(args)
  defp dispatch_authoring("harness_rollback", args), do: CosmoHost.HarnessState.rollback(args)

  defp dispatch_ops("web_preview_check", args), do: CosmoHost.Web.preview_check(args)
  defp dispatch_ops("web_vercel_deployments", args), do: CosmoHost.Vercel.deployments(args)
  defp dispatch_ops("web_vercel_promote", args), do: CosmoHost.Vercel.promote(args)
  defp dispatch_ops("web_vercel_rollback", args), do: CosmoHost.Vercel.rollback(args)
  defp dispatch_ops("infra_railway_status", args), do: CosmoHost.Railway.status(args)
  defp dispatch_ops("infra_railway_logs", args), do: CosmoHost.Railway.logs(args)

  defp dispatch_ops("infra_railway_variable_names", args),
    do: CosmoHost.Railway.variable_names(args)

  defp dispatch_ops("infra_railway_redeploy", args), do: CosmoHost.Railway.redeploy(args)

  defp dispatch_ops("infra_tailscale_status", args),
    do: CosmoHost.EstateOps.tailscale_status(args)

  defp dispatch_ops("infra_vps_units", args), do: CosmoHost.EstateOps.vps_units(args)

  # ------------------------------------------------------------------
  # The state writes (Wave 2) — work in CosmoHost.StateWrites

  defp dispatch_state_approved(tool, args) do
    if args["approved"] == true do
      dispatch_state(tool, args)
    else
      {:error,
       "approval_required: #{tool} requires approval — re-run with \"approved\" => true once the operator has approved; nothing was done"}
    end
  end

  defp dispatch_state("cron_job_create", args), do: CosmoHost.StateWrites.cron_create(args)
  defp dispatch_state("cron_job_remove", args), do: CosmoHost.StateWrites.cron_remove(args)

  defp dispatch_state("ult_track_complete", args),
    do: CosmoHost.StateWrites.ult_track_complete(args)

  defp dispatch_state("ult_session_mark", args), do: CosmoHost.StateWrites.ult_session_mark(args)

  defp dispatch_state("substrate_graph_claim", args),
    do: CosmoHost.StateWrites.graph_claim(args)

  defp dispatch_state("substrate_graph_release", args),
    do: CosmoHost.StateWrites.graph_release(args)

  defp dispatch_state("substrate_graph_complete", args),
    do: CosmoHost.StateWrites.graph_complete(args)

  defp dispatch_state("substrate_graph_heartbeat", args),
    do: CosmoHost.StateWrites.graph_heartbeat(args)

  defp dispatch_state("infra_db_health", args), do: CosmoHost.StateWrites.db_health(args)

  # ------------------------------------------------------------------
  # The bounded compute (Wave 3) — work in CosmoHost.BoundedCompute

  defp dispatch_compute_approved(tool, args) do
    if args["approved"] == true do
      dispatch_compute(tool, args)
    else
      {:error,
       "approval_required: #{tool} requires approval — re-run with \"approved\" => true once the operator has approved; nothing was done"}
    end
  end

  defp dispatch_compute("ast_grep", args), do: CosmoHost.BoundedCompute.ast_search(args)
  defp dispatch_compute("ast_edit", args), do: CosmoHost.BoundedCompute.ast_edit(args)
  defp dispatch_compute("checkpoint", args), do: CosmoHost.BoundedCompute.checkpoint(args)

  defp dispatch_compute("substrate_solana_anchor_construct", args),
    do: CosmoHost.BoundedCompute.anchor_construct(args)

  defp dispatch_compute("substrate_solana_anchor_verify", args),
    do: CosmoHost.BoundedCompute.anchor_verify(args)

  defp dispatch_compute("mob_artifact_size_delta", args),
    do: CosmoHost.BoundedCompute.mob_artifact_delta(args)

  defp dispatch_compute("mob_lint_baseline_diff", args),
    do: CosmoHost.BoundedCompute.mob_lint_diff(args)

  defp dispatch_compute("mob_entitlements_diff", args),
    do: CosmoHost.BoundedCompute.mob_entitlements_diff(args)

  defp dispatch_compute("mob_review_risk_check", args),
    do: CosmoHost.BoundedCompute.mob_risk_check(args)

  # ------------------------------------------------------------------
  # The LSP broker reads (B1) — work in CosmoHost.Lsp

  defp dispatch_lsp("lsp_diagnostics", args), do: CosmoHost.Lsp.diagnostics(args)
  defp dispatch_lsp("sys_lsp_diagnostics", args), do: CosmoHost.Lsp.diagnostics(args)
  defp dispatch_lsp("lsp_definition", args), do: CosmoHost.Lsp.definition(args)
  defp dispatch_lsp("lsp_references", args), do: CosmoHost.Lsp.references(args)
  defp dispatch_lsp("lsp_hover", args), do: CosmoHost.Lsp.hover(args)
  defp dispatch_lsp("lsp_symbols", args), do: CosmoHost.Lsp.symbols(args)
  defp dispatch_lsp("lsp_status", args), do: CosmoHost.Lsp.status(args)
  # The Personalised Books toolset (Books W3) — work in CosmoHost.Books

  defp dispatch_books_approved(tool, args) do
    if args["approved"] == true do
      dispatch_books(tool, args)
    else
      {:error,
       "approval_required: #{tool} requires approval — re-run with \"approved\" => true once the operator has approved; nothing was done"}
    end
  end

  # The Storefront toolset (W3) — work in CosmoHost.Storefront

  defp dispatch_store_approved(tool, args) do
    if args["approved"] == true do
      dispatch_store(tool, args)
    else
      {:error,
       "approval_required: #{tool} requires approval — re-run with \"approved\" => true once the operator has approved; nothing was done"}
    end
  end

  defp dispatch_books("book_title_register", args), do: CosmoHost.Books.title_register(args)
  defp dispatch_books("book_title_get", args), do: CosmoHost.Books.title_get(args)
  defp dispatch_books("book_asset_ingest", args), do: CosmoHost.Books.asset_ingest(args)
  defp dispatch_books("book_asset_list", args), do: CosmoHost.Books.asset_list(args)
  defp dispatch_books("book_profile_list", args), do: CosmoHost.Books.profile_list(args)

  defp dispatch_books("book_render_personalised", args),
    do: CosmoHost.Books.render_personalised(args)

  defp dispatch_books("book_render_catalogue", args), do: CosmoHost.Books.render_catalogue(args)
  defp dispatch_books("book_preflight_get", args), do: CosmoHost.Books.preflight_get(args)

  defp dispatch_books("book_colouring_assemble", args),
    do: CosmoHost.Books.colouring_assemble(args)

  defp dispatch_books("book_order_intake", args), do: CosmoHost.Books.order_intake(args)
  defp dispatch_books("book_order_get", args), do: CosmoHost.Books.order_get(args)
  defp dispatch_books("book_fulfil_plan", args), do: CosmoHost.Books.fulfil_plan(args)
  defp dispatch_books("book_fulfil_submit", args), do: CosmoHost.Books.fulfil_submit(args)
  defp dispatch_books("book_catalogue_sync", args), do: CosmoHost.Books.catalogue_sync(args)
  defp dispatch_books("book_status", args), do: CosmoHost.Books.status(args)

  defp dispatch_store("store_status", args), do: CosmoHost.Storefront.Status.status(args)

  defp dispatch_store("store_candidate_add", args), do: CosmoHost.Storefront.Scope.add(args)
  defp dispatch_store("store_candidate_list", args), do: CosmoHost.Storefront.Scope.list(args)
  defp dispatch_store("store_candidate_get", args), do: CosmoHost.Storefront.Scope.get(args)

  defp dispatch_store("store_margin_evaluate", args),
    do: CosmoHost.Storefront.Margin.evaluate(args)

  defp dispatch_store("store_margin_get", args), do: CosmoHost.Storefront.Margin.get(args)

  defp dispatch_store("store_provenance_record", args),
    do: CosmoHost.Storefront.Provenance.record(args)

  defp dispatch_store("store_provenance_get", args),
    do: CosmoHost.Storefront.Provenance.get(args)

  defp dispatch_store("store_gate_check", args), do: CosmoHost.Storefront.Gates.check(args)

  defp dispatch_store("store_compliance_check", args),
    do: CosmoHost.Storefront.Compliance.check(args)

  defp dispatch_store("store_tags_set", args), do: CosmoHost.Storefront.Tags.set(args)
  defp dispatch_store("store_tags_query", args), do: CosmoHost.Storefront.Tags.query(args)

  defp dispatch_store("store_fees_estimate", args), do: CosmoHost.Storefront.Fees.estimate(args)
  defp dispatch_store("store_keepa_get", args), do: CosmoHost.Storefront.KeepaRead.get(args)

  defp dispatch_store("store_listing_draft", args), do: CosmoHost.Storefront.Listing.draft(args)

  defp dispatch_store("store_listing_validate", args),
    do: CosmoHost.Storefront.Listing.validate(args)

  defp dispatch_store("store_listing_submit", args),
    do: CosmoHost.Storefront.Listing.submit(args)

  defp dispatch_store("store_upsell_plan", args), do: CosmoHost.Storefront.Upsell.plan(args)
  defp dispatch_store("store_upsell_get", args), do: CosmoHost.Storefront.Upsell.get(args)

  # A forge trial: propose the job, and — when candidate files are
  # supplied — write and verify the candidate. The artefact stays
  # quarantined in the forge staging area: this path never calls
  # register or promote (promotion is a separate owner decision).
  defp resolve_show_key(_session_id, key) when is_binary(key) and key != "", do: {:ok, key}

  defp resolve_show_key(session_id, _no_key) do
    case Ultrathink.call_tool("ultrathink_status", %{"sessionId" => session_id}) do
      {:ok, %{"pending" => [%{"key" => key} | _]}} ->
        {:ok, key}

      {:ok, _} ->
        {:error,
         "ult_session_get: session #{session_id} has no pending loop key to show — ultrathink_show addresses pending records by key"}

      {:error, _} = error ->
        error
    end
  end

  # ------------------------------------------------------------------
  # The bounded action surface (Cosmo Tool Manipulation W3)

  defp forge_trial(job, files) do
    case CosmoHost.Forge.propose_job(job) do
      {:ok, info} ->
        forge_receipt(job, info, files)

      {:gated, info} ->
        {:ok,
         %{
           "tool" => "forge_run",
           "candidate_id" => info["graph_id"],
           "state" => "gated",
           "verification_outcome" =>
             "not run — the propose gate (#{job["risk_class"]}) awaits an owner answer before the write stage may open",
           "registry_state" => "unregistered (quarantined)",
           "promoted" => false
         }}

      {:error, :ledger_disabled} ->
        {:error,
         "forge_run: continuum ledger disabled in this environment — nothing was forged (no silent forging)"}

      {:error, errors} when is_list(errors) ->
        {:error, "forge_run: malformed spec: " <> Enum.join(errors, "; ")}

      {:error, reason} ->
        {:error, "forge_run: " <> SafeText.reason(reason)}
    end
  end

  defp forge_receipt(job, info, files) when is_map(files) and map_size(files) > 0 do
    graph_id = info["graph_id"]

    case CosmoHost.Forge.write(graph_id, files) do
      {:ok, written} ->
        case CosmoHost.Forge.verify(graph_id) do
          {:ok, outcome, report} ->
            {:ok, forge_verified_receipt(graph_id, job, written, outcome, report)}

          {:verify_failed, outcome, report} ->
            {:ok, forge_verified_receipt(graph_id, job, written, outcome, report)}

          {:error, reason} ->
            {:error, "forge_run: verify failed to run: " <> SafeText.reason(reason)}
        end

      {:error, reason} ->
        {:error, "forge_run: candidate write refused: " <> SafeText.reason(reason)}
    end
  end

  defp forge_receipt(job, info, _files) do
    {:ok,
     %{
       "tool" => "forge_run",
       "candidate_id" => info["graph_id"],
       "kind" => job["kind"],
       "name" => job["name"],
       "state" => "proposed",
       "verification_outcome" => "not run — no candidate files supplied with the spec",
       "registry_state" => "unregistered (quarantined)",
       "promoted" => false
     }}
  end

  defp forge_verified_receipt(graph_id, job, written, outcome, report) do
    %{
      "tool" => "forge_run",
      "candidate_id" => graph_id,
      "kind" => job["kind"],
      "name" => job["name"],
      "state" => "verified",
      "candidate_ref" => written["candidate_ref"],
      "verification_outcome" => report["verdict"],
      "checks" => report["checks"],
      "outcome_id" => outcome["outcome_id"],
      "registry_state" => "unregistered (quarantined in forge staging — shadow discipline)",
      "promoted" => false
    }
  end

  # ------------------------------------------------------------------
  # Deadline machinery (Leg-0 behaviour; parity P15)

  @doc """
  Run named legs (`{name, fun}`) in order under an overall deadline
  in milliseconds. Each leg that answers is recorded with its
  result; a leg that exceeds the remaining budget — or that the
  budget never reaches — is marked `unreachable`, and the read
  returns with the legs that answered. Pure enough to test with an
  injected slow leg.
  """
  def run_legs(legs, deadline_ms) do
    deadline = System.monotonic_time(:millisecond) + deadline_ms

    {results, _} =
      Enum.map_reduce(legs, deadline, fn {name, fun}, dl ->
        remaining = dl - System.monotonic_time(:millisecond)

        entry =
          if remaining <= 0 do
            %{"leg" => name, "status" => "unreachable", "reason" => "overall deadline exhausted"}
          else
            # Not linked: a crashing leg is this leg's error, never the caller's.
            task = Task.Supervisor.async_nolink(CosmoHost.Agent.TaskSupervisor, fun)

            case Task.yield(task, remaining) do
              {:ok, value} ->
                %{"leg" => name, "status" => "ok", "result" => value}

              {:exit, reason} ->
                %{"leg" => name, "status" => "error", "reason" => inspect(reason)}

              nil ->
                Task.shutdown(task, :brutal_kill)
                %{"leg" => name, "status" => "unreachable", "reason" => "deadline exceeded"}
            end
          end

        {entry, dl}
      end)

    results
  end

  defp doctor_legs do
    [
      {"ledger", fn -> ledger_leg() end},
      {"flow", fn -> %{"connected" => flow_connected?()} end},
      {"connections", fn -> %{"count" => length(Connections.status())} end},
      {"reconciler", fn -> reconciler_view() end}
    ]
  end

  defp brief_legs do
    [
      {"roster", fn -> elem(dispatch("lead_roster_status", %{}), 1) end},
      {"capacity", fn -> elem(dispatch("omega_capacity", %{}), 1) end},
      {"durable", fn -> elem(dispatch("durable_status", %{}), 1) end},
      {"cron", fn -> elem(dispatch("cron_jobs_list", %{}), 1) end}
    ]
  end

  defp ledger_leg do
    case Ledger.query("SELECT 1") do
      {:ok, _} -> %{"reachable" => true}
      {:error, reason} -> %{"reachable" => false, "error" => SafeText.reason(reason)}
    end
  end

  defp ledger_counts_view({:ok, counts}), do: counts
  defp ledger_counts_view({:error, reason}), do: %{"error" => SafeText.reason(reason)}

  defp reconciler_view do
    case Reconciler.last_report() do
      %{} = report -> %{"at" => report["at"], "all_ok" => report["all_ok"]}
      _ -> %{"all_ok" => nil, "note" => "no report yet this boot"}
    end
  catch
    :exit, _ -> %{"all_ok" => nil, "note" => "reconciler not running"}
  end

  defp flow_connected? do
    CosmoHost.Continuum.Flow.connected?()
  catch
    :exit, _ -> false
  end

  # ------------------------------------------------------------------
  # Secret scan (pure core, tested)

  @secret_patterns [
    {"private-key-header", ~r/-----BEGIN (RSA |EC |OPENSSH |DSA )?PRIVATE KEY-----/},
    {"aws-access-key-id", ~r/AKIA[0-9A-Z]{16}/},
    {"github-token", ~r/ghp_[A-Za-z0-9]{36,}/},
    {"generic-secret-assignment",
     ~r/(?i)(secret|password|passwd|api[_-]?key|auth[_-]?token)\s*[:=]\s*"[^"\s]{12,}"/}
  ]

  @doc """
  Scan text content for secret-shaped patterns. Returns
  `[{line_number, pattern_name}]` — the pattern's name only; the
  matched value is never returned (a scan that echoes secrets is a
  leak with extra steps).
  """
  def scan_content(content) do
    content
    |> String.split("\n")
    |> Enum.with_index(1)
    |> Enum.flat_map(fn {line, n} ->
      for {name, regex} <- @secret_patterns, Regex.match?(regex, line), do: {n, name}
    end)
  end

  @doc """
  Dependencies in a `cargo metadata` document that can change under a build:
  git sources without a `rev`, and `*` versions. Path crates live in this
  repository, and registry versions are held by `Cargo.lock`.
  """
  def unpinned_deps(%{"packages" => packages}) do
    for %{"name" => package, "dependencies" => dependencies} <- packages,
        %{"name" => name} = dependency <- dependencies,
        why = unpinned(dependency),
        why != nil do
      "#{package}: #{name} #{why}"
    end
  end

  # A path dependency has no source, and its version reads `*`.
  defp unpinned(%{"source" => nil}), do: nil

  defp unpinned(%{"source" => "git+" <> url}) do
    if not String.contains?(url, ["?rev=", "&rev="]), do: "is a git dependency without a rev"
  end

  defp unpinned(%{"req" => "*"}), do: "accepts any version (*)"
  defp unpinned(_dependency), do: nil

  defp source_files(dir) do
    if File.dir?(dir) do
      dir
      |> Path.join("**/*.{ex,exs,rs,sh}")
      |> Path.wildcard()
      |> Enum.filter(&File.regular?/1)
    else
      []
    end
  end

  defp crate_dir(root, crate), do: Path.join([root, "native", crate])

  defp cargo_env,
    do: [{"PATH", System.get_env("HOME") <> "/.cargo/bin:" <> (System.get_env("PATH") || "")}]

  defp cargo_test(root, crate) do
    opts = [cd: crate_dir(root, crate), env: cargo_env()]

    gate_leg("cargo", ["test", "--release"], 240, &GateFailures.cargo/1, opts)
  end

  # When the failures can be named, the summary is the closing lines
  # only, so assertion text stays out. Otherwise (a compile error, a
  # timeout) it is the short output tail.
  defp gate_leg(cmd, args, timeout_s, parse, opts) do
    # A test run opens more files than a service's default soft limit of 1024
    # allows, which fails suites that are sound.
    opts = [tail_bytes: @gate_output_bytes, open_files: :max] ++ opts

    case Exec.cmd(cmd, args, timeout_s, opts) do
      {:ok, out} ->
        gate_receipt(0, last_lines(out, 3), [])

      {:error, e} ->
        case parse.(e.output) do
          [] -> gate_receipt(e.exit, binary_slice(e.output, -400, 400), [])
          failures -> gate_receipt(e.exit, last_lines(e.output, 3), failures)
        end
    end
  end

  defp gate_receipt(exit, summary, failures) do
    %{
      "exit" => exit,
      "summary" => summary,
      "failures" => Enum.take(failures, @gate_failures_listed),
      "failure_count" => length(failures)
    }
  end

  defp crate_unpinned(root, crate) do
    dir = crate_dir(root, crate)
    args = ["metadata", "--no-deps", "--offline", "--format-version", "1"]

    lock =
      if File.exists?(Path.join(dir, "Cargo.lock")),
        do: [],
        else: ["#{crate}: Cargo.lock missing"]

    case Exec.cmd("cargo", args, 60, cd: dir, env: cargo_env()) do
      {:ok, out} -> lock ++ unpinned_deps(Jason.decode!(out))
      {:error, e} -> lock ++ ["#{crate}: cargo metadata failed (exit #{e.exit})"]
    end
  end

  defp curator_jobs do
    if Process.whereis(CosmoHost.Agent.Curator) do
      [
        %{
          "name" => "agent-curator",
          "schedule" => "weekly",
          "source" => "CosmoHost.Agent.Curator (supervised, in-host)"
        }
      ]
    else
      []
    end
  end

  # What the agent scheduler holds, without the prompts.
  defp schedule_jobs do
    case CosmoHost.Agent.Scheduler.list() do
      {:ok, schedules} ->
        for %{"state" => "active"} = schedule <- schedules do
          %{
            "name" => "agent-schedule " <> schedule["id"],
            "schedule" => cadence(schedule),
            "source" => "agent session " <> schedule["session_id"]
          }
        end

      _ ->
        []
    end
  catch
    :exit, _reason -> []
  end

  defp cadence(%{"every_seconds" => every}) when is_integer(every), do: "every #{every} s"
  defp cadence(%{"next_at" => at}), do: "once at #{at}"

  defp last_lines(out, n) do
    out
    |> String.split("\n")
    |> Enum.reject(&(String.trim(&1) == ""))
    |> Enum.take(-n)
    |> Enum.join("\n")
  end

  defp app_root do
    Application.get_env(:cosmo_host, :app_root) || File.cwd!()
  end
end
