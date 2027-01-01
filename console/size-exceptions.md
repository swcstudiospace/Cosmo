# Size-law exception register (ADR-5)

Cap: ~500 lines per source file, enforced mechanically by the `max-lines`
rule in `eslint.config.mjs`. Every file over the cap is registered here with
its count at registration, the reason, the wave that shrinks or splits it, and
its expiry. Files over 1,000 lines are owner-HITL items by ADR-5; the three
monolith files below are registered with the owner's programme-level
knowledge (the restructure exists to eliminate the first; the server pair are
frozen under ADR-2).

| Path                       | Lines at registration | Reason                                                                                                                                                                                                                | Disposition wave                                                    | Expiry           |
| -------------------------- | --------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------- | ---------------- |
| `client/src/App.tsx`       | 31,643                | The monolith itself; tracked as a SHRINKING BALANCE, not a standing exception — its lint cap is set to its registered count, so any growth fails lint and every tranche must reduce it.                               | W5–W9 tranches; composition-only by W9                              | W9 landing       |
| `server/src/actions.ts`    | 26,790                | Frozen server (ADR-2): imported verbatim, not restructured by the client waves. Cap set to its registered count (no growth; count amended once, 2027-01-01, for the FU-2 restoration — see the amendment note below). | Server A/B waves (re-cut 2026-12-31)                                | Server B landing |
| `server/src/schema.ts`     | 1,663                 | Frozen server (ADR-2), append-only migration companion. Cap set to its registered count (no growth).                                                                                                                  | Server A/B waves                                                    | Server B landing |
| `server/src/logic.test.ts` | 566                   | TEMPORARY: the Prettier adoption pass (below) expanded this test file from 482 lines over the cap. Not a monolith exception — a formatting side-effect on repo-owned test code.                                       | FU-1 discharge (split under the cap when the suite is next touched) | FU-1 landing     |

**Baseline reset — Prettier adoption (W3 Unit 2):** the counts above are the
POST-format counts. Adopting Prettier (ADR-3 §5) expanded the three monolith
files (App.tsx 26,528 → 31,643; actions.ts 24,232 → 26,474; schema.ts
1,623 → 1,663) purely by reformatting. The registered counts and the lint
caps were reset to the post-format counts in the same PR, so the
shrinking-balance / no-growth semantics run from the formatted baseline.
The reconciliation manifest (Unit 1) documents the pre-format import freeze;
from this PR onward the repo tree carries canonical formatting and differs
from the live Space tree by formatting until a Path B deploy carries it
back (ADR-4).

**Amendment — FU-2 restoration (2027-01-01, owner ruling):** the registered
count for `server/src/actions.ts` rises 26,474 → 26,790 (+316). The growth is
not new surface: it is the repo-era security and write-safety machinery the
FU-2 adjudication found lost in the live tree and restored on the owner's
ruling — the default-deny owner guard (`requireOwnerPrincipal` /
`ownerOnlyByDefault`), the hardened `redact.ts` wiring on peer-readable
views, the atomic rule-note writer (`appendRuleNote`), single-batch restore,
and the `getVendoredRegistries` peer-readable action named in the restored
test contract. The no-growth semantics stand for everything else; the
Server A/B re-cut remains the disposition that shrinks this file.

New files over the cap are not registerable by a tranche: a file that cannot
be written under ~500 lines is a design problem (ADR-3 §6 applies the same
principle as strictness). Reductions are recorded by lowering the registered
count (and the matching lint cap) in the tranche PR that achieves them.
