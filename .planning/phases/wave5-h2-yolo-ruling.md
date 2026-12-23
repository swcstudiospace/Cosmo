# H-2 yolo ruling — implementation record (follow-on to task 82, Wave 5 item H-2)

**Owner ruling 2026-12-23 14:48 AEDT** (HITL card `widget-6ef2f97f-b140-41f6-ae1e-dcaa8b7b1ff6`, Option B): **"Enable yolo under my control, per-surface in code."**

## What the ruling means, as implemented

- `ApprovalGate` yolo may be enabled ONLY where a named surface constructs the gate in code with `yolo_owner_approved=True`.
- It must NEVER be enableable from session input, session data, environment variables, or config files.
- Every other surface keeps the shipped gated-off default (`yolo_owner_approved=False`); every enable path on such a gate still raises `YoloNotEnabledError`.

## The named surface

**`omega_prime/agent/core_wiring.py::attach_core`** — the production core-wiring surface (Wave 6) that builds every production agent's approval gate. It gains one explicit code-level parameter:

```python
attach_core(agent, ..., yolo_owner_approved: bool = False)
```

passed straight to `ApprovalGate(yolo_owner_approved=...)`. Why this surface: it is the single place production gates are constructed (`OmegaPrimeAgent` attaches its gate only here), so naming it makes the enablement point unique, greppable, and code-reviewed. Alternatives considered and rejected: `OmegaPrimeAgent` loop options (dict-shaped caller options are a session-shaped route — the runtime deliberately does not forward the flag, pinned by test) and direct `ApprovalGate(...)` construction (remains possible in code for tests/tools, but it is not a *surface*; the production surface of record is `attach_core`).

**No shipped call site enables it.** `runtime.py` calls `attach_core` with its default and carries a comment recording that this surface does not enable yolo. Flipping a surface on is a future one-line code change at that surface's own call site, under the owner's control — nothing in this change turns yolo on in production.

## Changes

Branch `rust-core/h2-yolo-owner-surface`, stacked on PR #188 (`rust-core/port-wave7` @ `e85412d2`):

- `omega_prime/agent/core_wiring.py` — `attach_core(..., yolo_owner_approved: bool = False)`; module docstring records the ruling and the surface.
- `omega_prime/agent/approval.py` — module docstring updated to the ruling (was "until Ove rules"); `YoloNotEnabledError` message/docstring now name the per-surface rule (the asserted phrase "approvals still gate" is preserved); new read-only `ApprovalGate.yolo_owner_approved` property.
- `omega_prime/agent/runtime.py` — comment pin only: this surface keeps the default; no loop option forwards the flag.
- `omega_prime/tests/test_agent_h2_yolo_surface.py` — NEW, 9 tests. Existing gated-off tests (Wave 5 `test_yolo_enable_is_owner_gated` etc.) are unmodified and stay green.

## Tests — what they prove

(a) **Owner surface works**: `attach_core(..., yolo_owner_approved=True)` → `enable_session_yolo` succeeds; a gated `check` returns ALLOW with `decided_by="yolo"`; toggle on/off (off prompts again), restore (persisted ON re-arms once), transfer (bypass moves across rotation, `with_session_yolo` marker follows); the tool round actually runs a gated tool under yolo with no prompt parked.
(b) **Default still raises everywhere**: default `attach_core` gate and a bare `ApprovalGate()` raise on enable/toggle/restore; attempts bypass nothing (check still prompts); the frozen launch flag alone (`frozen_yolo=True` without the owner flag) does not bypass, and does with it.
(c) **No session route**: environment variables (`OMEGA_PRIME_YOLO*`, `YOLO_OWNER_APPROVED`, `OMEGA_YOLO`) set to "true" change nothing; a session row claiming `yolo_mode` and tool-call arguments claiming `yolo` still prompt; poking `gate.yolo.enable_session_yolo` directly does not bypass (the gate consults the set only behind the owner flag); `OmegaPrimeAgent(..., yolo_owner_approved=True)` as a loop option raises `TypeError` and a normally built agent stays gated off even with the env var set; source pins assert the flag exists only on `attach_core`, `runtime` never references it, and neither module reads `os.environ`/`getenv`.

## Evidence

- New + neighbouring suites, native configuration: **310 passed** (11 files: h2 surface, wave5 ports, wave6 wiring, wave6 patterns, native contract schema / loop / omp / wave5 / wave6 conformance, wave7 integration, agent message).
- Same set, fallback configuration (native `.so` moved aside): **205 passed, 2 skipped** (the 2 skips are the pre-existing native-only schema legs, matching Waves 3–7 fallback runs).
- Ruff on touched files: exit 0. `catalog --check`, `plugin --check`, `prompt_format --check`: exit 0. `test_docs.py` + `test_public_repo.py`: 33 passed. compileall: exit 0.
- Leverage pass: `lead_roster_status` exit 0 (`receipts/lead_roster_status_h2.out`); `qua_gates_run` (`receipts/qua_gates_run_h2.out`): **ok: False — evals 26/26 PASS, assemble PASS (exit 0), suite leg exit 127, timed out at the gates host's 600 s bound** — exactly the recorded baseline (the full-suite catalogue is ~2,120 s; the leg runs against the main checkout, as in Waves 3–7). **No full-suite verdict is claimed.**

## Merge posture

Draft PR stacked on #188, NOT merged. Holds recorded on the PR: Duet's Ultrathink-release wait; the estate Q2 ruling (genuine posted 5/5 + all-green CI before merge); the Omega Prime exemption is recorded (all-green CI alone until the review chain is back) with **no 5/5 claimed**.
