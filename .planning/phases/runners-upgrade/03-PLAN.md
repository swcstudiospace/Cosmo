# runners-upgrade W3 — Legible gate receipts (PLAN)

Programme: runners-upgrade-2026-12-28 · Wave W3 · Owner: Ove · Date: 2026-12-28

## Problem

qua_gates_run reported a failing gate as counts only (evidenced 2026-12-27:
919/920 passed, the one failure UNNAMED), forcing an out-of-band suite run to
identify the failing test (a JobsTest race). An operator who cannot see WHICH
test failed cannot act on the gate.

## Task

Make the operator (connector allowlist) view of qua_gates_run NAME the failing
test(s) in the gate receipt. Acceptance (exact): a deliberately reddened test
is NAMED in the operator receipt returned by qua_gates_run through the
connector helper; the reddened test is a proof scaffold only and never merges;
production ends green (gate ok:true) after the proof.

## Finding on inspection (2026-12-28)

The sanitisation lived in the HOST, not the connector helper. The helper
(cosmo-mcp-host.py) passes the host result through unmodified. In the host,
CosmoHost.KeptTools.gate_leg/5 kept only a 400-byte tail of a failed leg's
output — the failing test's name, printed well before the closing counts,
was discarded.

That host fix had already landed as cosmo-upgrade W3 (PR #289, commit
3c306ebf): CosmoHost.GateFailures parses mix and cargo failure reports into
failures [{name, module, file, line}] (capped at 20) plus failure_count per
leg; the leg keeps up to 8 MB of output to parse; with named failures the
summary is only the closing lines, so NO assertion text, values or
environment ride the receipt. The serving release (e019796b2f9f, W2) already
contains it — kept_tools.ex and gate_failures.ex in
/data/opt/cosmo-host/current are byte-identical to main.

This wave therefore VERIFIED the landed state against the brief and ran the
acceptance proof live through the connector, rather than re-doing the fix.

## Client view ruling

There is one connector surface; the operator allowlist view IS the client
view. The remaining sanitisation (names + locations only, no assertion text)
protects something real — assertion text can carry values and environment —
and is KEPT. Test names are identifiers, not secrets: they are named in the
receipt, in both views, because there is only one view.
