# Wave 3: gate receipts name what failed (Linear SPE-53430)

Cosmo upgrade programme, 2026-12-27. Observed: `qua_gates_run` reported 919 passed, 1 failed and could not name the
failure. There is no operator/client split to protect: the name is lost because only the last 400 bytes of output
are kept (`connections/exec.ex`), so it is named in the one view there is.

## Design

- `Exec.cmd` takes `tail_bytes:` so the gate can keep enough output to parse; other callers unchanged.
- Each gate leg (mix, cargo) returns `failures: [{name, module, file, line}]`, parsed from the runner's own failure
  headers. Names and locations only: no assertion text, values or environment, which is what the short tail kept out.
- The list is capped; the count stays exact.

## Acceptance

A deliberately failing test is named (name, module, file, line) in the operator receipt, through the same
`qua_gates_run` path the connector calls. No assertion text in the receipt.

## Tests

`test/gate_receipt_test.exs` (a fixture app with a red test; see `build_fixture_app/0` in
`test/structured_output_test.exs`), `exec` tests for `tail_bytes`, parser cases for mix and cargo output.
`docs/gates-and-receipts.md` describes the field.
