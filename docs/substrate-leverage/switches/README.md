# Substrate leverage — owner switches and decision records

This index lists the Wave 3 owner-switch pack for the Omega Prime ×
Substrate leverage programme. Each entry is a separate document under
`docs/substrate-leverage/switches/`, written against the Wave 1 census
(`docs/substrate-leverage/census.md`) and the Wave 1 seam contract
(`docs/substrate-leverage/architecture.md`, section 9 in particular).

| Document | Kind | One line |
| --- | --- | --- |
| `substrate-databend-direct.md` | Build switch | A direct/deeper query surface for Substrate's Databend (`substrate-databend`, VPS, database `substrate_warehouse`) beyond the Wave 2 `warehouse_*` read tools. |
| `timescaledb-direct.md` | Build switch | A direct query surface for Substrate's TimescaleDB (`substrate-timescaledb`), today visible only as a `fabric_status` health bit. |
| `greptimedb-direct.md` | Build switch | A direct query surface for Substrate's GreptimeDB (`substrate-greptimedb`), today visible only at `fabric_status` health level. |
| `anda-brain-awareness.md` | Decision record | Records Anda Brain (`substrate-anda`) as awareness-only: fabric health visibility, no inference or decision calls. Not a build switch. |
| `dragonfly-non-access.md` | Decision record | Records deliberate non-access to DragonflyDB (`substrate-dragonflydb`) raw surfaces: health bit only, no key, queue, or raw cache access. Not a build switch. |
| `solana-activation.md` | Build switch | Activation of Solana devnet ledgering submission (`substrate-solana-devnet`), gated on the owner-held devnet keypair (item W64) and on a Substrate-side surface existing first. |
| `allowlist-admission.md` | Build switch | Admission of the four Wave 2 leverage tools plus the three Wave 3 Solana tools into the `custom.omega-prime` connector allowlist. |

These documents are batched for the owner at programme close. Each is
independently approvable: approving one approves nothing else, and
declining one declines nothing else. None of them is pre-approved by
being written, by being indexed here, or by any earlier wave landing.
The two decision records ask the owner to confirm a recorded
non-action; they authorise no build at all.
