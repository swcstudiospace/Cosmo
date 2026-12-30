//! Cosmo's Rivet Actors: durable shared state for bots, held by a self-hosted
//! rivet engine (see `cosmo_host/priv/spec/actors/SPEC.md`).
//!
//! One actor type, `cosmo_state`: a small SQLite key-value store, one actor per
//! scope. `serve` hosts the actor; `port` is the host's way to call it.

#![forbid(unsafe_code)]

pub mod protocol;
pub mod state;
