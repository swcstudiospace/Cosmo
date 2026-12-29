# Phase 225 — Agent-logic port

PR #341, merged 2026-12-29T00:02:23Z (`dc630993`) under the owner's ruling (all CI green, no 5/5
required). Not deployed.

## Built

- 225.1: `225-INVENTORY.md`, 39 rows rebuilt from a source census (the W1 19-row table is not in the
  repo). One row was open (R29); every other row is landed or refused with a reason (ALP-01).
- 225.2: `native/cosmo_redact` (NIF) masks known secret shapes, same length with newlines kept, before
  every cut and before verification; workspace edits that would unmask hidden bytes are refused
  (ALP-02). Written from public token formats; no code copied (ALP-03).
- 225.3: `225-CONTINUUM-CHECK.md`; gaps G1–G5 closed with journal or telemetry records and a named
  test per stage.

## Review

- First review: one blocker (an edit unmasked a private key), a quadratic scan, leaked spellings and
  false positives. Fixed.
- Re-review: no blocker, five warnings (longer key names, punctuation in passwords, identifier
  exemption for passwords, PGP blocks, source lines refused). Fixed; `cargo test` 13 passed, clippy
  clean, redaction tests 16 passed.

Muse review on the PR, three rounds: fixed F-2, F-3, F-4, F-5 to F-7, F-12 (token after a colour code)
and F-13 (blank lines inside a key body); F-18, F-19 and F-26 waived as known limits; the rest were false
positives.

## Known limits

Listed in `225-01-PLAN.md` "Known limits": secrets with no known shape, names outside the fixed key
list, fragments or line-prefixed lines of a key printed by the shell (F-18, F-26), some identifier-shaped
values; some over-masking. `workspace_read` returns the sha256 of the real bytes beside length-preserving
masks, so a low-entropy masked secret can be guessed offline (F-19).

## Gates

host-ci run 52415273945 on `main` at `4b6dd21e` (all v26 code) succeeded: compile with warnings as errors,
format, credo, dependency audit, dialyzer, sobelow and clippy; `mix test` 1314 passed, 2 excluded; `cargo test`
cosmo_native 5, cosmo_kernel 17, cosmo_executor 71 (twice, once without `openat2`), cosmo_redact 15.
