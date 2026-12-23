//! Omega Prime native core — the Rust side of the NIF boundary (ADR-001 §1–§2).
//!
//! Discipline: pure, bounded, fast functions on regular schedulers; slow
//! bounded compute on a dirty CPU scheduler; panics contained at the
//! boundary — a panic returns an error term, it never unwinds into the BEAM.

use rustler::{Atom, Binary, Term};
use sha2::{Digest, Sha256};

mod atoms {
    rustler::atoms! {
        ok,
        error,
    }
}

/// Round-trip: returns the term unchanged.
#[rustler::nif]
fn echo(term: Term) -> Term {
    term
}

/// SHA-256 of a binary, lowercase hex — identical to the Elixir reference
/// (`:crypto.hash(:sha256, bin) |> Base.encode16(case: :lower)`).
#[rustler::nif]
fn hash(binary: Binary) -> String {
    let digest = Sha256::digest(binary.as_slice());
    let mut out = String::with_capacity(digest.len() * 2);
    for byte in digest {
        out.push_str(&format!("{:02x}", byte));
    }
    out
}

/// Naive recursive Fibonacci — deliberately slow, strictly bounded
/// (the Elixir wrapper enforces `0 <= n <= 45`).
fn fib_naive(n: u64) -> u64 {
    match n {
        0 => 0,
        1 => 1,
        _ => fib_naive(n - 1) + fib_naive(n - 2),
    }
}

/// The NIF itself: `fib_naive` on a dirty CPU scheduler, so a
/// multi-second call never blocks a regular scheduler.
#[rustler::nif(schedule = "DirtyCpu")]
fn slow_fib(n: u64) -> u64 {
    fib_naive(n)
}

/// Test-only path: panics on purpose inside a `catch_unwind`. The panic is
/// contained at the boundary; the caller receives
/// `{:error, "panic contained at the NIF boundary"}` and the VM stays up.
#[rustler::nif]
fn panic_probe() -> (Atom, String) {
    let contained = std::panic::catch_unwind(|| {
        panic!("omega_native deliberate test panic (W2 containment proof)");
    });
    match contained {
        Ok(_) => (atoms::ok(), "no panic occurred".to_string()),
        Err(_) => (
            atoms::error(),
            "panic contained at the NIF boundary".to_string(),
        ),
    }
}

rustler::init!("Elixir.OmegaHost.Native");

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fib_known_values() {
        assert_eq!(fib_naive(0), 0);
        assert_eq!(fib_naive(1), 1);
        assert_eq!(fib_naive(10), 55);
        assert_eq!(fib_naive(20), 6765);
    }
}
