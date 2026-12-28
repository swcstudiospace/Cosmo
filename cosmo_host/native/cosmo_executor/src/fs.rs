// Origin: wanda

//! The file requests: read, write, stat and list.

use std::ffi::OsStr;
use std::fs::File;
use std::io::{self, Read, Write};
use std::os::fd::{AsFd, AsRawFd, BorrowedFd, OwnedFd};
use std::os::unix::ffi::{OsStrExt, OsStringExt};
use std::time::{Duration, Instant};

use base64::engine::general_purpose::STANDARD;
use base64::Engine as _;
use serde::de::IgnoredAny;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::cancel::{lock, Cancel};
use crate::frame::base64_data;
use crate::server::Server;
use crate::sys;

const MAX_PATH: usize = 4096;
const DEFAULT_READ: i64 = 256 << 10;
const MAX_READ: i64 = 1 << 20;
/// The largest file that is read or replaced: every read hashes the whole of it.
const MAX_FILE: u64 = 64 << 20;
const MAX_WRITE: usize = 4 << 20;
const DEFAULT_LIST: i64 = 1000;
const MAX_LIST: i64 = 10000;
const ABSENT: &str = "absent";
/// The most names of one directory that a list reads, to give the first of them in order. A larger
/// directory is reported truncated, and what is given of it is not in that order.
const MAX_NAMES: usize = 1 << 18;
/// The most that the sweep for staging files looks at, so that a server starts in good time.
const MAX_SWEPT: usize = 200_000;
const SWEEP_FOR: Duration = Duration::from_secs(2);
/// The most directories below one another that the sweep and a search enter. Each level takes a
/// frame of the stack and a descriptor, and a command can nest directories without end.
pub(crate) const MAX_DEPTH: usize = 128;

#[derive(Serialize, Debug)]
pub(crate) struct Failure {
    pub(crate) code: &'static str,
    pub(crate) message: String,
}

pub(crate) fn fail(code: &'static str, message: impl Into<String>) -> Failure {
    Failure {
        code,
        message: message.into(),
    }
}

/// Reads one request: an object with no field that the request does not name.
pub(crate) fn decode<'a, T: Deserialize<'a>>(frame: &'a [u8], message: &str) -> Result<T, Failure> {
    serde_json::from_slice(frame).map_err(|_| fail("bad_request", message))
}

/// A path relative to the work tree, cleaned by its text, so that "a/../b" is "b" for every
/// request. A path that leads outside the tree, by its text or through a link, is refused when it
/// is opened.
pub(crate) fn clean_path(path: &str) -> Result<String, Failure> {
    if path.is_empty() || path.len() > MAX_PATH || path.contains('\0') {
        return Err(fail(
            "bad_request",
            "the path is empty, too long or holds a null byte",
        ));
    }
    if path.starts_with('/') {
        return Err(fail(
            "outside_tree",
            "the path is not relative to the work tree",
        ));
    }
    let mut parts: Vec<&str> = Vec::new();
    for part in path.split('/') {
        match part {
            "" | "." => {}
            ".." if parts.last().is_some_and(|last| *last != "..") => {
                parts.pop();
            }
            _ => parts.push(part),
        }
    }
    Ok(if parts.is_empty() {
        ".".to_string()
    } else {
        parts.join("/")
    })
}

/// What went wrong, without the paths of the machine.
pub(crate) fn reason(error: &io::Error) -> String {
    let text = error.to_string();
    let text = text.split(" (os error ").next().unwrap_or_default();
    let mut letters = text.chars();
    match letters.next() {
        Some(first) => first.to_lowercase().chain(letters).collect(),
        None => "unknown".to_string(),
    }
}

pub(crate) fn classify(error: io::Error) -> Failure {
    match error.raw_os_error() {
        Some(libc::ENOENT) => fail("not_found", "no such file or directory"),
        Some(libc::EEXIST) => fail("conflict", "the file is already there"),
        Some(libc::EACCES | libc::EPERM) => fail("permission", "permission denied"),
        Some(libc::ENOTDIR) => fail("not_a_directory", "not a directory"),
        Some(libc::EISDIR) => fail("not_a_file", "it is a directory"),
        Some(libc::EXDEV) => fail("outside_tree", "the path leads outside the work tree"),
        _ => {
            // The host is told little, so standard error keeps what happened.
            eprintln!("cosmo-executor: internal error: {error}");
            fail("internal", reason(&error))
        }
    }
}

pub(crate) fn stopped() -> Failure {
    fail("killed", "the request was killed")
}

pub(crate) fn kind(mode: libc::mode_t) -> libc::mode_t {
    mode & libc::S_IFMT
}

/// Checks that an opened file is a regular one.
pub(crate) fn regular(fd: OwnedFd) -> Result<(File, libc::stat), Failure> {
    let stat = sys::fstat(fd.as_raw_fd()).map_err(classify)?;
    if kind(stat.st_mode) != libc::S_IFREG {
        return Err(fail("not_a_file", "not a regular file"));
    }
    Ok((File::from(fd), stat))
}

/// How a file is opened to be read: without waiting on a pipe that has no writer.
pub(crate) const READ_FLAGS: libc::c_int = libc::O_RDONLY | libc::O_NONBLOCK;

fn open_regular(dir: BorrowedFd, path: &str) -> Result<(File, libc::stat), Failure> {
    regular(sys::open_beneath(dir, path.as_bytes(), READ_FLAGS).map_err(classify)?)
}

/// Reads a whole file, gives its hash and size, and passes each piece to `keep` with the offset
/// that the piece starts at.
fn scan(
    cancel: &Cancel,
    file: &mut File,
    mut keep: impl FnMut(u64, &[u8]),
) -> Result<(String, u64), Failure> {
    let mut hash = Sha256::new();
    let mut buffer = vec![0u8; 64 << 10];
    let mut size = 0u64;
    loop {
        if cancel.is_cancelled() {
            return Err(stopped());
        }
        match file.read(&mut buffer) {
            Ok(0) => return Ok((sys::hex(&hash.finalize()), size)),
            Ok(n) => {
                hash.update(&buffer[..n]);
                keep(size, &buffer[..n]);
                size += n as u64;
                if size > MAX_FILE {
                    return Err(fail("too_large", "the file is too large"));
                }
            }
            Err(error) if error.kind() == io::ErrorKind::Interrupted => {}
            Err(error) => return Err(classify(error)),
        }
    }
}

#[derive(Serialize)]
pub(crate) struct ReadResult {
    #[serde(rename = "data_b64", serialize_with = "base64_data")]
    data: Vec<u8>,
    size: u64,
    hash: String,
    eof: bool,
    /// Set for a read by lines.
    #[serde(flatten)]
    window: Option<Window>,
}

/// What a read by lines says of the lines that it gives. The first line is 1.
#[derive(Serialize)]
struct Window {
    from_line: i64,
    lines: usize,
    total_lines: i64,
    /// The one line given is too long for the limit, and only its start is here.
    cut: bool,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ReadRequest {
    #[serde(rename = "id")]
    _id: IgnoredAny,
    #[serde(rename = "op")]
    _op: IgnoredAny,
    path: Option<String>,
    offset: Option<i64>,
    limit: Option<i64>,
    from_line: Option<i64>,
    max_lines: Option<i64>,
}

impl Server {
    pub(crate) fn read(&self, cancel: &Cancel, frame: &[u8]) -> Result<ReadResult, Failure> {
        let request: ReadRequest = decode(frame, "not a read request")?;
        let offset = request.offset.unwrap_or(0);
        let limit = request.limit.unwrap_or(0);
        let from_line = request.from_line.unwrap_or(0);
        let max_lines = request.max_lines.unwrap_or(0);
        if offset < 0 || offset as u64 > MAX_FILE || !(0..=MAX_READ).contains(&limit) {
            return Err(fail("bad_request", "offset or limit is out of range"));
        }
        // From a byte or by lines, not both.
        if from_line < 0
            || max_lines < 0
            || (from_line > 0 && offset > 0)
            || (from_line == 0 && max_lines > 0)
        {
            return Err(fail(
                "bad_request",
                "from_line or max_lines is out of range",
            ));
        }
        let limit = if limit == 0 { DEFAULT_READ } else { limit } as usize;
        let path = clean_path(request.path.as_deref().unwrap_or_default())?;
        let (mut file, _) = open_regular(self.root.as_fd(), &path)?;

        if from_line > 0 {
            return read_lines(cancel, &mut file, from_line, max_lines, limit);
        }
        let (from, to) = (offset as u64, offset as u64 + limit as u64);
        let mut data = Vec::new();
        let (hash, size) = scan(cancel, &mut file, |at, piece| {
            let low = from.saturating_sub(at);
            let high = to.saturating_sub(at).min(piece.len() as u64);
            if low < high {
                data.extend_from_slice(&piece[low as usize..high as usize]);
            }
        })?;
        let eof = from + data.len() as u64 >= size;
        Ok(ReadResult {
            data,
            size,
            hash,
            eof,
            window: None,
        })
    }
}

/// Whole lines of a file from the line `first`, up to `most` of them (0 for no limit of their
/// number) and `limit` bytes. A line ends after its "\n"; the last one may have none.
fn read_lines(
    cancel: &Cancel,
    file: &mut File,
    first: i64,
    most: i64,
    limit: usize,
) -> Result<ReadResult, Failure> {
    let mut data = Vec::new();
    let (mut line, mut total) = (1i64, 0i64);
    let mut offset = 0u64;
    let mut start = None;
    let mut last = b'\n';
    let (hash, size) = scan(cancel, file, |_, piece| {
        last = piece[piece.len() - 1];
        for part in piece.split_inclusive(|byte| *byte == b'\n') {
            if line >= first && (most == 0 || line - first < most) {
                start.get_or_insert(offset);
                // One byte more than the limit shows that there was more.
                let room = limit + 1 - data.len();
                data.extend_from_slice(&part[..part.len().min(room)]);
            }
            offset += part.len() as u64;
            if part.ends_with(b"\n") {
                line += 1;
                total += 1;
            }
        }
    })?;
    if size > 0 && last != b'\n' {
        total += 1;
    }
    let mut cut = false;
    if data.len() > limit {
        if let Some(end) = data[..limit].iter().rposition(|byte| *byte == b'\n') {
            data.truncate(end + 1);
        } else {
            // When only the line's "\n" did not fit, all of the line is here.
            cut = !(data[limit] == b'\n' && data[limit - 1] != b'\r');
            data.truncate(limit);
        }
    }
    let mut lines = data.iter().filter(|byte| **byte == b'\n').count();
    if data.last().is_some_and(|byte| *byte != b'\n') {
        lines += 1;
    }
    let eof = start.is_none_or(|start| start + data.len() as u64 >= size);
    Ok(ReadResult {
        data,
        size,
        hash,
        eof,
        window: Some(Window {
            from_line: first,
            lines,
            total_lines: total,
            cut,
        }),
    })
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct WriteRequest {
    #[serde(rename = "id")]
    _id: IgnoredAny,
    #[serde(rename = "op")]
    _op: IgnoredAny,
    path: Option<String>,
    data_b64: Option<String>,
    expect_hash: Option<String>,
}

#[derive(Serialize)]
pub(crate) struct WriteResult {
    hash: String,
    size: usize,
}

/// A staging file of its own, which is removed with this guard. After a rename there is nothing
/// left under its name, and the removal does nothing.
pub(crate) struct Staged<'a> {
    directory: BorrowedFd<'a>,
    name: String,
}

impl Drop for Staged<'_> {
    fn drop(&mut self) {
        let _ = sys::unlink_at(self.directory, self.name.as_bytes(), false);
    }
}

/// Whether a name is one that `stage` gives a file.
fn is_staging_name(name: &[u8]) -> bool {
    name.strip_prefix(b".cosmo-")
        .and_then(|rest| rest.strip_suffix(b".tmp"))
        .is_some_and(|middle| {
            middle.len() == 24
                && middle
                    .iter()
                    .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(b))
        })
}

/// Writes data to a new file of its own in `directory`.
pub(crate) fn stage<'a>(
    directory: BorrowedFd<'a>,
    data: &[u8],
) -> Result<(File, Staged<'a>), Failure> {
    let random = sys::random::<12>().map_err(|_| fail("internal", "no random bytes"))?;
    let name = format!(".cosmo-{}.tmp", sys::hex(&random));
    let flags = libc::O_WRONLY | libc::O_CREAT | libc::O_EXCL;
    let mut file =
        File::from(sys::open_at(directory, name.as_bytes(), flags, 0o600).map_err(classify)?);
    let staged = Staged { directory, name };
    file.write_all(data)
        .and_then(|()| file.sync_all())
        .map_err(classify)?;
    Ok((file, staged))
}

/// Opens the directory `name` in `directory`, which it makes if it has to. It follows no link.
fn enter(directory: BorrowedFd, name: &str) -> Result<OwnedFd, Failure> {
    let name = name.as_bytes();
    match sys::mkdir_at(directory, name, 0o755) {
        Err(error) if error.raw_os_error() != Some(libc::EEXIST) => return Err(classify(error)),
        _ => {}
    }
    match kind(sys::lstat_at(directory, name).map_err(classify)?.st_mode) {
        libc::S_IFLNK => Err(fail(
            "not_a_file",
            "the path goes through a link: write what it names",
        )),
        libc::S_IFDIR => sys::open_at(
            directory,
            name,
            libc::O_PATH | libc::O_DIRECTORY | libc::O_NOFOLLOW,
            0,
        )
        .map_err(|error| match error.raw_os_error() {
            // Something else was put there since.
            Some(libc::ENOTDIR | libc::ELOOP) => fail("conflict", "the path has changed"),
            _ => classify(error),
        }),
        _ => Err(fail("not_a_directory", "not a directory")),
    }
}

/// Checks what kind of thing is at `path`, without reading it. It gives the file that is to be
/// replaced, or `None` for one that is to be new.
fn look(dir: BorrowedFd, path: &str, hash: &str) -> Result<Option<libc::stat>, Failure> {
    let stat = match sys::open_beneath(dir, path.as_bytes(), libc::O_PATH | libc::O_NOFOLLOW)
        .and_then(|fd| sys::fstat(fd.as_raw_fd()))
    {
        Ok(stat) => stat,
        Err(error) if error.raw_os_error() == Some(libc::ENOENT) => {
            return if hash == ABSENT {
                Ok(None)
            } else {
                Err(fail("conflict", "the file is gone"))
            };
        }
        Err(error) => return Err(classify(error)),
    };
    match kind(stat.st_mode) {
        // A rename would put a file where the link is and leave what it names as it was.
        libc::S_IFLNK => Err(fail(
            "not_a_file",
            "the path is a link: write what it names",
        )),
        libc::S_IFREG if hash == ABSENT => Err(fail("conflict", "the file is already there")),
        libc::S_IFREG => Ok(Some(stat)),
        _ => Err(fail("not_a_file", "not a regular file")),
    }
}

/// `look`, and for a file that is to be replaced also a check that its content has the hash.
fn expect(
    cancel: &Cancel,
    dir: BorrowedFd,
    name: &str,
    hash: &str,
) -> Result<Option<libc::stat>, Failure> {
    let Some(stat) = look(dir, name, hash)? else {
        return Ok(None);
    };
    let (mut file, _) = open_regular(dir, name)?;
    if scan(cancel, &mut file, |_, _| {})?.0 != hash {
        return Err(fail("conflict", "the file has changed"));
    }
    Ok(Some(stat))
}

/// Gives a staged file the permissions of the file that it replaces, and its owner when running as
/// root. The set-id bits are never kept: the content is new, and a set-id program must not run what
/// the model wrote. The mode is set whatever the process's mask takes from a new one.
fn keep(staged: &File, old: Option<&libc::stat>) -> io::Result<()> {
    use std::os::unix::fs::PermissionsExt;
    let mode = match old {
        None => 0o644,
        Some(old) => {
            // SAFETY: no pointers.
            if unsafe { libc::geteuid() } == 0 {
                if let Err(error) =
                    std::os::unix::fs::fchown(staged, Some(old.st_uid), Some(old.st_gid))
                {
                    eprintln!("cosmo-executor: the owner of a file was not kept: {error}");
                }
            }
            old.st_mode & (0o777 | libc::S_ISVTX)
        }
    };
    staged.set_permissions(std::fs::Permissions::from_mode(mode))
}

impl Server {
    /// Opens the directory that is to hold a written file, and makes those on the way that are not
    /// there. It follows no link: the host judges a write by the names in its path, and a link would
    /// hide `.git` behind another name. What is then done in the directory stays in it, whatever a
    /// command puts at those names meanwhile.
    pub(crate) fn parent(&self, directory: &str) -> Result<OwnedFd, Failure> {
        let flags = libc::O_PATH | libc::O_DIRECTORY;
        let mut current = sys::open_beneath(self.root.as_fd(), b".", flags).map_err(classify)?;
        if directory != "." {
            for name in directory.split('/') {
                // A ".." was refused by the look that comes before this.
                if name == ".." {
                    return Err(classify(io::Error::from_raw_os_error(libc::EXDEV)));
                }
                current = enter(current.as_fd(), name)?;
            }
        }
        Ok(current)
    }

    /// Replaces a whole file in one step, only if it is what the caller expects: the file with the
    /// given hash, or no file at all. The new content is on disk before the check, so that little
    /// comes between the check and the replacement. A command that runs at that moment can still
    /// change the file between them.
    pub(crate) fn write(&self, cancel: &Cancel, frame: &[u8]) -> Result<WriteResult, Failure> {
        let invalid = "not a write request";
        let request: WriteRequest = decode(frame, invalid)?;
        let data = request
            .data_b64
            .and_then(|encoded| STANDARD.decode(encoded).ok())
            .ok_or_else(|| fail("bad_request", invalid))?;
        if data.len() > MAX_WRITE {
            return Err(fail("too_large", "the content is too large"));
        }
        let hash = request.expect_hash.unwrap_or_default();
        let is_hash = hash.len() == 64
            && hash
                .bytes()
                .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b));
        if hash != ABSENT && !is_hash {
            return Err(fail(
                "bad_request",
                r#"expect_hash is a SHA-256 in lower-case hex, or "absent""#,
            ));
        }
        let given = request.path.unwrap_or_default();
        let path = clean_path(&given)?;
        // Cleaning drops a last "/" or "/.", which would make a file of what names a directory.
        let last = given.rsplit('/').next().unwrap_or_default();
        if last.is_empty() || last == "." || path == "." || path == ".." {
            return Err(fail("not_a_file", "it is a directory"));
        }

        // One write at a time, so that the hash a write expects is the hash it replaces.
        let _one = lock(&self.writes);

        // A request that is bound to fail makes nothing, not even a directory.
        look(self.root.as_fd(), &path, &hash)?;
        // After the look above, which answers `outside_tree` for a link that leaves the tree.
        let (parent, name) = path.rsplit_once('/').unwrap_or((".", &path));
        let directory = self.parent(parent)?;
        let (file, staged) = stage(directory.as_fd(), &data)?;

        let old = expect(cancel, directory.as_fd(), name, &hash)?;
        keep(&file, old.as_ref()).map_err(classify)?;
        drop(file);

        // The last moment at which a kill leaves the file as it was.
        if cancel.is_cancelled() {
            return Err(stopped());
        }
        // A link fails where a rename would replace a file that a command made just now.
        let replace = if hash == ABSENT {
            sys::link_in
        } else {
            sys::rename_in
        };
        replace(directory.as_fd(), staged.name.as_bytes(), name.as_bytes()).map_err(classify)?;
        // The new name is on disk too before the write is answered, where the file system can do
        // that. The file is replaced by now, so a failure here must not say that it was not.
        let synced = sys::open_at(
            directory.as_fd(),
            b".",
            libc::O_RDONLY | libc::O_DIRECTORY,
            0,
        )
        .and_then(|fd| (self.sync_dir)(&File::from(fd)));
        if let Err(error) = synced {
            eprintln!(
                "cosmo-executor: a file was written, but its directory was not synced: {error}"
            );
        }
        Ok(WriteResult {
            hash: sys::hex(&Sha256::digest(&data)),
            size: data.len(),
        })
    }
}

#[derive(Serialize)]
pub(crate) struct Entry {
    #[serde(skip_serializing_if = "String::is_empty")]
    name: String,
    kind: &'static str,
    size: i64,
    mode: String,
}

fn describe(name: String, stat: &libc::stat) -> Entry {
    Entry {
        name,
        kind: match kind(stat.st_mode) {
            libc::S_IFREG => "file",
            libc::S_IFDIR => "directory",
            libc::S_IFLNK => "link",
            _ => "other",
        },
        size: stat.st_size,
        mode: format!("{:04o}", stat.st_mode & 0o777),
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct StatRequest {
    #[serde(rename = "id")]
    _id: IgnoredAny,
    #[serde(rename = "op")]
    _op: IgnoredAny,
    path: Option<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ListRequest {
    #[serde(rename = "id")]
    _id: IgnoredAny,
    #[serde(rename = "op")]
    _op: IgnoredAny,
    path: Option<String>,
    limit: Option<i64>,
}

#[derive(Serialize)]
pub(crate) struct ListResult {
    entries: Vec<Entry>,
    truncated: bool,
    /// How many names are left out as not UTF-8: JSON would give the host another name.
    skipped: usize,
}

/// The names in an opened directory, at most `most` of them.
pub(crate) fn names(directory: BorrowedFd, most: usize) -> io::Result<Vec<Vec<u8>>> {
    // Read through /proc, so that it is the opened directory whatever its name leads to by now.
    let path = format!("/proc/self/fd/{}", directory.as_raw_fd());
    std::fs::read_dir(OsStr::from_bytes(path.as_bytes()))?
        .take(most)
        .map(|entry| entry.map(|entry| entry.file_name().into_vec()))
        .collect()
}

impl Server {
    /// Describes what is at a path. A link is described itself, not what it names.
    pub(crate) fn stat(&self, cancel: &Cancel, frame: &[u8]) -> Result<Entry, Failure> {
        let request: StatRequest = decode(frame, "not a stat request")?;
        let path = clean_path(request.path.as_deref().unwrap_or_default())?;
        if cancel.is_cancelled() {
            return Err(stopped());
        }
        let flags = libc::O_PATH | libc::O_NOFOLLOW;
        let stat = sys::open_beneath(self.root.as_fd(), path.as_bytes(), flags)
            .and_then(|fd| sys::fstat(fd.as_raw_fd()))
            .map_err(classify)?;
        Ok(describe(String::new(), &stat))
    }

    /// The entries of a directory by name. With more than the limit, the first of them.
    pub(crate) fn list(&self, cancel: &Cancel, frame: &[u8]) -> Result<ListResult, Failure> {
        let invalid = "not a list request";
        let request: ListRequest = decode(frame, invalid)?;
        let limit = request.limit.unwrap_or(0);
        if !(0..=MAX_LIST).contains(&limit) {
            return Err(fail("bad_request", invalid));
        }
        let limit = if limit == 0 { DEFAULT_LIST } else { limit } as usize;
        let path = clean_path(request.path.as_deref().unwrap_or_default())?;
        let flags = libc::O_RDONLY | libc::O_DIRECTORY | libc::O_NONBLOCK;
        let directory =
            sys::open_beneath(self.root.as_fd(), path.as_bytes(), flags).map_err(classify)?;

        let found = names(directory.as_fd(), MAX_NAMES + 1).map_err(classify)?;
        let mut truncated = found.len() > MAX_NAMES;
        let all = found.len();
        let mut names: Vec<String> = found
            .into_iter()
            .filter_map(|name| String::from_utf8(name).ok())
            .collect();
        let skipped = all - names.len();
        names.sort_unstable();
        if names.len() > limit {
            names.truncate(limit);
            truncated = true;
        }
        let mut entries = Vec::with_capacity(names.len());
        for name in names {
            if cancel.is_cancelled() {
                return Err(stopped());
            }
            // One that went away meanwhile is left out.
            if let Ok(stat) = sys::lstat_at(directory.as_fd(), name.as_bytes()) {
                entries.push(describe(name, &stat));
            }
        }
        Ok(ListResult {
            entries,
            truncated,
            skipped,
        })
    }

    /// Removes the staging files that an executor which was killed in a write left in the tree. It
    /// is for the start of a server, before any write of its own.
    pub(crate) fn sweep(&self) {
        // Bounded in time too: it runs before the host is greeted, which does not wait long for it.
        let mut left = MAX_SWEPT;
        let deadline = Instant::now() + SWEEP_FOR;
        let flags = libc::O_RDONLY | libc::O_DIRECTORY;
        if let Ok(root) = sys::open_beneath(self.root.as_fd(), b".", flags) {
            sweep_directory(root, 0, &mut left, deadline);
        }
    }
}

/// What cannot be read is left as it is, and no permission is changed to reach it.
fn sweep_directory(directory: OwnedFd, depth: usize, left: &mut usize, deadline: Instant) {
    let Ok(found) = names(directory.as_fd(), *left) else {
        return;
    };
    for name in found {
        if *left == 0 || Instant::now() > deadline {
            return;
        }
        *left -= 1;
        let Ok(stat) = sys::lstat_at(directory.as_fd(), &name) else {
            continue;
        };
        match kind(stat.st_mode) {
            libc::S_IFDIR if name != b".git" && depth < MAX_DEPTH => {
                let flags = libc::O_RDONLY | libc::O_DIRECTORY | libc::O_NOFOLLOW;
                if let Ok(below) = sys::open_at(directory.as_fd(), &name, flags, 0) {
                    sweep_directory(below, depth + 1, left, deadline);
                }
            }
            libc::S_IFREG if is_staging_name(&name) => {
                if let Err(error) = sys::unlink_at(directory.as_fd(), &name, false) {
                    eprintln!("cosmo-executor: a staging file was not removed: {error}");
                }
            }
            _ => {}
        }
    }
}
