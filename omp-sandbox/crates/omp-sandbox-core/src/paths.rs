//! Host paths the sandbox may touch. A workspace bind mount and a seed source must be absolute,
//! exist, resolve (after symlinks) strictly inside an allowlisted root, and be directories.
//! Port of src/core/paths.ts.
use std::collections::BTreeSet;
use std::fs::File;
use std::io::Read;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};

use crate::config::root;

/// Largest single file a seed copy takes: each one is held in memory on its way through the VM.
const MAX_SEED_FILE: u64 = 64 << 20;
/// Deepest folder nesting a seed source may have.
const MAX_SEED_DEPTH: usize = 64;

#[derive(Debug)]
pub struct PathRefused(pub String);

impl std::fmt::Display for PathRefused {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}", self.0)
    }
}
impl std::error::Error for PathRefused {}

/// Roots a per-job worktree may live under. Colon-separated override: OMP_SANDBOX_WORKSPACE_ROOTS.
pub fn workspace_roots() -> Vec<String> {
    std::env::var("OMP_SANDBOX_WORKSPACE_ROOTS")
        .unwrap_or_else(|_| "/workspace/omes-bot-wt".into())
        .split(':')
        .filter(|s| !s.is_empty())
        .map(|s| s.to_string())
        .collect()
}

/// Roots a seed fixture may come from: this package's fixtures, plus the workspace roots.
pub fn seed_roots() -> Vec<String> {
    let mut v = vec![root()
        .join("tests")
        .join("fixtures")
        .to_string_lossy()
        .into_owned()];
    v.extend(workspace_roots());
    v
}

/// Never copied into a sandbox: VCS metadata, virtualenvs, installed node deps.
pub fn seed_skip() -> BTreeSet<&'static str> {
    [".git", ".venv", "node_modules"].into_iter().collect()
}

fn relative_path(from: &Path, to: &Path) -> Option<PathBuf> {
    // Lexical relative computation on canonical paths (both are real paths at call sites).
    let from_c: Vec<_> = from.components().collect();
    let to_c: Vec<_> = to.components().collect();
    let mut i = 0;
    while i < from_c.len() && i < to_c.len() && from_c[i] == to_c[i] {
        i += 1;
    }
    let mut out = PathBuf::new();
    for _ in i..from_c.len() {
        out.push("..");
    }
    for c in &to_c[i..] {
        out.push(c.as_os_str());
    }
    Some(out)
}

/// Resolve `p` to its real path if it is an absolute directory strictly under one of `roots`; refuse otherwise.
pub fn allowed_dir(
    p: &serde_json::Value,
    roots: &[String],
    what: &str,
) -> Result<String, PathRefused> {
    let p = match p.as_str() {
        Some(s) if !s.is_empty() => s,
        _ => return Err(PathRefused(format!("{what} must be a non-empty string"))),
    };
    if p.contains('\0') {
        return Err(PathRefused(format!("{what} contains a NUL byte")));
    }
    if !Path::new(p).is_absolute() {
        return Err(PathRefused(format!("{what} must be an absolute path")));
    }
    if p.split('/').any(|c| c == "..") {
        return Err(PathRefused(format!("{what} must not contain '..'")));
    }
    let real = match std::fs::canonicalize(p) {
        Ok(r) => r.to_string_lossy().into_owned(),
        Err(_) => return Err(PathRefused(format!("{what} does not exist"))),
    };
    match std::fs::metadata(&real) {
        Ok(m) if m.is_dir() => {}
        _ => return Err(PathRefused(format!("{what} is not a directory"))),
    }
    for root in roots {
        let rr = match std::fs::canonicalize(root) {
            Ok(r) => r,
            Err(_) => continue,
        };
        if let Some(rel) = relative_path(&rr, Path::new(&real)) {
            let rels = rel.to_string_lossy().into_owned();
            if !rels.is_empty()
                && rels != ".."
                && !rels.starts_with("../")
                && !Path::new(&rels).is_absolute()
            {
                return Ok(real);
            }
        }
    }
    Err(PathRefused(format!(
        "{what} is not under an allowlisted root ({})",
        roots.join(", ")
    )))
}

/// A checked workspace directory held open, so a mount uses the directory that was checked, not whatever its name now points to.
pub struct PinnedDir {
    pub path: String,
    pub fd: i32,
    pub dev: u64,
    pub ino: u64,
    file: Option<File>,
}

/// Open the allowlist-resolved directory `real` without following a link and confirm the descriptor is that exact
/// directory (its /proc path, else its real path, still equals `real`).
pub fn pin_dir(real: &str, what: &str) -> Result<PinnedDir, PathRefused> {
    // O_CLOEXEC: an inherited descriptor to a host folder is a way out of a sandbox; only the launcher that
    // binds it gets it, explicitly.
    let fd = unsafe {
        libc::open(
            std::ffi::CString::new(real).unwrap().as_ptr(),
            libc::O_RDONLY | libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC,
        )
    };
    if fd < 0 {
        let e = std::io::Error::last_os_error();
        let why = if e.raw_os_error() == Some(libc::ELOOP) {
            "replaced by a symlink"
        } else {
            "cannot be opened"
        };
        return Err(PathRefused(format!(
            "{what} changed since it was checked ({why})"
        )));
    }
    let file = unsafe { File::from_raw_fd(fd) };
    let result = (|| {
        let st = file.metadata().map_err(|_| {
            PathRefused(format!(
                "{what} changed since it was checked (now resolves elsewhere)"
            ))
        })?;
        let w = std::fs::read_link(format!("/proc/self/fd/{fd}")).ok();
        let same = match w {
            Some(w) => w.to_string_lossy() == real,
            None => match std::fs::canonicalize(real) {
                Ok(r) => {
                    let rm = std::fs::metadata(&r).ok();
                    r.to_string_lossy() == real
                        && rm
                            .map(|m| m.ino() == st.ino() && m.dev() == st.dev())
                            .unwrap_or(false)
                }
                Err(_) => false,
            },
        };
        if !same || !st.is_dir() {
            return Err(PathRefused(format!(
                "{what} changed since it was checked (now resolves elsewhere)"
            )));
        }
        Ok(PinnedDir {
            path: real.to_string(),
            fd,
            dev: st.dev(),
            ino: st.ino(),
            file: None,
        })
    })();
    match result {
        Ok(mut pin) => {
            pin.file = Some(file);
            Ok(pin)
        }
        Err(e) => Err(e),
    }
}

use std::os::unix::io::FromRawFd;

/// Whether the name of a pinned directory still leads, link-free, to the same directory.
pub fn pin_still_named(pin: &PinnedDir) -> bool {
    match std::fs::symlink_metadata(&pin.path) {
        Ok(st) => {
            !st.file_type().is_symlink()
                && std::fs::canonicalize(&pin.path)
                    .map(|r| r.to_string_lossy() == pin.path)
                    .unwrap_or(false)
                && st.ino() == pin.ino
                && st.dev() == pin.dev
        }
        Err(_) => false,
    }
}

/// A host path that reaches the pinned directory itself, not whatever its name points to now.
pub fn pinned_path(pin: &PinnedDir) -> Result<String, PathRefused> {
    let via_fd = format!("/proc/self/fd/{}", pin.fd);
    if let Ok(st) = std::fs::metadata(&via_fd) {
        if st.ino() == pin.ino && st.dev() == pin.dev {
            return Ok(via_fd);
        }
    }
    if pin_still_named(pin) {
        return Ok(pin.path.clone());
    }
    Err(PathRefused(
        "workspace_host_path changed since it was checked".into(),
    ))
}

pub fn unpin_dir(pin: Option<PinnedDir>) {
    drop(pin);
}

/// Files to seed from `src`. Path-only entries: bytes are read at copy time, never buffered here.
/// Skips SEED_SKIP names at any depth and every symlink. An unreadable folder is an error: seeding without it
/// would commit a silently incomplete tree.
pub fn seed_files(src: &str) -> Result<(Vec<(String, String)>, Vec<String>), PathRefused> {
    let mut files: Vec<(String, String)> = Vec::new();
    let mut skipped: Vec<String> = Vec::new();
    fn walk(
        src: &str,
        dir: &str,
        depth: usize,
        files: &mut Vec<(String, String)>,
        skipped: &mut Vec<String>,
    ) -> Result<(), PathRefused> {
        if depth > MAX_SEED_DEPTH {
            return Err(PathRefused(format!(
                "seed folder {dir}: nested deeper than {MAX_SEED_DEPTH}"
            )));
        }
        let full = if dir.is_empty() {
            src.to_string()
        } else {
            format!("{src}/{dir}")
        };
        let unreadable =
            |e: std::io::Error| PathRefused(format!("seed folder {full}: cannot be read: {e}"));
        let mut names: Vec<String> = Vec::new();
        for e in std::fs::read_dir(&full).map_err(unreadable)? {
            names.push(
                e.map_err(unreadable)?
                    .file_name()
                    .to_string_lossy()
                    .into_owned(),
            );
        }
        names.sort();
        for name in names {
            let rel = if dir.is_empty() {
                name.clone()
            } else {
                format!("{dir}/{name}")
            };
            if seed_skip().contains(name.as_str()) {
                skipped.push(rel);
                continue;
            }
            let p = format!("{src}/{rel}");
            match std::fs::symlink_metadata(&p) {
                Ok(st) => {
                    if st.file_type().is_symlink() {
                        skipped.push(rel);
                    } else if st.is_dir() {
                        walk(src, &rel, depth + 1, files, skipped)?;
                    } else if st.is_file() {
                        files.push((rel, p));
                    } else {
                        skipped.push(rel);
                    }
                }
                // Gone since the listing (or a name that is not UTF-8).
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => skipped.push(rel),
                // E.g. a folder that lists but cannot be entered.
                Err(e) => {
                    return Err(PathRefused(format!(
                        "seed entry {rel}: cannot be read: {e}"
                    )))
                }
            }
        }
        Ok(())
    }
    walk(src, "", 0, &mut files, &mut skipped)?;
    Ok((files, skipped))
}

/// Read one seed file's bytes at copy time without following a link swapped in since the walk.
pub fn read_seed_file(src: &str, rel: &str) -> Result<Vec<u8>, PathRefused> {
    let parts: Vec<&str> = rel.split('/').collect();
    if parts
        .iter()
        .any(|p| p.is_empty() || *p == "." || *p == "..")
    {
        return Err(PathRefused(format!("seed file {rel}: bad relative path")));
    }
    for i in 1..parts.len() {
        let d = Path::new(src).join(parts[..i].iter().collect::<PathBuf>());
        match std::fs::symlink_metadata(&d) {
            Ok(st) if !st.file_type().is_symlink() && st.is_dir() => {}
            _ => {
                return Err(PathRefused(format!(
                    "seed file {rel}: a parent folder changed since the walk"
                )))
            }
        }
    }
    let want = Path::new(src).join(rel);
    let fd = unsafe {
        libc::open(
            std::ffi::CString::new(want.as_os_str().as_bytes())
                .unwrap()
                .as_ptr(),
            libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_NONBLOCK,
        )
    };
    if fd < 0 {
        let e = std::io::Error::last_os_error();
        let why = if e.raw_os_error() == Some(libc::ELOOP) {
            "replaced by a symlink"
        } else {
            "cannot be opened"
        };
        return Err(PathRefused(format!(
            "seed file {rel}: {why} since the walk"
        )));
    }
    let mut file = unsafe { File::from_raw_fd(fd) };
    let st = match file.metadata() {
        Ok(m) => m,
        Err(_) => {
            return Err(PathRefused(format!(
                "seed file {rel}: no longer a regular file"
            )))
        }
    };
    if !st.is_file() {
        return Err(PathRefused(format!(
            "seed file {rel}: no longer a regular file"
        )));
    }
    let w = std::fs::read_link(format!("/proc/self/fd/{fd}")).ok();
    let bad = match w {
        Some(w) => w != want,
        None => match std::fs::canonicalize(&want) {
            Ok(r) => {
                let rm = std::fs::metadata(&r).ok();
                r != want
                    || rm
                        .map(|m| m.ino() != st.ino() || m.dev() != st.dev())
                        .unwrap_or(true)
            }
            Err(_) => true,
        },
    };
    if bad {
        return Err(PathRefused(format!(
            "seed file {rel}: resolves outside the seed source"
        )));
    }
    let too_big = || {
        PathRefused(format!(
            "seed file {rel}: larger than {MAX_SEED_FILE} bytes"
        ))
    };
    if st.size() > MAX_SEED_FILE {
        return Err(too_big());
    }
    let mut buf = Vec::with_capacity(st.size() as usize);
    // One past the cap, so a file that grew since the stat is caught too.
    (&mut file)
        .take(MAX_SEED_FILE + 1)
        .read_to_end(&mut buf)
        .map_err(|e| PathRefused(format!("seed file {rel}: read failed: {e}")))?;
    if buf.len() as u64 > MAX_SEED_FILE {
        return Err(too_big());
    }
    Ok(buf)
}

/// The VM filesystem calls the seed copy uses (the vm-shim's filesystem, or a fake in tests).
pub trait SeedFs {
    fn mkdir(&mut self, p: &str) -> Result<(), String>;
    fn write_file(&mut self, p: &str, data: &[u8]) -> Result<(), String>;
}

/// Copy `src` (allowlist-resolved) into `dest` on `fs` one file at a time as raw bytes; nothing is buffered beyond one file.
pub fn copy_seed(
    src: &str,
    dest: &str,
    fs: &mut dyn SeedFs,
) -> Result<serde_json::Value, Box<dyn std::error::Error>> {
    let (files, skipped) = seed_files(src)?;
    let mut bytes = 0usize;
    let mut rels = Vec::new();
    for (rel, _) in &files {
        if let Some(i) = rel.rfind('/') {
            let dir = &rel[..i];
            let _ = fs.mkdir(&format!("{dest}/{dir}"));
        }
        // Read after every await-equivalent: another job may edit `src` while the copy waits on the VM.
        let data = read_seed_file(src, rel)?;
        bytes += data.len();
        fs.write_file(&format!("{dest}/{rel}"), &data)
            .map_err(|e| -> Box<dyn std::error::Error> { e.into() })?;
        rels.push(rel.clone());
    }
    Ok(serde_json::json!({"files": rels, "skipped": skipped, "bytes": bytes}))
}
