// Origin: wanda

//! Runs what a session's tools ask for inside one work tree, over executor protocol version 1
//! (Wanda's docs/EXECUTOR.md).
//!
//! A frame is a 4-byte big-endian length and one JSON object. File requests cannot leave the tree,
//! by name or through a link. A command can do whatever its user can: what contains it is the
//! machine that the executor runs in, not this crate.

#[cfg(not(target_os = "linux"))]
compile_error!("the executor needs Linux: openat2, pidfd and /proc");

mod cancel;
mod exec;
mod frame;
mod fs;
pub mod guest;
mod jobs;
mod search;
mod server;
mod sys;

pub use exec::DEFAULT_PATH;
pub use server::{ServeError, Server, Stopper};

/// The version of the executor protocol.
pub const VERSION: i64 = 1;

#[cfg(test)]
mod tests;
