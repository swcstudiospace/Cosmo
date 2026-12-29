<!-- openwiki:v1 {"module":"cosmo_host/native/cosmo_kernel/src/verify","sourcesHash":"37a65fef4210883a605909e5f45d768a51c02dcf3e325a967b2bf8f31a9fbcb5","sourceSha":"6f1bd2707f04a6300d4ab670a986961aae9d59ff","sources":["cosmo_host/native/cosmo_kernel/src/verify/deploy.rs","cosmo_host/native/cosmo_kernel/src/verify/evidence.rs","cosmo_host/native/cosmo_kernel/src/verify/image.rs","cosmo_host/native/cosmo_kernel/src/verify/mod.rs","cosmo_host/native/cosmo_kernel/src/verify/skill.rs","cosmo_host/native/cosmo_kernel/src/verify/tool.rs"]} -->
# cosmo_host/native/cosmo_kernel/src/verify

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module verifies tool and skill calls and distro image and deployment requests statelessly from JSON payloads, returning fixed-string verdict replies.

## Interface

In `cosmo_host/native/cosmo_kernel/src/verify/mod.rs`, `handle(payload: &[u8]) -> Vec<​u8>` handles the tool/skill machines and `distro_handle(payload: &[u8]) -> Vec<​u8>` handles the image/deploy machines; both wrap errors as `{"error":"{message}"}` and treat `RESET` as `{"accepted":true}`. `MAX_FRAME` is `4_194_304`. Public submodules are `deploy`, `evidence`, `image`, `skill`, and `tool`.

In `cosmo_host/native/cosmo_kernel/src/verify/tool.rs`, `Descriptor`, `Class`, `Decision`, `Kind`, and `Call` are public, as are `gate`, `call`, and `effect`. In `cosmo_host/native/cosmo_kernel/src/verify/skill.rs`, `Descriptor`, `load`, and `call` are public. In `cosmo_host/native/cosmo_kernel/src/verify/image.rs`, `Entry`, `Chunk`, `chunk`, and `seal` are public; `chunk` returns `[u8; 32]` and `seal` returns `[u8; 32]`. In `cosmo_host/native/cosmo_kernel/src/verify/deploy.rs`, `Target`, `Policy`, and `gate` are public. In `cosmo_host/native/cosmo_kernel/src/verify/evidence.rs`, `Reason = &'static str`, `Verdict`, `Delivery`, and `sha256_hex` are public. The per-file `answer` functions are `pub(super)` and are called only from `mod.rs` dispatch.

## Contracts

Dispatch requires parseable JSON, an object root, non-duplicated picked keys, and a known `machine` and `event`; missing `machine` or `event` yields `missing machine` or `missing event`, and unknown values yield `unknown machine` or `unknown event`. Repeated known keys make `pick` in `evidence.rs` return `None`, surfaced as `bad request`.

Shared reading is strict: `is_label` in `mod.rs` requires 1 to `most` bytes with no byte below `0x20`, `"`, or `\`; `is_digest` requires exactly 64 lowercase hex characters. `number` accepts only the `crate::json` unsigned form that fits `u32`. `bytes` requires even-length lowercase hex.

Tool checks run through `admit` before argument checks: missing/invalid descriptor gives `descriptor`, name mismatch gives `name`, `Deny` or unapproved `External` gives `approval`, and `decided != executed` gives `args_changed`. Argument checks then report `truncated_args`, `missing_argument`, or `wrong_type` in that order; `null` is accepted by every `Kind::accepts` except the separate required-presence rule that rejects `null`. `effect` is byte equality or `effect_mismatch`.

Skill `load` checks length before SHA-256 digest. `call` requires the whole output length to match, then checks result identity fields as `wrong_skill`, content as `content`, and only then `Delivery::verdict`.

`Delivery::verdict` returns `output_length` when lengths disagree, `output_changed` when delivered bytes differ, `Verified` for exact delivery, and `Truncated` only when delivered bytes are a UTF-8-boundary prefix cut at `cap - marker.len()` plus the marker.

Image definition chunks require a valid name, 1 to 512 entries, valid entries, and strictly increasing byte-order paths; invalid descriptors collapse to `descriptor` in `chunk`. `chunk` checks path presence/order, then `extra`, then per-entry `length` and `digest`, and hashes the canonical form of path, zero byte, big-endian size, and digest hex. `seal` rejects an empty definition as `descriptor`, then checks `count`, then `chunk_digest`. Measured chunks and chunk lists exceeding limits are `bad request`.

Deploy `Policy::read` bounds targets to 64, images per target to 1024, principals to 256, and names to 128 bytes; duplicate target names make the policy invalid and surface as `descriptor`. `gate` checks in order: policy presence (`descriptor`), target (`target`), `verdict == "verified"` (`unverified`), image membership (`image`), principal membership (`principal`). The `GATE` handler rejects a non-digest `image` field as `bad request` before calling `gate`.

## Connections

All files depend on `crate::json` for parsing, item extraction, unsigned numbers, and flags. `evidence.rs`, `image.rs`, and `skill.rs` use `sha2::Sha256`; `evidence.rs` also uses `serde` deserialization traits over `serde_json::value::RawValue`. `tool.rs` and `skill.rs` consume the parent `Fields`; `image.rs` and `deploy.rs` consume `DistroFields`, plus `is_label`, `is_digest`, and `distro_reply` from `mod.rs`.

## Review notes

Check any change to check ordering, because callers consume the first failure reason. Preserve the distinction between `bad request` for malformed structure and domain reasons such as `descriptor`, `missing`, or `count` for well-formed but invalid inputs. Watch limit changes, duplicate-key handling in `pick` and tool `types`, digest/label validation, reply construction in `reply` and `distro_reply`, and the deploy reply echoing only a validated image digest.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/cosmo_kernel/src/verify/deploy.rs`
- `cosmo_host/native/cosmo_kernel/src/verify/evidence.rs`
- `cosmo_host/native/cosmo_kernel/src/verify/image.rs`
- `cosmo_host/native/cosmo_kernel/src/verify/mod.rs`
- `cosmo_host/native/cosmo_kernel/src/verify/skill.rs`
- `cosmo_host/native/cosmo_kernel/src/verify/tool.rs`
