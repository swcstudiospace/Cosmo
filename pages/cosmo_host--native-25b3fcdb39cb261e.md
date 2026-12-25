<!-- openwiki:v1 {"module":"cosmo_host/native","sourcesHash":"3d614df4b80bb2e7bee8196e441480423cf51087241433b82bcb42c8546bc75f","sourceSha":"7f7c3f795917e844dbc76f3e1d84ba8786350cab","sources":["cosmo_host/native/cosmo_native/src/lib.rs","cosmo_host/native/witness_program/src/lib.rs"]} -->
# cosmo_host/native

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase exposes the Rust kernel to Elixir as NIFs and provides a minimal Solana program that logs its instruction data.

## Interface

In `cosmo_host/native/cosmo_native/src/lib.rs`, `rustler::init!("Elixir.CosmoHost.Native")` registers the NIFs below under `Elixir.CosmoHost.Native`:

- `turn_new() -> ResourceArc<​TurnState>` wraps `Session::new()` in a `Mutex` inside the `TurnState` resource.
- `turn_frame(env, turn, payload: Binary) -> (Atom, Vec<​Binary>)` is annotated `#[rustler::nif(schedule = "DirtyCpu")]`; the other NIFs have no scheduler annotation. It maps `Answer::Reply(frames)` to `(reply, frames)`, `Answer::Echo` to `(echo, [payload])`, and `Answer::Fatal(frame)` to `(fatal, [frame])`.
- `kernel_version() -> &'static str` returns `cosmo_kernel::VERSION`.
- `phase_step(state: &​str, event: &​str, origin: &​str, evidence: bool) -> Result<​(bool, &'static str, &'static str), Atom>` returns `(accepted, state_name, origin_name)` from `phase::step`.
- `cycle_new() -> ResourceArc<​CycleState>` wraps `Cycle::new()` in the `CycleState` resource.
- `cycle_step(cycle, event: Term) -> NifResult<​CycleStep>`, where `CycleStep = (bool, ResourceArc<​CycleState>, &'static str, Option<​usize>, bool)`. `event` decodes as the `NifTaggedEnum` `CycleEvent` with variants `Open { branches }`, `Score { branch, truth, beauty, power, power_veto }`, `CollapseChoice { branch }`, `CollapseSurge`, `Emit`, and `Archive`, converted via `From<​CycleEvent> for Event`.

In `cosmo_host/native/witness_program/src/lib.rs`, `entrypoint!(process_instruction)` registers `process_instruction(_program_id: &​Pubkey, _accounts: &[AccountInfo], instruction_data: &[u8]) -> ProgramResult` as the program entrypoint.

## Contracts

- `turn_frame` acquires the `TurnState` lock with `unwrap_or_else(PoisonError::into_inner)` and calls `Session::handle(payload.as_slice())`; a poisoned lock still yields the inner `Session`.
- `phase_step` resolves `state`, then `event`, then `origin` via `from_name`, returning `Err` with atoms `unknown_state`, `unknown_event`, or `unknown_origin` respectively on the first failed lookup, before calling `phase::step`.
- `cycle_step` decodes the `Term` into `CycleEvent` and maps any decode failure to `Error::BadArg`. It clones `cycle.0`, steps the clone, and returns a new `ResourceArc<​CycleState>` only when `accepted` is true; otherwise it returns the original `cycle` arc. In both cases `stage`, `chosen`, and `deadlocked` are read from the stepped clone.
- `binary` allocates a `NewBinary` of `bytes.len()` and copies the slice into it.
- `process_instruction` ignores `_program_id` and `_accounts`, calls `msg!("cosmo-witness-anchor")` and `sol_log_data(&[instruction_data])`, and returns `Ok(())`.

## Connections

- `cosmo_host/native/cosmo_native/src/lib.rs` depends on `cosmo_kernel::cycle::{Cycle, Event}`, `cosmo_kernel::phase`, `cosmo_kernel::protocol::{Answer, Session}`, `cosmo_kernel::VERSION`, `rustler` types including `Atom`, `Binary`, `ResourceArc`, and `NifTaggedEnum`, and `std::sync::{Mutex, PoisonError}`.
- `cosmo_host/native/witness_program/src/lib.rs` depends on `solana_program::{account_info::AccountInfo, entrypoint, entrypoint::ProgramResult, msg, pubkey::Pubkey}` and `solana_program::log::sol_log_data`.

## Review notes

- Check that `CycleEvent` variants and the `From<​CycleEvent> for Event` mapping stay in parity with `cosmo_kernel::cycle::Event`, and that the `Answer` match in `turn_frame` covers any new variants.
- Check changes to the `DirtyCpu` annotation on `turn_frame`, the lock acquisition in `turn_frame`, and the atom names in `phase_step`, as Elixir callers see these directly.
- Check the rejected-step path in `cycle_step`: the returned arc is the original while `stage`, `chosen`, and `deadlocked` come from the rejected clone.
- Check any change to the `msg!` string or the `sol_log_data` argument in `process_instruction`, since no other output is produced.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/cosmo_native/src/lib.rs`
- `cosmo_host/native/witness_program/src/lib.rs`
