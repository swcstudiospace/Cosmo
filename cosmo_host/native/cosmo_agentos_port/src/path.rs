//! Callers name files relative to the shared folder; nothing else is reachable.

use std::fmt;

use crate::SHARED_MOUNT;

const MAX_PATH_BYTES: usize = 4096;

/// Why a caller's path was refused.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PathError {
    Absolute,
    Traversal,
    Nul,
    TooLong,
}

impl fmt::Display for PathError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Self::Absolute => "path must be relative to the shared folder",
            Self::Traversal => "path must not contain . or .. or empty segments",
            Self::Nul => "path must not contain a NUL byte",
            Self::TooLong => "path is longer than 4096 bytes",
        })
    }
}

impl std::error::Error for PathError {}

/// The VM path for `relative`. An empty string is the shared folder itself.
pub fn guest_path(relative: &str) -> Result<String, PathError> {
    if relative.len() > MAX_PATH_BYTES {
        return Err(PathError::TooLong);
    }
    if relative.contains('\0') {
        return Err(PathError::Nul);
    }
    if relative.starts_with('/') {
        return Err(PathError::Absolute);
    }
    if relative.is_empty() {
        return Ok(SHARED_MOUNT.to_string());
    }
    if relative
        .split('/')
        .any(|part| matches!(part, "" | "." | ".."))
    {
        return Err(PathError::Traversal);
    }
    Ok(format!("{SHARED_MOUNT}/{relative}"))
}

#[cfg(test)]
mod tests {
    use super::{guest_path, PathError};

    #[test]
    fn relative_paths_stay_under_the_mount() {
        assert_eq!(guest_path("").unwrap(), "/shared");
        assert_eq!(guest_path("a/b.txt").unwrap(), "/shared/a/b.txt");
        assert_eq!(guest_path("..a/b..").unwrap(), "/shared/..a/b..");
    }

    #[test]
    fn escapes_are_refused() {
        assert_eq!(guest_path("/etc/passwd"), Err(PathError::Absolute));
        for bad in ["..", "../x", "a/../../x", "a//b", "a/", "./a", "a/."] {
            assert_eq!(guest_path(bad), Err(PathError::Traversal), "{bad}");
        }
        assert_eq!(guest_path("a\0b"), Err(PathError::Nul));
        assert_eq!(guest_path(&"a".repeat(4097)), Err(PathError::TooLong));
    }
}
