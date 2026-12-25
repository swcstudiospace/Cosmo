//! Workspace file access that cannot be led outside its root.
//!
//! A path is a root and a list of names. Each name is opened from the directory before it without
//! following a symlink, and the last step acts relative to that open directory. A rename racing
//! with a call (the jailed shell shares the workspace) changes what the call finds, never where it
//! goes. All calls block on the disk, so they run on dirty IO schedulers.

use std::ffi::{CStr, CString};
use std::fs::{File, Permissions};
use std::io::{self, Read, Write};
use std::os::fd::{AsRawFd, FromRawFd, IntoRawFd, OwnedFd, RawFd};
use std::os::unix::fs::PermissionsExt;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Once;
use std::time::{SystemTime, UNIX_EPOCH};

use libc::c_int;
use rustler::{Atom, Binary, Env, NifTaggedEnum};

/// The most entries of one directory that are of use. A listing gives one more when there are
/// more, so that the caller can tell.
const MAX_LISTED: usize = 100_000;

mod atoms {
    rustler::atoms! { done, directory, symlink, regular, other }
}

#[derive(Debug, NifTaggedEnum)]
pub enum Fault {
    Symlink,
    NotDirectory,
    NotRegular,
    Exists,
    Changed,
    TooLarge(u64),
    Io(String),
}

impl From<io::Error> for Fault {
    fn from(error: io::Error) -> Self {
        Fault::Io(error.to_string())
    }
}

/// One name of a path: nothing that could step anywhere but into the directory it is opened from.
fn name(bytes: &[u8]) -> Result<CString, Fault> {
    if matches!(bytes, b"" | b"." | b"..") || bytes.contains(&b'/') {
        return Err(Fault::Io("not a file name".into()));
    }
    CString::new(bytes).map_err(|_| Fault::Io("not a file name".into()))
}

fn check(result: c_int) -> io::Result<c_int> {
    if result < 0 {
        Err(io::Error::last_os_error())
    } else {
        Ok(result)
    }
}

fn open_at(dir: RawFd, name: &CStr, flags: c_int) -> io::Result<OwnedFd> {
    let mode: libc::c_uint = 0o600;
    // SAFETY: `name` is NUL-terminated, and a descriptor that `openat` returns is ours alone.
    unsafe {
        let fd = check(libc::openat(
            dir,
            name.as_ptr(),
            flags | libc::O_CLOEXEC,
            mode,
        ))?;
        Ok(OwnedFd::from_raw_fd(fd))
    }
}

fn stat_at(dir: RawFd, name: &CStr) -> io::Result<libc::stat> {
    // SAFETY: `stat` is plain data that `fstatat` fills before it is read.
    unsafe {
        let mut stat: libc::stat = std::mem::zeroed();
        check(libc::fstatat(
            dir,
            name.as_ptr(),
            &mut stat,
            libc::AT_SYMLINK_NOFOLLOW,
        ))?;
        Ok(stat)
    }
}

#[allow(clippy::unnecessary_cast)] // `mode_t` is narrower than `u32` on some systems.
fn file_type(stat: &libc::stat) -> u32 {
    stat.st_mode as u32 & libc::S_IFMT as u32
}

#[allow(clippy::unnecessary_cast)]
fn is_symlink(dir: RawFd, name: &CStr) -> bool {
    stat_at(dir, name).is_ok_and(|stat| file_type(&stat) == libc::S_IFLNK as u32)
}

fn open_dir(dir: RawFd, name: &CStr) -> Result<OwnedFd, Fault> {
    open_at(
        dir,
        name,
        libc::O_RDONLY | libc::O_DIRECTORY | libc::O_NOFOLLOW,
    )
    .map_err(|error| match error.raw_os_error() {
        Some(libc::ENOTDIR | libc::ELOOP) if is_symlink(dir, name) => Fault::Symlink,
        Some(libc::ENOTDIR) => Fault::NotDirectory,
        _ => error.into(),
    })
}

/// The directory `parts` names under `root`, making what is missing when `create` is set. The
/// root is the operator's own setting, so it alone may be reached through a symlink.
fn walk(root: &[u8], parts: &[Binary], create: bool) -> Result<OwnedFd, Fault> {
    let root = CString::new(root).map_err(|_| Fault::Io("not a file name".into()))?;
    let mut dir = open_at(libc::AT_FDCWD, &root, libc::O_RDONLY | libc::O_DIRECTORY)?;
    for part in parts {
        let part = name(part.as_slice())?;
        if create {
            // SAFETY: `part` is NUL-terminated.
            let made = check(unsafe { libc::mkdirat(dir.as_raw_fd(), part.as_ptr(), 0o755) });
            match made {
                Err(error) if error.kind() != io::ErrorKind::AlreadyExists => {
                    return Err(error.into())
                }
                _ => {}
            }
        }
        dir = open_dir(dir.as_raw_fd(), &part)?;
    }
    Ok(dir)
}

/// The open parent directory of the file `parts` names, and its name there.
fn parent(root: &[u8], parts: &[Binary], create: bool) -> Result<(OwnedFd, CString), Fault> {
    let (last, dirs) = parts.split_last().ok_or(Fault::NotRegular)?;
    let last = name(last.as_slice())?;
    Ok((walk(root, dirs, create)?, last))
}

/// A whole regular file of at most `max` bytes, and its permission bits.
fn read_at(dir: RawFd, name: &CStr, max: u64) -> Result<(Vec<u8>, u32), Fault> {
    // Non-blocking, so that opening a fifo does not wait for a writer.
    let fd = open_at(
        dir,
        name,
        libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_NONBLOCK,
    )
    .map_err(|error| match error.raw_os_error() {
        Some(libc::ELOOP) => Fault::Symlink,
        _ => error.into(),
    })?;
    let file = File::from(fd);
    let meta = file.metadata()?;
    if !meta.is_file() {
        return Err(Fault::NotRegular);
    }
    if meta.len() > max {
        return Err(Fault::TooLarge(meta.len()));
    }
    let mut data = Vec::with_capacity(meta.len() as usize);
    // One byte more than allowed tells a file that grew since its size was taken.
    file.take(max + 1).read_to_end(&mut data)?;
    if data.len() as u64 > max {
        return Err(Fault::TooLarge(data.len() as u64));
    }
    Ok((data, meta.permissions().mode() & 0o7777))
}

/// A new file beside its destination, removed when dropped unless it was renamed away.
struct Temp<'a> {
    dir: &'a OwnedFd,
    name: CString,
}

impl<'a> Temp<'a> {
    fn write(dir: &'a OwnedFd, content: &[u8], mode: u32) -> Result<Self, Fault> {
        static COUNT: AtomicU64 = AtomicU64::new(0);
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_or(0, |since| since.as_nanos());
        let name = format!(
            ".cosmo-tmp-{}-{}-{nanos:x}",
            std::process::id(),
            COUNT.fetch_add(1, Ordering::Relaxed)
        );
        let name = CString::new(name).map_err(|_| Fault::Io("not a file name".into()))?;
        let fd = open_at(
            dir.as_raw_fd(),
            &name,
            libc::O_WRONLY | libc::O_CREAT | libc::O_EXCL | libc::O_NOFOLLOW,
        )?;
        let temp = Temp { dir, name };
        let mut file = File::from(fd);
        file.write_all(content)?;
        file.set_permissions(Permissions::from_mode(mode))?;
        Ok(temp)
    }
}

impl Drop for Temp<'_> {
    fn drop(&mut self) {
        // SAFETY: the name is NUL-terminated; a name already renamed away is just not found.
        unsafe { libc::unlinkat(self.dir.as_raw_fd(), self.name.as_ptr(), 0) };
    }
}

/// `{:ok, {data, mode}}` of a regular file of at most `max` bytes.
#[rustler::nif(schedule = "DirtyIo")]
fn fs_read<'a>(
    env: Env<'a>,
    root: Binary,
    parts: Vec<Binary>,
    max: u64,
) -> Result<(Binary<'a>, u32), Fault> {
    let (dir, last) = parent(root.as_slice(), &parts, false)?;
    let (data, mode) = read_at(dir.as_raw_fd(), &last, max)?;
    Ok((crate::binary(env, &data), mode))
}

/// `{:ok, [{name, kind, size}]}` of a directory, in no particular order.
#[rustler::nif(schedule = "DirtyIo")]
#[allow(clippy::unnecessary_cast)]
fn fs_list<'a>(
    env: Env<'a>,
    root: Binary,
    parts: Vec<Binary>,
) -> Result<Vec<(Binary<'a>, Atom, u64)>, Fault> {
    let fd = walk(root.as_slice(), &parts, false)?.into_raw_fd();
    // SAFETY: the stream takes over `fd`, which is closed with it; on failure it is closed here.
    let stream = unsafe { libc::fdopendir(fd) };
    if stream.is_null() {
        let error = io::Error::last_os_error();
        // SAFETY: `fd` was not taken over.
        unsafe { libc::close(fd) };
        return Err(error.into());
    }

    let mut entries = Vec::new();
    while entries.len() <= MAX_LISTED {
        // `readdir` returns null both at the end and on an error; only an error sets `errno`.
        // SAFETY: `errno` is this thread's own.
        unsafe { *libc::__errno_location() = 0 };
        // SAFETY: the stream is open and used by this thread alone.
        let entry = unsafe { libc::readdir(stream) };
        if entry.is_null() {
            let error = io::Error::last_os_error();
            if error.raw_os_error() == Some(0) {
                break;
            }
            // SAFETY: the stream is open and not used again.
            unsafe { libc::closedir(stream) };
            return Err(error.into());
        }
        // SAFETY: `d_name` is NUL-terminated and lives until the next `readdir`.
        let name = unsafe { CStr::from_ptr((*entry).d_name.as_ptr()) };
        if matches!(name.to_bytes(), b"." | b"..") {
            continue;
        }
        // An entry that has gone since it was listed is left out.
        let Ok(stat) = stat_at(fd, name) else {
            continue;
        };
        let kind = match file_type(&stat) {
            t if t == libc::S_IFDIR as u32 => atoms::directory(),
            t if t == libc::S_IFLNK as u32 => atoms::symlink(),
            t if t == libc::S_IFREG as u32 => atoms::regular(),
            _ => atoms::other(),
        };
        entries.push((
            crate::binary(env, name.to_bytes()),
            kind,
            stat.st_size as u64,
        ));
    }
    // SAFETY: the stream is open and not used again.
    unsafe { libc::closedir(stream) };
    Ok(entries)
}

/// Creates a file, and the directories above it. An existing name is never overwritten.
#[rustler::nif(schedule = "DirtyIo")]
fn fs_create(root: Binary, parts: Vec<Binary>, content: Binary, mode: u32) -> Result<Atom, Fault> {
    let (dir, last) = parent(root.as_slice(), &parts, true)?;
    let temp = Temp::write(&dir, content.as_slice(), mode)?;
    let fd = dir.as_raw_fd();
    // A hard link fails when the name exists.
    // SAFETY: both names are NUL-terminated.
    let linked = check(unsafe { libc::linkat(fd, temp.name.as_ptr(), fd, last.as_ptr(), 0) });
    match linked {
        Ok(_) => Ok(atoms::done()),
        Err(error) if error.kind() == io::ErrorKind::AlreadyExists => Err(Fault::Exists),
        Err(error) => Err(error.into()),
    }
}

/// Swaps new content in for a file that still holds `expected`. The swap is atomic
/// and the displaced file is checked, so a change made after the first check is put
/// back rather than lost.
#[rustler::nif(schedule = "DirtyIo")]
fn fs_replace(
    root: Binary,
    parts: Vec<Binary>,
    content: Binary,
    mode: u32,
    expected: Binary,
) -> Result<Atom, Fault> {
    let (dir, last) = parent(root.as_slice(), &parts, false)?;
    let temp = Temp::write(&dir, content.as_slice(), mode)?;
    let fd = dir.as_raw_fd();
    // Refused before swapping, so a stale edit never touches the file.
    let unchanged = |name: &CStr| match read_at(fd, name, expected.len() as u64) {
        Ok((data, _)) if data == expected.as_slice() => Ok(()),
        Ok(_) | Err(Fault::TooLarge(_)) => Err(Fault::Changed),
        Err(fault) => Err(fault),
    };
    unchanged(&last)?;
    let exchange = || {
        // SAFETY: both names are NUL-terminated.
        check(unsafe {
            libc::renameat2(
                fd,
                temp.name.as_ptr(),
                fd,
                last.as_ptr(),
                libc::RENAME_EXCHANGE,
            )
        })
    };
    match exchange() {
        Ok(_) => {}
        // A filesystem without exchange: rename over, with only the check above.
        Err(error) if matches!(error.raw_os_error(), Some(libc::EINVAL | libc::ENOSYS)) => {
            // Said once, so that the operator learns of the weaker guarantee.
            static WARNED: Once = Once::new();
            WARNED.call_once(|| {
                eprintln!(
                    "cosmo_native: the workspace filesystem cannot exchange files ({error}); \
                     a write racing an edit may be lost"
                );
            });
            // SAFETY: both names are NUL-terminated.
            check(unsafe { libc::renameat(fd, temp.name.as_ptr(), fd, last.as_ptr()) })?;
            return Ok(atoms::done());
        }
        Err(error) => return Err(error.into()),
    }
    // The temporary name now holds what was displaced.
    if let Err(fault) = unchanged(&temp.name) {
        exchange()?;
        return Err(fault);
    }
    Ok(atoms::done())
}
