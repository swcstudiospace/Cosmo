//! Error vocabulary for the core.
//!
//! Each variant names the Python exception the binding raises for it, so
//! the failure surface is identical on the native and fallback paths
//! (pyo3-contract.md §5: errors are typed and use the contract vocabulary).

use std::fmt;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CoreError {
    /// Mirrors Python `ValueError` (bad input, refused submission shape).
    Value(String),
    /// Mirrors Python `PermissionError` (steer authorization failures).
    Permission(String),
    /// Mirrors Python `RuntimeError` (lifecycle refusals on terminal runs).
    Runtime(String),
}

impl CoreError {
    pub fn message(&self) -> &str {
        match self {
            CoreError::Value(m) | CoreError::Permission(m) | CoreError::Runtime(m) => m,
        }
    }

    /// The Python exception class name this error maps to.
    pub fn python_name(&self) -> &'static str {
        match self {
            CoreError::Value(_) => "ValueError",
            CoreError::Permission(_) => "PermissionError",
            CoreError::Runtime(_) => "RuntimeError",
        }
    }
}

impl fmt::Display for CoreError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}: {}", self.python_name(), self.message())
    }
}

impl std::error::Error for CoreError {}
