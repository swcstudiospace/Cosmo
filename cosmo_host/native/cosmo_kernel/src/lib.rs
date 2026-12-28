//! The Rust twin of the Cosmo kernel. The Rattle crates under `kernel/core` are the proved
//! specification; this crate serves production with the same wire behaviour. Every machine is a
//! pure step from a state and an event to a state and effects, and nothing here does IO beyond the
//! framing helpers that the two port binaries share.

#![forbid(unsafe_code)]

pub mod cycle;
pub mod frame;
mod json;
pub mod kernel_port;
pub mod phase;
pub mod protocol;
pub mod turn;
pub mod verify;

/// The version of this crate.
pub const VERSION: &str = env!("CARGO_PKG_VERSION");
