// Origin: wanda

//! The system calls that the standard library does not give.

use std::ffi::CString;
use std::io;
use std::os::fd::{AsRawFd, BorrowedFd, FromRawFd, OwnedFd, RawFd};
use std::time::{Duration, Instant};

fn checked(result: libc::c_int) -> io::Result<libc::c_int> {
    if result < 0 {
        Err(io::Error::last_os_error())
    } else {
        Ok(result)
    }
}

fn owned(result: libc::c_int) -> io::Result<OwnedFd> {
    // SAFETY: a descriptor that a call has just given is nobody else's.
    checked(result).map(|fd| unsafe { OwnedFd::from_raw_fd(fd) })
}

fn c(bytes: &[u8]) -> io::Result<CString> {
    CString::new(bytes).map_err(|_| io::Error::from_raw_os_error(libc::EINVAL))
}

#[repr(C)]
struct OpenHow {
    flags: u64,
    mode: u64,
    resolve: u64,
}

const RESOLVE_NO_XDEV: u64 = 0x01;
const RESOLVE_NO_MAGICLINKS: u64 = 0x02;
const RESOLVE_BENEATH: u64 = 0x08;

/// Opens `path` below `dir`. A path that leaves it, by `..`, by an absolute link or by a relative
/// one, fails with `EXDEV`, whatever is renamed meanwhile.
pub(crate) fn open_beneath(
    dir: BorrowedFd,
    path: &[u8],
    flags: libc::c_int,
) -> io::Result<OwnedFd> {
    open_resolved(dir, path, flags, 0)
}

/// `open_beneath` that also fails with `EXDEV` where the path enters another mount, a bind mount of
/// the same file system included.
pub(crate) fn open_on_mount(
    dir: BorrowedFd,
    path: &[u8],
    flags: libc::c_int,
) -> io::Result<OwnedFd> {
    open_resolved(dir, path, flags, RESOLVE_NO_XDEV)
}

fn open_resolved(
    dir: BorrowedFd,
    path: &[u8],
    flags: libc::c_int,
    resolve: u64,
) -> io::Result<OwnedFd> {
    let path = c(path)?;
    let how = OpenHow {
        flags: (flags | libc::O_CLOEXEC) as u64,
        mode: 0,
        resolve: RESOLVE_BENEATH | RESOLVE_NO_MAGICLINKS | resolve,
    };
    let mut tries = 0;
    loop {
        // SAFETY: the path ends in a null byte, and `how` is the size that is given.
        let result = unsafe {
            libc::syscall(
                libc::SYS_openat2,
                dir.as_raw_fd(),
                path.as_ptr(),
                &how as *const OpenHow,
                std::mem::size_of::<OpenHow>(),
            )
        };
        match owned(result as libc::c_int) {
            // The kernel could not be sure of a ".." while something was renamed.
            Err(error) if error.raw_os_error() == Some(libc::EAGAIN) && tries < 128 => tries += 1,
            done => return done,
        }
    }
}

pub(crate) fn open_at(
    dir: BorrowedFd,
    name: &[u8],
    flags: libc::c_int,
    mode: libc::mode_t,
) -> io::Result<OwnedFd> {
    let name = c(name)?;
    // SAFETY: the name ends in a null byte.
    owned(unsafe {
        libc::openat(
            dir.as_raw_fd(),
            name.as_ptr(),
            flags | libc::O_CLOEXEC,
            mode as libc::c_uint,
        )
    })
}

pub(crate) fn fstat(fd: RawFd) -> io::Result<libc::stat> {
    // SAFETY: the call fills the whole of the structure when it succeeds.
    unsafe {
        let mut stat = std::mem::zeroed();
        checked(libc::fstat(fd, &mut stat))?;
        Ok(stat)
    }
}

/// What is at `name` in `dir`. A link is described itself.
pub(crate) fn lstat_at(dir: BorrowedFd, name: &[u8]) -> io::Result<libc::stat> {
    let name = c(name)?;
    // SAFETY: as for fstat, and the name ends in a null byte.
    unsafe {
        let mut stat = std::mem::zeroed();
        checked(libc::fstatat(
            dir.as_raw_fd(),
            name.as_ptr(),
            &mut stat,
            libc::AT_SYMLINK_NOFOLLOW,
        ))?;
        Ok(stat)
    }
}

pub(crate) fn mkdir_at(dir: BorrowedFd, name: &[u8], mode: libc::mode_t) -> io::Result<()> {
    let name = c(name)?;
    // SAFETY: the name ends in a null byte.
    checked(unsafe { libc::mkdirat(dir.as_raw_fd(), name.as_ptr(), mode) }).map(drop)
}

pub(crate) fn unlink_at(dir: BorrowedFd, name: &[u8], directory: bool) -> io::Result<()> {
    let name = c(name)?;
    let flags = if directory { libc::AT_REMOVEDIR } else { 0 };
    // SAFETY: the name ends in a null byte.
    checked(unsafe { libc::unlinkat(dir.as_raw_fd(), name.as_ptr(), flags) }).map(drop)
}

pub(crate) fn link_in(dir: BorrowedFd, from: &[u8], to: &[u8]) -> io::Result<()> {
    let (from, to) = (c(from)?, c(to)?);
    let fd = dir.as_raw_fd();
    // SAFETY: both names end in a null byte.
    checked(unsafe { libc::linkat(fd, from.as_ptr(), fd, to.as_ptr(), 0) }).map(drop)
}

pub(crate) fn rename_in(dir: BorrowedFd, from: &[u8], to: &[u8]) -> io::Result<()> {
    rename_at(dir, from, dir, to)
}

pub(crate) fn rename_at(
    from_dir: BorrowedFd,
    from: &[u8],
    to_dir: BorrowedFd,
    to: &[u8],
) -> io::Result<()> {
    let (from, to) = (c(from)?, c(to)?);
    let (from_dir, to_dir) = (from_dir.as_raw_fd(), to_dir.as_raw_fd());
    // SAFETY: both names end in a null byte.
    checked(unsafe { libc::renameat(from_dir, from.as_ptr(), to_dir, to.as_ptr()) }).map(drop)
}

pub(crate) fn event() -> io::Result<OwnedFd> {
    // SAFETY: no pointers.
    owned(unsafe { libc::eventfd(0, libc::EFD_CLOEXEC | libc::EFD_NONBLOCK) })
}

/// Makes an eventfd readable for good: nothing reads it.
pub(crate) fn signal_event(fd: RawFd) {
    let one = 1u64;
    // SAFETY: eight bytes of a live value. It can fail only when the counter is full, which is
    // readable all the same.
    unsafe { libc::write(fd, (&one as *const u64).cast(), 8) };
}

pub(crate) fn pidfd(pid: u32) -> io::Result<OwnedFd> {
    // SAFETY: no pointers.
    let result = unsafe { libc::syscall(libc::SYS_pidfd_open, pid as libc::pid_t, 0) };
    owned(result as libc::c_int)
}

pub(crate) fn pollfd(fd: RawFd) -> libc::pollfd {
    libc::pollfd {
        fd,
        events: libc::POLLIN,
        revents: 0,
    }
}

/// Waits until one of the descriptors has something to give, or until `deadline`. False means that
/// the deadline passed.
pub(crate) fn poll(fds: &mut [libc::pollfd], deadline: Option<Instant>) -> io::Result<bool> {
    loop {
        let timeout = match deadline {
            None => -1,
            Some(deadline) => {
                let left = deadline.saturating_duration_since(Instant::now());
                // Rounded up, so that the last part of a millisecond is not spun through.
                (left + Duration::from_nanos(999_999))
                    .as_millis()
                    .min(i32::MAX as u128) as libc::c_int
            }
        };
        // SAFETY: the pointer and length are the slice's.
        let ready = unsafe { libc::poll(fds.as_mut_ptr(), fds.len() as libc::nfds_t, timeout) };
        match checked(ready) {
            Ok(ready) if ready > 0 => return Ok(true),
            Ok(_) if deadline.is_some_and(|deadline| Instant::now() >= deadline) => {
                return Ok(false)
            }
            Ok(_) => {}
            Err(error) if error.kind() == io::ErrorKind::Interrupted => {}
            Err(error) => return Err(error),
        }
    }
}

pub(crate) fn kill(pid: libc::pid_t, signal: libc::c_int) -> io::Result<()> {
    // SAFETY: no pointers.
    checked(unsafe { libc::kill(pid, signal) }).map(drop)
}

/// Fills `into` from `source`, which may give less than it is asked for or be interrupted.
pub(crate) fn fill(
    mut into: &mut [u8],
    mut source: impl FnMut(&mut [u8]) -> io::Result<usize>,
) -> io::Result<()> {
    while !into.is_empty() {
        match source(into) {
            Ok(0) => return Err(io::ErrorKind::UnexpectedEof.into()),
            Ok(got) => into = &mut into[got..],
            Err(error) if error.kind() == io::ErrorKind::Interrupted => {}
            Err(error) => return Err(error),
        }
    }
    Ok(())
}

/// Random bytes from the kernel.
pub(crate) fn random<const N: usize>() -> io::Result<[u8; N]> {
    let mut bytes = [0u8; N];
    fill(&mut bytes, |into| {
        // SAFETY: the pointer and length are the slice's.
        let got = unsafe { libc::getrandom(into.as_mut_ptr().cast(), into.len(), 0) };
        usize::try_from(got).map_err(|_| io::Error::last_os_error())
    })?;
    Ok(bytes)
}

pub(crate) fn hex(bytes: &[u8]) -> String {
    const DIGITS: &[u8; 16] = b"0123456789abcdef";
    let mut out = String::with_capacity(bytes.len() * 2);
    for byte in bytes {
        out.push(DIGITS[usize::from(byte >> 4)] as char);
        out.push(DIGITS[usize::from(byte & 15)] as char);
    }
    out
}
