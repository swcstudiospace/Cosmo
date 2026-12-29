# runners-upgrade W3 — Legible gate receipts (SUMMARY)

Status: LANDED (verification + acceptance) · 2026-12-28 · Executor: Muse W3 seat

## Where the sanitisation lived

- Connector helper (~/workspace/custom-connectors/custom.cosmo/bin/cosmo-mcp-host.py):
  NO sanitisation — it prints the host result payload verbatim.
- Host (cosmo_host/lib/cosmo_host/kept_tools.ex, pre-#289): gate_leg/5 kept a
  400-byte output tail on failure; failing test names appear before the
  closing counts and were cut. That was the whole sanitisation.
- Fix of record: PR #289 (cosmo-upgrade W3, commit 3c306ebf) —
  CosmoHost.GateFailures (cosmo_host/lib/cosmo_host/gate_failures.ex) +
  gate_leg keeps 8 MB and returns failures/failure_count per leg.
- Serving proof: /data/opt/cosmo-host/current release e019796b2f9f contains
  the fix; kept_tools.ex and gate_failures.ex diff-identical repo↔release.
  No redeploy was needed for this wave; the host was NOT restarted (the code
  was already the serving code).

## Acceptance proof — reddened test NAMED through the connector (2026-12-28, live)

Proof scaffold (untracked file, deleted after the run, never committed):
cosmo_host/test/w3_proof_red_test.exs — CosmoHost.W3ProofRedTest,
"w3 proof scaffold deliberately fails so the gate must name it" (assert 1 == 2).
The gate runs in the repo checkout (COSMO_APP_ROOT=/home/administrator/src/repos/Cosmo/cosmo_host),
so the scaffold was placed there for one gate run only.

Receipt returned by qua_gates_run through the connector helper (verbatim):

    "ok": false,
    "mix_test": {
      "exit": 2,
      "failure_count": 1,
      "failures": [
        {
          "file": "test/w3_proof_red_test.exs",
          "line": 4,
          "module": "CosmoHost.W3ProofRedTest",
          "name": "w3 proof scaffold deliberately fails so the gate must name it"
        }
      ],
      "summary": "Finished in 154.9 seconds (7.1s async, 147.8s sync)\nResult: 943/944 passed\nFailed: 1 test"
    }

Cargo legs all exit 0 in the same run. Scaffold deleted immediately after;
git status clean for cosmo_host/test/.

Control run (lesson recorded): the same scaffold placed in the RELEASE tree
(/data/opt/cosmo-host/current) did NOT redden the gate (943 passed, ok:true) —
the gate tests the repo checkout named by COSMO_APP_ROOT, not the release
copy. The release-tree scaffold was removed.

## Final state — production green

Leverage pass via the custom.cosmo helper against the final serving host
(after scaffold removal): qua_gates_run ok:true (mix 943 passed / 0 failures;
cargo native 0, kernel 5, trading 8 — all exits 0), durable_status and
lead_roster_status answered. Full receipts in the wave report to the
coordinator.

## Tracking

- Plane: COSMO project issue for this wave (id in the wave report).
- This record PR is the only repo change of this wave (docs-only, like W2).

## Phase 227 dispositions (2026-12-28)

Against `main` `62fb624c`; full census: `.planning/phases/227-code-quality-census/227-SUMMARY.md`.

- CQ227-33 JobsTest race that left a gate failure unnamed: **owned by 228** — naming fixed by 3c306ebf (#289); the flaky test itself is 228.2.
