//! omp-sandbox core, ported from TypeScript to Rust (W3 tranche 2 of the
//! cosmo-superlean-deepening programme). Behaviour parity with the TS core is the
//! contract; the only non-Rust piece left is the agentOS wrapped-library seam
//! (src/vm.rs + src/vm-shim.mjs), documented there.
pub mod attest;
pub mod auth;
pub mod config;
pub mod core;
pub mod gsd;
pub mod omp_rpc;
pub mod paths;
pub mod providers;
pub mod repo;
pub mod server;
pub mod util;
pub mod vm;
