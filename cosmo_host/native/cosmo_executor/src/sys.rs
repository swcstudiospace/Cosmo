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

pub(crate) const RESOLVE_NO_XDEV: u64 = 0x01;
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
    match openat2(dir, path, flags, resolve) {
        // A kernel without the call, as Asterinas.
        Err(error) if error.raw_os_error() == Some(libc::ENOSYS) => {
            open_walked(dir, path, flags, resolve & RESOLVE_NO_XDEV != 0)
        }
        done => done,
    }
}

fn openat2(dir: BorrowedFd, path: &[u8], flags: libc::c_int, resolve: u64) -> io::Result<OwnedFd> {
    // The whole test suite runs again without the call: see host-ci.yml.
    #[cfg(test)]
    if std::env::var_os("COSMO_TEST_NO_OPENAT2").is_some() {
        return Err(io::Error::from_raw_os_error(libc::ENOSYS));
    }
    openat2_call(dir, path, flags, resolve)
}

pub(crate) fn openat2_call(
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

/// The most links that one path goes through, as the kernel's.
const MAX_LINKS: usize = 40;

/// What `openat2` does under `RESOLVE_BENEATH` and, with `one_mount`, `RESOLVE_NO_XDEV`, one
/// component at a time, as Go's `os.Root`. No link is left to the kernel: each is read and its
/// target walked here, so an absolute one, a magic one included, is refused. A ".." goes back to
/// the directory that was come through, never to where the kernel's ".." of a directory that has
/// been moved since would lead.
pub(crate) fn open_walked(
    dir: BorrowedFd,
    path: &[u8],
    flags: libc::c_int,
    one_mount: bool,
) -> io::Result<OwnedFd> {
    let outside = || io::Error::from_raw_os_error(libc::EXDEV);
    if path.is_empty() {
        return Err(io::Error::from_raw_os_error(libc::ENOENT));
    }
    if path[0] == b'/' {
        return Err(outside());
    }
    let home = one_mount.then(|| mount_id(dir.as_raw_fd())).transpose()?;
    let stays = |fd: &OwnedFd| match home {
        Some(home) if mount_id(fd.as_raw_fd())? != home => Err(outside()),
        _ => Ok(()),
    };
    let nofollow = flags & libc::O_NOFOLLOW != 0;
    // The components still to be taken, the next one last.
    let mut left: Vec<Vec<u8>> = Vec::new();
    push_components(&mut left, path);
    let mut entered: Vec<OwnedFd> = Vec::new();
    let mut links = 0;
    while let Some(name) = left.pop() {
        if name == b".." && entered.pop().is_none() {
            return Err(outside());
        }
        let current = entered
            .last()
            .map_or(dir, |fd| std::os::fd::AsFd::as_fd(fd));
        let last = left.is_empty();
        if name == b"." || name == b".." {
            if last {
                return open_at(current, b".", flags, 0);
            }
            continue;
        }
        let found = open_at(current, &name, libc::O_PATH | libc::O_NOFOLLOW, 0)?;
        let is = fstat(found.as_raw_fd())?.st_mode & libc::S_IFMT;
        if is != libc::S_IFLNK || (last && nofollow) {
            if !last {
                if is != libc::S_IFDIR {
                    return Err(io::Error::from_raw_os_error(libc::ENOTDIR));
                }
                stays(&found)?;
                entered.push(found);
                continue;
            }
            stays(&found)?;
            let opened = open_at(current, &name, flags | libc::O_NOFOLLOW, 0);
            // A link may have been put there since, which is then followed like any other.
            let relinked = !nofollow
                && match &opened {
                    Ok(fd) => fstat(fd.as_raw_fd())?.st_mode & libc::S_IFMT == libc::S_IFLNK,
                    Err(error) => {
                        matches!(error.raw_os_error(), Some(libc::ELOOP | libc::ENOTDIR))
                            && lstat_at(current, &name)?.st_mode & libc::S_IFMT == libc::S_IFLNK
                    }
                };
            if !relinked {
                let opened = opened?;
                stays(&opened)?;
                return Ok(opened);
            }
            left.push(name);
        } else {
            push_components(&mut left, &read_link(found.as_raw_fd())?);
        }
        links += 1;
        if links > MAX_LINKS {
            return Err(io::Error::from_raw_os_error(libc::ELOOP));
        }
        if left.last().is_some_and(|next| next.is_empty()) {
            return Err(outside());
        }
    }
    Err(io::Error::from_raw_os_error(libc::ENOENT))
}

/// Puts the components of a path in front of those that are left. One that ends in "/" names a
/// directory, as a "." after it does. An absolute one is marked by an empty component.
fn push_components(left: &mut Vec<Vec<u8>>, path: &[u8]) {
    if path.last() == Some(&b'/') {
        left.push(b".".to_vec());
    }
    let parts = path.split(|b| *b == b'/').filter(|part| !part.is_empty());
    left.extend(parts.rev().map(<[u8]>::to_vec));
    if path.first() == Some(&b'/') {
        left.push(Vec::new());
    }
}

/// The target of a link that is held by an `O_PATH` descriptor.
fn read_link(fd: RawFd) -> io::Result<Vec<u8>> {
    let mut target = vec![0u8; libc::PATH_MAX as usize];
    // SAFETY: the pointer and length are the vector's, and the empty path ends in a null byte.
    let length =
        unsafe { libc::readlinkat(fd, c"".as_ptr(), target.as_mut_ptr().cast(), target.len()) };
    match usize::try_from(length) {
        Err(_) => Err(io::Error::last_os_error()),
        Ok(0) => Err(io::Error::from_raw_os_error(libc::ENOENT)),
        Ok(length) if length == target.len() => {
            Err(io::Error::from_raw_os_error(libc::ENAMETOOLONG))
        }
        Ok(length) => {
            target.truncate(length);
            Ok(target)
        }
    }
}

/// Which mount a descriptor is on. A bind mount of the same file system is another.
fn mount_id(fd: RawFd) -> io::Result<u64> {
    const STATX_MNT_ID: u32 = 0x1000;
    /// The part of `struct statx` that is read, and room for the rest of its 256 bytes.
    #[repr(C)]
    struct Statx {
        mask: u32,
        _before: [u32; 35],
        mnt_id: u64,
        _after: [u64; 13],
    }
    // SAFETY: the structure is as long as the one that the call fills, the empty path ends in a
    // null byte, and all zeroes is a value of it.
    let stat = unsafe {
        let mut stat: Statx = std::mem::zeroed();
        let result = libc::syscall(
            libc::SYS_statx,
            fd,
            c"".as_ptr(),
            libc::AT_EMPTY_PATH,
            STATX_MNT_ID,
            &mut stat as *mut Statx,
        );
        checked(result as libc::c_int)?;
        stat
    };
    // A mount that cannot be told apart is not taken to be the same one.
    if stat.mask & STATX_MNT_ID == 0 {
        return Err(io::Error::from_raw_os_error(libc::ENOSYS));
    }
    Ok(stat.mnt_id)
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

/// How many bytes a pipe holds that can be read without waiting.
pub(crate) fn buffered(fd: RawFd) -> io::Result<usize> {
    let mut held: libc::c_int = 0;
    // SAFETY: FIONREAD writes one int, to a live one.
    checked(unsafe { libc::ioctl(fd, libc::FIONREAD, &mut held) })?;
    Ok(held as usize)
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
