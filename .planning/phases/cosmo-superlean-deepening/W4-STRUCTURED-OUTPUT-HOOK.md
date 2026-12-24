# W4 — Structured-output hook + xmerl root fix

- **Programme:** cosmo-superlean-deepening, Wave 4
- **Design:** `w1/design.md` §2 W4 + decision D4 (Option A); census `w1/skills-hook-census.md` §2–§3
- **Base:** main `4fd7e876` (cosmo-sota-cleanup COMPLETE, confirmed from its state file before starting)
- **Sequencing:** opened before cosmo-true-form W2 PR1 (module rename) per the sibling treaty — small, surgical diff. While this PR was in CI, PR1 landed (PR #221, main `8310f074`: `OmegaHost.*` → `CosmoHost.*`, `OmegaHostWeb.*` → `CosmoHostWeb.*`; the OTP app stays `:omega_host` until their PR3). Per the treaty's rebase clause this branch was rebased onto the renamed tree and its added code switched to the `CosmoHost.*` names; the diff remains the same W4 change, no renames of its own.

## 0. Live-surface proof of the defect (independent reproduction)

The plane-tracking-system W4 finisher's live Cosmo-upgrade tests (2026-12-24 ~15:23 AEDT, receipt `~/workspace/programmes/plane-tracking-system/receipts/w4/run-004-finisher.md`, §"Cosmo upgrade tests") reproduced this wave's defect **live through the served surface**, against production serving the pre-fix code: a `dispatch` call whose task text carried em dashes crashed the connector endpoint — HTML "unhandled exit at POST /connector/tools/run" — the non-ASCII `canonicalize/1` crash the census pinned; the ASCII retry of the same call succeeded (work order `dsp-076e3a6a5ea4` originated, QUEUED, ledger + JetStream events recorded), and `skill_read` passed. That is the defect §1 removes, proven on the live surface by an independent programme. The conformance suite now carries the same shape as a regression: `connector_controller_test.exs` posts a dispatch with em-dash task text through `POST /connector/tools/run` and asserts an enveloped JSON answer (422, ledger-disabled in the test env), never the crash page; `structured_output_test.exs` carries the em-dash dispatch case through `KeptTools.run/2`, and `dispatch_test.exs` carries it through `structure_prompt` + the canonical hash.

## 1. The xmerl root fix (first, standalone)

Root cause (census §2.4, reproduced at census time): all three `:xmerl_scan.string/2` sites in `omega_host/lib/omega_host/dispatch.ex` fed `String.to_charlist/1` Unicode codepoints to a scanner that rejects every codepoint > 127 with a fatal `wfc_Legal_Character` **exit** — and `rescue` does not catch exits, so the two `rescue`-wrapped sites crashed too, and `canonicalize/1` (unguarded, on the unconditional dispatch hot path via `canonical_prompt_hash/1`) crashed the dispatch task on any non-ASCII task text — including the host's own self-generated U+2026 (`first_line/2` truncation ellipsis).

Fix, at the root — one safe door, `xmerl_scan_safe/1` in `CosmoHost.Dispatch`:

- the document is fed to the scanner as **UTF-8 bytes** (`:binary.bin_to_list/1`) under an XML encoding declaration (`<?xml version="1.0" encoding="UTF-8"?>`, prepended only when the document does not already carry one), so xmerl decodes UTF-8 itself;
- the call is wrapped in `try/catch :exit` (+ `rescue` for completeness) and degrades to `{:error, reason}` — no xmerl failure can terminate a caller again;
- all three sites route through it: `canonicalize/1`, `parse_back_raw/1`, `parse_ok/1`. `canonicalize/1` and `canonical_prompt_hash/1` keep the pre-W4 bare contract (bare binary, raising `ArgumentError` on failure); the tuple forms are `canonicalize_result/1` and `canonical_prompt_hash_result/1`, returning `{:ok, _} | {:error, _}`. `persist_and_publish/3` takes `{:ok, hash} <- canonical_prompt_hash_result(...)` in its `with`, so an un-canonicalisable prompt becomes a clean `{:error, "dispatch: …"}` refusal. The provider-pinned C14N hash for the ASCII reference vector is unchanged (`30c44fe7…`, now asserted as `{:ok, hash}` via `canonical_prompt_hash_result/1`).

Test vectors added (`test/dispatch_test.exs`, all passing) — the suite previously pinned ASCII only:

- em dash U+2014 + right single quote U+2019 + é U+00E9 in task text: `structure_prompt` → `{:ok, xml}`, canonical hash `{:ok, 64-hex}`, deterministic;
- non-ASCII title in meta (`l’étape — café`): structures + hashes;
- the self-generated case: a pure-ASCII task whose >200-char first line is truncated by `first_line/2`, injecting U+2026 into `<intent truncated="true">` — structures + hashes;
- `canonicalize/1` renders `café — …`; `canonicalize_result/1` returns `{:error, _}` (no exit) on malformed XML; `canonical_prompt_hash_result/1` likewise;
- `xml_event_envelope/6` renders a non-ASCII payload (`café — l’étape …`) verbatim.

## 2. The hook (D4, Option A) — envelope inside `KeptTools.run/2`

`KeptTools.run/2` (`CosmoHost.KeptTools`) is the single choke point all 17 served tools flow through (`run/2 → dispatch/2`). After telemetry, every served outcome is wrapped:

- success: `{:ok, %{"tool" => tool, "ok" => true, "result" => result, "xml" => xml}}`
- served error: `{:error, %{"tool" => tool, "ok" => false, "error" => reason, "xml" => xml}}`

The result is first walked into JSON shape (`jsonable/1`: string keys, atoms stringified, tuples listed — the controllers' old presentation rule, moved to the choke point), so the JSON body and its XML twin are rendered from exactly the same value. The XML twin is rendered by the **existing** `CosmoHost.Dispatch.xml_event_envelope/6` — via the new thin `Dispatch.xml_tool_envelope/2` (envelope coordinates: random `dispatch_id="tool-<16 lowercase hex>"` per invocation, class = tool name, author `omega-host`, node-monotonic `System.unique_integer([:positive, :monotonic])` seq) — so the tool-output envelope and the dispatch-event envelope are literally one format: an `<event>` document of typed `<field>` elements. If a full payload ever contains a value XML 1.0 cannot represent, the envelope still ships with a minimal renderable payload naming the failure — output never escapes unshaped and the call never crashes (fallback covered by construction; no served tool needed it in the conformance run).

Promoted forged tools (the `run/2` fall-through clause) are enveloped through the same path. Refusals of names **outside** the served surface (unknown / archived / shadow forged) keep the plain `{:error, binary}` refusal contract — they are not tool outputs, and the existing refusal tests pin that shape.

Controllers: both HTTP surfaces already funnelled through `KeptTools.run/2`; their duplicated unshaped responders no longer re-wrap tool results. `ConnectorController.run_tool/2` and `HarnessController.run_tool/2` now render the envelope itself as the response body (`present/1` only walks it into JSON), with enveloped errors at HTTP 422 and plain refusals keeping `%{ok: false, error: …}`. (Note: the brief described a `%{content: [%{type: "text", …}]}` responder in HarnessController; no such code exists on current main — the duplication present was the `present/1` responder pair the census §2.2 recorded, and that is what was folded.) The Muse-side connector helper parses the HTTP `result` field today; it now receives the envelope there, with the tool's own result nested under `result` — additive, as the census §3.2 flagged.

## 3. Conformance proof

New `test/structured_output_test.exs` (4 tests, all passing):

- **All 17 served tools** are invoked through `KeptTools.run/2` with benign args; every outcome must be an envelope: `tool` matches, `ok` is boolean, success carries a `result` map, errors carry an `error` string, `xml` is an `<event class="<tool>" dispatch_id="tool-<16 lowercase hex>" …>` document with a monotonic seq, and `Jason.encode!(envelope)` does not raise. `qua_gates_run` runs against a throwaway fixture Mix + Cargo project (via the `:app_root` override) so the contract run executes its real legs without recursively running this suite.
- **Non-ASCII payload:** `skill_read` of `roster/prime` (carried content contains U+2014) — envelope carries the content and its XML twin contains `—`; nothing crashes, nothing escapes unshaped.
- **Symmetric error shape:** `dispatch` with a non-ASCII task in the ledger-disabled test env returns the enveloped error.
- Refusals outside the served surface keep the plain contract (pinned so the boundary is explicit, not accidental).

Updated for the envelope contract: `kept_tools_test.exs` (2 tests read `result` sub-key), `bounded_surface_test.exs` (skill_read via envelope; served-tool error assertions read `envelope["error"]`), `dispatch_test.exs` (hash tuple form). No tool was exempted: **nothing is left unshaped** — all 17 served tools, success and error, pass through the envelope; the only unenveloped returns are refusals of non-served names, by the boundary above.

## 4. Verification receipts (Texas worktree, OTP 29 / Elixir 1.20.5)

- `mix test test/dispatch_test.exs test/kept_tools_test.exs test/bounded_surface_test.exs` → 30 passed
- `mix test test/structured_output_test.exs test/omega_host_web/controllers/connector_controller_test.exs` → 9 passed
- `mix test` (full suite) → **348 passed, 0 failures**
- `cargo test --release` (native crate) → 1 passed
- `mix format` applied to all touched files
- Production was **not** relaunched and the main checkout was not touched (W7 owns the relaunch); all work happened in worktree `.wt/w4-output-hook` on branch `w4/structured-output-hook`.

## Addendum — landing (2026-12-24)

- While the PR was in CI, cosmo-true-form W2 PR1–PR3 all landed (#221 modules `OmegaHost→CosmoHost`, #223 NIF, #224 OTP app `:omega_host→:cosmo_host` + directory `omega_host/→cosmo_host/`). This branch was rebased over all three per the treaty; the W4 change is unchanged in scope, names/paths updated.
- The Muse Code Actions review bot pushed five "ship: address muse review findings" commits in-branch (error sanitisation, unique per-invocation envelope ids, SafeText extraction, XXE hardening). Two of its changes were defective and were fixed in-branch by the executor: (1) it passed a non-existent `fetch_file` option to `:xmerl_scan.string/2`, which made `initial_state/2` fail on **every** scan (CI 344/355) — replaced with the valid `fetch_fun: fn _uri, state -> {:error, state} end`, which preserves the anti-XXE intent and is verified against OTP 29; (2) two of its added test assertions contradicted the envelope contract / Erlang semantics (top-level `plans` leak assertion; inf/nan floats, which Erlang cannot construct) — corrected to the contract they meant to pin. The gates fixture was also moved to the post-PR2 `native/cosmo_native` path so the cargo leg really runs.
- Final local verification at the merged head: `mix test` → **358 passed, 0 failures** (OTP 29 / Elixir 1.20.5, Texas worktree).

## Addendum — review round 3 breaking-contract notes

The envelope/sanitiser hardening is a **breaking contract change** for external connector clients, flagged here explicitly:

- Served-tool `{:error, reason}` reasons are sanitised/bounded by `SafeText.reason/1` before enveloping (F-15): legitimate diagnostics containing credential assignments, sensitive-root paths or source locations collapse to `"tool error"` (logged by shape only, never content). Clients matching error substrings such as file paths or `lib/foo.ex:12` locations must not rely on them; host:port/version diagnostics and `dsp-`/`corr-` ids still render (F-16/F-27). Secret-shaped text still collapses by design — this is the security intent, not an accident.
- `canonicalize/1` / `canonical_prompt_hash/1` now raise `ArgumentError` on failure where pre-W4 xmerl failures escaped as Erlang exits (F-20); callers catching only `:exit` must rescue. New callers should use the tuple forms.
- Controllers return 500 (not a rendered 200) for a non-envelope `{:ok, value}` from `KeptTools.run/2` (F-24): `run/2` guarantees an envelope, so this only fires for direct callers/mocks bypassing it.
- Canonicalisation now refuses **any** internal DTD subset (F-17): even entity-free ATTLIST defaults could let xmerl inject attributes and change the canonical hash. A plain `<!DOCTYPE prompt>` with no subset still canonicalises.
