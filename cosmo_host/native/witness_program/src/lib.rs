//! `cosmo_witness_log` — the SOON-side anchor carrier program.
//!
//! The private SOON genesis ships no SPL Memo program, so the witness
//! lane deploys this minimal program instead: it accepts any
//! instruction, emits the instruction data via `sol_log_data`, and
//! succeeds. The anchor memo bytes therefore land on-chain twice over:
//! as the transaction's instruction data and in the transaction logs.
//! The program stores nothing, moves no funds, and has no accounts —
//! the chain witnesses, it does not hold.
//!
//! Built with `cargo build-sbf` (Agave 2.0 toolchain) and deployed once
//! to the SOON testnet; the Solana-devnet side of the lane keeps using
//! the SPL Memo program, and both sides verify the same memo format.

use solana_program::{
    account_info::AccountInfo, entrypoint, entrypoint::ProgramResult, msg, pubkey::Pubkey,
};

entrypoint!(process_instruction);

fn process_instruction(
    _program_id: &Pubkey,
    _accounts: &[AccountInfo],
    instruction_data: &[u8],
) -> ProgramResult {
    msg!("cosmo-witness-anchor");
    solana_program::log::sol_log_data(&[instruction_data]);
    Ok(())
}
