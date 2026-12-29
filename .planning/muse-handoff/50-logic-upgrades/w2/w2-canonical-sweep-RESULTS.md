# Sweep results — canonical.rt reconstruction (L-03, 2026-12-29)

Method: the W4 measures method. The Elixir twin
(`cosmo_host/lib/cosmo_host/cognitiveos/canonical.ex`, md5
`98ead88e665d0ff1a7f6a9975f342a91` at run time) was loaded read-only
from the Cosmo repo on Texas and run standalone under Elixir 1.18.3 /
OTP 27 (`elixir -e "Code.eval_string(IO.read(:stdio, :eof))"`,
generator passed over stdin — no Texas writes). Its outputs are
`reference_elixir.jsonl` (38 cases; generator: `reference_generator.exs`).
`canonical_sweep.py` re-implements the rules exactly as the staged
Rattle module states its decisions and compares.

## Outcome (run locally, 2026-12-29)

```
value_cases=36 matched=36 mismatched=0
refusal_cases=2 refused_by_both=2 (divergence D-1)
spec_anchor_cases=4 matched=4
SWEEP PASS
```

- **36/36 value cases identical** to the Elixir twin: nil/bool/u64
  (incl. u64 max), string escaping (quote, backslash, controls
  U+0000/U+0009/U+000A/U+001F as `\u00xx` lowercase; DEL U+007F, `/`,
  and non-ASCII `é`, `→`, `λ` raw), empty/nested lists, the §4.1 cut
  form, empty maps, key sorting (ASCII case order `A<Z<a<a1<b`;
  code-point order `e<z<é`), the §5.2 params object, the full §4.2
  field object, and the CognitiveOS §10 snapshot-0 weights vector.
- **SPEC anchors 4/4**: the sweep also reproduces, as literals, the
  Spacetime SPEC §4.2 published `cut_hash`
  (`sha256:a1d49a24…`), `params_hash` (`sha256:07df840a…`) and
  `assembly_id` (`sha256:863d9c68…`), and the CognitiveOS SPEC §10
  snapshot-0 weights hash (`sha256:ffefd3ce…`) — so the reconstruction
  is anchored to the normative test vector (I10), not only to the twin.
- **Hashes**: `hash`/`hash_raw`/`sha256_hex` cases all match,
  including `hash_raw` over the §4.2 fixture artefact ids
  (`continuum_transitions/g/n@1`, `task:g/n`) and the empty string.

## Named divergence

- **D-1 — refusal mechanism (decision identical, mechanism differs).**
  The twin has no `encode` clause for negative integers or floats and
  raises `FunctionClauseError` (both cases observed in the reference
  run). The Rattle module is total and typed u64: those inputs are
  refused by the type of the question and can never be asked — the
  same posture as measures.rt's `ln_ratio` bound. No encoding is
  produced by either side for these inputs; nothing was forced to pass.

## Honesty bounds

No Rattle compilation or proof ran (staged module; canonical checkout
occupied by another lane). The sweep checks the module's stated
decision semantics against the twin; proofs at landing cover
panic-freedom, termination and the written ensures — never the
production host.
