defmodule CosmoHost.ToolCatalogue do
  @moduledoc """
  A description and argument list for the kept tools an agent bridge offers
  (`CosmoHost.KeptTools` serves them).

  The properties are exactly the keys each implementation reads. `approved` and
  `correlation` are left out: the caller adds those itself.
  """

  # {name, description, [{key, type, :req | :opt, description}]}
  @tools [
    # Desk core (CosmoHost.DeskCore)
    {"lead_docs_search",
     "Search the desk's docs folders and carried skills for a literal piece of text.",
     [
       {"query", "string", :req, "Text to look for; case is ignored."},
       {"limit", "integer", :opt, "Most results to return; default 8, at most 50."}
     ]},
    {"lead_ownership_resolve", "Look up who owns each path in ownership.yaml.",
     [{"paths", "array", :req, "Non-empty list of path strings."}]},
    {"lead_event_emit",
     "Append one event to the desk's own event file; it is stored, not forwarded anywhere.",
     [
       {"kind", "string", :req, "Event kind."},
       {"graph_id", "string", :opt, "Planning graph the event belongs to."},
       {"task_id", "string", :opt, "Task the event belongs to."},
       {"payload", "object", :opt, "Event data, at most 4 KB, with no credentials in it."}
     ]},
    {"lead_render_prompt",
     "Return the seat prompt built from the host's soul text, served tools and skills.", []},
    {"lead_intake_next",
     "Claim the oldest open work order in the desk's intake queue and return it.",
     [{"origin", "string", :opt, "Claim only an order from this origin."}]},
    {"lead_intake_ack", "Record a new status, and optional details, on one intake work order.",
     [
       {"intake_id", "string", :req, "Id of the work order."},
       {"status", "string", :req, "One of accepted, rejected, in_progress, done."},
       {"graph_id", "string", :opt, "Planning graph to link to the order."},
       {"message", "string", :opt, "Message to store on the order."},
       {"links", "array", :opt, "Links to store on the order, replacing those it has."}
     ]},
    {"lead_graph_register",
     "Store a new planning graph with its nodes open; an existing graph is returned unchanged.",
     [
       {"graph_id", "string", :req, "Id of the graph."},
       {"repo", "string", :req, "Repository the graph is for."},
       {"nodes", "array", :opt, "Objects that each have a node_id string; default none."}
     ]},
    {"lead_graph_state", "Claim, release or complete one node of a desk planning graph.",
     [
       {"graph_id", "string", :req, "Id of the graph."},
       {"node_id", "string", :req, "Id of the node."},
       {"action", "string", :req, "One of claim, release, complete."},
       {"surface", "string", :opt, "For claim: who claims the node; default lead."},
       {"lease_id", "string", :opt, "Lease from the claim; required to release or complete."},
       {"note", "string", :opt, "For complete: summary of the result."}
     ]},
    {"lead_bus_start",
     "Record one running job in the desk's job registry; it does not run anything itself.",
     [
       {"runtime", "string", :req, "Runtime the job is meant for."},
       {"goal", "string", :req, "What the job should do; no credentials."},
       {"provider", "string", :opt, "Provider name to store on the job."},
       {"idempotency_key", "string", :opt, "A job with the same key is returned, not repeated."}
     ]},
    {"lead_bus_wait", "Wait up to 30 seconds for a job in the desk's registry to finish.",
     [
       {"job_id", "string", :req, "Id of the job."},
       {"timeout_sec", "number", :opt, "Seconds to wait; default 30, at most 30."}
     ]},
    {"sys_index_query", "Run one read-only SQL query on the host's continuum ledger.",
     [
       {"sql", "string", :req, "A single SELECT, WITH, VALUES or TABLE statement."},
       {"limit", "integer", :opt, "Most rows to return; default 100, at most 500."}
     ]},
    {"sys_events_query", "Read the latest events in the desk's event file, with exact filters.",
     [
       {"kind", "string", :opt, "Only events of this kind."},
       {"surface", "string", :opt, "Only events from this surface."},
       {"session_id", "string", :opt, "Only events with this session id (or task id)."},
       {"limit", "integer", :opt, "Most events to return; default 100, at most 500."}
     ]},
    {"sys_cache", "Get, set or delete one entry in the host's expiring cache.",
     [
       {"action", "string", :req, "One of get, set, delete."},
       {"key", "string", :req, "Cache key; no credentials."},
       {"value", "string", :opt, "Required for set; any JSON value is accepted, not only text."},
       {"ttl_sec", "number", :opt, "For set: seconds until the entry expires; default 3600."}
     ]},
    {"sys_contract_propose",
     "Record a contract change proposal and return the files for an operator to commit.",
     [
       {"surface", "string", :req, "Repo-relative path of the contract."},
       {"body", "string", :req, "Proposed contract text; no credentials."},
       {"version", "string", :req, "Version of the changed contract."},
       {"summary", "string", :req, "What changes."},
       {"breaking", "boolean", :req, "Whether the change breaks consumers."},
       {"consumers_required", "array", :req, "Names of the consumers that must acknowledge."},
       {"migration_note", "string", :opt, "How consumers move to the new version."},
       {"change_id", "string", :opt, "Letters, digits, _ and - only; made up when left out."}
     ]},
    {"sys_design_artifact_get", "Read one repository file as it is at a git ref.",
     [
       {"path", "string", :req, "Repo-relative path."},
       {"ref", "string", :opt, "Branch, tag or commit; default origin/main."}
     ]},
    {"qua_receipt_approve",
     "Stamp a receipt file as approved, rewrite it, and record the approval in the ledger.",
     [
       {"receipt_path", "string", :req, "Repo-relative path of the receipt JSON file."},
       {"approver", "string", :opt, "Who approves; not the receipt's author. Default the desk."},
       {"note", "string", :opt, "Approval note; no credentials."}
     ]},
    {"qua_contract_ack", "Record that one consumer accepts or rejects a contract change.",
     [
       {"change_id", "string", :req, "Id of the contract change."},
       {"ack", "boolean", :req, "true to accept, false to reject."},
       {"note", "string", :opt, "Required to reject: the blocker, in 20 characters or more."},
       {"consumer", "string", :opt, "Consumer that answers; default the desk."}
     ]},
    {"qua_contract_ack_status", "Show which consumers have acknowledged a contract change.",
     [{"change_id", "string", :req, "Id of the contract change."}]},

    # State writes (CosmoHost.StateWrites)
    {"cron_job_create", "Schedule a prompt to be sent to an existing agent session.",
     [
       {"prompt", "string", :req, "Prompt to send; no credentials."},
       {"session", "string", :req, "Id of the agent session that gets the prompt."},
       {"kind", "string", :opt, "prompt (default) or session_heartbeat."},
       {"due_at", "number", :opt,
        "Unix seconds for a one-time run; default now. Not with interval_seconds."},
       {"interval_seconds", "number", :opt,
        "Seconds between repeats; required for session_heartbeat."}
     ]},
    {"cron_job_remove", "Delete one scheduled cron job.",
     [{"job_id", "string", :req, "Id of the job."}]},
    {"ult_track_complete",
     "Mark an Ultrathink session's tracker items finished through the Ultrathink CLI.",
     [{"state", "string", :req, "Path of the session's .json state file."}]},
    {"ult_session_mark",
     "Mark an Ultrathink session record as kicked off or synced through the Ultrathink CLI.",
     [
       {"state", "string", :req, "Path of the session's .json state file."},
       {"mark", "string", :req, "kicked-off or synced."}
     ]},
    {"substrate_graph_claim", "Claim a graph node on the Substrate server and get its lease.",
     [
       {"graph_id", "string", :req, "Id of the graph."},
       {"node_id", "string", :req, "Id of the node."},
       {"session_id", "string", :req, "Session that claims the node."},
       {"ttl_seconds", "integer", :opt, "How long the lease lasts; default set by the server."}
     ]},
    {"substrate_graph_release",
     "Give up a claim on a Substrate graph node without completing the node.",
     [
       {"graph_id", "string", :req, "Id of the graph."},
       {"node_id", "string", :req, "Id of the node."},
       {"lease_id", "string", :req, "Lease from the claim."}
     ]},
    {"substrate_graph_complete", "Mark a Substrate graph node completed and drop its claim.",
     [
       {"graph_id", "string", :req, "Id of the graph."},
       {"node_id", "string", :req, "Id of the node."},
       {"lease_id", "string", :req, "Lease from the claim."}
     ]},
    {"substrate_graph_heartbeat", "Extend the lease on a claimed Substrate graph node.",
     [
       {"graph_id", "string", :req, "Id of the graph."},
       {"node_id", "string", :req, "Id of the node."},
       {"lease_id", "string", :req, "Lease from the claim."}
     ]},
    {"infra_db_health", "Check that the host's Databend ledger and JetStream link work.", []},

    # Bounded compute (CosmoHost.BoundedCompute)
    {"ast_grep", "Find code that matches a syntax pattern, in given text or in one file.",
     [
       {"pattern", "string", :req, "Code pattern; $NAME matches one node, $$$NAME a run."},
       {"language", "string", :req, "One of python, elixir, javascript, rust."},
       {"source", "string", :opt, "Code to search; give this or path. It wins over path."},
       {"path", "string", :opt, "Repo-relative file to search; give this or source."}
     ]},
    {"ast_edit", "Return code with every match of a syntax pattern replaced; no file is written.",
     [
       {"pattern", "string", :req, "Code pattern; $NAME matches one node, $$$NAME a run."},
       {"replacement", "string", :req, "Replacement, which may use the pattern's names."},
       {"language", "string", :req, "One of python, elixir, javascript, rust."},
       {"source", "string", :opt, "Code to edit; give this or path. It wins over path."},
       {"path", "string", :opt, "Repo-relative file to read; protected paths are refused."}
     ]},
    {"checkpoint",
     "Save, compare, list or restore named file snapshots; rewind overwrites and deletes files.",
     [
       {"action", "string", :req, "One of capture, status, list, rewind."},
       {"label", "string", :opt, "Snapshot name; required for all actions but list."},
       {"paths", "array", :opt, "Repo-relative files or folders; required for capture."}
     ]},
    {"substrate_solana_anchor_construct",
     "Build an anchor payload and its SHA-256 hash; nothing is sent to Solana.",
     [
       {"content_hash", "string", :req, "64 lowercase hex characters."},
       {"timestamp", "string", :req, "Timestamp to put in the payload."},
       {"correlation_id", "string", :req, "Correlation id to put in the payload."},
       {"task_id", "string", :req, "Task id to put in the payload."},
       {"programme_id", "string", :req, "Programme id to put in the payload."}
     ]},
    {"substrate_solana_anchor_verify",
     "Recompute an anchor record's hash and say whether it matches; Solana is not contacted.",
     [
       {"record", "object", :req, "Object with a payload object and an anchor_hash string."},
       {"freshness", "string", :opt, "Where the record came from: live (default), mirror, stale."}
     ]},
    {"mob_artifact_size_delta", "Compare the sizes of two mobile app builds in the repository.",
     [
       {"before_path", "string", :req, "Repo-relative .apk, .aab or .ipa file."},
       {"after_path", "string", :req, "Repo-relative .apk, .aab or .ipa file."}
     ]},
    {"mob_lint_baseline_diff", "Compare a lint baseline file between two git refs.",
     [
       {"baseline_path", "string", :req, "Repo-relative path of the baseline file."},
       {"base_ref", "string", :req, "Older git ref."},
       {"head_ref", "string", :req, "Newer git ref."}
     ]},
    {"mob_entitlements_diff",
     "List entitlement and usage-description changes between two git refs.",
     [
       {"base_ref", "string", :req, "Older git ref."},
       {"head_ref", "string", :req, "Newer git ref."},
       {"target_dir", "string", :opt, "Repo-relative folder to look in; default ios."}
     ]},
    {"mob_review_risk_check",
     "Scan iOS lines added between two git refs for likely App Review problems.",
     [
       {"base_ref", "string", :req, "Older git ref."},
       {"head_ref", "string", :req, "Newer git ref."}
     ]},

    # Language servers (CosmoHost.Lsp)
    {"lsp_diagnostics", "Get a language server's errors and warnings for one file.",
     [
       {"path", "string", :req, "Path of the file on the host."},
       {"workspace", "string", :opt, "Project root holding the file; found when left out."}
     ]},
    {"sys_lsp_diagnostics",
     "The desk alias of lsp_diagnostics: the same diagnostics for one file.",
     [
       {"path", "string", :req, "Path of the file on the host."},
       {"workspace", "string", :opt, "Project root holding the file; found when left out."}
     ]},
    {"lsp_definition", "Find where the symbol at a position is defined.",
     [
       {"path", "string", :req, "Path of the file on the host."},
       {"line", "integer", :opt, "Line, counted from 0; default 0."},
       {"character", "integer", :opt, "Column, counted from 0; default 0."},
       {"workspace", "string", :opt, "Project root holding the file; found when left out."}
     ]},
    {"lsp_references", "Find every use of the symbol at a position, its declaration included.",
     [
       {"path", "string", :req, "Path of the file on the host."},
       {"line", "integer", :opt, "Line, counted from 0; default 0."},
       {"character", "integer", :opt, "Column, counted from 0; default 0."},
       {"workspace", "string", :opt, "Project root holding the file; found when left out."}
     ]},
    {"lsp_hover", "Get the type and documentation of the symbol at a position.",
     [
       {"path", "string", :req, "Path of the file on the host."},
       {"line", "integer", :opt, "Line, counted from 0; default 0."},
       {"character", "integer", :opt, "Column, counted from 0; default 0."},
       {"workspace", "string", :opt, "Project root holding the file; found when left out."}
     ]},
    {"lsp_symbols", "List the symbols that one file defines.",
     [
       {"path", "string", :req, "Path of the file on the host."},
       {"workspace", "string", :opt, "Project root holding the file; found when left out."}
     ]},
    {"lsp_status", "List the known language servers and their running sessions.", []},

    # Personalised books (CosmoHost.Books)
    {"book_title_register",
     "Check a story source and save it as a new book title or a new version of one.",
     [
       {"title_id", "string", :req, "Id of the title."},
       {"story_source", "object", :req,
        "The story: format_class, age_band, page_target, pages and the format's own fields."},
       {"catalogue_sku", "string", :opt, "SKU; default from title_id. It cannot change later."}
     ]},
    {"book_title_get", "Read one book title and its renders, or list all titles.",
     [{"title_id", "string", :opt, "Id of the title; leave out to list all."}]},
    {"book_asset_ingest", "Record an illustration for a title, with its origin and rights.",
     [
       {"title_id", "string", :req, "Id of a registered title."},
       {"kind", "string", :req, "One of character_sheet, scene, avatar_layer, line_art, cover."},
       {"origin", "string", :req, "One of commissioned, licensed, ai_generated, ai_assisted."},
       {"rights_basis", "string", :req, "Why the art may be used, such as its licence."},
       {"asset_id", "string", :opt, "Id for the asset; made up when left out."},
       {"qa_state", "string", :opt, "Default pending; colouring books need passed."},
       {"file_ref", "string", :opt, "Reference to the art file."},
       {"supersedes_id", "string", :opt, "Id of the asset that this one replaces."}
     ]},
    {"book_asset_list", "List recorded book assets.",
     [
       {"title_id", "string", :opt, "Only assets of this title."},
       {"kind", "string", :opt, "Only assets of this kind."}
     ]},
    {"book_profile_list", "List the print profiles that books can be made with.", []},
    {"book_render_personalised",
     "Make and save a print PDF of a title personalised for one child, and check it.",
     [
       {"title_id", "string", :req, "Id of a registered title."},
       {"personalisation", "object", :req,
        "child_name (required, 1-24 characters), and dedication, avatar_variant, age."},
       {"profile_id", "string", :opt, "Print profile; default bookvault_au_pb_85x85."}
     ]},
    {"book_render_catalogue",
     "Make and save a title's catalogue PDF with a KDP pack; nothing is uploaded.",
     [
       {"title_id", "string", :req, "Id of a registered title."},
       {"profile_id", "string", :opt, "Print profile; default kdp_premium_85x85."},
       {"metadata", "object", :opt,
        "Listing text to screen, such as title, keywords, description and age_band."}
     ]},
    {"book_preflight_get", "Read the print check result of one render.",
     [{"render_id", "string", :req, "Id of the render."}]},
    {"book_colouring_assemble",
     "Build and check a colouring book PDF from a saved design set, or save a new set first.",
     [
       {"set_id", "string", :opt, "Id of the set; required to build one already saved."},
       {"title_id", "string", :opt, "For a new set: title whose line art it uses."},
       {"title", "string", :opt, "For a new set: text of the title page."},
       {"designs", "array", :opt, "For a new set: line_art asset ids in page order."},
       {"niche", "object", :opt,
        "For a new set: theme, age_band and difficulty, and line (kids or adults)."}
     ]},
    {"book_order_intake", "Save a personalised book order and render its book.",
     [
       {"title_id", "string", :req, "Id of a registered title."},
       {"personalisation", "object", :req,
        "child_name (required, 1-24 characters), and dedication, avatar_variant, age."},
       {"profile_id", "string", :opt, "Print profile; default bookvault_au_pb_85x85."},
       {"channel", "string", :opt, "Where the order came from; default own_checkout."}
     ]},
    {"book_order_get", "Read one book order, or list all orders without personal details.",
     [{"order_id", "string", :opt, "Id of the order; leave out to list all."}]},
    {"book_fulfil_plan",
     "Save a print-partner plan on an order whose render passed; nothing is sent.",
     [
       {"order_id", "string", :req, "Id of the order."},
       {"partner", "string", :opt, "Print partner; default bookvault."}
     ]},
    {"book_fulfil_submit",
     "Submit a planned order to the print partner; this build always refuses and sends nothing.",
     [{"order_id", "string", :req, "Id of the order."}]},
    {"book_catalogue_sync",
     "Pass a title to the storefront tools, or save that as pending while they cannot take it.",
     [{"title_id", "string", :req, "Id of a registered title."}]},
    {"book_status", "Show the books toolset's mode, profiles, open gates and store state.", []},

    # Storefront (CosmoHost.Storefront)
    {"store_candidate_add", "Save a product to consider reselling, as a new candidate.",
     [
       {"source_lane", "string", :req, "One of alibaba, 1688, amazon_us, wholesale_sheet."},
       {"source_ref", "string", :req, "Reference to the product at its source."},
       {"title_claim", "string", :req, "Product title as the source gives it."},
       {"asin", "string", :opt, "Matching Amazon ASIN."},
       {"upc_ean", "string", :opt, "UPC or EAN barcode."},
       {"brand", "string", :opt, "Brand name."},
       {"category", "string", :opt, "Product category."},
       {"classes", "array", :opt, "Safety-standard classes that apply, such as cosmetics."},
       {"moq", "object", :opt,
        "Integers base_moq, per_variant_moq, colours, sizes; optional unit_price_cents."},
       {"demand_signal", "number", :opt, "Demand score; averaged with gap_signal."},
       {"gap_signal", "number", :opt, "Market gap score; averaged with demand_signal."},
       {"supplier_verification", "string", :opt,
        "What is known of the supplier; stored as given, so an object works too."},
       {"weight_kg", "number", :opt, "Weight of one unit in kilograms."},
       {"dims_cm", "array", :opt, "Three whole numbers: size of one unit in centimetres."},
       {"actor", "string", :opt, "Who adds it; default storefront."}
     ]},
    {"store_candidate_list", "List saved product candidates.",
     [
       {"stage", "string", :opt, "Only this stage, such as scoped, gated, held or landed."},
       {"source_lane", "string", :opt, "Only this source lane."},
       {"limit", "integer", :opt, "Most candidates to return; default 50."}
     ]},
    {"store_candidate_get", "Read one candidate with its phase and latest margin result.",
     [{"candidate_id", "string", :req, "Id of the candidate."}]},
    {"store_margin_evaluate",
     "Work out a candidate's profit, save the result, and land, hold or gate the candidate.",
     [
       {"candidate_id", "string", :req, "Id of the candidate."},
       {"params", "object", :req,
        "Margin inputs: units, goods, fx, freight_quote, duty, border, payment_fee_bp, " <>
          "agent_commission_bp, insurance_bp, qc_total_cents, gst_registered; optional sell."},
       {"repropose", "boolean", :opt, "Must be true to evaluate a held candidate again."}
     ]},
    {"store_margin_get", "Read one saved margin evaluation.",
     [{"evaluation_id", "string", :req, "Id of the evaluation."}]},
    {"store_provenance_record",
     "Save facts about a genuine supply document for a stock lot and work out its tier.",
     [
       {"asin", "string", :req, "Amazon ASIN of the stock."},
       {"lot_ref", "string", :req, "Reference to the stock lot."},
       {"doc_kind", "string", :req, "Such as invoice, receipt, packing_slip, quote or none."},
       {"supplier_identity_visible", "boolean", :opt, "Whether it shows the supplier."},
       {"buyer_name_exact_match", "boolean", :opt, "Whether the buyer name matches exactly."},
       {"dated", "boolean", :opt, "Whether the document has a date."},
       {"product_identifiable", "boolean", :opt, "Whether it identifies the product."},
       {"pricing_only_redaction", "boolean", :opt, "Whether at most prices are hidden."},
       {"units_on_doc", "integer", :opt, "Units on the document; default 0."},
       {"units_needed", "integer", :opt, "Units that need cover; default 0."},
       {"supplier_name", "string", :opt, "Name of the supplier."},
       {"doc_date", "string", :opt, "Date of the document as YYYY-MM-DD."},
       {"file_ref", "string", :opt, "Reference to the document file."},
       {"verified_by", "string", :opt, "Who checked the document; default the actor."},
       {"supersedes_id", "string", :opt, "Id of the record that this one replaces."},
       {"actor", "string", :opt, "Who records it; default storefront."}
     ]},
    {"store_provenance_get", "Read an ASIN's supply documents by lot and its appeal readiness.",
     [
       {"asin", "string", :req, "Amazon ASIN."},
       {"units_needed", "integer", :opt, "Units to cover; default from the record."}
     ]},
    {"store_gate_check",
     "Save the result of a selling-restriction check, made by a person or through SP-API.",
     [
       {"subject", "string", :req, "The ASIN, brand or category that was checked."},
       {"gate_kind", "string", :req, "One of category, brand, asin."},
       {"state", "string", :opt,
        "approved, required, closed_to_applications or unknown; required unless via is spapi."},
       {"via", "string", :opt, "spapi asks Amazon for the state, if SP-API is configured."},
       {"account_ref", "string", :opt, "Seller account; default amazon.com.au-seller."},
       {"config", "object", :opt, "Gate settings that replace the defaults for this check."},
       {"config_source", "string", :opt, "Where config came from; required with config."},
       {"checker", "string", :opt, "Who checked; default the actor."},
       {"actor", "string", :opt, "Used when checker is left out; default storefront."}
     ]},
    {"store_compliance_check",
     "Save safety checklist results for a candidate and give a verdict; a failure holds it.",
     [
       {"candidate_id", "string", :req, "Id of the candidate."},
       {"classes", "array", :opt, "Checklist classes to add to the candidate's own."},
       {"items", "array", :opt,
        "Objects with class, item, result (pass or fail), evidence_ref, standard_ref."},
       {"checker", "string", :opt, "Who checked; default the actor."},
       {"actor", "string", :opt, "Used when checker is left out; default storefront."}
     ]},
    {"store_listing_draft",
     "Save an Amazon listing draft for a landed candidate; nothing is sent to Amazon.",
     [
       {"candidate_id", "string", :req, "Id of a landed candidate."},
       {"kind", "string", :req,
        "One of offer_existing, new_asin, variation_child, bundle_virtual."},
       {"asin", "string", :opt, "If given, must equal the candidate's ASIN."},
       {"sku", "string", :opt, "Seller SKU."},
       {"title", "string", :opt, "Listing title."},
       {"bullets", "array", :opt, "Bullet point strings."},
       {"price_cents", "integer", :opt, "Price in AUD cents."},
       {"components", "array", :opt, "Components of a bundle."},
       {"theme", "string", :opt, "Variation theme, such as size or colour."},
       {"image_brief", "object", :opt,
        "For bundles: booleans shows_all_components and shows_only_components."},
       {"parallel_import", "boolean", :opt, "Whether the stock is a parallel import."},
       {"brand_registry", "boolean", :opt, "Whether the brand is the seller's own, registered."},
       {"condition_assertion", "string", :opt,
        "Condition; New is checked against the next keys."},
       {"condition_source_kind", "string", :opt, "For New this must be factory_new."},
       {"condition_opened", "boolean", :opt, "Whether the stock was opened; default false."},
       {"condition_damaged", "boolean", :opt, "Whether the stock is damaged; default false."},
       {"actor", "string", :opt, "Who drafts it; default storefront."}
     ]},
    {"store_listing_validate",
     "Check a listing draft, save the verdict, and hold the draft if its ASIN is not cleared.",
     [
       {"listing_id", "string", :req, "Id of the listing."},
       {"theme", "string", :opt, "Variation theme; default the draft's."},
       {"category", "string", :opt, "Category; default the candidate's."},
       {"weight_grams", "integer", :opt, "Unit weight; needed for the fee check."},
       {"size_tier", "string", :opt, "FBA size tier; needed for the fee check."},
       {"actor", "string", :opt, "Who validates it; default storefront."}
     ]},
    {"store_listing_submit",
     "Submit a validated listing to Amazon through SP-API; refused in paper mode.",
     [
       {"listing_id", "string", :req, "Id of the listing."},
       {"actor", "string", :opt, "Who submits it; default storefront."}
     ]},
    {"store_tags_set",
     "Put a tag from the fixed vocabulary on a listing or other subject, or remove it.",
     [
       {"subject", "string", :req, "Id of what is tagged, such as a listing id."},
       {"facet", "string", :req,
        "One of replenishment, bundle_role, family, offer, risk, channel."},
       {"tag", "string", :req, "A tag of that facet, such as replenishable or fba."},
       {"remove", "boolean", :opt, "true removes the tag; default false."},
       {"evidence_ref", "string", :opt, "Reference to evidence for the tag."},
       {"actor", "string", :opt, "Who sets it; default storefront."}
     ]},
    {"store_tags_query", "Find tagged subjects by tags written as facet:tag.",
     [
       {"all", "array", :opt, "Subjects must have all of these."},
       {"any", "array", :opt, "Subjects must have at least one of these."},
       {"none", "array", :opt, "Subjects must have none of these."}
     ]},
    {"store_upsell_plan",
     "Forecast and save ranked upsell plans for a listing; none is applied on Amazon.",
     [
       {"listing_id", "string", :req, "Id of the listing."},
       {"retention_curve", "array", :opt,
        "Expected subscription orders per cycle, whole numbers; Subscribe & Save needs it."},
       {"items_in_delivery", "integer", :opt, "Items per subscription delivery; default 1."},
       {"in_stock_rate_bp", "integer", :opt, "In-stock rate in basis points; stored only."},
       {"sessions", "integer", :opt, "Page visits; the A+ content plan needs it."},
       {"conversion_bp", "integer", :opt, "Conversion in basis points; A+ content needs it."},
       {"lift_bp", "integer", :opt, "Expected A+ content lift, 300 to 1000 basis points."},
       {"bundle_discount_bp", "integer", :opt, "Bundle discount; default 200 basis points."},
       {"bundle_referral_bp", "integer", :opt, "Bundle referral fee; default 1300 basis points."},
       {"attach_share_bp", "integer", :opt, "Bundle attach share; a bundle plan needs it."},
       {"cannibalised_share_bp", "integer", :opt,
        "Share of bundle sales that replace single sales; a bundle plan needs it."},
       {"bundle_buyers", "integer", :opt, "Expected bundle buyers; a bundle plan needs it."},
       {"coupon_fee_fixed_cents", "integer", :opt, "Fixed coupon fee; a coupon plan needs it."},
       {"coupon_fee_bp", "integer", :opt, "Coupon fee share; a coupon plan needs it."},
       {"coupon_attributed_sales_cents", "integer", :opt,
        "Sales expected from the coupon; a coupon plan needs it."},
       {"coupon_attributed_orders", "integer", :opt,
        "Orders expected from the coupon; a coupon plan needs it."},
       {"coupon_discount_bp", "integer", :opt, "Coupon discount; a coupon plan needs it."},
       {"planned_vehicles", "array", :opt,
        "Other promotions that would overlap: objects with kind and discount_bp."},
       {"actor", "string", :opt, "Who plans it; default storefront."}
     ]},
    {"store_upsell_get", "Read one saved upsell plan.",
     [{"plan_id", "string", :req, "Id of the plan."}]},
    {"store_keepa_get",
     "Read an ASIN's sales history from the cache, or from Keepa when the cache is old.",
     [
       {"asin", "string", :req, "Amazon ASIN."},
       {"marketplace", "string", :opt, "Default amazon.com.au."},
       {"candidate_id", "string", :opt, "Candidate to save the history summary on."}
     ]},
    {"store_fees_estimate",
     "Estimate Amazon referral and FBA fees, from SP-API if configured or else a fee table.",
     [
       {"category", "string", :req, "Fee category, such as home_and_kitchen."},
       {"price_cents", "integer", :req, "Price in AUD cents."},
       {"weight_grams", "integer", :req, "Unit weight in grams."},
       {"size_tier", "string", :req, "FBA size tier, such as standard_parcel or parcel."},
       {"delivery_cents", "integer", :opt, "Delivery charge, for the table; default 0."},
       {"asin", "string", :opt, "Amazon ASIN, for the SP-API estimate."}
     ]},
    {"store_status", "Show the storefront toolset's mode, credentials present and counts.", []},

    # Processes (CosmoHost.McpCall, CosmoHost.DapStop)
    {"mcp_tools", "Start an MCP server that the operator configured and list its tools.",
     [
       {"server", "string", :req, "Configured server name."},
       {"timeout_ms", "integer", :opt, "Most time to wait, at most 120000."}
     ]},
    {"a2a_discover", "List the configured A2A peers, or read one peer's agent card.",
     [{"agent", "string", :opt, "Configured peer name; leave out to list peers."}]},
    {"a2a_send", "Send a text message to a configured A2A peer agent and get its answer.",
     [
       {"agent", "string", :req, "Configured peer name."},
       {"message", "string", :req, "The text to send; the peer receives it."},
       {"context_id", "string", :opt, "Continue this conversation."},
       {"task_id", "string", :opt, "Continue this task."}
     ]},
    {"a2a_task", "Read the state of a task held by a configured A2A peer.",
     [
       {"agent", "string", :req, "Configured peer name."},
       {"task_id", "string", :req, "Id the peer gave the task."}
     ]},
    {"mcp_call", "Start an MCP server that the operator configured and call one of its tools.",
     [
       {"server", "string", :req, "Name of the configured server."},
       {"tool", "string", :req, "Name of the server's tool."},
       {"arguments", "object", :opt, "Arguments for that tool; default none."},
       {"timeout_ms", "integer", :opt, "Default 30000, at most 120000."}
     ]},
    {"dap_stop",
     "Run a workspace program under a debug adapter to one breakpoint and return the stack.",
     [
       {"adapter", "string", :req, "Name of the configured debug adapter."},
       {"program", "string", :req, "Workspace-relative path of the program."},
       {"line", "integer", :req, "Breakpoint line, counted from 1."},
       {"file", "string", :opt, "Workspace-relative file of the breakpoint; default program."},
       {"args", "array", :opt, "Argument strings for the program."},
       {"timeout_ms", "integer", :opt, "Default 30000, at most 120000."}
     ]},

    # Tool search / deferral bridge (CosmoHost.ToolSearch)
    {"tool_search",
     "Search the kept tool catalogue by capability: BM25 ranking over tool names, descriptions and parameter text. Returns names and one-line descriptions only.",
     [
       {"query", "string", :req, "Capability to look for, in plain words."},
       {"limit", "integer", :opt, "Most matches to return; default 5, at most 20."}
     ]},
    {"tool_describe",
     "Return one tool's full catalogue entry: description, argument properties and required keys, and whether it needs approval, is a sensitive read, and is currently served.",
     [{"name", "string", :req, "Name of the tool to describe."}]},
    {"tool_call",
     "Invoke one served tool by name through the kept surface; the target's own gates apply unchanged, so an approval-required target still needs its own approval in its arguments.",
     [
       {"name", "string", :req, "Name of the served tool to invoke."},
       {"arguments", "object", :opt, "Arguments for that tool; default none."}
     ]},

    # Agent session registry (CosmoHost.Agent.SessionRegistry, A-01 + A-08)
    {"agent_sessions_list",
     "List the host's own agent sessions by unique ID, live and journalled, with the session tree: parents, fork points and children.",
     []},
    {"agent_session_get",
     "Read one agent session's registry record by ID, with its journal facts and place in the tree.",
     [{"session_id", "string", :req, "Id of the session to read."}]},
    {"agent_session_resume",
     "Resume one agent session by ID: a stopped session is started again from its journal; a halted one is released. Approval-required.",
     [{"session_id", "string", :req, "Id of the session to resume."}]},
    {"agent_session_fork",
     "Fork an agent session at a journal branch point: open a child session whose parent is the named session, with the fork point recorded. Approval-required.",
     [
       {"parent_session_id", "string", :req, "Id of the parent session to fork."},
       {"fork_seq", "integer", :opt,
        "Journal seq of the branch point; default the parent's last seq."},
       {"title", "string", :opt, "Title for the child session."}
     ]},

    # Tool packs (CosmoHost.ToolPacks)
    {"app_tools_load",
     "Load or unload an application tool pack for one ticket. At most 20 pack tools live at once, at most 5 per pack; a pack whose backend is dead is refused.",
     [
       {"app", "string", :req, "Name of the pack to load or unload."},
       {"task_id", "string", :req, "Ticket the pack is mounted for."},
       {"unload", "boolean", :opt, "Unload the pack instead of loading it."}
     ]},

    # Estate (CosmoHost.Web, Vercel, Railway, EstateOps)
    {"web_preview_check",
     "Fetch one public address without following redirects and report status, time and hash.",
     [
       {"url", "string", :req, "Address to fetch."},
       {"expect_status", "integer", :opt, "HTTP status that counts as ok; default 200."}
     ]},
    {"web_vercel_deployments", "List a Vercel project's deployments, or read one of them.",
     [
       {"project", "string", :req, "Name or id of a configured project."},
       {"deployment_id", "string", :opt, "Read only this deployment."},
       {"limit", "integer", :opt, "Most to list, 1 to 100; default 10."}
     ]},
    {"infra_railway_status", "Show the services and latest deployments of Railway projects.",
     [{"project", "string", :opt, "Name of a configured project; default all."}]},
    {"infra_railway_logs", "Read recent log lines of a Railway service.",
     [
       {"project", "string", :req, "Name of a configured project."},
       {"service", "string", :req, "Name of the service."},
       {"lines", "integer", :opt, "Lines to read, 1 to 500; default 100."},
       {"deployment_id", "string", :opt, "Deployment of that service; default the latest."}
     ]},
    {"infra_railway_variable_names",
     "List the names of a Railway service's variables, never their values.",
     [
       {"project", "string", :req, "Name of a configured project."},
       {"service", "string", :req, "Name of the service."}
     ]},
    {"infra_tailscale_status", "Show this machine's tailnet peers and its forwarder ports.", []},
    {"infra_vps_units", "Show the state and restart count of systemd units on this machine.",
     [{"units", "array", :opt, "Unit names, at most 50; default the configured units."}]},
    {"web_vercel_promote", "Make a Vercel deployment the project's live production version.",
     [
       {"project", "string", :req, "Name or id of a configured project."},
       {"deployment_id", "string", :req, "Deployment to promote."}
     ]},
    {"web_vercel_rollback", "Point a Vercel project's production back at an older deployment.",
     [
       {"project", "string", :req, "Name or id of a configured project."},
       {"deployment_id", "string", :req, "Deployment to go back to."}
     ]},
    {"infra_railway_redeploy", "Redeploy a Railway service in its production environment.",
     [
       {"project", "string", :req, "Name of a configured project."},
       {"service", "string", :req, "Name of the service."},
       {"prior_deployment_id", "string", :req,
        "Current deployment's id; only returned, so it can be restored."}
     ]}
  ]

  @entries Map.new(@tools, fn {name, description, args} ->
             properties =
               Map.new(args, fn {key, type, _need, text} ->
                 {key, %{"type" => type, "description" => text}}
               end)

             required = for {key, _type, :req, _text} <- args, do: key
             {name, %{description: description, properties: properties, required: required}}
           end)

  @names @entries |> Map.keys() |> Enum.sort()

  @doc "The description, properties and required keys of `name`, or nil."
  @spec entry(String.t()) ::
          %{
            description: String.t(),
            properties: %{String.t() => map()},
            required: [String.t()]
          }
          | nil
  def entry(name), do: Map.get(@entries, name)

  @doc "Every described tool name, sorted."
  @spec names() :: [String.t()]
  def names, do: @names
end
