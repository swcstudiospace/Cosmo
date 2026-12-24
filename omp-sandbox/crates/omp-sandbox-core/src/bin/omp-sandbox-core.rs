//! The core server binary: newline-JSON over stdio, launched by the Rust Anda
//! wrapper (crates/omp-sandbox-anda/src/core_child.rs). Replaces the TS entry
//! point src/core/server.ts.
fn main() {
    omp_sandbox_core::server::run_server();
}
