# Assembled-logic provenance (Q-1 vendoring)

`OMEGA_PRIME.xml` in this directory is a **pinned copy** of the Bot's
assembled logic, vendored into the component so the component is
self-contained and the D-8 rollback clone (`~/workspace/Omega-Prime`)
is never touched by seat generation.

- Source: Omega-Prime repo, tag `python-build-final-2026-12-23`
  (commit `8f466a30`), path `omega_prime/prompts-assembled/OMEGA_PRIME.xml`
- sha256: `fda648d172d08276fe4d28093063e946c6f4bb72341639581ad38382689baf7f`
- Vendored: 2026-12-23, Wave 2 of the Session Provider into the
  Omega-Prime repo programme (Q-1 recommendation, adopted by the main
  seat on the record).

`tools/generate_seat.py` verifies the vendored file's sha256 against
the pinned value above before generating (fail-closed). Setting
`KSEAT_OMEGA_ROOT` restores the external-root behaviour (assembly
`--check` + read from that root), unchanged from bridge 1.4.1.
