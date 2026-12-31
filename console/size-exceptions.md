# Size-law exception register (ADR-5)

Cap: ~500 lines per source file, enforced mechanically by the `max-lines`
rule in `eslint.config.mjs`. Every file over the cap is registered here with
its count at registration, the reason, the wave that shrinks or splits it, and
its expiry. Files over 1,000 lines are owner-HITL items by ADR-5; the three
below are the inherited monolith files, registered at the foundation wave
with the owner's programme-level knowledge (the restructure exists to
eliminate the first; the server pair are frozen under ADR-2).

| Path                    | Lines at registration | Reason                                                                                                                                                                                  | Disposition wave                       | Expiry           |
| ----------------------- | --------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------- | ---------------- |
| `client/src/App.tsx`    | 26,528                | The monolith itself; tracked as a SHRINKING BALANCE, not a standing exception — its lint cap is set to its registered count, so any growth fails lint and every tranche must reduce it. | W5–W9 tranches; composition-only by W9 | W9 landing       |
| `server/src/actions.ts` | 24,232                | Frozen server (ADR-2): imported verbatim, not restructured by the client waves. Cap set to its registered count (no growth).                                                            | Server A/B waves (re-cut 2026-12-31)   | Server B landing |
| `server/src/schema.ts`  | 1,623                 | Frozen server (ADR-2), append-only migration companion. Cap set to its registered count (no growth).                                                                                    | Server A/B waves                       | Server B landing |

New files over the cap are not registerable by a tranche: a file that cannot
be written under ~500 lines is a design problem (ADR-3 §6 applies the same
principle as strictness). Reductions are recorded by lowering the registered
count (and the matching lint cap) in the tranche PR that achieves them.
