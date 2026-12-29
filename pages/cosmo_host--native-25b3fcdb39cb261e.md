<!-- openwiki:v1 {"module":"cosmo_host/native","sourcesHash":"bc63660aaaa4e4e17334ce950345afef9c06cab884f7f600acf920f6d6cf33dc","sourceSha":"1c31760dc66678018042fa7639601c9a829e9b8c","sources":["cosmo_host/native/cosmo_redact/src/lib.rs","cosmo_host/native/witness_program/src/lib.rs"]} -->
# cosmo_host/native

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase provides native Rust code for masking secrets in tool output and for carrying witness anchor data on-chain.

## Interface

* `cosmo_host/native/cosmo_redact/src/lib.rs` exports `scrub` as a Rustler NIF scheduled as `DirtyCpu`, registered via `rustler::init!("Elixir.CosmoHost.Agent.Redact")`. It takes an `Env` and a `Binary` and returns a `Binary`.
* Internal entry point `redact(src: &[u8]) -> Option<​Vec<​u8>>` runs three passes in order: `private_keys`, `tokens`, then `named_values`.
* `cosmo_host/native/witness_program/src/lib.rs` exports a Solana entrypoint via `entrypoint!(process_instruction)`. `process_instruction` takes a program ID, accounts slice, and instruction data, and returns `ProgramResult`.

## Contracts

* `scrub` returns the input term itself when `redact` returns `None`; otherwise it copies the masked bytes into a `NewBinary`.
* `Buf::mask` replaces each byte in a span with `*` except `\n`, `\r`, and existing `*`, allocating the output buffer only on first masking. Output length therefore equals input length where masking occurs.
* `private_keys` handles `-----BEGIN ` and `-----END ` markers. `key_body` masks contiguous base64-like segments of length at least 16 after a BEGIN marker, tolerating listed header lines before material starts and stopping at the first non-blank, non-material segment after it starts. `headless_key` walks backwards from an END marker, bounded by a previous `-----`, a quote, or a line break, and masks collected material spans only if at least one is 16 bytes or longer.
* `tokens` masks bodies after recognised prefixes, including `github_pat_`, `ghp_`/`gho_`/`ghu_`/`ghs_`/`ghr_`, `sk-`/`sk-ant-`, `AKIA`/`ASIA`, `AIza`, `xoxa-`/`xoxb-`/`xoxp-`/`xoxr-`/`xoxs-`, and JWTs starting `eyJ`. Each form enforces a minimum body length; `sk-`, AWS, Google, and JWT forms also require `boundary`. `jwt` requires three url64 parts, with at least 4 bytes in the second and third parts, and masks from `at + 3`.
* `named_values` masks three contexts: a case-insensitive `Authorization: [redacted] value of at least 16 bytes, the password in `[link removed]` unless it is a `reference`, and assignment values for the keys in `KEYS` plus `_PASS`/`_PWD` suffixes. Quoted values require length at least 12 and reject references and environment-name shapes; unquoted values go through `Unquoted::secret`, which requires length at least 16, a digit, and rejects dotted identifier chains and values followed by `(` or `[`.
* `process_instruction` ignores its program ID and accounts, calls `msg!("cosmo-witness-anchor")` and `sol_log_data(&[instruction_data])`, and always returns `Ok(())`.

## Connections

* `cosmo_host/native/cosmo_redact/src/lib.rs` depends on `rustler::{Binary, Env, NewBinary}` and is bound to the Elixir module named in `rustler::init!`.
* `cosmo_host/native/witness_program/src/lib.rs` depends on `solana_program::{account_info::AccountInfo, entrypoint, entrypoint::ProgramResult, msg, pubkey::Pubkey}` and `solana_program::log::sol_log_data`.

## Review notes

* Check any new token or key form against minimum lengths, `boundary` requirements, and the existing exemptions in `reference`, `env_name`, `snake_name`, `type_name`, and `camel_name`, since identifier-shaped values are treated differently inside and outside code contexts.
* Preserve the `Buf` invariants: lazy allocation, `*` substitution skipping `\n`/`\r`/`*`, and later passes reading `buf.bytes()` so they observe earlier masking.
* Preserve the linear-scan bounds visible in `color_ends` (32-byte lookback), `SUFFIX` (64), `jwt` resuming at `head` on a miss, `headless_key` stopping at an earlier marker, and `Unquoted` caching one run per byte class.
* Confirm quoted-value handling in `quote` and `assignment` still tolerates escaped quotes and rejects values with blank first or last bytes.
* For `cosmo_host/native/witness_program/src/lib.rs`, confirm changes keep instruction data passed unchanged to `sol_log_data` and keep the unconditional `Ok(())` return.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/cosmo_redact/src/lib.rs`
- `cosmo_host/native/witness_program/src/lib.rs`
